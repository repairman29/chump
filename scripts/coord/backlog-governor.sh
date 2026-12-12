#!/usr/bin/env bash
# backlog-governor.sh — INFRA-8175 (NODE-SHIPS)
#
# Autonomous backlog governor organ:
#   1. Computes open gap counts by priority (P0..P3) and 24h net burn
#      (net_burn_24h = shipped_24h - filed_24h) from state.db.
#   2. Detects wedges (starved P0/P1 tiers, stale in_progress claims, expired
#      .chump-locks/claim-*.json leases).
#   3. Under --apply (or CHUMP_BACKLOG_GOVERNOR_APPLY=1), heals expired leases
#      and resets stale in_progress claims to open.
#   4. Stays silent (never pages the operator) when net-burn-positive.
#   5. Emits kind=backlog_governor_tick to .chump-locks/ambient.jsonl.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="${REPO_ROOT:-${CHUMP_REPO_ROOT:-$(cd "$SCRIPT_DIR/../.." && pwd)}}"
LOCKS_DIR="${CHUMP_LOCKS_DIR:-$REPO_ROOT/.chump-locks}"
AMBIENT_LOG="${CHUMP_AMBIENT_LOG:-$LOCKS_DIR/ambient.jsonl}"
STATE_DB="${CHUMP_STATE_DB:-$LOCKS_DIR/state.db}"
if [[ ! -f "$STATE_DB" && -f "${HOME:-}/.chump/state.db" ]]; then
  STATE_DB="${HOME}/.chump/state.db"
fi
if [[ -f "$REPO_ROOT/scripts/lib/store-api-client.sh" ]]; then
  # shellcheck source=../lib/store-api-client.sh
  source "$REPO_ROOT/scripts/lib/store-api-client.sh"
fi

APPLY="${CHUMP_BACKLOG_GOVERNOR_APPLY:-0}"
DRY_RUN=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --apply) APPLY=1; shift ;;
    --dry-run) DRY_RUN=1; shift ;;
    --json) shift ;;
    *) shift ;;
  esac
done

STALE_SECS="${CHUMP_BACKLOG_STALE_LEASE_SECS:-7200}"
NOW_ISO="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
STORE_API_TMP=""
if [[ -n "${CHUMP_STORE_API_URL:-}" ]] && declare -F chump_store_query_gaps >/dev/null 2>&1; then
  STORE_API_TMP="$(mktemp "${TMPDIR:-/tmp}/chump-bg-store.XXXXXX")"
  trap '[[ -n "${STORE_API_TMP:-}" ]] && rm -f "$STORE_API_TMP"' EXIT
  if ! chump_store_query_gaps --order id >"$STORE_API_TMP" 2>/dev/null; then
    rm -f "$STORE_API_TMP"
    STORE_API_TMP=""
  fi
fi

TICK_JSON="$(python3 - "$STATE_DB" "$LOCKS_DIR" "$APPLY" "$DRY_RUN" "$STALE_SECS" "$NOW_ISO" "${STORE_API_TMP:-}" <<'PY'
import datetime, glob, json, os, sqlite3, sys, time

state_db, locks_dir, apply_flag, dry_run_flag, stale_secs, now_iso, store_api_tmp = (
    sys.argv[1],
    sys.argv[2],
    int(sys.argv[3]) == 1,
    int(sys.argv[4]) == 1,
    int(sys.argv[5]),
    sys.argv[6],
    sys.argv[7] if len(sys.argv) > 7 else "",
)

now_ts = time.time()
cut_dt = datetime.datetime.now(datetime.timezone.utc) - datetime.timedelta(hours=24)
cut_iso = cut_dt.strftime("%Y-%m-%dT%H:%M:%SZ")
cut_sql = cut_dt.strftime("%Y-%m-%d %H:%M:%S")
stale_cut_dt = datetime.datetime.now(datetime.timezone.utc) - datetime.timedelta(seconds=stale_secs)
stale_cut_iso = stale_cut_dt.strftime("%Y-%m-%dT%H:%M:%SZ")

open_counts = {"P0": 0, "P1": 0, "P2": 0, "P3": 0}
in_progress_counts = {"P0": 0, "P1": 0, "P2": 0, "P3": 0}
filed_24h = 0
shipped_24h = 0
wedges = []
healed_leases = 0

# 1. Inspect and optionally reap expired claim-*.json leases in locks_dir
active_leased_gaps = set()
if os.path.isdir(locks_dir):
    for lpath in sorted(glob.glob(os.path.join(locks_dir, "claim-*.json"))):
        try:
            with open(lpath, "r", encoding="utf-8") as fh:
                ldata = json.load(fh)
        except Exception:
            ldata = {}
        gap_id = str(ldata.get("gap_id") or ldata.get("gap") or "")
        exp = str(ldata.get("expires_at") or "")
        hb = str(ldata.get("heartbeat_at") or ldata.get("claimed_at") or "")
        mtime = os.path.getmtime(lpath)
        is_expired = False
        if exp and exp < now_iso:
            is_expired = True
        elif hb and hb < stale_cut_iso:
            is_expired = True
        elif (now_ts - mtime) > stale_secs:
            is_expired = True

        if is_expired:
            wedges.append(f"expired_lease:{os.path.basename(lpath)}")
            if apply_flag and not dry_run_flag:
                try:
                    os.remove(lpath)
                    healed_leases += 1
                except OSError:
                    pass
        elif gap_id:
            active_leased_gaps.add(gap_id)

# 2. Query store-over-API (RESILIENT-1700) or state.db for open priorities, 24h filed vs shipped, and stale in_progress claims
if store_api_tmp and os.path.isfile(store_api_tmp):
    try:
        with open(store_api_tmp, "r", encoding="utf-8") as fh:
            api_gaps = json.load(fh)
        if isinstance(api_gaps, list):
            for g in api_gaps:
                if not isinstance(g, dict):
                    continue
                prio = str(g.get("priority") or "P2").upper()
                st = str(g.get("status") or "open").lower()
                p = prio if prio in open_counts else "P2"
                if st in ("open", "in_progress", "claimed"):
                    open_counts[p] += 1
                    if st in ("in_progress", "claimed"):
                        in_progress_counts[p] += 1
                        gid_s = str(g.get("id") or "")
                        gts_s = str(g.get("created_at") or "")
                        if gid_s and gid_s not in active_leased_gaps and (not gts_s or gts_s < stale_cut_iso):
                            wedges.append(f"stale_in_progress:{gid_s}")
                created_val = g.get("created_at")
                if isinstance(created_val, (int, float)) and created_val >= cut_dt.timestamp():
                    filed_24h += 1
                elif isinstance(created_val, str) and (created_val >= cut_iso or created_val >= cut_sql):
                    filed_24h += 1
                if st in ("done", "closed", "shipped"):
                    closed_d = str(g.get("closed_date") or "")
                    if closed_d and (closed_d >= cut_iso[:10] or closed_d >= cut_sql):
                        shipped_24h += 1
    except Exception as exc:
        wedges.append(f"store_api_error:{type(exc).__name__}")
elif os.path.isfile(state_db):
    try:
        conn = sqlite3.connect(state_db, timeout=5.0)
        cur = conn.cursor()
        cur.execute("PRAGMA table_info(gaps)")
        cols = {row[1] for row in cur.fetchall()}
        if "status" in cols and "priority" in cols:
            cur.execute(
                "SELECT UPPER(COALESCE(priority, 'P2')), LOWER(COALESCE(status, 'open')), COUNT(*) "
                "FROM gaps WHERE LOWER(COALESCE(status, 'open')) IN ('open', 'in_progress', 'claimed') "
                "GROUP BY 1, 2"
            )
            for prio, st, cnt in cur.fetchall():
                p = prio if prio in open_counts else "P2"
                open_counts[p] += int(cnt)
                if st in ("in_progress", "claimed"):
                    in_progress_counts[p] += int(cnt)

            created_col = "created_at" if "created_at" in cols else ("opened_date" if "opened_date" in cols else None)
            if created_col:
                cur.execute(
                    f"SELECT COUNT(*) FROM gaps WHERE {created_col} >= ? OR {created_col} >= ?",
                    (cut_iso, cut_sql),
                )
                filed_24h = int(cur.fetchone()[0] or 0)

            ship_cols = [c for c in ("completed_at", "shipped_at", "closed_at", "closed_date", "updated_at", "created_at") if c in cols]
            if ship_cols:
                coalesce_expr = ship_cols[0] if len(ship_cols) == 1 else f"COALESCE({', '.join(ship_cols)})"
                cur.execute(
                    f"SELECT COUNT(*) FROM gaps WHERE LOWER(status) IN ('done', 'closed', 'shipped') AND ({coalesce_expr} >= ? OR {coalesce_expr} >= ?)",
                    (cut_iso, cut_sql),
                )
                shipped_24h = int(cur.fetchone()[0] or 0)

            # Detect stale in_progress claims without an active lease
            id_col = "id" if "id" in cols else ("gap_id" if "gap_id" in cols else None)
            ts_col = "updated_at" if "updated_at" in cols else ("claimed_at" if "claimed_at" in cols else created_col)
            if id_col:
                ts_expr = ts_col if ts_col else "''"
                cur.execute(
                    f"SELECT {id_col}, {ts_expr} FROM gaps WHERE LOWER(status) IN ('in_progress', 'claimed')"
                )
                stale_ids = []
                for gid, gts in cur.fetchall():
                    gid_s = str(gid or "")
                    gts_s = str(gts or "")
                    if gid_s not in active_leased_gaps and (not gts_s or gts_s < stale_cut_iso):
                        wedges.append(f"stale_in_progress:{gid_s}")
                        stale_ids.append(gid_s)
                if stale_ids and apply_flag and not dry_run_flag:
                    for sid in stale_ids:
                        cur.execute(f"UPDATE gaps SET status = 'open' WHERE {id_col} = ?", (sid,))
                        healed_leases += 1
                    conn.commit()
        conn.close()
    except Exception as exc:
        wedges.append(f"state_db_error:{type(exc).__name__}")

# 3. Collapse-keeper (INFRA-8175): (A) advance-filed "(<PARENT> slice)" gaps, (B) recurring
#    runtime-dup alerts. state.db only; every changed row is backed up for reversal.
collapsed_slices = 0
collapsed_dups = 0
reopened_parents = 0
P0_SPINE = {"INFRA-8178", "INFRA-8114", "INFRA-8174", "INFRA-8176", "INFRA-8177"}
if os.path.isfile(state_db) and not store_api_tmp:
    try:
        import re
        conn = sqlite3.connect(state_db, timeout=5.0)
        cur = conn.cursor()
        cur.execute("PRAGMA table_info(gaps)")
        gcols = {row[1] for row in cur.fetchall()}
        if {"id", "title", "status", "notes"} <= gcols:
            cur.execute("SELECT id, LOWER(COALESCE(status,'')) FROM gaps")
            status_of = {r[0]: r[1] for r in cur.fetchall()}
            cur.execute("SELECT id, title, COALESCE(priority,'') FROM gaps WHERE LOWER(status)='open'")
            rows = cur.fetchall()
            slice_re = re.compile(r"\(([A-Z][A-Z0-9-]*-\d+) slice\)\s*$")
            parents_referenced = set()
            slices = []
            for gid, title, prio in rows:
                m = slice_re.search(title or "")
                if m:
                    slices.append((gid, m.group(1)))
                    parents_referenced.add(m.group(1))
            todo = [(gid, par) for gid, par in slices
                    if gid not in P0_SPINE and gid not in parents_referenced
                    and par in status_of and par != gid]
            dups = []
            groups = {}
            for gid, title, prio in rows:
                t = re.sub(r"\d+", "N", title or "")
                if t.startswith("RESILIENT: PR cluster stuck"):
                    groups.setdefault(t, []).append(gid)
            for ids in groups.values():
                ids.sort(key=lambda x: (len(x), x))
                for extra in ids[1:]:
                    if extra not in P0_SPINE:
                        dups.append((extra, ids[0]))
            if (todo or dups) and apply_flag and not dry_run_flag:
                cur.execute("CREATE TABLE IF NOT EXISTS _backlog_governor_backup "
                            "(id TEXT, old_status TEXT, old_notes TEXT, kind TEXT, ts TEXT)")
                def _bk(gid, kind):
                    cur.execute("INSERT INTO _backlog_governor_backup SELECT id, status, notes, ?, ? FROM gaps WHERE id=?",
                                (kind, now_iso, gid))
                for gid, par in todo:
                    _bk(gid, "slice")
                    cur.execute("UPDATE gaps SET status='superseded', notes=COALESCE(notes,'')||? WHERE id=?",
                                (f"\n[{now_iso}] superseded by {par} (backlog-governor slice collapse; re-slice at claim time)", gid))
                    collapsed_slices += 1
                    if status_of.get(par) == "decomposed":
                        _bk(par, "reopen")
                        cur.execute("UPDATE gaps SET status='open' WHERE id=? AND LOWER(status)='decomposed'", (par,))
                        status_of[par] = "open"
                        reopened_parents += 1
                for gid, keep in dups:
                    _bk(gid, "dup")
                    cur.execute("UPDATE gaps SET status='superseded', notes=COALESCE(notes,'')||? WHERE id=?",
                                (f"\n[{now_iso}] superseded by {keep} (backlog-governor runtime-dup collapse)", gid))
                    collapsed_dups += 1
                conn.commit()
            elif todo or dups:
                wedges.append(f"collapsible:{len(todo)}_slices_{len(dups)}_dups")
        conn.close()
    except Exception as exc:
        wedges.append(f"collapse_error:{type(exc).__name__}")

if open_counts["P0"] > 0 and in_progress_counts["P0"] == 0:
    wedges.append("starved_tier:P0")
if open_counts["P1"] > 0 and in_progress_counts["P0"] == 0 and in_progress_counts["P1"] == 0 and (in_progress_counts["P2"] + in_progress_counts["P3"]) > 0:
    wedges.append("priority_inversion:P2_P3_active_while_P1_waiting")

open_total = sum(open_counts.values())
net_burn_24h = shipped_24h - filed_24h
burn_state = "net_burn_positive" if net_burn_24h > 0 else ("steady" if net_burn_24h == 0 else "accumulating")

# Page ONLY on net-burn-negative or stall; silent when net-burn-positive/steady.
stalled = shipped_24h == 0 and open_total > 0
page_reason = "stall" if stalled else ("net_burn_negative" if net_burn_24h < 0 else "")

out = {
    "ts": now_iso,
    "kind": "backlog_governor_tick",
    "open_total": open_total,
    "open_p0": open_counts["P0"],
    "open_p1": open_counts["P1"],
    "open_p2": open_counts["P2"],
    "open_p3": open_counts["P3"],
    "filed_24h": filed_24h,
    "shipped_24h": shipped_24h,
    "net_burn_24h": net_burn_24h,
    "burn_state": burn_state,
    "wedges": wedges,
    "healed_leases": healed_leases,
    "collapsed_slices": collapsed_slices,
    "collapsed_dups": collapsed_dups,
    "reopened_parents": reopened_parents,
    "page_reason": page_reason,
    "operator_paged": bool(page_reason),
}
print(json.dumps(out, separators=(",", ":")))
PY
)"

# Resident worktree reaper (INFRA-8175 notes): remove .claude/worktrees/* older than N h
# that no live process references and that the shared safety guard deems inactive.
WT_MAX_AGE_H=12  # hours; no env knob (keeps env-var registry untouched)
WT_REAPED=0
if [[ "$APPLY" == "1" && "$DRY_RUN" -eq 0 ]]; then
  # shellcheck source=lib/worktree-reaper-safety.sh
  [[ -f "$SCRIPT_DIR/lib/worktree-reaper-safety.sh" ]] && source "$SCRIPT_DIR/lib/worktree-reaper-safety.sh"
  git -C "$REPO_ROOT" worktree prune 2>/dev/null || true
  PROC_CMDS="$( { for f in /proc/[0-9]*/cmdline; do tr '\0' ' ' <"$f"; echo; done; } 2>/dev/null )"
  PROC_CWDS="$( { for d in /proc/[0-9]*/cwd; do readlink "$d"; done; } 2>/dev/null )"
  while IFS= read -r wt; do
    [[ "$wt" == "$REPO_ROOT/.claude/worktrees/"* && -d "$wt" ]] || continue
    [[ "$wt" == "$REPO_ROOT" ]] && continue
    age_min=$(( ( $(date +%s) - $(stat -c %Y "$wt" 2>/dev/null || echo "$(date +%s)") ) / 60 ))
    (( age_min >= WT_MAX_AGE_H * 60 )) || continue
    grep -qF -- "$wt" <<<"$PROC_CMDS" && continue
    grep -qF -- "$wt" <<<"$PROC_CWDS" && continue
    if declare -F worktree_is_active >/dev/null 2>&1 && worktree_is_active "$wt" "$REPO_ROOT" >/dev/null 2>&1; then continue; fi
    git -C "$REPO_ROOT" worktree remove "$wt" 2>/dev/null && WT_REAPED=$((WT_REAPED + 1))
  done < <(git -C "$REPO_ROOT" worktree list --porcelain 2>/dev/null | sed -n 's/^worktree //p')
fi
WT_COUNT="$(git -C "$REPO_ROOT" worktree list 2>/dev/null | wc -l | tr -d ' ')"
TICK_JSON="$(python3 -c 'import json,sys; d=json.loads(sys.argv[1]); d["worktrees_reaped"]=int(sys.argv[2]); d["worktree_count"]=int(sys.argv[3]); print(json.dumps(d,separators=(",",":")))' "$TICK_JSON" "$WT_REAPED" "${WT_COUNT:-0}")"

if [[ "$DRY_RUN" -eq 0 ]]; then
  mkdir -p "$(dirname "$AMBIENT_LOG")" 2>/dev/null || true
  printf '%s\n' "$TICK_JSON" >> "$AMBIENT_LOG" 2>/dev/null || true
fi

printf '%s\n' "$TICK_JSON"

# Page event: only when net-burn-negative or stalled (never when burning down).
PAGE_REASON="$(python3 -c 'import json,sys; print(json.loads(sys.argv[1]).get("page_reason",""))' "$TICK_JSON")"
if [[ -n "$PAGE_REASON" && "$DRY_RUN" -eq 0 ]]; then
  printf '{"ts":"%s","kind":"backlog_governor_page","reason":"%s"}\n' "$NOW_ISO" "$PAGE_REASON" >> "$AMBIENT_LOG" 2>/dev/null || true
fi
