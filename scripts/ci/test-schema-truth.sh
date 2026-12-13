#!/usr/bin/env bash
# INFRA-1551 AC7: surface dead schema. Every table created by GapStore::migrate()
# must be referenced by an INSERT in source (excluding tests/ dirs and *_test(s).rs
# files; inline #[cfg(test)] modules are not separable by grep) or be on the
# documented allowlist below (with a reason). Catches future "corpse" tables.
# Fails if zero tables were found (broken grep must not pass vacuously).
# Overrides (used by test-schema-truth-gate.sh fixtures): SCHEMA_TRUTH_SRC, SCHEMA_TRUTH_ROOTS.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
SRC=${SCHEMA_TRUTH_SRC:-crates/chump-gap-store/src/lib.rs}
ROOTS=${SCHEMA_TRUTH_ROOTS:-"crates src"}
ALLOW=""   # table allowlist (space separated); add "<table>" with a reason comment
fail=0
n=0
# shellcheck disable=SC2086
for t in $(grep -oE 'CREATE TABLE IF NOT EXISTS [a-z_]+' "$SRC" | awk '{print $NF}' | sort -u); do
  n=$((n + 1))
  if grep -rqE "INSERT (OR [A-Z]+ )?INTO[[:space:]]+$t\b" $ROOTS --include=*.rs \
      --exclude='*_test.rs' --exclude='*_tests.rs' --exclude='tests.rs' --exclude-dir=tests; then continue; fi
  if [[ " $ALLOW " == *" $t "* ]]; then echo "allowlisted dead table: $t"; continue; fi
  echo "FAIL: table '$t' is created but never INSERTed anywhere" >&2; fail=1
done
if [[ $n -eq 0 ]]; then echo "FAIL: found zero CREATE TABLE statements in $SRC (broken scan)" >&2; exit 1; fi
[[ $fail -eq 0 ]] && echo "schema-truth OK ($n tables)"
exit $fail
