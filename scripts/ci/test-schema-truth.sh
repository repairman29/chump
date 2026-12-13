#!/usr/bin/env bash
# INFRA-1551 AC7: surface dead schema. Every table created by GapStore::migrate()
# must either be referenced by an INSERT in non-test source or be on the
# documented allowlist below (with a reason). Catches future "corpse" tables.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
SRC=crates/chump-gap-store/src/lib.rs
# allowlist: table -> reason
ALLOW="routing_outcomes"   # INFRA-1551: writer pending INFRA-1764 router
fail=0
for t in $(grep -oE 'CREATE TABLE IF NOT EXISTS [a-z_]+' "$SRC" | awk '{print $NF}' | sort -u); do
  if grep -rqE "INSERT (OR [A-Z]+ )?INTO[[:space:]]+$t\b" crates src --include=*.rs; then continue; fi
  if [[ " $ALLOW " == *" $t "* ]]; then echo "allowlisted dead table: $t"; continue; fi
  echo "FAIL: table '$t' is created but never INSERTed anywhere" >&2; fail=1
done
[[ $fail -eq 0 ]] && echo "schema-truth OK"
exit $fail
