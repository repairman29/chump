#!/usr/bin/env bash
# review-organ-tick.sh — CREDIBLE-1542 (PHASE-R R3): the organ that performs the
# delegated independent review for a code-reviewer ESCALATE, so an escalated PR
# no longer waits for a human or an architect session (operator decision
# 2026-10-18: Jeff is not a developer).
#
# ONE bounded tick. For each open PR whose CURRENT head has no verdict yet:
#   (a) skip drafts, fork PRs (never arm a fork), and own-lane PRs;
#   (b) if the diff touches a GATE FILE and no sandboxed mutant runner exists,
#       the organ cannot satisfy the mutation rule read-only. CREDIBLE-1600: it
#       can still clear the hold when a mutant-capable review RECORD for THIS
#       exact PR-diff patch-id has been posted under the organ marker format by
#       the trusted login (`head: <sha>`, `patch-id: <id>`, a line per mutant
#       stating KILLED or SURVIVED). The organ accepts that record ONLY when its
#       patch-id equals the current head PR diff patch-id and it names at least
#       one mutant and it was authored by the trusted login — otherwise it is
#       ignored (fail closed). With a valid record the organ runs its OWN model
#       review and arms on model APPROVE PLUS that record (never the record
#       alone). WITHOUT a valid record it posts VERDICT: CHANGES REQUIRED with
#       `mutants: NOT RUN …` and labels the PR `review-needs-mutants` — it never
#       APPROVEs a gate-file PR blind (repair item 8) and does NOT dispatch an
#       author repair for this state (it is awaiting a mutant-capable reviewer);
#   (c) otherwise run the independent delta review READ-ONLY via
#       scripts/dispatch/review-ro-claude.sh (no write tools, scoped reads,
#       minimal env, token-scrubbed output — AC2) and parse exactly ONE verdict
#       block, the LAST one (repair item 6);
#   (d) post the verdict as a PR comment whose FIRST line is exactly
#       `VERDICT: APPROVE` or `VERDICT: CHANGES REQUIRED`, that embeds
#       `head: <sha>` and carries a `mutants:` line (AC1/AC5);
#   (e) apply the `review-held` label to any PR without a current APPROVE and
#       remove it on APPROVE;
#   (f) ARM only on a WRITTEN APPROVE for the current head read back from the
#       comment (never a claude exit code — AC3) AND verified-green, HEAD-PINNED:
#       `gh pr merge <pr> --squash --match-head-commit <approved-head>`. It
#       NEVER enables auto-merge (no --auto), so there is no push-during-review
#       or push-after-arm window (repair item 1);
#   (g) on CHANGES REQUIRED, dispatch exactly ONE repair to the author lane,
#       never with --auto-merge (AC4 / repair item 9).
#
# HARD RULES (Chief 2026-10-20): no CHUMP_* env var changes a safety input. The
# claude binary, the review brief, the gate-file list, the scoped read roots and
# the budget are CONSTANTS or explicit CLI args a test passes and the unit never
# passes (--claude-bin, --pr, --self-login, --checkout, --shard, --no-repair). The only env
# knob is the ENABLED kill switch, which can only STOP the organ. --no-repair
# (RESILIENT-2262) = shard node without the canonical store: no repair dispatch,
# no local gap ship; the hub's merged-PR look-back records its landings.
#
# SHIPPED DISABLED: paired with chump-review-organ.{service,timer}; no organ
# manifest line enables it. Rendering + enabling is the operator's step.
#
# Off-switch: CHUMP_REVIEW_ORGAN_ENABLED=0 (default on).
set -uo pipefail
# CREDIBLE-1585: scrub non-allowlisted cloud/DB secrets from the review organ.
unset SUPABASE_SERVICE_ROLE_KEY POSTGRES_PASSWORD AWS_SECRET_ACCESS_KEY STRIPE_SECRET_KEY CHUMP_SUBSTRATE_DB_PASSWORD

[[ "${CHUMP_REVIEW_ORGAN_ENABLED:-1}" == "0" ]] && { echo "[review-organ] disabled via CHUMP_REVIEW_ORGAN_ENABLED=0 — exit"; exit 0; }

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SELF_DIR/../.." && pwd)"

# ── CLI args (the test seam; the unit passes NONE of these). ──
CLAUDE_BIN="claude"
# CREDIBLE-1602 (AC1): the canonical checkout the organ OPERATES on — the one it
# fetches, reviews against, and resolves its gap store from — is $HOME/chump, NOT
# REPO_ROOT (the organ's own code location). The systemd unit runs the script
# FROM the node clone ~/.chumpnode/repo (a standalone clone whose .chump/state.db
# is a stale copy), so anchoring on REPO_ROOT pins the WRONG store. $HOME is the
# sanctioned sandbox seam (a test sets HOME so $HOME/chump resolves inside its
# sandbox); --checkout, which the unit NEVER passes, overrides it for tests that
# cannot relocate HOME. NEVER an env var on this safety input (Chief 2026-10-20).
CHECKOUT="$HOME/chump"
SELF_LOGIN=""          # own-lane skip: a PR authored by the review organ's own lane is not reviewed (CREDIBLE-1608)
SKIP_SAME_LOGIN_NON_FLEET=1
REPO=""                # owner/repo; empty = current checkout's repo
# CREDIBLE-1589 / CREDIBLE-1596 (AC3): the lane-1 Rust slice (`chump dispatch
# --repair`) is wired, so the repair dispatch path is ON by default.
# --disable-repair (and --enable-repair) are test seams that the systemd unit
# never passes.
ENABLE_REPAIR=1
# RESILIENT-2262: --no-repair makes this node a review/arm/merge SHARD that does
# not hold the canonical gap store (cuphead, ASK-090): no repair dispatch (every
# one died at preflight "not found in state.db" and burned the attempt ceiling)
# and no post-merge `gap ship` into the local replica — the landing is delegated
# to the canonical hub, whose organ ships it from its merged-PR look-back. A CLI
# arg, never an env knob (HARD RULES; the 2026-12-08 stopgap drop-in used
# CHUMP_REPAIR_CAP_*=0 and is retired by this flag). A resolved store that reads
# 0 gaps auto-selects the same mode, loudly (see organ_store_is_empty below).
NO_REPAIR=0
# RESILIENT-2255: --shard odd|even|all partitions the DISCOVERED PR list by PR
# number so two organs (closetjunky + cuphead) never review the same PR in one
# tick. Explicit --pr args are never filtered. A CLI arg, not an env var (HARD RULES).
SHARD=all
declare -a ONLY_PRS=()
ORIG_ARGC=$#
while (( $# )); do
    case "$1" in
        --claude-bin)     CLAUDE_BIN="${2:-}"; shift 2 ;;
        --checkout)       CHECKOUT="${2:-}"; shift 2 ;;
        --self-login)     SELF_LOGIN="${2:-}"; shift 2 ;;
        --skip-same-login-non-fleet) SKIP_SAME_LOGIN_NON_FLEET=1; shift ;;
        --repo)           REPO="${2:-}"; shift 2 ;;
        --pr)             ONLY_PRS+=("${2:-}"); shift 2 ;;
        --shard)          SHARD="${2:-}"; shift 2 ;;
        --enable-repair)  ENABLE_REPAIR=1; shift ;;
        --disable-repair) ENABLE_REPAIR=0; shift ;;
        --no-repair)      ENABLE_REPAIR=0; NO_REPAIR=1; shift ;;
        -h|--help)        sed -n '2,45p' "$0"; exit 0 ;;
        *)                echo "[review-organ] unknown argument '$1'" >&2; exit 2 ;;
    esac
done

[[ "$SHARD" =~ ^(odd|even|all)$ ]] || { echo "[review-organ] --shard must be odd, even or all (got '$SHARD')" >&2; exit 2; }
# RESILIENT-2255: keep a discovered PR number for this organ's shard.
organ_shard_keeps() {
    local n="$1"
    case "$SHARD" in
        odd)  (( n % 2 == 1 )) ;;
        even) (( n % 2 == 0 )) ;;
        *)    return 0 ;;
    esac
}

cd "$REPO_ROOT" || { echo "[review-organ] cannot cd repo root" >&2; exit 1; }

# The gate-file list is the single shared source of truth (CREDIBLE-1590 AC3):
# scripts/coord/lib/ship-gate-files.sh, the same TRUE ship gates CREDIBLE-1576's
# bot-merge arm guard enforces. NEVER read from an env var. scripts/ci/* is NOT a
# gate here — a scripts/ci test change is REVIEWED normally; the organ IS the
# reviewer. Listing scripts/ci/* (the CREDIBLE-1590 bug) held every fleet PR as
# "needs mutants" (nearly all touch a scripts/ci test), so the organ never
# approved and gate 4 never armed.
# shellcheck source=scripts/coord/lib/ship-gate-files.sh
source "$REPO_ROOT/scripts/coord/lib/ship-gate-files.sh"
REVIEW_GATE_FILE_GLOBS=("${CHUMP_SHIP_GATE_GLOBS[@]}")
# The gate-list version a mechanical hold is stamped with (CREDIBLE-1592). Comes
# from the shared constant via chump_ship_gate_list_version — NEVER an env var.
# When the list changes, a head held under the old list is re-evaluated; a real
# model CHANGES REQUIRED carries no such stamp and is never re-reviewed.
GATE_LIST_VERSION="$(chump_ship_gate_list_version)"
# A sandboxed mutant runner does not exist yet; until it does, gate-file PRs are
# held for a mutant-capable reviewer (repair item 8). This is a CONSTANT, not an
# env read — flipping it on without a real runner would defeat the mutation rule.
REVIEW_MUTANT_RUNNER_AVAILABLE=0

# CREDIBLE-1589 (AC3): until the lane-1 Rust slice teaches `chump dispatch` an
# explicit --repair flag (DispatchMode::Repair without the banned
# CHUMP_CLAIM_ALLOW_DUPLICATE_PR env default), a plain repair dispatch onto a
# gap that already has an open PR is refused by claim gate 7 (open-pr-for-gap).
# Dispatching today only burns a guaranteed-refused cycle, so the repair path is
# a CONSTANT switch, OFF by default. --enable-repair (the test seam; the systemd
# unit never passes it) flips it on to exercise the wiring. NEVER read this from
# an env var (Chief 2026-10-20): a safety input stays a constant or an explicit
# CLI arg the unit never passes.
REPAIR_DISPATCH_ENABLED="$ENABLE_REPAIR"

BUDGET_USD="2.00"
MODEL="opus"

# shellcheck source=scripts/coord/lib/review-hold.sh
source "$REPO_ROOT/scripts/coord/lib/review-hold.sh"

# CREDIBLE-1602: resolve the gap store through the ONE resolver
# (scripts/coord/lib/state-store.sh, the exact mirror of crates/chump-store-path
# that every `chump` GapStore call goes through), NEVER ad hoc from the cwd.
# ship_merged_gap pins the chump subprocess to this resolved path so the
# post-merge gap step can never silently retarget a stale store from whatever
# checkout the organ happens to run in. cuphead 2026-10-21: the organ ran from
# ~/.chumpnode/repo (a node clone whose own .chump/state.db was a stale 118KB
# Oct-10 store) and tried to ship DOC-164 there; the gap wasn't in that store so
# `chump gap ship` failed and was log-and-continued, undercounting the PHASE-R
# rollup. The one node must carry one store (fleet-doctor single-store check +
# scripts/coord/archive-stale-gap-store.sh retire the extras).
#
# AC1 (review REQUIRED #1): resolve from $CHECKOUT — the CANONICAL checkout
# ($HOME/chump by default; see CHECKOUT above), NOT $REPO_ROOT (the organ's own
# code location, which in production is the node clone whose store is stale). The
# earlier REPO_ROOT anchor converted "silent wrong store" into "loud wrong store"
# but still never reached the canonical store the AC names.
# shellcheck source=scripts/coord/lib/state-store.sh
source "$REPO_ROOT/scripts/coord/lib/state-store.sh"
ORGAN_GAP_STORE="$(chump_state_db "$CHECKOUT")"
if [[ ! -f "$ORGAN_GAP_STORE" && -f "$HOME/chump/.chump/state.db" && ( -n "$REPO" || "$CHECKOUT" == *"/.chump/external/"* || "$CHECKOUT" == *"froogle"* ) ]]; then
    ORGAN_GAP_STORE="$(chump_state_db "$HOME/chump")"
fi

AMBIENT="${CHUMP_AMBIENT_LOG:-$REPO_ROOT/.chump-locks/ambient.jsonl}"
mkdir -p "$(dirname "$AMBIENT")" 2>/dev/null || true
ts() { date -u +%Y-%m-%dT%H:%M:%SZ; }
log() { printf '[review-organ %s] %s\n' "$(ts)" "$*"; }

GH() { if declare -F chump_gh >/dev/null 2>&1; then chump_gh "$@"; else gh "$@"; fi; }

# ORGAN_LOGIN — the ONLY login whose verdict comments the organ trusts (the
# account it posts as). Not a tunable safety input: it is the organ's IDENTITY,
# resolved from --self-login (the test seam the systemd unit never passes) or, in
# production, from the real authenticated account via `gh api user`. A forged
# `VERDICT: APPROVE / head: <sha>` comment from any other account (anyone can
# comment on a public PR) must NEVER arm a PR — so both the idempotency
# short-circuit (current_head_verdict) and the arm gate (review_hold_allows) only
# count comments authored by this login (CREDIBLE-1542 review REQUIRED). Empty →
# the organ trusts nobody and holds everything (fail closed).
ORGAN_LOGIN="$SELF_LOGIN"
if [[ -z "$ORGAN_LOGIN" ]]; then
    ORGAN_LOGIN="$(CHUMP_GH_CALL_CRITICALITY=background GH api user --jq '.login' 2>/dev/null || true)"
fi

json_str() { printf '%s' "$1" | tr -d '\000-\037' | sed 's/\\/\\\\/g; s/"/\\"/g'; }
emit() { printf '%s\n' "$1" >> "$AMBIENT" 2>/dev/null || true; }
# scanner-anchor: "kind":"review_organ_tick"
# scanner-anchor: "kind":"pr_review_verdict"
# scanner-anchor: "kind":"review_organ_label_error"
# scanner-anchor: "kind":"review_organ_gap_store_miss"
# scanner-anchor: "kind":"review_organ_gap_ship_failed"
# scanner-anchor: "kind":"pr_repair_dispatched"
# scanner-anchor: "kind":"pr_disarmed_negative_verdict"
# scanner-anchor: "kind":"pr_disarm_failed"
# scanner-anchor: "kind":"review_organ_store_empty"
# scanner-anchor: "kind":"review_organ_gap_ship_delegated"
# scanner-anchor: "kind":"review_organ_hub_lookback_shipped"
# scanner-anchor: "kind":"review_auth_failed"
# scanner-anchor: "kind":"review_organ_lookback_refusal_reported"

# RESILIENT-2262: a node whose resolved store holds 0 gaps is NOT the canonical
# hub (a reset or replica store); repairs and ships from it can only fail or land
# in the wrong store. Auto-select --no-repair, loudly. The probe is ONE read-only
# `chump gap list` pinned to the resolved store, read only far enough to tell a
# literal empty list from anything else; a missing binary, a refusal or a
# non-empty list leaves the mode exactly as the CLI said. This detect is a FLOOR
# under the explicit flag, never a substitute: cuphead's replica (a YAML-mirror
# import of ~12.6k gaps) reads non-empty and still must not ship locally, so its
# unit passes --no-repair.
organ_store_is_empty() {
    local out
    # No store file → no probe: `chump gap list` would CREATE an empty store at
    # the pinned path and a fresh hub would wrongly read as a shard (review on
    # #6082). A missing store is left for the post-merge step to fail loud on.
    [[ -f "$ORGAN_GAP_STORE" ]] || return 1
    out="$(CHUMP_REPO="$CHECKOUT" CHUMP_STATE_DB="$ORGAN_GAP_STORE" chump gap list --json 2>/dev/null | head -c 64 | tr -d '[:space:]')"
    [[ "$out" == "[]" ]]
}
if (( NO_REPAIR == 0 )) && organ_store_is_empty; then
    NO_REPAIR=1; ENABLE_REPAIR=0; REPAIR_DISPATCH_ENABLED=0
    emit "$(printf '{"ts":"%s","kind":"review_organ_store_empty","store":"%s","checkout":"%s","shard":"%s"}' \
        "$(ts)" "$(json_str "$ORGAN_GAP_STORE")" "$(json_str "$CHECKOUT")" "$SHARD")"
    log "WARN: the gap store this node resolved ($ORGAN_GAP_STORE) holds 0 gaps — this node is NOT the canonical hub; selecting --no-repair (repairs + post-merge gap ship are delegated to the hub, RESILIENT-2262)"
fi

REVIEWED=0; APPROVED=0; CHANGES=0; HELD_MUTANTS=0; ARMED=0; DISPATCHED=0; SKIPPED=0
# RESILIENT-2232: separate per-tick caps for the two repair kinds so CI-red
# repairs (walked first) no longer starve every CHANGES REQUIRED repair.
DISPATCHED_CHANGES=0; DISPATCHED_CI_RED=0
# RESILIENT-2261: the per-tick dispatch-count caps predate detached dispatch and
# now default to unbounded; the real protection is REPAIR_MAX_LIVE below.
REPAIR_CAP_CHANGES="${CHUMP_REPAIR_CAP_CHANGES:-1000000}"
REPAIR_CAP_CI_RED="${CHUMP_REPAIR_CAP_CI_RED:-1000000}"
[[ "$REPAIR_CAP_CHANGES" =~ ^[0-9]+$ ]] || { log "WARN: CHUMP_REPAIR_CAP_CHANGES='$REPAIR_CAP_CHANGES' is not a non-negative integer; using unbounded"; REPAIR_CAP_CHANGES=1000000; }
[[ "$REPAIR_CAP_CI_RED" =~ ^[0-9]+$ ]] || { log "WARN: CHUMP_REPAIR_CAP_CI_RED='$REPAIR_CAP_CI_RED' is not a non-negative integer; using unbounded"; REPAIR_CAP_CI_RED=1000000; }
# RESILIENT-2232 (review on #6021): the caps count repairs that STARTED. A failed
# dispatch (worktree collision, live lease, refused reset) must not use up the
# tick's cap, or one PR that always fails starves every held PR walked after it.
# REPAIR_ATTEMPT_CAP bounds the total dispatch attempts per tick (success or
# failure) so a wall of failing PRs cannot turn a tick into N dispatch processes.
REPAIR_ATTEMPTS=0
# RESILIENT-2251: repairs are DEFERRED to a final pass so arm + fresh-review work
# over every open PR completes first; each dispatch is wall-capped (seconds).
REPAIR_DISPATCH_WALL_SECS="${CHUMP_REPAIR_DISPATCH_WALL_SECS:-20}"
[[ "$REPAIR_DISPATCH_WALL_SECS" =~ ^[1-9][0-9]*$ ]] || REPAIR_DISPATCH_WALL_SECS=20
# A repair still running at the wall is PENDING (rc 75), never a success: the
# caller writes <pr>-<head>.pending and reconcile_detached_repairs() settles it
# on a later tick from the fixed-name rc/pid files. 5400s = the scope's
# RuntimeMaxSec; past it with no rc the repair is treated as died.
REPAIR_RC_PENDING=75
# set by run_repair_dispatch when the wall expired with no exit code; callers
# test THIS, not the return value, so a real `chump dispatch` exiting 75 inside
# the wall is a plain failure, never mistaken for "pending".
REPAIR_PENDING=0
REPAIR_DETACHED_MAX_SECS=5400
REPAIR_LAUNCHER=""
# The detached child: $1 gap, $2 out, $3 rc file, $4 pid file. It writes its
# exit code ONLY while the pid file still names it: a launch that reconcile
# already reaped or that a later launch for the same (kind, pr, head) replaced
# can never forge an outcome for the new one (the receipt's phases hit exactly
# this on a fast runner: a 15s stub from phase 2 wrote rc=0 into phase 3's file).
# shellcheck disable=SC2016
# RESILIENT-2322: use $BASHPID (never $$). systemd-run --user --scope applies
# systemd unit-style $$ unescaping to its command argv, turning `echo $$` into
# `echo $` and writing literal `$` into the .pid file (making reconcile see
# alive=0 and falsely mark live repairs dead on the next tick). $BASHPID has no
# double-dollar and resolves identically under both `systemd-run --scope` and `setsid`.
REPAIR_CHILD_CMD='echo "$BASHPID" >"$4"; chump dispatch "$1" --backend headless --repair >"$2" 2>&1; rc=$?; [[ "$(cat "$4" 2>/dev/null)" == "$BASHPID" ]] && echo "$rc" >"$3"'
REPAIR_DEFER=1
declare -a REPAIR_QUEUE=()
REPAIR_ATTEMPT_CAP="${CHUMP_REPAIR_ATTEMPT_CAP:-5}"
[[ "$REPAIR_ATTEMPT_CAP" =~ ^[0-9]+$ ]] || { log "WARN: CHUMP_REPAIR_ATTEMPT_CAP='$REPAIR_ATTEMPT_CAP' is not a non-negative integer; using 5"; REPAIR_ATTEMPT_CAP=5; }
REPAIR_STAMP_DIR="${CHUMP_REPAIR_STAMP_DIR:-$CHECKOUT/.chump-locks/changes-repair-dispatched}"
# RESILIENT-2261: live-concurrency bound. Repairs dispatch while the number of
# ALIVE detached repairs (pid files naming a running pid; the pid lives inside
# the chump-repair-*.scope unit, or is the setsid child on the fallback path)
# is below CHUMP_REPAIR_MAX_LIVE (default max(2, cores/2)).
_cores="$(nproc 2>/dev/null || echo 4)"; [[ "$_cores" =~ ^[0-9]+$ ]] || _cores=4
REPAIR_MAX_LIVE="${CHUMP_REPAIR_MAX_LIVE:-$(( _cores / 2 < 2 ? 2 : _cores / 2 ))}"
[[ "$REPAIR_MAX_LIVE" =~ ^[0-9]+$ ]] || { log "WARN: CHUMP_REPAIR_MAX_LIVE='$REPAIR_MAX_LIVE' is not a non-negative integer; using 2"; REPAIR_MAX_LIVE=2; }
REPAIR_BOUND_HIT=0
repair_live_count() {
    local pf pid n=0
    for pf in "${CHUMP_REPAIR_LOG_DIR:-$CHECKOUT/.chump-locks/repair-logs}"/detached-*.pid; do
        [[ -f "$pf" ]] || continue
        pid="$(cat "$pf" 2>/dev/null || true)"
        [[ "$pid" =~ ^[0-9]+$ ]] && kill -0 "$pid" 2>/dev/null && n=$((n + 1))
    done
    echo "$n"
}
# repair_live_bound_hit <what> <pr> — rc 0 (and logs) when the bound is reached.
repair_live_bound_hit() {
    local live; live="$(repair_live_count)"
    (( live < REPAIR_MAX_LIVE )) && return 1
    REPAIR_BOUND_HIT=1
    log "PR #$2: $1 skipped — live repair bound reached ($live live >= CHUMP_REPAIR_MAX_LIVE=$REPAIR_MAX_LIVE); retried next tick (RESILIENT-2261)"
    return 0
}

# run_repair_dispatch <gap> <logprefix> — RESILIENT-2232: run `chump dispatch
# --repair`, KEEP its stderr (the old `>/dev/null 2>&1` hid every failure cause;
# on 2026-12-06 all 16 dispatches died on a worktree collision and the journal
# only ever said "failed"). Returns the dispatch exit code; logs the last lines.
REPAIR_DISPATCH_ERR=""
# RESILIENT-2235: a failed repair dispatch is backed off per (pr, head) for
# CHUMP_REPAIR_FAIL_BACKOFF_SECS (default 3600) so a wall of PRs whose repair
# fails deterministically (gap not in the store, bad branch name) does not eat
# the per-tick attempt ceiling every tick and starve the repairable ones. A
# backed-off PR does not count as an attempt. 0 disables the backoff.
REPAIR_FAIL_BACKOFF_SECS="${CHUMP_REPAIR_FAIL_BACKOFF_SECS:-3600}"
if [[ ! "$REPAIR_FAIL_BACKOFF_SECS" =~ ^[0-9]+$ ]]; then
    log "WARN: CHUMP_REPAIR_FAIL_BACKOFF_SECS='$REPAIR_FAIL_BACKOFF_SECS' is not a number; using 3600"
    REPAIR_FAIL_BACKOFF_SECS=3600
fi
REPAIR_FAIL_DIR="${CHUMP_REPAIR_FAIL_DIR:-$CHECKOUT/.chump-locks/repair-failed}"
# repair_backoff_active <kind> <pr> <head> — rc 0 when a failure stamp for this
# (kind, pr, head) is younger than the backoff window. Failure stamps live in
# their own dir so the success-stamp dirs stay "one file == one started repair".
repair_backoff_active() {
    local f="$REPAIR_FAIL_DIR/${1}-${2}-${3}" mt now
    [[ -f "$f" ]] || return 1
    (( REPAIR_FAIL_BACKOFF_SECS > 0 )) || return 1
    mt="$(stat -c %Y "$f" 2>/dev/null || stat -f %m "$f" 2>/dev/null || echo 0)"
    now="$(date +%s)"
    (( now - mt < REPAIR_FAIL_BACKOFF_SECS ))
}
# RESILIENT-2294: cumulative-across-ticks cap on repair failures for the same
# (kind, pr, head). REPAIR_ATTEMPT_CAP (above) bounds attempts PER TICK only —
# a PR whose repair deterministically fails cycles fail -> backoff -> retry
# forever across ticks with nothing to ever stop it (#6075/#6077/#6085,
# dispatched=0 skipped=30 every tick). Once the cumulative failure count for a
# head reaches REPAIR_MAX_ATTEMPTS, the organ stops retrying that head.
REPAIR_MAX_ATTEMPTS="${CHUMP_REPAIR_MAX_ATTEMPTS:-3}"
[[ "$REPAIR_MAX_ATTEMPTS" =~ ^[0-9]+$ ]] || { log "WARN: CHUMP_REPAIR_MAX_ATTEMPTS='$REPAIR_MAX_ATTEMPTS' is not a non-negative integer; using 3"; REPAIR_MAX_ATTEMPTS=3; }
# RESILIENT-2360 (amends RESILIENT-2294, operator decision 2026-12-11: "I
# don't want the needs human thing"): the exhaustion outcome is CLOSE, not
# PARK. needs-human became a trigger for OTHER robots (agy-closer, chief's
# remove_needs_human), not a signal for a person — see
# docs/process/A2A_BUS_HANDOFF_PROTOCOL.md "Label stripping" collision.
REPAIR_EXHAUSTED_DIR="${CHUMP_REPAIR_EXHAUSTED_DIR:-$CHECKOUT/.chump-locks/repair-exhausted}"
# repair_exhausted_active <kind> <pr> <head> — rc 0 once this exact head's
# repair attempts have been exhausted (marker written by repair_close_exhausted).
repair_exhausted_active() { [[ -f "$REPAIR_EXHAUSTED_DIR/${1}-${2}-${3}" ]]; }
# repair_post_decision_record <pr> <gap> <count> <finding> — DOC-202 decision
# record (PR | gap | verdict count | finding | decision), ambient-logged
# always and mirrored to NATS subject chump.landing when the bus is reachable
# (best-effort; a missing `nats` CLI or unreachable server never fails the tick).
repair_post_decision_record() {
    local pr="$1" gap="${2:-none}" count="$3" finding="$4"
    local decision="PR #${pr} | gap ${gap} | ${count}/${REPAIR_MAX_ATTEMPTS} failed repairs | finding: ${finding} | decision: closed, branch kept, gap reopened"
    emit "$(printf '{"ts":"%s","kind":"pr_repair_decision_record","pr":%s,"gap":"%s","attempts":%s,"finding":"%s","decision":"%s"}' \
        "$(ts)" "$pr" "$(json_str "$gap")" "$count" "$(json_str "$finding")" "$(json_str "$decision")")"
    if command -v nats >/dev/null 2>&1; then
        nats --server "${CHUMP_NATS_URL:-nats://127.0.0.1:4222}" pub chump.landing "$decision" >/dev/null 2>&1 \
            || log "WARN: PR #$pr: NATS publish of decision record to chump.landing failed (ambient event still recorded)"
    fi
}
# repair_close_exhausted <kind> <pr> <head> <count> — RESILIENT-2360: first
# time a head crosses REPAIR_MAX_ATTEMPTS, stop dispatching, close the PR with
# a reason comment (branch kept, no --delete-branch), reopen the gap so a
# fresh claim starts from the kept branch, and post one decision record. Idempotent
# per head — a later tick finding the marker already present does nothing.
# scanner-anchor: "kind":"pr_repair_exhausted_closed"
repair_close_exhausted() {
    local kind="$1" pr="$2" head="$3" count="$4" marker="$REPAIR_EXHAUSTED_DIR/${1}-${2}-${3}"
    [[ -f "$marker" ]] && return 0
    mkdir -p "$REPAIR_EXHAUSTED_DIR" 2>/dev/null || true
    printf '%s\n' "$(ts)" > "$marker" 2>/dev/null || true
    local branch gap finding comment
    branch="$(CHUMP_GH_CALL_CRITICALITY=background GH pr view "$pr" ${REPO:+--repo "$REPO"} --json headRefName --jq '.headRefName' 2>/dev/null || true)"
    gap="$(derive_gap_for_pr "$pr" "$branch")"
    finding="$([[ "$kind" == ci-red ]] && echo "CI checks failing" || echo "CHANGES REQUIRED repair failing")"
    comment="Repair circuit breaker (RESILIENT-2360): ${finding} ${count}/${REPAIR_MAX_ATTEMPTS} times on head ${head:0:12}. Closing — branch kept (not deleted)${gap:+; gap $gap reopened for a fresh claim}."
    GH pr close "$pr" ${REPO:+--repo "$REPO"} --comment "$comment" >/dev/null 2>&1 \
        || log "WARN: PR #$pr: close after repair exhaustion failed — staying open, needs operator attention"
    if [[ -n "$gap" ]]; then
        chump gap set "$gap" --status open >/dev/null 2>&1 || true
        # CREDIBLE-1720: preflight's gap_prs reconcile sees the PR now CLOSED on
        # GitHub and flips the row from open -> closed synchronously (no new write
        # path needed).
        chump gap preflight "$gap" >/dev/null 2>&1 || true
    fi
    log "PR #$pr: ${kind} repair failed ${count}/${REPAIR_MAX_ATTEMPTS} times for head ${head:0:12} — closing (reason comment posted, branch kept)${gap:+, gap $gap reopened} (RESILIENT-2360)"
    emit "$(printf '{"ts":"%s","kind":"pr_repair_exhausted_closed","pr":%s,"head":"%s","repair_kind":"%s","attempts":%s,"gap":"%s"}' \
        "$(ts)" "$pr" "$(json_str "$head")" "$(json_str "$kind")" "$count" "$(json_str "${gap:-}")")"
    repair_post_decision_record "$pr" "$gap" "$count" "$finding"
}
# repair_record_result <kind> <pr> <head> <rc> — writes/clears the failure
# stamp. RESILIENT-2294: the stamp holds a cumulative failure COUNT (not just a
# timestamp) so repeated failures across ticks can trip the exhaustion close;
# the file's mtime (used by repair_backoff_active above) still updates on
# every rewrite.
repair_record_result() {
    local kind="$1" pr="$2" head="$3" rc="$4" f="$REPAIR_FAIL_DIR/${1}-${2}-${3}" count=0
    if (( rc == 0 )); then
        rm -f "$f" "$REPAIR_EXHAUSTED_DIR/${kind}-${pr}-${head}" 2>/dev/null || true
    else
        mkdir -p "$REPAIR_FAIL_DIR" 2>/dev/null || true
        if [[ -f "$f" ]]; then
            count="$(head -n1 "$f" 2>/dev/null)"; [[ "$count" =~ ^[0-9]+$ ]] || count=0
        fi
        count=$((count + 1))
        printf '%s\n' "$count" > "$f" 2>/dev/null || true
        if (( REPAIR_MAX_ATTEMPTS > 0 && count >= REPAIR_MAX_ATTEMPTS )); then
            repair_close_exhausted "$kind" "$pr" "$head" "$count"
        fi
    fi
}
# RESILIENT-2251: where does a detached repair live? "scope" when the user
# manager can start a transient scope with the exact flags we use (probe runs
# `true`); otherwise "setsid" (Termux, CI runners, no linger).
repair_launcher() {
    if [[ -z "$REPAIR_LAUNCHER" ]]; then
        if command -v systemd-run >/dev/null 2>&1 \
            && systemd-run --user --scope --quiet --collect -p "RuntimeMaxSec=$REPAIR_DETACHED_MAX_SECS" -- true >/dev/null 2>&1; then
            REPAIR_LAUNCHER=scope
        else
            REPAIR_LAUNCHER=setsid
        fi
    fi
    echo "$REPAIR_LAUNCHER"
}

# RESILIENT-2251: fixed-name files for a detached repair (kind, pr, head), under
# the repair log dir so a later tick can find them. Prints "out rc pid".
repair_detached_files() {
    local kind="$1" pr="$2" head="$3" base
    base="${CHUMP_REPAIR_LOG_DIR:-$CHECKOUT/.chump-locks/repair-logs}/detached-${kind}-${pr}-${head}"
    printf '%s %s %s' "$base.out" "$base.rc" "$base.pid"
}

# repair_mark_pending <stamp-path> <kind> <pr> <head> <gap> <failed_check>
repair_mark_pending() {
    local stamp="$1" kind="$2" pr="$3" head="$4" gap="$5" fc="${6:-}" outf rcf pidf
    read -r outf rcf pidf <<<"$(repair_detached_files "$kind" "$pr" "$head")"
    printf '{"kind":"%s","pr":%s,"head":"%s","gap":"%s","failed_check":"%s","started_at":%s,"out":"%s","rc_file":"%s","pid_file":"%s"}\n' \
        "$kind" "$pr" "$(json_str "$head")" "$(json_str "$gap")" "$(json_str "$fc")" "$(date +%s)" \
        "$(json_str "$outf")" "$(json_str "$rcf")" "$(json_str "$pidf")" > "$stamp.pending" 2>/dev/null || true
}

# reconcile_detached_repairs — tick start. Every <pr>-<head>.pending: rc file
# present -> finished (0: success stamp; else: failure stamp + backoff); no rc
# and the pid is gone or the repair is older than REPAIR_DETACHED_MAX_SECS ->
# died (as a failure); otherwise still running, leave it.
# scanner-anchor: "kind":"pr_repair_detached"
# scanner-anchor: "kind":"pr_repair_failed"
reconcile_detached_repairs() {
    local f kind pr head gap fc started outf rcf pidf rc pid alive now age tail logf
    local ci_dir="${CHUMP_CI_REPAIR_STAMP_DIR:-$CHECKOUT/.chump-locks/ci-repair-dispatched}"
    now="$(date +%s)"
    for f in "$REPAIR_STAMP_DIR"/*.pending "$ci_dir"/*.pending; do
        [[ -f "$f" ]] || continue
        # Fields are TAB-separated: failed_check can carry spaces ("cargo-test-shard (1/4)"),
        # which under a space split shifted started/rc_file/pid_file and recorded a
        # still-running CI-red repair as failed (review 2026-12-08T05:48Z).
        IFS=$'\t' read -r kind pr head gap fc started outf rcf pidf <<<"$(python3 -c '
import json, sys
try:
    d = json.load(open(sys.argv[1]))
    print("\t".join(str(x) for x in (d["kind"], d["pr"], d["head"], d.get("gap") or "-", d.get("failed_check") or "-", d["started_at"], d["out"], d["rc_file"], d["pid_file"])))
except Exception:
    sys.exit(1)
' "$f" 2>/dev/null)" || { log "WARN: unreadable pending stamp $f — removing"; rm -f "$f"; continue; }
        [[ "$started" =~ ^[0-9]+$ ]] || { log "WARN: malformed pending stamp $f (started_at='$started') — removing"; rm -f "$f"; continue; }
        [[ "$fc" == "-" ]] && fc=""
        [[ "$gap" == "-" ]] && gap=""
        rc=""
        if [[ -s "$rcf" ]]; then
            rc="$(cat "$rcf" 2>/dev/null)"; [[ "$rc" =~ ^[0-9]+$ ]] || rc=1
        else
            pid="$(cat "$pidf" 2>/dev/null || true)"; alive=0
            [[ "$pid" =~ ^[0-9]+$ ]] && kill -0 "$pid" 2>/dev/null && alive=1
            age=$(( now - started ))
            if (( alive == 1 && age < REPAIR_DETACHED_MAX_SECS )); then
                continue
            fi
            rc=1
            log "PR #$pr: detached ${kind} repair for $gap (head ${head:0:12}) died without an exit code (pid ${pid:-none} alive=$alive age=${age}s) — recording failure (RESILIENT-2251)"
        fi
        logf="${CHUMP_REPAIR_LOG_DIR:-$CHECKOUT/.chump-locks/repair-logs}/${kind}-${pr}-${head}.log"
        tail="$(tail -c 200000 "$outf" 2>/dev/null | grep -v '^\s*$' | tail -n 20 | tr '\n' ' ' | cut -c1-2000)"
        { tail -c 200000 "$outf" 2>/dev/null || printf '(no output captured)\n'; } > "$logf" 2>/dev/null || true
        repair_record_result "$kind" "$pr" "$head" "$rc"
        if (( rc == 0 )); then
            printf '%s\n' "${fc:-$(ts)}" > "${f%.pending}" 2>/dev/null || true
            log "PR #$pr: detached ${kind} repair for $gap (head ${head:0:12}) finished ok — success stamp written"
        else
            log "WARN: detached ${kind} repair for $gap (PR #$pr head ${head:0:12}) failed (exit $rc): ${tail:0:300} [log: $logf]"
            emit "$(printf '{"ts":"%s","kind":"pr_repair_failed","pr":%s,"gap":"%s","head":"%s","reason":"%s","failed_check":"%s","exit":%s,"err":"%s"}' \
                "$(ts)" "$pr" "$(json_str "$gap")" "$(json_str "$head")" "$([[ $kind == ci-red ]] && echo ci_red || echo changes_required)" "$(json_str "$fc")" "$rc" "$(json_str "$tail [log: $logf]")")"
        fi
        emit "$(printf '{"ts":"%s","kind":"pr_repair_dispatched","pr":%s,"gap":"%s","head":"%s","reason":"%s","failed_check":"%s","ok":%s,"exit":%s,"err":"%s"}' \
            "$(ts)" "$pr" "$(json_str "$gap")" "$(json_str "$head")" "$([[ $kind == ci-red ]] && echo ci_red || echo changes_required)" "$(json_str "$fc")" "$([[ $rc == 0 ]] && echo true || echo false)" "$rc" "$(json_str "$tail")")"
        rm -f "$f" "$outf" "$rcf" "$pidf" 2>/dev/null || true
    done
}

run_repair_dispatch() {
    local gap="$1" prefix="$2" kind="${3:-repair}" pr="${4:-0}" head="${5:-nohead}" derr rc=0
    REPAIR_PENDING=0
    # CREDIBLE-1717: capture the dispatch's COMBINED stdout+stderr. The claude CLI
    # prints model/auth refusals on STDOUT, so the old `2>&1 >/dev/null` kept only
    # stderr and #6018/#6020 were recorded as a bare "claude -p exited 1". The full
    # stream goes to a bounded per-attempt log; the WARN + event carry its tail.
    local logdir="${CHUMP_REPAIR_LOG_DIR:-$CHECKOUT/.chump-locks/repair-logs}" logf=""
    if mkdir -p "$logdir" 2>/dev/null; then
        logf="$logdir/${kind}-${pr}-${head}.log"
        # prune: keep the newest 50 logs
        # shellcheck disable=SC2012
        ls -1t "$logdir"/*.log 2>/dev/null | tail -n +51 | xargs -r rm -f 2>/dev/null || true
    fi
    # RESILIENT-2235: pin the dispatch to the canonical checkout + store, the
    # same pin as `gap show`/`gap ship` (CREDIBLE-1604). Unpinned, `chump
    # dispatch` resolved the store from its cwd (the node clone's stale mirror)
    # and every repair preflight died with "<gap> not found in state.db"
    # (#6007, #6010, #6018 on 2026-12-06) — 0 repairs started after #6021.
    # RESILIENT-2251: a repair is a full bot-merge (15-20 min). Run it DETACHED
    # and wait at most REPAIR_DISPATCH_WALL_SECS: a dispatch that fails fast
    # (preflight/auth) reports its real rc; one still running past the wall has
    # started (rc 0) and keeps going in its own session — it can never consume
    # the tick budget. The outcome is read from its log by a later tick.
    local outf rcf pidf launcher
    read -r outf rcf pidf <<<"$(repair_detached_files "$kind" "$pr" "$head")"
    mkdir -p "$(dirname "$outf")" 2>/dev/null || { outf="$(mktemp)"; rcf="$outf.rc"; pidf="$outf.pid"; }
    rm -f "$outf" "$rcf" "$pidf" 2>/dev/null || true
    # The organ unit is KillMode=control-group: a setsid child is still in the
    # service's cgroup and dies when the tick exits or hits TimeoutStartSec. A
    # transient systemd scope is its own cgroup under the user manager, so the
    # repair outlives the tick and is bounded by its own RuntimeMaxSec.
    launcher="$(repair_launcher)"
    if [[ "$launcher" == scope ]]; then
        ( CHUMP_REPO="$CHECKOUT" CHUMP_STATE_DB="$ORGAN_GAP_STORE" \
            systemd-run --user --scope --quiet --collect --unit "chump-repair-${pr}-$(date +%s)" -p "RuntimeMaxSec=$REPAIR_DETACHED_MAX_SECS" -- \
            bash -c "$REPAIR_CHILD_CMD" _ "$gap" "$outf" "$rcf" "$pidf" \
            </dev/null >/dev/null 2>&1 & )
    else
        ( CHUMP_REPO="$CHECKOUT" CHUMP_STATE_DB="$ORGAN_GAP_STORE" \
            setsid bash -c "$REPAIR_CHILD_CMD" _ "$gap" "$outf" "$rcf" "$pidf" \
            </dev/null >/dev/null 2>&1 & )
    fi
    log "PR #$pr: ${prefix}repair for $gap launched via $launcher (RESILIENT-2251)"
    # Poll 5x a second: a dispatch that fails fast should not cost the tick a full second.
    local polls=0
    while [[ ! -s "$rcf" ]] && (( polls < REPAIR_DISPATCH_WALL_SECS * 5 )); do sleep 0.2; polls=$((polls+1)); done
    if [[ -s "$rcf" ]]; then
        rc="$(cat "$rcf" 2>/dev/null || echo 1)"; [[ "$rc" =~ ^[0-9]+$ ]] || rc=1
        derr="$(cat "$outf" 2>/dev/null)"; rm -f "$outf" "$rcf" "$pidf"
    else
        derr="(repair for $gap still running after ${REPAIR_DISPATCH_WALL_SECS}s — detached, outcome pending; output: $outf)"
        log "PR #$pr: ${prefix}repair for $gap detached after ${REPAIR_DISPATCH_WALL_SECS}s wall cap — outcome PENDING, reconciled on a later tick (RESILIENT-2251)"
        rc=$REPAIR_RC_PENDING
        REPAIR_PENDING=1
    fi
    if [[ -n "$logf" ]]; then
        printf '%s\n' "$derr" | tail -c 200000 > "$logf" 2>/dev/null || logf=""
    fi
    REPAIR_DISPATCH_ERR=""
    if (( rc != 0 && REPAIR_PENDING == 0 )); then
        REPAIR_DISPATCH_ERR="$(printf '%s\n' "$derr" | grep -v '^\s*$' | tail -n 20 | tr '\n' ' ' | cut -c1-2000)"
        [[ -n "$logf" ]] && REPAIR_DISPATCH_ERR="$REPAIR_DISPATCH_ERR [log: $logf]"
        log "WARN: ${prefix}repair dispatch for $gap failed (exit $rc): $REPAIR_DISPATCH_ERR"
    fi
    return "$rc"
}
# CREDIBLE-1602: set to 1 when the post-merge gap step hits a loud failure (a
# merged PR whose gap is NOT in the canonical store the organ resolved) so the
# oneshot exits NON-ZERO instead of log-and-continuing a silent split-brain.
ORGAN_TICK_FAIL=0

# gate_files_touched <pr> — prints the first gate file the PR changes (rc 0),
# rc 1 if none, rc 3 if the PR's file list cannot be read (fail closed). Reads
# the file list via gh (no local head ref needed) so an unfetched head never
# forces a wrong classification.
#
# RESILIENT-2317: ci_row_additive_only <pr> — rc 0 ONLY when the PR's change to
# the ci.yml workflow is purely ADDITIVE and every added line is part of a step
# wiring a scripts/ci/test-*.sh (the ZERO-WASTE-164 wire-or-delete shape:
# `- name:` / `run:` / `bash scripts/ci/test-x.sh` / comment / blank), with at
# least one such script reference and ZERO removed lines. Anything else (edit of
# an existing step, if:/env:/uses: change, unreadable diff) is rc 1 → fail
# closed, stays a gate hold. A new row cannot weaken an existing gate, so the
# model reviewer (not a cargo-mutants record) is the right clearer.
ci_row_additive_only() {
    local pr="$1" d
    d="$(CHUMP_GH_CALL_CRITICALITY=background GH pr diff "$pr" ${REPO:+--repo "$REPO"} 2>/dev/null)" || return 1
    [[ -n "$d" ]] || return 1
    printf '%s\n' "$d" | awk '
        function lead_spaces(str) {
            match(str, /^ */)
            return RLENGTH
        }
        /^diff --git / { infile = ($0 ~ / b\/\.github\/workflows\/ci\.yml$/); seen_name = 0; step_ind = -1; in_run = 0; run_ind = -1; next }
        /^(---|\+\+\+) / { next }
        !infile { next }
        /^@@ / { seen_name = 0; step_ind = -1; in_run = 0; run_ind = -1; next }
        /^ / {
            cl = substr($0, 2)
            # RESILIENT-2317: if an added step is followed by a non-blank, non-comment
            # context line indented deeper than the added step (- name:), the insertion
            # split an existing step (moving its env:/timeout/run-block lines onto the
            # new step). Require a step boundary (indent <= step_ind).
            if (seen_name && cl !~ /^[[:space:]]*$/ && cl !~ /^ *#/) {
                if (cl ~ /^\t/ || lead_spaces(cl) > step_ind) { bad = 1 }
            }
            seen_name = 0; step_ind = -1; in_run = 0; run_ind = -1; next
        }
        /^-/ { bad = 1; next }
        /^\+/ {
            l = substr($0, 2)
            if (l ~ /^[[:space:]]*$/) next
            if (l ~ /^\t/) { bad = 1; next }
            ind = lead_spaces(l)
            if (l ~ /^ *#/) {
                if (in_run && ind <= run_ind) { in_run = 0; run_ind = -1 }
                next
            }
            if (in_run) {
                if (ind > run_ind) {
                    if (l ~ /^ +bash +scripts\/ci\/test-[A-Za-z0-9._-]+\.sh *$/) { seen = 1; next }
                    bad = 1; next
                }
                in_run = 0; run_ind = -1
            }
            if (l ~ /^ *- name: +[^[:space:]]/) {
                seen_name = 1; step_ind = ind; next
            }
            if (seen_name && ind == step_ind + 2 && l ~ /^ *run: +bash +scripts\/ci\/test-[A-Za-z0-9._-]+\.sh *$/) {
                seen = 1; next
            }
            if (seen_name && ind == step_ind + 2 && l ~ /^ *run: *[|>]?-? *$/) {
                in_run = 1; run_ind = ind; next
            }
            bad = 1
        }
        END { exit (bad || !seen) ? 1 : 0 }'
}

# RESILIENT-2333: dependabot_action_pin_only <pr> <workflow-path> — rc 0 ONLY
# when:
#   1. PR author login is strictly Dependabot (`app/dependabot` GraphQL or
#      `dependabot[bot]` REST);
#   2. <workflow-path> is under `.github/workflows/*.yml` or `*.yaml`; and
#   3. every `-` and `+` line inside that file's diff hunks is strictly a
#      1-for-1 paired `uses: <owner>/<repo>(/<subpath>)*@<ref>` pin swap with
#      identical leading indentation/prefix and identical `<owner>/<repo>`
#      (zero `run:`, `if:`, `env:`, `permissions:`, `with:`, file add/delete/
#      rename, local `./` or `docker://` actions, or unpaired lines).
# Fail closed on unreadable author/diff, empty diff, or any non-matching line.
# Routes eligible Dependabot pin bumps to normal model review instead of a
# permanent `review-needs-mutants` hold.
dependabot_action_pin_only() {
    local pr="$1" wf="$2" author d
    case "$wf" in
        .github/workflows/*.yml|.github/workflows/*.yaml) : ;;
        *) return 1 ;;
    esac
    author="$(CHUMP_GH_CALL_CRITICALITY=background GH pr view "$pr" ${REPO:+--repo "$REPO"} \
        --json author --jq '.author.login' 2>/dev/null || true)"
    case "$author" in
        "app/dependabot"|"dependabot[bot]") : ;;
        *) return 1 ;;
    esac
    d="$(CHUMP_GH_CALL_CRITICALITY=background GH pr diff "$pr" ${REPO:+--repo "$REPO"} 2>/dev/null)" || return 1
    [[ -n "$d" ]] || return 1
    TARGET_WF="$wf" python3 -c '
import os, re, sys

target = os.environ.get("TARGET_WF", "").strip()
if not target:
    sys.exit(1)

uses_re = re.compile(
    r"^( *(?:- +)?)uses: +([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+(?:/[A-Za-z0-9_.-]+)*)@([A-Za-z0-9_./-]+)(?: *#.*)?$"
)
bad_meta = (
    "new file mode ",
    "deleted file mode ",
    "rename from ",
    "rename to ",
    "copy from ",
    "copy to ",
    "Binary files ",
    "--- /dev/null",
    "+++ /dev/null",
)

def parse_uses(line):
    if "\t" in line:
        return None
    m = uses_re.match(line)
    if not m:
        return None
    prefix, repo, ref = m.group(1), m.group(2), m.group(3)
    if ".." in repo or ".." in ref or ref.startswith("/") or ref.endswith("/") or "//" in ref:
        return None
    return (prefix, repo)

infile = False
saw_file = False
in_hunk = False
minus_blk = []
plus_blk = []
paired = 0

def flush():
    global paired, minus_blk, plus_blk
    if not minus_blk and not plus_blk:
        return True
    if not minus_blk or minus_blk != plus_blk:
        return False
    paired += len(minus_blk)
    minus_blk = []
    plus_blk = []
    return True

for raw in sys.stdin.read().splitlines():
    if raw.startswith("diff --git "):
        if infile and not flush():
            sys.exit(1)
        infile = (raw == f"diff --git a/{target} b/{target}")
        if infile:
            saw_file = True
        in_hunk = False
        continue
    if not infile:
        continue
    if any(raw.startswith(p) for p in bad_meta):
        sys.exit(1)
    if raw.startswith("--- ") or raw.startswith("+++ ") or raw.startswith("index "):
        continue
    if raw.startswith("@@ "):
        if not flush():
            sys.exit(1)
        in_hunk = True
        continue
    if not in_hunk:
        continue
    if raw.startswith(" "):
        if not flush():
            sys.exit(1)
        continue
    if raw.startswith("-"):
        if plus_blk:
            if not flush():
                sys.exit(1)
        parsed = parse_uses(raw[1:])
        if parsed is None:
            sys.exit(1)
        minus_blk.append(parsed)
        continue
    if raw.startswith("+"):
        parsed = parse_uses(raw[1:])
        if parsed is None:
            sys.exit(1)
        plus_blk.append(parsed)
        continue
    sys.exit(1)

if infile and not flush():
    sys.exit(1)
sys.exit(0 if (saw_file and paired >= 1) else 1)
' <<< "$d"
}

# RESILIENT-2333 follow-up (PR #6382): pin_lint_diff_sans_dependabot_pins <pr>
# <diff-file> — print <diff-file> with every file section removed whose path is
# a workflow that dependabot_action_pin_only accepts (Dependabot-authored,
# strictly paired `uses:` pin swaps). gate_files_touched already exempts those
# files from the review-needs-mutants hold, but the EFFECTIVE-1970
# gate-change-pinned lint re-matched them on the raw `.github/workflows/*` glob
# and posted a mechanical "missing pinning test" CHANGES REQUIRED that nobody
# could clear (Dependabot cannot author a scripts/ci test). Fail closed: any
# section that is not provably a pin-only bump is kept, so the lint still sees
# it; every other gate file / exit-code change in the same PR is still linted.
pin_lint_diff_sans_dependabot_pins() {
    local pr="$1" diff_file="$2" f drop=""
    while IFS= read -r f; do
        [[ -z "$f" ]] && continue
        case "$f" in
            .github/workflows/*.yml|.github/workflows/*.yaml) : ;;
            *) continue ;;
        esac
        if dependabot_action_pin_only "$pr" "$f"; then
            drop+="$f"$'\n'
        fi
    done < <(sed -nE 's|^diff --git a/.+ b/(.+)$|\1|p' "$diff_file")
    if [[ -z "$drop" ]]; then cat "$diff_file"; return 0; fi
    DROP_FILES="$drop" awk '
        BEGIN { n = split(ENVIRON["DROP_FILES"], a, "\n"); for (i = 1; i <= n; i++) if (a[i] != "") d[a[i]] = 1 }
        /^diff --git a\// {
            skip = 0
            for (k in d) if ($0 == "diff --git a/" k " b/" k) skip = 1
        }
        !skip { print }' "$diff_file"
}

gate_files_touched() {
    local pr="$1" files f glob
    files="$(CHUMP_GH_CALL_CRITICALITY=background GH pr view "$pr" ${REPO:+--repo "$REPO"} \
        --json files --jq '.files[].path' 2>/dev/null)" || return 3
    [[ -n "$files" ]] || return 3   # empty file list is suspect → fail closed
    while IFS= read -r f; do
        [[ -z "$f" ]] && continue
        if [[ "$f" == ".github/workflows/ci.yml" ]] && ci_row_additive_only "$pr"; then
            continue   # RESILIENT-2317: additive test-wiring row → model review, not a hold
        fi
        if [[ "$f" == .github/workflows/*.yml || "$f" == .github/workflows/*.yaml ]] \
            && declare -F dependabot_action_pin_only >/dev/null 2>&1 \
            && dependabot_action_pin_only "$pr" "$f"; then
            continue   # RESILIENT-2333: dependabot uses:-only workflow pin bump → model review, not a hold
        fi
        for glob in "${REVIEW_GATE_FILE_GLOBS[@]}"; do
            # shellcheck disable=SC2254
            case "$f" in $glob) printf '%s\n' "$f"; return 0 ;; esac
        done
    done <<< "$files"
    return 1
}

# verified_green <pr> <head> — exit 0 ONLY when the PR's current head is green
# under branch protection: every check COMPLETED with conclusion SUCCESS or
# SKIPPED, AND every branch-protection required check PRESENT with SUCCESS.
#
# CREDIBLE-1595: a path-filtered check conclusion is SKIPPED, and every chump PR
# carries ~16 of them (jobs gated off by the ci.yml path filters). The old gate
# treated SKIPPED as not-green, so the organ could never arm a real chump PR
# (#5619: 20 SUCCESS + 16 SKIPPED, GitHub CLEAN, yet never armed). SKIPPED is now
# green; the teeth move to a required-check presence test so "all skipped" can
# never pass — a required check that is SKIPPED or absent still fails closed,
# because its gate never actually ran. FAILURE / CANCELLED / TIMED_OUT /
# ACTION_REQUIRED / NEUTRAL / "" are still NOT green, on any check.
verified_green() {
    local pr="$1" head="$2" roll out rc=0
    VG_REASON="unknown"
    roll="$(CHUMP_GH_CALL_CRITICALITY=background GH pr view "$pr" ${REPO:+--repo "$REPO"} \
        --json statusCheckRollup,headRefOid 2>/dev/null || true)"
    [[ -n "$roll" ]] || return 1
    # RESILIENT-2346: ignore checks from superseded (older) runs of the same workflow.
    roll="$(printf '%s' "$roll" | python3 "$REPO_ROOT/scripts/dispatch/rollup-latest-run.py" 2>/dev/null || printf '%s' "$roll")"
    out="$(HEAD_SHA="$head" REPO_SLUG="$REPO" python3 -c '
import json, os, sys
def no(r):
    print(r)
    sys.exit(1)
try:
    d = json.loads(sys.stdin.read())
except Exception:
    no("unreadable")
# The rollup must be for the head we approved (guard the head-move race).
if (d.get("headRefOid") or "").lower() != os.environ.get("HEAD_SHA","").lower():
    no("head-moved")
checks = d.get("statusCheckRollup") or []
if not checks:
    no("absent")
# Branch-protection required checks, pinned here as a literal constant from the
# "Protect main" ruleset (repos/.../rulesets/15133729 → required_status_checks).
# A safety input is NEVER read from an env var (standing rule); update this list
# by hand only when the ruleset itself changes.
repo_slug = (os.environ.get("REPO_SLUG") or "").strip().lower()
if repo_slug in ("", "repairman29/chump"):
    REQUIRED = {"verified"}
elif repo_slug == "repairman29/froogle":
    REQUIRED = {"ci-required"}
else:
    REQUIRED = set()
required_success = set()
any_success = False
seen_names = set()
# RESILIENT-2252: classify first. red (FAILURE/CANCELLED/TIMED_OUT) beats pending
# (queued/in-progress) beats everything else, so a queued rollup is never
# mistaken for a code failure.
RED = ("FAILURE", "CANCELLED", "TIMED_OUT")
if any((c.get("conclusion") or "").upper() in RED for c in checks):
    no("red")
if any((c.get("status") or "").upper() not in ("", "COMPLETED") for c in checks):
    no("queued")
for c in checks:
    status = (c.get("status") or "").upper()
    concl  = (c.get("conclusion") or "").upper()
    name   = c.get("name") or ""
    seen_names.add(name)
    if status and status != "COMPLETED":
        no("queued")      # queued / in-progress → not COMPLETED → fail closed
    if concl not in ("SUCCESS", "SKIPPED"):
        no("not-green")       # FAILURE/CANCELLED/TIMED_OUT/ACTION_REQUIRED/NEUTRAL/"" are NOT green
    if concl == "SUCCESS":
        any_success = True
    if name in REQUIRED and concl == "SUCCESS":
        required_success.add(name)
# Every required check must be PRESENT and SUCCESS. A SKIPPED or missing required
# check fails closed — a path filter can never satisfy a branch-protection gate.
if REQUIRED:
    if required_success != REQUIRED:
        # required check absent or SKIPPED with nothing red/queued: CI never ran
        # for this head (the #5979/#5984 outage shape) — a trigger problem.
        no("absent")
else:
    for cand in ("verified", "ci-required"):
        if cand in seen_names:
            if not any(
                (c.get("name") or "") == cand and (c.get("conclusion") or "").upper() == "SUCCESS"
                for c in checks
            ):
                no("not-green")
    if not any_success:
        no("absent")
print("green")
sys.exit(0)
' <<<"$roll")" || rc=$?
    VG_REASON="${out:-unknown}"
    return "$rc"
}

# review_output_is_auth_failure <file...> — CREDIBLE-1702: exit 0 when any of
# the given files (reviewer stdout/stderr) contains a recognisable Claude-Code
# auth-failure signature (expired/invalid OAuth token or API key, HTTP 401).
# `claude -p` does not always exit non-zero on an auth failure — it can print
# the refusal to stdout and exit 0 with no VERDICT block, which previously fell
# through to the "no VERDICT block" default and posted a real CHANGES REQUIRED
# (and dispatched a repair) for what was actually an auth outage, not a real
# review finding. Checked BEFORE that default fires, and before the generic
# "reviewer run failed" hold, so an auth failure always emits review_auth_failed
# and posts no verdict either way.
review_output_is_auth_failure() {
    local f
    for f in "$@"; do
        [[ -r "$f" ]] || continue
        if grep -qiE \
            'OAuth token has expired|invalid x-api-key|invalid bearer token|authentication_error|Please run */login|credit balance is too low|401 Unauthorized|HTTP 401' \
            "$f" 2>/dev/null; then
            return 0
        fi
    done
    return 1
}

# build_prompt_file <run_dir> <pr> <head> <gate_hit> — writes the fixed review
# brief + the PR diff as DATA into run_dir/prompt.txt. The brief is a CONSTANT
# here (safety input), never an env read.
build_prompt_file() {
    local run_dir="$1" pr="$2" head="$3" gate_hit="$4" pf="$1/prompt.txt"
    # EFFECTIVE-1970: the gate-change-pinned pre-check (below, in process_pr)
    # already fetched this PR's diff before build_prompt_file runs — reuse it
    # instead of a second GH call.
    [[ -s "$run_dir/diff.patch" ]] || GH pr diff "$pr" ${REPO:+--repo "$REPO"} > "$run_dir/diff.patch" 2>/dev/null || : > "$run_dir/diff.patch"
    cat > "$pf" <<PROMPT
You are an INDEPENDENT read-only reviewer for a code-reviewer ESCALATE. You did
NOT write this diff. You have Read/Grep/Glob only; no shell, no edits. The repo
is PUBLIC — never echo any token-shaped string.

Review the diff at ${run_dir}/diff.patch against the checkout at ${CHECKOUT}.

State plainly whether the diff changes any EXIT CODE, REFUSAL, or GATE CONDITION.
If it does and lacks a pinning test, the verdict MUST be CHANGES REQUIRED.

MUTATION RULE (Chief 2026-10-19): for every test that backs a binding rule on a
gate file, describe at least one MUTANT that breaks the rule and whether the test
would catch it. This PR ${gate_hit:+touches the gate file: $gate_hit}.

End your review with EXACTLY one block, nothing after it:
VERDICT: APPROVE        (or: VERDICT: CHANGES REQUIRED)
head: ${head}
blockers: none          (write exactly 'none', or a one-line list of real blockers)
mutants: <one line: the mutant(s) you reasoned about, or 'NOT RUN — read-only reviewer'>
PROMPT
    printf '%s' "$pf"
}

# post_verdict <pr> <verdict APPROVE|CHANGES_REQUIRED> <head> <mutants-line> <body-file> <gate-list-version> <patch-id>
# Posts a comment whose FIRST line is exactly the verdict and that ends with the
# verdict too (AC1), embedding head + mutants (AC5). When a gate-list-version is
# given (ONLY the mechanical gate-file hold passes it, CREDIBLE-1592), stamp it so
# a later tick can detect a list change and re-evaluate the head. When a patch-id
# is given (CREDIBLE-1599), stamp it so a later tick can recognise an updated head
# (new sha, same PR-diff content) and re-arm without a fresh model review.
post_verdict() {
    local pr="$1" verdict="$2" head="$3" mutants="$4" body_file="${5:-}" gate_list_version="${6:-}" patch_id="${7:-}"
    local vstr; [[ "$verdict" == APPROVE ]] && vstr="VERDICT: APPROVE" || vstr="VERDICT: CHANGES REQUIRED"
    local cfile; cfile="$(mktemp)"
    {
        printf '%s\n\n' "$vstr"
        printf '🤖 independent review organ (CREDIBLE-1542) — read-only, no write tools.\n'
        printf 'head: %s\n' "$head"
        printf 'mutants: %s\n' "$mutants"
        [[ -n "$gate_list_version" ]] && printf 'gate-list-version: %s\n' "$gate_list_version"
        [[ -n "$patch_id" ]] && printf 'patch-id: %s\n' "$patch_id"
        if [[ -n "$body_file" && -r "$body_file" ]]; then
            printf '\n---\n'; sed -n '1,400p' "$body_file"
        fi
        printf '\n%s\n' "$vstr"
    } > "$cfile"
    GH pr comment "$pr" ${REPO:+--repo "$REPO"} --body-file "$cfile" >/dev/null 2>&1 || log "WARN: could not post verdict comment on #$pr"
    rm -f "$cfile"
    emit "$(printf '{"ts":"%s","kind":"pr_review_verdict","pr":%s,"verdict":"%s","head":"%s","mutants":"%s"}' \
        "$(ts)" "$pr" "$(json_str "$verdict")" "$(json_str "$head")" "$(json_str "$mutants")")"
}

# ensure_review_labels — AC1 (CREDIBLE-1588): the organ creates its two hold
# labels if absent, idempotently, at the start of EVERY tick (and therefore on
# the first tick after the organ is installed/enabled). Both review-held and
# review-needs-mutants were missing from the repo, so every `label_add … || true`
# below no-oped — the hold the merged organ relies on was never applied. `gh
# label create --force` creates the label when absent and is an idempotent rewrite
# when it already exists, so repeated ticks are safe. The label NAMES are the
# constants from review-hold.sh (not env reads). A create that gh refuses is
# logged loudly, not swallowed.
ensure_review_labels() {
    local lbl
    for lbl in "$REVIEW_HOLD_LABEL" "$REVIEW_NEEDS_MUTANTS_LABEL" "$REVIEW_NEEDS_HUMAN_LABEL"; do
        GH label create "$lbl" ${REPO:+--repo "$REPO"} --force >/dev/null 2>&1 \
            || log "WARN: could not ensure label '$lbl' exists (gh label create refused)"
    done
}

# label_add / label_remove — AC2 (CREDIBLE-1588): a label op gh REFUSES must fail
# LOUDLY (a log line AND a review_organ_label_error event), NEVER silently. The
# old `… || true` swallowed every refusal, so when the hold labels did not exist
# in the repo the holds no-oped invisibly (the bug this slice closes).
label_add()    { GH pr edit "$1" ${REPO:+--repo "$REPO"} --add-label "$2"    >/dev/null 2>&1 || _label_op_failed "$1" add "$2"; }
label_remove() { GH pr edit "$1" ${REPO:+--repo "$REPO"} --remove-label "$2" >/dev/null 2>&1 || _label_op_failed "$1" remove "$2"; }
_label_op_failed() {
    local pr="$1" op="$2" lbl="$3"
    log "WARN: label $op '$lbl' on PR #$pr REFUSED by gh — hold not applied (not silent)"
    emit "$(printf '{"ts":"%s","kind":"review_organ_label_error","pr":%s,"op":"%s","label":"%s"}' \
        "$(ts)" "$pr" "$(json_str "$op")" "$(json_str "$lbl")")"
}

# disarm_if_armed <pr> — CREDIBLE-1653: a PR the organ marks CHANGES REQUIRED /
# review-held that is ALREADY armed (autoMergeRequest set, usually by
# bot-merge BEFORE the negative verdict landed) keeps riding the merge queue
# to a green CI — GitHub's auto-merge has no idea a review-held comment
# exists. Receipts: #5742 and #5749 merged with CHANGES REQUIRED as the last
# organ verdict on the exact merged head because nothing ever called
# `gh pr merge --disable-auto`. Called (a) immediately after posting a
# negative verdict / applying review-held, same tick, and (b) as a reconcile
# pass at the top of process_pr for every PR that STILL carries review-held +
# an active autoMergeRequest (covers the case where (a) ran on an earlier tick
# before autoMergeRequest was set, i.e. armed-after-held). A PR with no active
# autoMergeRequest is a cheap no-op (one read, no write).
disarm_if_armed() {
    local pr="$1" armed
    # RESILIENT-2341: FAIL CLOSED. An unreadable probe is treated as armed (we
    # cannot prove it is not), and a failed --disable-auto is retried once, then
    # loudly logged + labelled needs-human so a human sees a PR that may still
    # merge past a negative verdict (receipt: #6136 merged over CHANGES REQUIRED).
    armed="$(CHUMP_GH_CALL_CRITICALITY=background GH pr view "$pr" ${REPO:+--repo "$REPO"} \
        --json autoMergeRequest --jq '(.autoMergeRequest != null)' 2>/dev/null || echo unknown)"
    [[ "$armed" == "false" ]] && return 0
    local try
    for try in 1 2; do
        if GH pr merge "$pr" ${REPO:+--repo "$REPO"} --disable-auto >/dev/null 2>&1; then
            log "PR #$pr: disarmed auto-merge (negative organ verdict / review-held)"
            emit "$(printf '{"ts":"%s","kind":"pr_disarmed_negative_verdict","pr":%s}' "$(ts)" "$pr")"
            return 0
        fi
    done
    if [[ "$armed" == "unknown" ]]; then
        log "WARN: PR #$pr: armed-state unreadable and --disable-auto failed (fail-closed)"
    else
        log "ERROR: PR #$pr: --disable-auto FAILED while armed — may merge past review-held; labelling needs-human"
    fi
    label_add "$pr" "$REVIEW_NEEDS_HUMAN_LABEL"
    emit "$(printf '{"ts":"%s","kind":"pr_disarm_failed","pr":%s,"armed":"%s"}' "$(ts)" "$pr" "$armed")"
    return 0
}

# approve_clear_holds <pr> <gate_rc> — CREDIBLE-1597: on an APPROVE, ALWAYS clear
# review-held; clear review-needs-mutants too ONLY when the head touches NO ship
# gate (gate_rc != 0). A gate-file head KEEPS review-needs-mutants — its mutation
# rule is still unmet (AC1). This is how a STALE review-needs-mutants from the old
# pre-CREDIBLE-1590 blanket gate list is finally cleared: the first tick the organ
# APPROVEs a non-gate head, both holds come off, so review_hold_allows can let the
# PR arm instead of stranding it held-forever (the bug this slice closes). A
# removal gh refuses still fails loudly via label_remove (CREDIBLE-1588).
approve_clear_holds() {
    local pr="$1" gate_rc="$2"
    label_remove "$pr" "$REVIEW_HOLD_LABEL"
    [[ "$gate_rc" != 0 ]] && label_remove "$pr" "$REVIEW_NEEDS_MUTANTS_LABEL"
    return 0
}

# dispatch_repair <pr> <head> — exactly ONE repair to the author lane, NEVER with
# derive_gap_from_branch <branch> — prints the gap id a lane branch encodes, or
# nothing. Every real lane branch is `claude/<gap-lowercase>-…` (e.g.
# claude/credible-1542); the legacy `chump/<GAP>-…` form and a bare gap id are
# also accepted. The match is case-insensitive via [A-Za-z] and the derived id is
# upper-cased (CREDIBLE-1542 review: the old `[A-Z]+` regex matched no real
# branch). Shared by dispatch_repair (CHANGES path) and ship_merged_gap
# (CREDIBLE-1598 merge path) so the two never drift.
# RESILIENT-2235: two-word domains (ZERO-WASTE-159 → branch
# chump/zero-waste-159-book-resync) used to fall through to the title/body
# fallback, which on #6020 picked a DOC id quoted in the body. The two-word form
# is limited to the real domain so a plain `fix-typo-12` branch still derives
# nothing (and the ship path's loud store miss stays reserved for real gap ids).
derive_gap_from_branch() {
    printf '%s' "$1" | sed -nE 's#^(chump/|claude/)?((ZERO-WASTE|zero-waste|[A-Za-z]+)-[0-9]+).*#\2#p' | tr '[:lower:]' '[:upper:]'
}

derive_gap_for_pr() {
    local pr="$1" branch="$2" gap meta
    gap="$(derive_gap_from_branch "$branch")"
    if [[ -n "$gap" ]]; then
        printf '%s' "$gap"
        return 0
    fi
    meta="$(CHUMP_GH_CALL_CRITICALITY=background GH pr view "$pr" ${REPO:+--repo "$REPO"} --json title,body --jq '(.title // "") + "\n" + (.body // "")' 2>/dev/null || true)"
    gap="$(printf '%s\n' "$meta" | grep -oE '\b(EFFECTIVE|RESILIENT|CREDIBLE|INFRA|MISSION|PRODUCT|ZERO-WASTE|META|COG|DOC|EVAL|SEC|PERF|UX|OPS|TEST)-[0-9]+\b' | head -n1 || true)"
    printf '%s' "$gap"
}

# --auto-merge (AC4 / repair item 9). Derives the gap from the head branch name
# and dispatches it; if no gap can be derived, logs and skips.
#
# CREDIBLE-1589 (AC1): the dispatch carries the explicit --repair flag so the
# work lands on the EXISTING PR head branch (DispatchMode::Repair) instead of
# starting over from origin/main — and so claim gate 7 (open-pr-for-gap) admits
# it WITHOUT the banned CHUMP_CLAIM_ALLOW_DUPLICATE_PR env default. (AC3): the
# whole path is behind REPAIR_DISPATCH_ENABLED, a constant OFF until the lane-1
# Rust slice teaches `chump dispatch` to parse --repair; today a repair dispatch
# would only hit a guaranteed-refused cycle, so the organ does not run it.
dispatch_repair() {
    local pr="$1" head="$2" branch gap
    if [[ "$REPAIR_DEFER" == 1 ]]; then REPAIR_QUEUE+=("changes $pr $head"); return 0; fi
    if [[ "$REPAIR_DISPATCH_ENABLED" != 1 ]]; then
        log "PR #$pr: CHANGES REQUIRED — repair dispatch path OFF (--disable-repair); no repair dispatched"
        return 0
    fi
    if (( DISPATCHED_CHANGES >= REPAIR_CAP_CHANGES )); then
        log "PR #$pr: CHANGES REQUIRED — repair cap ($REPAIR_CAP_CHANGES per tick) already reached; skipping repair dispatch"
        return 0
    fi
    if repair_live_bound_hit "CHANGES REQUIRED repair" "$pr"; then return 0; fi
    if (( REPAIR_ATTEMPTS >= REPAIR_ATTEMPT_CAP )); then
        log "PR #$pr: CHANGES REQUIRED — repair attempt ceiling ($REPAIR_ATTEMPT_CAP per tick) reached; skipping repair dispatch"
        return 0
    fi
    # RESILIENT-2232: idempotent per (pr, head) on SUCCESSFUL dispatch only, so
    # a failed dispatch is retried on a later tick instead of being held forever.
    mkdir -p "$REPAIR_STAMP_DIR" 2>/dev/null || true
    local stamp="$REPAIR_STAMP_DIR/${pr}-${head}"
    if [[ -f "$stamp" ]]; then
        return 0
    fi
    if [[ -f "$stamp.pending" ]]; then
        log "PR #$pr: CHANGES REQUIRED — a detached repair for head ${head:0:12} is still in flight (pending); not dispatching another"
        return 0
    fi
    # RESILIENT-2294/2360: a head that already exhausted REPAIR_MAX_ATTEMPTS was
    # closed by repair_close_exhausted — never re-dispatch (would otherwise
    # cycle fail -> backoff -> retry forever, the dispatched=0 skipped=N-every-tick
    # symptom; also the PR should be closed by now, so this is belt-and-suspenders).
    if repair_exhausted_active changes "$pr" "$head"; then
        log "PR #$pr: CHANGES REQUIRED — repair attempts exhausted for head ${head:0:12} (closed); not retrying"
        return 0
    fi
    if repair_backoff_active changes "$pr" "$head"; then
        log "PR #$pr: CHANGES REQUIRED — last repair dispatch for head ${head:0:12} failed within ${REPAIR_FAIL_BACKOFF_SECS}s; backing off (RESILIENT-2235)"
        return 0
    fi
    branch="$(CHUMP_GH_CALL_CRITICALITY=background GH pr view "$pr" ${REPO:+--repo "$REPO"} --json headRefName --jq '.headRefName' 2>/dev/null || true)"
    gap="$(derive_gap_for_pr "$pr" "$branch")"
    if [[ -z "$gap" ]]; then
        log "PR #$pr: CHANGES REQUIRED but no gap id in branch '$branch' — no repair dispatched"
        return 0
    fi
    log "PR #$pr: CHANGES REQUIRED → dispatching one repair for $gap onto the PR head branch (--repair, no auto-merge)"
    local rc=0
    REPAIR_ATTEMPTS=$((REPAIR_ATTEMPTS + 1))
    run_repair_dispatch "$gap" "" changes "$pr" "$head" || rc=$?
    if (( REPAIR_PENDING == 1 )); then
        # Started, outcome unknown: pending stamp (blocks a second dispatch for
        # this head), counts against the per-tick cap, is NOT a success.
        repair_mark_pending "$stamp" changes "$pr" "$head" "$gap" ""
        DISPATCHED_CHANGES=$((DISPATCHED_CHANGES + 1))
        emit "$(printf '{"ts":"%s","kind":"pr_repair_detached","pr":%s,"gap":"%s","head":"%s","reason":"changes_required","failed_check":"","wall_secs":%s}' \
            "$(ts)" "$pr" "$(json_str "$gap")" "$(json_str "$head")" "$REPAIR_DISPATCH_WALL_SECS")"
        return 0
    fi
    repair_record_result changes "$pr" "$head" "$rc"
    if (( rc == 0 )); then
        printf '%s\n' "$(ts)" > "$stamp" 2>/dev/null || true
        DISPATCHED=$((DISPATCHED + 1)); DISPATCHED_CHANGES=$((DISPATCHED_CHANGES + 1))
    fi
    emit "$(printf '{"ts":"%s","kind":"pr_repair_dispatched","pr":%s,"gap":"%s","head":"%s","reason":"changes_required","failed_check":"","ok":%s,"exit":%s,"err":"%s"}' \
        "$(ts)" "$pr" "$(json_str "$gap")" "$(json_str "$head")" "$([[ $rc == 0 ]] && echo true || echo false)" "$rc" "$(json_str "$REPAIR_DISPATCH_ERR")")"
}

# maybe_refire_ci <pr> <head> <reason> — RESILIENT-2252. Absent or queued CI on an
# approved head is a trigger problem (GitHub Actions outage, update-branch push
# that never started runs), not a code problem: never dispatch a repair. Wait
# CI_REFIRE_AFTER_SECS from first sighting, then close/reopen the PR (which starts
# the runs immediately) at most ONCE per head; afterwards just wait.
CI_REFIRE_AFTER_SECS=600
maybe_refire_ci() {
    local pr="$1" head="$2" reason="$3" dir mark now first
    dir="${CHUMP_CI_REPAIR_STAMP_DIR:-$CHECKOUT/.chump-locks/ci-repair-dispatched}/../ci-refire"
    mkdir -p "$dir" 2>/dev/null || true
    mark="$dir/${pr}-${head}"
    now="$(date +%s)"
    if [[ -f "$mark.done" ]]; then
        log "PR #$pr: CI $reason for head ${head:0:12} — already re-fired once; waiting (no repair dispatched)"
        return 0
    fi
    if [[ ! -f "$mark" ]]; then
        printf '%s\n' "$now" > "$mark" 2>/dev/null || true
        log "PR #$pr: CI $reason for head ${head:0:12} — first seen; will re-fire CI after ${CI_REFIRE_AFTER_SECS}s (no repair dispatched)"
        return 0
    fi
    first="$(cat "$mark" 2>/dev/null || echo "$now")"
    [[ "$first" =~ ^[0-9]+$ ]] || first="$now"
    if (( now - first < CI_REFIRE_AFTER_SECS )); then
        log "PR #$pr: CI $reason for head ${head:0:12} — waiting before re-fire (no repair dispatched)"
        return 0
    fi
    : > "$mark.done"
    log "PR #$pr: CI $reason for head ${head:0:12} for >=${CI_REFIRE_AFTER_SECS}s → re-firing CI via close/reopen (once per head; no repair dispatched)"
    GH pr close "$pr" ${REPO:+--repo "$REPO"} >/dev/null 2>&1 || true
    GH pr reopen "$pr" ${REPO:+--repo "$REPO"} >/dev/null 2>&1 \
        && emit "$(printf '{"ts":"%s","kind":"review_organ_ci_refired","pr":%s,"head":"%s","reason":"%s"}' "$(ts)" "$pr" "$(json_str "$head")" "$(json_str "$reason")")" \
        || log "WARN: PR #$pr reopen failed after close — needs operator attention"
}

# maybe_dispatch_ci_red_repair <pr> <head> — RESILIENT-1633 (PHASE-R R6):
# When an open PR has at least one required check (cargo-check, cargo-test-shard,
# fast-checks, verified) in COMPLETED/FAILURE state on its current head SHA:
#   - Ignore checks matching docs/ci-flake-catalogue.md or
#     docs/process/KNOWN_FLAKES.yaml (check_flakes), CANCELLED checks, and
#     non-required/advisory checks (INFRA-849).
#   - Never run on a PR carrying `pr-cut` or any hold label
#     (no-auto-merge, hold, do-not-merge, CHUMP_HOLD).
#   - Enforce at most 1 repair dispatch per tick (DISPATCHED < 1) and
#     idempotency per (pr, head_sha) via a stamp file under
#     ${CHUMP_CI_REPAIR_STAMP_DIR:-$CHECKOUT/.chump-locks/ci-repair-dispatched}.
#   - Ensure `review-held` is applied so the repaired head still requires a
#     fresh VERDICT: APPROVE from the review organ.
#   - Invoke `chump dispatch "$gap" --backend headless --repair` (never
#     --auto-merge) and emit kind=pr_repair_dispatched.
maybe_dispatch_ci_red_repair() {
    local pr="$1" head="$2"
    if [[ "$REPAIR_DEFER" == 1 ]]; then REPAIR_QUEUE+=("ci-red $pr $head"); return 0; fi
    if [[ "$REPAIR_DISPATCH_ENABLED" != 1 ]]; then
        return 0
    fi
    if (( DISPATCHED_CI_RED >= REPAIR_CAP_CI_RED )); then
        log "PR #$pr: CI-red repair skipped — per-tick repair cap ($REPAIR_CAP_CI_RED) already reached"
        return 0
    fi
    if repair_live_bound_hit "CI-red repair" "$pr"; then return 0; fi
    if (( REPAIR_ATTEMPTS >= REPAIR_ATTEMPT_CAP )); then
        log "PR #$pr: CI-red repair skipped — repair attempt ceiling ($REPAIR_ATTEMPT_CAP per tick) reached"
        return 0
    fi
    local labels_payload blocked_lbl
    labels_payload="$(CHUMP_GH_CALL_CRITICALITY=background GH pr view "$pr" ${REPO:+--repo "$REPO"} \
        --json labels,comments 2>/dev/null || true)"
    if [[ -n "$labels_payload" ]]; then
        blocked_lbl="$(python3 -c '
import json, sys
try:
    d = json.loads(sys.stdin.read())
except Exception:
    sys.exit(0)
blocked = {"pr-cut", "no-auto-merge", "hold", "do-not-merge", "chump_hold"}
for l in d.get("labels") or []:
    name = (l.get("name", "") if isinstance(l, dict) else str(l)).strip()
    if name.lower() in blocked:
        print(name)
        sys.exit(0)
' <<<"$labels_payload" 2>/dev/null || true)"
        if [[ -n "$blocked_lbl" ]]; then
            log "PR #$pr: carries '$blocked_lbl' label — skipping CI-red repair dispatch"
            return 0
        fi
    fi

    local roll failed_check
    roll="$(CHUMP_GH_CALL_CRITICALITY=background GH pr view "$pr" ${REPO:+--repo "$REPO"} \
        --json statusCheckRollup,headRefOid 2>/dev/null || true)"
    [[ -n "$roll" ]] || return 0
    # RESILIENT-2346: ignore checks from superseded (older) runs of the same workflow.
    roll="$(printf '%s' "$roll" | python3 "$REPO_ROOT/scripts/dispatch/rollup-latest-run.py" 2>/dev/null || printf '%s' "$roll")"
    failed_check="$(HEAD_SHA="$head" \
        FLAKE_MD="${CHUMP_CI_FLAKE_CATALOGUE:-$REPO_ROOT/docs/ci-flake-catalogue.md}" \
        FLAKE_YAML="${CHUMP_KNOWN_FLAKES_FILE:-$REPO_ROOT/docs/process/KNOWN_FLAKES.yaml}" \
        python3 -c '
import json, os, pathlib, re, sys
try:
    d = json.loads(sys.stdin.read())
except Exception:
    sys.exit(1)
if (d.get("headRefOid") or "").lower() != (os.environ.get("HEAD_SHA") or "").lower():
    sys.exit(1)
flakes = set()
for p_env in ("FLAKE_MD", "FLAKE_YAML"):
    p = os.environ.get(p_env) or ""
    if p and pathlib.Path(p).is_file():
        txt = pathlib.Path(p).read_text(errors="replace")
        for m in re.finditer(r"check_name:\s*[\"'\''`]?([^\"'\''`\n#]+)", txt):
            flakes.add(m.group(1).strip().lower())
        if p.endswith(".md"):
            for m in re.finditer(r"`([^`\n]+)`", txt):
                flakes.add(m.group(1).strip().lower())
            for raw_line in txt.splitlines():
                cleaned = re.sub(r"^[-*#\s]+", "", raw_line).strip().strip("`").lower()
                if cleaned:
                    flakes.add(cleaned)
required = {"cargo-check", "cargo-test-shard", "fast-checks", "verified"}
for c in d.get("statusCheckRollup") or []:
    status = (c.get("status") or "").upper()
    concl = (c.get("conclusion") or "").upper()
    name = (c.get("name") or "").strip()
    if status and status != "COMPLETED":
        continue
    if concl != "FAILURE":
        continue
    nl = name.lower()
    if nl in flakes:
        continue
    if nl in required or nl.startswith("cargo-test-shard ("):
        print(name)
        sys.exit(0)
sys.exit(1)
' <<<"$roll" 2>/dev/null || true)"
    [[ -n "$failed_check" ]] || return 0

    # Keep/apply review-held so the repaired head requires a fresh VERDICT: APPROVE.
    label_add "$pr" "$REVIEW_HOLD_LABEL"

    local stamp_dir stamp_file
    stamp_dir="${CHUMP_CI_REPAIR_STAMP_DIR:-$CHECKOUT/.chump-locks/ci-repair-dispatched}"
    mkdir -p "$stamp_dir" 2>/dev/null || true
    stamp_file="$stamp_dir/${pr}-${head}"
    if [[ -f "$stamp_file" ]]; then
        log "PR #$pr: CI-red repair already dispatched for head ${head:0:12} ($failed_check) — skipping (idempotent)"
        return 0
    fi
    if [[ -f "$stamp_file.pending" ]]; then
        log "PR #$pr: CI-red repair for head ${head:0:12} is still in flight (pending) — not dispatching another"
        return 0
    fi
    # RESILIENT-2294/2360: see dispatch_repair — a head that exhausted
    # REPAIR_MAX_ATTEMPTS was closed; never re-dispatch.
    if repair_exhausted_active ci-red "$pr" "$head"; then
        log "PR #$pr: CI-red repair attempts exhausted for head ${head:0:12} (closed); not retrying"
        return 0
    fi
    if repair_backoff_active ci-red "$pr" "$head"; then
        log "PR #$pr: CI-red repair for head ${head:0:12} failed within ${REPAIR_FAIL_BACKOFF_SECS}s; backing off (RESILIENT-2235)"
        return 0
    fi

    local branch gap
    branch="$(CHUMP_GH_CALL_CRITICALITY=background GH pr view "$pr" ${REPO:+--repo "$REPO"} --json headRefName --jq '.headRefName' 2>/dev/null || true)"
    gap="$(derive_gap_for_pr "$pr" "$branch")"
    if [[ -z "$gap" ]]; then
        log "PR #$pr: deterministic CI-red ($failed_check) but no gap id in branch '$branch' — no repair dispatched"
        return 0
    fi

    # ZERO-WASTE-164: the dominant fast-checks red is the census shrink-only gate (a
    # new scripts/ci test added unwired). That fix is mechanical — run the no-model
    # fixer FIRST; fall back to the model repair only when it cannot resolve it
    # (exit 3 = no unwired test to wire, anything else = fixer failed).
    if [[ "$failed_check" == "fast-checks" && -x "$CHECKOUT/scripts/coord/wire-unwired-tests.sh" ]]; then
        local wrc=0 wout
        wout="$(bash "$CHECKOUT/scripts/coord/wire-unwired-tests.sh" --pr "$pr" ${REPO:+--repo "$REPO"} --gap "$gap" 2>&1)" || wrc=$?
        if fixer_rc_skips_model_repair "$wrc"; then
            log "PR #$pr: census-shrink fixer wired unwired scripts/ci tests for $gap (no model call) — skipping model repair"
            printf '%s\n' "$failed_check" > "$stamp_file" 2>/dev/null || true
            emit "$(printf '{"ts":"%s","kind":"pr_repair_dispatched","pr":%s,"gap":"%s","head":"%s","reason":"ci_red_wire_fixer","failed_check":"%s","ok":true,"exit":0,"err":""}' \
                "$(ts)" "$pr" "$(json_str "$gap")" "$(json_str "$head")" "$(json_str "$failed_check")")"
            return 0
        fi
        log "PR #$pr: census-shrink fixer did not resolve (exit $wrc) — falling back to model repair"
    fi

    log "PR #$pr: deterministic CI-red on required check '$failed_check' for head ${head:0:12} → dispatching repair for $gap (--repair, no auto-merge)"
    local rc=0
    REPAIR_ATTEMPTS=$((REPAIR_ATTEMPTS + 1))
    run_repair_dispatch "$gap" "CI-red " ci-red "$pr" "$head" || rc=$?
    if (( REPAIR_PENDING == 1 )); then
        repair_mark_pending "$stamp_file" ci-red "$pr" "$head" "$gap" "$failed_check"
        DISPATCHED_CI_RED=$((DISPATCHED_CI_RED + 1))
        emit "$(printf '{"ts":"%s","kind":"pr_repair_detached","pr":%s,"gap":"%s","head":"%s","reason":"ci_red","failed_check":"%s","wall_secs":%s}' \
            "$(ts)" "$pr" "$(json_str "$gap")" "$(json_str "$head")" "$(json_str "$failed_check")" "$REPAIR_DISPATCH_WALL_SECS")"
        return 0
    fi
    repair_record_result ci-red "$pr" "$head" "$rc"
    # RESILIENT-2232: stamp (and count against the cap) only a dispatch that
    # started; a failed one retries next tick (after the RESILIENT-2235 backoff)
    # and does not use up the cap.
    if (( rc == 0 )); then
        printf '%s\n' "$failed_check" > "$stamp_file" 2>/dev/null || true
        DISPATCHED=$((DISPATCHED + 1)); DISPATCHED_CI_RED=$((DISPATCHED_CI_RED + 1))
    fi
    emit "$(printf '{"ts":"%s","kind":"pr_repair_dispatched","pr":%s,"gap":"%s","head":"%s","reason":"ci_red","failed_check":"%s","ok":%s,"exit":%s,"err":"%s"}' \
        "$(ts)" "$pr" "$(json_str "$gap")" "$(json_str "$head")" "$(json_str "$failed_check")" "$([[ $rc == 0 ]] && echo true || echo false)" "$rc" "$(json_str "$REPAIR_DISPATCH_ERR")")"
}

# current_head_verdict <pr> <head> — prints APPROVE or CHANGES_REQUIRED when a
# prior review comment AUTHORED BY THE ORGAN already names THIS exact head sha
# (`head: <sha>`), rc 1 (no output) when the current head has no verdict from the
# organ yet. This is the idempotency predicate behind design item (a): only PRs
# whose current head has NO organ verdict are (re)reviewed, so a 15-min tick does
# not re-review, re-post, or re-dispatch a PR it already judged this head.
# A forged VERDICT comment from any other account is ignored (CREDIBLE-1542 review
# REQUIRED): it must not short-circuit the independent review. Reads comments via
# gh (no local ref needed); the comments payload carries `author.login`.
# ZERO-WASTE-164: the ONLY fixer exit that skips the model repair is 0 (wired +
# committed + pushed). 3 (nothing to wire), 4 (still unwired), 2 (census or env
# failure) and anything else fall through to the model repair. Pinned by
# scripts/ci/test-zero-waste-164-wire-unwired.sh, which lifts this function.
fixer_rc_skips_model_repair() {
    [[ "${1:-}" == "0" ]]
}

# ci_only_rereview_allowed <pr> <head> — RESILIENT-2350. rc 0 ONLY when (1) no
# re-review marker exists for this exact PR+head (one re-review per head, ever);
# (2) the organ's latest verdict for this head lists blockers that are ALL CI-run
# failures — any code-finding word (pin/mutant/test/gate/exit/...) fails closed;
# (3) verified_green (RESILIENT-2346 newest-run-per-workflow) says the head is
# green now, so a real newest-run FAILURE stays held. It writes the marker
# before returning 0; if the marker can't be written, it returns 1 and the PR
# stays held. JSON goes on stdin, never argv (RESILIENT-2320).
ci_only_rereview_allowed() {
    local pr="$1" head="$2" marker="$CHECKOUT/.chump-locks/ci-only-rereview/${1}-${2}"
    [[ -f "$marker" ]] && return 1
    CHUMP_GH_CALL_CRITICALITY=background GH pr view "$pr" ${REPO:+--repo "$REPO"} --json comments 2>/dev/null \
      | HEAD_SHA="$head" TRUSTED_AUTHOR="$ORGAN_LOGIN" python3 -c '
import json, os, re, sys
try:
    d = json.loads(sys.stdin.read())
except Exception:
    sys.exit(1)
head = os.environ["HEAD_SHA"].lower(); who = os.environ["TRUSTED_AUTHOR"].strip().lower()
mine = [c for c in d.get("comments") or [] if isinstance(c, dict)
        and ((c.get("author") or {}).get("login") or "").strip().lower() == who and who
        and any(head.startswith(m.lower()) for m in re.findall(r"(?im)^[ \t]*head:[ \t]*([0-9a-f]{7,40})", c.get("body") or ""))]
if not mine:
    sys.exit(1)
body = sorted(mine, key=lambda c: c.get("createdAt") or "")[-1].get("body") or ""
b = re.findall(r"(?im)^[ \t]*blockers?:[ \t]*(.*)$", body)
if not b:
    sys.exit(1)
items = [x for x in (re.sub(r"^\s*(\(\d+\)|b\d+\b)", "", i).strip(" .`") for i in b[-1].lower().split(";")) if x]
NAMES = re.compile(r"\b(verified|fast-checks|cargo-check|cargo-test-shard( \([^)]*\))?)(?![\w-])")
CI = re.compile(r"\b(ci|checks?|check[- ]runs?|workflow runs?)\b")
RED = re.compile(r"\b(red|fail(s|ed|ing|ure)?|cancell?ed|timed[ -]?out|not green)\b")
CODE = re.compile(r"pin|mutant|test|gate|exit|refus|wire|regress|bug|surviv|vacuous|diff|rebase|restor|break|broke|wrong|missing|unmapped|malformed|flak|should|must|because|instead")
sys.exit(0 if items and all((CI.search(i) or NAMES.search(i)) and RED.search(i) and not CODE.search(NAMES.sub("", i)) for i in items) else 1)
' || return 1
    if ! verified_green "$pr" "$head"; then
        log "PR #$pr: CI-only CHANGES REQUIRED but newest runs not green ($VG_REASON) — stays held"
        return 1
    fi
    mkdir -p "${marker%/*}" 2>/dev/null && : > "$marker" 2>/dev/null
}

current_head_verdict() {
    local pr="$1" head="$2" payload
    payload="$(CHUMP_GH_CALL_CRITICALITY=background GH pr view "$pr" ${REPO:+--repo "$REPO"} \
        --json comments 2>/dev/null || true)"
    [[ -n "$payload" ]] || return 1
    HEAD_SHA="$head" TRUSTED_AUTHOR="$ORGAN_LOGIN" GATE_LIST_VERSION="$GATE_LIST_VERSION" python3 -c '
import json, os, re, sys
try:
    d = json.loads(sys.stdin.read())
except Exception:
    sys.exit(1)
head = (os.environ.get("HEAD_SHA","") or "").lower()
trusted = (os.environ.get("TRUSTED_AUTHOR","") or "").strip().lower()
verd = re.compile(r"^[ \t]*VERDICT:[ \t]*(APPROVE|CHANGES[ \t]+REQUIRED)[ \t]*$", re.I | re.M)
headmark = re.compile(r"^[ \t]*head:[ \t]*([0-9a-fA-F]{7,40})", re.I | re.M)
cands = []
for c in d.get("comments") or []:
    b = c.get("body","") if isinstance(c, dict) else str(c)
    hm = headmark.search(b or "")
    if not hm:
        continue
    # A comment names THIS head when its >=7-hex marker is a prefix of the full head.
    if not head.startswith(hm.group(1).lower()):
        continue
    author = ""
    if isinstance(c, dict):
        a = c.get("author") or {}
        if isinstance(a, dict):
            author = (a.get("login") or "")
    # Only a verdict authored by the organ itself is idempotent; a forged one is not.
    if not trusted or author.strip().lower() != trusted:
        continue
    cands.append((c.get("createdAt","") if isinstance(c, dict) else "", b))
if not cands:
    sys.exit(1)
cands.sort(key=lambda t: t[0])
body = cands[-1][1]
# CREDIBLE-1592: a MECHANICAL gate-file hold stamps the gate-list version it was
# decided under. If the list has since changed, that hold is stale — treat THIS
# head as having no current verdict (rc 1) so the organ re-evaluates it. A real
# model verdict carries no gate-list-version stamp and is therefore never
# re-reviewed on the same head.
glv = re.compile(r"^[ \t]*gate-list-version:[ \t]*(\S+)", re.I | re.M)
gm = glv.search(body)
cur = (os.environ.get("GATE_LIST_VERSION","") or "").strip()
if gm and cur and gm.group(1).strip() != cur:
    sys.exit(1)
hits = [("APPROVE" if m.group(1).upper().startswith("APPROVE") else "CHANGES_REQUIRED")
        for m in verd.finditer(body)]
if not hits:
    sys.exit(1)
if len(set(hits)) == 1:
    if hits[0] == "CHANGES_REQUIRED" and "mechanical gate (EFFECTIVE-1970)" in body:
        print("CHANGES_REQUIRED_PIN_HOLD"); sys.exit(0)
    # m-bf10a625: same no-repair treatment for an empty PR. Read only the FIRST
    # mutants line (the header post_verdict writes), so a model review that merely
    # quotes this marker still gets its repair.
    mm = re.search(r"^mutants:[ \t]*(.*)$", body, re.M)
    if hits[0] == "CHANGES_REQUIRED" and mm and "mechanical gate (EMPTY-DIFF)" in mm.group(1):
        print("CHANGES_REQUIRED_PIN_HOLD"); sys.exit(0)
    print(hits[0]); sys.exit(0)
# Disagreement WITHIN one organ-authored comment is the parse-downgrade
# signature (CREDIBLE-1594, #5615 bb2d12c96): the organ wraps its own verdict
# identically top and bottom around the quoted model review, so the only way a
# single comment disagrees is organ=CHANGES wrapping an embedded model APPROVE.
# If every blockers line reads as none under the corrected rule, the CHANGES was
# a stale parse artifact of the old buggy accept-set — report NO current verdict
# (exit 1) so the organ re-reviews THIS head with the fixed parser and lands a
# fresh verdict. No env var, no hand-posted verdict. A real blocker still holds.
def _blockers_none(raw):
    v = raw.strip().lower()
    while len(v) >= 2 and v[0] == v[-1] and v[0] in "\x27\x22\x60":
        v = v[1:-1].strip()
    v = v.strip(".").strip()
    return v in ("", "none", "<none>", "<none, or a one-line list>",
                 "(none)", "n/a", "na", "-")
blocker = re.compile(r"^[ \t]*blockers?:[ \t]*(.*)$", re.I | re.M)
blines = list(blocker.finditer(body))
if blines and all(_blockers_none(m.group(1)) for m in blines):
    sys.exit(1)  # parse-downgrade → re-review this head
print("CHANGES_REQUIRED"); sys.exit(0)
' <<<"$payload"
}

# pr_diff_patch_id <pr> — the STABLE patch-id of the PR's current diff, exactly as
# AC1 specifies: `git diff origin/main...HEAD | git patch-id --stable`. `gh pr diff`
# returns the three-dot (merge-base) diff — the same content as that git diff — and
# `git patch-id` hashes only the hunk content (independent of context line numbers),
# so the two ids are identical. Using gh keeps this consistent with
# build_prompt_file and needs no local head ref. Prints the 40-hex id, or nothing
# when the diff is empty/uncomputable (→ a record can never match → fail closed).
pr_diff_patch_id() {
    local pr="$1" id=""
    id="$(GH pr diff "$pr" ${REPO:+--repo "$REPO"} 2>/dev/null | git patch-id --stable 2>/dev/null | awk 'NR==1{print $1}')" || true
    printf '%s' "$id"
}

# approved_patch_id <pr> — CREDIBLE-1599. Prints the PR-diff patch-id recorded on
# the organ's most-recent APPROVE comment (the `patch-id: <id>` line post_verdict
# stamps), rc 1 (no output) when the organ has posted no APPROVE carrying a patch-id.
# Only the ORGAN trusted login ($ORGAN_LOGIN) is read — a forged APPROVE from any
# other account is ignored (anyone can comment on a public PR), exactly as
# current_head_verdict / review_hold_allows do. This is how the next tick knows an
# updated head (new sha from update-branch / the rebase) carries the SAME content as
# an already-reviewed head: the approved patch-id survives the head move. Fail
# closed: empty trusted login or unreadable comments payload → rc 1.
approved_patch_id() {
    local pr="$1" payload
    [[ -n "$ORGAN_LOGIN" ]] || return 1
    payload="$(CHUMP_GH_CALL_CRITICALITY=background GH pr view "$pr" ${REPO:+--repo "$REPO"} \
        --json comments 2>/dev/null || true)"
    [[ -n "$payload" ]] || return 1
    TRUSTED_AUTHOR="$ORGAN_LOGIN" python3 -c '
import json, os, re, sys
try:
    d = json.loads(sys.stdin.read())
except Exception:
    sys.exit(1)
trusted = (os.environ.get("TRUSTED_AUTHOR","") or "").strip().lower()
if not trusted:
    sys.exit(1)
verd = re.compile(r"^[ \t]*VERDICT:[ \t]*APPROVE[ \t]*$", re.I | re.M)
pidmark = re.compile(r"^[ \t]*patch-id:[ \t]*([0-9a-fA-F]{12,40})", re.I | re.M)
cands = []
for c in d.get("comments") or []:
    b = c.get("body","") if isinstance(c, dict) else str(c)
    author = ""
    if isinstance(c, dict):
        a = c.get("author") or {}
        if isinstance(a, dict):
            author = (a.get("login") or "")
    if author.strip().lower() != trusted:
        continue
    if not verd.search(b or ""):
        continue
    pm = pidmark.search(b or "")
    if not pm:
        continue
    cands.append((c.get("createdAt","") if isinstance(c, dict) else "", pm.group(1).lower()))
if not cands:
    sys.exit(1)
cands.sort(key=lambda t: t[0])
print(cands[-1][1]); sys.exit(0)
' <<<"$payload"
}

# pr_touches_rust <pr> — exit 0 when the PR changes any Rust build input
# (*.rs / Cargo.toml / Cargo.lock / anything under workspace-hack/), exit 1 when the
# PR is shell-only, exit 3 when the file list cannot be read (fail closed → caller
# treats as Rust and holds). Reads the file list via gh (no local head ref needed),
# the same way gate_files_touched does, so an unfetched head never misclassifies.
pr_touches_rust() {
    local pr="$1" files f
    files="$(CHUMP_GH_CALL_CRITICALITY=background GH pr view "$pr" ${REPO:+--repo "$REPO"} \
        --json files --jq '.files[].path' 2>/dev/null)" || return 3
    [[ -n "$files" ]] || return 3
    while IFS= read -r f; do
        [[ -z "$f" ]] && continue
        case "$f" in
            *.rs|Cargo.toml|Cargo.lock|*/Cargo.toml|*/Cargo.lock|workspace-hack/*|*/workspace-hack/*)
                return 0 ;;
        esac
    done <<< "$files"
    return 1
}

# mutant_record_satisfies <pr> <head> <expected-patch-id> — CREDIBLE-1600. Exit 0
# ONLY when a mutant-capable review RECORD for THIS exact patch-id is present on
# the PR under the organ marker format. (<head> is accepted for call-site symmetry
# but NOT matched against — CREDIBLE-1603: the record's own `head:` line is
# informational; the patch-id proves the reviewed diff, so an update-branch to a new
# head with the same patch-id must not invalidate it.)
#   * authored by the ORGAN trusted login ($ORGAN_LOGIN) — a record from any other
#     account is a forgery (anyone can comment on a public PR) and is ignored;
#   * carries a `patch-id: <id>` line whose id equals the current PR diff patch-id
#     (the full computed id starts with the recorded id, >=12 hex, so a 12-hex
#     short form in a receipt is accepted; a differing id never matches);
#   * names at least one mutant — a line stating an outcome KILLED or SURVIVED.
# A record is NOT a model verdict: it carries no `VERDICT:` line, so it never
# short-circuits current_head_verdict nor satisfies review_hold_allows on its own —
# the organ still runs its OWN model review and arms on model APPROVE PLUS this
# record, never the record alone. Fail closed: an empty expected patch-id, an empty
# trusted login, an unreadable comments payload, or no matching record → return 1.
mutant_record_satisfies() {
    local pr="$1" pid="$3" payload   # "$2" (head) intentionally unread — see header
    [[ -n "$pid" ]] || return 1
    payload="$(CHUMP_GH_CALL_CRITICALITY=background GH pr view "$pr" ${REPO:+--repo "$REPO"} \
        --json comments 2>/dev/null || true)"
    [[ -n "$payload" ]] || return 1
    EXPECT_PID="$pid" TRUSTED_AUTHOR="$ORGAN_LOGIN" python3 -c '
import json, os, re, sys
try:
    d = json.loads(sys.stdin.read())
except Exception:
    sys.exit(1)
expect  = (os.environ.get("EXPECT_PID","") or "").strip().lower()
trusted = (os.environ.get("TRUSTED_AUTHOR","") or "").strip().lower()
if not trusted or not expect:
    sys.exit(1)   # trust nobody / no computable patch-id → fail closed
# CREDIBLE-1603: no head regex — the `head:` line is informational; matching is by
# patch-id (identity of the reviewed diff), not by the head sha it happened to name.
pidmark  = re.compile(r"^[ \t]*patch-id:[ \t]*([0-9a-fA-F]{12,40})", re.I | re.M)
mutline  = re.compile(r"\b(KILLED|SURVIVED)\b")
for c in d.get("comments") or []:
    b = c.get("body","") if isinstance(c, dict) else str(c)
    author = ""
    if isinstance(c, dict):
        a = c.get("author") or {}
        if isinstance(a, dict):
            author = (a.get("login") or "")
    # Only the organ trusted login is a trusted mutant-capable reviewer.
    if author.strip().lower() != trusted:
        continue
    # CREDIBLE-1603: the `head:` line is INFORMATIONAL only. The patch-id below
    # proves the reviewed change is byte-for-byte the current PR diff, so a record
    # satisfies the hold whatever head it names — an update-branch (by the architect
    # or, post-CREDIBLE-1599, by the organ itself) that produces a new head with the
    # SAME patch-id must NOT invalidate an already-posted mutant record. Matching on
    # head would re-hold the PR on every rebase even though nothing in the diff moved.
    pm = pidmark.search(b or "")
    if not pm:
        continue
    # The recorded patch-id must equal the current PR diff patch-id: the full
    # computed id starts with the recorded id (or they are equal).
    if not expect.startswith(pm.group(1).lower()):
        continue
    # A record that names no mutant (no KILLED/SURVIVED outcome line) is ignored.
    if not mutline.search(b or ""):
        continue
    sys.exit(0)
sys.exit(1)
' <<<"$payload"
}

# process_pr <pr> — the whole per-PR decision. Testable with stub gh + claude.
process_pr() {
    local pr="$1"
    local meta author head draft fork head_ref own_lane
    meta="$(CHUMP_GH_CALL_CRITICALITY=background GH pr view "$pr" ${REPO:+--repo "$REPO"} \
        --json isDraft,isCrossRepository,headRefOid,author,headRefName,labels,title,body,autoMergeRequest 2>/dev/null || true)"
    if [[ -z "$meta" ]]; then log "PR #$pr: unreadable — skip"; SKIPPED=$((SKIPPED+1)); return 0; fi
    draft="$(printf '%s' "$meta" | python3 -c 'import json,sys;print(json.load(sys.stdin).get("isDraft"))' 2>/dev/null)"
    fork="$(printf '%s'  "$meta" | python3 -c 'import json,sys;print(json.load(sys.stdin).get("isCrossRepository"))' 2>/dev/null)"
    head="$(printf '%s'  "$meta" | python3 -c 'import json,sys;print(json.load(sys.stdin).get("headRefOid") or "")' 2>/dev/null)"
    author="$(printf '%s' "$meta" | python3 -c 'import json,sys;d=json.load(sys.stdin).get("author") or {};print(d.get("login") or "")' 2>/dev/null)"
    head_ref="$(printf '%s' "$meta" | python3 -c 'import json,sys;print(json.load(sys.stdin).get("headRefName") or "")' 2>/dev/null)"
    own_lane="$(printf '%s' "$meta" | python3 -c '
import json, sys
d = json.load(sys.stdin)
ref = (d.get("headRefName") or "").strip()
labels = {((x or {}).get("name") or "").strip() for x in (d.get("labels") or [])}
title = d.get("title") or ""
body = d.get("body") or ""
text = f"{title}\n{body}"
if (
    ref.startswith("review-organ/")
    or "/review-organ" in ref
    or "-review-organ" in ref
    or bool(labels & {"review-organ-self", "lane:review-organ", "review-organ"})
    or "[review-organ]" in text
    or "lane:review-organ" in text
    or "Chump-Lane: review-organ" in text
):
    print("1")
else:
    # RESILIENT-2443: every branch without an explicit review-organ self-marker
    # (fix/*, feat/*, docs/*, chore/*, agy/*, codex/*, chump/*, claude/*) is independent.
    print("0")
' 2>/dev/null)"

    if [[ "$draft" == "True" ]]; then log "PR #$pr: draft — skip"; SKIPPED=$((SKIPPED+1)); return 0; fi
    # CREDIBLE-1608: on a single-account node (e.g. repairman29), every fleet worker
    # PR shares author.login with --self-login. Independence is decided by lane
    # marker: fleet/worker branches (chump/* or claude/*) without a review-organ
    # self-marker are reviewed; review-organ own-lane PRs (or non-fleet branches
    # under the same login when --skip-same-login-non-fleet is active) are skipped.
    if [[ -n "$SELF_LOGIN" && "$author" == "$SELF_LOGIN" ]]; then
        if [[ "$own_lane" == "1" && ( "$SKIP_SAME_LOGIN_NON_FLEET" == "1" || "$head_ref" == review-organ/* || "$head_ref" == *review-organ* ) ]]; then
            log "PR #$pr: authored by own lane ($author, branch=$head_ref) — not reviewing (independence)"; SKIPPED=$((SKIPPED+1)); return 0
        fi
        log "PR #$pr: author=$author matches --self-login but branch=$head_ref is an independent fleet lane (CREDIBLE-1608) — reviewing"
    fi
    [[ "$head" =~ ^[0-9a-fA-F]{7,40}$ ]] || { log "PR #$pr: no head sha — skip"; SKIPPED=$((SKIPPED+1)); return 0; }

    # CREDIBLE-1653 (AC3): reconcile pass, every tick, independent of which
    # branch below runs this cycle — any PR that STILL carries review-held
    # while armed never gets a second chance to self-correct otherwise (e.g.
    # it was held on an earlier tick, then armed by bot-merge on a LATER tick
    # with no organ re-review in between).
    local has_review_held
    has_review_held="$(printf '%s' "$meta" | python3 -c '
import json, sys
d = json.load(sys.stdin)
print(any(((l or {}).get("name") or "") == "review-held" for l in d.get("labels") or []))
' 2>/dev/null)"
    [[ "$has_review_held" == "True" ]] && disarm_if_armed "$pr"

    # Idempotency (design item (a)): if THIS head already has a verdict comment,
    # do NOT re-review, re-post a verdict, or re-dispatch a repair — only reconcile
    # arming on a prior APPROVE (so a PR that only went green after its APPROVE tick
    # still arms). Without this, every 15-min tick re-reviews each PR (burning the
    # budget) and re-dispatches a repair for each still-open CHANGES PR.
    local prior
    if prior="$(current_head_verdict "$pr" "$head")"; then
        if [[ "$prior" == APPROVE ]]; then
            log "PR #$pr: current-head verdict already APPROVE — reconciling arming only (no re-review)"
            # CREDIBLE-1597: a PR that already carries a current-head organ APPROVE
            # but a STALE review-needs-mutants (from the pre-CREDIBLE-1590 blanket
            # gate list) is held forever because review_hold_allows counts that
            # label. Clear the holds here — gated on a LIVE classification of this
            # head's diff — so a non-gate head drops the stale label and arms, while
            # a head that really touches a ship gate keeps it. gate_rc 3 (diff
            # uncomputable) fails closed → treated as a gate → label kept.
            local igate_rc
            if gate_files_touched "$pr" >/dev/null 2>&1; then igate_rc=0; else igate_rc=$?; fi
            [[ "$igate_rc" == 3 ]] && igate_rc=0
            approve_clear_holds "$pr" "$igate_rc"
            maybe_arm "$pr" "$head"
        elif [[ "$prior" == CHANGES_REQUIRED_PIN_HOLD ]]; then
            # EFFECTIVE-1970: mechanical hold (missing pinning test, or m-bf10a625
            # empty diff) — never dispatch a blind repair on tick 2+ either; wait
            # for a new head.
            log "PR #$pr: current-head verdict already mechanical hold (EFFECTIVE-1970 pinning test / EMPTY-DIFF) — held, no re-review and no repair dispatch"
        else
            # RESILIENT-2232: no re-review, but a repair that never started
            # (no success stamp for this head) is retried, capped per tick.
            # RESILIENT-2350: a verdict whose ONLY stated reason is CI failure,
            # on a head whose newest runs are now green, gets ONE fresh review
            # instead of a repair. Anything else keeps the held/repair path.
            if ci_only_rereview_allowed "$pr" "$head"; then
                log "PR #$pr: current-head CHANGES REQUIRED cited CI failure only and the newest runs are green — ONE re-review of head ${head:0:12} (RESILIENT-2350)"
                prior=""
            else
                log "PR #$pr: current-head verdict already CHANGES REQUIRED — held, no re-review; repair retried unless one already started for this head"
                dispatch_repair "$pr" "$head"
            fi
        fi
        [[ -n "$prior" ]] && { SKIPPED=$((SKIPPED+1)); return 0; }
    fi

    local run_dir; run_dir="$(mktemp -d)"

    # CREDIBLE-1599: the current head has no organ verdict (the idempotency check
    # above fell through). If a prior organ APPROVE recorded a PR-diff patch-id
    # EQUAL to this head's PR-diff patch-id, the content is unchanged from an
    # already-reviewed head — the branch was merely updated by update-branch or the
    # shell-only rebase (new sha, same `git diff origin/main...HEAD | git patch-id
    # --stable`). Re-stamp APPROVE for the new head and arm WITHOUT spending a fresh
    # model review (AC2). A DIFFERING patch-id falls through to a full review below.
    local patch_id approved_pid
    patch_id="$(pr_diff_patch_id "$pr")"
    if [[ -n "$patch_id" ]]; then
        approved_pid="$(approved_patch_id "$pr" 2>/dev/null || true)"
        if [[ -n "$approved_pid" && "$patch_id" == "$approved_pid"* ]]; then
            log "PR #$pr: head ${head:0:12} has no verdict but its PR-diff patch-id ${patch_id:0:12} equals an approved head → re-arming WITHOUT a new model review (branch was updated)"
            post_verdict "$pr" APPROVE "$head" \
                "re-approved after a branch update — PR-diff content unchanged (patch-id ${patch_id:0:12}); no new model review" \
                "" "" "$patch_id"
            local rgate_rc
            if gate_files_touched "$pr" >/dev/null 2>&1; then rgate_rc=0; else rgate_rc=$?; fi
            [[ "$rgate_rc" == 3 ]] && rgate_rc=0
            approve_clear_holds "$pr" "$rgate_rc"
            APPROVED=$((APPROVED+1))
            maybe_arm "$pr" "$head"
            rm -rf "$run_dir"; return 0
        fi
    fi

    # ── m-bf10a625: an empty PR lands nothing, so it never reaches the model or
    # a repair agent. Runs before gate classification, which fails closed on an
    # empty file list and would mislabel it as a gate-file change. A diff we could
    # not FETCH is not an empty diff: hold without a verdict and retry next tick.
    local verdict mutants empty_rc
    if ! GH pr diff "$pr" ${REPO:+--repo "$REPO"} > "$run_dir/diff.patch" 2>/dev/null; then empty_rc=2
    elif bash "$REPO_ROOT/scripts/ci/check-empty-diff.sh" --diff-file "$run_dir/diff.patch" >/dev/null 2>&1; then empty_rc=0
    else empty_rc=$?; fi
    if [[ "$empty_rc" == 1 ]]; then
        log "PR #$pr: EMPTY diff — holding without a model call or repair (m-bf10a625)"
        verdict="CHANGES_REQUIRED"
        mutants="NOT RUN — mechanical gate (EMPTY-DIFF): this PR changes nothing; push the missing work or close it"
        post_verdict "$pr" "$verdict" "$head" "$mutants"
        label_add "$pr" "$REVIEW_HOLD_LABEL"
        disarm_if_armed "$pr"
        CHANGES=$((CHANGES+1)); REVIEWED=$((REVIEWED+1))
        rm -rf "$run_dir"; return 0
    elif [[ "$empty_rc" != 0 ]]; then
        log "PR #$pr: PR diff unreadable (rc=$empty_rc) — holding without posting a verdict, retry next tick (m-bf10a625)"
        label_add "$pr" "$REVIEW_HOLD_LABEL"
        disarm_if_armed "$pr"
        SKIPPED=$((SKIPPED+1)); rm -rf "$run_dir"; return 0
    fi

    local gate_hit="" gate_rc
    if gate_hit="$(gate_files_touched "$pr" 2>/dev/null)"; then gate_rc=0; else gate_rc=$?; fi
    # A diff we cannot compute is fail-closed: treat as a gate change.
    if [[ "$gate_rc" == 3 ]]; then gate_hit="(diff uncomputable — fail closed)"; gate_rc=0; fi

    if [[ "$gate_rc" == 0 && "$REVIEW_MUTANT_RUNNER_AVAILABLE" != "1" ]]; then
        # Gate-file PR, no sandboxed mutant runner. CREDIBLE-1600: the organ can
        # still clear the hold when a mutant-capable review RECORD for THIS exact
        # PR-diff patch-id has been posted under the organ marker format by the
        # trusted login. It then runs its OWN model review and arms on model
        # APPROVE PLUS that record — never the record alone (the arm path still
        # gates on review_hold_allows reading back the organ's written APPROVE).
        # patch_id was already computed at the top of this fresh path (CREDIBLE-1599).
        if mutant_record_satisfies "$pr" "$head" "$patch_id"; then
            log "PR #$pr: gate-file with a trusted mutant-capable record for patch-id ${patch_id:0:12} → running model review (arms on model APPROVE + record)"
            # The record satisfies the mutant requirement — clear a prior MECHANICAL
            # review-needs-mutants hold so it can no longer keep the arm blocked.
            label_remove "$pr" "$REVIEW_NEEDS_MUTANTS_LABEL"
            # fall through to the independent model review below; do NOT hold.
        else
            # No valid record: hold for a mutant-capable reviewer (AC5, fail closed).
            verdict="CHANGES_REQUIRED"
            # RESILIENT-2317: a hold must name who can clear it. mutants-organ-tick.sh
            # only mutates Rust under crates/, so a non-Rust gate file names the
            # honest clearer: a mutant-capable reviewer posting a record.
            local clearer
            case "$gate_hit" in
                crates/*.rs) clearer="chump-mutants-organ.timer (scripts/dispatch/mutants-organ-tick.sh)" ;;
                *) clearer="a mutant-capable reviewer posting a trusted record (mutants-organ-tick.sh mutates only Rust under crates/)" ;;
            esac
            mutants="NOT RUN — gate-file change ($gate_hit) needs a mutant-capable reviewer; labeled review-needs-mutants; clearer: $clearer"
            # Stamp the gate-list version (CREDIBLE-1592): this hold is MECHANICAL
            # (no model review). If the list later changes so this head no longer
            # touches a gate, the next tick re-evaluates instead of reusing forever.
            post_verdict "$pr" "$verdict" "$head" "$mutants" "" "$GATE_LIST_VERSION"
            label_add "$pr" "$REVIEW_NEEDS_MUTANTS_LABEL"
            label_add "$pr" "$REVIEW_HOLD_LABEL"
            disarm_if_armed "$pr"
            HELD_MUTANTS=$((HELD_MUTANTS+1)); REVIEWED=$((REVIEWED+1))
            rm -rf "$run_dir"; return 0
        fi
    fi

    # ── EFFECTIVE-1970 (AC3): fleet quality rule 11 mechanical pre-check. A
    # gate change (exit code / refusal / gate condition) with no pinning test
    # was the blockers line on 30 of 37 open PRs — but only ever caught by
    # THIS organ AFTER a model review slot (and up to REPAIR_MAX_ATTEMPTS
    # repair dispatches) had already been spent on it. Catch it here instead,
    # before build_prompt_file / any model call, with a mechanical verdict.
    # No repair dispatch: a missing pinning test is a human-authored gap, not
    # something a blind repair agent should guess at. (diff.patch: fetched above.)
    local pin_out pin_rc
    # PR #6382: Dependabot uses:-only workflow pin bumps are exempt from the
    # pinning-test rule (same exemption gate_files_touched applies) — lint the
    # diff with those file sections removed. Everything else is still linted.
    pin_lint_diff_sans_dependabot_pins "$pr" "$run_dir/diff.patch" > "$run_dir/diff.lint.patch" 2>/dev/null \
        || cp "$run_dir/diff.patch" "$run_dir/diff.lint.patch"
    pin_out="$(bash "$REPO_ROOT/scripts/ci/test-gate-change-pinned.sh" --diff-file "$run_dir/diff.lint.patch" --skip-self-test 2>&1)" && pin_rc=0 || pin_rc=$?
    if [[ "$pin_rc" == 2 ]]; then
        log "PR #$pr: gate-change-pinned lint setup error (rc=2) — holding without posting verdict (EFFECTIVE-1970)"
        label_add "$pr" "$REVIEW_HOLD_LABEL"
        disarm_if_armed "$pr"
        SKIPPED=$((SKIPPED+1)); rm -rf "$run_dir"; return 0
    elif [[ "$pin_rc" != 0 ]]; then
        log "PR #$pr: mechanical gate-change-pinned FAIL — holding without a model call (EFFECTIVE-1970)"
        verdict="CHANGES_REQUIRED"
        mutants="NOT RUN — mechanical gate (EFFECTIVE-1970): missing pinning test"
        post_verdict "$pr" "$verdict" "$head" "$mutants" "" "$GATE_LIST_VERSION"
        label_add "$pr" "$REVIEW_HOLD_LABEL"
        disarm_if_armed "$pr"
        CHANGES=$((CHANGES+1)); REVIEWED=$((REVIEWED+1))
        rm -rf "$run_dir"; return 0
    fi

    # ── Independent read-only review (AC2). ──
    local pf out body_file
    pf="$(build_prompt_file "$run_dir" "$pr" "$head" "$gate_hit")"
    body_file="$run_dir/review.out"
    if ! bash "$SELF_DIR/review-ro-claude.sh" \
            --run-dir "$run_dir" --checkout "$CHECKOUT" --prompt-file "$pf" \
            --claude-bin "$CLAUDE_BIN" --model "$MODEL" --budget-usd "$BUDGET_USD" \
            > "$body_file" 2>"$run_dir/review.err"; then
        if review_output_is_auth_failure "$body_file" "$run_dir/review.err"; then
            log "PR #$pr: reviewer run failed on an AUTH failure — holding, NOT posting a verdict (CREDIBLE-1702)"
            emit "$(printf '{"ts":"%s","kind":"review_auth_failed","pr":%s,"head":"%s"}' "$(ts)" "$pr" "$(json_str "$head")")"
        else
            log "PR #$pr: reviewer run failed — holding (no verdict posted this tick)"
        fi
        label_add "$pr" "$REVIEW_HOLD_LABEL"
        SKIPPED=$((SKIPPED+1)); rm -rf "$run_dir"; return 0
    fi

    # CREDIBLE-1702: `claude -p` can print an auth refusal to STDOUT and still
    # exit 0 (no VERDICT block). Catch that BEFORE the no-VERDICT default below
    # ever turns an auth outage into a real (and repair-dispatching) CHANGES
    # REQUIRED verdict.
    if review_output_is_auth_failure "$body_file" "$run_dir/review.err"; then
        log "PR #$pr: reviewer output is an AUTH failure — holding, NOT posting a verdict (CREDIBLE-1702)"
        emit "$(printf '{"ts":"%s","kind":"review_auth_failed","pr":%s,"head":"%s"}' "$(ts)" "$pr" "$(json_str "$head")")"
        label_add "$pr" "$REVIEW_HOLD_LABEL"
        SKIPPED=$((SKIPPED+1)); rm -rf "$run_dir"; return 0
    fi

    # Parse the LAST verdict block from the reviewer output (never an exit code).
    if verdict="$(review_parse_verdict < "$body_file")"; then :; else
        log "PR #$pr: reviewer produced no VERDICT block — treating as CHANGES REQUIRED"
        verdict="CHANGES_REQUIRED"
    fi
    mutants="$(sed -nE 's/^[[:space:]]*mutants:[[:space:]]*(.*)$/\1/p' "$body_file" | tail -1)"
    [[ -n "$mutants" ]] || mutants="NOT RUN — read-only reviewer"
    REVIEWED=$((REVIEWED+1))

    # CREDIBLE-1599: stamp the PR-diff patch-id on the verdict so a later tick can
    # recognise an updated head (new sha, same diff content) after update-branch /
    # the shell-only rebase and re-arm it WITHOUT a fresh model review.
    post_verdict "$pr" "$verdict" "$head" "$mutants" "$body_file" "" "$patch_id"

    if [[ "$verdict" == APPROVE ]]; then
        APPROVED=$((APPROVED+1))
        # CREDIBLE-1597: on APPROVE clear review-held AND (for a non-gate head)
        # review-needs-mutants, so a stale blanket-gate label never strands the PR.
        # gate_rc is this head's live classification (0 = gate → keep the label).
        approve_clear_holds "$pr" "$gate_rc"
        maybe_arm "$pr" "$head"
    else
        CHANGES=$((CHANGES+1))
        label_add "$pr" "$REVIEW_HOLD_LABEL"
        disarm_if_armed "$pr"
        dispatch_repair "$pr" "$head"
    fi
    rm -rf "$run_dir"
}

# maybe_arm <pr> <head> — HEAD-PINNED self-merge, never --auto, never a fork,
# only on a written current-head APPROVE (read back via review_hold_allows, AC3)
# AND verified-green for that exact head.
maybe_arm() {
    local pr="$1" head="$2"
    local fork
    fork="$(CHUMP_GH_CALL_CRITICALITY=background GH pr view "$pr" ${REPO:+--repo "$REPO"} --json isCrossRepository --jq '.isCrossRepository' 2>/dev/null)" || fork=""
    if [[ "$fork" == "true" || "$fork" == "True" ]]; then
        log "PR #$pr: cross-repository (fork) — NEVER arm"; return 0
    elif [[ "$fork" != "false" && "$fork" != "False" ]]; then
        log "PR #$pr: fork lookup failed (got '${fork}'), not arming; retry next tick"; return 0
    fi
    # AC3: the arm decision reads the APPROVE STRING from the comment for THIS
    # head (fail closed), not any exit code — and ONLY from the organ's own
    # comment ($ORGAN_LOGIN), never a forged one (CREDIBLE-1542 review REQUIRED).
    if ! review_hold_allows "$pr" "$head" "$REPO" "review-organ" "$ORGAN_LOGIN"; then
        log "PR #$pr: review_hold_allows held it (no current-head organ APPROVE / hold label) — not arming"; return 0
    fi
    # CREDIBLE-1599: an organ-APPROVEd head that is BEHIND or DIRTY never lands — the
    # head-pinned merge below fails against strict up-to-date branch protection and
    # the organ used to just WARN and leave the branch stale forever (receipt: #5630
    # / #5627 / #5623 sat approved-but-unlanded for hours). Reconcile the branch
    # FIRST, then let the NEXT tick arm the updated head (its PR-diff patch-id is
    # unchanged, so it re-arms without a fresh review — see process_pr / AC2):
    #   * BEHIND  → update-branch (merge base into the branch) with expected_head_sha
    #               so a concurrent head move aborts the update instead of racing it.
    #   * DIRTY   → if the PR is shell-only (no .rs / Cargo.* / workspace-hack), the
    #               shell-only rebase repair (gh pr update-branch --rebase) — NEVER a
    #               merge; a Rust DIRTY PR is HELD (a rebase would corrupt Cargo.lock /
    #               workspace-hack and needs manual resolution), with a named reason.
    local mss
    mss="$(CHUMP_GH_CALL_CRITICALITY=background GH pr view "$pr" ${REPO:+--repo "$REPO"} --json mergeStateStatus --jq '.mergeStateStatus' 2>/dev/null || true)"
    case "$mss" in
        BEHIND)
            # gh api needs owner/repo in the path; when --repo was not passed, the
            # {owner}/{repo} placeholders resolve from the checkout's git remote.
            local slug="$REPO"; [[ -n "$slug" ]] || slug='{owner}/{repo}'
            log "PR #$pr: APPROVEd head ${head:0:12} is BEHIND base → update-branch (expected_head_sha=${head:0:12}); next tick arms the updated head"
            GH api --method PUT "repos/${slug}/pulls/${pr}/update-branch" -f "expected_head_sha=${head}" >/dev/null 2>&1 \
                && log "PR #$pr: update-branch requested" \
                || log "WARN: PR #$pr update-branch failed (head moved past expected_head_sha, or conflict)"
            return 0 ;;
        DIRTY)
            local rust_rc
            if pr_touches_rust "$pr"; then rust_rc=0; else rust_rc=$?; fi
            if [[ "$rust_rc" == 1 ]]; then
                log "PR #$pr: APPROVEd head ${head:0:12} is DIRTY and shell-only → dispatching the shell-only rebase (gh pr update-branch --rebase, never a merge)"
                GH pr update-branch "$pr" ${REPO:+--repo "$REPO"} --rebase >/dev/null 2>&1 \
                    && log "PR #$pr: shell-only rebase requested" \
                    || log "WARN: PR #$pr shell-only rebase failed (genuine conflict — author repair needed)"
            else
                log "PR #$pr: APPROVEd head ${head:0:12} is DIRTY and touches Rust (.rs/Cargo.*/workspace-hack) — HELD, no auto-rebase of a Rust conflict (Cargo.lock/workspace-hack need manual resolution)"
                label_add "$pr" "$REVIEW_HOLD_LABEL"
            fi
            return 0 ;;
    esac
    if ! verified_green "$pr" "$head"; then
        log "PR #$pr: not verified-green for head ${head:0:12} (reason=$VG_REASON) — not arming (head may have moved)"
        case "$VG_REASON" in
            absent|queued)
                # RESILIENT-2252: absent/queued CI is a trigger problem, never a model repair slot.
                maybe_refire_ci "$pr" "$head" "$VG_REASON"
                return 0 ;;
            red) maybe_dispatch_ci_red_repair "$pr" "$head" ;;
        esac
        return 0
    fi
    log "PR #$pr: APPROVE for head ${head:0:12} + verified green → head-pinned squash merge (no auto-merge)"
    GH pr merge "$pr" ${REPO:+--repo "$REPO"} --squash --match-head-commit "$head" >/dev/null 2>&1 \
        && { ARMED=$((ARMED+1)); log "PR #$pr: merged head-pinned"; ship_merged_gap "$pr" "$head"; } \
        || log "WARN: PR #$pr head-pinned merge did not succeed (head moved or not mergeable)"
}

# gapless_allowlisted <title> [author] — RESILIENT-2343. 0 if the PR is a bot PR
# that legitimately carries no gap id (mirrors allowlist_reason in
# scripts/ci/test-pr-title-gap-id.sh / RESILIENT-2331).
gapless_allowlisted() {
    local title="$1" author="${2:-}"
    case "$author" in
        "dependabot[bot]"|"github-actions[bot]"|"release-plz[bot]"|"app/dependabot") return 0 ;;
    esac
    [[ "$title" =~ ^chore\(capabilities\):\ regenerate\ CAPABILITIES_REGISTRY\.json$ ]] && return 0
    [[ "$title" =~ ^([Bb]ump\ |([Cc]hore|[Bb]uild)\(deps(-dev)?\):|chore\(release\):) ]] && return 0
    return 1
}

# ship_merged_gap <pr> <head> — CREDIBLE-1598. A head-pinned merge that stops at
# `gh pr merge` leaves the PR's gap `open` with closed_pr NULL, so every organ
# landing undercounts the PHASE-R rollup (receipt: #5620 merged CREDIBLE-1592 at
# 04:44Z, gap left open, reconciler reported "clean"). After a merge lands, map
# the PR back to its gap via the head branch and close it THROUGH `chump gap`
# (never a direct state.db write): first write the typed gap_prs link (idempotent,
# CREDIBLE-1520) so the closure reconciler's FK backstop can also see it, then
# ship with the merged PR as closed_pr. A failure is logged, not fatal — the
# gap-closure reconciler's head-branch pass is the durable backstop.
ship_merged_gap() {
    local pr="$1" head="$2" branch gap
    branch="$(CHUMP_GH_CALL_CRITICALITY=background GH pr view "$pr" ${REPO:+--repo "$REPO"} --json headRefName --jq '.headRefName' 2>/dev/null || true)"
    # RESILIENT-2343: allowlisted gapless bot PRs (same matcher as RESILIENT-2331:
    # chore(capabilities) regenerate, dependabot / Build(deps) / release bumps)
    # carry no gap by design. derive_gap_for_pr's title/body fallback could still
    # grab a stray gap id from the body and then fail loud on a store miss —
    # a false tick failure. Classify them "no-gap: skip" BEFORE any gap resolve.
    local gl_title gl_author
    gl_title="$(CHUMP_GH_CALL_CRITICALITY=background GH pr view "$pr" ${REPO:+--repo "$REPO"} --json title --jq '.title' 2>/dev/null || true)"
    gl_author="$(CHUMP_GH_CALL_CRITICALITY=background GH pr view "$pr" ${REPO:+--repo "$REPO"} --json author --jq '.author.login' 2>/dev/null || true)"
    if gapless_allowlisted "$gl_title" "$gl_author"; then
        log "PR #$pr: no-gap: skip — allowlisted gapless PR ('$gl_title', author ${gl_author:-?}); no gap ship (RESILIENT-2343)"
        return 0
    fi
    gap="$(derive_gap_for_pr "$pr" "$branch")"
    if [[ -z "$gap" ]]; then
        log "PR #$pr: merged but no gap id in branch '$branch' — gap not auto-shipped (reconciler backstop covers a linked PR)"
        return 0
    fi
    # RESILIENT-2262: on a --no-repair shard the local store is NOT canonical
    # (reset, or a stale replica that would swallow the ship silently), so the
    # organ records NOTHING here — not a link-pr, not a ship — and does not treat
    # the absence of the gap as a store miss. The merged PR on GitHub IS the
    # published landing; the canonical hub's organ ships it from its look-back
    # (hub_lookback_ship_merged) within one hub tick.
    if (( NO_REPAIR )); then
        emit "$(printf '{"ts":"%s","kind":"review_organ_gap_ship_delegated","pr":%s,"gap":"%s","head":"%s","store":"%s"}' \
            "$(ts)" "$pr" "$(json_str "$gap")" "$(json_str "$head")" "$(json_str "$ORGAN_GAP_STORE")")"
        log "PR #$pr: merged head-pinned on a --no-repair shard — gap $gap NOT shipped into the local store; the canonical hub's merged-PR look-back records closed_pr (RESILIENT-2262)"
        return 0
    fi
    # CREDIBLE-1602 (AC4): the post-merge gap step runs against the ONE
    # canonical store ($ORGAN_GAP_STORE, resolved through state-store.sh) and
    # FAILS LOUD when the merged PR's gap is NOT in that store — it NEVER
    # log-and-continues. A merged PR whose gap is absent from the store the
    # organ resolved means the organ is pointed at the WRONG store (the cuphead
    # three-store split, CREDIBLE-1602); the old warning-only path let that rot
    # undetected and undercounted the PHASE-R rollup. Emit a dedicated event and
    # mark the tick failed so the oneshot exits non-zero and the condition is
    # paged/observable. Pinning CHUMP_STATE_DB on every chump call keeps cwd from
    # retargeting a different store mid-step (AC1: resolve through ONE function,
    # never from cwd).
    #
    # CREDIBLE-1604 (AC1): CHUMP_STATE_DB pins the STORE, but `chump gap ship`'s
    # INFRA-2423 auto-fetch runs `git fetch/pull` in the GapStore's repo_root,
    # which `chump` derives from CHUMP_REPO/CHUMP_HOME/cwd — NOT from
    # CHUMP_STATE_DB. In production the organ runs FROM the node checkout
    # (~/.chumpnode/repo), so the auto-fetch targeted that clone — which carries a
    # standing local edit (docs/process/STASHED_BRANCHES.md) and lags main — and
    # refused ("local main is N commits behind origin/main; cannot auto-pull with
    # uncommitted changes"), leaving every organ landing's gap open (cuphead
    # 2026-10-21, #5624 et al.). Pin CHUMP_REPO to the CANONICAL checkout
    # ($CHECKOUT) on every post-merge chump call so the auto-fetch runs against the
    # clean, current canonical repo, never the node-checkout cwd. This is the
    # same sanctioned-constant pin as CHUMP_STATE_DB (resolved from the $HOME
    # sandbox seam / --checkout CLI arg, NEVER a tunable env read on a safety
    # input; Chief 2026-10-20), not an env knob the systemd unit passes.
    if ! CHUMP_REPO="$CHECKOUT" CHUMP_STATE_DB="$ORGAN_GAP_STORE" chump gap show "$gap" >/dev/null 2>&1; then
        emit "$(printf '{"ts":"%s","kind":"review_organ_gap_store_miss","pr":%s,"gap":"%s","store":"%s","head":"%s"}' \
            "$(ts)" "$pr" "$(json_str "$gap")" "$(json_str "$ORGAN_GAP_STORE")" "$(json_str "$head")")"
        log "FAIL: PR #$pr merged but gap $gap is NOT in the canonical store $ORGAN_GAP_STORE — the organ resolved the WRONG gap store (CREDIBLE-1602). NOT shipping; tick fails loud."
        ORGAN_TICK_FAIL=1
        return 1
    fi
    CHUMP_REPO="$CHECKOUT" CHUMP_STATE_DB="$ORGAN_GAP_STORE" chump gap link-pr "$gap" "$pr" --sha "$head" >/dev/null 2>&1 \
        || log "WARN: PR #$pr link-pr $gap failed (reconciler FK backstop may miss it)"
    # CREDIBLE-1604 (AC4): a ship REFUSAL (e.g. the auto-fetch still blocks, or a
    # proof-of-merge guard trips) now FAILS LOUD — emit review_organ_gap_ship_failed
    # and mark the tick failed so the oneshot exits non-zero — instead of the old
    # WARN that let every organ landing silently leave its gap open and undercount
    # the PHASE-R rollup. It is NEVER a WARN anymore.
    git -C "$CHECKOUT" fetch origin main -q 2>/dev/null || true
    # RESILIENT-2236 (AC1): keep the ship's stderr — a refusal's reason (e.g. "branch
    # is 145 commits behind origin/main") must reach the journal + the event.
    local ship_err_file ship_err
    ship_err_file="$(mktemp 2>/dev/null || echo /dev/null)"
    if CHUMP_REPO="$CHECKOUT" CHUMP_STATE_DB="$ORGAN_GAP_STORE" chump gap ship "$gap" --closed-pr "$pr" >/dev/null 2>"$ship_err_file"; then
        rm -f "$ship_err_file"
        log "PR #$pr: shipped $gap --closed-pr $pr (organ landing recorded in $ORGAN_GAP_STORE)"
    else
        ship_err="$(tail -n 5 "$ship_err_file" 2>/dev/null | tr '\n' ' ' | cut -c1-500)"
        rm -f "$ship_err_file"
        emit "$(printf '{"ts":"%s","kind":"review_organ_gap_ship_failed","pr":%s,"gap":"%s","store":"%s","checkout":"%s","head":"%s","reason":"%s"}' \
            "$(ts)" "$pr" "$(json_str "$gap")" "$(json_str "$ORGAN_GAP_STORE")" "$(json_str "$CHECKOUT")" "$(json_str "$head")" "$(json_str "$ship_err")")"
        log "FAIL: PR #$pr merged but 'chump gap ship $gap --closed-pr $pr' was REFUSED against $CHECKOUT (reason: ${ship_err:-<none>}) — the organ landing left its gap open (CREDIBLE-1604). Tick fails loud."
        ORGAN_TICK_FAIL=1
        return 1
    fi
}

# hub_lookback_ship_merged — RESILIENT-2262 (AC2). The canonical hub records
# the landings a --no-repair shard merged but could not ship: list the PRs
# MERGED in the last 36h, derive each gap from its head branch (the same
# derive_gap_from_branch the merge path uses), and for every gap still `open`
# in THIS store write the typed gap_prs link and ship it with the merged PR as
# closed_pr — THROUGH `chump gap`, pinned to the resolved store and canonical
# checkout exactly like ship_merged_gap, never a direct state.db write. Runs
# only where the store is canonical (never under --no-repair) and only for the
# organ's OWN repo (never inside the --repo froogle sweep, whose store falls
# back to the chump store: a froogle branch that happens to spell a chump gap
# id must not close that chump gap with a froogle PR number). Idempotent: a gap
# already done is skipped and does NOT count against the cap, so the hub's own
# inline-shipped merges cost one `gap show` each; the cap bounds OPEN gaps acted
# on per tick (HUB_LOOKBACK_MAX). A REFUSED ship here is the same failure
# CREDIBLE-1604 made loud on the inline path — after this change the look-back
# is the ONLY path that records a shard's landing, so a refusal emits
# review_organ_gap_ship_failed and fails the tick; it is never a WARN.
HUB_LOOKBACK_HOURS=36
LOOKBACK_LEDGER="${CHUMP_REVIEW_ORGAN_LOOKBACK_LEDGER:-$REPO_ROOT/.chump-locks/review-organ-lookback-refusals.txt}"
HUB_LOOKBACK_MAX=20
hub_lookback_ship_merged() {
    (( NO_REPAIR )) && return 0
    [[ -n "$REPO" ]] && return 0
    local since rows n branch oid moid gap status acted=0 shipped=0 err_file err rkey
    since="$(date -u -d "-${HUB_LOOKBACK_HOURS} hours" +%Y-%m-%d 2>/dev/null || date -u -v-"${HUB_LOOKBACK_HOURS}"H +%Y-%m-%d 2>/dev/null || true)"
    rows="$(CHUMP_GH_CALL_CRITICALITY=background GH pr list --state merged --limit 60 \
        ${since:+--search "merged:>=$since"} --json number,headRefName,headRefOid,mergeCommit \
        --jq '.[] | "\(.number)\t\(.headRefName)\t\(.headRefOid // "")\t\(.mergeCommit.oid // "")"' 2>/dev/null || true)"
    [[ -z "$rows" ]] && return 0
    while IFS=$'\t' read -r n branch oid moid; do
        [[ "$n" =~ ^[0-9]+$ ]] || continue
        gap="$(derive_gap_from_branch "$branch")"
        [[ -z "$gap" ]] && continue
        status="$(CHUMP_REPO="$CHECKOUT" CHUMP_STATE_DB="$ORGAN_GAP_STORE" chump gap show "$gap" 2>/dev/null \
            | sed -nE 's/^[[:space:]]*status:[[:space:]]*([A-Za-z_]+).*/\1/p' | head -n1)"
        [[ "$status" == open ]] || continue
        (( acted >= HUB_LOOKBACK_MAX )) && { log "hub look-back: cap ($HUB_LOOKBACK_MAX open gaps per tick) reached; the rest wait for the next tick"; break; }
        acted=$((acted + 1))
        CHUMP_REPO="$CHECKOUT" CHUMP_STATE_DB="$ORGAN_GAP_STORE" chump gap link-pr "$gap" "$n" --sha "${moid:-$oid}" >/dev/null 2>&1 \
            || { [[ -n "$moid" && "$moid" != "$oid" ]] && CHUMP_REPO="$CHECKOUT" CHUMP_STATE_DB="$ORGAN_GAP_STORE" chump gap link-pr "$gap" "$n" --sha "$oid" >/dev/null 2>&1; } \
            || log "WARN: hub look-back: PR #$n link-pr $gap failed (reconciler FK backstop may miss it)"
        err_file="$(mktemp 2>/dev/null || echo /dev/null)"
        if CHUMP_REPO="$CHECKOUT" CHUMP_STATE_DB="$ORGAN_GAP_STORE" chump gap ship "$gap" --closed-pr "$n" >/dev/null 2>"$err_file"; then
            shipped=$((shipped + 1))
            emit "$(printf '{"ts":"%s","kind":"review_organ_hub_lookback_shipped","pr":%s,"gap":"%s","head":"%s","store":"%s"}' \
                "$(ts)" "$n" "$(json_str "$gap")" "$(json_str "$oid")" "$(json_str "$ORGAN_GAP_STORE")")"
            log "hub look-back: PR #$n merged (branch $branch) but $gap was still open here — shipped $gap --closed-pr $n (RESILIENT-2262)"
        else
            err="$(tail -n 5 "$err_file" 2>/dev/null | tr '\n' ' ' | cut -c1-500)"
            emit "$(printf '{"ts":"%s","kind":"review_organ_gap_ship_failed","pr":%s,"gap":"%s","store":"%s","checkout":"%s","head":"%s","reason":"%s","via":"hub_lookback"}' \
                "$(ts)" "$n" "$(json_str "$gap")" "$(json_str "$ORGAN_GAP_STORE")" "$(json_str "$CHECKOUT")" "$(json_str "$oid")" "$(json_str "$err")")"
            # RESILIENT-2344: persistent per-(PR,gap,reason) ledger. First sighting
            # fails the tick loud + flags needs-human; an identical repeat WARNs only.
            rkey="$n|$gap|$(printf '%s' "$err" | cksum | cut -d' ' -f1)"
            if grep -qxF "$rkey" "$LOOKBACK_LEDGER" 2>/dev/null; then
                log "WARN: hub look-back: PR #$n $gap ship still REFUSED (already reported, RESILIENT-2344; reason: ${err:-<none>}) — not failing the tick"
            else
                log "FAIL: hub look-back: PR #$n merged but 'chump gap ship $gap --closed-pr $n' was REFUSED against $CHECKOUT (reason: ${err:-<none>}) — a shard's landing left its gap open (CREDIBLE-1604 / RESILIENT-2262). Tick fails loud."
                mkdir -p "$(dirname "$LOOKBACK_LEDGER")" 2>/dev/null || true
                printf '%s\n' "$rkey" >> "$LOOKBACK_LEDGER" 2>/dev/null || true
                emit "$(printf '{"ts":"%s","kind":"review_organ_lookback_refusal_reported","pr":%s,"gap":"%s","reason":"%s"}' \
                    "$(ts)" "$n" "$(json_str "$gap")" "$(json_str "$err")")"
                GH pr edit "$n" --add-label needs-human >/dev/null 2>&1 || true
                ORGAN_TICK_FAIL=1
            fi
        fi
        rm -f "$err_file"
    done <<<"$rows"
    (( acted )) && log "hub look-back: $acted open gap(s) behind PRs merged since ${since:-<unknown>}; shipped $shipped (RESILIENT-2262)"
    return 0
}

# ── list of PRs to process ──
declare -a prs=()
if (( ${#ONLY_PRS[@]} )); then
    prs=("${ONLY_PRS[@]}")
else
    while IFS= read -r n; do [[ "$n" =~ ^[0-9]+$ ]] && organ_shard_keeps "$n" && prs+=("$n"); done < <(
        CHUMP_GH_CALL_CRITICALITY=background GH pr list ${REPO:+--repo "$REPO"} \
            --state open --limit 200 --json number --jq '.[].number' 2>/dev/null || true)
fi

log "tick start (${#prs[@]} PRs, shard=$SHARD, checkout=$CHECKOUT)"
# RESILIENT-2262 (AC1): one line per tick names the mode so the journal shows
# WHY no repair ran and where the landings go.
(( NO_REPAIR )) && log "repair dispatch OFF (--no-repair): this node is a review/arm/merge shard without the canonical gap store — repairs and post-merge gap ship are delegated to the canonical hub (RESILIENT-2262)"
# AC1: every tick (re)creates the hold labels if absent, idempotently — so the
# label_add holds below can never no-op against a repo that lacks them.
ensure_review_labels
# RESILIENT-2251: settle last tick's detached repairs before anything else.
reconcile_detached_repairs
# RESILIENT-2262: the canonical hub records the landings its shard(s) merged.
hub_lookback_ship_merged
git -C "$CHECKOUT" fetch origin main -q 2>/dev/null || true
for pr in "${prs[@]}"; do process_pr "$pr"; done
# RESILIENT-2251: repair pass — only after every PR's arm + review work is done.
REPAIR_DEFER=0
if (( NO_REPAIR )); then
    # RESILIENT-2262 (AC1): a shard node runs no repair pass at all — the mode
    # line above is the one log line; the queue is dropped unlogged per PR.
    REPAIR_QUEUE=()
elif (( ${#REPAIR_QUEUE[@]} )); then
    log "repair pass: ${#REPAIR_QUEUE[@]} queued (arm + review passes complete)"
    # RESILIENT-2360 (fairness): sort the queue by cumulative prior-failure
    # count ascending so a PR with fewer (or no) prior failed repairs is
    # dispatched ahead of one with more, when per-tick slots (REPAIR_ATTEMPT_CAP
    # / REPAIR_MAX_LIVE) run out before the whole queue is served. `sort -s`
    # keeps same-count entries in their original (PR-list) order.
    declare -a _repair_queue_sorted=()
    while IFS=$'\t' read -r _ _q; do _repair_queue_sorted+=("$_q"); done < <(
        for _q in "${REPAIR_QUEUE[@]}"; do
            read -r _kind _pr _head <<<"$_q"
            _cnt=0
            _ff="$REPAIR_FAIL_DIR/${_kind}-${_pr}-${_head}"
            [[ -f "$_ff" ]] && { _cnt="$(head -n1 "$_ff" 2>/dev/null)"; [[ "$_cnt" =~ ^[0-9]+$ ]] || _cnt=0; }
            printf '%s\t%s\n' "$_cnt" "$_q"
        done | sort -n -s -k1,1)
    for _q in "${_repair_queue_sorted[@]}"; do
        read -r _kind _pr _head <<<"$_q"
        if [[ "$_kind" == changes ]]; then dispatch_repair "$_pr" "$_head"; else maybe_dispatch_ci_red_repair "$_pr" "$_head"; fi
    done
fi
# RESILIENT-2261: board is repair-starved when the live bound is hit >4 ticks running.
# scanner-anchor: "kind":"repair_live_bound_starved"
_sf="${CHUMP_REPAIR_LOG_DIR:-$CHECKOUT/.chump-locks/repair-logs}/.bound-streak"
if (( REPAIR_BOUND_HIT )); then
    _n="$(cat "$_sf" 2>/dev/null || echo 0)"; [[ "$_n" =~ ^[0-9]+$ ]] || _n=0; _n=$((_n + 1))
    mkdir -p "$(dirname "$_sf")" 2>/dev/null; echo "$_n" >"$_sf" 2>/dev/null || true
    if (( _n > 4 )); then
        emit "$(printf '{"ts":"%s","kind":"repair_live_bound_starved","consecutive_ticks":%s,"max_live":%s}' "$(ts)" "$_n" "$REPAIR_MAX_LIVE")"
        log "WARN: live repair bound hit $_n ticks running — repair-starved: raise CHUMP_REPAIR_MAX_LIVE or add a node"
    fi
else
    rm -f "$_sf" 2>/dev/null || true
fi

emit "$(printf '{"ts":"%s","kind":"review_organ_tick","reviewed":%s,"approved":%s,"changes_required":%s,"held_mutants":%s,"armed":%s,"dispatched":%s,"skipped":%s}' \
    "$(ts)" "$REVIEWED" "$APPROVED" "$CHANGES" "$HELD_MUTANTS" "$ARMED" "$DISPATCHED" "$SKIPPED")"
log "tick done (reviewed=$REVIEWED approved=$APPROVED changes=$CHANGES held_mutants=$HELD_MUTANTS armed=$ARMED dispatched=$DISPATCHED skipped=$SKIPPED)"
if [[ ( "$ORIG_ARGC" -eq 0 || ( "${#ONLY_PRS[@]}" -eq 0 && "$CHECKOUT" == "$HOME/chump" ) ) && -z "$REPO" && -d "$HOME/.chump/external/repairman29/froogle/.git" ]]; then
    log "sweeping external repo repairman29/froogle ($HOME/.chump/external/repairman29/froogle)"
    # RESILIENT-2262: a shard node sweeps froogle as a shard too (no repair, no local ship).
    NO_REPAIR_ARG=""; (( NO_REPAIR )) && NO_REPAIR_ARG="--no-repair"
    bash "$0" --repo repairman29/froogle --checkout "$HOME/.chump/external/repairman29/froogle" --shard "$SHARD" ${SELF_LOGIN:+--self-login "$SELF_LOGIN"} $NO_REPAIR_ARG || ORGAN_TICK_FAIL=1
fi
# CREDIBLE-1602/1604 (AC4): a post-merge gap step that could not find its gap in
# the canonical store (review_organ_gap_store_miss) or had its ship REFUSED
# (review_organ_gap_ship_failed) already emitted its event; surface it as a
# non-zero tick status too, so the oneshot unit's ExecStart fails loud instead
# of exiting 0 over a silently-unshipped landing.
if [[ "$ORGAN_TICK_FAIL" -ne 0 ]]; then
    log "tick FAILED: a post-merge gap step could not resolve its gap in the canonical store or was refused shipping (CREDIBLE-1602/1604) — exiting non-zero"
    exit 1
fi
exit 0
