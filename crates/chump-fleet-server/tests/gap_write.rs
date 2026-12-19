//! Integration tests for POST /api/gap — the canonical gap-write bat-phone
//! surface (INFRA-3689).
//!
//! Mirrors `tests/mission_intake.rs`'s pattern: `axum::Router::oneshot` (no
//! network socket), one combined test so the shared-process
//! `CHUMP_BATPHONE_TOKEN` / `CHUMP_BIN` env vars are mutated sequentially,
//! never racing a parallel test. `CHUMP_BIN` points at a fake `chump`
//! script (deterministic, no real network / no real state.db) so the
//! reserve+outcome path exercises the full `gap_write::execute_gap_write`
//! shell-out sequence — including the INFRA-3686 outcome-forwarding
//! follow-up `gap set` call — without depending on a built release binary.

use axum::{
    body::Body,
    http::{Request, StatusCode},
};
use serde_json::{json, Value};
use std::path::{Path, PathBuf};
use std::sync::Arc;
use tower::ServiceExt; // for `.oneshot()`

use chump_fleet_server::mission::{create_mission_gap, MissionRequest, BATPHONE_TOKEN_ENV};
use chump_fleet_server::{db::FleetStore, routes};

fn test_dir() -> PathBuf {
    std::env::temp_dir().join(format!("chump-test-gap-write-{}", std::process::id()))
}

fn build_app(repo_root: &Path) -> axum::Router {
    let store = Arc::new(FleetStore::open(&repo_root.join("fleet_events_test.db")).unwrap());
    routes::build_router(store, repo_root.to_path_buf())
}

/// Fake `chump` binary: understands `gap reserve --domain D --title T
/// --priority P --effort E` (echoes a deterministic gap id to stdout) and
/// `gap set <id> ...` (records the call to a log file so the test can
/// assert the outcome/AC follow-up actually ran, per INFRA-3686). Any other
/// invocation exits 0 with empty stdout — good enough for `ship`/plain
/// `set` calls in this suite.
fn write_fake_chump_bin(dir: &Path, gap_id: &str) -> PathBuf {
    let script_path = dir.join("fake-chump-gap-write");
    let log_path = dir.join("fake-chump.log");
    let body = format!(
        r#"#!/bin/sh
echo "$@" >> "{log}"
case "$1 $2" in
  "gap reserve")
    echo "{id}"
    exit 0
    ;;
  *)
    exit 0
    ;;
esac
"#,
        log = log_path.display(),
        id = gap_id,
    );
    std::fs::write(&script_path, body).unwrap();
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let mut perms = std::fs::metadata(&script_path).unwrap().permissions();
        perms.set_mode(0o755);
        std::fs::set_permissions(&script_path, perms).unwrap();
    }
    script_path
}

async fn post_gap(app: axum::Router, auth: Option<&str>, body: Value) -> (StatusCode, Value) {
    let mut builder = Request::builder()
        .method("POST")
        .uri("/api/gap")
        .header("content-type", "application/json");
    if let Some(a) = auth {
        builder = builder.header("authorization", a);
    }
    let req = builder.body(Body::from(body.to_string())).unwrap();
    let resp = app.oneshot(req).await.unwrap();
    let status = resp.status();
    let bytes = axum::body::to_bytes(resp.into_body(), usize::MAX)
        .await
        .unwrap();
    let val: Value = serde_json::from_slice(&bytes).unwrap_or(Value::Null);
    (status, val)
}

#[tokio::test]
async fn gap_write_auth_op_validation_and_reserve_with_outcome() {
    let dir = test_dir();
    std::fs::create_dir_all(&dir).unwrap();
    let fake_bin = write_fake_chump_bin(&dir, "INFRA-8471");

    // (a) No token configured -> fail-closed 503.
    std::env::remove_var(BATPHONE_TOKEN_ENV);
    std::env::remove_var("CHUMP_BIN");
    let (status, _) = post_gap(
        build_app(&dir),
        Some("Bearer anything"),
        json!({"op": "reserve", "domain": "INFRA", "title": "x"}),
    )
    .await;
    assert_eq!(
        status,
        StatusCode::SERVICE_UNAVAILABLE,
        "unset token must fail closed"
    );

    // (b) Token configured, missing bearer -> 401.
    std::env::set_var(BATPHONE_TOKEN_ENV, "s3cret-token");
    let (status, _) = post_gap(
        build_app(&dir),
        None,
        json!({"op": "reserve", "domain": "INFRA", "title": "x"}),
    )
    .await;
    assert_eq!(status, StatusCode::UNAUTHORIZED, "missing bearer -> 401");

    // (c) Token configured, wrong bearer -> 401.
    let (status, _) = post_gap(
        build_app(&dir),
        Some("Bearer wrong-token"),
        json!({"op": "reserve", "domain": "INFRA", "title": "x"}),
    )
    .await;
    assert_eq!(status, StatusCode::UNAUTHORIZED, "wrong token -> 401");

    // (d) Valid auth, bad op -> 400 (before any shell-out — CHUMP_BIN still
    //     unset here, so a 400 proves the allow-list check runs first).
    let (status, body) = post_gap(
        build_app(&dir),
        Some("Bearer s3cret-token"),
        json!({"op": "delete", "gap_id": "INFRA-1"}),
    )
    .await;
    assert_eq!(status, StatusCode::BAD_REQUEST, "unsupported op -> 400");
    assert!(
        body.get("error")
            .and_then(|e| e.as_str())
            .unwrap_or("")
            .contains("unsupported op"),
        "400 body should name the bad op: {body:?}"
    );

    // (e) Valid auth, op=reserve + outcome -> 202, no 500, outcome forwarded
    //     via a follow-up `gap set` (INFRA-3686 fix under test).
    std::env::set_var("CHUMP_BIN", &fake_bin);
    let (status, body) = post_gap(
        build_app(&dir),
        Some("Bearer s3cret-token"),
        json!({
            "op": "reserve",
            "domain": "INFRA",
            "title": "route mutations through the fleet-server",
            "priority": "P0",
            "outcome": "MISSION-010",
            "effort": "m"
        }),
    )
    .await;
    assert_eq!(
        status,
        StatusCode::ACCEPTED,
        "reserve+outcome must not 500: {body:?}"
    );
    assert_eq!(
        body.get("gap_id").and_then(|v| v.as_str()),
        Some("INFRA-8471")
    );
    assert_eq!(body.get("op").and_then(|v| v.as_str()), Some("reserve"));

    // (e2) PRODUCT-323: an op=set with no recognised field is a 400 (not 500)
    //      and the error names the fields the caller sent.
    let (status, body) = post_gap(
        build_app(&dir),
        Some("Bearer s3cret-token"),
        json!({"op": "set", "gap_id": "INFRA-8471", "note": "hello"}),
    )
    .await;
    assert_eq!(
        status,
        StatusCode::BAD_REQUEST,
        "empty set must be 400: {body:?}"
    );
    let err = body.get("error").and_then(|e| e.as_str()).unwrap_or("");
    assert!(err.contains("received fields: [op, gap_id, note]"), "{err}");

    // The fake binary logs every invocation; assert BOTH `gap reserve` and a
    // follow-up `gap set ... --outcome MISSION-010` ran — proving the
    // outcome field was forwarded, not silently dropped (INFRA-3686).
    let log = std::fs::read_to_string(dir.join("fake-chump.log")).unwrap_or_default();
    assert!(
        log.contains("gap reserve"),
        "expected a `gap reserve` call, log:\n{log}"
    );
    assert!(
        log.contains("gap set INFRA-8471") && log.contains("--outcome MISSION-010"),
        "expected outcome forwarded via follow-up `gap set`, log:\n{log}"
    );
    // RESILIENT-2319: the MISSION-045 outcome gate in `chump gap reserve`
    // checks the FIRST `gap reserve` call's own `--outcome` flag before the
    // gap exists — the follow-up `gap set` (asserted above) runs too late
    // to satisfy it. Assert the initial `gap reserve` invocation line itself
    // carries `--outcome MISSION-010`, not just some later line in the log.
    let reserve_line = log
        .lines()
        .find(|l| l.starts_with("gap reserve"))
        .unwrap_or_else(|| panic!("expected a `gap reserve ...` line, log:\n{log}"));
    assert!(
        reserve_line.contains("--outcome MISSION-010"),
        "expected the initial `gap reserve` call to carry --outcome, line:\n{reserve_line}"
    );

    // RESILIENT-1030: this is a P0 reserve with no `evidence` field in the
    // body. Before the fix, `chump gap reserve` would refuse P0/P1
    // RESILIENT/MISSION/CREDIBLE gaps without `--evidence` and this whole
    // dispatch would 500. Assert the route auto-exempts an already-authed
    // bat-phone dispatch via `--no-evidence-required` instead.
    assert!(
        log.contains("--no-evidence-required"),
        "expected the evidence gate to be auto-exempted for an authed P0 dispatch, log:\n{log}"
    );

    // ── RESILIENT-1030: GET /api/gaps — same bearer auth, then a fresh
    // fake `chump` that answers `gap list --status open --json` so we can
    // assert the route passes the queue JSON through unmodified. Kept in
    // this same test function (not a separate #[tokio::test]) because both
    // tests mutate the shared-process CHUMP_BATPHONE_TOKEN/CHUMP_BIN env
    // vars, and Rust runs tests in the same binary on parallel threads by
    // default — a second test fn here would race this one.
    async fn get_gaps_uri(app: axum::Router, uri: &str, auth: Option<&str>) -> (StatusCode, Value) {
        let mut builder = Request::builder().method("GET").uri(uri);
        if let Some(a) = auth {
            builder = builder.header("authorization", a);
        }
        let req = builder.body(Body::empty()).unwrap();
        let resp = app.oneshot(req).await.unwrap();
        let status = resp.status();
        let bytes = axum::body::to_bytes(resp.into_body(), usize::MAX)
            .await
            .unwrap();
        let val: Value = serde_json::from_slice(&bytes).unwrap_or(Value::Null);
        (status, val)
    }

    async fn get_gaps(app: axum::Router, auth: Option<&str>) -> (StatusCode, Value) {
        get_gaps_uri(app, "/api/gaps", auth).await
    }

    let gaps_dir = dir.join("get-gaps");
    std::fs::create_dir_all(&gaps_dir).unwrap();
    let gap_list_bin = gaps_dir.join("fake-chump-gap-list");
    std::fs::write(
        &gap_list_bin,
        r#"#!/bin/sh
echo '[{"id":"INFRA-0100","priority":"P2","status":"open"},{"id":"RESILIENT-1030","priority":"P0","status":"open"},{"id":"INFRA-2000","priority":"P1","status":"open"},{"id":"INFRA-3000","priority":"P0","status":"done"}]'
exit 0
"#,
    )
    .unwrap();
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let mut perms = std::fs::metadata(&gap_list_bin).unwrap().permissions();
        perms.set_mode(0o755);
        std::fs::set_permissions(&gap_list_bin, perms).unwrap();
    }

    // No token configured -> fail closed 503.
    std::env::remove_var(BATPHONE_TOKEN_ENV);
    std::env::remove_var("CHUMP_BIN");
    let (status, _) = get_gaps(build_app(&gaps_dir), Some("Bearer anything")).await;
    assert_eq!(status, StatusCode::SERVICE_UNAVAILABLE);

    // Token configured, wrong bearer -> 401.
    std::env::set_var(BATPHONE_TOKEN_ENV, "s3cret-token");
    let (status, _) = get_gaps(build_app(&gaps_dir), Some("Bearer wrong")).await;
    assert_eq!(status, StatusCode::UNAUTHORIZED);

    // Correct bearer -> 200 with open gaps sorted P0-first (INFRA-8179).
    std::env::set_var("CHUMP_BIN", &gap_list_bin);
    let (status, body) = get_gaps(build_app(&gaps_dir), Some("Bearer s3cret-token")).await;
    assert_eq!(status, StatusCode::OK);
    let arr = body
        .as_array()
        .expect("GET /api/gaps must return JSON array");
    let ids: Vec<&str> = arr.iter().filter_map(|g| g["id"].as_str()).collect();
    assert_eq!(
        ids,
        vec!["RESILIENT-1030", "INFRA-2000", "INFRA-0100"],
        "GET /api/gaps must sort P0 < P1 < P2 and default to status=open"
    );

    // INFRA-8179: ?priority=P0 filter honored.
    let (status, body_p0) = get_gaps_uri(
        build_app(&gaps_dir),
        "/api/gaps?priority=P0",
        Some("Bearer s3cret-token"),
    )
    .await;
    assert_eq!(status, StatusCode::OK);
    let arr_p0 = body_p0.as_array().unwrap();
    assert_eq!(arr_p0.len(), 1);
    assert_eq!(arr_p0[0]["id"].as_str(), Some("RESILIENT-1030"));

    // INFRA-8179: ?status=done&priority=P0 filter honored.
    let (status, body_done) = get_gaps_uri(
        build_app(&gaps_dir),
        "/api/gaps?status=done&priority=P0",
        Some("Bearer s3cret-token"),
    )
    .await;
    assert_eq!(status, StatusCode::OK);
    let arr_done = body_done.as_array().unwrap();
    assert_eq!(arr_done.len(), 1);
    assert_eq!(arr_done[0]["id"].as_str(), Some("INFRA-3000"));

    std::env::remove_var(BATPHONE_TOKEN_ENV);
    std::env::remove_var("CHUMP_BIN");

    // ── EFFECTIVE-1519: `create_mission_gap` must append exactly one
    // `"stage":"draft"` entry to `logs/launch.log` on a successful mission
    // creation. Reuses the same fake-chump reserve dir as above (`dir`,
    // `fake_bin`) so the shell-out path is deterministic.
    std::env::set_var("CHUMP_BIN", &fake_bin);
    let outcome = create_mission_gap(
        &dir,
        MissionRequest {
            title: "launch-log test mission".to_string(),
            intent: None,
            description: None,
            priority: None,
            outcome: None,
            domain: None,
            effort: None,
            acceptance_criteria: None,
            platform: Some("twitter".to_string()),
            user_id: Some("jeff".to_string()),
            evidence: None,
            force: None,
        },
    )
    .expect("create_mission_gap should succeed with the fake chump binary");
    assert_eq!(outcome.gap_id, "INFRA-8471");

    let launch_log = std::fs::read_to_string(dir.join("logs/launch.log"))
        .expect("logs/launch.log should exist after a successful mission creation");
    let draft_entries: Vec<&str> = launch_log
        .lines()
        .filter(|l| l.contains("\"stage\":\"draft\""))
        .collect();
    assert_eq!(
        draft_entries.len(),
        1,
        "expected exactly one draft-stage log entry, got:\n{launch_log}"
    );
    assert!(draft_entries[0].contains("\"platform\":\"twitter\""));
    assert!(draft_entries[0].contains("\"user_id\":\"jeff\""));

    // ── RESILIENT-1700: GET /api/store/gaps and GET /api/store/gaps/{id} ──
    let store_dir = dir.join("store-api");
    let store_chump = store_dir.join(".chump");
    std::fs::create_dir_all(&store_chump).unwrap();
    let store_db = store_chump.join("state.db");
    let conn = rusqlite::Connection::open(&store_db).unwrap();
    conn.execute_batch(
        "CREATE TABLE gaps (
            id TEXT PRIMARY KEY,
            title TEXT,
            description TEXT,
            domain TEXT,
            priority TEXT,
            status TEXT,
            effort TEXT,
            skills_required TEXT,
            acceptance_criteria TEXT,
            depends_on TEXT,
            parent_id TEXT,
            notes TEXT,
            closed_pr INTEGER,
            closed_date TEXT,
            created_at INTEGER
        );
        INSERT INTO gaps VALUES
            ('RESILIENT-1700', 'Store-over-API backend', 'sqlite over http', 'RESILIENT', 'P1', 'open', 'm', 'rust', '[\"ac\"]', '[]', 'RESILIENT-1691', 'notes', NULL, '', 1778700001),
            ('INFRA-0010', 'First gap by id', 'desc', 'INFRA', 'P0', 'done', 's', '', '[]', '[]', NULL, '', 101, '2026-10-25', 1778700000);",
    )
    .unwrap();
    drop(conn);

    std::env::remove_var("CHUMP_STATE_DB");
    let (status, store_all) =
        get_gaps_uri(build_app(&store_dir), "/api/store/gaps?order=id", None).await;
    assert_eq!(status, StatusCode::OK);
    let store_arr = store_all.as_array().expect("store/gaps must return array");
    assert_eq!(store_arr.len(), 2);
    assert_eq!(store_arr[0]["id"].as_str(), Some("INFRA-0010"));
    assert_eq!(store_arr[1]["id"].as_str(), Some("RESILIENT-1700"));
    assert_eq!(store_arr[1]["parent_id"].as_str(), Some("RESILIENT-1691"));

    let (status, one_gap) = get_gaps_uri(
        build_app(&store_dir),
        "/api/store/gaps/RESILIENT-1700",
        None,
    )
    .await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(one_gap, store_arr[1]);

    let (status, _) =
        get_gaps_uri(build_app(&store_dir), "/api/store/gaps/NO-SUCH-GAP", None).await;
    assert_eq!(status, StatusCode::NOT_FOUND);

    // ── INFRA-9617: op=link-pr then op=ship --closed-pr route canonically,
    // end to end, through the same POST /api/gap surface — proving a
    // canonical-routed client never needs the `gap set --closed-pr`
    // landing-receipt workaround to get a PR linked + a gap shipped.
    std::env::set_var(BATPHONE_TOKEN_ENV, "s3cret-token");
    std::env::set_var("CHUMP_BIN", &fake_bin);

    let (status, body) = post_gap(
        build_app(&dir),
        Some("Bearer s3cret-token"),
        json!({
            "op": "link-pr",
            "gap_id": "INFRA-8471",
            "pr_number": 77,
            "head_sha": "deadbeef"
        }),
    )
    .await;
    assert_eq!(
        status,
        StatusCode::ACCEPTED,
        "link-pr must not 500: {body:?}"
    );
    assert_eq!(body.get("op").and_then(|v| v.as_str()), Some("link-pr"));
    assert_eq!(
        body.get("gap_id").and_then(|v| v.as_str()),
        Some("INFRA-8471")
    );

    let (status, body) = post_gap(
        build_app(&dir),
        Some("Bearer s3cret-token"),
        json!({"op": "ship", "gap_id": "INFRA-8471", "closed_pr": 77}),
    )
    .await;
    assert_eq!(
        status,
        StatusCode::ACCEPTED,
        "ship --closed-pr after link-pr must not 500: {body:?}"
    );
    assert_eq!(body.get("op").and_then(|v| v.as_str()), Some("ship"));

    let log = std::fs::read_to_string(dir.join("fake-chump.log")).unwrap_or_default();
    assert!(
        log.lines()
            .any(|l| l.starts_with("gap link-pr INFRA-8471 77") && l.contains("--sha deadbeef")),
        "expected a `gap link-pr INFRA-8471 77 --sha deadbeef` call, log:\n{log}"
    );
    assert!(
        log.lines()
            .any(|l| l.starts_with("gap ship INFRA-8471") && l.contains("--closed-pr 77")),
        "expected a `gap ship INFRA-8471 --closed-pr 77` call, log:\n{log}"
    );

    // op=link-pr without a positive pr_number is a 500 (caller error, same
    // not-InvalidRequest shape as reserve's missing-domain case above) before
    // any shell-out.
    let (status, body) = post_gap(
        build_app(&dir),
        Some("Bearer s3cret-token"),
        json!({"op": "link-pr", "gap_id": "INFRA-8471", "head_sha": "deadbeef"}),
    )
    .await;
    assert_eq!(status, StatusCode::INTERNAL_SERVER_ERROR, "{body:?}");

    // ── wo-77914: POST /api/mission forwards --outcome (mapped/fallback) and
    // --no-evidence-required (preserving free-text outcome in --acceptance-criteria),
    // and strict open-PR dedup returns 409 Conflict with `duplicate_of` unless force=true.
    let mission_dir = dir.join("mission-dedup");
    std::fs::create_dir_all(mission_dir.join(".chump")).unwrap();
    let mission_fake = write_fake_chump_bin(&mission_dir, "MISSION-901");
    let state_conn = rusqlite::Connection::open(mission_dir.join(".chump/state.db")).unwrap();
    state_conn
        .execute_batch(
            "CREATE TABLE gaps (id TEXT PRIMARY KEY, title TEXT, skills_required TEXT DEFAULT '');
             CREATE TABLE gap_prs (gap_id TEXT NOT NULL, pr_number INTEGER NOT NULL, head_sha TEXT NOT NULL DEFAULT '', opened_at INTEGER NOT NULL DEFAULT 0, state TEXT NOT NULL DEFAULT 'open', multi_ok INTEGER NOT NULL DEFAULT 0, PRIMARY KEY(gap_id, pr_number));
             INSERT INTO gaps (id, title) VALUES ('INFRA-6278', 'Fix cockpit dashboard live PR counts');
             INSERT INTO gap_prs (gap_id, pr_number, state) VALUES ('INFRA-6278', 6278, 'open');",
        )
        .unwrap();
    drop(state_conn);

    std::env::set_var("CHUMP_BIN", &mission_fake);
    // (1) POST /api/mission with free-text outcome maps --outcome NODE-SHIPS,
    //     passes --no-evidence-required, and preserves free-text in --acceptance-criteria.
    let mut mission_req = Request::builder()
        .method("POST")
        .uri("/api/mission")
        .header("content-type", "application/json")
        .header("authorization", "Bearer s3cret-token")
        .body(Body::from(
            json!({
                "title": "Build brand new telemetry tile",
                "priority": "P0",
                "outcome": "Tile renders live metrics in cockpit"
            })
            .to_string(),
        ))
        .unwrap();
    let m_resp = build_app(&mission_dir).oneshot(mission_req).await.unwrap();
    assert_eq!(m_resp.status(), StatusCode::ACCEPTED);
    let m_log = std::fs::read_to_string(mission_dir.join("fake-chump.log")).unwrap_or_default();
    let m_res_line = m_log
        .lines()
        .find(|l| l.starts_with("gap reserve"))
        .unwrap();
    assert!(m_res_line.contains("--outcome NODE-SHIPS"), "{m_res_line}");
    assert!(
        m_res_line.contains("--no-evidence-required"),
        "{m_res_line}"
    );
    assert!(
        !m_res_line.contains("--force"),
        "POST /api/mission without force=true must not pass --force/--force-duplicate: {m_res_line}"
    );
    let m_set_line = m_log.lines().find(|l| l.starts_with("gap set")).unwrap();
    assert!(
        m_set_line.contains("Tile renders live metrics in cockpit"),
        "{m_set_line}"
    );

    // (2) POST /api/gap duplicate open-PR title returns 409 Conflict with duplicate_of.
    let (status, dup_body) = post_gap(
        build_app(&mission_dir),
        Some("Bearer s3cret-token"),
        json!({
            "op": "reserve",
            "domain": "INFRA",
            "title": "[GH#12] Fix cockpit dashboard live PR counts!"
        }),
    )
    .await;
    assert_eq!(status, StatusCode::CONFLICT, "{dup_body:?}");
    assert_eq!(dup_body["duplicate_of"]["gap_id"], "INFRA-6278");
    assert_eq!(dup_body["duplicate_of"]["pr_number"], 6278);

    // (3) POST /api/mission duplicate gap-ID reference also returns 409 Conflict.
    mission_req = Request::builder()
        .method("POST")
        .uri("/api/mission")
        .header("content-type", "application/json")
        .header("authorization", "Bearer s3cret-token")
        .body(Body::from(
            json!({
                "title": "INFRA-6278: Fix cockpit dashboard live PR counts",
                "priority": "P1",
                "outcome": "FLEET-BUS"
            })
            .to_string(),
        ))
        .unwrap();
    let m_dup_resp = build_app(&mission_dir).oneshot(mission_req).await.unwrap();
    assert_eq!(m_dup_resp.status(), StatusCode::CONFLICT);
    let m_dup_bytes = axum::body::to_bytes(m_dup_resp.into_body(), usize::MAX)
        .await
        .unwrap();
    let m_dup_json: Value = serde_json::from_slice(&m_dup_bytes).unwrap();
    assert_eq!(m_dup_json["duplicate_of"]["gap_id"], "INFRA-6278");
    assert_eq!(m_dup_json["duplicate_of"]["pr_number"], 6278);

    // (4) force=true bypasses duplicate refusal on POST /api/gap.
    let (status, forced_body) = post_gap(
        build_app(&mission_dir),
        Some("Bearer s3cret-token"),
        json!({
            "op": "reserve",
            "domain": "INFRA",
            "title": "Fix cockpit dashboard live PR counts",
            "force": true
        }),
    )
    .await;
    assert_eq!(status, StatusCode::ACCEPTED, "{forced_body:?}");

    // (5) force=true on POST /api/mission bypasses duplicate refusal and forwards
    //     only `--force-duplicate` (not blanket `--force`).
    let m_force_req = Request::builder()
        .method("POST")
        .uri("/api/mission")
        .header("content-type", "application/json")
        .header("authorization", "Bearer s3cret-token")
        .body(Body::from(
            json!({
                "title": "INFRA-6278: Fix cockpit dashboard live PR counts",
                "priority": "P1",
                "outcome": "FLEET-BUS",
                "force": true
            })
            .to_string(),
        ))
        .unwrap();
    let m_force_resp = build_app(&mission_dir).oneshot(m_force_req).await.unwrap();
    assert_eq!(m_force_resp.status(), StatusCode::ACCEPTED);
    let m_log_after =
        std::fs::read_to_string(mission_dir.join("fake-chump.log")).unwrap_or_default();
    let last_mission_reserve = m_log_after
        .lines()
        .rfind(|l| l.starts_with("gap reserve") && l.contains("INFRA-6278"))
        .expect("expected mission reserve line with INFRA-6278");
    assert!(
        last_mission_reserve.contains("--force-duplicate"),
        "{last_mission_reserve}"
    );
    assert!(
        !last_mission_reserve.ends_with("--force") && !last_mission_reserve.contains("--force "),
        "must not forward blanket --force: {last_mission_reserve}"
    );

    // ── INFRA-9811: unknown flag --mode-d compatibility fallback ─────────────
    // (6) Pre-INFRA-2170 `chump` binary rejects `--mode-d` with `unknown flag "--mode-d"`.
    //     `POST /api/gap` op=reserve with `external_repo` must try `--mode-d` first
    //     and transparently retry once without `--mode-d` instead of returning 500.
    let legacy_dir = dir.join("legacy-mode-d");
    std::fs::create_dir_all(&legacy_dir).unwrap();
    let legacy_log = legacy_dir.join("legacy-chump.log");
    let legacy_bin = legacy_dir.join("fake-chump-legacy");
    std::fs::write(
        &legacy_bin,
        format!(
            r#"#!/bin/sh
echo "$@" >> "{log}"
case "$1 $2" in
  "gap reserve")
    for a in "$@"; do
      if [ "$a" = "--mode-d" ]; then
        echo 'chump gap reserve: unknown flag "--mode-d"' >&2
        exit 2
      fi
    done
    echo "INFRA-9811"
    exit 0
    ;;
  *)
    exit 0
    ;;
esac
"#,
            log = legacy_log.display(),
        ),
    )
    .unwrap();
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let mut perms = std::fs::metadata(&legacy_bin).unwrap().permissions();
        perms.set_mode(0o755);
        std::fs::set_permissions(&legacy_bin, perms).unwrap();
    }
    std::env::set_var("CHUMP_BIN", &legacy_bin);
    let (status, legacy_body) = post_gap(
        build_app(&legacy_dir),
        Some("Bearer s3cret-token"),
        json!({
            "op": "reserve",
            "domain": "INFRA",
            "title": "external repo reserve against pre-INFRA-2170 chump",
            "external_repo": "repairman29/froogle",
            "force": true
        }),
    )
    .await;
    assert_eq!(
        status,
        StatusCode::ACCEPTED,
        "legacy binary rejecting --mode-d must fall back cleanly: {legacy_body:?}"
    );
    assert_eq!(
        legacy_body.get("gap_id").and_then(|v| v.as_str()),
        Some("INFRA-9811")
    );
    let legacy_calls: Vec<String> = std::fs::read_to_string(&legacy_log)
        .unwrap_or_default()
        .lines()
        .filter(|l| l.starts_with("gap reserve"))
        .map(str::to_string)
        .collect();
    assert_eq!(
        legacy_calls.len(),
        2,
        "expected initial --mode-d attempt + 1 fallback retry without --mode-d, got: {legacy_calls:?}"
    );
    assert!(
        legacy_calls[0].contains("--external-repo repairman29/froogle")
            && legacy_calls[0].contains("--mode-d"),
        "first attempt must include --external-repo and --mode-d: {}",
        legacy_calls[0]
    );
    assert!(
        legacy_calls[1].contains("--external-repo repairman29/froogle")
            && !legacy_calls[1].contains("--mode-d"),
        "fallback retry must keep --external-repo and drop --mode-d: {}",
        legacy_calls[1]
    );

    // (7) Current (post-INFRA-2170) `chump` binary requires `--mode-d` alongside
    //     `--external-repo` and must succeed on the first attempt without retry.
    let modern_dir = dir.join("modern-mode-d");
    std::fs::create_dir_all(&modern_dir).unwrap();
    let modern_log = modern_dir.join("modern-chump.log");
    let modern_bin = modern_dir.join("fake-chump-modern");
    std::fs::write(
        &modern_bin,
        format!(
            r#"#!/bin/sh
echo "$@" >> "{log}"
case "$1 $2" in
  "gap reserve")
    has_ext=0
    has_mode_d=0
    for a in "$@"; do
      [ "$a" = "--external-repo" ] && has_ext=1
      [ "$a" = "--mode-d" ] && has_mode_d=1
    done
    if [ "$has_ext" = "1" ] && [ "$has_mode_d" = "0" ]; then
      echo "chump gap reserve: --external-repo requires a Mode-D marker (--mode-d); refusing" >&2
      exit 2
    fi
    echo "INFRA-9812"
    exit 0
    ;;
  *)
    exit 0
    ;;
esac
"#,
            log = modern_log.display(),
        ),
    )
    .unwrap();
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let mut perms = std::fs::metadata(&modern_bin).unwrap().permissions();
        perms.set_mode(0o755);
        std::fs::set_permissions(&modern_bin, perms).unwrap();
    }
    std::env::set_var("CHUMP_BIN", &modern_bin);
    let (status, modern_body) = post_gap(
        build_app(&modern_dir),
        Some("Bearer s3cret-token"),
        json!({
            "op": "reserve",
            "domain": "INFRA",
            "title": "external repo reserve against post-INFRA-2170 chump",
            "external_repo": "repairman29/froogle",
            "force": true
        }),
    )
    .await;
    assert_eq!(
        status,
        StatusCode::ACCEPTED,
        "modern binary requiring --mode-d must succeed on first attempt: {modern_body:?}"
    );
    assert_eq!(
        modern_body.get("gap_id").and_then(|v| v.as_str()),
        Some("INFRA-9812")
    );
    let modern_calls: Vec<String> = std::fs::read_to_string(&modern_log)
        .unwrap_or_default()
        .lines()
        .filter(|l| l.starts_with("gap reserve"))
        .map(str::to_string)
        .collect();
    assert_eq!(
        modern_calls.len(),
        1,
        "modern binary should succeed in 1 reserve attempt: {modern_calls:?}"
    );
    assert!(
        modern_calls[0].contains("--external-repo repairman29/froogle")
            && modern_calls[0].contains("--mode-d"),
        "modern reserve must pass --external-repo and --mode-d: {}",
        modern_calls[0]
    );

    std::env::remove_var(BATPHONE_TOKEN_ENV);
    std::env::remove_var("CHUMP_BIN");
    let _ = std::fs::remove_dir_all(&dir);
}
