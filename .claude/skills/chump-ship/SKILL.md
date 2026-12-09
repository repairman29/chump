---
name: chump-ship
description: Ship one change through Chump/ChumpOS's gate gauntlet from any session, and diagnose stuck ships. Knows the CI pipeline: the ONE branch-protection required check (`verified`, confirmed live 2026-12-09), the *-required aggregator pattern, why a CANCELLED check blocks silently, and the doc-only/script-only express lanes that skip preflight and the cargo-test gate. Use when claiming or shipping a Chump gap (chump claim, bot-merge, gap ship), when a Chump PR is stuck (BLOCKED, armed-but-not-merging, closed-without-merge, no PR appeared), when bot-merge or a git hook fails, when the pre-push test gate false-reds (CREDIBLE-175 env race — verify with nextest before believing it), or when reserving gaps (outcome/evidence requirements). Built 2026-08-06 from nine pipeline failure modes; extended 2026-08-07 with the CI map, express lanes, and five more found live; extended 2026-12-09 with the live lander map (review organ, pr-lander, rebaser, mutants organ per node), the merge=union false-conflict, the INFRA-3808 already_satisfied trap, and the non-Rust mutants hold (RESILIENT-2317).
---

# chump-ship — one change through the gauntlet

Works from ANY cwd (fleet sessions usually aren't in ~/Projects/Chump).
Chump's CLAUDE.md is doctrine and still binds; this is the operator procedure
plus the failure→remedy table. **Signal ≠ outcome applies to every step: the
log saying "armed"/"shipped" is a signal — verify against GitHub/state.db.**

## Canonical flow

1. **Reserve** (new work): `chump gap reserve --domain D --title "PILLAR: ..." --priority P --effort E`
   - P0/P1 require `--outcome <id>` (MISSION-045). P0/P1 in RESILIENT/MISSION/CREDIBLE
     also require `--evidence "COMMAND: ... OUTPUT: ... THEORY: ... ALT: ..."` (CREDIBLE-106).
   - Then `chump gap set <ID> --description ... --acceptance-criteria "a|b|c"` and
     `chump outcome link <ID> --outcome <OUTCOME>`.
2. **Preflight + claim**: `chump gap preflight <ID>` (stop on fail), then
   `chump claim <ID> --paths "csv"` → worktree `/tmp/chump-<id>`, branch `chump/<id>-claim`.
3. **Work in the worktree.** Rust/scripts touched → run `chump preflight` and the
   matching `scripts/ci/test-*.sh` before shipping. Net-new `docs/*.md` → commit
   body needs a `Net-new-docs: +1` trailer (docs-delta gate blocks otherwise).
4. **Commit**: `bash scripts/coord/chump-commit.sh <files> -m "<GAP-ID>: subject"` —
   gap ID in the subject is enforced by the pre-commit hook.
5. **Ship**: `bash scripts/coord/bot-merge.sh --gap <ID> --auto-merge > /tmp/bm.log 2>&1`
   - **NEVER pipe bot-merge into head/grep** — SIGPIPE kills it mid-run with exit 0
     and no PR. Redirect to a file, grep the file after.
6. **Verify independently**: `gh pr view <N> --json state,mergedAt,autoMergeRequest`.
   Armed + all-green merges itself. Trailing "Terminated: 15 sleep" lines in the
   log are watchdog cleanup noise, not failure.
7. **After merge**: `chump gap show <ID>` — if still open, run
   `chump gap ship <ID> --closed-pr <N>` (auto-close INFRA-154 misses; delete this
   step when CREDIBLE-204 ships). Confirm no lease left:
   `.chump-locks/claim-<id>-*.json` gone AND
   `sqlite3 .chump/state.db "SELECT * FROM leases WHERE gap_id='<ID>'"` empty.

## Failure → remedy (each entry cites its receipt; delete entries whose gap ships)

| Symptom | Cause | Remedy |
|---|---|---|
| bot-merge exits 0, log ends early, **no PR exists** | You piped its output (SIGPIPE) | Re-run with `> file 2>&1` |
| pre-push: `BLOCKED (INFRA-719): direct push of gap branch` | Gap branches ship only via bot-merge | Use bot-merge; don't hand-push |
| `[preflight] FAIL — live-claimed by session <YOUR OWN>` | bot-merge in the worktree can't see your own lease (INFRA-3446/3455 reconcile misses; gap filed: RESILIENT-237) | `sqlite3 <main>/.chump/state.db "DELETE FROM leases WHERE gap_id='<ID>' AND session_id='<yours>'"` + delete the lock file, re-run bot-merge |
| exit 22: `INFRA-3532 ... MERGED PR but HEAD carries an unshipped diff` | Branch-name reuse — a second slice of an already-shipped gap | Prefer: **re-mint under a fresh gap ID** (reserve slice-2 gap, claim, cherry-pick, retitle commit, bot-merge). The printed bypass-env recovery works but trips session permission classifiers |
| `gap ship: branch is N behind (threshold 15)` or AUTO-FETCH refuses | Main checkout stale + dirty | Restore fleet churn (`git checkout -- docs/gaps/*.yaml` — retired-mirror writer, ZERO-WASTE-042), then `git -c pull.rebase=false pull --ff-only origin main` (repo defaults to rebase-pull, which demands a clean tree) |
| PR OPEN forever: `BLOCKED` + zero failures + armed | A **required** check (audit / test / ACP smoke) concluded **CANCELLED** (concurrency race) — cancelled-required blocks silently | `gh pr view N --json statusCheckRollup` and check those three names' conclusions; `gh run rerun <run-id>` for each cancelled run |
| PR reads CLOSED unexpectedly | (a) seconds-wide API race: merged PRs briefly read CLOSED — check `mergedAt` first; (b) close-superseded-prs closed it because the gap was bookkept done on an earlier slice | (a) nothing; (b) re-mint remainder under a fresh gap (see INFRA-3532 row) |
| Main checkout on a `respawn-N` branch / not on main | Respawn daemon parked it (RESILIENT-236) | Verify content merged (`git diff origin/main <sha>` empty), `git switch main`, delete respawn branches |
| `chump claim` fails: branch already exists | Stale claim branch from a prior slice | `git cherry origin/main <branch>` — all `-` = merged residue, `git branch -D` it, re-claim |
| Dirty `docs/gaps/*.yaml` keep reappearing | Retired-mirror writer still syncs them (ZERO-WASTE-042) | Safe to `git checkout --`; state.db is canonical |

## Reserve-before-filing dedupe (DOC-082 doctrine)

Before filing a ship-gap for found/stranded work:
`git log origin/main -- <files>` and scan recent merged-PR subjects — the fleet
may have already shipped it under another ID (this exact miss produced a
superseded gap within minutes, twice in one day).

## The CI pipeline — what actually gates a merge (mapped 2026-08-07)

**Exactly ONE check is branch-protection REQUIRED on main: `verified`** (the
ci.yml aggregator). Confirmed live 2026-12-09 with
`gh api repos/repairman29/Chump/branches/main/protection/required_status_checks --jq .contexts`
→ `["verified"]`; the ruleset says the same. The 2026-08-07 claim of three
required checks (`audit` / `test` / ACP smoke) is STALE — those now feed
`verified`. Re-run that command before trusting this line again.

Everything else (`clippy`, `cargo-test`, `fast-checks`, `e2e`, `integration-test`)
rolls up into `verified` via the `*-required` aggregator pattern: `clippy-required`,
`cargo-test-required`, `fast-checks-required` each `needs: [<lane job>]` with
`if: always()`, so a **skipped** lane still reports, and a **cancelled** one
blocks silently.

**Consequences worth knowing before you diagnose a stuck PR:**
- A **CANCELLED** required check blocks with zero failures shown. Concurrency
  races cancel jobs routinely — `gh run rerun <id>` is the fix, not a rebase.
- `gh run list --workflow=X` failing ≠ the *named check* failing. Named checks
  are produced by different workflows than you expect; `statusCheckRollup` with
  `.workflowName` per check is the only ground truth (Pattern 14).
- A merged PR briefly reads `state: CLOSED`. **`mergedAt` is ground truth** —
  check it before diagnosing anything.

## Express lanes — doc-only and script-only pushes skip the heavy gates

The lane logic lives in the **pre-push hook**, not `ci.yml`:
- `pre-push:192` — a push with zero rust/scripts content is a doc-only PR;
  **preflight is skipped** ("preflight has nothing useful").
- `pre-push:638` — the **cargo-test gate SKIPS when no `.rs` files changed** in
  the push range (docs-only / sh-only).

**So a docs-only change ships in a fraction of the time.** Do not run the full
gauntlet on a doc PR out of habit — and when a doc PR *is* slow, that is a
signal something non-doc snuck into the range.

**CI skips the heavy lanes too — measured on DOC-085 (doc-only), 2026-08-07:**
`clippy`, `cargo-test`, `e2e`, `tauri-cowork-e2e`, ACP real-client, ACP
force-fire and system-integration all **SKIPPED** (20 skipped / 20 run), while
`clippy-required` and `cargo-test-required` still reported SUCCESS via the
aggregator pattern. The skipping is keyed on the **`rust`** lane output (used in
3 `if:` conditions), NOT on `docs_only` — that one is computed and consumed
nowhere, so do not grep for it and conclude the lane is unwired.

**The real cost floor on a doc PR is the Audit workflow: ~11-12 minutes**
(4 audit shards + gaps-integrity + gap-status-check). Everything heavy is
already off.

**And the dominant latency is not CI at all — it is trigger reliability.**
DOC-085 sat **2h35m with zero CI runs** after opening; the pipeline only fired
once the PR was closed/reopened, then merged 9 minutes later. Before optimizing
checks, check that CI *started*: `gh run list --branch <branch>` returning
nothing is the signal. Close/reopen re-fires it (and drops auto-merge — re-arm
through `bot-merge.sh --auto-merge`, never `gh pr merge --auto` by hand: the
review organ merges head-pinned on its own verdict and hand-arming bypasses it).

## Failure modes found live 2026-08-07 (add to the remedy table)

| Symptom | Cause | Remedy |
|---|---|---|
| pre-push cargo-test fails ~19-21 tests in `repo_path` / `repo_tools` / `tool_middleware`, but the same tree passes `cargo nextest` | **CREDIBLE-175 thread-shared env race.** `cargo test` shares a process; `ALMANAC_HOME`/`CHUMP_REPO` races poison unrelated tests. CI uses nextest (process-isolated) and never sees it. **Base main fails this the same way** — A/B it before believing your diff caused it | Verify with `cargo nextest run --bin chump`. If green, the gate is false-red: `CHUMP_TEST_GATE=0` **with a `Test-Gate-Bypass:` trailer naming the evidence**. Root cause filed INFRA-3534/3535 |
| `bot-merge --recovery` push blocked by INFRA-719 "direct push of gap branch" — *by bot-merge itself* | Recovery fast-path never exports `CHUMP_BOT_MERGE_IN_PROGRESS=1` (the normal path does, at the §5 push step) | Prefix the command with `CHUMP_BOT_MERGE_IN_PROGRESS=1`. Filed INFRA-3536 |
| Recovery mode pushes fine, then dies at "pr create/update" | Its `gh pr create --json number` uses a flag `gh pr create` does not support | Fall back to the documented manual path: `gh pr create --base main` then `gh pr merge <N> --auto --squash`. Same INFRA-3536 |
| `chump gap ship` refuses: AUTO-FETCH says local main is behind and cannot pull with uncommitted changes | Main checkout dirty with `docs/gaps/*.yaml` churn from the retired-mirror writer (ZERO-WASTE-042) | `git checkout -- docs/gaps/` (state.db is canonical), then `git -c pull.rebase=false pull --ff-only origin main` |
| Stage watchdog kills bot-merge at exactly 300s mid-build | INFRA-1422 stage-budget circuit breaker on a cold build | Re-run with `CHUMP_BOT_MERGE_RECOVERY_MODE=1` (warm cache), as the error itself prescribes |

## Who actually lands PRs (live map, verified 2026-12-09 via `systemctl --user`)

Nothing on the MacBook Air lands, rebases or builds anything any more (Mac is a
roamer: checkout/edit/git/gh are fine there, cargo and target dirs are not).
Landing is done by systemd user timers on the Linux nodes:

| Node | Timer | Cadence | Role |
|---|---|---|---|
| closetjunky | `chump-review-organ.timer` | 15 min | even PR shard, writes VERDICT comment, merges head-pinned (`gh pr merge --squash --match-head-commit`) when APPROVE + `verified` green, dispatches CHANGES-REQUIRED repairs (cap 1 per tick until RESILIENT-2261 lands) |
| cuphead | `chump-review-organ.timer` | 15 min | odd shard, `--no-repair` |
| cuphead | `chump-mutants-organ.timer` | 20 min | RESILIENT-2219; enabled 2026-12-09; only clears `.rs` gate files under `crates/` |
| slim | `chump-pr-lander.timer` | 10 min | arms APPROVEd, un-held PRs; re-enabled 2026-12-09 15:40Z |
| slim | `chump-armed-pr-rebaser.timer` | 20 min | rebases DIRTY armed PRs, max 3 per cycle; re-enabled 2026-12-09 |
| slim | `chump-trunk-sentinel.timer` | 2 min | TRUNK_GREEN watch, ported from the Mac 2026-12-09 |

**The review organ never arms auto-merge**; it merges on its own verdict. So
"armed" is pr-lander's signal, "merged" is the organ's. Check which one you are
waiting on before diagnosing. Verify the map before relying on it:
`ssh <node> 'systemctl --user list-timers --no-pager | grep -iE "lander|rebaser|review|mutants"'`
and read `~/chump/paused-timers.txt` on each node (empty on slim and closetjunky
as of 2026-12-09). pr-shepherd, dup-pr-detector, ci-flake-rerun and
conflict-resolution-consumer were inactive everywhere on that date.

**Verdict freshness:** the organ re-pins its verdict to the current head every
tick. On 2026-12-09 all 61 open PRs carried a verdict for their current head, so
"stale pinned verdict" was an empty class. Read the head SHA in the VERDICT
comment before assuming staleness.

## Failure modes found live 2026-12-09 (61 open PRs triaged against GitHub REST + organ journals)

| Symptom | Cause | Remedy |
|---|---|---|
| Organ-APPROVEd PR reads CONFLICTING / `mergeStateStatus: DIRTY`, but a local rebase onto main is clean; organ logs "genuine conflict — author repair needed" every tick | `.gitattributes` gives `scripts/ci/preflight-extra-test-scripts.txt` `merge=union`; **GitHub ignores merge drivers server-side**, so `gh pr update-branch --rebase` refuses too (RESILIENT-2292 open; RESILIENT-1618 recorded the mechanism) | Rebase on a fleet node (closetjunky; never the Mac) in a throwaway worktree with hooks on, `git push --force-with-lease`, do NOT arm; the organ re-reviews the new head and merges. 2026-12-09: #5984 #5986 #6007 #6068 cleared this way |
| `review-needs-mutants` label never clears; PR touches `ci.yml`, `bot-merge.sh`, `pre-commit`, `review-hold.yml`, `audit.yml` | The organ holds any PR touching a `CHUMP_SHIP_GATE_GLOBS` file until a cargo-mutants record exists, but cargo-mutants cannot mutate non-Rust, and `mutants-organ-tick.sh` filters to `crates/**/*.rs`. 19 of 20 held PRs could never clear. ZERO-WASTE-164's wire rule adds a ci.yml row to every new scripts/ci test PR, so each one is held on arrival | RESILIENT-2317 (P1) decides the clearing path. Until it ships: do not expect the mutants organ to clear a non-Rust hold; it needs Jeff |
| Repair dispatch dies at `[preflight] FAIL <gap> — already done` while the gap's PR is still OPEN | INFRA-3808 worker auto-close (`worker.sh` ~3388-3420 + `detect_already_satisfied.py`) marks the gap `already_satisfied` on the agent's "already shipped in PR #N" claim without checking #N merged | RESILIENT-2316 (P1). Reopening the gap is a hub store write → Jeff: `chump gap set <ID> --status open` on closetjunky. Then pick one PR per dup pair |
| PR BLOCKED on `pr-hygiene`, title has no gap id (bot PRs: capabilities regen, weekly audit, bot-merge staging; or your own quick fix) | INFRA-8594 title guard | Retitle with a gap id; bot titles are CREDIBLE-1743's problem, not yours |
| github-actions bot PR has **zero CI runs** and close/reopen does not help | The `github-actions` token cannot trigger workflows | Needs a PAT or GitHub App to open the PR; otherwise close it. Not a rerun problem |
| PR title names gap X but the branch is `chump/Y-claim` | The ZERO-WASTE-164 census fixer retitles PRs to its own gap id | Trust the branch name for the real gap; check the gap exists in the store (some were lost in the 2026-12-08 store wipe, e.g. RESILIENT-2257) |
| Five+ open PRs carry the same gap id | Duplicate slices (fixer re-runs) plus the INFRA-3808 trap above | One PR per gap: pick the one with the better verdict/CI, close the rest, record the choice in the gap |

**What did NOT need doing on 2026-12-09, so check before you reach for it:** no
required check had concluded CANCELLED, so `gh run rerun` was never the fix;
every red `verified` was a real failing lane.

## Post-merge is not automatic

`chump gap show <ID>` after merge — the INFRA-154 auto-close **misses**. Run
`chump gap ship <ID> --closed-pr <N>` when it does. Then confirm the lease is
gone (`.chump-locks/claim-<id>-*.json` absent AND the `leases` row empty), and
clean the worktree only after `git cherry origin/main <branch>` shows all `-`.
