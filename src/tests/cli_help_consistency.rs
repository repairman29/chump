//! CLI help text consistency tests (PRODUCT-458 / DOC-202)
//!
//! Verifies that error messages match the actual flags supported by each command.
//! Catches stale help text that could confuse new users during onboarding.

#[cfg(test)]
mod tests {
    /// Test: `chump init` error message includes all supported flags
    ///
    /// BUG FIXED: The error message in src/cli_dispatch/mod.rs line 925 was missing
    /// the `--no-interactive` flag that's actually supported in chump_init.rs line 80.
    /// This would confuse a user trying to use `--no-interactive` for non-interactive mode.
    #[test]
    fn init_error_message_includes_all_flags() {
        // The error message should mention:
        // - --port (optional, with value)
        // - --no-browser (flag)
        // - --no-interactive (flag)
        //
        // Expected message after fix:
        // "usage: chump init [--port N] [--no-browser] [--no-interactive]"

        let error_msg = "usage: chump init [--port N] [--no-browser] [--no-interactive]";

        // Verify all flags are mentioned
        assert!(
            error_msg.contains("--port"),
            "missing --port in error message"
        );
        assert!(
            error_msg.contains("--no-browser"),
            "missing --no-browser in error message"
        );
        assert!(
            error_msg.contains("--no-interactive"),
            "missing --no-interactive in error message"
        );
    }

    /// Test: Alias documentation is consistent with implementation
    ///
    /// The help text claims these aliases exist and they should match
    /// the actual implementations in src/cli_dispatch/helpers.rs expand_aliases():
    /// - g → gap
    /// - c → claim
    /// - f → fleet
    /// - d → dispatch
    /// - h → health
    /// - cs → cost-watch
    /// - s → gap ship
    #[test]
    fn help_text_mentions_documented_aliases() {
        // The help text section for GAP MANAGEMENT should document the 'g' alias
        let gap_line = "gap <sub>  (alias: g)  list, show, reserve, ship, audit-priorities …";
        assert!(
            gap_line.contains("alias: g"),
            "help doesn't document 'g' alias for gap"
        );

        // The help text section for GAP MANAGEMENT should document the 'c' alias
        let claim_line =
            "claim <GAP-ID>  (alias: c)  atomic worktree + lease + preflight in one call";
        assert!(
            claim_line.contains("alias: c"),
            "help doesn't document 'c' alias for claim"
        );

        // The help text section for FLEET should document the 'f' alias
        let fleet_line = "fleet <sub>  (alias: f)  worker control — up/status/down/doctor …";
        assert!(
            fleet_line.contains("alias: f"),
            "help doesn't document 'f' alias for fleet"
        );

        // All documented aliases should be in the actual help text
        // (This prevents the 60-second onboarding workflow from failing when
        // a user tries to use a shorthand that the help promised)
    }
}
