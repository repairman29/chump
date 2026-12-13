#!/usr/bin/env bash
# audit-stale-closed-pr-refs.sh — INFRA-1911
# Finds docs/gaps/*.yaml with status:open AND closed_pr set where that PR was
# never merged (CLOSED-not-merged). Emits kind=stale_closed_pr_ref per hit.
# Remediation is an operator choice per gap: (a) clear closed_pr + requeue,
# (b) point closed_pr at the PR that actually landed, (c) status:wontfix.
# Non-blocking: always exits 0. Run weekly or on demand.
# Bypass: CHUMP_AUDIT_STALE_CLOSED_PR=0 (emits stale_closed_pr_audit_disabled).
# Env: CHUMP_GAPS_DIR, CHUMP_LOCK_DIR, CHUMP_AMBIENT_LOG, CHUMP_AUDIT_GH (gh stub).
set -euo pipefail
REPO_ROOT="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
GAPS_DIR="${CHUMP_GAPS_DIR:-$REPO_ROOT/docs/gaps}"
LOCK_DIR="${CHUMP_LOCK_DIR:-$REPO_ROOT/.chump-locks}"
AMBIENT_LOG="${CHUMP_AMBIENT_LOG:-$LOCK_DIR/ambient.jsonl}"
GH="${CHUMP_AUDIT_GH:-gh}"

emit() { # kind, json-fields-without-braces
  mkdir -p "$(dirname "$AMBIENT_LOG")"
  printf '{"ts":"%s","kind":"%s",%s}\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$1" "$2" >>"$AMBIENT_LOG"
}

if [[ "${CHUMP_AUDIT_STALE_CLOSED_PR:-1}" == "0" ]]; then
  emit stale_closed_pr_audit_disabled '"reason":"CHUMP_AUDIT_STALE_CLOSED_PR=0"'
  echo "audit-stale-closed-pr-refs: disabled" >&2
  exit 0
fi

count=0
for f in "$GAPS_DIR"/*.yaml; do
  [[ -f "$f" ]] || continue
  # fields at gap-level indent (2 spaces)
  status="$(awk '/^  status:/{gsub(/["'\'']/,"",$2); print $2; exit}' "$f")"
  pr="$(awk '/^  closed_pr:/{gsub(/["'\'']/,"",$2); print $2; exit}' "$f")"
  [[ "$status" == "open" && "$pr" =~ ^[0-9]+$ ]] || continue
  id="$(awk '/^- id:/{print $3; exit}' "$f")"
  info="$("$GH" pr view "$pr" --json state,mergedAt --jq '[.state, (.mergedAt // "")] | @tsv' 2>/dev/null || true)"
  [[ -n "$info" ]] || continue   # unknown PR (gh error) — skip, not evidence
  state="${info%%$'\t'*}"; merged="${info#*$'\t'}"
  if [[ -z "$merged" && "$state" != "OPEN" ]]; then
    emit stale_closed_pr_ref "\"gap_id\":\"$id\",\"pr_number\":$pr,\"pr_state\":\"$state\""
    echo "stale_closed_pr_ref: $id closed_pr=$pr state=$state (not merged)"
    count=$((count+1))
  fi
done
echo "audit-stale-closed-pr-refs: $count stale ref(s)"
exit 0
