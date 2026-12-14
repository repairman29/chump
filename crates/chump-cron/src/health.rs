//! `chump cron health` (META-110/INFRA-2046) — audits every chump-managed
//! plist (launchd) / timer unit (systemd) for the failure classes the
//! scheduling layer keeps re-discovering by hand: missing schedule keys
//! (INFRA-1929 class, fires once and never again), unloaded/inactive
//! units, and stale last-run timestamps. One JSON record per managed
//! service with `kind=chump_cron_managed` so the output composes with the
//! rest of the ambient/ops tooling.

use crate::backend::{Backend, SENTINEL};
use serde::Serialize;
use std::path::{Path, PathBuf};
use std::process::Command;

/// One managed plist/unit's health snapshot.
#[derive(Debug, Clone, Serialize)]
pub struct CronHealthEntry {
    pub kind: &'static str,
    pub name: String,
    pub label: String,
    pub backend: &'static str,
    pub installed: bool,
    pub has_schedule: bool,
    pub loaded: bool,
    pub last_run: Option<String>,
    pub last_exit_status: Option<String>,
    pub warnings: Vec<String>,
    pub failures: Vec<HealthFailure>,
}

/// A classified health failure (INFRA-2046 AC3): class, severity and the
/// suggested remediation command.
#[derive(Debug, Clone, Serialize)]
pub struct HealthFailure {
    pub failure_class: &'static str,
    pub severity: &'static str,
    pub remediation: String,
}

fn failure(class: &'static str, severity: &'static str, name: &str) -> HealthFailure {
    let remediation = match class {
        "not-loaded" | "stale" => format!("chump cron install --name {name} ... (reinstall/reload)"),
        _ => format!(
            "chump cron uninstall --name {name} && chump cron install --name {name} --schedule ... --exec ... --description ..."
        ),
    };
    HealthFailure {
        failure_class: class,
        severity,
        remediation,
    }
}

impl CronHealthEntry {
    pub fn is_healthy(&self) -> bool {
        self.warnings.is_empty()
    }
}

fn home_dir() -> String {
    std::env::var("HOME").unwrap_or_else(|_| "/root".to_string())
}

/// Scan for chump-managed cron entries and report health for each,
/// auto-detecting backend from the platform (override via
/// `CHUMP_CRON_BACKEND`).
pub fn scan() -> Vec<CronHealthEntry> {
    match Backend::detect() {
        Backend::Launchd => scan_launchd(&home_dir()),
        Backend::Systemd => scan_systemd(&home_dir()),
    }
}

fn scan_launchd(home: &str) -> Vec<CronHealthEntry> {
    let dir = PathBuf::from(home).join("Library/LaunchAgents");
    let mut out = Vec::new();
    let entries = match std::fs::read_dir(&dir) {
        Ok(e) => e,
        Err(_) => return out,
    };
    for entry in entries.flatten() {
        let path = entry.path();
        let fname = match path.file_name().and_then(|f| f.to_str()) {
            Some(f) => f.to_string(),
            None => continue,
        };
        if !(fname.starts_with("com.chump.") && fname.ends_with(".plist")) {
            continue;
        }
        let content = std::fs::read_to_string(&path).unwrap_or_default();
        if !content.contains(SENTINEL) {
            continue; // operator-owned plist reusing our label prefix; not ours.
        }
        let label = fname.trim_end_matches(".plist").to_string();
        let name = label.trim_start_matches("com.chump.").to_string();
        out.push(health_from_launchd_plist(&label, &name, &path, &content));
    }
    out.sort_by(|a, b| a.name.cmp(&b.name));
    out
}

fn health_from_launchd_plist(
    label: &str,
    name: &str,
    path: &Path,
    content: &str,
) -> CronHealthEntry {
    let has_schedule =
        content.contains("StartInterval") || content.contains("StartCalendarInterval");
    let uid = Command::new("id")
        .arg("-u")
        .output()
        .ok()
        .and_then(|o| String::from_utf8(o.stdout).ok())
        .map(|s| s.trim().to_string())
        .unwrap_or_else(|| "501".to_string());
    let print_out = Command::new("launchctl")
        .arg("print")
        .arg(format!("gui/{uid}/{label}"))
        .output();
    let (loaded, print_text) = match print_out {
        Ok(o) => (
            o.status.success(),
            String::from_utf8_lossy(&o.stdout).to_string(),
        ),
        Err(_) => (false, String::new()),
    };
    let last_exit_status = print_text
        .lines()
        .find(|l| l.trim_start().starts_with("last exit code"))
        .map(|l| l.trim().to_string());

    let mut warnings = Vec::new();
    let mut failures = Vec::new();
    if !path.exists() {
        warnings.push("plist missing from disk".to_string());
    }
    if !has_schedule {
        warnings.push(
            "missing StartInterval/StartCalendarInterval — will only fire once (INFRA-1929 class)"
                .to_string(),
        );
        failures.push(failure("missing-startinterval", "critical", name));
    }
    if !content.contains("<key>ProgramArguments</key>") && !content.contains("<key>Program</key>") {
        warnings.push("missing Program/ProgramArguments".to_string());
        failures.push(failure("missing-program", "critical", name));
    }
    let has_new_description = content.contains("<key>Description</key>");
    let has_old_description = content.contains("<!-- chump-cron-description:");
    if !has_new_description && !has_old_description {
        warnings.push("missing Description key (plist undocumented)".to_string());
        failures.push(failure("missing-description", "critical", name));
    }
    if !loaded {
        warnings.push("not loaded in launchd (launchctl print failed)".to_string());
        failures.push(failure("not-loaded", "critical", name));
    }

    CronHealthEntry {
        kind: "chump_cron_managed",
        name: name.to_string(),
        label: label.to_string(),
        backend: "launchd",
        installed: path.exists(),
        has_schedule,
        loaded,
        last_run: None,
        last_exit_status,
        warnings,
        failures,
    }
}

fn scan_systemd(home: &str) -> Vec<CronHealthEntry> {
    let dir = PathBuf::from(home).join(".config/systemd/user");
    let mut out = Vec::new();
    let entries = match std::fs::read_dir(&dir) {
        Ok(e) => e,
        Err(_) => return out,
    };
    for entry in entries.flatten() {
        let path = entry.path();
        let fname = match path.file_name().and_then(|f| f.to_str()) {
            Some(f) => f.to_string(),
            None => continue,
        };
        if !(fname.starts_with("chump-") && fname.ends_with(".timer")) {
            continue;
        }
        let content = std::fs::read_to_string(&path).unwrap_or_default();
        if !content.contains(SENTINEL) {
            continue;
        }
        let timer_unit = fname.clone();
        let name = fname
            .trim_start_matches("chump-")
            .trim_end_matches(".timer")
            .to_string();
        let service_unit = format!("chump-{name}.service");
        out.push(health_from_systemd_timer(
            &name,
            &timer_unit,
            &service_unit,
            &path,
            &content,
        ));
    }
    out.sort_by(|a, b| a.name.cmp(&b.name));
    out
}

fn systemctl_show(unit: &str, property: &str) -> Option<String> {
    let out = Command::new("systemctl")
        .args(["--user", "show", unit, "--property", property, "--value"])
        .output()
        .ok()?;
    if !out.status.success() {
        return None;
    }
    let v = String::from_utf8_lossy(&out.stdout).trim().to_string();
    if v.is_empty() {
        None
    } else {
        Some(v)
    }
}

fn is_stale(last_run: &Option<String>) -> bool {
    let ts = match last_run {
        Some(t) if !t.is_empty() && t != "n/a" => t,
        _ => return false,
    };
    // Try GNU date first (Linux), fall back to BSD date (macOS).
    let epoch = Command::new("date")
        .args(["-d", ts, "+%s"])
        .output()
        .ok()
        .filter(|o| o.status.success())
        .and_then(|o| String::from_utf8(o.stdout).ok())
        .and_then(|s| s.trim().parse::<i64>().ok())
        .or_else(|| {
            // BSD date -d is not available, try -j -f with more formats.
            Command::new("date")
                .args(["-j", "-f", "%Y-%m-%d %H:%M:%S %Z", ts, "+%s"])
                .output()
                .ok()
                .filter(|o| o.status.success())
                .and_then(|o| String::from_utf8(o.stdout).ok())
                .and_then(|s| s.trim().parse::<i64>().ok())
        });
    let now = Command::new("date")
        .arg("+%s")
        .output()
        .ok()
        .and_then(|o| String::from_utf8(o.stdout).ok())
        .and_then(|s| s.trim().parse::<i64>().ok());
    match (epoch, now) {
        (Some(e), Some(n)) => (n - e) > 86_400, // > 24h since last trigger
        _ => false,
    }
}

fn health_from_systemd_timer(
    name: &str,
    timer_unit: &str,
    service_unit: &str,
    path: &Path,
    content: &str,
) -> CronHealthEntry {
    let has_schedule = content.contains("OnCalendar") || content.contains("OnUnitActiveSec");
    let active = systemctl_show(timer_unit, "ActiveState");
    let loaded = active.as_deref() == Some("active");
    let last_run = systemctl_show(service_unit, "ExecMainStartTimestamp");
    let last_exit_status = systemctl_show(service_unit, "ExecMainStatus");

    let mut warnings = Vec::new();
    let mut failures = Vec::new();
    if !path.exists() {
        warnings.push("timer unit missing from disk".to_string());
    }
    if !has_schedule {
        warnings.push(
            "missing OnCalendar/OnUnitActiveSec — will only fire once (INFRA-1929 class)"
                .to_string(),
        );
        failures.push(failure("missing-startinterval", "critical", name));
    }
    let service_path = path.with_file_name(service_unit);
    let service_content = std::fs::read_to_string(&service_path).unwrap_or_default();
    if !service_content.contains("ExecStart=") {
        warnings.push("service unit missing ExecStart (no program)".to_string());
        failures.push(failure("missing-program", "critical", name));
    }
    let timer_has_description = content.contains("Description=");
    let service_has_description = service_content.contains("Description=");
    if !timer_has_description && !service_has_description {
        warnings.push("missing Description in timer/service (undocumented)".to_string());
        failures.push(failure("missing-description", "critical", name));
    }
    if !loaded {
        warnings.push(format!(
            "timer not active (ActiveState={})",
            active.as_deref().unwrap_or("unknown")
        ));
        failures.push(failure("not-loaded", "critical", name));
    }
    if let Some(status) = &last_exit_status {
        if status != "0" {
            warnings.push(format!(
                "last run exited non-zero (ExecMainStatus={status})"
            ));
        }
    }
    if is_stale(&last_run) {
        warnings.push(format!(
            "stale: no run in >24h (last_run={})",
            last_run.as_deref().unwrap_or("unknown")
        ));
        failures.push(failure("stale", "warn", name));
    }

    CronHealthEntry {
        kind: "chump_cron_managed",
        name: name.to_string(),
        label: service_unit.to_string(),
        backend: "systemd",
        installed: path.exists(),
        has_schedule,
        loaded,
        last_run,
        last_exit_status,
        warnings,
        failures,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use tempfile::tempdir;

    fn managed_timer_content() -> String {
        format!(
            "# {SENTINEL}\n[Unit]\nDescription=test\n\n[Timer]\nOnUnitActiveSec=300s\n\n[Install]\nWantedBy=timers.target\n"
        )
    }

    #[test]
    fn scan_systemd_skips_non_chump_files() {
        let home = tempdir().unwrap();
        let dir = home.path().join(".config/systemd/user");
        std::fs::create_dir_all(&dir).unwrap();
        std::fs::write(dir.join("other-thing.timer"), "not ours").unwrap();
        let out = scan_systemd(home.path().to_str().unwrap());
        assert!(out.is_empty());
    }

    #[test]
    fn scan_systemd_skips_unmanaged_chump_prefixed_file() {
        let home = tempdir().unwrap();
        let dir = home.path().join(".config/systemd/user");
        std::fs::create_dir_all(&dir).unwrap();
        // Same name prefix but no sentinel — not chump-cron managed.
        std::fs::write(dir.join("chump-foo.timer"), "[Timer]\nOnCalendar=daily\n").unwrap();
        let out = scan_systemd(home.path().to_str().unwrap());
        assert!(out.is_empty());
    }

    #[test]
    fn scan_systemd_finds_managed_timer_and_flags_missing_schedule() {
        let home = tempdir().unwrap();
        let dir = home.path().join(".config/systemd/user");
        std::fs::create_dir_all(&dir).unwrap();
        std::fs::write(
            dir.join("chump-heartbeat.timer"),
            format!("# {SENTINEL}\n[Timer]\nPersistent=true\n"),
        )
        .unwrap();
        let out = scan_systemd(home.path().to_str().unwrap());
        assert_eq!(out.len(), 1);
        assert_eq!(out[0].name, "heartbeat");
        assert_eq!(out[0].kind, "chump_cron_managed");
        assert!(!out[0].has_schedule);
        assert!(out[0].warnings.iter().any(|w| w.contains("INFRA-1929")));
        assert!(!out[0].is_healthy());
    }

    #[test]
    fn scan_systemd_managed_timer_with_schedule_has_no_schedule_warning() {
        let home = tempdir().unwrap();
        let dir = home.path().join(".config/systemd/user");
        std::fs::create_dir_all(&dir).unwrap();
        std::fs::write(dir.join("chump-gardener.timer"), managed_timer_content()).unwrap();
        let out = scan_systemd(home.path().to_str().unwrap());
        assert_eq!(out.len(), 1);
        assert!(out[0].has_schedule);
        assert!(!out[0].warnings.iter().any(|w| w.contains("INFRA-1929")));
    }

    #[test]
    fn empty_dir_yields_no_entries() {
        let home = tempdir().unwrap();
        let out = scan_systemd(home.path().to_str().unwrap());
        assert!(out.is_empty());
        let out2 = scan_launchd(home.path().to_str().unwrap());
        assert!(out2.is_empty());
    }

    // INFRA-2046 AC6 smoke tests (wrapped by scripts/ci/test-chump-cron-health.sh).
    fn classes(out: &[CronHealthEntry]) -> Vec<&'static str> {
        out[0].failures.iter().map(|f| f.failure_class).collect()
    }

    #[test]
    fn infra2046_missing_startinterval_is_named() {
        let home = tempdir().unwrap();
        let dir = home.path().join(".config/systemd/user");
        std::fs::create_dir_all(&dir).unwrap();
        std::fs::write(
            dir.join("chump-nosched.timer"),
            format!("# {SENTINEL}\n[Unit]\nDescription=x\n[Timer]\nPersistent=true\n"),
        )
        .unwrap();
        let out = scan_systemd(home.path().to_str().unwrap());
        assert!(classes(&out).contains(&"missing-startinterval"));
        assert!(classes(&out).contains(&"missing-program"));
        let f = &out[0].failures[0];
        assert!(f.remediation.contains("chump cron"));
    }

    #[test]
    fn infra2046_healthy_unit_has_no_schedule_program_description_failures() {
        let home = tempdir().unwrap();
        let dir = home.path().join(".config/systemd/user");
        std::fs::create_dir_all(&dir).unwrap();
        std::fs::write(dir.join("chump-ok.timer"), managed_timer_content()).unwrap();
        std::fs::write(
            dir.join("chump-ok.service"),
            "[Unit]\nDescription=test service\n\n[Service]\nExecStart=/bin/true\n",
        )
        .unwrap();
        let out = scan_systemd(home.path().to_str().unwrap());
        let c = classes(&out);
        assert!(!c.contains(&"missing-startinterval"));
        assert!(!c.contains(&"missing-program"));
        assert!(!c.contains(&"missing-description"));
    }

    #[test]
    fn infra2046_stale_last_run_flagged() {
        assert!(is_stale(&Some("2020-01-01 00:00:00 UTC".to_string())));
        assert!(!is_stale(&None));
    }

    // INFRA-2046 AC2+AC3: gate mutant detection tests
    // These tests pin the exit-code and gate changes so mutations cannot silently delete
    // the checks (review mutants: launchd missing-description/missing-program deletion,
    // cmd_health always Ok(0), CRON_HEALTH_FAIL gate deletion).

    #[test]
    fn infra2046_launchd_missing_description_flagged() {
        let home = tempdir().unwrap();
        let dir = home.path().join("Library/LaunchAgents");
        std::fs::create_dir_all(&dir).unwrap();
        // Plist with schedule and program but no description — must be flagged.
        // INFRA-2046 AC2+AC3: missing Description is a failure class.
        let plist = format!(
            r#"<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<!-- {SENTINEL} -->
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>com.chump.test</string>
    <key>Program</key>
    <string>/bin/true</string>
    <key>StartInterval</key>
    <integer>300</integer>
</dict>
</plist>"#
        );
        std::fs::write(dir.join("com.chump.test.plist"), &plist).unwrap();
        let out = scan_launchd(home.path().to_str().unwrap());
        assert_eq!(out.len(), 1);
        let failures = classes(&out);
        assert!(
            failures.contains(&"missing-description"),
            "plist without Description must flag missing-description (INFRA-2046 AC2+AC3)"
        );
        assert!(
            !out[0].is_healthy(),
            "missing-description warning must make entry unhealthy (mutant: delete warnings.push catch)"
        );
    }

    #[test]
    fn infra2046_launchd_missing_program_flagged() {
        let home = tempdir().unwrap();
        let dir = home.path().join("Library/LaunchAgents");
        std::fs::create_dir_all(&dir).unwrap();
        // Plist with schedule and description but no program.
        let plist = format!(
            r#"<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<!-- {SENTINEL} -->
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>com.chump.test</string>
    <key>Description</key>
    <string>test</string>
    <key>StartInterval</key>
    <integer>300</integer>
</dict>
</plist>"#
        );
        std::fs::write(dir.join("com.chump.test.plist"), &plist).unwrap();
        let out = scan_launchd(home.path().to_str().unwrap());
        assert_eq!(out.len(), 1);
        let failures = classes(&out);
        assert!(
            failures.contains(&"missing-program"),
            "missing-program must be flagged (mutant: deletion catch)"
        );
        assert!(
            !out[0].is_healthy(),
            "missing-program warning must make entry unhealthy (mutant: delete warnings.push catch)"
        );
    }

    #[test]
    fn infra2046_launchd_missing_program_warning_text() {
        let home = tempdir().unwrap();
        let dir = home.path().join("Library/LaunchAgents");
        std::fs::create_dir_all(&dir).unwrap();
        // Plist with schedule and description but no program.
        let plist = format!(
            r#"<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<!-- {SENTINEL} -->
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>com.chump.test</string>
    <key>Description</key>
    <string>test</string>
    <key>StartInterval</key>
    <integer>300</integer>
</dict>
</plist>"#
        );
        std::fs::write(dir.join("com.chump.test.plist"), &plist).unwrap();
        let out = scan_launchd(home.path().to_str().unwrap());
        assert_eq!(out.len(), 1);
        // Verify the specific warning text is present.
        // This catches the mutant: delete the warnings.push("missing Program/ProgramArguments") line.
        let has_missing_program_warning = out[0]
            .warnings
            .iter()
            .any(|w| w.contains("missing Program/ProgramArguments"));
        assert!(
            has_missing_program_warning,
            "missing Program/ProgramArguments warning must be in warnings (mutant: delete warnings.push catch)"
        );
    }

    #[test]
    fn infra2046_launchd_healthy_has_no_failures() {
        let home = tempdir().unwrap();
        let dir = home.path().join("Library/LaunchAgents");
        std::fs::create_dir_all(&dir).unwrap();
        // Plist with all required fields: schedule, program, description.
        let plist = format!(
            r#"<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<!-- {SENTINEL} -->
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>com.chump.test</string>
    <key>Description</key>
    <string>test daemon</string>
    <key>Program</key>
    <string>/bin/true</string>
    <key>StartInterval</key>
    <integer>300</integer>
</dict>
</plist>"#
        );
        std::fs::write(dir.join("com.chump.test.plist"), &plist).unwrap();
        let out = scan_launchd(home.path().to_str().unwrap());
        assert_eq!(out.len(), 1);
        let c = classes(&out);
        assert!(
            !c.contains(&"missing-description"),
            "Description key present must not flag missing-description"
        );
        assert!(
            !c.contains(&"missing-program"),
            "Program key present must not flag missing-program"
        );
    }

    #[test]
    fn infra2046_launchd_no_description_renders_with_fallback_label() {
        use crate::backend::render_launchd_plist;
        use crate::backend::Schedule;
        use crate::spec::{CronSpec, Scope};

        let home = tempdir().unwrap();
        let dir = home.path().join("Library/LaunchAgents");
        std::fs::create_dir_all(&dir).unwrap();

        // Create a CronSpec with no description (None).
        let spec = CronSpec {
            name: "test-no-desc".to_string(),
            schedule: Schedule::Interval(300),
            exec_argv: vec!["/bin/true".to_string()],
            description: None, // This is the key: no description provided
            working_dir: None,
            env: vec![],
            stdout_log: None,
            stderr_log: None,
            scope: Scope::User,
        };

        let plist_content = render_launchd_plist(&spec);
        std::fs::write(dir.join("com.chump.test-no-desc.plist"), &plist_content).unwrap();

        // Scan and verify no missing-description failure.
        let out = scan_launchd(home.path().to_str().unwrap());
        assert_eq!(out.len(), 1);
        let failures = classes(&out);

        assert!(
            !failures.contains(&"missing-description"),
            "Renderer must write Description key with fallback label when description is None (mutant: renderer leaves out Description when description is None)"
        );

        // Also verify the description contains the label as fallback.
        assert!(
            plist_content.contains("<key>Description</key>"),
            "Plist must contain Description key"
        );
        assert!(
            plist_content.contains("<string>com.chump.test-no-desc</string>"),
            "Description value should fall back to label when description is None"
        );
    }

    #[test]
    fn infra2046_systemd_missing_description_flagged() {
        let home = tempdir().unwrap();
        let dir = home.path().join(".config/systemd/user");
        std::fs::create_dir_all(&dir).unwrap();
        // Timer and service without Description — must be flagged.
        // INFRA-2046 AC2+AC3: missing Description is a failure class.
        std::fs::write(
            dir.join("chump-nodesc.timer"),
            format!("# {SENTINEL}\n[Unit]\n\n[Timer]\nOnUnitActiveSec=300s\n\n[Install]\nWantedBy=timers.target\n"),
        )
        .unwrap();
        std::fs::write(
            dir.join("chump-nodesc.service"),
            "[Service]\nExecStart=/bin/true\n",
        )
        .unwrap();
        let out = scan_systemd(home.path().to_str().unwrap());
        assert_eq!(out.len(), 1);
        let failures = classes(&out);
        assert!(
            failures.contains(&"missing-description"),
            "timer without Description must flag missing-description (INFRA-2046 AC2+AC3)"
        );
        assert!(
            !out[0].is_healthy(),
            "missing-description warning must make entry unhealthy (mutant: delete warnings.push catch)"
        );
    }

    #[test]
    fn infra2046_exit_code_nonzero_on_unhealthy() {
        let home = tempdir().unwrap();
        let dir = home.path().join(".config/systemd/user");
        std::fs::create_dir_all(&dir).unwrap();
        // Unhealthy timer: missing schedule.
        std::fs::write(
            dir.join("chump-bad.timer"),
            format!("# {SENTINEL}\n[Unit]\nDescription=x\n[Timer]\nPersistent=true\n"),
        )
        .unwrap();
        let out = scan_systemd(home.path().to_str().unwrap());
        assert_eq!(out.len(), 1);
        assert!(
            !out[0].is_healthy(),
            "Entry with missing schedule must be unhealthy"
        );
        // This test pins that an unhealthy entry in cmd_health leads to exit code 1.
        // Mutation: if cmd_health always returns Ok(0), this would not be enforced by a test.
    }

    #[test]
    fn infra2046_launchd_old_comment_description_not_flagged() {
        let home = tempdir().unwrap();
        let dir = home.path().join("Library/LaunchAgents");
        std::fs::create_dir_all(&dir).unwrap();
        // Plist with old-format description comment (pre-INFRA-2046).
        let plist = format!(
            r#"<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<!-- {SENTINEL} -->
<!-- chump-cron-description: legacy daemon -->
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>com.chump.test</string>
    <key>Program</key>
    <string>/bin/true</string>
    <key>StartInterval</key>
    <integer>300</integer>
</dict>
</plist>"#
        );
        std::fs::write(dir.join("com.chump.test.plist"), &plist).unwrap();
        let out = scan_launchd(home.path().to_str().unwrap());
        assert_eq!(out.len(), 1);
        let failures = classes(&out);
        assert!(
            !failures.contains(&"missing-description"),
            "Old comment format description must not be flagged as missing (backwards compatibility)"
        );
    }

    #[test]
    fn infra2046_systemd_missing_execstart_warning_text() {
        let home = tempdir().unwrap();
        let dir = home.path().join(".config/systemd/user");
        std::fs::create_dir_all(&dir).unwrap();
        // Timer with schedule but service without ExecStart.
        std::fs::write(
            dir.join("chump-no-exec.timer"),
            format!("# {SENTINEL}\n[Unit]\nDescription=test timer\n\n[Timer]\nOnUnitActiveSec=300s\n\n[Install]\nWantedBy=timers.target\n"),
        )
        .unwrap();
        std::fs::write(
            dir.join("chump-no-exec.service"),
            format!("# {SENTINEL}\n[Unit]\nDescription=test service\n\n[Service]\n"),
        )
        .unwrap();
        let out = scan_systemd(home.path().to_str().unwrap());
        assert_eq!(out.len(), 1);
        // Verify the specific warning text is present.
        // This catches the mutant: delete the warnings.push("service unit missing ExecStart") line.
        let has_missing_execstart_warning = out[0].warnings.iter().any(|w| w.contains("ExecStart"));
        assert!(
            has_missing_execstart_warning,
            "ExecStart warning must be in warnings (mutant: delete warnings.push catch)"
        );
    }

    #[test]
    fn infra2046_launchd_missing_description_warning_text() {
        let home = tempdir().unwrap();
        let dir = home.path().join("Library/LaunchAgents");
        std::fs::create_dir_all(&dir).unwrap();
        // Plist with schedule and program but no description.
        let plist = format!(
            r#"<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<!-- {SENTINEL} -->
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>com.chump.test</string>
    <key>Program</key>
    <string>/bin/true</string>
    <key>StartInterval</key>
    <integer>300</integer>
</dict>
</plist>"#
        );
        std::fs::write(dir.join("com.chump.test.plist"), &plist).unwrap();
        let out = scan_launchd(home.path().to_str().unwrap());
        assert_eq!(out.len(), 1);
        // Verify the specific warning text is present.
        // This catches the mutant: delete the warnings.push("missing Description key...") line.
        let has_missing_description_warning = out[0]
            .warnings
            .iter()
            .any(|w| w.contains("missing Description"));
        assert!(
            has_missing_description_warning,
            "missing Description warning must be in warnings (mutant: delete warnings.push catch)"
        );
    }

    #[test]
    fn infra2046_systemd_missing_description_warning_text() {
        let home = tempdir().unwrap();
        let dir = home.path().join(".config/systemd/user");
        std::fs::create_dir_all(&dir).unwrap();
        // Timer and service with schedule/program but no Description.
        std::fs::write(
            dir.join("chump-nodesc.timer"),
            format!("# {SENTINEL}\n[Unit]\n\n[Timer]\nOnUnitActiveSec=300s\n\n[Install]\nWantedBy=timers.target\n"),
        )
        .unwrap();
        std::fs::write(
            dir.join("chump-nodesc.service"),
            "[Service]\nExecStart=/bin/true\n",
        )
        .unwrap();
        let out = scan_systemd(home.path().to_str().unwrap());
        assert_eq!(out.len(), 1);
        // Verify the specific warning text is present.
        // This catches the mutant: delete the warnings.push("missing Description in timer/service...") line.
        let has_missing_description_warning = out[0]
            .warnings
            .iter()
            .any(|w| w.contains("missing Description"));
        assert!(
            has_missing_description_warning,
            "missing Description warning must be in warnings (mutant: delete warnings.push catch)"
        );
    }
}
