//! Test-only guards against process-global state leaking between tests.
//!
//! `cargo test` runs the whole binary in one process, so a test that leaves an
//! env var or a global map dirty changes the outcome of whichever test runs next.
//!
//! `isolate_state_db`: tests that build a throwaway store under a temp dir must
//! not be redirected by an exported `CHUMP_STATE_DB` (ZERO-WASTE-152).

use std::sync::{Mutex, MutexGuard};

static ENV_LOCK: Mutex<()> = Mutex::new(());

pub struct StateDbIsolation {
    prev: Option<std::ffi::OsString>,
    _lock: MutexGuard<'static, ()>,
}

impl Drop for StateDbIsolation {
    fn drop(&mut self) {
        match self.prev.take() {
            Some(v) => unsafe { std::env::set_var("CHUMP_STATE_DB", v) },
            None => unsafe { std::env::remove_var("CHUMP_STATE_DB") },
        }
    }
}

/// Unset `CHUMP_STATE_DB` for the guard's lifetime so the store resolves under
/// the test's own temp dir.
pub fn isolate_state_db() -> StateDbIsolation {
    let lock = ENV_LOCK.lock().unwrap_or_else(|e| e.into_inner());
    let prev = std::env::var_os("CHUMP_STATE_DB");
    unsafe { std::env::remove_var("CHUMP_STATE_DB") };
    StateDbIsolation { prev, _lock: lock }
}

/// Sets (`Some`) or unsets (`None`) env vars, restoring the previous values on
/// drop, so a panicking assertion cannot leak them into later tests.
///
/// Takes no lock: pair it with `#[serial_test::serial]` on the test.
#[must_use = "the env vars are restored as soon as the guard is dropped"]
pub struct EnvGuard {
    prev: Vec<(String, Option<std::ffi::OsString>)>,
}

impl EnvGuard {
    pub fn new(vars: &[(&str, Option<&std::ffi::OsStr>)]) -> Self {
        let prev = vars
            .iter()
            .map(|(k, _)| (k.to_string(), std::env::var_os(k)))
            .collect();
        for (k, v) in vars {
            apply(k, *v);
        }
        Self { prev }
    }
}

impl Drop for EnvGuard {
    fn drop(&mut self) {
        for (k, v) in self.prev.iter().rev() {
            apply(k, v.as_deref());
        }
    }
}

fn apply(key: &str, value: Option<&std::ffi::OsStr>) {
    match value {
        Some(v) => unsafe { std::env::set_var(key, v) },
        None => unsafe { std::env::remove_var(key) },
    }
}

/// Start a mock LLM server with a closed circuit breaker.
///
/// wiremock pools its listeners, so a "new" server often reuses an earlier
/// test's port, while `local_openai` keeps breaker state per base URL for the
/// life of the process. Without the reset, a test inherits the open circuit.
pub async fn start_mock_llm() -> wiremock::MockServer {
    let mock = wiremock::MockServer::start().await;
    crate::local_openai::record_circuit_success(&mock.uri());
    mock
}

#[test]
#[serial_test::serial]
fn env_guard_restores_previous_values_even_on_panic() {
    const SET: &str = "CHUMP_TEST_ENV_GUARD_SET";
    const UNSET: &str = "CHUMP_TEST_ENV_GUARD_UNSET";
    let _outer = EnvGuard::new(&[(SET, Some("before".as_ref())), (UNSET, None)]);
    let res = std::panic::catch_unwind(|| {
        let _g = EnvGuard::new(&[(SET, None), (UNSET, Some("x".as_ref()))]);
        assert!(std::env::var_os(SET).is_none());
        assert_eq!(std::env::var(UNSET).unwrap(), "x");
        panic!("simulated failing test");
    });
    assert!(res.is_err());
    assert_eq!(std::env::var(SET).unwrap(), "before");
    assert!(std::env::var_os(UNSET).is_none());
}
