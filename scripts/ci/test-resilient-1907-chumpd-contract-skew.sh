#!/usr/bin/env bash
# test-resilient-1907-chumpd-contract-skew.sh — RESILIENT-1907
#
# worker.sh must refuse to exec a chumpd binary whose `--contract` output is
# older than its own required minimum (or missing entirely) — AC1. A fake
# "old" chumpd shim never answers --contract and, if wrongly exec'd with
# `worker`, writes a marker file; this asserts that marker is never written,
# the refusal happens within 2s, exit is non-zero, and
# kind=chumpd_contract_skew lands in ambient.jsonl.
set -uo pipefail

PASS=0; FAIL=0
ok()   { echo "  PASS: $1"; PASS=$((PASS+1)); }
fail() { echo "  FAIL: $1"; FAIL=$((FAIL+1)); }

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
WORKER_SH="$REPO_ROOT/scripts/dispatch/worker.sh"

echo "=== RESILIENT-1907 chumpd contract-skew guard ==="

FIX="$(mktemp -d)"
trap 'rm -rf "$FIX"' EXIT
mkdir -p "$FIX/repo/.chump-locks"
AMBIENT="$FIX/repo/.chump-locks/ambient.jsonl"
MARKER="$FIX/wrongly_spawned"

# Fake pre-contract chumpd: --contract prints nothing (old binary, doesn't
# know the flag); `worker` (wrongly exec'd) would touch the marker so a
# regression is detectable.
SHIM="$FIX/chumpd"
cat > "$SHIM" <<SHIMEOF
#!/usr/bin/env bash
case "\${1:-}" in
    --contract) exit 0 ;;
    worker) touch "$MARKER"; exit 0 ;;
    *) exit 0 ;;
esac
SHIMEOF
chmod +x "$SHIM"

start_s="$(date +%s)"
# Explicitly force 0: this test may itself run inside a `chumpd worker` tick
# body, which inherits CHUMP_WORKER_SINGLE_TICK=1 from its own supervisor —
# without this override the test would silently skip the exec-decision path
# entirely (tick bodies never re-resolve/re-exec chumpd).
REPO_ROOT="$FIX/repo" CHUMP_REPO="$FIX/repo" AGENT_ID=9 \
    CHUMPD_BIN="$SHIM" CHUMP_WORKER_SINGLE_TICK=0 \
    bash "$WORKER_SH" --dry-run >"$FIX/run.log" 2>&1
rc=$?
end_s="$(date +%s)"
elapsed=$(( end_s - start_s ))

if [[ "$rc" -ne 0 ]]; then ok "worker.sh exited non-zero (rc=$rc)"; else fail "worker.sh exited 0, expected non-zero"; fi

if [[ "$elapsed" -le 2 ]]; then ok "refused within 2s (${elapsed}s)"; else fail "took ${elapsed}s, expected <=2s"; fi

if [[ ! -e "$MARKER" ]]; then
    ok "never exec'd the shim as 'worker' (marker absent)"
else
    fail "shim was exec'd as 'worker' — contract-skew guard did not stop the exec"
fi

if grep -q '"kind":"chumpd_contract_skew"' "$AMBIENT" 2>/dev/null; then
    ok "emitted kind=chumpd_contract_skew"
else
    fail "ambient missing kind=chumpd_contract_skew; log follows:"
    cat "$FIX/run.log" 2>/dev/null || true
fi

echo
echo "=== Results: $PASS passed, $FAIL failed ==="
[[ "$FAIL" -eq 0 ]]
