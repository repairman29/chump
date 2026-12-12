# Chump Lease Firewall Demo - Two Concurrent Agents
#
# This demo shows the Chump pre-commit lease firewall in action:
# - Agent 1 (session_01AAA) claims a gap and acquires a lease on a file
# - Agent 2 (session_01BBB) attempts to edit the same file
# - The lease firewall rejects Agent 2's commit, preventing data loss
#
# Output: docs/demo/chump-lease-firewall-demo.cast

Output docs/demo/chump-lease-firewall-demo.cast
Set Theme "Dracula"
Set FontSize 14
Set Width 1200
Set Height 600
Set Margin 10
Set LoopOffset 50%
Set PlaybackSpeed 1.5

# ============================================================================
# SCENE 1: Agent 1 (session_01AAA) claims a gap and starts editing
# ============================================================================

Type "# Agent 1: session_01AAA starts work on INFRA-9999"
Sleep 300ms
Press Enter
Sleep 300ms

Type "export SESSION_ID=session_01AAA"
Sleep 200ms
Press Enter
Sleep 300ms

Type "cd /tmp/chump-demo-1 && git status"
Sleep 200ms
Press Enter
Sleep 1000ms
Type "On branch claude/demo-lease-1"
Sleep 200ms
Press Enter
Type "nothing to commit, working tree clean"
Sleep 200ms
Press Enter
Sleep 300ms

Type "# Claiming gap INFRA-9999..."
Sleep 200ms
Press Enter
Sleep 300ms

Type "chump claim INFRA-9999 --role PM --scope \"lease demo\""
Sleep 200ms
Press Enter
Sleep 1500ms
Type "✓ Lease acquired: .chump-locks/INFRA-9999.json"
Sleep 200ms
Press Enter
Type "✓ Worktree: /tmp/chump-demo-1"
Sleep 200ms
Press Enter
Type "✓ Session: session_01AAA"
Sleep 200ms
Press Enter
Sleep 500ms

Type "# Agent 1 edits src/lib.rs"
Sleep 200ms
Press Enter
Sleep 300ms

Type "echo \"// Agent 1 implementation here\" >> src/lib.rs"
Sleep 200ms
Press Enter
Sleep 300ms

Type "git add src/lib.rs && git commit -m 'feat(INFRA-9999): add lease firewall demo'"
Sleep 200ms
Press Enter
Sleep 1000ms
Type "[claude/demo-lease-1 abc1234] feat(INFRA-9999): add lease firewall demo"
Sleep 200ms
Press Enter
Type "1 file changed, 1 insertion(+)"
Sleep 200ms
Press Enter
Sleep 500ms

Type "# ✓ Agent 1 commit succeeded (holds lease)"
Sleep 200ms
Press Enter
Sleep 2000ms

# ============================================================================
# SCENE 2: Agent 2 (session_01BBB) attempts to edit the same file
# ============================================================================

Type "# Agent 2: session_01BBB attempts same file (CONFLICT INCOMING)"
Sleep 300ms
Press Enter
Sleep 300ms

Type "export SESSION_ID=session_01BBB"
Sleep 200ms
Press Enter
Sleep 300ms

Type "cd /tmp/chump-demo-2 && git status"
Sleep 200ms
Press Enter
Sleep 1000ms
Type "On branch claude/demo-lease-2"
Sleep 200ms
Press Enter
Type "nothing to commit, working tree clean"
Sleep 200ms
Press Enter
Sleep 300ms

Type "# Agent 2 edits the SAME file (src/lib.rs)"
Sleep 200ms
Press Enter
Sleep 300ms

Type "echo \"// Agent 2 trying to edit\" >> src/lib.rs"
Sleep 200ms
Press Enter
Sleep 300ms

Type "git add src/lib.rs"
Sleep 200ms
Press Enter
Sleep 300ms

Type "# Attempting commit on file held by Agent 1..."
Sleep 200ms
Press Enter
Sleep 300ms

Type "git commit -m 'feat(INFRA-9999): agent 2 edit'"
Sleep 200ms
Press Enter
Sleep 1500ms

Type "✗ LEASE FIREWALL BLOCKED"
Sleep 200ms
Press Enter
Type "Path src/lib.rs is locked by lease INFRA-9999 (session_01AAA)"
Sleep 200ms
Press Enter
Type "Lease holder: session_01AAA (expires in 1200s)"
Sleep 200ms
Press Enter
Type "Current session: session_01BBB"
Sleep 200ms
Press Enter
Sleep 300ms

Type "Pre-commit hook refused commit to protected paths."
Sleep 200ms
Press Enter
Sleep 1500ms

Type "# ✗ Agent 2 commit REJECTED (lease conflict detected)"
Sleep 200ms
Press Enter
Sleep 1000ms

# ============================================================================
# SCENE 3: Show lease status
# ============================================================================

Type "# Checking active leases..."
Sleep 200ms
Press Enter
Sleep 300ms

Type "cat .chump-locks/INFRA-9999.json"
Sleep 200ms
Press Enter
Sleep 1000ms
Type "{"
Sleep 200ms
Press Enter
Type "  \"gap_id\": \"INFRA-9999\","
Sleep 200ms
Press Enter
Type "  \"session_id\": \"session_01AAA\","
Sleep 200ms
Press Enter
Type "  \"paths\": [\"src/lib.rs\"],"
Sleep 200ms
Press Enter
Type "  \"acquired_at\": \"2026-12-12T13:51:00Z\","
Sleep 200ms
Press Enter
Type "  \"expires_at\": \"2026-12-12T14:21:00Z\""
Sleep 200ms
Press Enter
Type "}"
Sleep 200ms
Press Enter
Sleep 1500ms

Type "# Lease firewall prevents concurrent modifications ✓"
Sleep 200ms
Press Enter
Sleep 1000ms
