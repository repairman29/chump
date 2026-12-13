#!/usr/bin/env bash
# INFRA-2149: broadcast.sh --dry-run previews payload + targets with zero side effects.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
cd "$T" && git init -q . && mkdir -p .chump-locks scripts/dev
echo '{}' > .chump-locks/curator-opus-a.json
echo '{}' > .chump-locks/curator-opus-b.json
cp -r "$ROOT/scripts/lib" scripts/lib 2>/dev/null || true
OUT="$(CHUMP_SESSION_ID=t bash "$ROOT/scripts/coord/broadcast.sh" --dry-run --to 'curator-opus-*' WARN test)"
echo "$OUT" | grep -q 'curator-opus-a.jsonl' || { echo "FAIL: missing target a"; echo "$OUT"; exit 1; }
echo "$OUT" | grep -q 'curator-opus-b.jsonl' || { echo "FAIL: missing target b"; exit 1; }
echo "$OUT" | grep -q '"reason": "test"' || { echo "FAIL: missing payload"; exit 1; }
[[ ! -e .chump-locks/ambient.jsonl ]] || { echo "FAIL: ambient written"; exit 1; }
[[ ! -d .chump-locks/inbox || -z "$(ls -A .chump-locks/inbox)" ]] || { echo "FAIL: inbox written"; exit 1; }
echo "PASS"
