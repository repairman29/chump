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
out=$(bash $W --dry-run); grep -q MISSING <<<"$out" || { echo "FAIL: dry-run should report MISSING"; exit 1; }
[[ ! -s "$STATE" ]] || { echo "FAIL: dry-run mutated rules"; exit 1; }
# real run repairs all 3 rules
bash $W >/dev/null
[[ "$(wc -l <"$STATE")" -eq 3 ]] || { echo "FAIL: expected 3 rules"; exit 1; }
# Check for MASQUERADE rule (M6 mutant: MASQUERADE dropped)
grep -q MASQUERADE "$STATE" || { echo "FAIL: MASQUERADE rule missing"; exit 1; }
# Check for DNS port redirect (M6 mutant: DNS rules dropped)
grep -q -- "--to-ports 5354" "$STATE" || { echo "FAIL: DNS port redirect missing"; exit 1; }
grep -q ap0_nat_rule_repaired "$T/amb.jsonl" || { echo "FAIL: ap0_nat_rule_repaired event missing"; exit 1; }
# second run is idempotent (M3 mutant: always print MISSING)
out=$(bash $W); ! grep -q MISSING <<<"$out" || { echo "FAIL: second run reported MISSING"; exit 1; }
[[ "$(wc -l <"$STATE")" -eq 3 ]] || { echo "FAIL: not idempotent"; exit 1; }
# NAT loss self-heals
grep -v MASQUERADE "$STATE" >"$T/s2" || true; cp "$T/s2" "$STATE"
bash $W >/dev/null
grep -q MASQUERADE "$STATE" || { echo "FAIL: MASQUERADE not restored"; exit 1; }

# EXIT CODE 2: ap0 interface missing (M4 mutant: exit 2→0)
unset AP0_SKIP_IFACE_CHECK
export AP0_IFACE="nonexistent-interface-xyz"
: >"$STATE" "$T/amb.jsonl"
rc=0
bash $W >/dev/null 2>&1 || rc=$?
[[ $rc -eq 2 ]] || { echo "FAIL: expected exit 2 when ap0 missing, got $rc"; exit 1; }

# EXIT CODE 1: failed repair (M5 mutant: rc stays 0 on -A failure)
export AP0_SKIP_IFACE_CHECK=1
cat >"$T/ipt-fail" <<'FAIL'
#!/usr/bin/env bash
shift 2; op="$1"
[[ "$op" == "-A" ]] && exit 1
shift; line="$*"
case "$op" in
  -C) grep -qxF -- "$line" "$AP0_FAKE_STATE" ;;
  -A) echo "$line" >>"$AP0_FAKE_STATE" ;;
esac
FAIL
chmod +x "$T/ipt-fail"
export AP0_IPTABLES="$T/ipt-fail"
: >"$STATE" "$T/amb.jsonl"
rc=0
bash $W >/dev/null 2>&1 || rc=$?
[[ $rc -eq 1 ]] || { echo "FAIL: expected exit 1 when repair fails, got $rc"; exit 1; }

# EXIT CODE 1: no uplink
# Create a fake ip command that returns nothing for 'ip route show default'
cat >"$T/ip" <<'FAKE_IP'
#!/usr/bin/env bash
[[ "$*" == "route show default"* ]] && exit 0  # Return empty
exec /bin/ip "$@"  # pass through for other commands like 'ip link show'
FAKE_IP
chmod +x "$T/ip"
export AP0_IPTABLES="$T/ipt"
export AP0_IFACE="ap0"  # restore original interface
unset AP0_UPLINK  # Force fallback to 'ip route show default'
export PATH="$T:$PATH"  # Inject fake ip before real ip
: >"$STATE" "$T/amb.jsonl"
rc=0
bash $W >/dev/null 2>&1 || rc=$?
[[ $rc -eq 1 ]] || { echo "FAIL: expected exit 1 when no uplink, got $rc"; exit 1; }

echo "PASS: ap0-nat-watchdog"
