#!/usr/bin/env bash
# INFRA-1582: chump gap show distinguishes "shipped + reaped" from "never existed"
# on STDERR while keeping exit 1 for both (callers such as review-organ-tick.sh's
# CREDIBLE-1602 wrong-store gate, --json and --field treat exit 0 as "in registry").
# Mutants caught: found-branch exit 0; not-found exit 0; unanchored grep;
# --json/--field stdout pollution; missing binary (FAIL, not SKIP).
set -euo pipefail
REPO_ROOT="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
CHUMP="${CHUMP_BIN:-${REPO_ROOT}/target/debug/chump}"
if [[ ! -x "$CHUMP" ]]; then
    echo "FAIL: chump binary not found at $CHUMP (build it or set CHUMP_BIN)"; exit 1
fi
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
cd "$TMP"
export CHUMP_REPO="$TMP" CHUMP_STATE_DB="$TMP/.chump/state.db"
git init -q . && git config user.email t@t && git config user.name t
mkdir -p .chump
git commit -q --allow-empty -m "feat(TEST-A): X (#42)"
# Unanchored-grep canary: ID appears mid-subject only; must NOT count as reaped.
git commit -q --allow-empty -m "docs: mention (TEST-B) in passing"

run() { set +e; OUT=$("$@" 2>"$TMP/err"); RC=$?; set -e; ERR=$(cat "$TMP/err"); }

# Reaped: exit stays 1, note on stderr, nothing on stdout.
run "$CHUMP" gap show TEST-A
[[ $RC -eq 1 ]] || { echo "FAIL: reaped gap show rc=$RC (want 1)"; exit 1; }
grep -q "closed via PR #42" <<<"$ERR" || { echo "FAIL: reaped note missing: $ERR"; exit 1; }
[[ -z "$OUT" ]] || { echo "FAIL: reaped gap show polluted stdout: $OUT"; exit 1; }
run "$CHUMP" gap show TEST-A --json
[[ $RC -eq 1 && -z "$OUT" ]] || { echo "FAIL: --json reaped rc=$RC out=$OUT"; exit 1; }
run "$CHUMP" gap show TEST-A --field status
[[ $RC -eq 1 && -z "$OUT" ]] || { echo "FAIL: --field reaped rc=$RC out=$OUT"; exit 1; }

# Wrong-store gate shape (review-organ-tick.sh: `if ! chump gap show` => refuse):
# a gap with a matching commit in history must still make the guard fire.
if CHUMP_REPO="$TMP" "$CHUMP" gap show TEST-A >/dev/null 2>&1; then
    echo "FAIL: wrong-store gate bypassed — gap show exit 0 for reaped gap"; exit 1
fi

# Never existed: exit 1 + hint, no reaped claim.
run "$CHUMP" gap show TEST-ZZZ
[[ $RC -eq 1 ]] || { echo "FAIL: missing gap rc=$RC (want 1)"; exit 1; }
grep -q "no record in active registry" <<<"$ERR" || { echo "FAIL: missing hint: $ERR"; exit 1; }
# Unanchored mutant: mid-subject mention must read as not found.
run "$CHUMP" gap show TEST-B
[[ $RC -eq 1 ]] && ! grep -q "closed via" <<<"$ERR" || { echo "FAIL: unanchored match for TEST-B: rc=$RC $ERR"; exit 1; }
grep -q "no record in active registry" <<<"$ERR" || { echo "FAIL: TEST-B hint missing: $ERR"; exit 1; }
echo "PASS"
