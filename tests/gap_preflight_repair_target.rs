//! RESILIENT-2237 — drive the REAL `chump gap preflight` open-PR gate
//! (CREDIBLE-1613) with the real binary against a seeded, isolated gap store
//! and a fake `gh`, and pin its EXIT CODES:
//!
//!   * no repair target            → exit 1 (refused, names the open PR)
//!   * `--repair-pr <that PR>`     → exit 0 (admitted, RESILIENT-2237)
//!   * `--repair-of <that branch>` → exit 0
//!   * target names a DIFFERENT PR → exit 1 ("not the repair target")
//!   * a second open gap_prs row for another PR → exit 1 even when the
//!     first row IS the target (every open row is checked)
//!
//! Why: the organ review of #6024 found the decision helper was unit-tested
//! but the CLI branch that turns the flags into an exit code was not — a
//! "replace the admit call with `true`" mutant and a "swap the flag names"
//! mutant both survived. This test kills both: the first opens the gate for
//! the no-target and wrong-target runs; the second silently refuses the
//! matching runs.
//!
//! Run: cargo test --test gap_preflight_repair_target
use std::fs;
use std::path::Path;
use std::process::{Command, Output};
use tempfile::TempDir;

const PR: u64 = 5473;
const OTHER_PR: i64 = 5474;

fn chump_bin() -> &'static str {
    env!("CARGO_BIN_EXE_chump")
}

fn init_repo(dir: &Path) {
    let run_git = |args: &[&str]| {
        let st = Command::new("git")
            .arg("-C")
            .arg(dir)
            .args(args)
            .status()
            .expect("spawn git");
        assert!(st.success(), "git {args:?} failed");
    };
    run_git(&["init", "--quiet", "-b", "main"]);
    run_git(&["config", "user.email", "resilient-2237@test.invalid"]);
    run_git(&["config", "user.name", "resilient-2237-test"]);
    fs::write(dir.join("README.md"), "resilient-2237 fixture\n").expect("write README");
    run_git(&["add", "README.md"]);
    run_git(&["commit", "-q", "-m", "init"]);
}

/// A fake `gh` whose `pr list` reports exactly one OPEN PR for the gap on the
/// gap's branch, so the gate's gh fallback finds it before any gap_prs row
/// exists.
fn write_fake_gh(bin_dir: &Path, branch: &str) {
    fs::create_dir_all(bin_dir).expect("mkdir fakebin");
    let script = format!(
        "#!/bin/sh\ncase \"$1 $2\" in\n\
         'pr list') printf '%s\\n' '[{{\"number\":{PR},\"title\":\"fixture\",\"headRefName\":\"{branch}\",\"headRefOid\":\"deadbeefdeadbeefdeadbeefdeadbeefdeadbeef\"}}]' ;;\n\
         *) printf '%s\\n' '[]' ;;\n\
         esac\nexit 0\n",
    );
    let path = bin_dir.join("gh");
    fs::write(&path, script).expect("write fake gh");
    use std::os::unix::fs::PermissionsExt as _;
    let mut perms = fs::metadata(&path).expect("stat fake gh").permissions();
    perms.set_mode(0o755);
    fs::set_permissions(&path, perms).expect("chmod fake gh");
}

fn run_preflight(repo: &Path, bin_dir: &Path, gap: &str, extra: &[&str]) -> Output {
    let path = format!(
        "{}:{}",
        bin_dir.display(),
        std::env::var("PATH").unwrap_or_default()
    );
    Command::new(chump_bin())
        .args(["gap", "preflight", gap])
        .args(extra)
        .current_dir(repo)
        .env("PATH", path)
        .env("CHUMP_REPO", repo)
        .env("CHUMP_STATE_DB", repo.join(".chump").join("state.db"))
        .env("CHUMP_AMBIENT_NATS", "0")
        .env("CHUMP_PREFLIGHT_NO_SUGGEST", "1")
        .env_remove("CHUMP_CLAIM_ALLOW_DUPLICATE_PR")
        .env_remove("CHUMP_SESSION_ID")
        // the fake gh on PATH must be the one the gate runs (CI may set CHUMP_GH_BIN)
        .env_remove("CHUMP_GH_BIN")
        // ambient events go under the tempdir, never an inherited fleet log
        .env_remove("CHUMP_AMBIENT_LOG")
        .output()
        .expect("spawn chump gap preflight")
}

fn text(o: &Output) -> String {
    format!(
        "{}\n{}",
        String::from_utf8_lossy(&o.stdout),
        String::from_utf8_lossy(&o.stderr)
    )
}

#[test]
fn preflight_admits_only_the_named_repair_target() {
    let tmp = TempDir::new().expect("tempdir");
    let repo = tmp.path().join("repo");
    fs::create_dir_all(&repo).expect("mkdir repo");
    init_repo(&repo);

    // Seed the isolated store with one open gap (P3: no outcome/evidence gates).
    // `GapStore::open` resolves the db through CHUMP_STATE_DB FIRST (INFRA-8190),
    // so a shell that exports it (every fleet node does) would otherwise make
    // this seed land in the REAL store (CREDIBLE-1715) while the child reads
    // the tempdir one. Pin the test process to the same tempdir path the child
    // gets; this test binary runs this one test, so no sibling races the env.
    let state_db = repo.join(".chump").join("state.db");
    std::env::set_var("CHUMP_STATE_DB", &state_db);
    assert_eq!(
        chump_gap_store::GapStore::db_path(&repo),
        state_db,
        "seed store must resolve to the tempdir, never the real store"
    );
    let store = chump_gap_store::GapStore::open(&repo).expect("open store");
    let gap = store
        .reserve(
            "CREDIBLE",
            "RESILIENT-2237 preflight repair-target fixture",
            "P3",
            "xs",
        )
        .expect("reserve gap");
    let branch = format!("claude/{}", gap.to_ascii_lowercase());
    let bin = tmp.path().join("bin");
    write_fake_gh(&bin, &branch);

    // 1. No target: the CREDIBLE-1613 gate refuses and names the open PR.
    let out = run_preflight(&repo, &bin, &gap, &[]);
    let t = text(&out);
    assert_eq!(out.status.code(), Some(1), "no-target run must exit 1: {t}");
    assert!(
        t.contains(&format!("open PR #{PR}")),
        "refusal names the PR: {t}"
    );
    assert!(t.contains("CREDIBLE-1613"), "refusal cites the gate: {t}");
    assert!(
        !t.contains("RESILIENT-2237"),
        "no-target run must not be admitted: {t}"
    );

    // 2. Target by number: admitted, exit 0.
    let out = run_preflight(&repo, &bin, &gap, &["--repair-pr", &PR.to_string()]);
    let t = text(&out);
    assert_eq!(
        out.status.code(),
        Some(0),
        "--repair-pr {PR} must exit 0: {t}"
    );
    assert!(
        t.contains(&format!("repair of open PR #{PR}")) && t.contains("RESILIENT-2237"),
        "admit line printed: {t}"
    );

    // 3. Target by head branch (flags in the other order, number absent): admitted.
    let out = run_preflight(&repo, &bin, &gap, &["--repair-of", &branch]);
    let t = text(&out);
    assert_eq!(
        out.status.code(),
        Some(0),
        "--repair-of {branch} must exit 0: {t}"
    );

    // 4. Wrong target (different PR number AND branch): refused, says so.
    let out = run_preflight(
        &repo,
        &bin,
        &gap,
        &["--repair-pr", "9999", "--repair-of", "claude/not-this-one"],
    );
    let t = text(&out);
    assert_eq!(out.status.code(), Some(1), "wrong target must exit 1: {t}");
    assert!(
        t.contains("not the repair target"),
        "refusal explains the mismatch: {t}"
    );
    assert!(
        t.contains("--repair-pr 9999"),
        "refusal echoes the target: {t}"
    );

    // 5. Swapped flags (mutant: parser reads the wrong flag): the number lands
    // in --repair-of and the branch in --repair-pr → neither matches → refused.
    let out = run_preflight(
        &repo,
        &bin,
        &gap,
        &["--repair-of", &PR.to_string(), "--repair-pr", &branch],
    );
    let t = text(&out);
    assert_eq!(
        out.status.code(),
        Some(1),
        "swapped flags must not admit: {t}"
    );

    // 6. A second OPEN gap_prs row for a different PR blocks even when the
    // TARGET is the newest row. `list_prs_for_gap` orders by opened_at DESC and
    // opened_at is whole seconds, so the ordering is pinned explicitly instead
    // of by timing: the target row is forced newest (+100s) and the other open
    // row older (-100s). A revert to "first open row only" picks the target
    // here and admits; this step kills that mutant.
    store
        .link_pr(&gap, OTHER_PR, "cafebabecafebabecafebabecafebabecafebabe")
        .expect("link a second open PR");
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .expect("clock")
        .as_secs() as i64;
    let conn = store.conn_for_test();
    conn.execute(
        "UPDATE gap_prs SET opened_at = ?1 WHERE gap_id = ?2 AND pr_number = ?3",
        rusqlite::params![now + 100, gap, PR as i64],
    )
    .expect("make the target row newest");
    conn.execute(
        "UPDATE gap_prs SET opened_at = ?1 WHERE gap_id = ?2 AND pr_number = ?3",
        rusqlite::params![now - 100, gap, OTHER_PR],
    )
    .expect("make the other row older");
    let ordered: Vec<i64> = store
        .list_prs_for_gap(&gap)
        .expect("list rows")
        .into_iter()
        .filter(|r| r.state.eq_ignore_ascii_case("open"))
        .map(|r| r.pr_number)
        .collect();
    assert_eq!(
        ordered,
        vec![PR as i64, OTHER_PR],
        "fixture: the target row must come back first (newest)"
    );
    let out = run_preflight(&repo, &bin, &gap, &["--repair-pr", &PR.to_string()]);
    let t = text(&out);
    assert_eq!(
        out.status.code(),
        Some(1),
        "a different open PR must still block even when the target row is newest: {t}"
    );
    assert!(
        t.contains(&format!("open PR #{OTHER_PR}")),
        "refusal names the OTHER open PR: {t}"
    );

    // 7. Once that other PR is no longer open, only OPEN rows count: admitted again.
    conn.execute(
        "UPDATE gap_prs SET state = 'merged' WHERE gap_id = ?1 AND pr_number = ?2",
        rusqlite::params![gap, OTHER_PR],
    )
    .expect("close the other PR");
    let out = run_preflight(&repo, &bin, &gap, &["--repair-pr", &PR.to_string()]);
    let t = text(&out);
    assert_eq!(
        out.status.code(),
        Some(0),
        "non-open rows must not block: {t}"
    );
}
