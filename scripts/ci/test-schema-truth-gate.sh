#!/usr/bin/env bash
# INFRA-1551: negative/fixture pin for test-schema-truth.sh. Kills mutants:
#  M1 `exit $fail`->`exit 0`, M2 CREATE grep matches nothing (vacuous OK),
#  M4 DROP TABLE IF EXISTS intents removed from migrate().
set -uo pipefail
cd "$(git rev-parse --show-toplevel)"
G=scripts/ci/test-schema-truth.sh
d=$(mktemp -d); trap 'rm -rf "$d"' EXIT
mkdir -p "$d/src"
rc=0; bad() { echo "FAIL: $*" >&2; rc=1; }

# dead table (CREATE, no INSERT) must exit non-zero
echo 'conn.execute("CREATE TABLE IF NOT EXISTS corpse_tbl (id INTEGER)");' > "$d/src/lib.rs"
echo 'fn x() {}' > "$d/src/other.rs"
SCHEMA_TRUTH_SRC="$d/src/lib.rs" SCHEMA_TRUTH_ROOTS="$d/src" bash "$G" >/dev/null 2>&1 \
  && bad "dead table passed (exit-0 mutant)"

# live table (CREATE + INSERT) must pass
echo 'conn.execute("INSERT INTO corpse_tbl (id) VALUES (1)");' > "$d/src/other.rs"
SCHEMA_TRUTH_SRC="$d/src/lib.rs" SCHEMA_TRUTH_ROOTS="$d/src" bash "$G" >/dev/null 2>&1 \
  || bad "live table failed"

# INSERT only under tests/ must not count
mkdir -p "$d/src/tests"; rm "$d/src/other.rs"
echo 'conn.execute("INSERT INTO corpse_tbl (id) VALUES (1)");' > "$d/src/tests/t.rs"
SCHEMA_TRUTH_SRC="$d/src/lib.rs" SCHEMA_TRUTH_ROOTS="$d/src" bash "$G" >/dev/null 2>&1 \
  && bad "test-only INSERT made dead table look alive"

# zero tables found must fail (vacuous-OK mutant)
echo '// nothing here' > "$d/src/lib.rs"
SCHEMA_TRUTH_SRC="$d/src/lib.rs" SCHEMA_TRUTH_ROOTS="$d/src" bash "$G" >/dev/null 2>&1 \
  && bad "zero tables passed vacuously"

# real tree passes
bash "$G" >/dev/null 2>&1 || bad "real tree fails schema-truth"

# migrate() must drop the dead intents table and not recreate it
grep -qE 'DROP TABLE IF EXISTS intents' crates/chump-gap-store/src/lib.rs || bad "DROP TABLE IF EXISTS intents missing"
grep -qE 'CREATE TABLE IF NOT EXISTS intents' crates/chump-gap-store/src/lib.rs && bad "intents CREATE reintroduced"

[[ $rc -eq 0 ]] && echo "schema-truth-gate OK"
exit $rc
