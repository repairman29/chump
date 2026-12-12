# CLI Error and Troubleshooting Field Guide

**DOC-202** — Real user-facing error messages in Chump with symptoms, causes, and 1-command fixes.

This guide documents the top 20 most common CLI errors encountered by Chump users. Each entry includes the exact error message you'll see, what caused it, and the fastest fix.

---

## 1. Worktree Gitdir Mismatch (INFRA-779)

**Symptom:**
```
chump verify-claim-branch: WARN worktree gitdir mismatch — cwd=/private/tmp/abc resolved_toplevel=/path/to/main
```

**Cause:** Linked worktree's `.git/config` back-reference is corrupted or points to the wrong repository. This happens when `/tmp` → `/private/tmp` symlink plus concurrent sibling claims corrupt the gitdir back-reference. **Result:** `git push` can push the wrong branch.

**Fix (1 command):**
```bash
GIT_DIR=$(git rev-parse --git-dir) && GIT_WORK_TREE="$(pwd)" git status
```
If the gitdir path is wrong, run:
```bash
chump claim <GAP-ID> --repair-gitdir
```

**Prevention:** Always use `chump claim` to create worktrees — it auto-repairs gitdir paths post-creation (INFRA-779 mitigation).

---

## 2. Claim Branch Mismatch

**Symptom:**
```
ERROR: pushing branch 'chump/great-ritchie-f0a0ae' but active lease for gap INFRA-1427 expects branch 'chump/infra-1427-claim'.
Likely cause: cd'd into wrong worktree.
Use: cd to your claim worktree OR run `chump --release` if abandoning this claim.
```

**Cause:** You're in a worktree but `git push` will push a branch that doesn't match your active lease. This happens when you `cd` into the wrong worktree or the branch name in your current worktree doesn't match the claimed gap.

**Fix (1 command):**
```bash
cd $(chump --leases | grep $(basename $(pwd)) | head -1 | awk '{print $NF}') && git push -u origin HEAD
```
Or if abandoning:
```bash
chump --release
```

---

## 3. Git Worktree Add Failed

**Symptom:**
```
[ci-retrigger] ERROR: could not create worktree for chump/my-branch
```
Or:
```
fatal: 'chump/my-branch' is not a valid remote branch
```

**Cause:** The branch doesn't exist on `origin`, the remote is unreachable, or git permissions are wrong. Usually happens after a force-push or when the branch was deleted upstream.

**Fix (1 command):**
```bash
git fetch origin && git worktree add /tmp/wt chump/my-branch --detach
```
If branch truly doesn't exist:
```bash
git push -u origin <local-branch>
```

---

## 4. Release Failed — No Such Session

**Symptom:**
```
chump --release: no such session 'session_01ABC...' in active leases.
Use 'chump --leases' to list all active sessions.
```

**Cause:** You're trying to release a session that doesn't have an active lease. The lease may have already been released, TTL expired, or the session ID is wrong.

**Fix (1 command):**
```bash
chump --leases
```
Then verify your session ID matches one in the list. If expired, the lease was cleaned up automatically.

---

## 5. No Active Lease for Session

**Symptom:**
```
chump gap ship: no active lease for session_id=session_01ABC... — claim one first (chump --claim --paths=...)
```

**Cause:** You're trying to ship a gap but you don't have an active lease for it. You may have released it, let it expire, or you're in the wrong session.

**Fix (1 command):**
```bash
chump claim <GAP-ID> --role implementer --scope my-module
```
Then make your changes and ship.

---

## 6. P0 Budget Exceeded

**Symptom:**
```
chump gap set: open P0 budget (5) exceeded — currently 6 open P0 gaps; refusing to promote <GAP-ID> to P0 (CREDIBLE-1543).
```

**Cause:** You're trying to set a gap to P0 priority, but the fleet already has 5 open P0 gaps. The P0 budget is capped at 5 to prevent overload.

**Fix (1 command):**
```bash
chump gap list --priority P0 --status open
```
Review which P0 gaps can be demoted or shipped first. Then:
```bash
chump gap set <OLD-P0-GAP> --priority P1
```
Now you can promote your gap to P0.

---

## 7. Lease Release Failed After Max Attempts

**Symptom:**
```
lease release failed after 3 attempts: ...
Caused by: chump --release exited with 1
```

**Cause:** `chump --release` subprocess call failed repeatedly. Usually a file permission issue, corrupt lease file, or state.db lock timeout.

**Fix (1 command):**
```bash
ls -la .chump-locks/ && sqlite3 .chump/state.db ".tables" && chump --release --force
```
Or manually remove the lease:
```bash
rm .chump-locks/<SESSION-ID>.json && git checkout --orphan main 2>/dev/null && git worktree list
```

---

## 8. Git Push Failed

**Symptom:**
```
ERROR: git push failed for chump/my-branch
```
Or:
```
fatal: 'origin' does not appear to be a 'git' repository
```

**Cause:** Network issue, permission denied, or wrong remote. Can also happen if the branch was force-deleted upstream.

**Fix (1 command):**
```bash
git push -u origin HEAD --force-with-lease
```
If permission denied:
```bash
git config --global user.email "you@example.com" && git config --global user.name "Your Name" && git push -u origin HEAD
```

---

## 9. Git Rebase Failed — Merge Conflict

**Symptom:**
```
CONFLICT (content): Merge conflict in src/foo.rs
ERROR: rebase conflict on chump/my-branch — filing STUCK, skipping push
```

**Cause:** Your branch is BEHIND the base branch and rebase found conflicting changes. This is expected when multiple people touch the same files.

**Fix (1 command):**
```bash
git status | grep "both modified" | awk '{print $NF}' | xargs -I {} vim {}
```
Resolve conflicts manually, then:
```bash
git add . && git rebase --continue
```

---

## 10. BEHIND Merge Queue — Auto-Rebase Needed

**Symptom:**
```
PR #123 is BEHIND — triggering auto-rebase
```

**Cause:** Your PR's base branch (`main`) has moved ahead of your branch. CI may fail until rebased.

**Fix (1 command):**
```bash
git fetch origin main && git rebase origin/main && git push -f
```
Or use the queue auto-rebase:
```bash
chump fleet queue-tender --apply
```

---

## 11. Pre-commit Hook Violation

**Symptom:**
```
chump preflight: cargo fmt --all -- --check failed
  Run: cargo fmt --all
```
Or:
```
chump preflight: clippy found warnings — fix with: cargo clippy --fix
```

**Cause:** Your code doesn't pass formatting or linting checks before push.

**Fix (1 command):**
```bash
cargo fmt --all && cargo clippy --fix --allow-dirty && chump preflight
```

---

## 12. Cost Budget Exceeded — Hard Cap Triggered

**Symptom:**
```
chump cost-watch: 🔴 hard-cap triggered — today's spend $45.23 exceeds budget $30.00/day
```

**Cause:** Daily API spend (Claude, GitHub, etc.) exceeded the hard limit configured for the fleet.

**Fix (1 command):**
```bash
bash scripts/coord/oauth-token-refresh.sh && CHUMP_COST_BUDGET_USD=100 chump cost-check
```
Or review spend:
```bash
chump cost-leaderboard --window 1h
```

---

## 13. Dirty Worktree — Uncommitted Changes

**Symptom:**
```
chump verify-claim-branch: WARN worktree dirty; refusing push (uncommitted changes present)
```
Or:
```
[chump-commit] ERROR: This worktree has already been shipped.
```

**Cause:** You have uncommitted changes in your worktree after a ship, or you're trying to push with dirty working tree.

**Fix (1 command):**
```bash
git status | grep "modified:" | awk '{print $NF}' | xargs git add && git commit -m "fixup: cleanup" && git push
```
Or discard:
```bash
git checkout -- . && git clean -fd
```

---

## 14. Stale Lease — TTL Expired

**Symptom:**
```
chump verify-claim-branch: WARN lease TTL expired for <GAP-ID>
Active lease for gap INFRA-123 expired at 2026-05-14T10:23:00Z
```

**Cause:** Your lease TTL (time-to-live) expired. By default leases last 3600 seconds (1 hour). If you took longer, the lease was cleaned up.

**Fix (1 command):**
```bash
chump claim <GAP-ID> --ttl 7200
```
Or extend the current lease:
```bash
chump lease extend --ttl 7200
```

---

## 15. Conflict in Git Index

**Symptom:**
```
[chump-commit] ERROR: could not acquire git index mutex after 30s.
Another process is holding the lock.
```

**Cause:** Another `git` or `chump` process is running in the same worktree, holding the index lock (`.git/index.lock`).

**Fix (1 command):**
```bash
rm .git/index.lock && git status && chump commit -m "retry message"
```
Or list conflicting processes:
```bash
lsof | grep ".git/index.lock"
```

---

## 16. Failed to Create Worktree — Path Conflict

**Symptom:**
```
fatal: 'worktrees/my-branch' already exists
```

**Cause:** A worktree already exists at that path, or the directory is not empty.

**Fix (1 command):**
```bash
git worktree remove --force worktrees/my-branch && git worktree add worktrees/my-branch -b my-branch origin/main
```
Or use `chump claim` which handles cleanup:
```bash
chump claim <NEW-GAP-ID>
```

---

## 17. Worktree Gitdir Corruption — Symlink Mismatch

**Symptom:**
```
chump verify-claim-branch: WARN worktree gitdir mismatch — cwd=/private/tmp/xyz resolved_toplevel=/Users/jeff/Projects/chump (INFRA-779)
emit event kind=worktree_gitdir_corrupt
```

**Cause:** Linked worktree's gitdir doesn't resolve to the current working directory. Happens on macOS when `/tmp` → `/private/tmp` symlink exists and concurrent claims corrupt the back-reference.

**Fix (1 command):**
```bash
GIT_DIR=$(git rev-parse --git-dir) && GIT_WORK_TREE="$(pwd)" git rev-parse --show-toplevel
```
If wrong, reclaim:
```bash
chump claim --repair
```

---

## 18. Gap Reserve Similarity Warning — Duplicate Title

**Symptom:**
```
⚠️  High title similarity to INFRA-456: "Fix auth bug in login flow"
Current title: "Fix login auth edge case"
Similarity: 0.82 (threshold: 0.65)
Proceed? [y/N]
```

**Cause:** You're trying to reserve a gap with a title very similar to an existing gap. This catches likely duplicates.

**Fix (1 command):**
If it's a real duplicate, link to the original:
```bash
chump gap set <NEW-ID> --depends-on INFRA-456 && chump gap set <NEW-ID> --status closed
```
If intentionally different:
```bash
chump gap reserve --title "Fix login auth edge case" --force-duplicate
```

---

## 19. Git Commit Failed — Identity Not Set

**Symptom:**
```
fatal: unable to auto-detect email address (got 'jeff@machine.local')
chump commit: error — please tell me who you are
```

**Cause:** Git `user.email` and `user.name` are not configured.

**Fix (1 command):**
```bash
git config --global user.email "your-email@example.com" && git config --global user.name "Your Name" && git commit -m "message"
```

---

## 20. Failed to Fetch Remote — Network or Auth Issue

**Symptom:**
```
fatal: unable to access 'https://github.com/repairman29/chump.git': 403 Forbidden
```
Or:
```
ERROR: Repository not found.
fatal: Could not read from remote repository.
```

**Cause:** Network is down, SSH key missing, or insufficient GitHub permissions.

**Fix (1 command):**
If auth issue:
```bash
gh auth login && git fetch origin
```
If network issue:
```bash
ping -c 1 github.com && git fetch --verbose origin
```

---

## Diagnostic Commands Cheat Sheet

Run these in order when you hit an error and need context:

```bash
# Session and lease status
chump --leases                                    # List all active sessions and leases

# Git state
git status                                        # Working tree state
git rev-parse --show-toplevel                     # Current repo root (catches gitdir corruption)
git worktree list --porcelain                     # All linked worktrees

# Gap and store state
chump gap list --status open | head -10           # Open gaps
sqlite3 .chump/state.db "SELECT COUNT(*) FROM gaps WHERE status='open';"  # Total open

# Cost and budget
chump cost-check                                  # Daily spend and budget
chump fleet doctor                                # Overall health check

# Pre-push safety
chump verify-claim-branch                         # Verify branch matches lease
bash scripts/setup/chump-fleet-bootstrap.sh --check  # Fleet bootstrap health
```

---

## Recovery Playbook: Stuck Session

If you're completely stuck on a session:

```bash
# Step 1: See what you've got
chump --leases
git status
git worktree list

# Step 2: Decide — ship or abandon?
# Option A: Save work (ship)
bash scripts/coord/bot-merge.sh --gap <GAP-ID> --auto-merge

# Option B: Abandon (release)
chump --release

# Step 3: Clean up
git worktree remove --force <PATH>
rm .chump-locks/<SESSION-ID>.json 2>/dev/null || true

# Step 4: Resume
chump claim <NEW-GAP-ID>
```

---

## See Also

- **Git Worktree Guide:** [`docs/process/CLAIMING_DISCIPLINE.md`](./docs/process/CLAIMING_DISCIPLINE.md) — when and how to create linked worktrees
- **Ship Pipeline:** [`CLAUDE.md` → Ship pipeline](./CLAUDE.md#ship-pipeline-always) — the guaranteed-safe sequence for shipping
- **Lease Management:** [`docs/process/LEASE_HYGIENE.md`](./docs/process/LEASE_HYGIENE.md) — lease lifecycle, TTL, orphan cleanup
- **Pre-commit Discipline:** [`CLAUDE.md` → Local CI discipline`](./CLAUDE.md#local-ci-discipline-mandatory-infra-1673) — format/clippy checks before every push
