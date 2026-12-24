#!/usr/bin/env bash
# test-resilient-1651-reader-rebuild-parity.sh (RESILIENT-1651 AC3)
#
# Smoke test: backlog-sync.sh --reader on a non-hub node rebuilds a store
# whose gap count (and gap IDs) equal the hub's at the published commit.
#
# Uses the REAL chump binary end-to-end (no stubs):
#   1. a "hub" checkout builds a real state.db via `chump gap import --yaml`,
#      then dumps it with the real `chump gap dump` (YAML dump, same artifact
#      backlog-sync --writer publishes).
#   2. that dump is committed to a throwaway bare "registry" repo as the
#      "published commit".
#   3. a separate "node" checkout (never shared state.db) runs the real
#      scripts/coord/backlog-sync.sh --reader against that registry remote.
#   4. the node's rebuilt state.db must have the SAME row count and the SAME
#      gap ids as the hub's state.db — proving the registry artifact and the
#      reader agree on a format AC1/AC2 unit tests can't exercise end-to-end.
#
# Isolation: everything lives under a mktemp dir. No network, no real HOME
# writes (HOME is pinned under the mktemp dir too).
set -uo pipefail

# INFRA-9823: isolate from fleet canonical gap/store server env vars
unset CHUMP_GAP_SERVER CHUMP_GAP_SERVER_MODE CHUMP_GAP_API_URL CHUMP_STORE_API_URL \
    CHUMP_GAP_URL CHUMP_STORE_BACKEND CHUMP_TEAM_URL CHUMP_STORE_SHADOW

REPO_ROOT_REAL="$(cd "$(dirname "$0")/../.." && pwd)"
# shellcheck source=lib/resolve-cargo-target-dir.sh
source "$(dirname "$0")/lib/resolve-cargo-target-dir.sh"
TARGET_DIR="$(resolve_cargo_target_dir "$REPO_ROOT_REAL")"
CHUMP_BIN="${CHUMP_BIN:-$TARGET_DIR/debug/chump}"
SCRIPT="$REPO_ROOT_REAL/scripts/coord/backlog-sync.sh"

if [[ ! -x "$CHUMP_BIN" ]]; then
    echo "SKIP: chump binary not found at $CHUMP_BIN — run 'cargo build --bin chump' first"
    exit 0
fi

PASS=0; FAILS=0
ok(){ printf '  [PASS] %s\n' "$*"; PASS=$((PASS+1)); }
bad(){ printf '  [FAIL] %s\n' "$*" >&2; FAILS=$((FAILS+1)); }

TMP="$(mktemp -d -t resilient-1651-parity.XXXXXX)"
trap 'rm -rf "$TMP"' EXIT
export HOME="$TMP/home"; mkdir -p "$HOME"
export GIT_CONFIG_GLOBAL="$TMP/gitconfig" GIT_CONFIG_NOSYSTEM=1
git config --global user.email "fixture@example.invalid"
git config --global user.name "fixture"
git config --global init.defaultBranch main
git config --global advice.detachedHead false

# ── throwaway "code" origin + registry, two independent node checkouts ─────
git init -q --bare "$TMP/code.git"
git clone -q "$TMP/code.git" "$TMP/seed" 2>/dev/null
mkdir -p "$TMP/seed/scripts/coord/lib" "$TMP/seed/.chump"
cp "$SCRIPT" "$TMP/seed/scripts/coord/"
cp "$REPO_ROOT_REAL/scripts/coord/lib/"*.sh "$TMP/seed/scripts/coord/lib/"
printf '.chump/state.sql\n.chump/state.db\n.chump/state.db.bak\n' > "$TMP/seed/.gitignore"
git -C "$TMP/seed" add -A && git -C "$TMP/seed" commit -q -m "seed code repo"
git -C "$TMP/seed" push -q origin HEAD:main

git init -q --bare "$TMP/registry.git"

git clone -q "$TMP/code.git" "$TMP/hub"
git clone -q "$TMP/code.git" "$TMP/node"
git -C "$TMP/hub" remote add registry "$TMP/registry.git"
git -C "$TMP/node" remote add registry "$TMP/registry.git"

# ── hub: real state.db via real `chump gap import --yaml` ──────────────────
mkdir -p "$TMP/hub/.chump"
cat > "$TMP/fixture-gaps.yaml" <<'YAML'
gaps:
- id: PARITY-001
  domain: PARITY
  title: Parity fixture gap one
  status: open
  priority: P1
  effort: s
- id: PARITY-002
  domain: PARITY
  title: Parity fixture gap two
  status: done
  priority: P2
  effort: m
  closed_date: '2026-11-01'
  closed_pr: 4242
- id: PARITY-003
  domain: PARITY
  title: Parity fixture gap three
  status: open
  priority: P3
  effort: xs
YAML

import_rc=0
CHUMP_REPO="$TMP/hub" "$CHUMP_BIN" gap import --yaml "$TMP/fixture-gaps.yaml" >/dev/null 2>&1 || import_rc=$?
[[ "$import_rc" -eq 0 ]] && ok "setup: hub import exits 0" || bad "setup: hub import rc=$import_rc"

hub_count="$(sqlite3 "$TMP/hub/.chump/state.db" "SELECT COUNT(*) FROM gaps")"
hub_ids="$(sqlite3 "$TMP/hub/.chump/state.db" "SELECT id FROM gaps ORDER BY id")"
[[ "$hub_count" == "3" ]] && ok "setup: hub has 3 real gaps" || bad "setup: hub gap count = $hub_count (expected 3)"

# ── hub: real `chump gap dump` (the exact artifact backlog-sync --writer makes)
dump_rc=0
CHUMP_REPO="$TMP/hub" "$CHUMP_BIN" gap dump > "$TMP/hub-state.sql" 2>/dev/null || dump_rc=$?
[[ "$dump_rc" -eq 0 && -s "$TMP/hub-state.sql" ]] && ok "setup: real gap dump exits 0 and is non-empty" \
  || bad "setup: real gap dump failed (rc=$dump_rc)"

# ── publish the dump to the registry as "the published commit" ────────────
git clone -q "$TMP/registry.git" "$TMP/regpublish"
mkdir -p "$TMP/regpublish/.chump"
cp "$TMP/hub-state.sql" "$TMP/regpublish/.chump/state.sql"
git -C "$TMP/regpublish" add -A
git -C "$TMP/regpublish" commit -q -m "publish hub state.sql"
git -C "$TMP/regpublish" push -q origin HEAD:main

# ── node: real backlog-sync.sh --reader, real chump binary ─────────────────
reader_rc=0
CHUMP_REPO="$TMP/node" CHUMP_BIN="$CHUMP_BIN" \
  bash "$TMP/node/scripts/coord/backlog-sync.sh" --reader > "$TMP/reader.log" 2>&1 || reader_rc=$?
[[ "$reader_rc" -eq 0 ]] && ok "reader exits 0" || bad "reader rc=$reader_rc: $(cat "$TMP/reader.log")"

node_count="$(sqlite3 "$TMP/node/.chump/state.db" "SELECT COUNT(*) FROM gaps" 2>/dev/null || echo "?")"
node_ids="$(sqlite3 "$TMP/node/.chump/state.db" "SELECT id FROM gaps ORDER BY id" 2>/dev/null || echo "?")"

[[ "$node_count" == "$hub_count" ]] \
  && ok "AC3: node rebuilt gap count ($node_count) == hub gap count ($hub_count)" \
  || bad "AC3: node rebuilt gap count ($node_count) != hub gap count ($hub_count)"
[[ "$node_ids" == "$hub_ids" ]] \
  && ok "AC3: node gap ids match hub gap ids exactly" \
  || bad "AC3: node gap ids ($node_ids) != hub gap ids ($hub_ids)"

# Guard against a vacuous green: every assertion above must have executed.
EXPECTED=6
echo "ran $((PASS+FAILS)) assertions, expected $EXPECTED; pass=$PASS fail=$FAILS"
[[ $((PASS+FAILS)) -eq $EXPECTED ]] || { echo "[FAIL] assertion count drifted (vacuous-pass guard)" >&2; exit 1; }
[[ $FAILS -eq 0 ]] || exit 1
echo "OK: RESILIENT-1651 AC3 — reader rebuild parity with hub"
