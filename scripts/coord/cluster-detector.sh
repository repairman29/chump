#!/usr/bin/env bash
# scripts/coord/cluster-detector.sh — INFRA-1987 (THE FLOOR Phase 1)
#
# Detects CI-failure CLUSTERS: when N≥3 OPEN PRs share the IDENTICAL set
# of failing checks within a trailing 30-min window, that's a TRUNK-RED
# or shared-layer bug — not individual PR bugs. Retrying individuals
# burns CI minutes against a wall.
#
# Today's autopilot retries individual PRs. Cluster detector emits a
# distinct ambient event so the autopilot (and operator) can pivot to
# "find the trunk fix" instead of "retry the same PR."
#
# Phase 1 (this file): DETECTION ONLY. Emits kind=ci_failure_cluster +
# auto-files a META cluster RCA gap. Idempotent (same cluster_id within
# 60min doesn't re-file).
#
# Phase 2 (later gap): adds auto-HOLD on fleet shipping via
# .chump-locks/fleet-hold.txt. Workers will read this and pivot to
# triage/docs work until cluster resolves.
#
# Sharper than wedge-watch.sh's W-AGG (which counts ANY blocked PR).
# Cluster requires IDENTICAL failing-check sets — distinguishes
# "shared bug" from "5 independent flakes."
#
# Usage:
#   scripts/coord/cluster-detector.sh                 # single sweep
#   scripts/coord/cluster-detector.sh --json          # JSON output
#   scripts/coord/cluster-detector.sh --dry-run       # no ambient/gap writes
#
# Env:
#   CHUMP_SKIP_CLUSTER_DETECTOR=1  short-circuits to exit 0
#   CHUMP_CLUSTER_DETECTOR_THRESHOLD  override N (default 3)
#   CHUMP_CLUSTER_DETECTOR_WINDOW_MIN override trailing window (default 30)
#   CHUMP_CLUSTER_DETECTOR_DEDUP_MIN  override dedup window (default 60)
#   CHUMP_AMBIENT_LOG  override ambient.jsonl path (tests)
#
# Bypass: CHUMP_SKIP_CLUSTER_DETECTOR=1

set -uo pipefail

# ── Config ────────────────────────────────────────────────────────────────────
REPO_ROOT="${CHUMP_REPO:-${CHUMP_REPO_ROOT:-$(git rev-parse --show-toplevel 2>/dev/null || pwd)}}"
THRESHOLD="${CHUMP_CLUSTER_DETECTOR_THRESHOLD:-3}"
WINDOW_MIN="${CHUMP_CLUSTER_DETECTOR_WINDOW_MIN:-30}"
DEDUP_MIN="${CHUMP_CLUSTER_DETECTOR_DEDUP_MIN:-60}"
AMBIENT="${CHUMP_AMBIENT_LOG:-$REPO_ROOT/.chump-locks/ambient.jsonl}"
STATE_FILE="$REPO_ROOT/.chump-locks/cluster-detector-state.json"
# INFRA-2025: in-flight marker written by recovery-queue-service during drop-window
IN_FLIGHT_FLAG="${CHUMP_RECOVERY_IN_FLIGHT_FLAG:-$REPO_ROOT/.chump-locks/recovery-cycle-in-flight.flag}"
# INFRA-2012: path to blame-bot (can be overridden in tests)
BLAME_BOT="${CHUMP_BLAME_BOT_PATH:-$(dirname "${BASH_SOURCE[0]}")/blame-bot.sh}"
FORMAT=text
DRY_RUN=0

while [[ $# -gt 0 ]]; do
    case "$1" in
        --json)    FORMAT=json; shift ;;
        --dry-run) DRY_RUN=1; shift ;;
        --help|-h)
            sed -n '2,30p' "$0"
            exit 0
            ;;
        *) shift ;;
    esac
done

# ── Bypass ────────────────────────────────────────────────────────────────────
if [[ "${CHUMP_SKIP_CLUSTER_DETECTOR:-0}" == "1" ]]; then
    [[ "$FORMAT" == "json" ]] && echo '{"status":"skipped"}' || echo "cluster-detector: skipped (env bypass)"
    exit 0
fi

mkdir -p "$REPO_ROOT/.chump-locks" 2>/dev/null || true

# ── INFRA-2009: silent-noop guard ─────────────────────────────────────────────
# Emits kind=daemon_silent_noop if main work body is skipped on non-empty input.
# shellcheck source=scripts/coord/lib/silent-noop-guard.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/silent-noop-guard.sh"
_sng_install_guard "cluster_detector" "$AMBIENT"

# ── INFRA-2025: defer scan during recovery-queue drop-window ──────────────────
# recovery-queue-service.sh drops required_status_checks during its cycle;
# all PRs appear "passing" in that window. Scanning now would mis-classify
# recovered PRs as clean clusters. Skip this tick and try next invocation.
if [[ -f "$IN_FLIGHT_FLAG" ]]; then
    if [[ "$DRY_RUN" == "1" ]]; then
        echo "[dry-run] would emit: cluster_detection_deferred_for_recovery" >&2
    else
        printf '{"ts":"%s","kind":"cluster_detection_deferred_for_recovery","source":"cluster_detector","reason":"recovery_cycle_in_flight"}\n' \
            "$(date -u +%Y-%m-%dT%H:%M:%SZ)" >> "$AMBIENT" 2>/dev/null || true
    fi
    [[ "$FORMAT" == "json" ]] && echo '{"status":"deferred","reason":"recovery_cycle_in_flight"}' \
        || echo "cluster-detector: deferred (recovery cycle in flight — will retry next tick)"
    exit 0
fi

# ── Helpers ───────────────────────────────────────────────────────────────────
_ts() { date -u +%Y-%m-%dT%H:%M:%SZ; }

# Emit ambient event (atomic append). Skipped if --dry-run.
_emit() {
    local kind="$1"; shift
    [[ "$DRY_RUN" == "1" ]] && { echo "[dry-run] would emit: $kind $*" >&2; return; }
    local extra=""
    for kv in "$@"; do
        extra+=",${kv}"
    done
    printf '{"ts":"%s","kind":"%s","source":"cluster_detector"%s}\n' \
        "$(_ts)" "$kind" "$extra" >> "$AMBIENT" 2>/dev/null || true
}

# Like _emit but takes a single pre-built extra-fields string (no loop overhead).
# Used when the caller constructs the JSON fragment directly.
_emit_raw() {
    local kind="$1"
    local fields="${2:-}"
    [[ "$DRY_RUN" == "1" ]] && { echo "[dry-run] would emit: $kind $fields" >&2; return; }
    local extra=""
    [[ -n "$fields" ]] && extra=",$fields"
    printf '{"ts":"%s","kind":"%s","source":"cluster_detector"%s}\n' \
        "$(_ts)" "$kind" "$extra" >> "$AMBIENT" 2>/dev/null || true
}

# ── Load dedup state ──────────────────────────────────────────────────────────
# State format:
#   { "clusters": { "<cluster_id>": {"first_seen":"<ts>","last_seen":"<ts>","gap_id":"META-NNN","pr_numbers":[…]} } }
_load_state() {
    if [[ -f "$STATE_FILE" ]]; then
        cat "$STATE_FILE"
    else
        echo '{"clusters":{}}'
    fi
}

_save_state() {
    [[ "$DRY_RUN" == "1" ]] && return
    echo "$1" > "$STATE_FILE.tmp" && mv "$STATE_FILE.tmp" "$STATE_FILE"
}

# ── INFRA-2012: Fetch suspect commits from blame-bot ─────────────────────────
# Calls blame-bot.sh --json and returns sorted, deduped suspect SHAs.
# Returns empty string if blame-bot is unavailable or finds no suspects.
# Env override: CHUMP_BLAME_BOT_SUSPECTS_CSV (test injection).
_fetch_blame_suspects() {
    # Test injection path: bypass real blame-bot entirely
    if [[ -n "${CHUMP_BLAME_BOT_SUSPECTS_CSV:-}" ]]; then
        echo "$CHUMP_BLAME_BOT_SUSPECTS_CSV"
        return
    fi

    [[ ! -x "$BLAME_BOT" ]] && return
    local out
    out="$(CHUMP_AMBIENT_LOG="$AMBIENT" CHUMP_REPO="$REPO_ROOT" \
        bash "$BLAME_BOT" --json 2>/dev/null)" || return

    # Extract suspect_commits list from JSON output
    echo "$out" | python3 -c '
import json, sys
try:
    d = json.load(sys.stdin)
except Exception:
    sys.exit(0)
suspects = d.get("suspect_commits", [])
if suspects:
    print(",".join(sorted(s for s in suspects if s)))
' 2>/dev/null || true
}

# ── INFRA-2012: Build suspect-commit cluster entries ─────────────────────────
# For each BLOCKED PR (any failing checks), assign the shared suspect-commit
# cluster ID (sha256 of sorted suspect SHAs). Returns same JSON shape as
# _fetch_blocked_with_failures but with cluster_type=suspect_commit.
# Output: one JSON object per PR (only if suspect SHAs were found).
_fetch_blocked_for_suspect_clustering() {
    local suspects_csv="$1"
    [[ -z "$suspects_csv" ]] && return

    gh pr list --state open \
        --json number,mergeStateStatus,statusCheckRollup \
        --limit 50 2>/dev/null | python3 -c '
import json, sys, hashlib
try:
    prs = json.load(sys.stdin)
except Exception:
    sys.exit(0)

suspects_csv = "'"$suspects_csv"'"
suspects = sorted(s for s in suspects_csv.split(",") if s)
if not suspects:
    sys.exit(0)

# Cluster ID for this suspect set: sha256(sorted-suspects)
cluster_id = hashlib.sha256(",".join(suspects).encode()).hexdigest()[:12]

for p in prs:
    if p.get("mergeStateStatus") != "BLOCKED":
        continue
    # Any failing checks at all — we cluster on suspect, not check-name
    fails = [
        (c.get("name") or c.get("context") or "").strip()
        for c in p.get("statusCheckRollup", [])
        if c.get("conclusion") == "FAILURE"
    ]
    fails = [f for f in fails if f]
    if not fails:
        continue
    print(json.dumps({
        "pr": p["number"],
        "fails": sorted(set(fails)),
        "cluster_id": cluster_id,
        "cluster_type": "suspect_commit",
        "suspect_commits": suspects,
    }))
' 2>/dev/null
}

# ── Fetch BLOCKED PRs + their failing-check sets ──────────────────────────────
# Try cache first (INFRA-1081), fall back to live gh api on miss.
# Output: one JSON object per PR with {number, failing_checks:[sorted_names]}
_fetch_blocked_with_failures() {
    # Use live gh — the cache helpers don't expose statusCheckRollup detail
    # in a convenient shape for this lookup. (Cache extension can come later.)
    gh pr list --state open \
        --json number,mergeStateStatus,statusCheckRollup \
        --limit 50 2>/dev/null | python3 -c '
import json, sys, hashlib
try:
    prs = json.load(sys.stdin)
except Exception:
    sys.exit(0)

for p in prs:
    if p.get("mergeStateStatus") != "BLOCKED":
        continue
    fails = sorted(set(
        (c.get("name") or c.get("context") or "").strip()
        for c in p.get("statusCheckRollup", [])
        if c.get("conclusion") == "FAILURE"
    ))
    fails = [f for f in fails if f]
    if not fails:
        continue
    # Cluster ID = first 12 hex chars of sha256(sorted-checks-csv).
    cluster_id = hashlib.sha256(",".join(fails).encode()).hexdigest()[:12]
    print(json.dumps({
        "pr": p["number"],
        "fails": fails,
        "cluster_id": cluster_id,
    }))
' 2>/dev/null
}

# ── Detect clusters ───────────────────────────────────────────────────────────
# Two-pass detection (INFRA-2012):
#   Pass 1 (fast): group by IDENTICAL failing-check set (sha256 of sorted names)
#   Pass 2 (blame): group by SHARED SUSPECT COMMIT from blame-bot
# Fire if any group in either pass has >= THRESHOLD entries.
# Output: one JSON cluster object per qualifying group.
_detect() {
    # Pass 1: identical-checks clustering (original INFRA-1987 heuristic)
    local pr_data; pr_data="$(_fetch_blocked_with_failures)"

    # Pass 2: INFRA-2012 suspect-commit clustering
    local suspects_csv; suspects_csv="$(_fetch_blame_suspects)"
    local suspect_pr_data=""
    if [[ -n "$suspects_csv" ]]; then
        suspect_pr_data="$(_fetch_blocked_for_suspect_clustering "$suspects_csv")"
    fi

    # Merge both passes; deduplicate cluster_ids across passes (same ID wins once)
    local combined
    combined="$(printf '%s\n%s\n' "$pr_data" "$suspect_pr_data" | grep -v '^$' || true)"
    [[ -z "$combined" ]] && return 0

    echo "$combined" | python3 -c '
import json, sys, hashlib
from collections import defaultdict
THRESHOLD = int("'"$THRESHOLD"'")

# Track per-cluster_id: prs list, representative fields
buckets = defaultdict(set)
fails_by_id = {}
type_by_id = {}
suspects_by_id = {}

for line in sys.stdin:
    line = line.strip()
    if not line:
        continue
    try:
        e = json.loads(line)
    except Exception:
        continue
    cid = e["cluster_id"]
    buckets[cid].add(e["pr"])
    # Keep fails from first entry seen for this cluster_id
    if cid not in fails_by_id:
        fails_by_id[cid] = e.get("fails", [])
    # suspect_commit clusters carry explicit type; check-set clusters default
    if cid not in type_by_id:
        type_by_id[cid] = e.get("cluster_type", "identical_checks")
    if "suspect_commits" in e and cid not in suspects_by_id:
        suspects_by_id[cid] = e["suspect_commits"]

for cid, prs in buckets.items():
    if len(prs) >= THRESHOLD:
        obj = {
            "cluster_id": cid,
            "pr_numbers": sorted(prs),
            "failing_checks": fails_by_id.get(cid, []),
            "cluster_type": type_by_id.get(cid, "identical_checks"),
            "count": len(prs),
        }
        if cid in suspects_by_id:
            obj["suspect_commits"] = suspects_by_id[cid]
        print(json.dumps(obj))
'
}

# ── File META cluster RCA gap (idempotent via state file) ─────────────────────
# If already filed in this dedup window, only update state's last_seen + PRs.
# Args: cluster_id pr_csv checks_csv count cluster_type [suspect_commits_csv]
_file_or_update_cluster_gap() {
    local cluster_id="$1"
    local pr_csv="$2"
    local checks_csv="$3"
    local count="$4"
    local cluster_type="${5:-identical_checks}"
    local suspect_commits_csv="${6:-}"
    local state; state="$(_load_state)"

    local existing_gap
    existing_gap="$(echo "$state" | python3 -c '
import json, sys
try:
    s = json.load(sys.stdin)
except Exception:
    print("")
    sys.exit(0)
cid = "'"$cluster_id"'"
c = s.get("clusters", {}).get(cid)
if c:
    print(c.get("gap_id", ""))
' 2>/dev/null)"

    if [[ -n "$existing_gap" && "$existing_gap" != "null" ]]; then
        # Already filed — just update last_seen
        local new_state
        new_state="$(echo "$state" | python3 -c '
import json, sys
try:
    s = json.load(sys.stdin)
except Exception:
    s = {"clusters": {}}
cid = "'"$cluster_id"'"
ts = "'"$(_ts)"'"
prs = "'"$pr_csv"'".split(",")
s.setdefault("clusters", {})[cid]["last_seen"] = ts
s["clusters"][cid]["pr_numbers"] = prs
print(json.dumps(s))
')"
        _save_state "$new_state"
        echo "[update] cluster $cluster_id → existing gap $existing_gap (PRs: $pr_csv)" >&2
        return 0
    fi

    # File new META gap (idempotent: chump gap reserve with similarity bypass)
    # Title varies by cluster type so the RCA gap is self-describing.
    local title
    if [[ "$cluster_type" == "suspect_commit" ]]; then
        title="CLUSTER RCA: $count PRs blocked — shared suspect commit [$suspect_commits_csv] (cluster $cluster_id)"
    else
        title="CLUSTER RCA: $count PRs blocked on [$checks_csv] (cluster $cluster_id)"
    fi
    local gap_id="UNFILED"
    if [[ "$DRY_RUN" != "1" ]]; then
        gap_id="$(CHUMP_ALLOW_STALE_DESTRUCTIVE=1 \
            chump gap reserve --domain META \
                --title "$title" --priority P1 --effort s \
                --acceptance-criteria "Investigate and identify the root cause of the shared blocker|Apply fix and verify all blocked PRs can proceed|Close gap when resolved" \
                --force-duplicate 2>/dev/null | tail -1)"
        gap_id="${gap_id:-UNFILED}"
    fi

    # Update state
    local new_state
    new_state="$(echo "$state" | python3 -c '
import json, sys
try:
    s = json.load(sys.stdin)
except Exception:
    s = {"clusters": {}}
cid = "'"$cluster_id"'"
ts = "'"$(_ts)"'"
prs = "'"$pr_csv"'".split(",")
s.setdefault("clusters", {})[cid] = {
    "first_seen": ts,
    "last_seen": ts,
    "gap_id": "'"$gap_id"'",
    "pr_numbers": prs,
    "cluster_type": "'"$cluster_type"'",
}
print(json.dumps(s))
')"
    _save_state "$new_state"
    echo "[file] cluster $cluster_id (type=$cluster_type) → new gap $gap_id (PRs: $pr_csv)" >&2

    # Emit ci_failure_cluster with cluster_type field (INFRA-2012)
    local extra_fields="\"cluster_id\":\"$cluster_id\",\"pr_numbers\":\"$pr_csv\",\"failing_checks\":\"$checks_csv\",\"count\":$count,\"gap_id\":\"$gap_id\",\"cluster_type\":\"$cluster_type\""
    if [[ -n "$suspect_commits_csv" ]]; then
        extra_fields="$extra_fields,\"suspect_commits\":\"$suspect_commits_csv\""
    fi
    _emit_raw "ci_failure_cluster" "$extra_fields"

    # INFRA-2004: write fleet-hold.txt so workers can pivot to triage.
    # Idempotent — re-writing same content on each fire is a no-op for
    # the worker contract (workers just check existence + read latest).
    _write_fleet_hold "$cluster_id" "$pr_csv" "$checks_csv" "$count" "$gap_id" "$cluster_type"
}

# INFRA-2004: write the fleet-hold file. Worker contract:
#   - File exists → fleet is on HOLD; new claims should pivot to triage
#   - File absent → normal operations
# Format is a single JSON object so workers can `jq` it.
# INFRA-2012: now includes cluster_type field.
_write_fleet_hold() {
    local cluster_id="$1"
    local pr_csv="$2"
    local checks_csv="$3"
    local count="$4"
    local gap_id="$5"
    local cluster_type="${6:-identical_checks}"
    [[ "$DRY_RUN" == "1" ]] && return
    local hold_file="$REPO_ROOT/.chump-locks/fleet-hold.txt"
    cat > "${hold_file}.tmp" <<HOLD
{
  "active": true,
  "cluster_id": "$cluster_id",
  "cluster_type": "$cluster_type",
  "since": "$(_ts)",
  "reason": "ci_failure_cluster",
  "pr_numbers": "$pr_csv",
  "failing_checks": "$checks_csv",
  "count": $count,
  "rca_gap": "$gap_id",
  "advisory": "Workers: pivot to triage/docs work until cluster resolves. Run 'chump fleet hold-check' for status."
}
HOLD
    mv "${hold_file}.tmp" "$hold_file"
}

# ── Detect resolved clusters (no longer firing) ───────────────────────────────
# If a cluster_id is in state but did NOT appear in this sweep, emit
# kind=ci_failure_cluster_resolved + prune from state.
_detect_resolved() {
    local current_ids="$1"
    local state; state="$(_load_state)"

    local resolved
    resolved="$(echo "$state" | python3 -c '
import json, sys
try:
    s = json.load(sys.stdin)
except Exception:
    sys.exit(0)
current = set("'"$current_ids"'".split())
for cid in list(s.get("clusters", {}).keys()):
    if cid not in current:
        c = s["clusters"][cid]
        print(json.dumps({"cluster_id": cid, "gap_id": c.get("gap_id","")}))
')"

    [[ -z "$resolved" ]] && return 0

    echo "$resolved" | while IFS= read -r line; do
        [[ -z "$line" ]] && continue
        local cid gap
        cid="$(echo "$line" | python3 -c 'import json,sys; print(json.load(sys.stdin)["cluster_id"])' 2>/dev/null)"
        gap="$(echo "$line" | python3 -c 'import json,sys; print(json.load(sys.stdin)["gap_id"])' 2>/dev/null)"
        _emit "ci_failure_cluster_resolved" \
            "\"cluster_id\":\"$cid\"" \
            "\"gap_id\":\"$gap\""
        echo "[resolved] cluster $cid (gap $gap)" >&2
    done

    # Prune resolved from state
    local new_state
    new_state="$(echo "$state" | python3 -c '
import json, sys
try:
    s = json.load(sys.stdin)
except Exception:
    print("{}"); sys.exit(0)
current = set("'"$current_ids"'".split())
clusters = s.get("clusters", {})
s["clusters"] = {k: v for k, v in clusters.items() if k in current}
print(json.dumps(s))
')"
    _save_state "$new_state"

    # INFRA-2004: if state now has zero active clusters, remove fleet-hold.txt
    # so workers resume normal operations.
    if [[ "$DRY_RUN" != "1" ]]; then
        local remaining
        remaining="$(echo "$new_state" | python3 -c 'import json,sys; print(len(json.load(sys.stdin).get("clusters",{})))' 2>/dev/null || echo 1)"
        if [[ "$remaining" == "0" ]]; then
            local hold_file="$REPO_ROOT/.chump-locks/fleet-hold.txt"
            if [[ -f "$hold_file" ]]; then
                rm -f "$hold_file"
                echo "[hold-clear] all clusters resolved → removed $hold_file" >&2
            fi
        fi
    fi
}

# ── Main sweep ────────────────────────────────────────────────────────────────
DETECTED="$(_detect)"
CURRENT_IDS=""

if [[ -n "$DETECTED" ]]; then
    _SNG_HAD_INPUT=1   # INFRA-2009: non-empty cluster data → guard expects main work
    while IFS= read -r line; do
        [[ -z "$line" ]] && continue
        # Parse the cluster info (INFRA-2012: also extract cluster_type + suspect_commits)
        cid="$(echo "$line" | python3 -c 'import json,sys; print(json.load(sys.stdin)["cluster_id"])' 2>/dev/null)"
        pr_csv="$(echo "$line" | python3 -c 'import json,sys; print(",".join(map(str,json.load(sys.stdin)["pr_numbers"])))' 2>/dev/null)"
        checks_csv="$(echo "$line" | python3 -c 'import json,sys; print("|".join(json.load(sys.stdin)["failing_checks"]))' 2>/dev/null)"
        count="$(echo "$line" | python3 -c 'import json,sys; print(json.load(sys.stdin)["count"])' 2>/dev/null)"
        cluster_type="$(echo "$line" | python3 -c 'import json,sys; print(json.load(sys.stdin).get("cluster_type","identical_checks"))' 2>/dev/null)"
        suspect_commits_csv="$(echo "$line" | python3 -c 'import json,sys; d=json.load(sys.stdin); print(",".join(d.get("suspect_commits",[])))' 2>/dev/null)"
        CURRENT_IDS+="$cid "
        _file_or_update_cluster_gap "$cid" "$pr_csv" "$checks_csv" "$count" "$cluster_type" "$suspect_commits_csv"
    done <<<"$DETECTED"
    _sng_mark_done     # INFRA-2009: main work body executed
fi

# Detect resolutions (clusters no longer firing)
_detect_resolved "$(echo "$CURRENT_IDS" | xargs)"

# ── Report ────────────────────────────────────────────────────────────────────
if [[ "$FORMAT" == "json" ]]; then
    if [[ -z "$DETECTED" ]]; then
        echo '{"status":"clean","clusters":[]}'
    else
        echo "$DETECTED" | python3 -c '
import json, sys
out = {"status":"detected", "clusters": []}
for line in sys.stdin:
    line = line.strip()
    if not line: continue
    try: out["clusters"].append(json.loads(line))
    except: pass
print(json.dumps(out))
'
    fi
else
    if [[ -z "$DETECTED" ]]; then
        echo "cluster-detector: clean (no clusters of $THRESHOLD+ PRs with identical failing checks)"
    else
        echo "cluster-detector: $(echo "$DETECTED" | wc -l | xargs) cluster(s) detected"
        echo "$DETECTED" | python3 -c '
import json, sys
for line in sys.stdin:
    line = line.strip()
    if not line: continue
    try:
        e = json.loads(line)
        print(f"  - {e[\"cluster_id\"]}: {e[\"count\"]} PRs {e[\"pr_numbers\"]} failing [{\", \".join(e[\"failing_checks\"])}]")
    except: pass
'
    fi
fi

exit 0
