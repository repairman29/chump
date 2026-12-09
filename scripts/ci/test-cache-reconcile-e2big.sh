#!/usr/bin/env bash
# RESILIENT-2321: github-cache-reconcile.sh must not hit E2BIG when the open-PR
# payload exceeds MAX_ARG_STRLEN (128 KiB). Payload must flow via temp file, not argv.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin"
cat > "$T/bin/gh" <<'GH'
#!/usr/bin/env bash
if [[ "$1" == "repo" ]]; then echo "o/r"; exit 0; fi
if [[ "$1" == "api" && "$2" == repos/o/r/pulls\?* ]]; then
  python3 -c '
import json
print(json.dumps([{"number":i,"title":"t"*2000,"mergeable_state":"clean","draft":False,
 "head":{"sha":"s%d"%i,"ref":"b%d"%i},"base":{"ref":"main","sha":"m"},"user":{"login":"u"},
 "updated_at":"2026-01-01T00:00:00Z"} for i in range(1,101)]))'
  exit 0
fi
exit 1
GH
chmod +x "$T/bin/gh"
out="$(PATH="$T/bin:$PATH" CHUMP_CACHE_DB="$T/c.db" CHUMP_AMBIENT_LOG="$T/a.jsonl" \
  CHUMP_CACHE_RECONCILE_MAX_FETCH=0 bash "$ROOT/scripts/ops/github-cache-reconcile.sh" 2>&1)" || { echo "FAIL: $out"; exit 1; }
echo "$out" | grep -q "open_prs=100" || { echo "FAIL: payload not processed: $out"; exit 1; }
grep -q 'Argument list too long' <<<"$out" && { echo "FAIL: E2BIG"; exit 1; }
n="$(sqlite3 "$T/c.db" 'select count(*) from pr_state' 2>/dev/null || python3 -c "import sqlite3;print(sqlite3.connect('$T/c.db').execute('select count(*) from pr_state').fetchone()[0])")"
[[ "$n" == 100 ]] || { echo "FAIL: pr_state rows=$n"; exit 1; }
echo "PASS"
