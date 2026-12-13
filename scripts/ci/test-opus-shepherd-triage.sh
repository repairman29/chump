#!/usr/bin/env bash
# INFRA-2254: opus-shepherd-triage WARN dedup — identical run twice => 2nd run skips broadcast.
set -euo pipefail
ROOT="$(git rev-parse --show-toplevel)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
cat > "$T/bc.sh" <<EOS
#!/usr/bin/env bash
echo called >> "$T/calls"
EOS
chmod +x "$T/bc.sh"
export CHUMP_SHEPHERD_BROADCAST_SH="$T/bc.sh" CHUMP_SHEPHERD_WARN_SENTINEL="$T/sentinel" \
       CHUMP_AMBIENT_LOG="$T/ambient.jsonl" CHUMP_OPERATOR_ID=operator-test
: > "$T/ambient.jsonl"
run() { bash "$ROOT/scripts/coord/opus-shepherd-triage.sh" >/dev/null 2>&1 || true; }
calls() { [[ -f "$T/calls" ]] && wc -l < "$T/calls" || echo 0; }
run
[[ "$(calls)" == 1 ]] || { echo "FAIL: first run should broadcast once (got $(calls))"; exit 1; }
[[ -s "$T/sentinel" ]] || { echo "FAIL: sentinel not written"; exit 1; }
run
[[ "$(calls)" == 1 ]] || { echo "FAIL: second identical run should not broadcast"; exit 1; }
grep -q '"kind":"shepherd_warn_suppressed"' "$T/ambient.jsonl" || { echo "FAIL: no suppression event"; exit 1; }
echo "PASS: test-opus-shepherd-triage"
