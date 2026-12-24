#!/usr/bin/env bash
# FLEET-040 — fleet worker must skip a gap whose docs/gaps/<ID>.yaml on
# origin/main is status:done, even when local state.db still says open.
#
# Strategy: static check on worker.sh — the FLEET-040 block must
# (a) be present, (b) git fetch origin main, (c) parse status from the
# YAML on origin/main, (d) `continue` when status==done. Behavioral
# end-to-end (running the fleet) is too heavy for CI; the static pin
# is what we can guarantee here.

set -euo pipefail
PASS=0; FAIL=0
pass() { echo "[PASS] $1"; PASS=$((PASS+1)); }
fail() { echo "[FAIL] $1"; FAIL=$((FAIL+1)); }

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
W="$REPO_ROOT/scripts/dispatch/worker.sh"

[[ -f "$W" ]] || { fail "worker.sh missing"; exit 1; }
pass "worker.sh present"

# 1. FLEET-040 block exists.
grep -q 'FLEET-040: also check origin/main for status:done' "$W" \
    && pass "FLEET-040 block present" \
    || fail "FLEET-040 block missing"

# 2. Fetches origin main.
grep -q 'git fetch origin main --quiet' "$W" \
    && pass "fetches origin main before checking" \
    || fail "missing git fetch origin main"

# 3. Reads YAML from origin/main via git show.
grep -q 'git show "origin/main:docs/gaps/' "$W" \
    && pass "reads docs/gaps/<ID>.yaml from origin/main" \
    || fail "missing git show origin/main:docs/gaps/..."

# 4. Continues (rotates) when status==done.
awk '/FLEET-040: also check/,/continue/' "$W" | grep -q 'continue' \
    && pass "rotates to next candidate when shipped" \
    || fail "missing continue when status==done"

# 5. Behavioral check: simulate the awk parsing on a sample done YAML.
sample=$(cat <<'YAML'
- id: TEST-1
  domain: TEST
  title: a thing
  status: done
  closed_pr: 999
YAML
)
parsed=$(echo "$sample" | awk '/^[[:space:]]*status:[[:space:]]*/{print $2; exit}')
if [[ "$parsed" == "done" ]]; then
    pass "awk parser correctly extracts status: done"
else
    fail "awk parser got '$parsed', expected 'done'"
fi

# 6. Behavioral: open-status YAML must NOT match.
sample_open=$(cat <<'YAML'
- id: TEST-2
  status: open
YAML
)
parsed=$(echo "$sample_open" | awk '/^[[:space:]]*status:[[:space:]]*/{print $2; exit}')
if [[ "$parsed" == "open" ]]; then
    pass "awk parser correctly distinguishes open vs done"
else
    fail "awk parser got '$parsed' for open YAML"
fi

# 7. wo-48998: CHUMP_WORKER_GAPS_YAML_POLL=0 retires the gaps.yaml poll.
# Extract the real probe block from worker.sh and run it against a throwaway
# repo whose origin/main has docs/gaps/TEST-3.yaml status:done.
probe=$(awk '/^    _origin_status=""$/{f=1} f{print} f&&/^    fi$/{exit}' "$W")
if [[ -z "$probe" ]] || ! grep -q 'CHUMP_WORKER_GAPS_YAML_POLL' <<<"$probe"; then
    fail "gaps.yaml poll kill-switch block missing from worker.sh"
else
    TMP="$(mktemp -d)"
    trap 'rm -rf "$TMP"' EXIT
    git init -q --bare "$TMP/origin.git"
    git init -q -b main "$TMP/seed"
    mkdir -p "$TMP/seed/docs/gaps"
    printf -- '- id: TEST-3\n  status: done\n' > "$TMP/seed/docs/gaps/TEST-3.yaml"
    git -C "$TMP/seed" add -A
    git -C "$TMP/seed" -c core.hooksPath=/dev/null -c user.name=t -c user.email=t@t \
        commit -qm seed
    git -C "$TMP/seed" -c core.hooksPath=/dev/null push -q "$TMP/origin.git" main
    git clone -q "$TMP/origin.git" "$TMP/repo"
    run_probe() {
        REPO_ROOT="$TMP/repo" GAP_ID=TEST-3 CHUMP_WORKER_GAPS_YAML_POLL="$1" \
            bash -c "$probe"$'\necho "$_origin_status"'
    }
    [[ "$(run_probe 1)" == "done" ]] \
        && pass "poll on (default): reads status:done from origin/main yaml" \
        || fail "poll on: expected 'done', got '$(run_probe 1)'"
    [[ -z "$(run_probe 0)" ]] \
        && pass "CHUMP_WORKER_GAPS_YAML_POLL=0: gaps.yaml not polled" \
        || fail "CHUMP_WORKER_GAPS_YAML_POLL=0 still read yaml"
fi

echo ""
echo "Passed: $PASS  Failed: $FAIL"
[ "$FAIL" -eq 0 ]
