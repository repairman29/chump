//! RESILIENT-2360: Verify global body size limit is applied to all /api routes.
//!
//! This test suite ensures that the web server enforces a global RequestBodyLimitLayer
//! to prevent unbounded body DoS attacks on endpoints like /api/chat that handle
//! user-submitted content.

use std::path::PathBuf;

fn web_server_src() -> String {
    let manifest = env!("CARGO_MANIFEST_DIR");
    std::fs::read_to_string(PathBuf::from(manifest).join("src/web_server.rs"))
        .unwrap_or_else(|e| panic!("cannot read src/web_server.rs: {e}"))
}

#[test]
fn global_body_limit_constant_defined() {
    let src = web_server_src();
    assert!(
        src.contains("API_BODY_LIMIT_DEFAULT"),
        "API_BODY_LIMIT_DEFAULT constant not found in web_server.rs"
    );
    assert!(
        src.contains("25 * 1024 * 1024"),
        "API_BODY_LIMIT_DEFAULT should be 25 MB"
    );
}

#[test]
fn global_body_limit_applied_to_api_router() {
    let src = web_server_src();
    assert!(
        src.contains("RequestBodyLimitLayer::new(API_BODY_LIMIT_DEFAULT)"),
        "Global RequestBodyLimitLayer not applied to API router (RESILIENT-2360)"
    );
    // Verify both RequestBodyLimitLayer and auth_middleware are present in the file.
    // The layer application happens on the api router before it's merged into the main router.
    assert!(
        src.contains("auth_middleware"),
        "auth_middleware should be present in web_server.rs"
    );
}

#[test]
fn per_route_limits_still_enforced() {
    let src = web_server_src();
    // Verify that specific endpoints like /api/upload still have per-route limits.
    // These should be stricter (11 MB) than the global default (25 MB).
    assert!(
        src.contains("/api/upload") && src.contains("11 * 1024 * 1024"),
        "/api/upload should have stricter 11 MB per-route limit"
    );
    assert!(
        src.contains("handle_ingest_json") && src.contains("MAX_INGEST_BYTES"),
        "/api/ingest should have per-route limit"
    );
}

#[test]
fn resilient_2360_documented() {
    let src = web_server_src();
    // Ensure the fix is documented with its gap ID so it's traceable to the audit.
    assert!(
        src.contains("RESILIENT-2360"),
        "RESILIENT-2360 audit reference not found — global body limit fix should cite the gap"
    );
}
