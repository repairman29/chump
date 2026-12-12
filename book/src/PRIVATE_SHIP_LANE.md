# Private ship lane (CREDIBLE-1484)

Gaps whose work must stay private carry the tag `private_repo:<owner>/<repo>`
(in `skills_required` or `notes`), e.g. `private_repo:repairman29/chump-proprietary`.

## Worker behaviour (`scripts/dispatch/worker.sh`, `scripts/dispatch/lib/private-lane.sh`)
1. After picking a gap the worker reads the tag and calls `private_lane_resolve`.
2. On success the worktree is created from the **private** clone
   (`~/.chump/private/<repo>` or `$CHUMP_PRIVATE_REPOS_BASE/<repo>`), branching off its `origin/main`.
3. The agent ships via `scripts/coord/bot-merge.sh` from that worktree; its `origin` is the
   private repo, so the branch and PR live only there. The public repo gets no branch, YAML or PR.

## Fail-closed rule
If the clone is missing, its `origin` does not match the tag, the repo is the public repo, or
`git ls-remote origin` fails (no access), the worker **refuses** the gap (`private_lane_refused`
stuck event, lease released) with a `private-lane: REFUSE — ...` error. It never falls back to the public repo.

## bot-merge
bot-merge operates on the worktree's own `origin`; run from a private-lane worktree it opens the PR
in the private repo. Never run it from a public worktree for a private gap.
Test: `scripts/ci/test-private-lane.sh`.
