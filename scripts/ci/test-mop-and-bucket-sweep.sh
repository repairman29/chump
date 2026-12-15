#!/usr/bin/env bash
# EFFECTIVE-374: allowlist refusal + per-repo ledger parsing.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/posse"
cat > "$T/posse/targets.json" <<J
[{"project":"beast-mode.dev","url":"https://beast-mode.dev"},{"project":"stranger.com","url":"https://stranger.com"}]
J
cat > "$T/posse/scan-portfolio.mjs" <<'J'
const t = JSON.parse(await (await import('node:fs/promises')).readFile(process.argv[3], 'utf8'));
for (const x of t) { console.log(`--- ${x.project} (${x.url}) ---`); console.log('  10 elements checked, 2 dead, 1 dead asset(s), 3 console error(s)/exception(s), 0 hero-text miss(es)'); }
J
export POSSE_DIR="$T/posse" MOP_LEDGER="$T/ledger.jsonl"
# refusal
rc=0; MOP_ONLY=stranger.com bash "$ROOT/scripts/ops/mop-and-bucket-sweep.sh" >/dev/null 2>&1 || rc=$?
[ "$rc" = 3 ] || { echo "FAIL: stranger not refused (rc=$rc)"; exit 1; }
# sweep touches only allowlisted
bash "$ROOT/scripts/ops/mop-and-bucket-sweep.sh" --dry-run >/dev/null 2>&1
grep -q '"project":"beast-mode.dev"' "$T/ledger.jsonl" || { echo "FAIL: no ledger row"; exit 1; }
grep -q '"total":6' "$T/ledger.jsonl" || { echo "FAIL: bad total"; cat "$T/ledger.jsonl"; exit 1; }
! grep -q stranger "$T/ledger.jsonl" || { echo "FAIL: foreign surface scanned"; exit 1; }
echo "PASS"
