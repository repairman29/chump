#!/usr/bin/env bash
# scripts/ci/test-dispatch-open-pr-repair.sh — INFRA-8199
#
# `chump dispatch <GAP> --backend headless` with no --prompt, on a gap whose
# PR was already open, auto-built a prompt that decomposed instead of
# repairing (cuphead CREDIBLE-1491.redispatch.log, 2026-10-16 00:35Z: PR
# #5473 on claude/credible-1491 untouched, eight sub-gaps filed). This test
# drives the real binary with a stubbed `gh` on PATH and proves:
#   1. an open PR refuses the dispatch BEFORE any work backend spawns, and
#      the refusal names the PR number and head branch;
#   2. CHUMP_CLAIM_ALLOW_DUPLICATE_PR=0 is not an override (still refuses);
#   3. CHUMP_CLAIM_ALLOW_DUPLICATE_PR=1 turns it into a REPAIR: mode=Repair on
#      the PR head branch, a brief with the PR number, branch and failing
#      check names, no decomposition text, and kind=dispatch_repair_brief_built
#      in ambient with the PR number;
#   4. with no open PR the dispatch proceeds as ordinary work.
# Uses --print-prompt, so nothing is spawned, claimed or pushed.
# No network: gh is a stub. Needs a built chump binary (CHUMP_BIN, or
# ${CARGO_TARGET_DIR:-target}/debug/chump); builds one if cargo is present.

set -uo pipefail

# INFRA-9819: Isolate test from canonical/remote gap-server and host state DB env vars.
unset CHUMP_GAP_SERVER CHUMP_GAP_SERVER_MODE CHUMP_STORE_API_URL CHUMP_GAP_API_URL CHUMP_STATE_DB 2>/dev/null || true

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
# shellcheck source=lib/isolate-gap-env.sh
source "$SCRIPT_DIR/lib/isolate-gap-env.sh"

PASS=0; FAIL=0
ok()   { printf 'PASS: %s\n' "$*"; PASS=$((PASS + 1)); }
fail() { printf 'FAIL: %s\n' "$*" >&2; FAIL=$((FAIL + 1)); }

echo "=== INFRA-8199 dispatch open-PR refuse/repair test ==="

BIN="${CHUMP_BIN:-${CARGO_TARGET_DIR:-$REPO_ROOT/target}/debug/chump}"
if [[ ! -x "$BIN" ]]; then
    if command -v cargo >/dev/null 2>&1; then
        (cd "$REPO_ROOT" && cargo build --bin chump 2>&1 | tail -3)
    fi
fi
if [[ ! -x "$BIN" ]]; then
    echo "FAIL: no chump binary at $BIN and could not build one" >&2
    exit 1
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# Fixture repo the binary runs from (no remote, nothing real to touch).
FIX="$TMP/repo"
mkdir -p "$FIX"
(
    cd "$FIX" && git init -q -b main && git config user.email t@example.com \
        && git config user.name t && echo x > f.txt && git add f.txt \
        && git commit -q -m init
) || { echo "FAIL: fixture git repo" >&2; exit 1; }

STUB="$TMP/bin"
mkdir -p "$STUB"
GH_LOG="$TMP/gh.log"
: > "$GH_LOG"
cat > "$STUB/gh" <<STUBEOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$GH_LOG"
if [[ "\$1" == "pr" && "\$2" == "list" ]]; then
    cat "\${STUB_PR_JSON:?}"
    exit 0
fi
if [[ "\$1" == "pr" && "\$2" == "checks" ]]; then
    cat <<'JSON'
[{"name":"fmt","bucket":"fail"},{"name":"clippy","bucket":"fail"},{"name":"test","bucket":"fail"},{"name":"docs","bucket":"pass"}]
JSON
    exit 1
fi
exit 1
STUBEOF
chmod +x "$STUB/gh"

PR_OPEN="$TMP/pr-open.json"
cat > "$PR_OPEN" <<'JSON'
[{"number":5473,"title":"CREDIBLE-1491: branch-protection baseline","headRefName":"claude/credible-1491"}]
JSON
PR_NONE="$TMP/pr-none.json"
echo '[]' > "$PR_NONE"

AMB="$TMP/ambient.jsonl"

run_dispatch() {
    # $1 = PR json fixture; rest = env assignments
    local fixture="$1"; shift
    (
        cd "$FIX" || exit 99
        env -u CHUMP_CLAIM_ALLOW_DUPLICATE_PR \
            PATH="$STUB:$PATH" STUB_PR_JSON="$fixture" \
            CHUMP_AMBIENT_LOG="$AMB" CHUMP_AMBIENT_NATS=0 CHUMP_REPO="$FIX" \
            "$@" \
            "$BIN" dispatch CREDIBLE-1491 --backend headless --model sonnet --print-prompt
    )
}

# ── 1. open PR, no override → refuse before spawning ─────────────────────────
OUT="$(run_dispatch "$PR_OPEN" 2>&1)"; RC=$?
if [[ $RC -ne 0 ]]; then ok "refuses with non-zero exit (rc=$RC)"; else fail "expected refusal, got rc=0"; fi
grep -q '#5473' <<<"$OUT" && ok "refusal names PR #5473" || fail "refusal missing PR number: $OUT"
grep -q 'claude/credible-1491' <<<"$OUT" && ok "refusal names head branch" || fail "refusal missing head branch: $OUT"
grep -q 'CHUMP_CLAIM_ALLOW_DUPLICATE_PR' <<<"$OUT" && ok "refusal names the override" || fail "refusal missing override hint"
if grep -q 'auto-building the work prompt' <<<"$OUT"; then
    fail "a work prompt was built before the refusal (gate must run first)"
else
    ok "no work prompt built (gate ran before the backend)"
fi

# ── 2. override=0 is not an override ─────────────────────────────────────────
OUT="$(run_dispatch "$PR_OPEN" CHUMP_CLAIM_ALLOW_DUPLICATE_PR=0 2>&1)"; RC=$?
[[ $RC -ne 0 ]] && grep -q '#5473' <<<"$OUT" \
    && ok "CHUMP_CLAIM_ALLOW_DUPLICATE_PR=0 still refuses" \
    || fail "override=0 should refuse (rc=$RC): $OUT"

# ── 3. override=1 → repair brief on the PR head ──────────────────────────────
: > "$AMB"
OUT="$(run_dispatch "$PR_OPEN" CHUMP_CLAIM_ALLOW_DUPLICATE_PR=1 2>&1)"; RC=$?
[[ $RC -eq 0 ]] && ok "override proceeds (rc=0)" || fail "override run failed rc=$RC: $OUT"
# RESILIENT-2237: Repair also carries the PR number so `chump gap preflight`
# can be told WHICH open PR is being repaired (--repair-of/--repair-pr).
grep -q 'mode=Repair { head_branch: "claude/credible-1491", pr_number: 5473 }' <<<"$OUT" \
    && ok "mode is Repair on the PR head branch and carries the PR number (RESILIENT-2237)" || fail "mode not Repair on PR head: $OUT"
grep -q 'REPAIRING an existing pull request' <<<"$OUT" && ok "prompt is a repair brief" || fail "not a repair brief"
grep -q 'PR #5473' <<<"$OUT" && ok "brief names PR #5473" || fail "brief missing PR number"
grep -q 'git push origin HEAD:claude/credible-1491' <<<"$OUT" && ok "brief says fix and push to the head branch" || fail "brief missing push instruction"
for c in fmt clippy test; do
    grep -q -- "  - $c\$" <<<"$OUT" && ok "brief lists failing check: $c" || fail "brief missing failing check $c"
done
grep -q -- '  - docs$' <<<"$OUT" && fail "brief lists a passing check (docs)" || ok "passing checks not listed"
if grep -qi 'decompos' <<<"$OUT"; then
    fail "repair brief contains decomposition text"
else
    ok "repair brief contains no decomposition text"
fi
if grep -q '"kind":"dispatch_repair_brief_built"' "$AMB" && grep -q '"pr_number":5473' "$AMB"; then
    ok "kind=dispatch_repair_brief_built emitted with pr_number=5473"
else
    fail "dispatch_repair_brief_built not in ambient: $(cat "$AMB")"
fi

# ── 4. no open PR → ordinary work ────────────────────────────────────────────
OUT="$(run_dispatch "$PR_NONE" 2>&1)"; RC=$?
[[ $RC -eq 0 ]] && ok "no-PR dispatch proceeds (rc=0)" || fail "no-PR run failed rc=$RC: $OUT"
grep -q 'mode=Work' <<<"$OUT" && ok "no-PR mode is Work" || fail "no-PR mode not Work: $OUT"
grep -q 'INFRA-8199 guard' <<<"$OUT" && ok "work prompt carries the no-self-filing guard" || fail "work prompt missing guard"

# ── 5. RESILIENT-2237 slice 2: bot-merge.sh tells ITS preflight the target ──
# The dispatch-side preflight learned --repair-of/--repair-pr in slice 1, but
# the ship phase runs scripts/coord/bot-merge.sh, which calls `chump gap
# preflight` twice on its own. Without the target those calls hit the
# CREDIBLE-1613 gate on the PR being repaired and exit 10 after the work step
# (closetjunky 2026-12-07: #6005/#6014/#6003, 0 successful repairs all time).
# Extract the helper between its markers and drive it directly — the same
# verbatim-source pattern as test-bot-merge-expired-lease-identity.sh.
BM="$REPO_ROOT/scripts/coord/bot-merge.sh"
HELPER="$TMP/preflight-argv.sh"
sed -n '/^# RESILIENT-2237-helper-begin$/,/^# RESILIENT-2237-helper-end$/p' "$BM" > "$HELPER"
if grep -q '^_bm_gap_preflight_argv()' "$HELPER"; then
    ok "bot-merge.sh carries _bm_gap_preflight_argv between its RESILIENT-2237 markers"
else
    fail "bot-merge.sh lost the RESILIENT-2237 helper markers"
fi
# both call sites use the helper's argv, none still passes bare GAP_IDS
N_HELPER=$(grep -c 'chump gap preflight "${_BM_PREFLIGHT_ARGV\[@\]}"' "$BM")
N_BARE=$(grep -c 'chump gap preflight "${GAP_IDS\[@\]}"' "$BM")
[[ "$N_HELPER" -eq 2 && "$N_BARE" -eq 0 ]] \
    && ok "both bot-merge preflight call sites pass the repair target (helper=$N_HELPER bare=$N_BARE)" \
    || fail "bot-merge preflight call sites: helper=$N_HELPER (want 2) bare=$N_BARE (want 0)"
# dispatch exports the target to the ship phase
grep -q 'repair_ship_env(&opts.mode)' "$REPO_ROOT/src/dispatch.rs" \
    && ok "dispatch ship() exports CHUMP_REPAIR_PR/OF to bot-merge.sh" \
    || fail "dispatch ship() no longer exports the repair target"
# RESILIENT-1618: new internal env vars land as fragments, never in the monolith
REG="$(bash "$REPO_ROOT/scripts/ci/gen-registries.sh" env-vars 2>/dev/null)"
grep -q '^CHUMP_REPAIR_PR$' <<<"$REG" && grep -q '^CHUMP_REPAIR_OF$' <<<"$REG" \
    && ok "CHUMP_REPAIR_PR/OF registered (env-vars.d fragments, RESILIENT-1618)" \
    || fail "CHUMP_REPAIR_PR/OF missing from the generated env-var registry"
argv_of() {  # $1=CHUMP_REPAIR_PR $2=CHUMP_REPAIR_OF → prints argv, one per line
    ( GAP_IDS=("INFRA-8059"); CHUMP_REPAIR_PR="$1"; CHUMP_REPAIR_OF="$2"
      # shellcheck disable=SC1090
      . "$HELPER"; _bm_gap_preflight_argv 2>/dev/null; printf '%s\n' "${_BM_PREFLIGHT_ARGV[@]}" )
}
A="$(argv_of 6005 chump/infra-8059-fleet-1-20261111-165900)"
[[ "$A" == $'INFRA-8059\n--repair-of\nchump/infra-8059-fleet-1-20261111-165900\n--repair-pr\n6005' ]] \
    && ok "repair target → preflight argv carries --repair-of/--repair-pr" \
    || fail "repair argv wrong: $(tr '\n' ' ' <<<"$A")"
A="$(argv_of "" "")"
[[ "$A" == "INFRA-8059" ]] && ok "no target → bare gap id (gate stays strict)" || fail "bare argv wrong: $A"
A="$(argv_of 6005 "")"
[[ "$A" == "INFRA-8059" ]] && ok "PR without branch → strict" || fail "half target admitted: $A"
A="$(argv_of banana chump/x)"
[[ "$A" == "INFRA-8059" ]] && ok "non-numeric PR → strict (no garbage target)" || fail "garbage PR admitted: $A"
# the CLI flags populate the same env
grep -q -- '--repair-pr)       NEXT_IS_REPAIR_PR=1' "$BM" && grep -q -- '--repair-of)       NEXT_IS_REPAIR_OF=1' "$BM" \
    && ok "bot-merge.sh accepts --repair-pr/--repair-of for hand use" \
    || fail "bot-merge.sh missing --repair-pr/--repair-of flags"

# ── 6. RESILIENT-2246: the checkpoint tag carries a message ──────────────────
# With tag.gpgsign=true a bare `git tag` is annotated+signed and needs a message;
# non-tty bot-merge runs have no editor, so the arm step died (PR #6048).
grep -qE 'run_timed 60 git tag -a -m "bot-merge checkpoint for PR #\$\{TARGET_PR\}' "$BM" \
    && ok "bot-merge.sh checkpoint tag is created with -a -m (RESILIENT-2246)" \
    || fail "bot-merge.sh checkpoint tag has no message"
grep -qE 'run_timed 60 git tag "\$\{CHECKPOINT_TAG\}" HEAD' "$BM" \
    && fail "bot-merge.sh still has the bare checkpoint tag" \
    || ok "no bare checkpoint tag left in bot-merge.sh"
# Receipt in a throwaway repo: the message-less annotated form fails without an
# editor; the -a -m form succeeds and produces a tag object.
# The tagger identity is passed with -c: CI runners have no git identity and an
# annotated tag needs one (the first CI run of this receipt failed on that alone).
tag_repo="$(mktemp -d)"
(
    cd "$tag_repo" \
        && git init -q \
        && git -c user.name=t -c user.email=t@t commit -q --allow-empty -m base
) >/dev/null 2>&1
if ( cd "$tag_repo" && env -u EDITOR -u VISUAL GIT_EDITOR=false git -c user.name=t -c user.email=t@t tag -a nomsg HEAD ) >/dev/null 2>&1; then
    fail "annotated tag without a message unexpectedly succeeded"
else
    ok "annotated tag without a message fails with no editor (the failure the fix removes)"
fi
if ( cd "$tag_repo" && env -u EDITOR -u VISUAL GIT_EDITOR=false git -c user.name=t -c user.email=t@t tag -a -m "bot-merge checkpoint for PR #1 at x" withmsg HEAD ) >/dev/null 2>&1 \
    && [[ "$(git -C "$tag_repo" cat-file -t withmsg 2>/dev/null)" == "tag" ]]; then
    ok "annotated tag with -a -m succeeds with no editor and is a tag object"
else
    fail "annotated tag with -a -m failed"
fi
rm -rf "$tag_repo"

# ── 7. RESILIENT-2247: chump claim admits the repair target ──────────────────
# bot-merge exports CHUMP_REPAIR_PR/CHUMP_REPAIR_OF in repair mode (slice 2);
# the INFRA-1982 gate inside `chump claim` must honor them, not only the blanket
# CHUMP_CLAIM_ALLOW_DUPLICATE_PR bypass. The decision is a pure fn with Rust
# unit tests (resilient_2247_repair_target_tests); here we pin the wiring.
AC="$REPO_ROOT/crates/chump-atomic-claim/src/atomic_claim.rs"
grep -qE '^pub fn repair_target_matches\(' "$AC" \
    && ok "atomic_claim.rs defines repair_target_matches (RESILIENT-2247)" \
    || fail "atomic_claim.rs missing repair_target_matches"
grep -qE 'std::env::var\("CHUMP_REPAIR_PR"\)' "$AC" && grep -qE 'std::env::var\("CHUMP_REPAIR_OF"\)' "$AC" \
    && ok "INFRA-1982 claim gate reads CHUMP_REPAIR_PR and CHUMP_REPAIR_OF" \
    || fail "claim gate does not read the repair target env"
grep -qE 'mod resilient_2247_repair_target_tests' "$AC" \
    && ok "repair_target_matches has unit tests" \
    || fail "no unit tests for repair_target_matches"

# ── 8. RESILIENT-2222: a live lease yields to a repair of its OWN open PR ────
# Real binary, real store, pinned under $TMP (never the resolver default).
# The opener session claims the gap and its PR is linked; a different session
# (the review organ's repair dispatch) runs preflight with the repair target.
STORE_2222="$TMP/store-2222/state.db"
mkdir -p "$(dirname "$STORE_2222")"
g2222() {
    (
        cd "$FIX" || exit 99
        env -u CHUMP_NATS_URL -u CHUMP_SESSION_ID -u CHUMP_CLAIM_ALLOW_DUPLICATE_PR \
            PATH="$STUB:$PATH" STUB_PR_JSON="$PR_NONE" \
            CHUMP_AMBIENT_LOG="$AMB" CHUMP_AMBIENT_NATS=0 CHUMP_REPO="$FIX" \
            CHUMP_STATE_DB="$STORE_2222" CHUMP_PREFLIGHT_NO_SUGGEST=1 CHUMP_CLAIM_NO_NATS=1 \
            "$@"
    )
}
RES="$(g2222 env CHUMP_GAP_RESERVE_NO_SIMILARITY=1 CHUMP_GAP_RESERVE_NO_EVIDENCE=1 CHUMP_RESERVE_SCAN_OPEN_PRS=0 "$BIN" gap reserve --domain INFRA --title "INFRA: RESILIENT-2222 lease-yields fixture" --priority P3 --effort s --force 2>&1)"
GID="$(grep -oE 'INFRA-[0-9]+' <<<"$RES" | head -n1)"
if [[ -n "$GID" && -f "$STORE_2222" ]]; then
    ok "fixture gap $GID reserved in a pinned store (not the resolver default)"
else
    fail "fixture reserve failed: $RES"
fi
if [[ -n "$GID" ]]; then
    g2222 "$BIN" gap claim "$GID" --session opener-1-1 --ttl 3600 >/dev/null 2>&1 \
        && ok "opener session holds a live lease on $GID" || fail "claim failed"
    g2222 "$BIN" gap link-pr "$GID" 777 --sha deadbeef >/dev/null 2>&1 \
        && ok "open PR #777 linked to $GID" || fail "link-pr failed"
    OUT="$(g2222 env CHUMP_SESSION_ID=organ-repair-9-9 "$BIN" gap preflight "$GID" 2>&1)"; RC=$?
    [[ $RC -ne 0 ]] && grep -q 'live-claimed by session opener-1-1' <<<"$OUT" \
        && ok "no repair target → the lease still refuses (unchanged)" \
        || fail "no-target preflight should refuse (rc=$RC): $OUT"
    : > "$AMB"
    OUT="$(g2222 env CHUMP_SESSION_ID=organ-repair-9-9 "$BIN" gap preflight "$GID" --repair-pr 777 --repair-of chump/fixture 2>&1)"; RC=$?
    [[ $RC -eq 0 ]] && grep -q 'RESILIENT-2222' <<<"$OUT" && grep -q '#777' <<<"$OUT" \
        && ok "repair of the gap's own open PR #777 is admitted over the live lease" \
        || fail "repair preflight should be admitted (rc=$RC): $OUT"
    grep -q '"kind":"preflight_repair_admitted_over_lease"' "$AMB" && grep -q '"lease_session":"opener-1-1"' "$AMB" \
        && ok "admission is observable: kind=preflight_repair_admitted_over_lease names the lease session" \
        || fail "admission event missing: $(cat "$AMB")"
    OUT="$(g2222 env CHUMP_SESSION_ID=organ-repair-9-9 "$BIN" gap preflight "$GID" --repair-pr 778 --repair-of chump/other 2>&1)"; RC=$?
    [[ $RC -ne 0 ]] && grep -q 'live-claimed' <<<"$OUT" \
        && ok "MUTANT KILLED: a different PR as the target is still refused by the lease" \
        || fail "wrong-target repair must refuse (rc=$RC): $OUT"
    g2222 "$BIN" gap link-pr "$GID" 779 --sha cafebabe --multi >/dev/null 2>&1 || true
    OUT="$(g2222 env CHUMP_SESSION_ID=organ-repair-9-9 "$BIN" gap preflight "$GID" --repair-pr 777 --repair-of chump/fixture 2>&1)"; RC=$?
    [[ $RC -ne 0 ]] \
        && ok "a second open PR (#779) for the gap still blocks even with #777 as target" \
        || fail "second open PR should block (rc=$RC): $OUT"
    g2222 "$BIN" gap unlink-pr "$GID" 779 --reason "RESILIENT-2222 fixture" >/dev/null 2>&1 || true
    OUT="$(g2222 env CHUMP_SESSION_ID=stranger-2-2 "$BIN" gap release "$GID" 2>&1)"; RC=$?
    [[ $RC -eq 0 ]] && grep -q 'no-op' <<<"$OUT" \
        && ok "chump gap release by another session is a no-op (lease untouched)" \
        || fail "stranger release should be a no-op (rc=$RC): $OUT"
    OUT="$(g2222 env CHUMP_SESSION_ID=organ-repair-9-9 "$BIN" gap preflight "$GID" 2>&1)"; RC=$?
    [[ $RC -ne 0 ]] && grep -q 'opener-1-1' <<<"$OUT" \
        && ok "lease still held by the opener after the stranger's release" \
        || fail "lease should survive a stranger's release (rc=$RC): $OUT"
    : > "$AMB"
    OUT="$(g2222 env CHUMP_SESSION_ID=opener-1-1 "$BIN" gap release "$GID" 2>&1)"; RC=$?
    [[ $RC -eq 0 ]] && grep -q "released $GID" <<<"$OUT" \
        && ok "the owner releases its own lease (chump gap release)" \
        || fail "owner release failed (rc=$RC): $OUT"
    grep -q '"kind":"lease_released"' "$AMB" && grep -q 'RESILIENT-2222' "$AMB" \
        && ok "owner release is observable (kind=lease_released, RESILIENT-2222 note)" \
        || fail "lease_released event missing: $(cat "$AMB")"
    OUT="$(g2222 env CHUMP_SESSION_ID=organ-repair-9-9 "$BIN" gap preflight "$GID" --repair-pr 777 --repair-of chump/fixture 2>&1)"; RC=$?
    [[ $RC -eq 0 ]] && grep -q 'RESILIENT-2237' <<<"$OUT" \
        && ok "after the release the ordinary RESILIENT-2237 path admits the repair" \
        || fail "post-release repair preflight failed (rc=$RC): $OUT"
fi
grep -q 'chump gap release "\$GAP_ID"' "$REPO_ROOT/scripts/dispatch/worker.sh" \
    && ok "worker.sh releases its own lease at cycle end (RESILIENT-2222)" \
    || fail "worker.sh does not call chump gap release at cycle end"

# ── 9. RESILIENT-2444: a done gap yields to a repair of its OWN open PR ────────
# Same pattern as RESILIENT-2222: a gap marked done, with an open PR linked,
# should admit a repair when --repair-pr/--repair-of name that PR.
STORE_2444="$TMP/store-2444/state.db"
mkdir -p "$(dirname "$STORE_2444")"
g2444() {
    (
        cd "$FIX" || exit 99
        env -u CHUMP_NATS_URL -u CHUMP_SESSION_ID -u CHUMP_CLAIM_ALLOW_DUPLICATE_PR \
            PATH="$STUB:$PATH" STUB_PR_JSON="$PR_NONE" \
            CHUMP_AMBIENT_LOG="$AMB" CHUMP_AMBIENT_NATS=0 CHUMP_REPO="$FIX" \
            CHUMP_STATE_DB="$STORE_2444" CHUMP_PREFLIGHT_NO_SUGGEST=1 CHUMP_CLAIM_NO_NATS=1 \
            "$@"
    )
}
RES="$(g2444 env CHUMP_GAP_RESERVE_NO_SIMILARITY=1 CHUMP_GAP_RESERVE_NO_EVIDENCE=1 CHUMP_RESERVE_SCAN_OPEN_PRS=0 "$BIN" gap reserve --domain INFRA --title "INFRA: RESILIENT-2444 done-gap fixture" --priority P3 --effort s --force 2>&1)"
GID_DONE="$(grep -oE 'INFRA-[0-9]+' <<<"$RES" | head -n1)"
if [[ -n "$GID_DONE" && -f "$STORE_2444" ]]; then
    ok "fixture gap $GID_DONE reserved in a pinned store (not the resolver default)"
else
    fail "done-gap fixture reserve failed: $RES"
fi
if [[ -n "$GID_DONE" ]]; then
    # Link an open PR to the gap
    g2444 "$BIN" gap link-pr "$GID_DONE" 888 --sha beefface >/dev/null 2>&1 \
        && ok "open PR #888 linked to $GID_DONE" || fail "link-pr failed"
    # Mark the gap as done by updating the status directly
    g2444 sqlite3 "$STORE_2444" \
        "UPDATE gaps SET status = 'done', closed_pr = 888 WHERE id = '$GID_DONE'" \
        >/dev/null 2>&1 \
        && ok "marked $GID_DONE as done" || fail "failed to mark gap as done"

    # Test 1: no repair target → refuse with "already done"
    OUT="$(g2444 env CHUMP_SESSION_ID=organ-repair-2-2 "$BIN" gap preflight "$GID_DONE" 2>&1)"; RC=$?
    [[ $RC -ne 0 ]] && grep -q 'already done' <<<"$OUT" \
        && ok "no repair target → done gap refuses with 'already done'" \
        || fail "done gap should refuse without target (rc=$RC): $OUT"

    # Test 2: repair target matches the gap's open PR → admit
    : > "$AMB"
    OUT="$(g2444 env CHUMP_SESSION_ID=organ-repair-2-2 "$BIN" gap preflight "$GID_DONE" --repair-pr 888 --repair-of chump/fixture-done 2>&1)"; RC=$?
    [[ $RC -eq 0 ]] && grep -q 'RESILIENT-2444' <<<"$OUT" && grep -q '#888' <<<"$OUT" \
        && ok "repair of the gap's own open PR #888 is admitted over the done status" \
        || fail "done-gap repair preflight should be admitted (rc=$RC): $OUT"
    grep -q '"kind":"preflight_repair_admitted_over_done"' "$AMB" && grep -q '"pr_number":888' "$AMB" \
        && ok "admission is observable: kind=preflight_repair_admitted_over_done names PR #888" \
        || fail "done-gate admission event missing: $(cat "$AMB")"

    # Test 3: repair target is a different PR → refuse
    OUT="$(g2444 env CHUMP_SESSION_ID=organ-repair-2-2 "$BIN" gap preflight "$GID_DONE" --repair-pr 889 --repair-of chump/other 2>&1)"; RC=$?
    [[ $RC -ne 0 ]] && grep -q 'done' <<<"$OUT" \
        && ok "MUTANT KILLED: a different PR as target is refused by the done status" \
        || fail "wrong-target repair should refuse (rc=$RC): $OUT"

    # Test 4: repair target is correct but gap status changed → still done
    STATUS="$(g2444 sqlite3 "$STORE_2444" "SELECT status FROM gaps WHERE id = '$GID_DONE'")"
    [[ "$STATUS" == "done" ]] \
        && ok "gap status remains 'done' after all preflight attempts" \
        || fail "gap status changed to: $STATUS"
fi

# ── 5. CREDIBLE-1718: unknown flags are a usage error; --dry-run is side-effect free
OUT="$(cd "$FIX" && PATH="$STUB:$PATH" STUB_PR_JSON="$PR_OPEN" "$BIN" dispatch CREDIBLE-1491 --backend headless --bogus-flag 2>&1)"; RC=$?
[[ $RC -eq 2 ]] && grep -q 'unknown flag' <<<"$OUT" \
    && ok "unknown flag rejected with exit 2" || fail "unknown flag not rejected (rc=$RC): $OUT"
WT_BEFORE="$(cd "$FIX" && git worktree list | wc -l)"
OUT="$(cd "$FIX" && PATH="$STUB:$PATH" STUB_PR_JSON="$PR_OPEN" "$BIN" dispatch CREDIBLE-1491 --backend headless --repair --dry-run 2>&1)"; RC=$?
[[ $RC -eq 0 ]] && ok "--repair --dry-run exits 0" || fail "--repair --dry-run rc=$RC: $OUT"
grep -q '\[dry-run\] would run' <<<"$OUT" && ok "dry-run prints the work command" || fail "no would-run line: $OUT"
WT_AFTER="$(cd "$FIX" && git worktree list | wc -l)"
[[ "$WT_BEFORE" == "$WT_AFTER" ]] && ok "dry-run created no worktree" || fail "worktree count changed"

# ── 10. INFRA-1636: `chump claim` aborts with typed ClaimError::OpenPullRequest
# Drives the REAL claim path (run_claim's INFRA-1982 open-PR gate) with the
# stubbed gh. Pins: non-zero exit, the "Open PR exists" refusal text naming the
# PR/branch/override, NO worktree created (the `return Err` stops the claim),
# and both ambient events in <repo>/.chump-locks/ambient.jsonl
# (claim_open_pr_dup_blocked + claim_aborted_open_pr with cost:0).
# Mutants killed: dropping the `return Err` (claim proceeds → worktree created,
# no refusal), deleting the emit_claim_aborted_open_pr call (event absent),
# altering the Display text (grep on "Open PR exists: #5473" fails).
CL_HOME="$TMP/home-1636"
mkdir -p "$CL_HOME/.chump"
echo 5 > "$CL_HOME/.chump/AUTONOMY_LEVEL"
CL_AMB="$FIX/.chump-locks/ambient.jsonl"
# The farmer readiness gate runs for real (the bypass flag is banned in
# scripts/ by RESILIENT-1636 AC6). It is hermetically GREEN here: the fixture
# repo has no kill-switch sentinel and no farmer-heartbeat (vacuous pass), the
# node state dir is the empty $CL_HOME/.chump (not paused), and a dummy
# ANTHROPIC_API_KEY satisfies the oauth-fresh check (no network call is made).
run_claim_1636() {
    # $1 = PR json fixture; rest = env assignments
    local fixture="$1"; shift
    (
        cd "$FIX" || exit 99
        env -u CHUMP_CLAIM_ALLOW_DUPLICATE_PR -u CHUMP_REPAIR_PR -u CHUMP_REPAIR_OF \
            -u CHUMP_SESSION_ID -u CHUMP_NATS_URL \
            HOME="$CL_HOME" PATH="$STUB:$PATH" STUB_PR_JSON="$fixture" \
            CHUMP_AMBIENT_LOG="$AMB" CHUMP_AMBIENT_NATS=0 CHUMP_REPO="$FIX" \
            CHUMP_CLAIM_NO_FUZZY=1 CHUMP_CLAIM_NO_NATS=1 \
            CHUMP_STATE_DB="$TMP/store-1636/state.db" \
            CHUMP_STATE_DIR="$CL_HOME/.chump" ANTHROPIC_API_KEY=test-fixture-not-a-key \
            "$@" \
            "$BIN" claim CREDIBLE-1491 --role fleet-test --skip-doctor --skip-import
    )
}
mkdir -p "$TMP/store-1636"
rm -f "$CL_AMB"
WT_BEFORE="$(cd "$FIX" && git worktree list | wc -l)"
OUT="$(run_claim_1636 "$PR_OPEN" 2>&1)"; RC=$?
[[ $RC -ne 0 ]] && ok "INFRA-1636: claim with an open PR exits non-zero (rc=$RC)" \
    || fail "INFRA-1636: claim should refuse on open PR, got rc=0: $OUT"
grep -q 'Open PR exists: #5473 already covers CREDIBLE-1491' <<<"$OUT" \
    && ok "INFRA-1636: refusal is the typed ClaimError::OpenPullRequest text" \
    || fail "INFRA-1636: refusal text missing 'Open PR exists: #5473 ...': $OUT"
grep -q 'claude/credible-1491' <<<"$OUT" && grep -q 'CHUMP_CLAIM_ALLOW_DUPLICATE_PR=1' <<<"$OUT" \
    && ok "INFRA-1636: refusal names head branch and override" \
    || fail "INFRA-1636: refusal missing branch/override: $OUT"
WT_AFTER="$(cd "$FIX" && git worktree list | wc -l)"
[[ "$WT_BEFORE" == "$WT_AFTER" ]] \
    && ok "INFRA-1636: no worktree created (claim stopped at the gate)" \
    || fail "INFRA-1636: claim created a worktree despite the open PR"
grep -q '"kind":"claim_aborted_open_pr"' "$CL_AMB" 2>/dev/null \
    && grep '"kind":"claim_aborted_open_pr"' "$CL_AMB" | grep -q '"gap":"CREDIBLE-1491","open_pr":5473,"cost":0' \
    && ok "INFRA-1636: kind=claim_aborted_open_pr emitted with gap, open_pr=5473, cost:0" \
    || fail "INFRA-1636: claim_aborted_open_pr missing/wrong in $CL_AMB: $(cat "$CL_AMB" 2>/dev/null)"
grep -q '"kind":"claim_open_pr_dup_blocked"' "$CL_AMB" 2>/dev/null \
    && ok "INFRA-1636: legacy claim_open_pr_dup_blocked still emitted" \
    || fail "INFRA-1636: claim_open_pr_dup_blocked missing: $(cat "$CL_AMB" 2>/dev/null)"
# Control: with no open PR the gate is silent (the refusal is PR-driven).
rm -f "$CL_AMB"
OUT="$(run_claim_1636 "$PR_NONE" 2>&1)"; RC=$?
if grep -q 'Open PR exists' <<<"$OUT" || grep -q '"kind":"claim_aborted_open_pr"' "$CL_AMB" 2>/dev/null; then
    fail "INFRA-1636: no-PR claim still hit the open-PR refusal: $OUT"
else
    ok "INFRA-1636: no open PR → no open-PR refusal and no abort event"
fi
(cd "$FIX" && git worktree list --porcelain | awk '/^worktree /{print $2}' | tail -n +2 \
    | xargs -r -I{} git worktree remove --force {} ) >/dev/null 2>&1 || true

echo
echo "=== $PASS passed, $FAIL failed ==="
[[ $FAIL -eq 0 ]]
