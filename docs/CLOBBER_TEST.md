# Multi-Agent Clobber Test

**Status:** Reference documentation for `scripts/ci/demo-clobber-test.sh`

## Overview

The **Multi-Agent Clobber Test** is a zero-LLM, fully deterministic benchmark/demo script that illustrates how Chump's lease firewall protects against concurrent edit conflicts in a multi-agent fleet environment.

### The Problem: Edit Clobbering

When two agents (or workers) attempt to modify the same file simultaneously without coordination, the last writer wins — silently overwriting the first agent's changes. This is a **data loss scenario** (clobber attack).

```
Agent A edits file: adds line "config.x = 1"
Agent B edits file: overwrites with "config.y = 2"
Result: Agent A's change is lost (never reaches disk)
```

### The Solution: Chump Leases

Chump's **lease firewall** provides **optimistic concurrency control**:

1. **Agent A acquires a lease** on the file before editing
2. **Agent B attempts to edit** the same file
3. **Lease check fails** → write is rejected with non-zero exit
4. **Agent B is told who holds the lease** and can wait or escalate

Result: **conflict prevented, no silent data loss**.

## Running the Demo

### Quick Start

```bash
# Run the full end-to-end demo
bash scripts/ci/demo-clobber-test.sh

# Verify script syntax only
bash scripts/ci/demo-clobber-test.sh --verify-syntax
```

### Expected Output

The script runs two scenarios:

#### Scenario 1: Without Leases (Clobber Risk)
- Agent A edits `shared.txt` → edit succeeds
- Agent B edits `shared.txt` → silent overwrite
- **Result:** ✗ Agent A's changes lost (clobber attack succeeded)

#### Scenario 2: With Chump Leases (Protected)
- Agent A acquires lease on `shared.txt`
- Agent B attempts edit → lease check fails
- **Result:** ✓ Agent B blocked, error message shows lease holder
- **Remediation:** Agent B told to wait or request lease release

### Demo Output Example

```
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
SCENARIO 2: WITH Chump Leases (Protected)
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

ℹ Agent B: Attempting edit (WITH lease protection)...
✗ Agent B write BLOCKED! Path is already held by: agent-a

Lease file contents:
{
  "holder": "agent-a",
  "path": "shared.txt",
  "acquired_at": "2026-12-12T14:35:22Z",
  "pid": 12345,
  "ttl_seconds": 300
}

ℹ Remediation: Agent B must wait for lease to expire or be released.
```

## Implementation Details

### Temporary Directory Layout

The demo creates an isolated environment:

```
/tmp/chump-clobber-demo-$$/
├── test-repo/           # Bare git repository (simulates fleet backing store)
├── agent-a-wkt/         # Agent A's worktree
├── agent-b-wkt/         # Agent B's worktree
└── leases/              # Lease directory
    └── shared-txt-agent-a.lock    # Agent A's lease (JSON)
```

All cleanup is automatic on script exit.

### Lease File Format

```json
{
  "holder": "agent-a",           // Which agent holds the lease
  "path": "shared.txt",          // Which file is locked
  "acquired_at": "2026-12-12T14:35:22Z",  // ISO 8601 timestamp
  "pid": 12345,                  // Process ID of lease holder
  "ttl_seconds": 300             // Time-to-live (5 minutes)
}
```

### Exit Codes

- **0** — All scenarios completed; lease protection worked
- **1** — Lease protection failed or syntax error detected

## Determinism & Benchmarking

This script is designed for **CI/CD and benchmarking**:

✓ **Zero LLM calls** — no inference, fully deterministic  
✓ **No external dependencies** — uses only `bash`, `git`, standard UNIX tools  
✓ **Idempotent cleanup** — leaves no state behind (uses trap cleanup)  
✓ **Fast execution** — completes in <2 seconds  
✓ **Portable** — runs on macOS, Linux, any POSIX shell  

### CI Integration

Add to your CI pipeline to verify lease-based concurrency control:

```yaml
# .github/workflows/ci.yml
- name: Run clobber test
  run: bash scripts/ci/demo-clobber-test.sh
```

## Fleet Context (INFRA-2235)

This demo validates the **lease firewall design** (CREDIBLE-182, RESILIENT-259):

- **Agent isolation:** Each agent gets a worktree; no shared working directory
- **Conflict detection:** Lease file acts as a flag for "this path is in-flight"
- **Clear remediation:** Blocked agent sees exact lease holder and TTL
- **Atomic hand-off:** Only one agent succeeds per claim cycle

### Related Documentation

- **Lease protocol:** [`docs/process/CLAIMING_DISCIPLINE.md`](./docs/process/CLAIMING_DISCIPLINE.md)
- **Worktree management:** [`AGENTS.md` → Claiming hard rules](./AGENTS.md#claiming-hard-rules-resilient-259)
- **Fleet architecture:** [`docs/design/FLEET_ARCHITECTURE.md`](./docs/design/FLEET_ARCHITECTURE.md)

## Extending the Demo

### Add a Third Agent

Modify the script to spawn Agent C:

```bash
AGENT_C_WKT="$DEMO_TEMP/agent-c-wkt"
git worktree add "$AGENT_C_WKT" main

# Agent C attempts edit while A holds lease
# Should be blocked identically
```

### Test Lease Expiration

Reduce the `ttl_seconds` in the lease file and wait for expiration:

```bash
cat > "$lease_file" <<EOF
{
  "holder": "agent-a",
  "path": "shared.txt",
  "acquired_at": "$(date -u +%Y-%m-%dT%H:%M:%SZ)",
  "pid": $$,
  "ttl_seconds": 1
}
EOF

# Wait for expiration, then Agent B retry
sleep 2
# Agent B write should now succeed
```

### Measure Contention Overhead

Time the lease check cost:

```bash
time for i in {1..1000}; do
  grep -q '"holder":' "$lease_file" || true
done
```

## Troubleshooting

### Script fails with "No such file or directory"

Ensure `scripts/ci/` exists and the script has execute permissions:

```bash
chmod +x scripts/ci/demo-clobber-test.sh
```

### Worktree errors

If `git worktree add` fails, check that no existing worktree uses the same branch:

```bash
git worktree list
# Clean up stale worktrees:
git worktree prune
```

### Disk space

The demo creates temp directories in `$TMPDIR` (usually `/tmp`). Ensure at least 50 MB free:

```bash
df -h /tmp
```

## Performance Characteristics

| Operation | Time |
|-----------|------|
| Repo init | <100ms |
| Worktree add | ~50ms |
| File edit | <10ms |
| Lease acquire | <5ms |
| Lease check | <1ms |
| **Full demo (2 scenarios)** | **<2s** |

## References

- **INFRA-2235:** Claiming discipline for multi-agent fleets
- **CREDIBLE-182:** Concurrency safeguards (leases)
- **RESILIENT-259:** Fleet resilience (worktree isolation, lease TTL)
- **PRODUCT-458:** Quickstart demo framework (this demo validates clobber protection)
