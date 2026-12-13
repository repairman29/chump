#!/usr/bin/env bash
# scripts/coord/pr-triage-board.sh — MISSION-164 (A)+(C): stuck-PR triage board.
#
# Replaces "label needs-human" with an agent decision. A triage agent (a separate
# invocation from the author and the review organ: CHUMP_TRIAGE_AGENT_CMD) answers a
# fixed 6-question form; the answers are posted as a structured PR comment; the
# decision is exactly one of LAND / SHRINK / DEFER / KILL.
#
#   route <pr> --reason R [--gap G] [--attempts N] [--head SHA]   decide + apply
#   parse <file>      validate triage output (rc 0 ok; prints DECISION)
#   scan              route PRs: review-held>=24h, >=2 failed repairs, dirty>=48h
#   digest [date]     print the day's decisions
#
# Never weakens gates, never merges. Closes are reversible (comment, branch kept).
# LAND only writes a repair-priority marker. Never applies needs-human.
# Agent contract: stdin = prompt with facts; stdout = "Q1: ..".."Q6: .." + "DECISION: X".
# Rust-First-Bypass: gh/jq glue for fleet coordination, mirrors review-organ-tick.sh.
set -uo pipefail
ROOT="${CHUMP_REPO_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
DIR="${CHUMP_TRIAGE_DIR:-$ROOT/.chump-locks/triage}"
AMBIENT="${CHUMP_AMBIENT_LOG:-$ROOT/.chump-locks/ambient.jsonl}"
REPO_FLAG=(); [[ -n "${CHUMP_TRIAGE_REPO:-}" ]] && REPO_FLAG=(--repo "$CHUMP_TRIAGE_REPO")
ts() { date -u +%Y-%m-%dT%H:%M:%SZ; }
GH() { gh "$@"; }
emit() { printf '%s\n' "$1" >> "$AMBIENT" 2>/dev/null || true; }
DECISIONS="LAND SHRINK DEFER KILL"

cmd_parse() {
  local f="${1:?file}" q
  [[ -f "$f" ]] || { echo "parse: no such file" >&2; return 1; }
  for q in 1 2 3 4 5 6; do
    grep -Eq "^Q${q}:[[:space:]]*[^[:space:]]" "$f" || { echo "parse: missing answer Q$q" >&2; return 1; }
  done
  local d; d="$(grep -E '^DECISION:' "$f" | tail -1 | sed 's/^DECISION:[[:space:]]*//; s/[[:space:]]*$//')"
  case " $DECISIONS " in *" $d "*) echo "$d" ;; *) echo "parse: DECISION must be exactly one of $DECISIONS (got '$d')" >&2; return 1 ;; esac
}

# Deterministic fallback when no agent command is configured: conservative rules
# over the same facts. LAND is the default (only reprioritizes repair).
heuristic() { # outcome attempts recurring plumbing gap created_at
  local outcome="$1" attempts="$2" recurring="$3" plumbing="$4" created_at="${5:-0}"
  local epoch="${CHUMP_INTAKE_EPOCH:-1796959715}"
  local grandfathered=false
  [[ "$created_at" =~ ^[0-9]+$ ]] && (( created_at < epoch )) && grandfathered=true
  echo "Q1: ${outcome:-none}"
  echo "Q2: $([[ -n "$outcome" ]] && echo "serves outcome $outcome; no standalone evidence collected by heuristic" || echo "no evidence of harm if unmerged")"
  echo "Q3: not checked by heuristic (no supersession evidence found)"
  echo "Q4: $attempts failed repair(s); recurring signature: $recurring"
  echo "Q5: $([[ "$attempts" -ge 3 ]] && echo "yes — narrow the scope" || echo "not needed yet")"
  echo "Q6: $([[ "$plumbing" == true ]] && echo "factory plumbing" || echo "user-facing")"
  if [[ -z "$outcome" && "$grandfathered" == false ]]; then echo "DECISION: KILL"
  elif [[ "$grandfathered" == true ]]; then echo "DECISION: LAND"
  elif [[ "$attempts" -ge 3 && "$plumbing" == true ]]; then echo "DECISION: DEFER"
  elif [[ "$attempts" -ge 3 ]]; then echo "DECISION: SHRINK"
  else echo "DECISION: LAND"; fi
}

cmd_route() {
  local pr="${1:?pr}"; shift
  local reason="" gap="" attempts=0 head=""
  while (( $# )); do case "$1" in
    --reason) reason="$2"; shift 2 ;; --gap) gap="$2"; shift 2 ;;
    --attempts) attempts="$2"; shift 2 ;; --head) head="$2"; shift 2 ;; *) shift ;; esac; done
  mkdir -p "$DIR"
  emit "$(printf '{"ts":"%s","kind":"pr_routed_to_triage","pr":%s,"gap":"%s","reason":"%s","attempts":%s}' "$(ts)" "$pr" "$gap" "$reason" "$attempts")"
  local outcome="" title="" recurring=no plumbing=false created_at=0
  if [[ -n "$gap" ]] && command -v jq >/dev/null; then
    local j; j="$(chump gap show "$gap" --json 2>/dev/null || true)"
    outcome="$(jq -r '.outcome_id // ""' <<<"$j" 2>/dev/null)"; [[ "$outcome" == null ]] && outcome=""
    title="$(jq -r '.title // ""' <<<"$j" 2>/dev/null)"
    created_at="$(jq -r '.created_at // 0' <<<"$j" 2>/dev/null)"
  fi
  [[ "$title" =~ ^(INFRA|RESILIENT|ZERO-WASTE|META)[-:] ]] && plumbing=true
  [[ "$attempts" -ge 2 ]] && recurring=yes
  local out="$DIR/answers-$pr.txt" prompt
  prompt="Triage PR #$pr (gap ${gap:-none}). Trigger: $reason. Failed repairs: $attempts. Answer exactly: Q1 ranked outcome served (none = close signal); Q2 what breaks if never merged (concrete evidence); Q3 superseded/duplicated?; Q4 repair cost vs value; Q5 can it be cut smaller?; Q6 factory plumbing or user-facing? Then 'DECISION: LAND|SHRINK|DEFER|KILL'. Known outcome: ${outcome:-none}."
  if [[ -n "${CHUMP_TRIAGE_AGENT_CMD:-}" ]]; then
    printf '%s\n' "$prompt" | bash -c "$CHUMP_TRIAGE_AGENT_CMD" > "$out" 2>/dev/null || : > "$out"
  else
    heuristic "$outcome" "$attempts" "$recurring" "$plumbing" "$created_at" > "$out"
  fi
  local decision
  if ! decision="$(cmd_parse "$out" 2>/dev/null)"; then
    # Unparseable agent output never blocks: fall back to the deterministic form.
    heuristic "$outcome" "$attempts" "$recurring" "$plumbing" "$created_at" > "$out"; decision="$(cmd_parse "$out")"
  fi
  local body="### Triage board decision (MISSION-164)"$'\n'"Trigger: $reason"$'\n\n'"$(cat "$out")"$'\n\n'"_Reversible: branch kept; reopen the PR to undo._"
  GH pr comment "$pr" "${REPO_FLAG[@]}" --body "$body" >/dev/null 2>&1 || true
  case "$decision" in
    LAND) mkdir -p "$DIR/land"; ts > "$DIR/land/$pr" ;;
    SHRINK|DEFER|KILL)
      GH pr close "$pr" "${REPO_FLAG[@]}" --comment "Triage $decision: see decision comment. Branch kept." >/dev/null 2>&1 || true
      if [[ -n "$gap" ]]; then
        case "$decision" in
          KILL)   chump gap close "$gap" --not-a-bug --reason "triage KILL: not worth merging (PR #$pr)" >/dev/null 2>&1 || true ;;
          *)      chump gap set "$gap" --status open >/dev/null 2>&1 || true ;;
        esac
      fi ;;
  esac
  printf '{"ts":"%s","pr":%s,"gap":"%s","decision":"%s","reason":"%s","attempts":%s,"outcome":"%s"}\n' \
    "$(ts)" "$pr" "$gap" "$decision" "$reason" "$attempts" "$outcome" >> "$DIR/digest-$(date -u +%Y-%m-%d).jsonl"
  emit "$(printf '{"ts":"%s","kind":"pr_triage_decision","pr":%s,"decision":"%s"}' "$(ts)" "$pr" "$decision")"
  echo "triage: PR #$pr -> $decision"
}

cmd_digest() { cat "$DIR/digest-${1:-$(date -u +%Y-%m-%d)}.jsonl" 2>/dev/null; }

cmd_scan() {
  command -v jq >/dev/null || return 2
  local now; now="$(date +%s)"; mkdir -p "$DIR/first-seen"
  GH pr list "${REPO_FLAG[@]}" --state open --json number,labels,mergeStateStatus --jq '.[]|"\(.number) \(([.labels[].name]|index("review-held"))!=null) \(.mergeStateStatus)"' 2>/dev/null |
  while read -r n held state; do
    local kind="" need=0
    [[ "$held" == true ]] && { kind=held; need=86400; }
    [[ "$state" == DIRTY ]] && { kind=dirty; need=172800; }
    [[ -z "$kind" ]] && { rm -f "$DIR/first-seen/held-$n" "$DIR/first-seen/dirty-$n"; continue; }
    local f="$DIR/first-seen/$kind-$n"; [[ -f "$f" ]] || echo "$now" > "$f"
    (( now - $(cat "$f") >= need )) && [[ ! -f "$DIR/routed-$n" ]] && { : > "$DIR/routed-$n"; cmd_route "$n" --reason "$kind for >=$((need/3600))h"; }
  done
}

case "${1:-}" in
  route) shift; cmd_route "$@" ;; parse) shift; cmd_parse "$@" ;;
  scan) cmd_scan ;; digest) shift; cmd_digest "$@" ;;
  *) echo "usage: pr-triage-board.sh route|parse|scan|digest" >&2; exit 2 ;;
esac
