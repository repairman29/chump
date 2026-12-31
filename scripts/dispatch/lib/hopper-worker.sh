#!/usr/bin/env bash
# hopper-worker.sh — Single-Hopper (missions.db) worker plumbing (m-37af53cb).
#
# Sourced by scripts/dispatch/worker.sh. A mission leased from the Single
# Hopper has an ID like 'm-37af53cb' and NO gap-store row, so every gap-store
# step of the worker cycle needs a mission-shaped twin:
#
#   prompt body   chump gap show <id>            -> hopper_mission_brief
#   PR title      '<GAP-ID>: <summary>'          -> hopper_pr_title ('[m-<id>] <summary>')
#   ship path     bot-merge.sh / gap link-pr /   -> plain push + gh pr create (hopper_build_prompt)
#                 gap ship
#   report back   chump gap link-pr              -> hopper_report_awaiting_merge
#   anti-spin     picker reads cooldown files    -> hopper_cooled_missions
#
# Kept in a sourceable lib (like lib/worker-timeout.sh) so the behaviour is
# exercised by a real test (scripts/ci/test-pr-title-gap-id.sh section 4c)
# instead of grep assertions against a 4000-line loop.
#
# Every function is side-effect free except hopper_report_awaiting_merge
# (one POST to the mission console) and hopper_find_pr_url (read-only gh).

# Same shape the adapter leases (_hopper_claim.py MISSION_ID_RE) and pr-hygiene
# accepts. Canonical gap IDs are uppercase DOMAIN-NNNN, so they never match.
hopper_is_mission_id() {
    [[ "${1:-}" =~ ^m-[0-9a-zA-Z_-]{6,20}$ ]]
}

_hopper_adapter() {
    printf '%s' "${CHUMP_HOPPER_ADAPTER:-${REPO_ROOT:-.}/scripts/dispatch/_hopper_claim.py}"
}

# hopper_mission_field <claim_json> <mission_id> <field>
# <claim_json> is what `_hopper_claim.py pick --out` wrote: {"gaps":[{...}]}.
# Prints the field on one line (whitespace collapsed); rc=1 if the mission is
# not in the JSON.
hopper_mission_field() {
    printf '%s' "${1:-}" | python3 -c '
import json, sys
mid, field = sys.argv[1], sys.argv[2]
try:
    d = json.load(sys.stdin)
except Exception:
    sys.exit(1)
items = d.get("gaps", []) if isinstance(d, dict) else d
m = next((x for x in items or [] if isinstance(x, dict) and x.get("id") == mid), None)
if m is None:
    sys.exit(1)
print(" ".join(str(m.get(field) or "").split()))
' "${2:-}" "${3:-}" 2>/dev/null
}

# hopper_mission_brief <claim_json> <mission_id>
# Renders the claimed mission (id, repo, priority, title, description) as the
# prompt body — the mission twin of `chump gap show`. rc=1 + no output if the
# mission is not in the JSON.
hopper_mission_brief() {
    printf '%s' "${1:-}" | python3 -c '
import json, sys
mid = sys.argv[1]
try:
    d = json.load(sys.stdin)
except Exception:
    sys.exit(1)
items = d.get("gaps", []) if isinstance(d, dict) else d
m = next((x for x in items or [] if isinstance(x, dict) and x.get("id") == mid), None)
if m is None:
    sys.exit(1)
one = lambda k: " ".join(str(m.get(k) or "").split())
print("id: " + mid)
print("source: single_hopper (missions.db)")
print("repo: " + one("repo"))
print("priority: " + one("priority"))
print("title: " + one("title"))
desc = str(m.get("description") or "").strip()
if desc:
    print("description: |")
    for line in desc.splitlines():
        print("  " + line.rstrip())
else:
    print("description: (none - the title is the whole brief)")
' "${2:-}" 2>/dev/null
}

# hopper_pr_title <mission_id> [title]
# '[m-<id>] <summary>' — the only mission title shape pr-hygiene accepts.
hopper_pr_title() {
    local _id="${1:-}" _title
    _title="$(printf '%s' "${2:-}" | tr '\r\n\t' '   ' | sed -E 's/  +/ /g; s/^ +//; s/ +$//')"
    [[ -n "$_title" ]] || _title="Single-Hopper mission"
    printf '[%s] %s' "$_id" "$_title"
}

# hopper_cooled_missions [cooldown_dir] [now_epoch]
# CSV of mission IDs still under a local worker cooldown (the files worker.sh
# writes on a failed / unverified cycle). Passed to the adapter as
# CHUMP_HOPPER_EXCLUDE so a failing mission is not re-leased every cycle —
# the hopper pick does not otherwise see local cooldowns.
hopper_cooled_missions() {
    python3 - "${1:-${REPO_ROOT:-.}/.chump-locks/cooldown}" "${2:-$(date +%s)}" <<'PY' 2>/dev/null || true
import glob, json, os, re, sys
base, now = sys.argv[1], float(sys.argv[2])
rx = re.compile(r"^m-[0-9a-zA-Z_-]{6,20}$")
out = set()
for path in glob.glob(os.path.join(base, "*.json")):
    try:
        d = json.load(open(path))
        gid = str(d.get("gap_id") or "")
        if rx.match(gid) and float(d.get("until") or 0) > now:
            out.add(gid)
    except Exception:
        continue
print(",".join(sorted(out)))
PY
}

# hopper_find_pr_url <branch> [mission_id] [min_pr_number]
# URL of the PR this cycle opened: by head branch first; if the branch is
# already gone (fast auto-merge deletes it), by leading '[<mission_id>]' title
# among PRs numbered above <min_pr_number> (the cycle's PR high-water mark, so
# an older PR of the same mission can't masquerade as this cycle's).
hopper_find_pr_url() {
    local _branch="${1:-}" _mid="${2:-}" _min="${3:-0}" _url=""
    command -v gh >/dev/null 2>&1 || return 1
    [[ "$_min" =~ ^[0-9]+$ ]] || _min=0
    if [[ -n "$_branch" ]]; then
        _url="$(gh pr list --head "$_branch" --state all --json url \
            --jq '.[0].url // empty' 2>/dev/null || true)"
    fi
    if [[ -z "$_url" ]] && hopper_is_mission_id "$_mid"; then
        _url="$(gh pr list --search "${_mid} in:title" --state all --json number,title,url \
            --jq "[.[] | select(.number > ${_min}) | select(.title | startswith(\"[${_mid}]\"))] | .[0].url // empty" \
            2>/dev/null || true)"
    fi
    [[ "$_url" =~ ^https?://[^[:space:]]+$ ]] || return 1
    printf '%s\n' "$_url"
}

# hopper_report_awaiting_merge <mission_id> <pr_url>
# Records pr_url on the mission (action=awaiting_merge) so it is never
# re-leased once the 12h lease TTL lapses. rc mirrors the adapter
# (0 ok / 1 rejected / 2 transport).
hopper_report_awaiting_merge() {
    hopper_is_mission_id "${1:-}" || return 1
    [[ -n "${2:-}" ]] || return 1
    AGENT_ID="${AGENT_ID:-0}" python3 "$(_hopper_adapter)" awaiting-merge \
        --mission-id "$1" --pr-url "$2"
}

# hopper_build_prompt <mission_id> <wt_path> <branch> <brief> <pr_title>
#                     [timeout_s] [hard_rules_doc] [hard_rules_inject] [extra_hint]
# The agent prompt for a mission cycle. Unlike the gap prompt it carries the
# mission body inline and ships with plain git/gh — bot-merge.sh --gap,
# `chump gap link-pr` and `chump gap ship` are gap-store-only and would all
# fail on an 'm-*' ID.
hopper_build_prompt() {
    local _id="$1" _wt="$2" _branch="$3" _brief="$4" _title="$5"
    local _timeout="${6:-}" _doc="${7:-AGENTS.md}" _inject="${8:-}" _hint="${9:-}"
    local _c_pfx="CHUMP" _title_sh="${_title//\"/\\\"}"
    cat <<EOF
Ship Single-Hopper mission ${_id}.

The mission is already leased to this worker in the Single Hopper (missions.db).
It has NO gap-store entry: do NOT run 'chump gap show', 'chump gap preflight',
'chump claim', 'chump gap link-pr' or 'chump gap ship' for ${_id} — they will
all report it missing. Everything you need is in the MISSION block below.
You are in worktree ${_wt} on branch ${_branch}. Pre-flight has already run.
Spend tokens on the implementation, not on discovery.

══ MISSION (canonical, leased from the Single Hopper) ══
${_brief}
${_hint}

${_inject}
══ HARD RULES (full text in ${_doc} if you need it) ══
- A new scripts/ci/test-*.sh MUST be wired in the same PR or deleted (census shrink-only gate, CREDIBLE-1514). Prefer extending an already-wired test.
- Work ONLY in this worktree: ${_wt}
- Commit via: scripts/coord/chump-commit.sh <files…> -m "[${_id}] msg"
- Ship with plain git + gh (do NOT use scripts/coord/bot-merge.sh --gap; it is gap-store bound):
  1. git push -u origin ${_branch}
  2. gh pr create --base main --head ${_branch} --title "${_title_sh}" --body "..."
  3. gh pr merge <PR#> --auto --squash
- The PR title MUST start with '[${_id}] ' followed by a summary (pr-hygiene refuses anything else for a mission).
- Do NOT call 'chump gap link-pr' or 'chump gap ship'. The worker reports your PR back to the Single Hopper itself.
- NEVER set ${_c_pfx}_*_GATE=0, ${_c_pfx}_BYPASS_*, or ${_c_pfx}_PREFLIGHT_SKIP=1. If git push or pre-push fails or times out, push WIP to origin refs/stash/${_id}-wip and exit instead of bypassing gates.
- Never push directly to main. Never use git commit --no-verify.${_timeout:+
- Budget: ${_timeout}s for the whole cycle — open the PR before you run out.}

══ BEFORE OPENING THE PR: Self-Verify (INFRA-717) ══
1. cargo check --workspace            (only if you touched Rust)
2. cargo clippy --workspace --fix --allow-dirty   (only if you touched Rust)
3. Run the scripts/ci/test-*.sh that cover the files you touched.

When done, reply with the PR URL only.
EOF
}

# ── worker.sh call sites ─────────────────────────────────────────────────────
# The three functions below ARE the missions_db branches of the worker cycle
# (pick -> prompt -> report). They read/write the same globals worker.sh uses
# (pick, gap_json, GAP_ID, wt_path, branch, gap_yaml, prompt) so the test can
# drive the exact code the worker runs.

_hopper_log() {
    if declare -f log >/dev/null 2>&1; then log "$@"; else printf '[hopper] %s\n' "$*" >&2; fi
}

# hopper_worker_pick — lease one mission from the Single Hopper.
# Sets: pick (mission id, or empty) and gap_json ({"gaps":[<claimed mission>]}).
# Never falls back off-hopper: empty / unreachable hopper => empty pick.
hopper_worker_pick() {
    pick=""
    gap_json='{"gaps":[]}'
    if [[ -z "${CHIEF_PRIME_API_BASE:-}" ]]; then
        _hopper_log "hopper: CHUMP_HOPPER_SOURCE=missions_db but CHIEF_PRIME_API_BASE unset; skipping cycle (off-hopper picking disabled)"
        return 1
    fi
    case "${FLEET_BACKEND:-claude}" in
        claude|agy) ;;
        *)
            # chump-local runs `chump --execute-gap <ID>`, which reads the gap
            # store and cannot execute an 'm-*' mission. Do not lease what we
            # cannot run.
            _hopper_log "hopper: FLEET_BACKEND=${FLEET_BACKEND} is gap-store bound and cannot run Single-Hopper missions; skipping cycle without leasing"
            return 1
            ;;
    esac
    if [[ -z "${CHUMP_HOPPER_REPO_ALLOW:-}" ]]; then
        # Default allowlist = this checkout's own repo (owner/name).
        CHUMP_HOPPER_REPO_ALLOW="$(git -C "$REPO_ROOT" remote get-url origin 2>/dev/null \
            | sed -E 's#\.git$##; s#^.*[:/]([^/:]+/[^/]+)$#\1#')"
    fi
    local _json_file _rc=0 _exclude
    # Missions this worker just failed on are under a local cooldown; the
    # hopper cannot see those files, so pass them as an exclusion.
    _exclude="$(hopper_cooled_missions "$REPO_ROOT/.chump-locks/cooldown")"
    _json_file="$(mktemp -t fleet-hopper.XXXXXX)"
    pick="$(CHUMP_HOPPER_REPO_ALLOW="$CHUMP_HOPPER_REPO_ALLOW" AGENT_ID="${AGENT_ID:-0}" \
        CHUMP_HOPPER_EXCLUDE="${_exclude:-}" \
        python3 "$(_hopper_adapter)" pick --out "$_json_file" 2>/dev/null)" || _rc=$?
    if [[ "$_rc" -eq 0 ]] && hopper_is_mission_id "$pick"; then
        gap_json="$(cat "$_json_file" 2>/dev/null || echo '{"gaps":[]}')"
        _hopper_log "hopper: claimed mission $pick from Single Hopper (repo allow: $CHUMP_HOPPER_REPO_ALLOW)"
    else
        pick=""
        _hopper_log "hopper: no leasable Single-Hopper mission (rc=$_rc); off-hopper picking disabled"
    fi
    rm -f "$_json_file"
    [[ -n "$pick" ]]
}

# hopper_worker_prompt — build the agent prompt for the claimed mission.
# Sets: gap_yaml (mission brief) and prompt. The body comes from the JSON the
# hopper claim returned (gap_json), never from `chump gap show`: the gap store
# has no row for an 'm-*' ID, so that path handed the agent "(gap content not
# found …)" and nothing to build.
hopper_worker_prompt() {
    local _doc="AGENTS.md" _inject="" _title
    if ! gap_yaml="$(hopper_mission_brief "${gap_json:-}" "$GAP_ID")" || [[ -z "$gap_yaml" ]]; then
        gap_yaml="id: ${GAP_ID}
source: single_hopper (missions.db)
description: (mission body unavailable from the hopper claim — stop and report; do NOT guess the task)"
        _hopper_log "hopper: WARN claimed mission $GAP_ID has no body in the claim JSON"
    fi
    _title="$(hopper_pr_title "$GAP_ID" "$(hopper_mission_field "${gap_json:-}" "$GAP_ID" title || true)")"
    # m-455f59e5: a holler-origin mission is reporter text, not a canonical brief,
    # and its agent never lands its own PR (lib/worker-posture.sh classifies).
    if [[ "${_worker_untrusted:-0}" != "0" ]]; then
        prompt="$(worker_untrusted_prompt "$GAP_ID" "$wt_path" "$branch" "$gap_yaml" "$_title" "${FLEET_TIMEOUT_S:-}")"
        return 0
    fi
    if declare -f hard_rules_doc_name >/dev/null 2>&1; then
        _doc="$(hard_rules_doc_name "${HARNESS_SPAWN_MODE:-claude-p}")"
    fi
    if declare -f hard_rules_inject >/dev/null 2>&1; then
        _inject="$(hard_rules_inject "${HARNESS_SPAWN_MODE:-claude-p}" "$wt_path" "$REPO_ROOT")"
    fi
    prompt="$(hopper_build_prompt "$GAP_ID" "$wt_path" "$branch" "$gap_yaml" "$_title" \
        "${FLEET_TIMEOUT_S:-}" "$_doc" "$_inject")"
}

# hopper_worker_report — after the agent exits, find the PR it opened and
# report the mission awaiting_merge to the Single Hopper. The mission twin of
# CREDIBLE-1613's `chump gap link-pr` (which has no gap row to link here).
# rc=0 only when the hopper accepted the report.
hopper_worker_report() {
    local _url
    _url="$(hopper_find_pr_url "${branch:-}" "$GAP_ID" "${_cycle_pr_hwm:-0}" || true)"
    if [[ -z "$_url" ]]; then
        _hopper_log "hopper: no PR found for $GAP_ID on ${branch:-?}; mission stays active on the hopper"
        return 1
    fi
    if hopper_report_awaiting_merge "$GAP_ID" "$_url" >/dev/null 2>&1; then
        _hopper_log "hopper: reported $GAP_ID awaiting_merge ($_url) to the Single Hopper"
        return 0
    fi
    _hopper_log "hopper: WARN could not report $GAP_ID awaiting_merge ($_url); mission stays re-leasable after its TTL"
    return 1
}
