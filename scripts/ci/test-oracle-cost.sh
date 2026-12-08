#!/usr/bin/env bash
# EFFECTIVE-1950: oracle-cost.sh receipt with a stubbed oci (ok / nonzero / oci fails / no-credential).
set -eu
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
export CHUMP_ORACLE_COST_OUT="$T/o.json" CHUMP_AMBIENT_LOG="$T/amb.jsonl" CHUMP_OCI_TENANCY_ID=stub CHUMP_ORACLE_COST_NOW=2026-12-08 OCI_BIN="$T/oci"
mk() { printf '#!/usr/bin/env bash\n%s\n' "$1" >"$T/oci"; chmod +x "$T/oci"; }
st() { jq -r .status "$T/o.json"; }
mk 'echo "{\"data\":{\"items\":[{\"time-usage-started\":\"2026-12-07T00:00:00Z\",\"computed-amount\":0.0,\"currency\":\"USD\"}]}}"'
bash "$ROOT/scripts/ops/oracle-cost.sh" >/dev/null
[ "$(st)" = ok ] && jq -e ".total_7d==0" "$T/o.json" >/dev/null && [ ! -s "$T/amb.jsonl" ] || { echo FAIL zero; exit 1; }
mk 'echo "{\"data\":{\"items\":[{\"time-usage-started\":\"2026-12-07T00:00:00Z\",\"computed-amount\":0.42,\"currency\":\"USD\"}]}}"'
bash "$ROOT/scripts/ops/oracle-cost.sh" >/dev/null; bash "$ROOT/scripts/ops/oracle-cost.sh" >/dev/null
jq -e ".total_7d==0.42" "$T/o.json" >/dev/null && [ "$(wc -l <"$T/amb.jsonl")" = 1 ] || { echo FAIL nonzero/once-per-day; exit 1; }
mk 'exit 3'
bash "$ROOT/scripts/ops/oracle-cost.sh" >/dev/null
[ "$(st)" = unreachable ] || { echo FAIL unreachable; exit 1; }
OCI_BIN="$T/missing" bash "$ROOT/scripts/ops/oracle-cost.sh" >/dev/null
[ "$(st)" = no-credential ] || { echo FAIL no-credential; exit 1; }
echo "PASS test-oracle-cost"
