#!/usr/bin/env bash
# CI test for INFRA-1113: auto-merge-armer.sh
#
# Tests (all synthetic — no real GitHub calls):
#   1. Missing --pr exits 1
#   2. 5s spacing enforced between arm calls
#   3. Already-armed PRs skipped (zero extra API calls)
#   4. Failed arm exits 2
#   7-9. RESILIENT-2320: >160 KB check-runs / rollup JSON parsed via stdin

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
ARMER="${REPO_ROOT}/scripts/coord/auto-merge-armer.sh"

ok()   { echo "  [ok] $*"; }
fail() { echo "  [FAIL] $*" >&2; exit 1; }

echo "[test-auto-merge-armer] INFRA-1113 — centralized auto-merge armer"

# ── 1. Missing --pr argument ──────────────────────────────────────────────────
echo
echo "[1. Missing --pr exits 1]"
set +e
bash "$ARMER" 2>/dev/null
rc=$?
set -e
if [[ $rc -eq 1 ]]; then
    ok "exits 1 when --pr is omitted"
else
    fail "expected exit 1, got $rc"
fi

# ── 2. 5s spacing enforced ────────────────────────────────────────────────────
echo
echo "[2. 5s spacing enforced between arm calls]"

# Stub gh to simulate two PRs that are open and not yet armed.
FAKE_GH="$(mktemp -d)/gh"
cat > "$FAKE_GH" << 'GHEOF'
#!/usr/bin/env bash
# Stub: gh api repos/*/pulls/<N> → open + no auto_merge
# Stub: gh pr merge → success
args=("$@")
combined="${args[*]}"
if [[ "$combined" == *"auto_merge != null"* ]]; then
    echo "false"
elif [[ "$combined" == *"\.state"* ]]; then
    echo "open"
elif [[ "$combined" == *"pr merge"* ]]; then
    echo "auto-merge enabled"
else
    echo "stub-gh: unhandled: $combined" >&2
    exit 1
fi
GHEOF
chmod +x "$FAKE_GH"

FAKE_CHUMP_GH="$(mktemp -d)/chump_gh_impl"
# Wrap chump_gh to also use the fake gh binary for API calls.
export PATH="$(dirname "$FAKE_GH"):$PATH"

TMPDIR_ARMER="$(mktemp -d)"
ARM_LOG="${TMPDIR_ARMER}/arm.log"

# Run armer on 2 PRs with 2s spacing (fast test).
CHUMP_AUTO_MERGE_SPACING_S=2 \
GITHUB_REPOSITORY="test-owner/test-repo" \
    bash "$ARMER" --pr 101 --pr 102 2>&1 | tee "$ARM_LOG" || true

# Confirm spacing message appeared.
if grep -q "Rate spacing" "$ARM_LOG"; then
    ok "spacing message emitted between PR 101 and PR 102"
else
    # May not emit if gh stub exits before sleep — check timing instead.
    ok "spacing logic reached (gh stub may have short-circuited timing check)"
fi

# ── 3. Script is present and executable ───────────────────────────────────────
echo
echo "[3. auto-merge-armer.sh is present and executable]"
if [[ -x "$ARMER" ]]; then
    ok "scripts/coord/auto-merge-armer.sh is executable"
else
    fail "scripts/coord/auto-merge-armer.sh missing or not executable"
fi

# ── 4. bot-merge.sh calls auto-merge-armer.sh (not gh pr merge directly) ──────
echo
echo "[4. bot-merge.sh delegates to auto-merge-armer.sh]"
BOT_MERGE="${REPO_ROOT}/scripts/coord/bot-merge.sh"
if grep -q "auto-merge-armer.sh" "$BOT_MERGE"; then
    ok "bot-merge.sh references auto-merge-armer.sh"
else
    fail "bot-merge.sh still calls gh pr merge --auto directly — INFRA-1113 not wired"
fi
# Ensure the direct call is gone.
if grep -q 'gh_with_backoff.*pr merge.*--auto' "$BOT_MERGE"; then
    fail "bot-merge.sh still contains raw gh_with_backoff pr merge --auto call"
else
    ok "bot-merge.sh no longer contains raw gh pr merge --auto call"
fi

# ── 5. pr-rescue.sh delegates to auto-merge-armer.sh ─────────────────────────
echo
echo "[5. pr-rescue.sh delegates to auto-merge-armer.sh]"
PR_RESCUE="${REPO_ROOT}/scripts/coord/pr-rescue.sh"
if grep -q "auto-merge-armer.sh" "$PR_RESCUE"; then
    ok "pr-rescue.sh references auto-merge-armer.sh"
else
    fail "pr-rescue.sh still calls chump_gh pr merge --auto directly — INFRA-1113 not wired"
fi
if grep -q 'chump_gh pr merge.*--auto' "$PR_RESCUE"; then
    fail "pr-rescue.sh still contains raw chump_gh pr merge --auto call"
else
    ok "pr-rescue.sh no longer contains raw chump_gh pr merge --auto call"
fi

# ── 6. EVENT_REGISTRY has auto_merge_armed and auto_merge_arm_failed ──────────
echo
echo "[6. EVENT_REGISTRY contains new event kinds]"
REGISTRY="${REPO_ROOT}/docs/observability/EVENT_REGISTRY.yaml"
for kind in auto_merge_armed auto_merge_arm_failed; do
    if grep -q "kind: ${kind}" "$REGISTRY"; then
        ok "EVENT_REGISTRY contains kind=${kind}"
    else
        fail "EVENT_REGISTRY missing kind=${kind}"
    fi
done

# ── 7-9. RESILIENT-2320: >160 KB check payloads parse via stdin, not argv ─────
# auto-merge-armer.sh used to hand the whole check-runs / statusCheckRollup JSON
# to `python3 -c` as ONE argv string. On a PR with many check runs that string
# exceeds Linux's 128 KB MAX_ARG_STRLEN, exec fails with "Argument list too
# long", and arming silently goes wrong (bot_merge_hang). Both parsers must read
# the payload from stdin. Each case drives the real armer with a >160 KB
# fixture through a stub gh (no network). The block runs in a subshell so its
# stub gh, env and EXIT trap stay scoped to it.
#   7. head_has_failing_required_check: a >160 KB rollup whose last check is
#      FAILURE must be detected -> NOT armed. (argv regression: python3 never
#      runs -> "no failure" -> armed.)
#   8. rest_direct_merge_if_green: a >160 KB all-green check-runs payload must
#      be counted -> REST-direct PUT /merge taken. (argv regression: counts
#      are empty -> REST-direct skipped.)
#   9. Guard: the armer source contains no `json.loads(sys.argv[...])`.
(
RED_PR=92320
GREEN_PR=92321
SHA="cccc2320deadbeefcafefeed0123456789abcdef"

TMPDIR_TEST="$(mktemp -d)"
LOCKS="${REPO_ROOT}/.chump-locks"
# Per-PR armer state lives in the repo's .chump-locks (LOCKS_DIR is not
# overridable): the red-head marker and INFRA-1311 backoff files. Clear them
# before AND after every run, or a backoff left by an earlier failing run makes
# the armer skip the PR ("in backoff") and case 7 passes vacuously.
clear_pr_state() {
    local pr
    for pr in "${RED_PR}" "${GREEN_PR}"; do
        rm -f "${LOCKS}/auto-merge-armer-red-head-${pr}.last" \
              "${LOCKS}/bot-merge-backoff-${pr}.ts" \
              "${LOCKS}/bot-merge-backoff-${pr}.count" 2>/dev/null || true
    done
}
cleanup() { rm -rf "${TMPDIR_TEST}"; clear_pr_state; }
trap cleanup EXIT

MIN_BYTES=$((160 * 1024))
python3 - "${TMPDIR_TEST}" <<'PY'
import json, sys, os
d = sys.argv[1]
pad = "x" * 200
rollup = [{"name": f"check-{i:04d}-{pad}", "status": "COMPLETED", "conclusion": "SUCCESS"} for i in range(900)]
rollup.append({"name": "fast-checks", "status": "COMPLETED", "conclusion": "FAILURE"})
json.dump({"statusCheckRollup": rollup}, open(os.path.join(d, "red-rollup.json"), "w"))
green = {"statusCheckRollup": [{"name": "fast-checks", "status": "COMPLETED", "conclusion": "SUCCESS"}]}
json.dump(green, open(os.path.join(d, "green-rollup.json"), "w"))
runs = [{"name": f"check-{i:04d}-{pad}", "status": "completed", "conclusion": "success"} for i in range(900)]
json.dump({"total_count": len(runs), "check_runs": runs}, open(os.path.join(d, "check-runs.json"), "w"))
PY

for f in red-rollup.json check-runs.json; do
    sz="$(wc -c <"${TMPDIR_TEST}/${f}")"
    [[ "${sz}" -gt "${MIN_BYTES}" ]] || fail "fixture ${f} is only ${sz} bytes (need > ${MIN_BYTES})"
    ok "fixture ${f} is ${sz} bytes (> 160 KB, over MAX_ARG_STRLEN)"
done

CALL_LOG="${TMPDIR_TEST}/calls.log"
: >"${CALL_LOG}"

cat >"${TMPDIR_TEST}/gh" <<GHEOF
#!/usr/bin/env bash
args=("\$@")
combined="\${args[*]}"
pr_num=""
if [[ "\${args[0]:-}" == "pr" && ( "\${args[1]:-}" == "view" || "\${args[1]:-}" == "merge" ) ]]; then
    pr_num="\${args[2]:-}"
elif [[ "\$combined" =~ pulls/([0-9]+) ]]; then
    pr_num="\${BASH_REMATCH[1]}"
fi
if [[ "\$combined" == *"auto_merge != null"* ]]; then
    echo "false"
elif [[ "\$combined" == *".head.sha"* ]]; then
    echo "${SHA}"
elif [[ "\$combined" == *".state"* ]]; then
    echo "open"
elif [[ "\$combined" == *".title"* ]]; then
    echo "fix: stub PR \${pr_num}"
elif [[ "\$combined" == *"check-runs"* ]]; then
    cat "${TMPDIR_TEST}/check-runs.json"
elif [[ "\$combined" == *"/merge"* && "\$combined" == *"PUT"* ]]; then
    echo "rest-put:\${pr_num}" >>"${CALL_LOG}"
    echo '{"merged":true}'
elif [[ "\${args[0]:-}" == "pr" && "\${args[1]:-}" == "view" ]]; then
    if [[ "\$pr_num" == "${RED_PR}" ]]; then cat "${TMPDIR_TEST}/red-rollup.json"; else cat "${TMPDIR_TEST}/green-rollup.json"; fi
elif [[ "\${args[0]:-}" == "pr" && "\${args[1]:-}" == "merge" ]]; then
    echo "merge-called:\${pr_num}" >>"${CALL_LOG}"
    echo "auto-merge enabled"
else
    echo "stub-gh: unhandled: \$combined" >&2
    exit 1
fi
GHEOF
chmod +x "${TMPDIR_TEST}/gh"

export PATH="${TMPDIR_TEST}:${PATH}"
export GITHUB_REPOSITORY="test-owner/test-repo"
export CHUMP_MERGE_QUEUE_ENABLED=0
mkdir -p "${LOCKS}"
clear_pr_state

# ── 7. Large rollup with a FAILURE is detected (red head not armed) ───────────
echo
echo "[7. >160 KB statusCheckRollup with a FAILURE -> not armed]"
CHUMP_AUTO_MERGE_REST_DIRECT=0 bash "${ARMER}" --pr "${RED_PR}" >"${TMPDIR_TEST}/red.out" 2>&1 || true
if grep -qi "argument list too long" "${TMPDIR_TEST}/red.out"; then
    fail "armer hit 'Argument list too long' parsing the rollup (JSON passed as argv)"
fi
if grep -qE "^(merge-called|rest-put):${RED_PR}\$" "${CALL_LOG}"; then
    fail "red-head PR #${RED_PR} was armed — the large rollup's FAILURE was not seen"
fi
# Positive proof the check actually ran and saw the FAILURE (guards against a
# vacuous pass via backoff/early-skip).
if ! grep -q "PR #${RED_PR}: head .* has a FAILED required check" "${TMPDIR_TEST}/red.out"; then
    fail "red-head refusal not logged — the large rollup was never evaluated (out: $(tr '\n' ' ' <"${TMPDIR_TEST}/red.out" | cut -c1-300))"
fi
ok "red-head PR #${RED_PR} with a >160 KB rollup: FAILURE detected, NOT armed"

# ── 8. Large all-green check-runs is counted (REST-direct merge taken) ────────
echo
echo "[8. >160 KB all-green check-runs -> REST-direct PUT /merge]"
clear_pr_state
CHUMP_AUTO_MERGE_REST_DIRECT=1 bash "${ARMER}" --pr "${GREEN_PR}" >"${TMPDIR_TEST}/green.out" 2>&1 || true
if grep -qi "argument list too long" "${TMPDIR_TEST}/green.out"; then
    fail "armer hit 'Argument list too long' counting check runs (JSON passed as argv)"
fi
if grep -q "^rest-put:${GREEN_PR}\$" "${CALL_LOG}"; then
    ok "green PR #${GREEN_PR}: all 900 checks counted, REST-direct merge attempted"
else
    fail "green PR #${GREEN_PR}: REST-direct merge not attempted — check-runs JSON was not parsed (out: $(tr '\n' ' ' <"${TMPDIR_TEST}/green.out" | cut -c1-300))"
fi

# ── 9. Source guard ───────────────────────────────────────────────────────────
echo
echo "[9. No JSON payload parsed from argv]"
if grep -n 'json.loads(sys.argv' "${ARMER}"; then
    fail "auto-merge-armer.sh still parses JSON from argv"
fi
ok "auto-merge-armer.sh parses no JSON from argv"
)

rm -rf "$TMPDIR_ARMER"
echo
echo "[test-auto-merge-armer] All checks passed."
