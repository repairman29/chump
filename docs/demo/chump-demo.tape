# Charm VHS tape: Chump pre-commit lease-collision guard demo
# Run from the repository root:
#   vhs docs/demo/chump-demo.tape
# Output: docs/demo/chump-lease-firewall-demo.gif

Output docs/demo/chump-lease-firewall-demo.gif

Set Shell "bash"
Set FontSize 14
Set Width 1200
Set Height 720
Set Theme "Catppuccin Mocha"
Set TypingSpeed 45ms

# Prepare a self-contained temp git repo wired to scripts/git-hooks/pre-commit.
Hide
Type "REPO_SRC=$(pwd)"
Enter
Type "DEMO_DIR=$(mktemp -d)"
Enter
Type "DEMO_HOME=$DEMO_DIR/home; mkdir -p $DEMO_HOME $DEMO_DIR/repo/scripts/git-hooks $DEMO_DIR/repo/src $DEMO_DIR/repo/.chump-locks"
Enter
Type "cp $REPO_SRC/scripts/git-hooks/pre-commit $DEMO_DIR/repo/scripts/git-hooks/pre-commit && chmod +x $DEMO_DIR/repo/scripts/git-hooks/pre-commit"
Enter
Type "cd $DEMO_DIR/repo && git init -q && git config user.email demo@example.com && git config user.name 'Chump Demo'"
Enter
Type "printf 'pub fn ping() -> bool { true }\n' > src/lib.rs && git add src/lib.rs && git commit -q -m 'initial'"
Enter
Type "git config core.hooksPath scripts/git-hooks"
Enter
Type "export HOME=$DEMO_HOME CHUMP_LEASE_CHECK=1 CHUMP_STOMP_WARN=0 CHUMP_GAPS_LOCK=0 CHUMP_TEST_LAG_CHECK=0 CHUMP_PREREG_CHECK=0 CHUMP_SUBMODULE_CHECK=0 CHUMP_BOOK_SYNC_CHECK=0 CHUMP_CHECK_BUILD=0 CHUMP_DOCS_DELTA_CHECK=0 CHUMP_CREDENTIAL_CHECK=0 CHUMP_RAW_YAML_LOCK=0 CHUMP_PWA_INDEX_UNIQ_CHECK=0 CHUMP_BRANCH_PROTECTION_AUDIT=0"
Enter
Type "NOW=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
Enter
Type "printf '{\"session_id\":\"session_01AAA\",\"paths\":[\"src/lib.rs\"],\"taken_at\":\"%s\",\"expires_at\":\"2099-01-01T00:00:00Z\",\"heartbeat_at\":\"%s\",\"purpose\":\"lease firewall demo\"}\n' \"$NOW\" \"$NOW\" > .chump-locks/session_01AAA.json"
Enter
Type "clear"
Enter
Sleep 500ms
Show

# Scene 1: Agent 1 (lease holder) commits cleanly
Type "# Scene 1: Agent 1 (session_01AAA) holds the lease on src/lib.rs"
Enter
Sleep 500ms

Type "export CHUMP_SESSION_ID=session_01AAA"
Enter
Sleep 400ms

Type "cat .chump-locks/session_01AAA.json"
Enter
Sleep 1500ms

Type "echo '// agent 1 edit' >> src/lib.rs && git add src/lib.rs && git commit -m 'feat: agent 1 edit'"
Enter
Sleep 1800ms

# Scene 2: Agent 2 attempts to commit to the same leased file
Type "# Scene 2: Agent 2 (session_01BBB) attempts to commit src/lib.rs"
Enter
Sleep 500ms

Type "export CHUMP_SESSION_ID=session_01BBB"
Enter
Sleep 400ms

Type "echo '// agent 2 conflicting edit' >> src/lib.rs && git add src/lib.rs && git commit -m 'feat: agent 2 edit'"
Enter
Sleep 2500ms

# Clean up the temporary repo off-screen
Hide
Type "cd $REPO_SRC && rm -rf $DEMO_DIR"
Enter
Sleep 300ms
