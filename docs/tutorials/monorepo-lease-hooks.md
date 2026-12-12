# Monorepo Lease Hooks: Coordinating Multi-Worktree Development in Chump

This tutorial explains how Chump's **lease system** and **git hooks** coordinate development across multiple worktrees in a monorepo, preventing conflicts and enforcing discipline.

## What is a Lease?

A **lease** is a temporary claim on a gap, stored as `~/.chump-locks/claim-<GAP-ID>-<UUID>.json`. It:

- Binds a **worker process** to a specific **gap** and **branch**
- Expires after `CHUMP_GAP_CLAIM_TTL_SECS` (default 3600 seconds)
- **Prevents multiple workers from claiming the same gap** (atomic via SQLite)
- Enforces **linked worktrees**: developers must use `chump claim`, not bare `git worktree add`

Example lease file:

```json
{
  "gap_id": "EFFECTIVE-017",
  "branch": "chump/EFFECTIVE-017-abc123",
  "worker_pid": 12345,
  "expires_at": "2026-12-12T14:30:00Z",
  "session_id": "session_01...",
  "lease_id": "claim-EFFECTIVE-017-uuid-12345"
}
```

## The Monorepo Problem

Without lease enforcement, two worktrees working on **different gaps** can:

1. **Silently corrupt git**: Both rebase `main`, but git's linked-worktree gitdir lock is per-session, not per-gap
2. **Lose work**: Two workers push to conflicting branches; one force-overwrites the other
3. **Break lease identity**: A commit is credited to `claim-RESILIENT-355-*.json`, but the developer actually claimed `RESILIENT-361`

**Chump's lease + hook system prevents all three by:**
- Enforcing one claim per worktree at claim time (atomic SQLite check)
- Verifying the lease on **every git command** (pre-commit, pre-push hooks)
- Refusing to commit/push unless HEAD mentions the claimed gap

## How Lease Hooks Work

### Setup

```bash
# 1. Create a worktree and claim a gap atomically
chump claim EFFECTIVE-017 --role writer --scope dispatch.rs

# This runs (internally):
# - git worktree add /tmp/chump-claim-EFFECTIVE-017-<uuid> origin/main
# - Create .chump-locks/claim-EFFECTIVE-017-<uuid>-<pid>.json
# - Register the lease in .chump/state.db (gap.claim_lease_id)

# 2. Install git hooks (one-time setup):
bash scripts/setup/chump-fleet-bootstrap.sh --install

# This symlinks pre-push, pre-commit, post-checkout, commit-msg hooks
# that read the active lease and enforce discipline.
```

### Hook 1: Pre-Commit (INFRA-025 Lease Mention Guard)

**Location**: `scripts/git-hooks/pre-commit` (block: "INFRA-025 Lease mention guard")

**What it does**:
- Reads the active lease from `.chump-locks/claim-*.json`
- Extracts the gap ID (e.g., `EFFECTIVE-017`)
- Verifies HEAD commit message mentions that gap
- **Blocks commit if the gap ID is NOT in the message**

**Example**:

```bash
# ✅ Commit succeeds (mentions EFFECTIVE-017)
git commit -m "EFFECTIVE-017: add Aider backend dispatch"

# ❌ Commit blocked (doesn't mention EFFECTIVE-017)
git commit -m "Add dispatch support"
# Error: Head commit must mention claimed gap EFFECTIVE-017

# ✅ Workaround (amend or discard)
git commit --amend -m "EFFECTIVE-017: fix dispatch"
git commit  # re-run, now passes

# ✅ Or bypass (audit-logged)
Lease-Mention-Bypass: Fixing typo in prior commit  # trailer in commit body
git commit -m "Minor doc fix"
```

### Hook 2: Pre-Push (Guard 0: Off-Rails Check, INFRA-1649)

**Location**: `scripts/git-hooks/pre-push` (Guard 0-verify-claim-branch)

**What it does**:
- Calls `chump verify-claim-branch` (Rust primitive)
- Verifies branch name matches the claimed gap
- Verifies branch's git HEAD resolves to the correct worktree (linked-gitdir back-reference)
- **Blocks push if the branch doesn't match the lease**

**Why it matters**: In linked worktrees, a corrupted gitdir back-reference (INFRA-779 on macOS) can cause `git rev-parse --show-toplevel` to return a sibling worktree's path. This hook catches it before the push.

**Example**:

```bash
# ✅ Push succeeds (branch matches lease)
git checkout chump/EFFECTIVE-017-abc123
git push -u origin chump/EFFECTIVE-017-abc123

# ❌ Push blocked (branch mismatch)
git checkout chump/RESILIENT-361-def456  # Different gap
git push -u origin chump/RESILIENT-361-def456
# Error: Lease branch mismatch or gitdir corruption
# Bypass: add 'Off-Rails-Bypass: <reason>' to HEAD, or CHUMP_OFF_RAILS_CHECK=0 git push
```

### Hook 3: Pre-Push (Guard 5: Lease Mention Guard, HARNESS-NEUTRAL)

**Location**: `scripts/git-hooks/pre-push` (Guard 5-verify-commit-mentions-gap)

**What it does**:
- Runs the harness-neutral fallback for Guard 0 (if `chump` binary not available)
- Parses `.chump-locks/claim-*.json` and verifies HEAD mentions the gap
- **Blocks push if the commit doesn't mention the gap**

**Example**:

```bash
# ✅ Push succeeds
git push -u origin chump/EFFECTIVE-017-abc123
# (HEAD commit mentions EFFECTIVE-017)

# ❌ Push blocked if HEAD was amended to remove gap mention
git push
# Error: Commit HEAD does not mention claimed gap EFFECTIVE-017
```

### Hook 4: Post-Checkout (Stale Lease Warning, INFRA-1648)

**Location**: `scripts/git-hooks/post-checkout`

**What it does**:
- Runs after `git checkout`, `git switch`, or branch switches
- Verifies the active lease hasn't expired
- **Warns if lease TTL is < 5 min (and is about to expire)**
- Warns if the branch changed and a stale lease is now orphaned

**Example**:

```bash
git checkout chump/EFFECTIVE-017-abc123
# ✅ Post-checkout OK, lease fresh

# (1 hour later, lease expires)
git checkout chump/EFFECTIVE-017-abc123
# ⚠️  Warning: Lease expired 30 min ago. Use 'chump claim EFFECTIVE-017' to refresh.
```

## Practical Workflows

### Workflow 1: Normal Gap Development

```bash
# 1. Claim the gap (one-time per gap)
chump claim EFFECTIVE-017 --role writer

# 2. The claim outputs:
#   cd /private/tmp/chump-claim-EFFECTIVE-017-<uuid>
cd /private/tmp/chump-claim-EFFECTIVE-017-abc123

# 3. Edit, test, commit (pre-commit hook auto-enforces gap mention)
aider  # or your editor
git add .
git commit -m "EFFECTIVE-017: implement Aider dispatch backend"

# 4. Push (pre-push hooks verify lease + branch + gap mention)
git push -u origin chump/EFFECTIVE-017-abc123

# 5. Merge via bot-merge or manually
git show  # Verify one last time
scripts/coord/bot-merge.sh --gap EFFECTIVE-017 --auto-merge
```

### Workflow 2: Multiple Gaps in Parallel

```bash
# Worker 1 claims EFFECTIVE-017
chump claim EFFECTIVE-017 --role writer
cd /private/tmp/chump-claim-EFFECTIVE-017-<uuid>
# ... edits, commits, pushes

# Worker 2 claims RESILIENT-361 (different gap, different worktree)
chump claim RESILIENT-361 --role reviewer
cd /private/tmp/chump-claim-RESILIENT-361-<uuid>
# ... different gap, different branch

# Both workers can push in parallel:
# - Worker 1: chump/EFFECTIVE-017-abc123
# - Worker 2: chump/RESILIENT-361-def456
# No race, no corruption — lease system + hooks prevent conflicts.
```

### Workflow 3: Renewing a Lease (Before TTL Expires)

```bash
# If a gap takes > 1 hour, the lease expires
# Pre-push hook will reject the push

# Option A: Extend the lease (auto-renewal)
chump gap claim EFFECTIVE-017 --extend

# Option B: Create a new claim (restarts TTL)
chump claim EFFECTIVE-017 --force-claim

# Option C: Configure a longer TTL (env var)
CHUMP_GAP_CLAIM_TTL_SECS=7200 chump claim EFFECTIVE-017
```

### Workflow 4: Fixing a Corrupted Lease

```bash
# Symptoms:
# - Pre-push says "Branch mismatch"
# - `git rev-parse --show-toplevel` returns wrong path
# - Linked-worktree gitdir is corrupted (INFRA-779 macOS symlink issue)

# Recovery:
# 1. Release the stale lease
ls .chump-locks/claim-*.json
rm .chump-locks/claim-EFFECTIVE-017-*.json  # or use chump gap release --all

# 2. Re-claim
chump claim EFFECTIVE-017 --role writer

# 3. Verify gitdir is correct
git rev-parse --show-toplevel  # Should match pwd

# 4. Retry the push
git push -u origin chump/EFFECTIVE-017-abc123
```

## Lease Enforcement Rules

| Gate | File | When | Action |
|------|------|------|--------|
| INFRA-025 | pre-commit | Before each commit | Verify HEAD mentions claimed gap ID |
| INFRA-1649 | pre-push (Guard 0) | Before each push | Verify branch matches lease + gitdir is sane |
| HARNESS-NEUTRAL | pre-push (Guard 5) | Before each push | Fallback: verify HEAD mentions gap |
| INFRA-1648 | post-checkout | After branch switch | Warn if lease expired or orphaned |

## Bypass Discipline (Audit-Logged)

All bypasses emit to `ambient.jsonl` for fleet audit. Use only when justified:

```bash
# Bypass INFRA-025 (Lease Mention Guard)
Lease-Mention-Bypass: Formatting-only change, re-reviewing before push
git commit -m "Minor doc formatting"

# Bypass INFRA-1649 (Off-Rails Check)
Off-Rails-Bypass: Recovering from gitdir corruption (INFRA-779)
git push -u origin chump/EFFECTIVE-017-abc123

# Or via env var:
CHUMP_OFF_RAILS_CHECK=0 git push
# Emits: kind=off_rails_bypassed to ambient.jsonl
```

**Note**: Each bypass is logged. The `fleet-doctor` CI gate flags excessive bypasses as a signal to investigate the root cause.

## Troubleshooting

### "Lease expired"

```bash
# Symptom: Post-checkout warning or pre-push error

# Fix: Extend or re-claim
chump claim EFFECTIVE-017 --role writer
```

### "Branch mismatch" (Pre-push Guard 0)

```bash
# Symptom: Error on git push with correct branch

# Likely cause: Linked-worktree gitdir corruption (INFRA-779)

# Fix:
# 1. Check gitdir path
GIT_DIR=/Users/YOUR_USER/Projects/Chump/.git/worktrees/<wt-name> \
GIT_WORK_TREE=/private/tmp/chump-claim-EFFECTIVE-017-<uuid> \
  git rev-parse --show-toplevel

# 2. If path is wrong, fix it:
git worktree repair  # (Git 2.33+)

# 3. Or release and re-claim:
rm .chump-locks/claim-*.json
chump claim EFFECTIVE-017
```

### "Head commit must mention claimed gap"

```bash
# Symptom: Pre-commit gate blocks commit

# Cause: Commit message doesn't mention the gap ID

# Fix:
git commit --amend -m "EFFECTIVE-017: your message here"
git commit  # Retry pre-commit

# Or bypass (audit-logged):
Lease-Mention-Bypass: Fixing typo in prior commit
git commit -m "Typo fix"
```

### "Stale lease orphaned"

```bash
# Symptom: Post-checkout warning after switching branches

# Cause: Lease from prior gap wasn't released

# Fix: Release it manually
ls .chump-locks/
rm .chump-locks/claim-RESILIENT-361-*.json

# Or clean all orphaned leases:
for f in .chump-locks/claim-*.json; do
  if ! git rev-parse --verify --quiet "$(jq -r .branch "$f" 2>/dev/null)"; then
    echo "Orphaned: $f"
    rm "$f"
  fi
done
```

## Performance Impact

Lease hooks add **< 100 ms** per git command (a single jq parse + sqlite lookup):

```bash
# Benchmark a commit with lease enforcement:
time git commit -m "EFFECTIVE-017: test"
# real    0m0.150s

# Benchmark a push with pre-push guards:
time git push -u origin chump/EFFECTIVE-017-abc123
# real    0m1.200s  (mostly network, not hooks)
```

The cost is **negligible** compared to network latency (CI, Anthropic API calls, etc.).

## Integration with CI/CD

The pre-push hook **blocks pushes that don't have**:
1. A fresh lease (not expired)
2. A branch name matching the claimed gap
3. A commit message mentioning the gap

This ensures:
- **No orphaned PRs** without a gap
- **No silent force-pushes** that overwrite unrelated work
- **No lease-identity collisions** (two gaps trying to use the same lease)

For unattended workers (e.g., Aider dispatch via `chump --execute-gap`), the lease is **automatically managed**:

```bash
# Chump's dispatcher handles all lease operations:
chump --execute-gap EFFECTIVE-017 \
  --backend aider \
  --model qwen2.5:14b
# Internally:
# - Atomically claims EFFECTIVE-017
# - Verifies lease on pre-commit/pre-push
# - Extends lease if needed
# - Releases lease on graceful exit
```

## Next Steps

- **Review the lease library**: `scripts/coord/lib/lease.sh`
- **Understand gap claim atomicity**: `src/gap_claim.rs`
- **Configure TTL and lease reaper**: `crates/chumpd/src/lease_reaper.rs`
- **Learn about linked worktrees**: `git worktree list --porcelain`
- **Tune for Aider + Ollama**: [aider-ollama-local.md](./aider-ollama-local.md)

---

**Last updated**: 2026-12-12  
**Canonical references**: 
- INFRA-025 (Lease Mention Guard, pre-commit)
- INFRA-1649 (Off-Rails Check, pre-push Guard 0)
- INFRA-1648 (Stale Lease Warning, post-checkout)
- INFRA-779 (Linked-worktree gitdir corruption fix)
