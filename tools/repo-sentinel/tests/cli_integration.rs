//! Drives the real binary against real git repositories.
//! Tokens are assembled at run time so this file never contains a token-shaped string.
use std::fs;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::sync::atomic::{AtomicUsize, Ordering};

static N: AtomicUsize = AtomicUsize::new(0);

struct Dir(PathBuf);

impl Drop for Dir {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

impl Dir {
    fn plain() -> Self {
        let id = N.fetch_add(1, Ordering::SeqCst);
        let p = std::env::temp_dir().join(format!("repo-sentinel-{}-{id}", std::process::id()));
        fs::create_dir_all(&p).unwrap();
        Dir(p)
    }

    fn repo() -> Self {
        let d = Self::plain();
        d.git(&["init", "-q"]);
        d
    }

    fn git(&self, args: &[&str]) {
        let out = git_cmd(&self.0).args(args).output().unwrap();
        assert!(out.status.success(), "git {args:?}: {out:?}");
    }

    fn write(&self, name: &str, content: impl AsRef<[u8]>) -> &Self {
        let p = self.0.join(name);
        fs::create_dir_all(p.parent().unwrap()).unwrap();
        fs::write(p, content).unwrap();
        self
    }

    fn run(&self, args: &[&str]) -> (i32, String) {
        run_in(&self.0, args)
    }

    fn rules(&self, args: &[&str]) -> (i32, Vec<String>) {
        let (rc, out) = self.run(&[&["scan", "--json"], args].concat());
        let v: serde_json::Value = serde_json::from_str(&out).unwrap_or_else(|_| panic!("{out}"));
        let found = v["findings"].as_array().unwrap().iter();
        let found = found.map(|f| f["rule_id"].as_str().unwrap().to_string());
        let found = found.filter(|r| r != "gitignore-blindspot" && r != "missing-license");
        (rc, found.collect())
    }
}

fn isolate(c: &mut Command) -> &mut Command {
    c.env("GIT_CONFIG_GLOBAL", "/dev/null")
        .env("GIT_CONFIG_NOSYSTEM", "1")
}

fn git_cmd(dir: &Path) -> Command {
    let mut c = Command::new("git");
    isolate(&mut c)
        .args(["-c", "user.name=t", "-c", "user.email=t@example.invalid"])
        .current_dir(dir);
    c
}

fn run_in(dir: &Path, args: &[&str]) -> (i32, String) {
    let mut c = Command::new(env!("CARGO_BIN_EXE_repo-sentinel"));
    let out = isolate(&mut c)
        .args(args)
        .current_dir(dir)
        .output()
        .unwrap();
    let text = [out.stdout, out.stderr].concat();
    (
        out.status.code().unwrap(),
        String::from_utf8_lossy(&text).into_owned(),
    )
}

fn token() -> String {
    format!("{}_{}", "ghp", "A1b2C3d4E5f6G7h8I9j0K1l2M3n4O5p6Q7r8")
}

fn one(rule: &str) -> (i32, Vec<String>) {
    (1, vec![rule.to_string()])
}

#[test]
fn clean_repo_passes_and_help_works() {
    let d = Dir::repo();
    assert_eq!(d.write("a.txt", "hello\n").rules(&[]), (0, vec![]));
    assert_eq!(d.run(&["--help"]).0, 0);
    assert!(d.run(&["--version"]).1.contains(env!("CARGO_PKG_VERSION")));
}

#[test]
fn usage_and_environment_errors_exit_2() {
    let d = Dir::plain();
    assert_eq!(d.run(&["--staged"]).0, 2);
    assert_eq!(d.run(&["scan", "--nope"]).0, 2);
    assert_eq!(d.run(&["scan", "missing-dir"]).0, 2);
    assert_eq!(d.run(&["scan", "--staged"]).0, 2);
    assert_eq!(d.run(&["harden", "--install-hook"]).0, 2);
}

#[test]
fn human_output_says_where_and_never_prints_the_token() {
    let d = Dir::repo();
    d.write("src/a.txt", format!("x\nkey={}\n", token()));
    for format in [&["scan"][..], &["scan", "--markdown"], &["scan", "--json"]] {
        let (rc, out) = d.run(format);
        assert_eq!(rc, 1);
        assert!(
            out.contains("src/a.txt") && out.contains("github-pat"),
            "{out}"
        );
        assert!(!out.contains(&token()));
    }
    assert!(d.run(&["scan"]).1.contains("src/a.txt:2"));
}

#[test]
fn contents_that_used_to_be_skipped_are_searched() {
    let latin1 = [b"caf\xe9 ".to_vec(), token().into_bytes()].concat();
    let big = format!("{}\n{}\n", "a".repeat(1_200_000), token());
    let second = format!("ghp_{} {}\n", "EXAMPLE".repeat(6), token());
    for content in [latin1, big.into_bytes(), second.into_bytes()] {
        let d = Dir::repo();
        assert_eq!(d.write("a.txt", content).rules(&[]), one("github-pat"));
    }
}

#[test]
fn private_key_is_found_in_an_innocent_file_name() {
    let head = format!("-----BEGIN {} KEY-----", "PRIVATE");
    let d = Dir::repo();
    d.write("deploy.txt", format!("{head}\n{}\n", "MIIa".repeat(16)));
    assert_eq!(d.rules(&[]), one("private-key-block"));
}

#[cfg(unix)]
#[test]
fn symlinks_do_not_stop_the_scan() {
    for git in [true, false] {
        let d = if git { Dir::repo() } else { Dir::plain() };
        std::os::unix::fs::symlink("nope", d.0.join("dangling")).unwrap();
        std::os::unix::fs::symlink(".", d.0.join("loop")).unwrap();
        assert_eq!(d.write("a.txt", token()).rules(&[]), one("github-pat"));
    }
}

#[test]
fn ignored_files_are_quiet_but_tracked_ones_are_not() {
    let d = Dir::repo();
    d.write(".gitignore", ".env\n").write(".env", token());
    assert_eq!(d.rules(&[]), (0, vec![]));
    d.git(&["add", "-f", ".env"]);
    let (rc, rules) = d.rules(&[]);
    assert_eq!((rc, rules.len()), (1, 2), "{rules:?}");
}

#[test]
fn staged_scan_survives_user_diff_settings() {
    let settings = [
        ("color.ui", "always"),
        ("diff.noprefix", "true"),
        ("diff.mnemonicPrefix", "true"),
        ("diff.external", "true"),
    ];
    for (key, value) in settings {
        let d = Dir::repo();
        d.write("dir/a b.txt", token()).git(&["add", "."]);
        d.git(&["config", key, value]);
        let (rc, out) = d.run(&["scan", "--staged"]);
        assert_eq!(rc, 1, "{key}: {out}");
        assert!(out.contains("dir/a b.txt:1"), "{key}: {out}");
    }
}

#[test]
fn staged_scan_reads_files_marked_no_diff() {
    let d = Dir::repo();
    d.write(".gitattributes", "*.lock -diff\n");
    d.write("a.lock", token()).git(&["add", "."]);
    assert_eq!(d.rules(&["--staged"]), one("github-pat"));
}

#[test]
fn staged_content_that_looks_like_a_header_keeps_its_file() {
    let d = Dir::repo();
    d.write("a.txt", format!("++ b/fake.txt\n{}\n", token()));
    d.git(&["add", "."]);
    assert!(d.run(&["scan", "--staged"]).1.contains("a.txt:2"));
}

#[test]
fn staged_scan_works_from_a_subdirectory() {
    let d = Dir::repo();
    d.write("sub/a.txt", token()).git(&["add", "."]);
    assert_eq!(run_in(&d.0.join("sub"), &["scan", "--staged"]).0, 1);
}

#[test]
fn staged_scan_sees_a_real_key_pasted_over_a_placeholder() {
    let (head, d) = (format!("-----BEGIN {} KEY-----", "PRIVATE"), Dir::repo());
    d.write("k.txt", format!("{head}\nREPLACE\n"))
        .git(&["add", "."]);
    d.git(&["commit", "-qm", "x"]);
    d.write("k.txt", format!("{head}\n{}\n", "MIIa".repeat(16)));
    d.git(&["add", "."]);
    assert_eq!(d.rules(&["--staged"]), one("private-key-block"));
    // Once committed, an unrelated edit next to it is not a new leak.
    d.git(&["commit", "-qm", "y"]);
    d.write("k.txt", format!("{head}\n{}\nmore\n", "MIIa".repeat(16)));
    d.git(&["add", "."]);
    assert_eq!(d.rules(&["--staged"]), (0, vec![]));
}

#[test]
fn staged_scan_is_not_narrowed_or_misplaced_by_user_settings() {
    let d = Dir::repo();
    let numbers = |changed: &[usize]| -> String {
        let line = |i| format!("{i}{}\n", if changed.contains(&i) { "x" } else { "" });
        (0..60).map(line).collect()
    };
    d.write("a.txt", numbers(&[])).write("b.txt", "1\n\n");
    d.write("sub/x", "1").git(&["add", "."]);
    d.git(&["commit", "-qm", "x"]);
    d.write("a.txt", numbers(&[2, 40]));
    d.write("b.txt", format!("1\n\n{}\n", token()));
    d.git(&["add", "."]);
    for (key, value) in [
        ("diff.relative", "true"),
        ("diff.interHunkContext", "99"),
        ("diff.suppressBlankEmpty", "true"),
    ] {
        d.git(&["config", key, value]);
        let (rc, out) = run_in(&d.0.join("sub"), &["scan", "--staged"]);
        assert!(rc == 1 && out.contains("b.txt:3"), "{key}: {out}");
    }
}

#[test]
fn tracked_files_missing_from_disk_are_read_from_the_index() {
    let d = Dir::repo();
    // Binary means a NUL in the first 8 KB, on disk or not.
    let late_nul = format!("{}\n{}\n\0", "a".repeat(10_000), token());
    d.write("a.txt", token()).write("b/c.txt", late_nul);
    d.git(&["add", "."]);
    fs::remove_file(d.0.join("a.txt")).unwrap();
    fs::create_dir(d.0.join("a.txt")).unwrap();
    fs::remove_dir_all(d.0.join("b")).unwrap();
    assert_eq!(d.rules(&[]), (1, vec!["github-pat".to_string(); 2]));
}

#[cfg(target_os = "linux")]
#[test]
fn a_file_name_that_is_not_utf8_is_still_scanned() {
    use std::os::unix::ffi::OsStrExt;
    let d = Dir::repo();
    let name = std::ffi::OsStr::from_bytes(b"caf\xe9.txt");
    fs::write(d.0.join(name), token()).unwrap();
    assert_eq!(d.rules(&[]), one("github-pat"));
    d.git(&["add", "."]);
    assert_eq!(d.rules(&[]), one("github-pat"));
}

#[test]
fn a_bare_repository_is_refused_not_passed() {
    let d = Dir::plain();
    d.git(&["init", "-q", "--bare"]);
    assert_eq!(d.run(&["scan"]).0, 2);
}

#[test]
fn portfolio_has_no_silent_limit() {
    let root = Dir::plain();
    for i in 0..51 {
        fs::create_dir_all(root.0.join(format!("r{i:02}/.git"))).unwrap();
    }
    let (_, out) = run_in(&root.0, &["portfolio", ".", "--json"]);
    let v: serde_json::Value = serde_json::from_str(&out).unwrap();
    assert_eq!(v["repos_scanned"], 51);
}

#[test]
fn removing_a_leaked_file_is_not_blocked() {
    let d = Dir::repo();
    d.write(".env", "A=1\n").git(&["add", "."]);
    assert_eq!(d.rules(&["--staged"]), one("leak-env-file"));
    d.git(&["commit", "-qm", "x"]);
    d.git(&["rm", "-q", "--cached", ".env"]);
    assert_eq!(d.rules(&["--staged"]), (0, vec![]));
}

#[test]
fn a_broken_repository_is_an_error_not_a_pass() {
    let d = Dir::repo();
    d.write("a.txt", token()).git(&["add", "."]);
    d.write(".git/index", "junk");
    assert_eq!(d.run(&["scan", "--staged"]).0, 2);
    assert_eq!(d.run(&["scan"]).0, 2);
}

#[test]
fn harden_reports_by_default_then_applies_once() {
    let d = Dir::repo();
    d.write(".gitignore", "mine");
    d.run(&["harden"]);
    assert_eq!(fs::read(d.0.join(".gitignore")).unwrap(), b"mine");
    assert_eq!(d.run(&["harden", "--apply"]).0, 0);
    let first = fs::read_to_string(d.0.join(".gitignore")).unwrap();
    assert!(first.starts_with("mine\n") && first.contains("\n.env*\n"));
    d.run(&["harden", "--apply"]);
    assert_eq!(fs::read_to_string(d.0.join(".gitignore")).unwrap(), first);
}

#[test]
fn harden_never_replaces_an_existing_hook() {
    let d = Dir::repo();
    d.write(".git/hooks/pre-commit", "#!/bin/sh\necho mine\n");
    let (rc, out) = d.run(&["harden", "--apply", "--install-hook"]);
    assert_eq!(rc, 2, "{out}");
    let hook = fs::read_to_string(d.0.join(".git/hooks/pre-commit")).unwrap();
    assert!(hook.contains("echo mine"));
    assert!(!d.0.join(".gitignore").exists(), "refused before any write");
}

#[test]
fn harden_refuses_a_shared_hooks_directory() {
    let (d, shared) = (Dir::repo(), Dir::plain());
    d.git(&["config", "core.hooksPath", shared.0.to_str().unwrap()]);
    assert_eq!(d.run(&["harden", "--apply", "--install-hook"]).0, 2);
    assert!(!shared.0.join("pre-commit").exists());
}

#[cfg(unix)]
#[test]
fn installed_hook_blocks_a_real_commit_in_a_linked_worktree() {
    let (d, parent) = (Dir::repo(), Dir::plain());
    d.git(&["commit", "-q", "--allow-empty", "-m", "x"]);
    let wt = parent.0.join("wt");
    d.git(&["worktree", "add", "-q", "-b", "w", wt.to_str().unwrap()]);
    let (rc, out) = run_in(&wt, &["harden", "--apply", "--install-hook"]);
    assert_eq!(rc, 0, "{out}");

    let bin = Path::new(env!("CARGO_BIN_EXE_repo-sentinel"));
    let path = format!(
        "{}:{}",
        bin.parent().unwrap().display(),
        std::env::var("PATH").unwrap()
    );
    let commit = |content: &str| {
        fs::write(wt.join("a.txt"), content).unwrap();
        assert!(git_cmd(&wt).args(["add", "."]).status().unwrap().success());
        let mut c = git_cmd(&wt);
        let c = c.args(["commit", "-qm", "y"]).env("PATH", &path);
        c.output().unwrap().status.success()
    };
    assert!(!commit(&token()));
    assert!(commit("clean\n"));
}

#[test]
fn portfolio_reports_broken_and_unscanned_repositories() {
    let root = Dir::plain();
    for (name, content) in [("a", "hi".to_string()), ("b", token()), ("c", "hi".into())] {
        root.write(&format!("{name}/f.txt"), content);
        root.git(&["init", "-q", name]);
    }
    root.write("a/.git/HEAD", "junk");
    let (rc, out) = run_in(&root.0, &["portfolio", ".", "--max-repos", "2", "--json"]);
    let v: serde_json::Value = serde_json::from_str(&out).unwrap();
    assert_eq!(rc, 1);
    assert!(v["repos"][0]["error"].is_string(), "{out}");
    assert_eq!(v["repos"][1]["counts"]["critical"], 1);
    assert_eq!(v["repos_not_scanned"], 1);
}
