#!/usr/bin/env bash
# INFRA-9750: ap0-nat-watchdog detects missing NAT/DNS rules and re-adds them.
set -euo pipefail
cd "$(dirname "$0")/../.."
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
STATE="$T/rules"; : >"$STATE"
cat >"$T/ipt" <<'FAKE'
#!/usr/bin/env bash
# fake iptables: args "-t table -C|-A chain rule..."
shift 2; op="$1"; shift; line="$*"
case "$op" in
  -C) grep -qxF -- "$line" "$AP0_FAKE_STATE" ;;
  -A) echo "$line" >>"$AP0_FAKE_STATE" ;;
esac
FAKE
chmod +x "$T/ipt"
export AP0_FAKE_STATE="$STATE" AP0_IPTABLES="$T/ipt" AP0_SKIP_IFACE_CHECK=1 \
  AP0_UPLINK=wlan0 AP0_AMBIENT="$T/amb.jsonl"
W=scripts/ops/ap0-nat-watchdog.sh

# dry-run on empty ruleset: reports missing, changes nothing
out=$(bash $W --dry-run); grep -q MISSING <<<"$out"
[[ ! -s "$STATE" ]] || { echo "FAIL: dry-run mutated rules"; exit 1; }
# real run repairs all 3 rules
bash $W >/dev/null
[[ "$(wc -l <"$STATE")" -eq 3 ]] || { echo "FAIL: expected 3 rules"; exit 1; }
grep -q MASQUERADE "$STATE" && grep -q -- "--to-ports 5354" "$STATE"
grep -q ap0_nat_rule_repaired "$T/amb.jsonl"
# second run is idempotent
out=$(bash $W); ! grep -q MISSING <<<"$out"
[[ "$(wc -l <"$STATE")" -eq 3 ]] || { echo "FAIL: not idempotent"; exit 1; }
# NAT loss self-heals
grep -v MASQUERADE "$STATE" >"$T/s2" || true; cp "$T/s2" "$STATE"
bash $W >/dev/null
grep -q MASQUERADE "$STATE"
echo "PASS: ap0-nat-watchdog"
