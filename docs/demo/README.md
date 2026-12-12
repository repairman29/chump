# Chump Lease Firewall Demo

This directory contains a **Charm VHS terminal recording kit** demonstrating the Chump pre-commit lease firewall in action.

## What This Demo Shows

The demo simulates two concurrent agents targeting the same file within a shared gap:

- **Agent 1 (session_01AAA)** claims gap `INFRA-9999` and acquires an exclusive lease on `src/lib.rs`
- **Agent 1** successfully commits changes to the file
- **Agent 2 (session_01BBB)** attempts to edit and commit to the same file
- **Lease firewall blocks Agent 2's commit**, preventing the conflict
- The pre-commit hook displays the lease holder and expiration time

This is the **core safety mechanism** that prevents silent data loss in concurrent fleet environments (see [`docs/process/CLAIMING_DISCIPLINE.md`](../process/CLAIMING_DISCIPLINE.md) and INFRA-2235).

## Files

- **`chump-demo.tape`** — Charm VHS tape definition (source)
  - 20-second terminal recording
  - Realistic Chump CLI commands and responses
  - Grounded in actual lease firewall behavior (`scripts/git-hooks/pre-commit`)

- **`chump-lease-firewall-demo.cast`** — Compiled asciinema cast (generated)
  - Run `charm render chump-demo.tape` to generate
  - Viewable in asciinema player or embedded in docs

## Recording the Demo

### Prerequisites

```bash
# Install Charm VHS (macOS)
brew install charm-vhs

# Or from source
go install github.com/charmbracelet/vhs@latest
```

### Generate the Cast File

```bash
cd docs/demo/
charm render chump-demo.tape
# → generates chump-lease-firewall-demo.cast
```

### View the Recording

**Option 1: Terminal (asciinema-player)**
```bash
asciinema play chump-lease-firewall-demo.cast
```

**Option 2: Web (asciinema.org)**
```bash
asciinema upload chump-lease-firewall-demo.cast
```

**Option 3: Embedded in Markdown (HTML)**
```html
<asciinema-player src="chump-lease-firewall-demo.cast" autoplay speed="1.5"></asciinema-player>
```

## Demo Walkthrough

### Scene 1: Agent 1 Acquires Lease

```bash
export SESSION_ID=session_01AAA
chump claim INFRA-9999 --role PM --scope "lease demo"
# → Lease acquired: .chump-locks/INFRA-9999.json
# → Worktree: /tmp/chump-demo-1
# → Session: session_01AAA

echo "// Agent 1 implementation" >> src/lib.rs
git add src/lib.rs
git commit -m 'feat(INFRA-9999): add lease firewall demo'
# → [claude/demo-lease-1 abc1234] commit succeeds
# ✓ Agent 1 holds the lease
```

**Key behavior:**
- `chump claim` creates `.chump-locks/INFRA-9999.json` with:
  - `gap_id`, `session_id`, `paths` (list of protected files)
  - `acquired_at`, `expires_at` (default TTL 1200s)
- Commit succeeds because Agent 1 is the lease holder

### Scene 2: Agent 2 Conflicts with Lease

```bash
export SESSION_ID=session_01BBB
# (In a different worktree, targeting the same gap)

echo "// Agent 2 trying to edit" >> src/lib.rs
git add src/lib.rs
git commit -m 'feat(INFRA-9999): agent 2 edit'
# → ✗ LEASE FIREWALL BLOCKED
# → Path src/lib.rs is locked by lease INFRA-9999 (session_01AAA)
# → Lease holder: session_01AAA (expires in 1200s)
# → Pre-commit hook refused commit to protected paths.
```

**Key behavior:**
- Pre-commit hook reads `.chump-locks/INFRA-9999.json`
- Detects `session_id` mismatch (session_01BBB ≠ session_01AAA)
- Blocks the commit, displays lease metadata, and exits non-zero
- **Result:** Agent 2 cannot accidentally overwrite Agent 1's work

### Scene 3: Inspect Lease Metadata

```bash
cat .chump-locks/INFRA-9999.json
# {
#   "gap_id": "INFRA-9999",
#   "session_id": "session_01AAA",
#   "paths": ["src/lib.rs"],
#   "acquired_at": "2026-12-12T13:51:00Z",
#   "expires_at": "2026-12-12T14:21:00Z"
# }
```

**Lease structure:**
- `gap_id` — the claimed gap (links to state.db)
- `session_id` — the agent that holds the lease
- `paths` — files protected by this lease (determined by `chump claim --paths`)
- `acquired_at` / `expires_at` — timestamps (expires if not released/refreshed)

## Technical Background

### Lease Firewall Implementation

**File locations:**
- Lease definition: `src/lease.rs` (types and TTL logic)
- Lease storage: `.chump-locks/<gap-id>.json`
- Pre-commit gate: `scripts/git-hooks/pre-commit` (block 11–14)
- Claim behavior: `src/main.rs --execute claim` (calls `atomic_claim_with_lease`)

**Security model:**
- Lease is **path-based** (not repo-wide) — multiple agents can work on different files
- Lease is **session-scoped** — `SESSION_ID` env var or `~/.claude/session-id` is authoritative
- Lease is **TTL-based** — expires after `CHUMP_GAP_CLAIM_TTL_SECS` (default 1200s)
- Release is **explicit** — `chump release --gap <ID>` or `chump claim --discard-wip`

**Conflict detection:**
1. Pre-commit hook reads staging area: `git diff --cached --name-only`
2. For each staged file, checks if any active lease exists for it
3. If lease exists AND `SESSION_ID` ≠ lease holder → **REJECT**
4. Otherwise → allow commit

**Cascading protections:**
- Atomic claim (CAS on state.db) ensures no race during claim
- Orphaned leases cleaned up hourly (`scripts/coord/lease-reaper.sh`)
- Stale leases emit `kind=lease_stale_despite_ttl` for audit

### A2A Coordination (Why This Matters)

This demo is **agent-to-agent coordination in action**:
- **Without leases:** both agents overwrite each other's work silently
- **With leases:** conflicts are caught before they propagate upstream
- **Consequence:** fleet can scale to N workers without coordination overhead per-PR

See [`docs/design/A2A_ROADMAP.md`](../design/A2A_ROADMAP.md) for the full coordination layer architecture.

## Usage Scenarios

### For Onboarding
Show this demo to new fleet operators to explain why `chump claim` exists and what happens when two agents try to edit the same file.

### For CI/CD Documentation
Link this demo in pull request templates or contributor guides under "Concurrent Work Safety".

### For Architecture Reviews
Use this when discussing the lease firewall design during architecture decision meetings (see [`AGENTS.md` → Resilient](../../AGENTS.md#resilient-259)).

## Modifying the Demo

To customize the demo for different scenarios:

1. **Edit `chump-demo.tape`** — Modify commands, timings (Sleep), or output text
2. **Re-render:** `charm render chump-demo.tape`
3. **Validate syntax:** Check [Charm VHS docs](https://github.com/charmbracelet/vhs)

Common customizations:
- Change gap ID (e.g., `INFRA-9999` → `META-100`)
- Add more agents (Scene 4, 5, etc.)
- Show lease release: add `chump release --gap INFRA-9999` to Agent 1
- Show TTL expiration: extend Scene 3 to wait and re-commit after 1200s

## References

- **Lease claiming:** `chump claim <GAP-ID> --paths <CSV> --scope <reason>`
- **Lease release:** `chump release --gap <GAP-ID>`
- **Lease inspection:** `cat .chump-locks/<GAP-ID>.json` or `jq '.paths' .chump-locks/*.json`
- **Pre-commit gate:** `git_hooks/pre-commit` (search "lease firewall")
- **TTL configuration:** `CHUMP_GAP_CLAIM_TTL_SECS` (default 1200)

## Related Gaps

- **INFRA-2235:** Claiming discipline docs + `--discard-wip` flag
- **INFRA-2238:** Lease TTL tuning for fleet size
- **INFRA-2240:** Orphaned lease detection dashboard
- **META-061:** A2A roadmap (lease layer is tier-2)

---

**Demo authored:** 2026-12-12  
**Last updated:** 2026-12-12  
**Status:** Ready to record
