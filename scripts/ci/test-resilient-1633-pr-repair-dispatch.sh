#!/usr/bin/env bash
# scripts/ci/test-resilient-1633-pr-repair-dispatch.sh — RESILIENT-1633
#
# No organ repaired an armed PR that was red on a deterministic CI gate; an
# architect hand-dispatched Mac Opus repair lanes instead. This proves the
# pr-shepherd-daemon.sh gate-fail lane now dispatches `chump dispatch <GAP>
# --repair` itself (AC1), never for flake/CANCELLED/known-quarantined checks
# (AC2), never for a pr-cut or HELD PR and never more than one in flight per
# node (AC3), and never with --auto-merge so the reviewer/arm-policy gate is
# untouched (AC4).
#
# Part A exercises scripts/coord/lib/pr-gate-fail-lane.py directly (pure
# classification, no gh/chump needed). Part B exercises the daemon's
# _gate_fail_lane function with gh/chump stubbed on PATH.

set -uo pipefail
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PASS=0; FAIL=0
ok()  { printf '  ok   %s\n' "$*"; PASS=$((PASS+1)); }
bad() { printf '  FAIL %s\n' "$*" >&2; FAIL=$((FAIL+1)); }

command -v python3 >/dev/null || { echo "SKIP: python3 missing"; exit 0; }
command -v sqlite3 >/dev/null || { echo "SKIP: sqlite3 missing"; exit 0; }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

NOW=72000000
LANE="$REPO_ROOT/scripts/coord/lib/pr-gate-fail-lane.py"

run_lane() { # <prs_json> <state_json> [extra_env...]
    local prs="$1" state_in="$2"; shift 2
    local state_file="$TMP/state.json"
    printf '%s' "$state_in" > "$state_file"
    env "$@" CHUMP_GATE_FAIL_NOW="$NOW" CHUMP_GATE_FAIL_HOURS=2 \
        python3 "$LANE" "$state_file" <<<"$prs"
}

echo "== Part A: pr-gate-fail-lane.py classification =="

# AC1: armed + deterministic -> repair_dispatch
PRS='[{"number":101,"title":"RESILIENT-1 fix","headRefOid":"'"$(printf 'a%.0s' $(seq 40))"'","autoMergeRequest":{"enabledAt":"x"},"statusCheckRollup":[{"name":"verified","conclusion":"FAILURE"}]}]'
STATE='{"101:'"$(printf 'a%.0s' $(seq 40))"'":{"first_seen":'"$((NOW - 10000))"'}}'
OUT="$(run_lane "$PRS" "$STATE")"
if printf '%s' "$OUT" | grep -q '"action": "repair_dispatch"'; then
    ok "armed + deterministic verified-failure -> repair_dispatch"
else
    bad "armed + deterministic verified-failure did not emit repair_dispatch: $OUT"
fi

# Not armed -> route_fix (unchanged legacy behavior, not this organ's job)
PRS2='[{"number":102,"title":"RESILIENT-2 fix","headRefOid":"'"$(printf 'b%.0s' $(seq 40))"'","autoMergeRequest":null,"statusCheckRollup":[{"name":"verified","conclusion":"FAILURE"}]}]'
STATE2='{"102:'"$(printf 'b%.0s' $(seq 40))"'":{"first_seen":'"$((NOW - 10000))"'}}'
OUT2="$(run_lane "$PRS2" "$STATE2")"
if printf '%s' "$OUT2" | grep -q '"action": "route_fix"'; then
    ok "non-armed deterministic verified-failure stays route_fix"
else
    bad "non-armed deterministic verified-failure did not stay route_fix: $OUT2"
fi

# AC2: CANCELLED -> flake, never repair_dispatch even when armed
PRS3='[{"number":103,"title":"RESILIENT-3 fix","headRefOid":"'"$(printf 'c%.0s' $(seq 40))"'","autoMergeRequest":{"enabledAt":"x"},"statusCheckRollup":[{"name":"verified","conclusion":"CANCELLED"}]}]'
STATE3='{"103:'"$(printf 'c%.0s' $(seq 40))"'":{"first_seen":'"$((NOW - 10000))"'}}'
OUT3="$(run_lane "$PRS3" "$STATE3")"
if printf '%s' "$OUT3" | grep -q '"action": "rerun"' && ! printf '%s' "$OUT3" | grep -q repair_dispatch; then
    ok "CANCELLED verified check classified flake, never repair_dispatch"
else
    bad "CANCELLED verified check did not classify as flake: $OUT3"
fi

# AC2: known-quarantined check name -> flake even though conclusion=FAILURE
PRS4='[{"number":104,"title":"RESILIENT-4 fix","headRefOid":"'"$(printf 'd%.0s' $(seq 40))"'","autoMergeRequest":{"enabledAt":"x"},"statusCheckRollup":[{"name":"verified","conclusion":"FAILURE"}]}]'
STATE4='{"104:'"$(printf 'd%.0s' $(seq 40))"'":{"first_seen":'"$((NOW - 10000))"'}}'
OUT4="$(run_lane "$PRS4" "$STATE4" CHUMP_GATE_FAIL_KNOWN_FLAKES=verified)"
if printf '%s' "$OUT4" | grep -q '"action": "rerun"' && ! printf '%s' "$OUT4" | grep -q repair_dispatch; then
    ok "known-quarantined check name (KNOWN_FLAKES) classified flake, never repair_dispatch"
else
    bad "known-quarantined check name did not classify as flake: $OUT4"
fi

echo "== Part B: pr-shepherd-daemon.sh _gate_fail_lane guards =="

STUB="$TMP/bin"; mkdir -p "$STUB"
CALLS="$TMP/chump-calls.log"; : > "$CALLS"
AMBIENT="$TMP/ambient.jsonl"; : > "$AMBIENT"

cat > "$STUB/chump" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$CALLS"
exit 0
EOF
chmod +x "$STUB/chump"

cat > "$STUB/gh" <<'EOF'
#!/usr/bin/env bash
case "$1 $2" in
  "pr view")
    # arm-policy / pr-cut-guard reads. No labels/body/comments -> allowed, not cut.
    echo '{"labels":[],"body":"","comments":[]}'
    exit 0
    ;;
esac
echo '[]'
exit 0
EOF
chmod +x "$STUB/gh"

export PATH="$STUB:$PATH"
export CHUMP_BIN="$STUB/chump"
export CHUMP_AMBIENT_PATH="$AMBIENT" CHUMP_AMBIENT_LOG="$AMBIENT"
export CHUMP_CACHE_DB="$TMP/no-such-cache.db"
export CHUMP_FLAKE_DB="$TMP/flake.db"
export CHUMP_GATE_FAIL_STATE_FILE="$TMP/gate-fail-state.json"
export CHUMP_REPAIR_INFLIGHT_FILE="$TMP/repair-inflight.pid"
export CHUMP_REPAIR_DISPATCH_LOG="$TMP/repair-dispatch.log"
export CHUMP_KNOWN_FLAKES_FILE="$TMP/no-such-known-flakes.yaml"
export CHUMP_PR_SHEPHERD_DRY_RUN=""

call_gate_fail_lane() { # <prs_json>
    bash -c '
        set -uo pipefail
        source "$1" query-flakes >/dev/null 2>&1
        _gate_fail_lane "$2"
    ' -- "$REPO_ROOT/scripts/coord/pr-shepherd-daemon.sh" "$1"
}

wait_for_dispatch() { # bounded wait for the backgrounded chump dispatch to land in CALLS
    local n=0
    while [[ $n -lt 50 ]]; do
        [[ -s "$CALLS" ]] && return 0
        sleep 0.1
        n=$((n+1))
    done
    return 1
}

# AC1 + AC4: armed deterministic PR -> exactly one chump dispatch --repair,
# no --auto-merge anywhere in the invocation.
HEAD_201="$(printf 'e%.0s' $(seq 40))"
PRS201='[{"number":201,"title":"RESILIENT-201 fix","headRefOid":"'"$HEAD_201"'","autoMergeRequest":{"enabledAt":"x"},"statusCheckRollup":[{"name":"verified","conclusion":"FAILURE"}]}]'
printf '{"201:%s":{"first_seen":%s}}' "$HEAD_201" "$((NOW - 10000))" > "$TMP/gate-fail-state.json"
CHUMP_GATE_FAIL_NOW="$NOW" call_gate_fail_lane "$PRS201"
wait_for_dispatch || true
if grep -qF "dispatch RESILIENT-201" "$CALLS" 2>/dev/null && grep -qF -- "--repair" "$CALLS" && ! grep -qF -- "--auto-merge" "$CALLS"; then
    ok "armed deterministic PR got exactly one chump dispatch --repair (no --auto-merge)"
else
    bad "expected one chump dispatch --repair call, got: $(cat "$CALLS" 2>/dev/null)"
fi
if grep -qF '"kind":"pr_repair_dispatched"' "$AMBIENT" && grep -qF '"pr":201' "$AMBIENT"; then
    ok "emitted kind=pr_repair_dispatched for PR #201"
else
    bad "did not emit kind=pr_repair_dispatched for PR #201: $(cat "$AMBIENT")"
fi

# AC3: pr-cut PR never gets a repair dispatch, even if armed+deterministic.
: > "$CALLS"; : > "$AMBIENT"; rm -f "$TMP/repair-inflight.pid"
HEAD_202="$(printf 'f%.0s' $(seq 40))"
PRS202='[{"number":202,"title":"RESILIENT-202 fix","headRefOid":"'"$HEAD_202"'","autoMergeRequest":{"enabledAt":"x"},"statusCheckRollup":[{"name":"verified","conclusion":"FAILURE"}]}]'
printf '{"202:%s":{"first_seen":%s}}' "$HEAD_202" "$((NOW - 10000))" > "$TMP/gate-fail-state.json"
printf '{"ts":"2026-01-01T00:00:00Z","kind":"pr_cut","pr":202,"branch":"chump/x","gap":"RESILIENT-202","reason":"cut"}\n' >> "$AMBIENT"
CHUMP_GATE_FAIL_NOW="$NOW" call_gate_fail_lane "$PRS202"
sleep 0.3
if [[ ! -s "$CALLS" ]]; then
    ok "pr-cut PR never dispatched a repair"
else
    bad "pr-cut PR dispatched a repair: $(cat "$CALLS")"
fi
if grep -qF '"kind":"pr_cut_honored"' "$AMBIENT" && grep -qF '"pr":202' "$AMBIENT"; then
    ok "pr-cut skip emitted kind=pr_cut_honored for PR #202"
else
    bad "pr-cut skip did not emit kind=pr_cut_honored: $(cat "$AMBIENT")"
fi

# AC3: HELD PR (no-auto-merge label) never gets a repair dispatch.
cat > "$STUB/gh" <<'EOF'
#!/usr/bin/env bash
case "$1 $2" in
  "pr view")
    echo '{"labels":[{"name":"no-auto-merge"}],"body":"","comments":[]}'
    exit 0
    ;;
esac
echo '[]'
exit 0
EOF
chmod +x "$STUB/gh"
: > "$CALLS"; : > "$AMBIENT"; rm -f "$TMP/repair-inflight.pid"
HEAD_203="$(printf '1%.0s' $(seq 40))"
PRS203='[{"number":203,"title":"RESILIENT-203 fix","headRefOid":"'"$HEAD_203"'","autoMergeRequest":{"enabledAt":"x"},"statusCheckRollup":[{"name":"verified","conclusion":"FAILURE"}]}]'
printf '{"203:%s":{"first_seen":%s}}' "$HEAD_203" "$((NOW - 10000))" > "$TMP/gate-fail-state.json"
CHUMP_GATE_FAIL_NOW="$NOW" call_gate_fail_lane "$PRS203"
sleep 0.3
if [[ ! -s "$CALLS" ]]; then
    ok "HELD PR (no-auto-merge label) never dispatched a repair"
else
    bad "HELD PR dispatched a repair: $(cat "$CALLS")"
fi

# Reset gh stub back to the "allowed" shape for the in-flight test.
cat > "$STUB/gh" <<'EOF'
#!/usr/bin/env bash
case "$1 $2" in
  "pr view")
    echo '{"labels":[],"body":"","comments":[]}'
    exit 0
    ;;
esac
echo '[]'
exit 0
EOF
chmod +x "$STUB/gh"

# AC3: at most one repair in flight per node — a live PID in the inflight
# file blocks a second armed+deterministic PR in the same tick.
: > "$CALLS"; : > "$AMBIENT"
sleep 5 &
LIVE_PID=$!
echo "$LIVE_PID" > "$TMP/repair-inflight.pid"
HEAD_204="$(printf '2%.0s' $(seq 40))"
PRS204='[{"number":204,"title":"RESILIENT-204 fix","headRefOid":"'"$HEAD_204"'","autoMergeRequest":{"enabledAt":"x"},"statusCheckRollup":[{"name":"verified","conclusion":"FAILURE"}]}]'
printf '{"204:%s":{"first_seen":%s}}' "$HEAD_204" "$((NOW - 10000))" > "$TMP/gate-fail-state.json"
CHUMP_GATE_FAIL_NOW="$NOW" call_gate_fail_lane "$PRS204"
sleep 0.3
kill "$LIVE_PID" 2>/dev/null || true
if [[ ! -s "$CALLS" ]]; then
    ok "second armed PR skipped while a repair is already in flight on this node"
else
    bad "second armed PR dispatched while one was already in flight: $(cat "$CALLS")"
fi

echo
echo "RESILIENT-1633: $PASS passed, $FAIL failed"
[[ "$FAIL" -eq 0 ]]
