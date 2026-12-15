#!/usr/bin/env bash
# EFFECTIVE-374: one-command weekly portfolio "mop and bucket" sweep.
# Composes existing organs (does NOT build a second sweeper):
#   posse scan-portfolio.mjs (crawl + file to holler)  -> fluff-audit (almanac audit, if present)
#   -> holler-to-chump bridge (MOP_BRIDGE_CMD) -> per-repo findings ledger.
# Owned-only: targets are intersected with scripts/ops/mop-and-bucket-allowlist.txt;
# MOP_ONLY=<project> not on the allowlist exits 3 before touching anything.
# Usage: scripts/ops/mop-and-bucket-sweep.sh [--dry-run] [--min-stars N]
# Env: POSSE_DIR (default ~/Projects/posse), MOP_ALLOWLIST, MOP_LEDGER, MOP_BRIDGE_CMD, MOP_ONLY
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
POSSE_DIR="${POSSE_DIR:-$HOME/Projects/posse}"
ALLOW="${MOP_ALLOWLIST:-$ROOT/scripts/ops/mop-and-bucket-allowlist.txt}"
LEDGER="${MOP_LEDGER:-$ROOT/.chump/mop-bucket-counts.jsonl}"
MIN_STARS=4; DRY=0
while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run) DRY=1 ;;
    --min-stars) MIN_STARS="$2"; shift ;;
    *) echo "unknown arg: $1" >&2; exit 2 ;;
  esac; shift
done
[ -f "$ALLOW" ] || { echo "allowlist missing: $ALLOW" >&2; exit 2; }

# Allowed projects at/above the leverage tier, highest tier first.
mapfile -t ALLOWED < <(grep -vE '^\s*(#|$)' "$ALLOW" | awk -v m="$MIN_STARS" '$2>=m{print $2" "$1}' | sort -rn | awk '{print $2}')
if [ -n "${MOP_ONLY:-}" ]; then
  printf '%s\n' "${ALLOWED[@]}" | grep -qxF "$MOP_ONLY" || { echo "REFUSED: $MOP_ONLY not on allowlist" >&2; exit 3; }
  ALLOWED=("$MOP_ONLY")
fi
[ "${#ALLOWED[@]}" -gt 0 ] || { echo "no allowlisted projects at >=${MIN_STARS} stars" >&2; exit 2; }

TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
OUT="$TMP/scan.out"
if [ -f "$POSSE_DIR/scan-portfolio.mjs" ] && [ -f "$POSSE_DIR/targets.json" ]; then
  ALLOWED_JSON="$(printf '%s\n' "${ALLOWED[@]}" | python3 -c 'import json,sys;print(json.dumps([l.strip() for l in sys.stdin if l.strip()]))')"
  python3 - "$POSSE_DIR/targets.json" "$TMP/targets.json" "$ALLOWED_JSON" <<'PY'
import json,sys
t=json.load(open(sys.argv[1])); a=set(json.loads(sys.argv[3]))
json.dump([x for x in t if x["project"] in a],open(sys.argv[2],"w"))
PY
  EXTRA=(); [ "$DRY" = 1 ] && EXTRA=(--dry-run)
  (cd "$POSSE_DIR" && node scan-portfolio.mjs --targets "$TMP/targets.json" "${EXTRA[@]}") >"$OUT" 2>&1 || echo "WARN: scan-portfolio exited non-zero" >&2
else
  echo "WARN: posse not found at $POSSE_DIR; scan step skipped" >&2; : >"$OUT"
fi

# Fluff-audit leg (CREDIBLE-209): runs only once `almanac audit` exists.
if command -v almanac-shared >/dev/null 2>&1 && almanac-shared audit --help >/dev/null 2>&1; then
  echo "fluff-audit: available (per-repo run delegated to MOP_BRIDGE_CMD pipeline)"
else
  echo "fluff-audit: skipped (almanac audit not available; CREDIBLE-209)"
fi

# Per-repo findings counts -> ledger (trend measurable per repo).
mkdir -p "$(dirname "$LEDGER")"
TS="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
awk -v ts="$TS" '
  /^--- .* \(http/ { p=$2; next }
  p && /elements checked/ {
    d=0;a=0;c=0;h=0
    if (match($0,/, [0-9]+ dead,/)) d=substr($0,RSTART+2)+0
    if (match($0,/, [0-9]+ dead asset/)) a=substr($0,RSTART+2)+0
    if (match($0,/, [0-9]+ console/)) c=substr($0,RSTART+2)+0
    if (match($0,/, [0-9]+ hero/)) h=substr($0,RSTART+2)+0
    printf "{\"ts\":\"%s\",\"kind\":\"mop_bucket_count\",\"project\":\"%s\",\"dead_links\":%d,\"dead_assets\":%d,\"console_errors\":%d,\"hero_misses\":%d,\"total\":%d}\n", ts,p,d,a,c,h,d+a+c+h
    p=""
  }' "$OUT" | tee -a "$LEDGER"

# Bridge leg: drain holler findings into gaps (external_repo tags).
if [ "$DRY" = 1 ]; then echo "bridge: skipped (--dry-run)"
elif [ -n "${MOP_BRIDGE_CMD:-}" ]; then bash -c "$MOP_BRIDGE_CMD" || echo "WARN: bridge exited non-zero" >&2
else echo "bridge: skipped (set MOP_BRIDGE_CMD to the holler-to-chump bridge --apply command)"; fi
exit 0
