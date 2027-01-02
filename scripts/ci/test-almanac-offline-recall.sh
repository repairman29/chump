#!/usr/bin/env bash
# test-almanac-offline-recall.sh — Outcome #2 Wave 5 (m-993863ce)
#
# Proves Almanac fleet recall remains available across Mac, slim, and cuphead
# topologies when the primary anchor (closetjunky) is offline:
#
#   1. Mac topology: no ~/Projects/almanac checkout, ~/.local/bin/almanac-shared,
#      older replica + newer imported capsule -> almanac_health.sh picks capsule
#      and exits 0; almanac-census.py resolves almanac-shared.
#   2. slim topology: no local chump.db, ~/.local/bin/almanac-shared fails over
#      to standby -> almanac_health.sh exits 0 (recall_source=shared) and
#      fleet-doctor-strict.sh check_almanac_freshness passes.
#   3. cuphead standby topology: fresh standby-sync.log + stale refresh.log +
#      ~/.almanac/indexes/chump.db -> almanac_health.sh exits 0,
#      check_almanac_freshness passes via standby freshness, and
#      almanac-liveness-refresh.sh wires ~/.local/bin/{almanac,almanac-mcp,
#      almanac-shared,almanac-mcp-shared}.
#   4. Honest failure paths: missing binary (exit 1), empty index / failing
#      shared fallback (exit 2), genuinely stale snapshot (exit 3), fresh index
#      that no local binary can serve while every host is down (exit 1),
#      shared wrapper that answers with zero hits (exit 2).
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"

REPO_ROOT="$PWD"
TMP="$(mktemp -d -t almanac-offline-recall.XXXXXX)"
trap 'rm -rf "$TMP"' EXIT

FAIL=0
ok()  { echo "PASS: $*"; }
bad() { echo "FAIL: $*"; FAIL=1; }

make_db() {  # make_db <path> [indexed_at]
    local db="$1" ts="${2:-}"
    mkdir -p "$(dirname "$db")"
    sqlite3 "$db" "CREATE TABLE files (path TEXT); INSERT INTO files VALUES ('src/main.rs'),('src/almanac_tool.rs');"
    sqlite3 "$db" "CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT);"
    if [[ -n "$ts" ]]; then
        sqlite3 "$db" "INSERT INTO meta(key, value) VALUES ('indexed_at', '$ts');"
    fi
}

make_shared_stub() {  # make_shared_stub <path> <mode: ok|empty>
    local p="$1" mode="$2"
    mkdir -p "$(dirname "$p")"
    if [[ "$mode" == "ok" ]]; then
        cat > "$p" <<'STUB'
#!/bin/sh
case "$1" in
  search-fleet) echo '[fleet:keyword via fleet-index] 3 hits for "q" (100/100 required indexes answered, 0 skipped)'; exit 0 ;;
  *) echo "ok"; exit 0 ;;
esac
STUB
    else
        cat > "$p" <<'STUB'
#!/bin/sh
exit 255
STUB
    fi
    chmod +x "$p"
}

make_local_reader() {  # make_local_reader <home>: local CLI almanac-shared can serve snapshots through
    mkdir -p "$1/.local/bin"
    printf '#!/bin/sh\n[ "$1" = replica ]\n' > "$1/.local/bin/almanac"
    chmod +x "$1/.local/bin/almanac"
}

NOW_ISO="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
OLD_ISO="2025-01-01T00:00:00Z"

# Helper to invoke check_almanac_freshness from fleet-doctor-strict.sh in isolation.
run_doctor_almanac_check() {  # run_doctor_almanac_check <home> [extra env...]
    local h="$1"; shift
    env -i HOME="$h" PATH="$h/.local/bin:/usr/local/bin:/usr/bin:/bin" "$@" \
        bash -c '
            CHECK_STATUS=""; CHECK_MSG=""
            register_check() { CHECK_STATUS="$2"; CHECK_MSG="$3"; }
            eval "$(awk "/^check_almanac_freshness\(\)/,/^}/" scripts/coord/fleet-doctor-strict.sh)"
            check_almanac_freshness
            printf "%s|%s\n" "$CHECK_STATUS" "$CHECK_MSG"
        '
}

# ── 1. Mac topology (replica + newer capsule, no ~/Projects/almanac) ─────────
MAC_HOME="$TMP/mac"
make_shared_stub "$MAC_HOME/.local/bin/almanac-shared" ok
make_local_reader "$MAC_HOME"
make_db "$MAC_HOME/.almanac-replica/current/indexes/chump.db"
printf '{"exported_at":"%s"}\n' "$OLD_ISO" > "$MAC_HOME/.almanac-replica/current/replica.json"
printf '{"repos":[]}\n' > "$MAC_HOME/.almanac-replica/current/registry.json"
make_db "$MAC_HOME/.almanac-capsule/indexes/chump.db"
printf '{"exported_at":"%s"}\n' "$NOW_ISO" > "$MAC_HOME/.almanac-capsule/replica.json"
printf '{"repos":[]}\n' > "$MAC_HOME/.almanac-capsule/registry.json"

set +e
MAC_OUT="$(env -i HOME="$MAC_HOME" PATH="/usr/local/bin:/usr/bin:/bin" bash scripts/health/almanac_health.sh)"
MAC_RC=$?
set -e
if [[ "$MAC_RC" -eq 0 ]] && printf '%s' "$MAC_OUT" | grep -q '"index_status":"ok"' \
    && printf '%s' "$MAC_OUT" | grep -q '"recall_source":"capsule"'; then
    ok "1a: Mac topology picks newer capsule snapshot and exits 0 ($MAC_OUT)"
else
    bad "1a: Mac topology failed rc=$MAC_RC out=$MAC_OUT"
fi

CENSUS_BIN="$(env -i HOME="$MAC_HOME" PATH="/usr/local/bin:/usr/bin:/bin" python3 -c \
    'import importlib.util; s=importlib.util.spec_from_file_location("c","scripts/dev/almanac-census.py"); m=importlib.util.module_from_spec(s); s.loader.exec_module(m); print(m.almanac_bin())')"
if [[ "$CENSUS_BIN" == "$MAC_HOME/.local/bin/almanac-shared" ]]; then
    ok "1b: almanac-census.py resolves ~/.local/bin/almanac-shared ($CENSUS_BIN)"
else
    bad "1b: almanac-census.py resolved unexpected bin: $CENSUS_BIN"
fi

MAC_DOC="$(run_doctor_almanac_check "$MAC_HOME")"
if [[ "$MAC_DOC" == pass\|*capsule* ]]; then
    ok "1c: fleet-doctor check_almanac_freshness passes on Mac capsule ($MAC_DOC)"
else
    bad "1c: fleet-doctor failed on Mac capsule: $MAC_DOC"
fi

CEO_BIN="$(env -i HOME="$MAC_HOME" PATH="/usr/local/bin:/usr/bin:/bin" python3 -c \
    'import importlib.util; s=importlib.util.spec_from_file_location("ceo","scripts/coord/ceo-loop.py"); m=importlib.util.module_from_spec(s); s.loader.exec_module(m); print(m.ALMANAC_BIN)')"
if [[ "$CEO_BIN" == "$MAC_HOME/.local/bin/almanac-shared" ]]; then
    ok "1d: ceo-loop.py resolves ~/.local/bin/almanac-shared ($CEO_BIN)"
else
    bad "1d: ceo-loop.py resolved unexpected bin: $CEO_BIN"
fi

# ── 2. slim topology (no local DB, remote failover via almanac-shared) ───────
SLIM_HOME="$TMP/slim"
make_shared_stub "$SLIM_HOME/.local/bin/almanac-shared" ok

set +e
SLIM_OUT="$(env -i HOME="$SLIM_HOME" PATH="/usr/local/bin:/usr/bin:/bin" bash scripts/health/almanac_health.sh)"
SLIM_RC=$?
set -e
if [[ "$SLIM_RC" -eq 0 ]] && printf '%s' "$SLIM_OUT" | grep -q '"index_status":"ok"' \
    && printf '%s' "$SLIM_OUT" | grep -q '"recall_source":"shared"'; then
    ok "2a: slim remote-only HA failover exits 0 ($SLIM_OUT)"
else
    bad "2a: slim topology failed rc=$SLIM_RC out=$SLIM_OUT"
fi

SLIM_DOC="$(run_doctor_almanac_check "$SLIM_HOME")"
if [[ "$SLIM_DOC" == pass\|*shared\ failover\ ok* ]]; then
    ok "2b: fleet-doctor check_almanac_freshness passes on slim remote failover ($SLIM_DOC)"
else
    bad "2b: fleet-doctor failed on slim remote failover: $SLIM_DOC"
fi

# ── 3. cuphead standby topology (standby-sync.log fresh, refresh.log stale) ──
CUP_HOME="$TMP/cuphead"
make_shared_stub "$CUP_HOME/.local/bin/almanac-shared" ok
make_local_reader "$CUP_HOME"
make_db "$CUP_HOME/.almanac/indexes/chump.db"
printf '{"repos":[{"slug":"chump"}]}\n' > "$CUP_HOME/.almanac/registry.json"
printf '%s SYNC mode=sync result=PARITY unlocked=100 covered=100\n' "$NOW_ISO" > "$CUP_HOME/.almanac/standby-sync.log"
printf 'old refresh\n' > "$CUP_HOME/.almanac/refresh.log"
touch -d "2025-01-01 00:00:00 UTC" "$CUP_HOME/.almanac/refresh.log" 2>/dev/null || \
    touch -t 202501010000 "$CUP_HOME/.almanac/refresh.log"

set +e
CUP_OUT="$(env -i HOME="$CUP_HOME" PATH="/usr/local/bin:/usr/bin:/bin" bash scripts/health/almanac_health.sh)"
CUP_RC=$?
set -e
if [[ "$CUP_RC" -eq 0 ]] && printf '%s' "$CUP_OUT" | grep -q '"index_status":"ok"' \
    && printf '%s' "$CUP_OUT" | grep -q '"recall_source":"local"'; then
    ok "3a: cuphead standby topology exits 0 despite stale refresh.log ($CUP_OUT)"
else
    bad "3a: cuphead standby failed rc=$CUP_RC out=$CUP_OUT"
fi

CUP_DOC="$(run_doctor_almanac_check "$CUP_HOME")"
if [[ "$CUP_DOC" == pass\|*standby* ]]; then
    ok "3b: fleet-doctor check_almanac_freshness passes on cuphead standby ($CUP_DOC)"
else
    bad "3b: fleet-doctor failed on cuphead standby: $CUP_DOC"
fi

# 3c: almanac-liveness-refresh.sh wires ~/.local/bin/{almanac,almanac-mcp,almanac-shared,almanac-mcp-shared}
LIVE_HOME="$TMP/cuphead-live"
LIVE_REPO="$TMP/live-almanac"
LIVE_ORIGIN="$TMP/live-almanac-origin.git"
mkdir -p "$LIVE_HOME/.almanac" "$TMP/live-chump/.chump-locks"
git init --quiet --bare "$LIVE_ORIGIN"
git init --quiet "$LIVE_REPO"
git -C "$LIVE_REPO" config user.email "test@example.com"
git -C "$LIVE_REPO" config user.name "Test"
echo "v1" > "$LIVE_REPO/README.md"
git -C "$LIVE_REPO" add README.md && git -C "$LIVE_REPO" commit --quiet -m "v1"
git -C "$LIVE_REPO" branch -M main
git -C "$LIVE_REPO" remote add origin "$LIVE_ORIGIN"
git -C "$LIVE_REPO" push --quiet origin main
LIVE_SHA="$(git -C "$LIVE_REPO" rev-parse --short HEAD)"
git clone --quiet "$LIVE_ORIGIN" "$LIVE_HOME/.almanac/almanac-build-src"
mkdir -p "$LIVE_HOME/.almanac/almanac-build-src/scripts"
make_shared_stub "$LIVE_HOME/.almanac/almanac-build-src/scripts/almanac-shared" ok

LIVE_BIN_DIR="$TMP/live-built/target/release"
mkdir -p "$LIVE_BIN_DIR"
cat > "$LIVE_BIN_DIR/almanac" <<EOF
#!/bin/sh
case "\$1" in
  stats) echo "files: 42" ;;
  *) echo "ok" ;;
esac
EOF
chmod +x "$LIVE_BIN_DIR/almanac"
cp "$LIVE_BIN_DIR/almanac" "$LIVE_BIN_DIR/almanac-mcp"
echo "$LIVE_SHA" > "$LIVE_BIN_DIR/almanac.commit"
LIVE_FLEET_MARKER="$LIVE_HOME/.almanac/fleet-index.last"
echo "$NOW_ISO" > "$LIVE_FLEET_MARKER"

HOME="$LIVE_HOME" \
CHUMP_REPO_ROOT="$TMP/live-chump" \
CHUMP_ALMANAC_REPO="$LIVE_REPO" \
CHUMP_ALMANAC_BIN="$LIVE_BIN_DIR/almanac" \
CHUMP_ALMANAC_MARKER="$TMP/no-marker" \
CHUMP_ALMANAC_FLEET_INDEX_MARKER="$LIVE_FLEET_MARKER" \
    bash scripts/ops/almanac-liveness-refresh.sh >/dev/null

if [[ -x "$LIVE_HOME/.local/bin/almanac" && -x "$LIVE_HOME/.local/bin/almanac-mcp" \
   && -x "$LIVE_HOME/.local/bin/almanac-shared" && -x "$LIVE_HOME/.local/bin/almanac-mcp-shared" ]]; then
    ok "3c: almanac-liveness-refresh.sh wires all four ~/.local/bin HA links"
else
    bad "3c: almanac-liveness-refresh.sh missed ~/.local/bin links: $(ls -la "$LIVE_HOME/.local/bin" 2>&1)"
fi

# ── 4. Honest failure paths (never fake green) ───────────────────────────────
set +e
MISS_OUT="$(ALMANAC_BIN="$TMP/no-such-bin" ALMANAC_INDEX_DB="$CUP_HOME/.almanac/indexes/chump.db" bash scripts/health/almanac_health.sh)"
MISS_RC=$?
set -e
[[ "$MISS_RC" -eq 1 ]] && ok "4a: missing binary exits 1 ($MISS_OUT)" || bad "4a: expected exit 1, got $MISS_RC ($MISS_OUT)"

DEAD_SLIM="$TMP/dead-slim"
make_shared_stub "$DEAD_SLIM/.local/bin/almanac-shared" empty
set +e
DEAD_OUT="$(env -i HOME="$DEAD_SLIM" PATH="/usr/local/bin:/usr/bin:/bin" bash scripts/health/almanac_health.sh)"
DEAD_RC=$?
set -e
[[ "$DEAD_RC" -eq 2 ]] && ok "4b: unreachable shared fallback with no local DB exits 2 ($DEAD_OUT)" || bad "4b: expected exit 2, got $DEAD_RC ($DEAD_OUT)"

STALE_HOME="$TMP/stale"
make_shared_stub "$STALE_HOME/.local/bin/almanac-shared" ok
make_local_reader "$STALE_HOME"
make_db "$STALE_HOME/.almanac-replica/current/indexes/chump.db"
printf '{"exported_at":"%s"}\n' "$OLD_ISO" > "$STALE_HOME/.almanac-replica/current/replica.json"
set +e
STALE_OUT="$(env -i HOME="$STALE_HOME" PATH="/usr/local/bin:/usr/bin:/bin" ALMANAC_HEALTH_STALE_THRESHOLD_S=3600 bash scripts/health/almanac_health.sh)"
STALE_RC=$?
set -e
[[ "$STALE_RC" -eq 3 ]] && ok "4c: stale replica snapshot exits 3 ($STALE_OUT)" || bad "4c: expected exit 3, got $STALE_RC ($STALE_OUT)"

# 4d: almanac-shared + a fresh index, but the local almanac link dangles and no
# host answers. The index cannot be served, so this must not read as healthy.
ORPHAN="$TMP/orphan"
make_shared_stub "$ORPHAN/.local/bin/almanac-shared" empty
make_db "$ORPHAN/.almanac/indexes/chump.db" "$NOW_ISO"
ln -s "$ORPHAN/gone/almanac" "$ORPHAN/.local/bin/almanac"
set +e
ORPHAN_OUT="$(env -i HOME="$ORPHAN" PATH="/usr/local/bin:/usr/bin:/bin" bash scripts/health/almanac_health.sh)"
ORPHAN_RC=$?
set -e
[[ "$ORPHAN_RC" -eq 1 ]] && ok "4d: fresh index with no local reader and no live host exits 1 ($ORPHAN_OUT)" || bad "4d: expected exit 1, got $ORPHAN_RC ($ORPHAN_OUT)"

# 4e: a wrapper that answers with zero hits is not recall either.
ZERO="$TMP/zero"
make_shared_stub "$ZERO/.local/bin/almanac-shared" ok
sed -i.bak 's/ 3 hits / 0 hits /' "$ZERO/.local/bin/almanac-shared"
set +e
ZERO_OUT="$(env -i HOME="$ZERO" PATH="/usr/local/bin:/usr/bin:/bin" bash scripts/health/almanac_health.sh)"
ZERO_RC=$?
set -e
[[ "$ZERO_RC" -eq 2 ]] && ok "4e: zero-hit shared answer exits 2 ($ZERO_OUT)" || bad "4e: expected exit 2, got $ZERO_RC ($ZERO_OUT)"

exit "$FAIL"
