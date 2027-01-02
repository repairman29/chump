#!/usr/bin/env bash
# almanac_health.sh — INFRA-3715 (INFRA-3639 slice)
#
# Standalone health probe for the almanac binary + index: is the binary
# present/executable, does the index have any rows, and is it fresh enough
# to trust. Prints one JSON object to stdout and exits 0 when healthy,
# non-zero when not — so it can be dropped into a cron/launchd check or a
# curator's pre-flight without any state beyond the two paths below.
#
# Usage: scripts/health/almanac_health.sh [--json]
#   --json is accepted for symmetry with other chump health scripts but is
#   the default (and only) output format — the flag is a no-op.
#
# Env overrides (mirrors scripts/setup/refresh-almanac-binary.sh):
#   ALMANAC_BIN                      explicit CLI override; when unset, probes
#                                    almanac-shared (~/.local/bin, PATH), then
#                                    local almanac (~/.local/bin, ~/.cargo/bin,
#                                    ~/Projects/almanac/target/release, PATH)
#   ALMANAC_INDEX_DB                 explicit index DB override; when unset,
#                                    picks the freshest existing chump.db across
#                                    replica, capsule, and ~/.almanac
#   ALMANAC_REPLICA_ROOT             synced replica root (default: $HOME/.almanac-replica)
#   ALMANAC_CAPSULE_HOME             imported capsule dir (default: $HOME/.almanac-capsule)
#   ALMANAC_HOME                     local almanac home (default: $HOME/.almanac)
#   ALMANAC_HEALTH_STALE_THRESHOLD_S default: 86400 (24h)
#
# Exit codes:
#   0 — index_status == "ok"
#   1 — binary missing/not executable
#   2 — index_status == "empty"
#   3 — index_status == "stale"

set -uo pipefail

EXPLICIT_BIN="${ALMANAC_BIN:-}"
EXPLICIT_DB="${ALMANAC_INDEX_DB:-}"
REPLICA_ROOT="${ALMANAC_REPLICA_ROOT:-$HOME/.almanac-replica}"
CAPSULE_HOME="${ALMANAC_CAPSULE_HOME:-$HOME/.almanac-capsule}"
ALMANAC_HOME_DIR="${ALMANAC_HOME:-$HOME/.almanac}"
THRESHOLD_SECONDS="${ALMANAC_HEALTH_STALE_THRESHOLD_S:-86400}"

# Cross-platform ISO-8601 UTC timestamp -> unix epoch (Linux GNU date, macOS BSD date, python3).
iso_to_epoch() {
    local ts="${1:-}" ep=""
    [[ -n "$ts" ]] || { echo 0; return; }
    local norm="${ts:0:19}Z"
    ep="$(date -u -d "$ts" +%s 2>/dev/null || true)"
    if [[ ! "$ep" =~ ^[0-9]+$ || "$ep" -eq 0 ]]; then
        ep="$(date -u -jf "%Y-%m-%dT%H:%M:%SZ" "$norm" +%s 2>/dev/null || true)"
    fi
    if [[ (! "$ep" =~ ^[0-9]+$ || "$ep" -eq 0) ]] && command -v python3 >/dev/null 2>&1; then
        ep="$(python3 -c '
import datetime, sys
s = sys.argv[1].strip()
if s.endswith("Z"):
    s = s[:-1] + "+00:00"
try:
    dt = datetime.datetime.fromisoformat(s)
    if dt.tzinfo is None:
        dt = dt.replace(tzinfo=datetime.timezone.utc)
    print(int(dt.timestamp()))
except Exception:
    print(0)
' "$ts" 2>/dev/null || echo 0)"
    fi
    [[ "$ep" =~ ^[0-9]+$ ]] && echo "$ep" || echo 0
}

file_mtime_epoch() {
    local p="$1"
    stat -c %Y "$p" 2>/dev/null || stat -f %m "$p" 2>/dev/null || echo 0
}

read_replica_exported_at() {
    local rj="$1/replica.json"
    [[ -f "$rj" ]] || return 0
    grep -o '"exported_at" *: *"[^"]*"' "$rj" 2>/dev/null | head -1 | cut -d'"' -f4 || true
}

resolve_bin() {
    if [[ -n "$EXPLICIT_BIN" ]]; then
        printf '%s' "$EXPLICIT_BIN"
        return
    fi
    local c
    for c in \
        "$HOME/.local/bin/almanac-shared" \
        "$(command -v almanac-shared 2>/dev/null || true)" \
        "$HOME/.local/bin/almanac" \
        "$HOME/.cargo/bin/almanac" \
        "$HOME/Projects/almanac/target/release/almanac" \
        "$(command -v almanac 2>/dev/null || true)"; do
        if [[ -n "$c" && -x "$c" ]]; then
            printf '%s' "$c"
            return
        fi
    done
    printf '%s' "$HOME/Projects/almanac/target/release/almanac"
}

ALMANAC_BIN="$(resolve_bin)"
binary_present=false
if [[ -x "$ALMANAC_BIN" ]]; then
    binary_present=true
fi

now_epoch="$(date -u +%s)"
recall_source="local"
active_home="$ALMANAC_HOME_DIR"

if [[ -n "$EXPLICIT_DB" ]]; then
    ALMANAC_INDEX_DB="$EXPLICIT_DB"
    active_home="$(dirname "$(dirname "$ALMANAC_INDEX_DB")")"
else
    # Pick the freshest existing chump.db across replica, capsule, and local home.
    best_db=""
    best_epoch=-1
    best_source="local"
    best_home="$ALMANAC_HOME_DIR"
    for entry in \
        "replica:$REPLICA_ROOT/current" \
        "capsule:$CAPSULE_HOME" \
        "local:$ALMANAC_HOME_DIR"; do
        src="${entry%%:*}"
        hdir="${entry#*:}"
        cand="$hdir/indexes/chump.db"
        [[ -f "$cand" ]] || continue
        exp_ts="$(read_replica_exported_at "$hdir")"
        ep=0
        if [[ -n "$exp_ts" ]]; then
            ep="$(iso_to_epoch "$exp_ts")"
            (( ep > now_epoch )) && ep=0
        fi
        if [[ "$ep" -eq 0 ]]; then
            ep="$(file_mtime_epoch "$cand")"
            (( ep > now_epoch )) && ep="$now_epoch"
        fi
        if [[ "$ep" -gt "$best_epoch" ]]; then
            best_epoch="$ep"
            best_db="$cand"
            best_source="$src"
            best_home="$hdir"
        fi
    done
    ALMANAC_INDEX_DB="${best_db:-$ALMANAC_HOME_DIR/indexes/chump.db}"
    recall_source="$best_source"
    active_home="$best_home"
fi

last_indexed="null"
last_indexed_raw=""
entry_count=0
db_readable=false

if [[ -f "$ALMANAC_INDEX_DB" ]] && command -v sqlite3 >/dev/null 2>&1; then
    if entry_count="$(sqlite3 "$ALMANAC_INDEX_DB" "SELECT COUNT(*) FROM files;" 2>/dev/null)"; then
        db_readable=true
        indexed_at="$(sqlite3 "$ALMANAC_INDEX_DB" "SELECT value FROM meta WHERE key='indexed_at';" 2>/dev/null || true)"
        if [[ -n "$indexed_at" ]]; then
            last_indexed_raw="$indexed_at"
            last_indexed="\"$indexed_at\""
        fi
    fi
fi
entry_count="${entry_count:-0}"
[[ "$entry_count" =~ ^[0-9]+$ ]] || entry_count=0

# Snapshot/standby freshness fallback when chump.db lacks meta.indexed_at
# (e.g., synced replica/capsule with replica.json or standby-sync.log on cuphead).
indexed_epoch=0
if [[ -n "$last_indexed_raw" ]]; then
    indexed_epoch="$(iso_to_epoch "$last_indexed_raw")"
elif [[ "$db_readable" == true && "$entry_count" -gt 0 ]]; then
    exp_ts="$(read_replica_exported_at "$active_home")"
    if [[ -n "$exp_ts" ]]; then
        ep="$(iso_to_epoch "$exp_ts")"
        if [[ "$ep" -gt 0 && "$ep" -le "$now_epoch" ]]; then
            indexed_epoch="$ep"
            last_indexed="\"$exp_ts\""
        fi
    elif [[ -f "$active_home/standby-sync.log" ]] && grep -qE 'result=PARITY|REFRESHED ' "$active_home/standby-sync.log" 2>/dev/null; then
        indexed_epoch="$(file_mtime_epoch "$active_home/standby-sync.log")"
        if [[ "$indexed_epoch" -gt 0 ]]; then
            iso_standby="$(date -u -d "@$indexed_epoch" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -r "$indexed_epoch" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || true)"
            [[ -n "$iso_standby" ]] && last_indexed="\"$iso_standby\""
        fi
    fi
fi

# almanac-shared is only a router: it can answer from an on-disk snapshot solely
# through a local almanac CLI with `replica` support (same search order as its
# find_local). Without one, a fresh chump.db here is NOT recall, so never report
# it as such.
has_local_reader() {
    local c
    for c in "${ALMANAC_LOCAL_BIN:-}" "$(command -v almanac 2>/dev/null || true)" \
        "$HOME/.local/bin/almanac" "$HOME/.cargo/bin/almanac" \
        /opt/homebrew/bin/almanac /usr/local/bin/almanac; do
        [[ -n "$c" && -x "$c" ]] && "$c" replica --help >/dev/null 2>&1 && return 0
    done
    return 1
}

probe_shared_recall() {
    local out
    if command -v timeout >/dev/null 2>&1; then
        out="$(timeout 10 "$ALMANAC_BIN" search-fleet "almanac" --limit 1 2>/dev/null)" || return 1
    else
        out="$("$ALMANAC_BIN" search-fleet "almanac" --limit 1 2>/dev/null)" || return 1
    fi
    # First line is "[fleet:keyword via ...] N hits for ..."; zero hits is not recall.
    grep -qE '(^|[^0-9])[1-9][0-9]* hits' <<<"${out%%$'\n'*}"
}

index_empty=false
[[ "$db_readable" != true || "$entry_count" -eq 0 ]] && index_empty=true
via_shared=false
[[ "$binary_present" == true && -z "$EXPLICIT_DB" && "$(basename "$ALMANAC_BIN")" == "almanac-shared" ]] && via_shared=true

index_status="ok"
if [[ "$index_empty" == true ]] || { [[ "$via_shared" == true ]] && ! has_local_reader; }; then
    # No usable on-disk copy (e.g. slim, a remote-only HA client): only a live
    # answer through the shared wrapper counts as recall.
    if [[ "$via_shared" == true ]] && probe_shared_recall; then
        recall_source="shared"
        last_indexed="\"live-shared\""
    elif [[ "$index_empty" == true ]]; then
        index_status="empty"
    else
        # Index on disk, but no almanac binary able to serve it.
        binary_present=false
    fi
elif [[ "$indexed_epoch" -gt 0 ]]; then
    age=$(( now_epoch - indexed_epoch ))
    if [[ "$age" -gt "$THRESHOLD_SECONDS" ]]; then
        index_status="stale"
    fi
else
    # DB has rows but no indexed_at / replica.json / standby-sync marker —
    # treat as stale rather than ok, since freshness can't be verified.
    index_status="stale"
fi

printf '{"binary_present":%s,"index_status":"%s","last_indexed":%s,"threshold_seconds":%d,"recall_source":"%s"}\n' \
    "$binary_present" "$index_status" "$last_indexed" "$THRESHOLD_SECONDS" "$recall_source"

if [[ "$binary_present" != true ]]; then
    exit 1
fi
case "$index_status" in
    empty) exit 2 ;;
    stale) exit 3 ;;
    *) exit 0 ;;
esac
