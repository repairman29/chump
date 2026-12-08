//! RESILIENT-2285: GET /api/gap/preflight/{id} — available / done /
//! claimed(session_id) / not_found, all behind fail-closed bearer auth.
//! One test fn: the bearer env var is process-global.

use axum::{
    body::Body,
    http::{Request, StatusCode},
};
use serde_json::Value;
use std::sync::Arc;
use tower::ServiceExt;

use chump_fleet_server::mission::BATPHONE_TOKEN_ENV;
use chump_fleet_server::{db::FleetStore, routes};

async fn get(app: &axum::Router, uri: &str, auth: Option<&str>) -> (StatusCode, Value) {
    let mut b = Request::builder().method("GET").uri(uri);
    if let Some(a) = auth {
        b = b.header("authorization", a);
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
async fn gap_preflight_route_resilient_2285() {
    std::env::set_var(BATPHONE_TOKEN_ENV, "tok-2285");
    let dir = tempfile::tempdir().unwrap();
    let chump = dir.path().join(".chump");
    std::fs::create_dir_all(&chump).unwrap();
    std::env::set_var("CHUMP_STATE_DB", chump.join("state.db"));
    let conn = rusqlite::Connection::open(chump.join("state.db")).unwrap();
    let far = i64::MAX / 2;
    conn.execute_batch(&format!(
        "CREATE TABLE gaps (id TEXT PRIMARY KEY, title TEXT, description TEXT, domain TEXT,
            priority TEXT, status TEXT, effort TEXT, skills_required TEXT,
            acceptance_criteria TEXT, depends_on TEXT, parent_id TEXT, notes TEXT,
            closed_pr INTEGER, closed_date TEXT, created_at INTEGER);
         CREATE TABLE leases (session_id TEXT PRIMARY KEY, gap_id TEXT NOT NULL,
            worktree TEXT NOT NULL DEFAULT '', expires_at INTEGER NOT NULL);
         INSERT INTO gaps VALUES ('X-1','t','','X','P1','open','s','','[]','[]',NULL,'',NULL,'',1);
         INSERT INTO gaps VALUES ('X-2','t','','X','P1','done','s','','[]','[]',NULL,'',NULL,'',1);
         INSERT INTO gaps VALUES ('X-3','t','','X','P1','open','s','','[]','[]',NULL,'',NULL,'',1);
         INSERT INTO leases VALUES ('sess-a','X-3','/tmp/x',{far});"
    ))
    .unwrap();
    drop(conn);
    let store = Arc::new(FleetStore::open(&dir.path().join("fleet_events_test.db")).unwrap());
    let app = routes::build_router(store, dir.path().to_path_buf());
    let auth = "Bearer tok-2285";

    // unauthorized: no token, wrong token.
    let (s, _) = get(&app, "/api/gap/preflight/X-1", None).await;
    assert_eq!(s, StatusCode::UNAUTHORIZED);
    let (s, _) = get(&app, "/api/gap/preflight/X-1", Some("Bearer nope")).await;
    assert_eq!(s, StatusCode::UNAUTHORIZED);

    let (s, v) = get(&app, "/api/gap/preflight/X-1", Some(auth)).await;
    assert_eq!(
        (s, v["status"].as_str()),
        (StatusCode::OK, Some("available"))
    );
    let (s, v) = get(&app, "/api/gap/preflight/X-2", Some(auth)).await;
    assert_eq!((s, v["status"].as_str()), (StatusCode::OK, Some("done")));
    let (s, v) = get(&app, "/api/gap/preflight/X-3", Some(auth)).await;
    assert_eq!((s, v["status"].as_str()), (StatusCode::OK, Some("claimed")));
    assert_eq!(v["session_id"], "sess-a");
    let (s, v) = get(&app, "/api/gap/preflight/NOPE-9", Some(auth)).await;
    assert_eq!(
        (s, v["status"].as_str()),
        (StatusCode::NOT_FOUND, Some("not_found"))
    );
}
