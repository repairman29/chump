#!/usr/bin/env bash
# INFRA-1911: smoke test for scripts/dev/audit-stale-closed-pr-refs.sh
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/gaps" "$T/locks"
mk() { printf -- '- id: %s\n  domain: INFRA\n  status: %s\n  closed_pr: %s\n' "$1" "$2" "$3" >"$T/gaps/$1.yaml"; }
mk TEST-1 open 100   # merged
mk TEST-2 open 200   # closed, not merged
mk TEST-3 done 200   # not open: ignored
cat >"$T/gh" <<'GH'
#!/usr/bin/env bash
case "$3" in
  100) printf 'MERGED\t2026-05-01T00:00:00Z\n' ;;
  200) printf 'CLOSED\t\n' ;;
esac
GH
chmod +x "$T/gh"
export CHUMP_GAPS_DIR="$T/gaps" CHUMP_LOCK_DIR="$T/locks" CHUMP_AUDIT_GH="$T/gh"
bash "$ROOT/scripts/dev/audit-stale-closed-pr-refs.sh" >/dev/null
n="$(grep -c '"kind":"stale_closed_pr_ref"' "$T/locks/ambient.jsonl")"
[[ "$n" == 1 ]] || { echo "FAIL: expected 1 event, got $n"; exit 1; }
grep -q '"gap_id":"TEST-2"' "$T/locks/ambient.jsonl" || { echo "FAIL: wrong gap"; exit 1; }
: >"$T/locks/ambient.jsonl"
CHUMP_AUDIT_STALE_CLOSED_PR=0 bash "$ROOT/scripts/dev/audit-stale-closed-pr-refs.sh" >/dev/null 2>&1
grep -q stale_closed_pr_audit_disabled "$T/locks/ambient.jsonl" || { echo "FAIL: no disabled event"; exit 1; }
! grep -q stale_closed_pr_ref\" "$T/locks/ambient.jsonl" || { echo "FAIL: ran while disabled"; exit 1; }
echo "PASS"
