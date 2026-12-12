# Chump Lease Firewall Demo

This directory contains a **Charm VHS terminal recording kit** demonstrating the Chump pre-commit lease-collision guard in action.

## What This Demo Shows

The tape runs real commands inside an isolated temporary git repository wired to `scripts/git-hooks/pre-commit`:

- **Agent 1 (`session_01AAA`)** holds an active path lease in `.chump-locks/session_01AAA.json` covering `src/lib.rs`
- **Agent 1** edits and commits `src/lib.rs` with `CHUMP_SESSION_ID=session_01AAA` — the commit succeeds
- **Agent 2 (`session_01BBB`)** edits the same file and attempts `git commit` with `CHUMP_SESSION_ID=session_01BBB`
- **Pre-commit lease guard blocks Agent 2's commit**, printing `[pre-commit] LEASE CONFLICT` and exiting non-zero
- The demo inspects the active lease JSON in `.chump-locks/`

See [`docs/process/SUBAGENT_DISPATCH.md`](../process/SUBAGENT_DISPATCH.md) for how agents coordinate claims and leases in practice.

## Files

- **`chump-demo.tape`** — Charm VHS tape definition (source)
  - Runs real git and hook commands in a disposable temp repo (cleans up on exit)
  - Grounded in the live pre-commit lease guard (`scripts/git-hooks/pre-commit`, block 1 at line 160)
- **`chump-lease-firewall-demo.gif`** — Rendered terminal recording (generated locally, not committed)
  - Run `vhs docs/demo/chump-demo.tape` from the repository root to generate

## Recording the Demo

### Prerequisites

```bash
# Install Charm VHS (macOS)
brew install vhs

# Or from source
go install github.com/charmbracelet/vhs@latest
```

### Generate the Recording

Run from the repository root so the tape can copy `scripts/git-hooks/pre-commit`:

```bash
vhs docs/demo/chump-demo.tape
# -> writes docs/demo/chump-lease-firewall-demo.gif
```

VHS supports `.gif`, `.mp4`, `.webm`, `.png`, and `.ascii` output targets; change the `Output` directive in `chump-demo.tape` if you prefer `.mp4` or `.webm`.

## Demo Walkthrough

### Scene 1: Agent 1 Holds Lease and Commits

```bash
export CHUMP_SESSION_ID=session_01AAA
# Active lease written to .chump-locks/session_01AAA.json covering ["src/lib.rs"]

echo "// Agent 1 implementation" >> src/lib.rs
git add src/lib.rs
git commit -m 'feat: agent 1 edit'
# -> commit succeeds because CHUMP_SESSION_ID matches the lease holder
```

### Scene 2: Agent 2 Hits the Lease Guard

```bash
export CHUMP_SESSION_ID=session_01BBB
echo "// Agent 2 conflicting edit" >> src/lib.rs
git add src/lib.rs
git commit -m 'feat: agent 2 edit'
# [pre-commit] LEASE CONFLICT — another agent claims files you're committing:
# [pre-commit]   src/lib.rs (held by session_01AAA)
# [pre-commit]
# [pre-commit] Options:
# [pre-commit]   - wait for the other session's lease to expire (chump --leases)
# [pre-commit]   - coordinate directly; have them release their lease
# [pre-commit]   - bypass: CHUMP_LEASE_CHECK=0 git commit ...
# [pre-commit]   - skip ALL hooks: git commit --no-verify
```

### Scene 3: Inspect Lease Metadata

```bash
cat .chump-locks/session_01AAA.json
# {
#   "session_id": "session_01AAA",
#   "paths": ["src/lib.rs"],
#   "taken_at": "2026-12-12T13:51:00Z",
#   "expires_at": "2099-01-01T00:00:00Z",
#   "heartbeat_at": "2026-12-12T13:51:00Z",
#   "purpose": "lease firewall demo",
#   "worktree": "/tmp/chump-demo-..."
# }
```

## Technical Background

### Verified File Locations

- Lease crate & types: `crates/chump-agent-lease/src/lib.rs` (re-exported via `src/agent_lease.rs`)
- Lease storage: `.chump-locks/<session-id>.json`
- Pre-commit gate: `scripts/git-hooks/pre-commit` (block 1, `Lease-collision guard`, starting at line 160)
- Portable Rust hook framework: `crates/chump-git-hooks/src/pre_commit.rs` (`LeaseCollisionGuard`, installed via `chump hook install`)
- Stale lease reaping: `scripts/coord/stale-lease-reaper.sh` and `crates/chumpd/src/lease_reaper.rs`

### Enforcement and Bypass Model

- **Path-scoped:** leases cover specific file paths or directory prefixes (`paths[]`), so agents editing disjoint files do not block each other.
- **Session-scoped:** `scripts/git-hooks/pre-commit` resolves the caller's session ID from `CHUMP_SESSION_ID` (falling back to `$HOME/.chump/session_id`; commits with no session ID pass through for human workflows).
- **TTL-bounded:** `DEFAULT_TTL_SECS` is 1800s (30 minutes) in `crates/chump-agent-lease/src/lib.rs`, with a 30s reap grace period (`REAP_GRACE_SECS`). Expired leases are treated as free by the hook.
- **Explicit bypass:** the lease guard is enabled by default (`CHUMP_LEASE_CHECK=1`). Operators can bypass the lease check for a single commit with `CHUMP_LEASE_CHECK=0 git commit ...` (or skip all hooks with `git commit --no-verify`).

## Modifying the Demo

1. Edit `docs/demo/chump-demo.tape` (commands, `Sleep` durations, or `Output` format)
2. Re-render from repo root: `vhs docs/demo/chump-demo.tape`
3. Reference: [Charm VHS documentation](https://github.com/charmbracelet/vhs)
