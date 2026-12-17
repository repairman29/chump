//! RESILIENT-2254: GET /api/gaps/next + POST /api/gap/claim/{id} on the hub
//! binary's router — the exact two calls `scripts/dispatch/worker.sh`
//! (`remote_pick_and_claim_gap`) makes in batphone mode. Asserts 401 without
//! the bearer token, 200 with it, and a real lease row in `state.db` carrying
//! the remote `X-Session-ID`. One test fn: the bearer env var is process-global.

use axum::{
    body::Body,
    http::{Request, StatusCode},
};
use serde_json::Value;
use std::sync::Arc;
use tower::ServiceExt;

use chump_fleet_server::mission::BATPHONE_TOKEN_ENV;
use chump_fleet_server::{db::FleetStore, routes};

async fn call(
    app: &axum::Router,
    method: &str,
    uri: &str,
    auth: Option<&str>,
    session: Option<&str>,
) -> (StatusCode, Value) {
    let mut b = Request::builder().method(method).uri(uri);
    if let Some(a) = auth {
        b = b.header("authorization", a);
    }
    if let Some(s) = session {
        b = b.header("x-session-id", s);
    }
    let resp = app
        .clone()
        .oneshot(b.body(Body::empty()).unwrap())
        .await
        .unwrap();
    let status = resp.status();
    let bytes = axum::body::to_bytes(resp.into_body(), 1 << 20)
        .await
        .unwrap();
    (
        status,
        serde_json::from_slice(&bytes).unwrap_or(Value::Null),
    )
}

#[tokio::test]
async fn batphone_pick_and_claim_writes_lease_row_resilient_2254() {
    std::env::set_var(BATPHONE_TOKEN_ENV, "tok-2254");
    let dir = tempfile::tempdir().unwrap();
    let chump = dir.path().join(".chump");
    std::fs::create_dir_all(&chump).unwrap();
    let db = chump.join("state.db");
    let conn = rusqlite::Connection::open(&db).unwrap();
    conn.execute_batch(
        "CREATE TABLE gaps (id TEXT PRIMARY KEY, title TEXT, description TEXT, domain TEXT,
            priority TEXT, status TEXT, effort TEXT, skills_required TEXT,
            acceptance_criteria TEXT, depends_on TEXT, parent_id TEXT, notes TEXT,
            closed_pr INTEGER, closed_date TEXT, created_at INTEGER);
         CREATE TABLE leases (session_id TEXT PRIMARY KEY, gap_id TEXT NOT NULL,
            worktree TEXT NOT NULL DEFAULT '', expires_at INTEGER NOT NULL);
         INSERT INTO gaps VALUES ('X-1','t','', 'X','P1','open','s','','[\"a\"]','[]',NULL,'',NULL,'',1),
                                 ('X-DONE','d','', 'X','P1','done','s','','[]','[]',NULL,'',123,'',2);",
    )
    .unwrap();
    drop(conn);
    let store = Arc::new(FleetStore::open(&dir.path().join("fleet_events_test.db")).unwrap());
    let app = routes::build_router(store, dir.path().to_path_buf());
    let auth = "Bearer tok-2254";

    // 401 without / with wrong token.
    let (s, _) = call(&app, "GET", "/api/gaps/next", None, None).await;
    assert_eq!(s, StatusCode::UNAUTHORIZED);
    let (s, _) = call(
        &app,
        "POST",
        "/api/gap/claim/X-1",
        Some("Bearer bad"),
        Some("s1"),
    )
    .await;
    assert_eq!(s, StatusCode::UNAUTHORIZED);

    // RESILIENT-2285: GET /api/gap/preflight/{id} fails closed without auth
    // and reports available / done / not_found before claim.
    let (s, _) = call(&app, "GET", "/api/gap/preflight/X-1", None, None).await;
    assert_eq!(s, StatusCode::UNAUTHORIZED);
    let (s, v) = call(&app, "GET", "/api/gap/preflight/X-1", Some(auth), None).await;
    assert_eq!(s, StatusCode::OK);
    assert_eq!(v["result"], "available");
    let (s, v) = call(&app, "GET", "/api/gap/preflight/X-DONE", Some(auth), None).await;
    assert_eq!(s, StatusCode::OK);
    assert_eq!(v["result"], "done");
    let (s, v) = call(&app, "GET", "/api/gap/preflight/Z-9", Some(auth), None).await;
    assert_eq!(s, StatusCode::OK);
    assert_eq!(v["result"], "not_found");

    // 200 + worker.sh JSON shape.
    let (s, v) = call(
        &app,
        "GET",
        "/api/gaps/next?priority=P0,P1&effort=xs,s,m",
        Some(auth),
        None,
    )
    .await;
    assert_eq!(s, StatusCode::OK);
    assert_eq!(v["gap"]["id"], "X-1");

    let (s, v) = call(
        &app,
        "POST",
        "/api/gap/claim/X-1",
        Some(auth),
        Some("remote-cuphead-1"),
    )
    .await;
    assert_eq!(s, StatusCode::OK);
    assert_eq!(v["status"], "claimed");

    // Lease row lands in the hub store with the remote session id.
    let conn = rusqlite::Connection::open(&db).unwrap();
    let sid: String = conn
        .query_row(
            "SELECT session_id FROM leases WHERE gap_id='X-1'",
            [],
            |r| r.get(0),
        )
        .unwrap();
    assert_eq!(sid, "remote-cuphead-1");

    // A second session is blocked; the picker no longer offers it.
    let (_, v) = call(
        &app,
        "POST",
        "/api/gap/claim/X-1",
        Some(auth),
        Some("other"),
    )
    .await;
    assert_eq!(v["status"], "blocked");
    // RESILIENT-2285: remote preflight sees the live lease session_id.
    let (s, v) = call(&app, "GET", "/api/gap/preflight/X-1", Some(auth), None).await;
    assert_eq!(s, StatusCode::OK);
    assert_eq!(v["result"], "claimed");
    assert_eq!(v["session_id"], "remote-cuphead-1");

    let (_, v) = call(&app, "GET", "/api/gaps/next", Some(auth), None).await;
    assert!(v["gap"].is_null());

    // RESILIENT-2285: expired leases (expires_at <= now) must NOT block
    // preflight, and non-open statuses match claim_gap refusal.
    let conn = rusqlite::Connection::open(&db).unwrap();
    conn.execute_batch(
        "INSERT INTO gaps VALUES ('X-EXPIRED','e','','X','P1','open','s','','[]','[]',NULL,'',NULL,'',3),
                                 ('X-BLOCKED','b','','X','P1','blocked','s','','[]','[]',NULL,'',NULL,'',4);
         INSERT INTO leases VALUES ('expired-holder','X-EXPIRED','/tmp/stale',1);",
    )
    .unwrap();
    drop(conn);
    let (s, v) = call(
        &app,
        "GET",
        "/api/gap/preflight/X-EXPIRED",
        Some(auth),
        None,
    )
    .await;
    assert_eq!(s, StatusCode::OK);
    assert_eq!(v["result"], "available");
    let (s, v) = call(
        &app,
        "GET",
        "/api/gap/preflight/X-BLOCKED",
        Some(auth),
        None,
    )
    .await;
    assert_eq!(s, StatusCode::OK);
    assert_eq!(v["result"], "claimed");
    assert_eq!(v["session_id"], "status:blocked");

    // Slice 2: pick_next_gap must exclude gaps with an open PR in gap_prs,
    // and POST /api/gap/close/{id} must close already_satisfied gaps + drop leases.
    let conn = rusqlite::Connection::open(&db).unwrap();
    conn.execute_batch(
        "CREATE TABLE IF NOT EXISTS gap_prs (
            gap_id TEXT NOT NULL, pr_number INTEGER NOT NULL, head_sha TEXT NOT NULL,
            opened_at INTEGER NOT NULL, state TEXT NOT NULL DEFAULT 'open',
            PRIMARY KEY (gap_id, pr_number)
         );
         INSERT INTO gaps VALUES ('X-OPEN-PR','has open pr','','X','P0','open','s','','[]','[]',NULL,'',NULL,'',5),
                                 ('X-CLEAN','clean gap','','X','P1','open','s','','[]','[]',NULL,'',NULL,'',6);
         INSERT INTO gap_prs VALUES ('X-OPEN-PR', 999, 'abc123', 100, 'open');",
    )
    .unwrap();
    drop(conn);
    let (s, v) = call(
        &app,
        "GET",
        "/api/gaps/next?priority=P0,P1",
        Some(auth),
        None,
    )
    .await;
    assert_eq!(s, StatusCode::OK);
    assert_eq!(
        v["gap"]["id"], "X-CLEAN",
        "picker must skip P0 gap with open PR in gap_prs and pick X-CLEAN"
    );

    // POST /api/gap/close/{id} fails closed without auth and rejects invalid IDs with 400
    let (s, _) = call(&app, "POST", "/api/gap/close/X-CLEAN", None, None).await;
    assert_eq!(s, StatusCode::UNAUTHORIZED);
    let (s, _) = call(&app, "POST", "/api/gap/close/bad!id", Some(auth), None).await;
    assert_eq!(s, StatusCode::BAD_REQUEST);

    let (s, v) = call(&app, "POST", "/api/gap/close/X-CLEAN", Some(auth), None).await;
    assert_eq!(s, StatusCode::OK);
    assert_eq!(v["status"], "already_satisfied");
    // Re-closing an already non-open gap is refused with 409 CONFLICT (INFRA-456)
    let (s, v) = call(&app, "POST", "/api/gap/close/X-CLEAN", Some(auth), None).await;
    assert_eq!(s, StatusCode::CONFLICT);
    assert_eq!(v["status"], "refused");
    let (s, v) = call(&app, "GET", "/api/gap/preflight/X-CLEAN", Some(auth), None).await;
    assert_eq!(s, StatusCode::OK);
    assert_eq!(v["result"], "done");
}
