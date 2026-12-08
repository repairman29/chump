#!/usr/bin/env bash
# RESILIENT-2260: one-PR-per-gap guard for NON-repair ship dispatches, plus the
# duplicate-PR audit and gap_prs <-> GitHub state sync.
#
#   gap-open-pr-guard.sh guard <GAP>   exit 1 if gap_prs has any open row for GAP
#                                      (no env override; a repair never goes
#                                      through this path — it carries --repair-pr)
#   gap-open-pr-guard.sh audit         exit 1 + ambient event if any gap has >1
#                                      open gap_prs row (prints "gap n pr,pr")
#   gap-open-pr-guard.sh sync          flip open gap_prs rows to closed/merged
#                                      when GitHub says the PR is not open
#
# State DB: $CHUMP_STATE_DB, else $CHUMP_REPO|$REPO_ROOT|cwd /.chump/state.db.
# Missing DB/table => fail open for guard (picker + preflight remain gates).
set -uo pipefail
cmd="${1:-}"; gap="${2:-}"
root="${CHUMP_REPO:-${REPO_ROOT:-$(pwd)}}"
db="${CHUMP_STATE_DB:-$root/.chump/state.db}"
amb="${CHUMP_AMBIENT_LOG:-$root/.chump-locks/ambient.jsonl}"
ts() { date -u +%Y-%m-%dT%H:%M:%SZ; }
q() { sqlite3 -readonly "$db" "$1" 2>/dev/null; }
emit() { mkdir -p "$(dirname "$amb")" 2>/dev/null; printf '%s\n' "$1" >> "$amb" 2>/dev/null || true; }
[[ -f "$db" ]] || { [[ "$cmd" == guard ]] && exit 0; echo "no state db: $db" >&2; exit 0; }
case "$cmd" in
  guard)
    [[ "$gap" =~ ^[A-Za-z0-9_-]+$ ]] || { echo "bad gap id" >&2; exit 2; }
    prs="$(q "SELECT group_concat(pr_number) FROM gap_prs WHERE gap_id='$gap' AND lower(state)='open' AND pr_number>0;")"
    if [[ -n "$prs" ]]; then
      echo "REFUSED: $gap already has open PR(s) $prs in gap_prs; a non-repair ship would open a duplicate (RESILIENT-2260). Repair via --repair-pr/--repair-of." >&2
      emit "{\"ts\":\"$(ts)\",\"kind\":\"ship_refused_open_pr\",\"gap_id\":\"$gap\",\"prs\":\"$prs\"}" # scanner-anchor: "kind":"ship_refused_open_pr"
      exit 1
    fi
    ;;
  audit)
    rows="$(q "SELECT gap_id||' '||count(*)||' '||group_concat(pr_number) FROM gap_prs WHERE lower(state)='open' AND pr_number>0 AND multi_ok=0 GROUP BY gap_id HAVING count(*)>1;")"
    if [[ -n "$rows" ]]; then
      n="$(printf '%s\n' "$rows" | wc -l | tr -d ' ')"
      printf '%s\n' "$rows"
      emit "{\"ts\":\"$(ts)\",\"kind\":\"gap_duplicate_open_prs\",\"count\":$n}" # scanner-anchor: "kind":"gap_duplicate_open_prs"
      exit 1
    fi
    echo "OK: 0 gaps with >1 open PR"
    ;;
  sync)
    wdb="$db"; [[ -w "$wdb" ]] || { echo "state db not writable" >&2; exit 0; }
    q "SELECT gap_id||' '||pr_number FROM gap_prs WHERE lower(state)='open' AND pr_number>0;" | while read -r g n; do
      [[ -n "$n" ]] || continue
      st="$(CHUMP_GH_CALL_CRITICALITY=background gh pr view "$n" --json state --jq .state 2>/dev/null || true)"
      case "$st" in
        CLOSED|MERGED)
          sqlite3 "$wdb" "UPDATE gap_prs SET state='$(printf '%s' "$st" | tr A-Z a-z)' WHERE gap_id='$g' AND pr_number=$n;" 2>/dev/null \
            && echo "synced $g #$n -> $st";;
      esac
    done
    ;;
  *) echo "usage: $0 guard <GAP>|audit|sync" >&2; exit 2;;
esac
