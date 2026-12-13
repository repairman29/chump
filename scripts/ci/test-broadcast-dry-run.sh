#!/usr/bin/env bash
# INFRA-2149: broadcast.sh --dry-run previews payload + targets with zero side effects.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
cd "$T" && git init -q . && mkdir -p .chump-locks scripts/dev
echo '{}' > .chump-locks/curator-opus-a.json
echo '{}' > .chump-locks/curator-opus-b.json
cp -r "$ROOT/scripts/lib" scripts/lib 2>/dev/null || true

# Test 1: WARN + glob recipient (existing test)
OUT="$(CHUMP_SESSION_ID=t bash "$ROOT/scripts/coord/broadcast.sh" --dry-run --to 'curator-opus-*' WARN test)"
echo "$OUT" | grep -q 'curator-opus-a.jsonl' || { echo "FAIL: test 1 - missing target a"; echo "$OUT"; exit 1; }
echo "$OUT" | grep -q 'curator-opus-b.jsonl' || { echo "FAIL: test 1 - missing target b"; exit 1; }
echo "$OUT" | grep -q '"reason": "test"' || { echo "FAIL: test 1 - missing payload"; exit 1; }
[[ ! -e .chump-locks/ambient.jsonl ]] || { echo "FAIL: test 1 - ambient written"; exit 1; }
[[ ! -d .chump-locks/inbox || -z "$(ls -A .chump-locks/inbox)" ]] || { echo "FAIL: test 1 - inbox written"; exit 1; }

# Test 2: FEEDBACK (blocker) — must NOT write to feedback.jsonl in dry-run
export CHUMP_FEEDBACK_LOG="$T/.chump-locks/feedback.jsonl"
OUT="$(CHUMP_SESSION_ID=t bash "$ROOT/scripts/coord/broadcast.sh" --dry-run FEEDBACK preference policy-x "test vote" +1)"
echo "$OUT" | grep -q 'feedback.jsonl' || { echo "FAIL: test 2 - missing 'would write' message"; echo "$OUT"; exit 1; }
[[ ! -e "$CHUMP_FEEDBACK_LOG" ]] || { echo "FAIL: test 2 - feedback.jsonl was written (blocker)"; exit 1; }

# Test 3: --urgency CRIT — must NOT write to URGENT-INBOX.jsonl in dry-run
OUT="$(CHUMP_SESSION_ID=t bash "$ROOT/scripts/coord/broadcast.sh" --dry-run --urgency CRIT WARN "urgent message")"
[[ ! -e .chump-locks/URGENT-INBOX.jsonl ]] || { echo "FAIL: test 3 - URGENT-INBOX.jsonl was written"; exit 1; }

# Test 4: Non-glob --to (single recipient) — must NOT write sent-pending in dry-run
OUT="$(CHUMP_SESSION_ID=t bash "$ROOT/scripts/coord/broadcast.sh" --dry-run --to some-session WARN "test")"
[[ ! -e .chump-locks/inbox/t-sent-pending.jsonl ]] || { echo "FAIL: test 4 - sent-pending.jsonl was written"; exit 1; }

# Test 5: --dry-run --await (must skip await block)
OUT="$(CHUMP_SESSION_ID=t bash "$ROOT/scripts/coord/broadcast.sh" --dry-run --await 60 --to some-session WARN "test")"
# Should complete immediately without timeout, not hang or exit 2
[[ "$?" == "0" ]] || { echo "FAIL: test 5 - await did not skip in dry-run"; exit 1; }

echo "PASS"
