# Private ship lane (CREDIBLE-1484)

## Problem

Fleet workers have exactly one ship path by default: a PR into the public
`repairman29/chump` repo. A gap whose work must stay private (tagged for
`chump-proprietary`, `chump-registry`, or any other private sibling repo)
could not be handed to a worker at all — it sat parked as blocked and was
hand-driven by the operator.

## How a gap opts into the private lane

Tag the gap's `skills_required` field with:

```
private_repo:<owner>/<repo>
```

Same convention as the existing `external_repo:<owner>/<repo>` tag
(`crates/chump-handoff/src/external_repo_schema.rs`): lowercase, exactly one
colon, exactly one slash, non-empty owner and repo. Example:

```
private_repo:repairman29/chump-proprietary
```

A gap without this tag is unaffected — it ships through the normal public
lane exactly as before.

## Claiming and shipping

```bash
scripts/coord/private-ship-claim.sh <GAP-ID> [--role ROLE] [--session ID]
```

What it does, in order:

1. Reads the gap's `skills_required` and extracts the `private_repo:` tag.
   No tag, or a malformed tag → refuse, exit 1. This is not a private-lane
   gap; do not hand-claim it through this script.
2. Checks push access to the named repo via `gh api repos/<owner>/<repo>
   --jq .permissions.push`. Anything other than a literal `true` — missing
   repo, unauthenticated `gh`, a read-only deploy key, a network error — is
   collapsed into the same refusal. **There is no distinction between "I
   can't tell" and "no access"; both refuse.**
3. Writes the canonical lease via `chump claim <GAP-ID> --lease-only` so
   state.db / the picker still sees the gap as claimed. This step creates
   **no worktree inside the chump repo** — lease bookkeeping only.
4. Clones (or reuses + fetches) a worktree of the **private** repo under
   `${CHUMP_PRIVATE_WORKTREE_BASE:-/tmp}/<repo>-<gap-id-lower>`, whose own
   `origin` remote is that private repo, and checks out
   `chump/<gap-id-lower>-private`.

From there, ship with the **existing, unmodified** `bot-merge.sh`:

```bash
cd /tmp/<repo>-<gap-id-lower>
bash <chump-repo>/scripts/coord/bot-merge.sh --gap <GAP-ID> --auto-merge
```

No change to `bot-merge.sh` was needed: it pushes to `origin` and lets
`gh pr create` infer the target repo from the cwd's own remote. Since the
worktree's origin is the private repo, the branch, the PR, and the PR
title/body all land there — never in the public chump repo. AC2's
guarantee (nothing touches the public repo during this run: no branch, no
gap YAML, no PR) is a direct consequence of this worktree isolation, not a
separate check to maintain.

## Fail-closed rule (AC3)

A worker that cannot resolve or push to the named private repo **refuses
the gap** with a non-zero exit and a clear stderr message. It never falls
back to claiming or shipping the gap against the public repo. There is no
flag to override this — the only way to ship a `private_repo:`-tagged gap
publicly is to remove the tag, which is an explicit, auditable edit to the
gap record, not a runtime fallback.

## Known follow-up (not blocking this gap)

`chump gap ship --closed-pr <N>` assumes `<N>` is a PR number in the
**public** chump repo (CHUMP_BYPASS_CLOSED_PR_GUARD was needed for the
first hand-driven private ship, CREDIBLE-1480 via chump-proprietary#2). A
repo-qualified `closed_pr` (e.g. `repairman29/chump-proprietary#2`) is
tracked separately — this lane does not require it to satisfy its own
acceptance criteria.

Wiring `private_repo:`-tagged gaps into the live `worker.sh` picker loop
(today's picker blanket-excludes `SWARM-*` rather than routing by tag) is
also a fast-follow — out of scope here to avoid touching that hot path
in the same change that introduces the primitive.
