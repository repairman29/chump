//! RESILIENT-314 — pin the EXIT CODE of the real `chump gap sync --push` when
//! docs/gaps holds a different gap under the same ID:
//!
//!   * `--check --json`                         → exit 1, `kind == "id-collision"`
//!   * `--push` (plain, `--json`, `--dry-run`)  → exit 1, ID named, file untouched
//!   * `--push` with no collision               → exit 0, YAML written
//!
//! The library test only proves `collision_ids` is filled in; without this one,
//! deleting the CLI's `exit(1)` goes unnoticed and callers read a refused push
//! as success.
//!
//! Run: cargo test --test gap_sync_push_collision_exit
use std::fs;
use std::path::Path;
use std::process::{Command, Output};
use tempfile::TempDir;

fn run_sync(repo: &Path, args: &[&str]) -> Output {
    Command::new(env!("CARGO_BIN_EXE_chump"))
        .args(["gap", "sync"])
        .args(args)
        .current_dir(repo)
        .env("CHUMP_REPO", repo)
        .env("CHUMP_HOME", repo)
        .env("HOME", repo)
        .env("CHUMP_STATE_DB", repo.join(".chump/state.db"))
        .env("CHUMP_AMBIENT_NATS", "0")
        .env_remove("CHUMP_AMBIENT_LOG")
        .env_remove("CHUMP_GAP_SERVER")
        .env_remove("CHUMP_GAP_SERVER_MODE")
        .env_remove("CHUMP_STORE_API_URL")
        .env_remove("CHUMP_GAP_API_URL")
        .env_remove("CHUMP_GAP_URL")
        .output()
        .expect("spawn chump gap sync")
}

#[test]
fn push_exits_1_on_id_collision_and_0_without_one() {
    let tmp = TempDir::new().expect("tempdir");
    let repo = tmp.path();
    let st = Command::new("git")
        .args(["init", "--quiet", "-b", "main"])
        .current_dir(repo)
        .env("GIT_CONFIG_GLOBAL", "/dev/null")
        .env("GIT_CONFIG_SYSTEM", "/dev/null")
        .status()
        .expect("spawn git");
    assert!(st.success());

    // GapStore::open reads CHUMP_STATE_DB first, so pin this process to the
    // tempdir too: a fleet node exports it and the seed would hit the real
    // store. This binary runs this one test, so nothing races the env.
    let state_db = repo.join(".chump/state.db");
    std::env::set_var("CHUMP_STATE_DB", &state_db);
    std::env::set_var("CHUMP_RESERVE_SCAN_OPEN_PRS", "0");
    std::env::set_var("CHUMP_RESERVE_GIT_HISTORY_CHECK", "0");
    std::env::set_var("CHUMP_RESERVE_FETCH_ORIGIN", "0");
    assert_eq!(chump_gap_store::GapStore::db_path(repo), state_db);
    let gap = chump_gap_store::GapStore::open(repo)
        .expect("open store")
        .reserve(
            "RESILIENT",
            "dispatch headless backend dead, unknown option",
            "P3",
            "xs",
        )
        .expect("reserve gap");

    let gaps_dir = repo.join("docs/gaps");
    fs::create_dir_all(&gaps_dir).expect("mkdir docs/gaps");
    let yaml = gaps_dir.join(format!("{gap}.yaml"));
    let other = format!(
        "- id: {gap}\n  domain: RESILIENT\n  title: self-host Supabase on cuphead\n  status: done\n"
    );
    fs::write(&yaml, &other).expect("write yaml");

    // --check --json reports id-collision and exits 1.
    let check_out = run_sync(repo, &["--check", "--json"]);
    assert_eq!(
        check_out.status.code(),
        Some(1),
        "--check --json must exit 1 on collision: {}",
        String::from_utf8_lossy(&check_out.stderr)
    );
    let check_doc: serde_json::Value =
        serde_json::from_slice(&check_out.stdout).expect("valid --check --json stdout");
    assert_eq!(check_doc["entries"][0]["gap_id"], serde_json::json!(gap));
    assert_eq!(
        check_doc["entries"][0]["kind"],
        serde_json::json!("id-collision")
    );

    // --push (plain, --json, --dry-run) must exit 1, name the ID, and leave YAML untouched.
    for extra in [&[][..], &["--json"], &["--dry-run"]] {
        let mut args = vec!["--push"];
        args.extend_from_slice(extra);
        let out = run_sync(repo, &args);
        let err = String::from_utf8_lossy(&out.stderr);
        assert_eq!(out.status.code(), Some(1), "{extra:?} must exit 1: {err}");
        assert!(
            err.contains("ID COLLISION") && err.contains(&gap),
            "{extra:?} must name the ID: {err}"
        );
        if extra.contains(&"--json") {
            let doc: serde_json::Value =
                serde_json::from_slice(&out.stdout).expect("valid --push --json stdout");
            assert_eq!(doc["collision_ids"], serde_json::json!([gap]));
            assert_eq!(doc["updated"], serde_json::json!(0));
        }
        assert_eq!(fs::read_to_string(&yaml).unwrap(), other, "{extra:?}");
    }

    // The documented way out: delete the YAML, push again, the store wins.
    fs::remove_file(&yaml).expect("rm yaml");
    let out = run_sync(repo, &["--push"]);
    let err = String::from_utf8_lossy(&out.stderr);
    assert_eq!(out.status.code(), Some(0), "clean push must exit 0: {err}");
    assert!(fs::read_to_string(&yaml).unwrap().contains("headless"));
}
