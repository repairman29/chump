#!/usr/bin/env bash
# oracle-cost.sh — EFFECTIVE-1950: daily Oracle Cloud (OCI) cost poll for the cockpit tile.
#
# Writes .chump/oracle-cost.json:
#   {collected_at,currency,days:[{date,cost}],total_7d,mtd,source,status}
# status: ok | unreachable (API failure) | no-credential (no oci CLI / tenancy).
# Always-Free is $0 only inside the free shapes; any non-zero is the signal.
#
# Env: OCI_BIN (default oci), CHUMP_OCI_AUTH (default instance_principal),
#      CHUMP_OCI_TENANCY_ID or ~/.chump/oci-tenancy-id (never printed/logged),
#      CHUMP_ORACLE_COST_OUT, CHUMP_AMBIENT_LOG, CHUMP_ORACLE_COST_NOW (test: YYYY-MM-DD).
# Glue over oci+jq, no canonical state: Rust-First-Bypass trailer on the adding commit.
set -u
ROOT="${CHUMP_REPO_ROOT:-$(cd "$(dirname "$0")/../.." && pwd)}"
OUT="${CHUMP_ORACLE_COST_OUT:-$ROOT/.chump/oracle-cost.json}"
AMBIENT="${CHUMP_AMBIENT_LOG:-$ROOT/.chump-locks/ambient.jsonl}"
OCI="${OCI_BIN:-oci}"
AUTH="${CHUMP_OCI_AUTH:-instance_principal}"
TODAY="${CHUMP_ORACLE_COST_NOW:-$(date -u +%F)}"
NOW="$(date -u +%FT%TZ)"
mkdir -p "$(dirname "$OUT")"

write_status() { # status
  jq -n --arg t "$NOW" --arg s "$1" \
    '{collected_at:$t,currency:"USD",days:[],total_7d:null,mtd:null,source:"oci-usage-api",status:$s}' >"$OUT.tmp" && mv "$OUT.tmp" "$OUT"
}

TENANCY="${CHUMP_OCI_TENANCY_ID:-}"
[ -z "$TENANCY" ] && [ -r "$HOME/.chump/oci-tenancy-id" ] && TENANCY="$(tr -d '[:space:]' <"$HOME/.chump/oci-tenancy-id")"
if ! command -v "$OCI" >/dev/null 2>&1 || [ -z "$TENANCY" ]; then
  echo "oracle-cost: no credential on this node (oci CLI or tenancy id missing); wrote status:no-credential"
  write_status no-credential
  exit 0
fi

query() { # start end -> usage-api JSON on stdout
  "$OCI" --auth "$AUTH" usage-api usage-summary request-summarized-usages \
    --tenant-id "$TENANCY" --granularity DAILY --query-type COST \
    --time-usage-started "$1" --time-usage-ended "$2"
}
START7="$(date -u -d "$TODAY -7 days" +%F)T00:00:00Z"
END="$(date -u -d "$TODAY +1 day" +%F)T00:00:00Z"
MSTART="${TODAY%-*}-01T00:00:00Z"

R7="$(query "$START7" "$END" 2>/dev/null)" && RM="$(query "$MSTART" "$END" 2>/dev/null)" \
  && echo "$R7" | jq -e '.data.items' >/dev/null 2>&1 && echo "$RM" | jq -e '.data.items' >/dev/null 2>&1 || {
  echo "oracle-cost: usage-api unreachable; wrote status:unreachable"
  write_status unreachable
  exit 0
}

jq -n --arg t "$NOW" --argjson d "$R7" --argjson m "$RM" '
  def amt: (."computed-amount" // 0);
  ($d.data.items | group_by(."time-usage-started"[0:10])
    | map({date: .[0]."time-usage-started"[0:10], cost: (map(amt) | add)})) as $days
  | {collected_at:$t,
     currency: ($d.data.items[0].currency // "USD"),
     days: $days,
     total_7d: ($days | map(.cost) | add // 0),
     mtd: ($m.data.items | map(amt) | add // 0),
     source: "oci-usage-api", status: "ok"}' >"$OUT.tmp" && mv "$OUT.tmp" "$OUT"

TOTAL="$(jq -r '[.total_7d,.mtd]|max' "$OUT")"
echo "oracle-cost: ok total_7d=$(jq -r .total_7d "$OUT") mtd=$(jq -r .mtd "$OUT")"
if awk -v c="$TOTAL" 'BEGIN{exit !(c>0)}'; then
  MARK="$(dirname "$OUT")/.oracle-cost-alerted-$TODAY"
  if [ ! -e "$MARK" ]; then
    : >"$MARK"
    mkdir -p "$(dirname "$AMBIENT")"
    jq -nc --arg t "$NOW" --argjson o "$(cat "$OUT")" \
      '{ts:$t,kind:"oracle_cost_nonzero",total_7d:$o.total_7d,mtd:$o.mtd,currency:$o.currency}' >>"$AMBIENT"
  fi
fi
exit 0
