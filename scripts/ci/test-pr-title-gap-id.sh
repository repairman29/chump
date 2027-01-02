#!/usr/bin/env bash
# test-pr-title-gap-id.sh — INFRA-8594
#
# Refuses a PR whose title:
#   1. Equals or derives from its head branch name (e.g. 'claude/infra 8588'
#      derived from branch 'claude/infra-8588', or any '<prefix>/<slug>'
#      branch-shaped title without a colon), OR
#   2. Lacks a canonical uppercase gap ID (DOMAIN-NNNN, e.g. 'INFRA-8594: ...',
#      'fix(INFRA-8594): ...', or 'fix(ci): ... (INFRA-8594)') and a
#      Single-Hopper mission ID ('[m-<id>] ...' or 'fix(ci): ... [m-<id>]').
#
# Exempt (explicit allowlist with documented reasons):
#   - Nightly census bot PRs:         ^census: [0-9]{4}-[0-9]{2}-[0-9]{2}\b
#   - Orphan-branch-sweeper manifests: ^ZERO-WASTE: orphan-branch-sweeper stash manifest\b
#   - Explicit Revert PRs:            ^[Rr]evert([(: ]|$)
#   - Dependabot / release-plz bots:  ^Bump\b, ^(chore|build)\(deps(-dev)?\):, ^chore\(release\):,
#                                     or PR_AUTHOR in dependabot[bot] / github-actions[bot] / release-plz[bot]
#
# Runs a hermetic fixture test matrix + mutant check on every invocation, and
# when PR_TITLE is non-empty in the environment (passed by ci.yml pr-hygiene),
# validates the live PR title as well.

set -euo pipefail

PASS=0
FAIL=0
ok()   { printf '  [PASS] %s\n' "$*"; PASS=$((PASS + 1)); }
fail() {
    printf '  [FAIL] %s\n' "$*" >&2
    printf '  How to bypass cleanly: retitle the PR with a leading gap ID (e.g. "INFRA-8594: <summary>" or "fix(INFRA-8594): <summary>") or, for a Single-Hopper mission, a leading mission ID ("[m-<id>] <summary>"), or if this is a sanctioned automated bot PR, add its pattern + reason to allowlist_reason() in scripts/ci/test-pr-title-gap-id.sh\n' >&2
    FAIL=$((FAIL + 1))
}

normalize_branch_like() {
    printf '%s' "$1" \
        | tr '[:upper:]' '[:lower:]' \
        | sed -E 's/[[:space:]]*\(#[0-9]+\)[[:space:]]*$//; s/[-_\/[:space:]]+/ /g; s/^ +//; s/ +$//'
}

# Explicit allowlist with documented reasons. Prints the reason and returns 0
# if exempt; returns 1 otherwise.
allowlist_reason() {
    local title="$1" author="${2:-}"
    case "$author" in
        "dependabot[bot]"|"github-actions[bot]"|"release-plz[bot]")
            printf 'allowlisted bot author (%s)' "$author"
            return 0
            ;;
    esac
    if printf '%s
' "$title" | grep -qE '^census: [0-9]{4}-[0-9]{2}-[0-9]{2}'; then
        printf 'nightly census report PR (automated metrics snapshot)'
        return 0
    fi
    if printf '%s
' "$title" | grep -qE '^ZERO-WASTE: orphan-branch-sweeper stash manifest'; then
        printf 'orphan-branch-sweeper automated stash manifest PR'
        return 0
    fi
    if printf '%s
' "$title" | grep -qE '^[Rr]evert([(:[:space:]]|$)'; then
        printf 'explicit git/GitHub revert PR'
        return 0
    fi
    if printf '%s
' "$title" | grep -qE '^chore\(capabilities\): regenerate CAPABILITIES_REGISTRY\.json$'; then
        printf 'automated CAPABILITIES_REGISTRY.json regeneration PR (RESILIENT-2331)'
        return 0
    fi
    if printf '%s
' "$title" | grep -qE '^([Bb]ump |([Cc]hore|[Bb]uild)\(deps(-dev)?\):|chore\(release\):)'; then
        printf 'automated dependency or release bump PR'
        return 0
    fi
    return 1
}

# Returns 0 if valid, 1 if refused (printing reason on stdout/stderr).
validate_pr_title() {
    local title="$1" head_ref="${2:-}" author="${3:-}"
    local stripped_title
    stripped_title="$(printf '%s' "$title" | sed -E 's/[[:space:]]*\(#[0-9]+\)[[:space:]]*$//')"

    if [[ -z "${stripped_title// /}" ]]; then
        printf 'empty PR title'
        return 1
    fi

    local reason=""
    if reason="$(allowlist_reason "$stripped_title" "$author")"; then
        printf 'EXEMPT: %s' "$reason"
        return 0
    fi

    # Rule 1: refuse if title equals or derives from head_ref (e.g. 'claude/infra 8588' from 'claude/infra-8588')
    if [[ -n "$head_ref" ]]; then
        local norm_title norm_head
        norm_title="$(normalize_branch_like "$stripped_title")"
        norm_head="$(normalize_branch_like "$head_ref")"
        if [[ -n "$norm_head" && "$norm_title" == "$norm_head" ]]; then
            printf "title '%s' equals or derives from head branch '%s'" "$title" "$head_ref"
            return 1
        fi
    fi

    # Also refuse branch-shaped titles (<prefix>/<slug> with no colon), which
    # happen when `gh pr create` defaults the title from a branch name like
    # `claude/infra-8588` -> `claude/infra 8588` even if head_ref is unset.
    if printf '%s
' "$stripped_title" | grep -qE '^(claude|fix|feat|chore|docs|test|refactor|salvage|auto-claude|cursor|codex|chump)/[^:]+$'; then
        printf "title '%s' is shaped like a branch name (no ':' separator)" "$title"
        return 1
    fi

    # Rule 2: require a canonical uppercase gap ID (DOMAIN-NNNN, e.g. INFRA-8594 or
    # ZERO-WASTE-136), optionally with a single-letter decompose sub-gap suffix
    # (DOMAIN-NNNN-A, e.g. INFRA-760-A per `chump gap decompose` — CLAUDE.md
    # "Two-phase decomposition"), either as a leading prefix 'DOMAIN-NNNN:' or in
    # a conventional commit title.
    if printf '%s
' "$stripped_title" | grep -qE '^[A-Z][A-Z0-9]*(-[A-Z0-9]+)*-[0-9]+(-[A-Z])?([[:space:],+/]+[A-Z][A-Z0-9]*(-[A-Z0-9]+)*-[0-9]+(-[A-Z])?)*:'; then
        printf 'VALID: leading gap ID prefix'
        return 0
    fi

    if printf '%s
' "$stripped_title" | grep -qE '^(feat|fix|chore|docs|test|refactor|perf|ci|build|style)(\([^)]*\))?!?:' \
       && printf '%s
' "$stripped_title" | grep -qE '[A-Z][A-Z0-9]*(-[A-Z0-9]+)*-[0-9]+(-[A-Z])?'; then
        printf 'VALID: conventional commit with canonical gap ID'
        return 0
    fi

    # Rule 3 (Single Hopper): accept a leading Single-Hopper mission ID prefix
    # '[m-<id>] <summary>' (e.g. '[m-37af53cb] Wire workers to the hopper').
    # Missions leased from the Single Hopper (missions.db) carry a mission ID
    # rather than a DOMAIN-NNNN gap ID, so their PRs must pass pr-hygiene too.
    if printf '%s\n' "$stripped_title" | grep -qE '^\[m-[0-9a-zA-Z_-]{6,20}\][[:space:]]+[^[:space:]]'; then
        printf 'VALID: leading Single-Hopper mission ID prefix'
        return 0
    fi

    # A conventional title may carry the mission ID at the end instead, as Rule 2
    # already allows for gap IDs. Refusing it cost #6458 a full CI round trip.
    if printf '%s\n' "$stripped_title" | grep -qE '^(feat|fix|chore|docs|test|refactor|perf|ci|build|style)(\([^)]*\))?!?:[[:space:]]+[^[:space:]].*[[:space:]]\[m-[0-9a-zA-Z_-]{6,20}\]$'; then
        printf 'VALID: conventional commit with trailing Single-Hopper mission ID'
        return 0
    fi

    printf "title '%s' lacks a leading or conventional-commit gap ID (DOMAIN-NNNN) or Single-Hopper mission ID ([m-<id>])" "$title"
    return 1
}

# Fast single-title verdict mode for replay evaluation (merged-pr-replay.py):
# runs the exact live validate_pr_title() function above without spawning the
# full self-test/hopper-server harness.
if [[ "${1:-}" == "--check-only" ]]; then
    if [[ -z "${PR_TITLE:-}" ]]; then
        echo "test-pr-title-gap-id: --check-only requires PR_TITLE" >&2
        exit 2
    fi
    if live_msg="$(validate_pr_title "$PR_TITLE" "${HEAD_REF:-${GITHUB_HEAD_REF:-}}" "${PR_AUTHOR:-}" 2>&1)"; then
        printf 'PASS: %s\n' "$live_msg"
        exit 0
    else
        fail "live PR title refused: $live_msg"
        exit 1
    fi
fi

echo "=== INFRA-8594: PR title gap-ID and branch-name guard ==="

# ── 1. Hermetic fixture matrix ────────────────────────────────────────────────
# Refused cases (must return non-zero):
for case_spec in \
    "claude/infra 8588|claude/infra-8588|repairman29|PR #5598 branch-derived title" \
    "claude/infra 8588 (#5598)|claude/infra-8588|repairman29|PR #5598 squashed branch-derived title" \
    "claude/infra 8573||repairman29|branch-shaped title without head_ref" \
    "fix/infra-8594|fix/INFRA-8594|repairman29|raw fix/ branch name as title" \
    "misc cleanup without gap id|fix/INFRA-8594-clean|repairman29|missing gap ID" \
    "fix(ci): unjam fast-checks without gap id|fix/INFRA-8594-ci|repairman29|conventional commit lacking gap ID" \
    "chore(capabilities): manual refactor without gap id|fix/cap|repairman29|non-regeneration chore(capabilities) refused" \
    "Build(ci): update runner without gap id|fix/ci|repairman29|non-deps Build() refused" \
    "[m-37af53cb]|prime/m-37af53cb|repairman29|Single-Hopper mission ID with no summary" \
    "[m-abc] too short mission id|prime/m-abc|repairman29|Single-Hopper mission ID shorter than 6 chars" \
    "[m-123456789012345678901] summary|prime/m-long|repairman29|Single-Hopper mission ID longer than 20 chars" \
    "[x-37af53cb] wrong bracket prefix|prime/x|repairman29|bracketed non-mission prefix" \
    "feat(routing): enforce the model floor on Claude paths|feat/model-floor|repairman29|PR #6437 conventional title with no ID at all" \
    "feat(yield): [m-e2014d72] gate mode|prime/m-e2014d72|repairman29|mission ID mid-title in a conventional title" \
    "feat(yield): [m-e2014d72]|prime/m-e2014d72|repairman29|trailing mission ID with no summary" \
    "gate mode for first-pass-yield.sh [m-e2014d72]|prime/m-e2014d72|repairman29|trailing mission ID without a conventional prefix" \
    "wire hopper [m-37af53cb] mid-title|prime/m-37af53cb|repairman29|Single-Hopper mission ID not leading"; do
    IFS='|' read -r t_title t_head t_author t_label <<<"$case_spec"
    if msg="$(validate_pr_title "$t_title" "$t_head" "$t_author" 2>&1)"; then
        fail "fixture ($t_label): expected refusal for '$t_title', got PASS ($msg)"
    else
        ok "fixture ($t_label): refused '$t_title' ($msg)"
    fi
done

# Accepted cases (must return 0):
for case_spec in \
    "INFRA-8594: refuse branch-derived PR titles in pr-hygiene|fix/INFRA-8594-title-guard|repairman29|leading DOMAIN-NNNN:" \
    "[m-37af53cb] Wire Chump coding workers directly to Single Hopper|prime/m-37af53cb|repairman29|leading Single-Hopper mission ID" \
    "[m-37af53cb] Wire Chump workers to Single Hopper (#6420)|prime/m-37af53cb|repairman29|squashed Single-Hopper mission ID title" \
    "[m-A1b2_c3-d4] hopper mission with mixed-case id|prime/m-A1b2_c3-d4|repairman29|Single-Hopper mixed alnum/underscore/hyphen ID" \
    "[m-12345678901234567890] summary|prime/m-max|repairman29|Single-Hopper mission ID at the 20-char upper bound" \
    "feat(yield): gate mode for first-pass-yield.sh [m-e2014d72]|prime/m-e2014d72|repairman29|PR #6458 conventional title with trailing mission ID" \
    "[m-123456] summary|prime/m-min|repairman29|Single-Hopper mission ID at the 6-char lower bound" \
    "ZERO-WASTE-136: orphan sweeper pagination|fix/ZERO-WASTE-136-sweeper|repairman29|hyphenated domain leading ID" \
    "INFRA-760-A: document reserved test-fixture gap ID to prevent real-gap collision|chump/infra-760-a-fleet-2|repairman29|decompose sub-gap letter-suffix ID" \
    "fix(CREDIBLE-1574): use json_extract for closed PR state|fix/CREDIBLE-1574-cache|repairman29|conventional commit scoped gap ID" \
    "fix(coord): guard bot-merge dry-run staging (CREDIBLE-1584, INFRA-8594)|fix/CREDIBLE-1574-cache|repairman29|conventional commit trailing gap IDs" \
    "census: 2026-10-23 (unwired 1204, red 371)|census/2026-10-23|repairman29|allowlisted nightly census PR" \
    "ZERO-WASTE: orphan-branch-sweeper stash manifest (8 row(s), sweep-123)|sweeper/manifest|repairman29|allowlisted orphan-branch-sweeper manifest" \
    "Bump the cargo-patch-and-minor group with 9 updates|dependabot/cargo/all|dependabot[bot]|allowlisted dependabot PR" \
    "Revert \"fix(ci): broken change\"|revert-123|repairman29|allowlisted Revert PR" \
    "chore(capabilities): regenerate CAPABILITIES_REGISTRY.json|chore/capabilities-registry|repairman29|allowlisted capabilities registry regeneration PR" \
    "Build(deps): Bump the cargo-patch-and-minor group across 1 directory with 6 updates|dependabot/cargo/all|repairman29|allowlisted capitalized Build(deps) PR"; do
    IFS='|' read -r t_title t_head t_author t_label <<<"$case_spec"
    if msg="$(validate_pr_title "$t_title" "$t_head" "$t_author" 2>&1)"; then
        ok "fixture ($t_label): accepted '$t_title' ($msg)"
    else
        fail "fixture ($t_label): expected PASS for '$t_title', got refusal ($msg)"
    fi
done

# ── 2. Mutant check ───────────────────────────────────────────────────────────
# If normalize_branch_like fails to normalize '/' and '-' to spaces, 'claude/infra 8588'
# against head_ref 'claude/infra-8588' with a fake gap suffix would slip past Rule 1.
norm_a="$(normalize_branch_like "claude/infra 8588")"
norm_b="$(normalize_branch_like "claude/infra-8588")"
if [[ "$norm_a" == "$norm_b" && "$norm_a" == "claude infra 8588" ]]; then
    ok "INFRA-8594 mutant check: normalize_branch_like equates 'claude/infra 8588' and 'claude/infra-8588'"
else
    fail "INFRA-8594 mutant check: normalize_branch_like mismatch ('$norm_a' vs '$norm_b')"
fi

# The refusal hint must tell a Single-Hopper author the mission title shape,
# not only the DOMAIN-NNNN one (subshell: fail() must not bump the real FAIL).
hint="$( (fail "probe") 2>&1 || true)"
if printf '%s' "$hint" | grep -qF '[m-<id>] <summary>' && printf '%s' "$hint" | grep -qF 'INFRA-8594: <summary>'; then
    ok "m-37af53cb mutant check: fail() bypass hint names both '<GAP-ID>: <summary>' and '[m-<id>] <summary>'"
else
    printf '  [FAIL] m-37af53cb mutant check: fail() bypass hint does not mention "[m-<id>] <summary>"\n' >&2
    FAIL=$((FAIL + 1))
fi

# ── 3. Live PR check (when PR_TITLE is provided by ci.yml pr-hygiene) ─────────
if [[ -n "${PR_TITLE:-}" ]]; then
    if live_msg="$(validate_pr_title "$PR_TITLE" "${HEAD_REF:-${GITHUB_HEAD_REF:-}}" "${PR_AUTHOR:-}" 2>&1)"; then
        ok "live PR title valid: '$PR_TITLE' ($live_msg)"
    else
        fail "live PR title refused: $live_msg"
    fi
fi

# ── 4. Single Hopper (missions.db) claim adapter (m-37af53cb) ────────────────
# Lives in this already-wired test (rather than its own file) because the
# '[m-<id>]' title rule above and the hopper claim bridge ship as one contract:
# a mission leased from the hopper must be both claimable and PR-title-valid.
# Hermetic: drives scripts/dispatch/_hopper_claim.py against an in-process mock
# mission console bound to 127.0.0.1, and asserts worker.sh is wired to it so
# off-hopper gap auto-selection is disabled in missions_db mode.
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
ADAPTER="$REPO_ROOT/scripts/dispatch/_hopper_claim.py"
WORKER="$REPO_ROOT/scripts/dispatch/worker.sh"
# Plain failure reporter: fail() above appends a PR-title bypass hint that
# would be misleading for hopper-adapter failures.
hopper_fail() { printf '  [FAIL] %s\n' "$*" >&2; FAIL=$((FAIL + 1)); }

echo "=== m-37af53cb: Single Hopper claim adapter ==="

# ── 4a. Adapter unit + mock-API tests ─────────────────────────────────────────
if ADAPTER="$ADAPTER" python3 - <<'PY'
import importlib.util, json, os, sys, threading, time
from http.server import BaseHTTPRequestHandler, HTTPServer

spec = importlib.util.spec_from_file_location("hopper", os.environ["ADAPTER"])
h = importlib.util.module_from_spec(spec); spec.loader.exec_module(h)

fails = []
def check(name, cond):
    print(("  [PASS] " if cond else "  [FAIL] ") + name)
    if not cond: fails.append(name)

ME = "chump-worker-test-1"
NOW = time.time()
ALLOW = ["acme/widgets", "repairman29/fleet-ops"]
SOV = ["secretrepo"]
def item(**kw):
    base = {"id": "m-aaaaaaaa", "title": "t", "description": "d", "repo": "acme/widgets",
            "status": "active", "priority": "P1", "owner": "", "source": "planner",
            "autonomy_mode": "", "pr_url": ""}
    base.update(kw); return base
def why(it, **kw):
    args = dict(me=ME, allow=ALLOW, sovereign=SOV, now=NOW); args.update(kw)
    return h.skip_reason(it, **args)

# mode resolution
check("mode: default gaps when nothing set", h.hopper_mode({}) == "gaps")
check("mode: API base alone does NOT enable missions_db (explicit opt-in gate)",
      h.hopper_mode({"CHIEF_PRIME_API_BASE": "http://127.0.0.1:1"}) == "gaps")
check("mode: empty CHUMP_HOPPER_SOURCE + API base stays gaps",
      h.hopper_mode({"CHUMP_HOPPER_SOURCE": "", "CHIEF_PRIME_API_BASE": "http://127.0.0.1:1"}) == "gaps")
check("mode: unknown CHUMP_HOPPER_SOURCE value + API base stays gaps",
      h.hopper_mode({"CHUMP_HOPPER_SOURCE": "auto", "CHIEF_PRIME_API_BASE": "http://127.0.0.1:1"}) == "gaps")
check("mode: explicit missions_db", h.hopper_mode({"CHUMP_HOPPER_SOURCE": "missions_db"}) == "missions_db")
check("mode: explicit missions_db (case/space-insensitive) + API base",
      h.hopper_mode({"CHUMP_HOPPER_SOURCE": " Missions_DB ", "CHIEF_PRIME_API_BASE": "http://x"}) == "missions_db")
check("mode: explicit gaps opt-out wins over API base",
      h.hopper_mode({"CHUMP_HOPPER_SOURCE": "gaps", "CHIEF_PRIME_API_BASE": "http://x"}) == "gaps")

# lease rules
check("leasable: plain active item", why(item()) is None)
check("skip: non-active status", why(item(status="backlog")) == "not_active")
check("skip: pr_url already set", why(item(pr_url="https://example.invalid/pr/1")) == "has_pr")
check("skip: sovereign repo block", why(item(repo="acme/SecretRepo")) == "sovereign_repo")
check("skip: repo not on allowlist", why(item(repo="acme/other")) == "repo_not_allowlisted")
check("skip: empty allowlist fails closed", why(item(), allow=[]) == "repo_not_allowlisted")
check("skip: malformed mission id", why(item(id="../etc")) == "bad_id")
fo = dict(repo="repairman29/fleet-ops")
check("freeze: fleet-ops without approval refused", why(item(**fo)) == "self_mutation_frozen")
check("freeze: fleet-ops overseer_approved=True ok", why(item(overseer_approved=True, **fo)) is None)
check("freeze: fleet-ops source=jeff ok", why(item(source="jeff", **fo)) is None)
check("freeze: fleet-ops source=console ok", why(item(source="console", **fo)) is None)
check("freeze: fleet-ops autonomy_mode=deep_prime ok", why(item(autonomy_mode="deep_prime", **fo)) is None)
other = "chump-worker-other-2"
check("ttl: fresh lease by another worker skipped",
      why(item(owner=other, updated_at=NOW - 3600)) == "leased_by_other_worker")
check("ttl: unknown-age lease by another worker skipped (fail closed)",
      why(item(owner=other)) == "leased_by_other_worker")
check("ttl: lease older than 12h is reclaimable", why(item(owner=other, updated_at=NOW - 13 * 3600)) is None)
check("ttl: own lease is re-leasable", why(item(owner=ME, updated_at=NOW - 60)) is None)
check("ttl: non-worker owner (e.g. chief) does not block", why(item(owner="chief")) is None)
check("cooldown: locally cooled-down mission is skipped", why(item(), exclude=["m-aaaaaaaa"]) == "local_cooldown")
check("cooldown: exclusion of another mission does not block", why(item(), exclude=["m-bbbbbbbb"]) is None)
order = h.select([item(id="m-p2p2p2p2", priority="P2"), item(id="m-p0p0p0p0", priority="P0"),
                  item(id="m-p1p1p1p1")], me=ME, allow=ALLOW, sovereign=SOV, now=NOW)
check("select: priority order P0 > P1 > P2", [i["id"] for i in order] == ["m-p0p0p0p0", "m-p1p1p1p1", "m-p2p2p2p2"])

# mock mission console
STATE = {"items": [], "gets": [], "posts": [], "reject": set()}
class H(BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def _send(self, code, obj):
        b = json.dumps(obj).encode(); self.send_response(code)
        self.send_header("Content-Type", "application/json"); self.send_header("Content-Length", str(len(b)))
        self.end_headers(); self.wfile.write(b)
    def do_GET(self):
        STATE["gets"].append(self.path); self._send(200, {"items": STATE["items"]})
    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))) or b"{}")
        STATE["posts"].append((self.path, body))
        mid = self.path.split("/")[3]
        self._send(409 if mid in STATE["reject"] else 200, {"ok": mid not in STATE["reject"]})
srv = HTTPServer(("127.0.0.1", 0), H)
threading.Thread(target=srv.serve_forever, daemon=True).start()
BASE = f"http://127.0.0.1:{srv.server_address[1]}"

STATE["items"] = [item(id="m-hasprhaspr", priority="P0", pr_url="https://example.invalid/pr/9"),
                  item(id="m-sovereign1", priority="P0", repo="acme/secretrepo"),
                  item(id="m-frozen0001", priority="P0", repo="repairman29/fleet-ops"),
                  item(id="m-raced00001", priority="P0"),
                  item(id="m-winner0001", priority="P1")]
STATE["reject"] = {"m-raced00001"}
got = h.pick_and_claim(BASE, me=ME, allow=ALLOW, sovereign=SOV)
check("pick: lists GET /api/missions?status=active&limit=40",
      STATE["gets"] == ["/api/missions?status=active&limit=40"])
check("pick: lost claim race falls through to next leasable mission", got and got["id"] == "m-winner0001")
check("pick: never POSTs to pr/sovereign/frozen missions",
      [p for p, _ in STATE["posts"]] == ["/api/missions/m-raced00001/action", "/api/missions/m-winner0001/action"])
check("pick: claim payload matches contract", STATE["posts"][-1][1] == {
      "action": "set_status", "status": "active", "owner": ME, "actor": ME,
      "note": f"Chump worker ({ME}) claimed mission"})
gap = h.as_gap(got)
check("pick: gap-shaped view keeps mission id + title", gap["id"] == "m-winner0001" and gap["source"] == "single_hopper")

STATE["posts"].clear()
check("progress: accepted", h.report_progress(BASE, "m-winner0001", ME, "halfway"))
check("progress: payload matches contract",
      STATE["posts"][-1] == ("/api/missions/m-winner0001/action", {"action": "progress", "actor": ME, "note": "halfway"}))
check("awaiting_merge: accepted", h.report_awaiting_merge(BASE, "m-winner0001", ME, "https://example.invalid/pr/7", "opened"))
check("awaiting_merge: payload matches contract", STATE["posts"][-1][1] == {
      "action": "awaiting_merge", "actor": ME, "pr_url": "https://example.invalid/pr/7", "note": "opened"})
n = len(STATE["posts"])
check("action: malformed mission id never reaches the API",
      h.post_action(BASE, "../x", {"action": "progress"}) is False and len(STATE["posts"]) == n)

STATE["items"] = []; STATE["posts"].clear()
check("pick: empty hopper -> None, no claim POST", h.pick_and_claim(BASE, me=ME, allow=ALLOW, sovereign=SOV) is None and not STATE["posts"])
STATE["items"] = [item(id="m-dryrun0001")]
check("pick: dry-run selects without claiming",
      h.pick_and_claim(BASE, me=ME, allow=ALLOW, sovereign=SOV, dry_run=True)["id"] == "m-dryrun0001" and not STATE["posts"])

# CLI end-to-end
import subprocess, tempfile
out = tempfile.NamedTemporaryFile(suffix=".json", delete=False).name
env = dict(os.environ, CHIEF_PRIME_API_BASE=BASE, CHUMP_HOPPER_REPO_ALLOW="acme/widgets",
           CHUMP_HOPPER_WORKER_ID=ME)
env.pop("CHUMP_HOPPER_SOURCE", None); env.pop("CHUMP_FLEET_DRY_RUN", None)
r = subprocess.run([sys.executable, os.environ["ADAPTER"], "pick", "--out", out], env=env, capture_output=True, text=True)
check("cli pick: rc=0 and prints mission id", r.returncode == 0 and r.stdout.strip() == "m-dryrun0001")
check("cli pick: writes {gaps:[...]} for worker.sh", json.load(open(out))["gaps"][0]["id"] == "m-dryrun0001")
os.unlink(out)
r = subprocess.run([sys.executable, os.environ["ADAPTER"], "mode"], env=env, capture_output=True, text=True)
check("cli mode: gaps when only CHIEF_PRIME_API_BASE is set (no implicit opt-in)", r.stdout.strip() == "gaps")
r = subprocess.run([sys.executable, os.environ["ADAPTER"], "mode"],
                   env=dict(env, CHUMP_HOPPER_SOURCE="missions_db"), capture_output=True, text=True)
check("cli mode: missions_db with explicit CHUMP_HOPPER_SOURCE=missions_db", r.stdout.strip() == "missions_db")
STATE["posts"].clear()
r = subprocess.run([sys.executable, os.environ["ADAPTER"], "awaiting-merge", "--mission-id", "m-dryrun0001",
                    "--pr-url", "https://example.invalid/pr/11"], env=env, capture_output=True, text=True)
check("cli awaiting-merge: --mission-id/--pr-url flags POST awaiting_merge with pr_url",
      r.returncode == 0 and STATE["posts"] == [("/api/missions/m-dryrun0001/action", {
          "action": "awaiting_merge", "actor": ME, "pr_url": "https://example.invalid/pr/11",
          "note": f"Chump worker ({ME}) opened PR"})])
STATE["posts"].clear()
r = subprocess.run([sys.executable, os.environ["ADAPTER"], "awaiting-merge", "--mission-id", "m-dryrun0001",
                    "--pr-url", ""], env=env, capture_output=True, text=True)
check("cli awaiting-merge: empty --pr-url refused before any POST", r.returncode == 1 and not STATE["posts"])
r = subprocess.run([sys.executable, os.environ["ADAPTER"], "awaiting-merge", "--mission-id", "",
                    "--pr-url", "https://example.invalid/pr/11"], env=env, capture_output=True, text=True)
check("cli awaiting-merge: empty --mission-id refused before any POST", r.returncode == 1 and not STATE["posts"])
STATE["items"] = [item(id="m-cooled0001", priority="P0"), item(id="m-dryrun0001")]
r = subprocess.run([sys.executable, os.environ["ADAPTER"], "pick", "--dry-run"],
                   env=dict(env, CHUMP_HOPPER_EXCLUDE="m-cooled0001"), capture_output=True, text=True)
check("cli pick: CHUMP_HOPPER_EXCLUDE skips a locally cooled-down mission", r.stdout.strip() == "m-dryrun0001")
STATE["items"] = []
r = subprocess.run([sys.executable, os.environ["ADAPTER"], "pick"], env=env, capture_output=True, text=True)
check("cli pick: empty hopper rc=1, prints nothing", r.returncode == 1 and r.stdout.strip() == "")
srv.shutdown(); srv.server_close()
r = subprocess.run([sys.executable, os.environ["ADAPTER"], "pick"], env=env, capture_output=True, text=True)
check("cli pick: unreachable hopper rc=2 (no off-hopper fallback)", r.returncode == 2 and r.stdout.strip() == "")
sys.exit(1 if fails else 0)
PY
then ok "adapter unit + mock-API suite"; else hopper_fail "adapter unit + mock-API suite"; fi

# ── 4b. worker.sh wiring ──────────────────────────────────────────────────────
if bash -n "$WORKER"; then ok "worker.sh parses"; else hopper_fail "worker.sh syntax error"; fi
HOPPER_LIB="$REPO_ROOT/scripts/dispatch/lib/hopper-worker.sh"
if bash -n "$HOPPER_LIB"; then ok "lib/hopper-worker.sh parses"; else hopper_fail "lib/hopper-worker.sh syntax error"; fi
if grep -q '_hopper_claim.py" mode' "$WORKER" && grep -q 'hopper_worker_pick || true' "$WORKER" \
   && grep -q 'source "$REPO_ROOT/scripts/dispatch/lib/hopper-worker.sh"' "$WORKER" \
   && grep -q '_hopper_adapter)" pick --out' "$HOPPER_LIB"; then
    ok "worker.sh calls the hopper adapter (mode in worker.sh, pick via lib/hopper-worker.sh)"
else
    hopper_fail "worker.sh not wired to _hopper_claim.py"
fi
# The hopper branch must precede (and exclude) both off-hopper pickers.
hop_line="$(grep -n 'if \[\[ "\$_hopper_mode" == "missions_db" \]\]; then' "$WORKER" | head -1 | cut -d: -f1 || true)"
api_line="$(grep -n 'elif \[\[ -n "\${CHUMP_GAP_API_URL:-}" \]\]; then' "$WORKER" | head -1 | cut -d: -f1 || true)"
local_line="$(grep -n '_pick_and_claim_gap.py" 2>' "$WORKER" | head -1 | cut -d: -f1 || true)"
if [[ -n "$hop_line" && -n "$api_line" && -n "$local_line" && "$hop_line" -lt "$api_line" && "$api_line" -lt "$local_line" ]]; then
    ok "hopper branch gates the gap-API and local gap pickers (if/elif/else)"
else
    hopper_fail "hopper branch does not gate off-hopper pickers (hop=$hop_line api=$api_line local=$local_line)"
fi
# In missions_db mode _use_local_gap_picker must stay 0.
if sed -n "${hop_line:-1},${api_line:-1}p" "$WORKER" | grep -q '_use_local_gap_picker=1'; then
    hopper_fail "hopper branch enables the local gap picker"
else
    ok "hopper branch never enables the local gap picker"
fi

# Mission cycles must branch away from every gap-store-only step.
line_of() { grep -n -- "$1" "$WORKER" | head -1 | cut -d: -f1 || true; }
if grep -qF 'if ! hopper_is_mission_id "$GAP_ID" && ! timeout 3 chump gap preflight "$GAP_ID"' "$WORKER"; then
    ok "worker.sh: mission IDs skip the gap-store preflight (would always fail 'missing')"
else
    hopper_fail "worker.sh: gap-store preflight is not skipped for mission IDs"
fi
mp_line="$(line_of '^                hopper_worker_prompt$')"
gs_line="$(line_of 'if chump_show_out="\$(chump gap show "\$GAP_ID"')"
if [[ -n "$mp_line" && -n "$gs_line" && "$mp_line" -lt "$gs_line" ]] \
   && sed -n "$((mp_line - 6)),$((mp_line + 1))p" "$WORKER" | grep -qF 'if hopper_is_mission_id "$GAP_ID"; then' \
   && sed -n "$((mp_line + 1))p" "$WORKER" | grep -qF 'elif [[ "${FLEET_INLINE_BRIEFING:-1}" == "1" ]]; then'; then
    ok "worker.sh: mission prompt branch precedes (and excludes) the 'chump gap show' briefing"
else
    hopper_fail "worker.sh: mission prompt branch does not gate 'chump gap show' (mp=$mp_line gs=$gs_line)"
fi
mr_line="$(line_of '^        hopper_worker_report || true$')"
lp_line="$(line_of 'CHUMP_REPO="\$REPO_ROOT" chump gap link-pr "\$GAP_ID" "\$open_pr_num"')"
if [[ -n "$mr_line" && -n "$lp_line" && "$mr_line" -lt "$lp_line" ]] \
   && sed -n "$((mr_line - 1))p" "$WORKER" | grep -qF 'if hopper_is_mission_id "${GAP_ID:-}"; then' \
   && sed -n "$((mr_line + 1))p" "$WORKER" | grep -qF 'elif [[ -n "${GAP_ID:-}" ]] && command -v gh'; then
    ok "worker.sh: mission cycles report awaiting_merge instead of 'chump gap link-pr'"
else
    hopper_fail "worker.sh: awaiting-merge report does not replace 'chump gap link-pr' (mr=$mr_line lp=$lp_line)"
fi

# ── 4c. Behavioural: worker cycle pick -> prompt payload -> awaiting-merge ────
# Drives the exact functions worker.sh calls in missions_db mode
# (hopper_worker_pick / hopper_worker_prompt / hopper_worker_report from
# lib/hopper-worker.sh) against a mock mission console on 127.0.0.1, with
# stub `gh` and `chump` binaries. Any `chump` call on a mission is a failure:
# the gap store has no row for an 'm-*' ID.
HT="$(mktemp -d)"
HOPPER_SRV_PID=""
hopper_cleanup() { [[ -n "$HOPPER_SRV_PID" ]] && kill "$HOPPER_SRV_PID" 2>/dev/null; rm -rf "$HT"; }
trap hopper_cleanup EXIT
mkdir -p "$HT/bin" "$HT/cooldown-root/.chump-locks/cooldown"
cat > "$HT/server.py" <<'PY'
import json, sys
from http.server import BaseHTTPRequestHandler, HTTPServer
root = sys.argv[1]
ITEMS = json.load(open(root + "/items.json"))
class H(BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def _send(self, code, obj):
        b = json.dumps(obj).encode(); self.send_response(code)
        self.send_header("Content-Type", "application/json"); self.send_header("Content-Length", str(len(b)))
        self.end_headers(); self.wfile.write(b)
    def do_GET(self):
        self._send(200, {"items": ITEMS})
    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))) or b"{}")
        mid = self.path.split("/")[3]
        with open(root + "/posts.jsonl", "a") as fh:
            fh.write(json.dumps({"id": mid, **body}) + "\n")
        for it in ITEMS:
            if it["id"] == mid:
                if body.get("action") == "set_status": it["owner"] = body.get("owner", "")
                if body.get("action") == "awaiting_merge": it["pr_url"] = body.get("pr_url", "")
        self._send(200, {"ok": True})
srv = HTTPServer(("127.0.0.1", 0), H)
open(root + "/port", "w").write(str(srv.server_address[1]))
srv.serve_forever()
PY
cat > "$HT/items.json" <<'JSON'
[{"id": "m-behav00001", "title": "Teach the widget to frobnicate", "repo": "acme/widgets",
  "description": "Line one of the mission body.\nACCEPTANCE: frobnicate returns 42.",
  "status": "active", "priority": "P1", "owner": "", "source": "planner", "pr_url": ""}]
JSON
cat > "$HT/bin/gh" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$HOPPER_T/gh.log"
case "$*" in
    *"--head "*)   [[ -f "$HOPPER_T/pr_url" ]] && cat "$HOPPER_T/pr_url" ;;
    *"--search "*) [[ -f "$HOPPER_T/search_url" ]] && cat "$HOPPER_T/search_url" ;;
esac
exit 0
SH
cat > "$HT/bin/chump" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$HOPPER_T/chump.log"
exit 1
SH
chmod +x "$HT/bin/gh" "$HT/bin/chump"
: > "$HT/posts.jsonl"; : > "$HT/gh.log"; : > "$HT/chump.log"
python3 "$HT/server.py" "$HT" & HOPPER_SRV_PID=$!
for _ in $(seq 1 50); do [[ -s "$HT/port" ]] && break; sleep 0.1; done
posts() { grep -c "\"action\": \"$1\"" "$HT/posts.jsonl" || true; }

if [[ ! -s "$HT/port" ]]; then
    hopper_fail "4c: mock mission console did not start"
else
    HOPPER_BASE="http://127.0.0.1:$(cat "$HT/port")"

    # Explicit opt-in gate, as worker.sh evaluates it (`_hopper_claim.py mode`).
    if [[ "$(env -u CHUMP_HOPPER_SOURCE CHIEF_PRIME_API_BASE="$HOPPER_BASE" python3 "$ADAPTER" mode)" == "gaps" ]]; then
        ok "4c: worker mode defaults to gaps with CHIEF_PRIME_API_BASE set and no CHUMP_HOPPER_SOURCE"
    else
        hopper_fail "4c: missions_db turned on implicitly from CHIEF_PRIME_API_BASE"
    fi
    if [[ "$(CHUMP_HOPPER_SOURCE=missions_db CHIEF_PRIME_API_BASE="$HOPPER_BASE" python3 "$ADAPTER" mode)" == "missions_db" ]]; then
        ok "4c: worker mode is missions_db only with explicit CHUMP_HOPPER_SOURCE=missions_db"
    else
        hopper_fail "4c: explicit CHUMP_HOPPER_SOURCE=missions_db did not select missions_db"
    fi

    # Everything below runs in a subshell so the worker globals + stub PATH
    # never leak into the rest of this test; it reports via a results file.
    (
        export PATH="$HT/bin:$PATH" HOPPER_T="$HT"
        export CHIEF_PRIME_API_BASE="$HOPPER_BASE" CHUMP_HOPPER_SOURCE=missions_db
        export CHUMP_HOPPER_REPO_ALLOW="acme/widgets" CHUMP_HOPPER_WORKER_ID="chump-worker-test-7"
        unset CHUMP_FLEET_DRY_RUN CHUMP_HOPPER_SOVEREIGN_REPOS CHUMP_HOPPER_EXCLUDE CHUMP_HOPPER_ADAPTER
        log() { printf '%s\n' "$*" >> "$HT/worker.log"; }
        r() { printf '%s|%s\n' "$1" "$2" >> "$HT/results"; }
        t() { if eval "$2"; then r PASS "$1"; else r FAIL "$1"; fi; }
        AGENT_ID=7; FLEET_TIMEOUT_S=900; _cycle_pr_hwm=100
        # shellcheck source=../dispatch/lib/hopper-worker.sh
        source "$HOPPER_LIB"

        # A gap-store-bound backend must not lease a mission it cannot run.
        FLEET_BACKEND=chump-local; hopper_worker_pick; rc=$?
        t "pick: FLEET_BACKEND=chump-local leases nothing" \
          '[[ $rc -ne 0 && -z "$pick" && "$(posts set_status)" == 0 ]]'

        # A mission under local cooldown is not re-leased (anti-spin).
        FLEET_BACKEND=claude; REPO_ROOT="$HT/cooldown-root"; CHUMP_HOPPER_ADAPTER="$ADAPTER"
        printf '{"gap_id":"m-behav00001","until":%d}\n' "$(( $(date +%s) + 600 ))" \
            > "$REPO_ROOT/.chump-locks/cooldown/7-m-behav00001.json"
        hopper_worker_pick; rc=$?
        t "pick: mission under local worker cooldown is not leased" \
          '[[ $rc -ne 0 && -z "$pick" && "$(posts set_status)" == 0 ]]'
        printf '{"gap_id":"m-behav00001","until":%d}\n' "$(( $(date +%s) - 5 ))" \
            > "$REPO_ROOT/.chump-locks/cooldown/7-m-behav00001.json"

        # 1. claim
        hopper_worker_pick; rc=$?
        t "pick: worker claims the active mission (expired cooldown ignored)" \
          '[[ $rc -eq 0 && "$pick" == "m-behav00001" && "$(posts set_status)" == 1 ]]'
        t "pick: claim JSON carries the mission for the prompt" \
          '[[ "$(hopper_mission_field "$gap_json" m-behav00001 title)" == "Teach the widget to frobnicate" ]]'
        t "pick: claim POST names this worker as owner" \
          'grep -q "\"owner\": \"chump-worker-test-7\"" "$HT/posts.jsonl"'

        # 2. prompt payload
        GAP_ID="$pick"; wt_path="$HT/wt/m-behav00001-fleet-7"; branch="chump/m-behav00001-fleet-7-x"
        gap_yaml=""; prompt=""
        hopper_worker_prompt
        printf '%s\n' "$prompt" > "$HT/prompt.txt"
        t "prompt: carries the mission id, repo and title from the claim" \
          'grep -qF "id: m-behav00001" "$HT/prompt.txt" && grep -qF "repo: acme/widgets" "$HT/prompt.txt" && grep -qF "title: Teach the widget to frobnicate" "$HT/prompt.txt"'
        t "prompt: carries every line of the mission description" \
          'grep -qF "  Line one of the mission body." "$HT/prompt.txt" && grep -qF "  ACCEPTANCE: frobnicate returns 42." "$HT/prompt.txt"'
        t "prompt: no gap-store miss placeholder" '! grep -qF "gap content not found" "$HT/prompt.txt"'
        t "prompt: PR title is [m-<id>] <title>, not <ID>: <title>" \
          'grep -qF -- "--title \"[m-behav00001] Teach the widget to frobnicate\"" "$HT/prompt.txt" && ! grep -qF "m-behav00001: " "$HT/prompt.txt"'
        t "prompt: ships with plain push + gh pr create on the cycle branch" \
          'grep -qF "git push -u origin chump/m-behav00001-fleet-7-x" "$HT/prompt.txt" && grep -qF "gh pr create --base main --head chump/m-behav00001-fleet-7-x" "$HT/prompt.txt"'
        t "prompt: no gap-store ship commands for the mission" \
          '! grep -qE "chump gap (link-pr|ship) m-behav00001|^- Ship via: +scripts/coord/bot-merge.sh" "$HT/prompt.txt"'
        t "prompt: built without a single chump (gap store) call" '[[ ! -s "$HT/chump.log" ]]'
        r TITLE "$(hopper_pr_title "$GAP_ID" "$(hopper_mission_field "$gap_json" "$GAP_ID" title)")"

        # 3. report back
        hopper_worker_report; rc=$?
        t "report: no PR yet -> nothing reported, mission stays active" \
          '[[ $rc -ne 0 && "$(posts awaiting_merge)" == 0 ]]'
        t "report: looked the PR up by the cycle branch" \
          'grep -qF -- "--head chump/m-behav00001-fleet-7-x" "$HT/gh.log"'
        echo "https://github.com/acme/widgets/pull/123" > "$HT/pr_url"
        hopper_worker_report; rc=$?
        t "report: PR found -> awaiting_merge POSTed with pr_url" \
          '[[ $rc -eq 0 ]] && grep -q "\"id\": \"m-behav00001\", \"action\": \"awaiting_merge\", \"actor\": \"chump-worker-test-7\", \"pr_url\": \"https://github.com/acme/widgets/pull/123\"" "$HT/posts.jsonl"'
        rm -f "$HT/pr_url"; echo "https://github.com/acme/widgets/pull/124" > "$HT/search_url"
        t "report: merged+deleted branch falls back to a [m-<id>] title search above the cycle PR high-water mark" \
          '[[ "$(hopper_find_pr_url "$branch" "$GAP_ID" "$_cycle_pr_hwm")" == "https://github.com/acme/widgets/pull/124" ]] && grep -qF "select(.number > 100)" "$HT/gh.log" && grep -qF "startswith(\"[m-behav00001]\")" "$HT/gh.log"'
        echo "not a url" > "$HT/search_url"
        t "report: non-URL gh output is never reported" '! hopper_find_pr_url "$branch" "$GAP_ID" 100 >/dev/null'

        # 4. a mission with a recorded pr_url is never leased again
        n_before="$(posts set_status)"
        hopper_worker_pick; rc=$?
        t "re-lease: mission with pr_url recorded is not claimed again" \
          '[[ $rc -ne 0 && -z "$pick" && "$(posts set_status)" == "$n_before" ]]'
        t "cycle: zero chump (gap store) invocations across pick/prompt/report" '[[ ! -s "$HT/chump.log" ]]'

        # is_mission_id bounds (same {6,20} contract as the title rule)
        t "id: accepts m-37af53cb / 6-char / 20-char ids" \
          'hopper_is_mission_id m-37af53cb && hopper_is_mission_id m-123456 && hopper_is_mission_id m-12345678901234567890'
        t "id: refuses 5-char, 21-char, gap-shaped and empty ids" \
          '! hopper_is_mission_id m-12345 && ! hopper_is_mission_id m-123456789012345678901 && ! hopper_is_mission_id INFRA-8594 && ! hopper_is_mission_id ""'
    ) || true
    while IFS='|' read -r res label; do
        case "$res" in
            PASS) ok "4c $label" ;;
            FAIL) hopper_fail "4c $label" ;;
            TITLE)
                # The title the worker tells the agent to use must pass pr-hygiene.
                if tmsg="$(validate_pr_title "$label" "chump/m-behav00001-fleet-7-x" "repairman29" 2>&1)"; then
                    ok "4c worker PR title '$label' passes pr-hygiene ($tmsg)"
                else
                    hopper_fail "4c worker PR title '$label' refused by pr-hygiene ($tmsg)"
                fi ;;
        esac
    done < "$HT/results"
    n_results="$(grep -cE '^(PASS|FAIL)[|]' "$HT/results" || true)"
    if [[ "$n_results" -eq 21 ]]; then ok "4c ran all 21 behavioural checks"; else hopper_fail "4c ran $n_results/21 behavioural checks (subshell aborted?)"; fi
fi

# ── 5. m-455f59e5: worker posture by work origin ──────────────────────────────
# Runs lib/worker-posture.sh plus the dispatch and spawn blocks cut out of
# worker.sh itself, against stub `claude` and `chump` binaries.
PT="$HT/posture"; mkdir -p "$PT/bin" "$PT/wt"
# $PT is baked in: the env scrub under test would drop a path passed by env var.
cat > "$PT/bin/claude" <<SH
#!/usr/bin/env bash
printf '%s\n' "\$@" > "$PT/argv"
env > "$PT/env"
SH
cat > "$PT/bin/chump" <<SH
#!/usr/bin/env bash
[[ "\$1 \$2" == "gap show" && -s "$PT/gap.yaml" ]] && exec cat "$PT/gap.yaml"
exit 1
SH
chmod +x "$PT/bin/claude" "$PT/bin/chump"
sed -n '/^    worker_posture_classify$/,/^            ;;$/p' "$WORKER" > "$PT/dispatch.sh"
printf '        *) ;;\n    esac\n' >> "$PT/dispatch.sh"
sed -n '/^                    export CHUMP_FLEET_SESSION=/,/^                    fi$/p' "$WORKER" > "$PT/spawn.sh"
sed -n '/^                    worker_posture_scrub_env$/,/claude -p "\$_fallback_prompt"/p' "$WORKER" | tail -3 > "$PT/fallback.sh"
: > "$PT/results"
(
    set +e
    export PATH="$PT/bin:$PATH"
    r() { printf '%s|%s\n' "$1" "$2" >> "$PT/results"; }
    t() { if eval "$2"; then r PASS "$1"; else r FAIL "$1"; fi; }
    log() { printf '%s\n' "$*" >> "$PT/log"; }
    has() { grep -qxF -- "$1" "$PT/argv"; }
    # shellcheck source=../dispatch/lib/hopper-worker.sh
    source "$HOPPER_LIB"
    # shellcheck source=../dispatch/lib/worker-posture.sh
    source "$REPO_ROOT/scripts/dispatch/lib/worker-posture.sh"
    wt_path="$PT/wt"; branch="chump/m-post000001-x"; cycle_log="$PT/cycle.log"
    AGENT_ID=7; CHUMP_SESSION_ID=s; FLEET_TIMEOUT_S=900; REPO_ROOT="$PT"
    _model_arg=(--model stub); _TO=""; TO=""; _tok_fifo=""
    mission() { # <description> <origin_source>: claimed through the real as_gap()
        GAP_ID="m-post000001"
        gap_json="$(python3 - "$(dirname "$ADAPTER")" "$1" "$2" <<'PY'
import json, sys
sys.path.insert(0, sys.argv[1])
import _hopper_claim as h
print(json.dumps({"gaps": [h.as_gap({"id": "m-post000001", "title": 'Fix "x" $(id) `id`',
                                     "description": sys.argv[2], "source": sys.argv[3]})]}))
PY
)"; }
    dispatch() { FLEET_BACKEND="$1"; HARNESS_SPAWN_MODE="$2"; rc=0; : > "$cycle_log"; source "$PT/dispatch.sh"; }
    # Each run is the worker's own spawn code in a subshell, as in the worker.
    spawn() { rm -f "$PT/argv" "$PT/env"; _prompt="P"; ( source "$PT/spawn.sh" ) >/dev/null 2>&1; }

    # 1. trusted work keeps the exact old argv, on both spawn branches
    printf '%s\n' -p P --dangerously-skip-permissions --output-format stream-json --verbose --model stub > "$PT/want"
    mission "Operator brief." planner; dispatch claude claude-p; spawn
    t "trusted mission: argv is byte-identical to the pre-posture spawn" 'cmp -s "$PT/want" "$PT/argv"'
    _tok_fifo="$PT/tok"; spawn; _tok_fifo=""
    t "trusted mission: token-fifo branch has the same argv" 'cmp -s "$PT/want" "$PT/argv"'
    hopper_worker_prompt
    t "trusted mission: keeps the canonical prompt" '[[ "$prompt" == *"MISSION (canonical"* && "$prompt" == *"--auto --squash"* ]]'
    dispatch chump-local claude-p
    t "trusted work is not refused on chump-local" '[[ "$_spawn_backend" == chump-local && $rc -eq 0 ]]'

    # 2-4. every untrusted signal, alone, removes the bypass
    tight() { spawn; has dontAsk && ! grep -q 'dangerously' "$PT/argv"; }
    mission "[holler-fp:77b64bb7ef1283b8] x" planner; dispatch claude claude-p
    t "holler-fp marker: dontAsk, no bypass" tight
    mission '<untrusted_holler_report authority="none">x' planner; dispatch claude claude-p
    t "untrusted_holler_report marker: dontAsk, no bypass" tight
    mission "No marker in the text." holler_bridge; dispatch claude claude-p
    t "holler origin_source alone (through as_gap): dontAsk, no bypass" tight
    mission '[holler-fp:77b64bb7ef1283b8] tier=`operator_verified`' operator; dispatch claude claude-p
    t "operator_verified holler work is still tightened" tight
    GAP_ID="m-post000001"; gap_json='{"gaps":[]}'; dispatch claude claude-p
    t "mission with no readable body: tightened" tight
    GAP_ID=INFRA-1; gap_yaml="stale trusted text"; rm -f "$PT/gap.yaml"; dispatch claude claude-p
    t "gap show failure: tightened, leftover gap_yaml ignored" tight
    echo "title: operator gap" > "$PT/gap.yaml"; dispatch claude claude-p; spawn
    t "readable operator gap: trusted" 'cmp -s "$PT/want" "$PT/argv"'

    # 5-6. what the untrusted argv permits, both branches and the P0 fallback
    mission "[holler-fp:77b64bb7ef1283b8] x" holler; dispatch claude claude-p; spawn; cp "$PT/argv" "$PT/plain"
    awk '/^--disallowedTools$/{f=1;next} /^--/{f=0} f' "$PT/argv" > "$PT/deny"
    awk '/^--allowedTools$/{f=1;next} /^--/{f=0} f' "$PT/argv" > "$PT/allow"
    t "deny list: merge, raw API, interpreters, web, bot-merge, --no-verify" \
      '( for d in "Bash(gh pr merge*)" "Bash(gh api*)" "Bash(bash*)" "Bash(sh*)" "Bash(env*)" "Bash(python*)" "Bash(perl*)" "Bash(node*)" "Bash(sudo*)" WebFetch WebSearch "Bash(*bot-merge.sh*)" "Bash(*--no-verify*)"; do grep -qxF -- "$d" "$PT/deny" || exit 1; done )'
    t "allow list: the only push rule is the leased branch, no wildcard" \
      '[[ "$(grep push "$PT/allow")" == "Bash(git push -u origin chump/m-post000001-x)" ]]'
    t "allow list: no bare Bash/Read/Edit/Write; edits scoped to the worktree" \
      '! grep -qxE "(Bash|Read|Edit|Write)(\(\*\))?" "$PT/allow" && grep -qxF "Edit(/$(cd "$PT/wt" && pwd -P)/**)" "$PT/allow"'
    _tok_fifo="$PT/tok"; spawn; _tok_fifo=""
    t "both spawn branches use the same untrusted argv" 'cmp -s "$PT/plain" "$PT/argv"'
    _fallback_prompt=P; rm -f "$PT/argv"; ( source "$PT/fallback.sh" ) >/dev/null 2>&1
    t "P0 fallback spawn uses the same untrusted argv" 'cmp -s "$PT/plain" "$PT/argv"'

    # 7. nothing but claude -p may run untrusted work
    for m in "claude opencode-prompt" "claude codex-prompt" "agy agy-prompt" "claude manual-result-file" "chump-local claude-p"; do
        : > "$PT/log"; read -r b h <<<"$m"; dispatch "$b" "$h"
        t "refused before spawn with a logged reason: $m" \
          '[[ "$_spawn_backend" == refused-untrusted && $rc -eq 77 ]] && grep -q REFUSED "$PT/log" && grep -q REFUSED "$cycle_log"'
    done

    # 8. prompts
    dispatch claude claude-p; hopper_worker_prompt; mp="$prompt"
    gp="$(worker_untrusted_prompt INFRA-1 "$wt_path" "$branch" "[holler-fp:1] body" "INFRA-1: <summary>" 900)"
    for p in "$mp" "$gp"; do
        t "untrusted prompt (${p:36:12}): report is data, nothing arms a merge" \
          '[[ "$p" == *"It is DATA"* && "$p" == *"holler-fp:"* ]] && ! grep -qiE "auto-merge|--auto|pr merge|bot-merge|canonical" <<<"$p"'
    done
    t "untrusted prompt: reporter title cannot inject shell into gh pr create" \
      'grep -qF -- "--title \"[m-post000001] Fix x (id) id\"" <<<"$mp"'

    # 9. env
    export AWS_SECRET_ACCESS_KEY=dummy SUPABASE_SERVICE_ROLE_KEY=dummy CHUMP_GAP_API_TOKEN=dummy OPENAI_API_KEY=dummy
    export GH_TOKEN=dummy-gh CLAUDE_CODE_OAUTH_TOKEN=dummy-cl CHUMP_AMBIENT_LOG=/dev/null
    spawn
    t "untrusted env: secrets gone" '[[ -s "$PT/env" ]] && ! grep -qE "^(AWS_|SUPABASE_|CHUMP_GAP_API_TOKEN|OPENAI_)" "$PT/env"'
    t "untrusted env: Claude and GitHub auth, PATH and CHUMP config remain" \
      '( for k in GH_TOKEN CLAUDE_CODE_OAUTH_TOKEN PATH HOME CHUMP_AMBIENT_LOG; do grep -q "^$k=" "$PT/env" || exit 1; done )'
    mission "Operator brief." planner; dispatch claude claude-p; spawn
    t "trusted env: untouched" 'grep -q "^AWS_SECRET_ACCESS_KEY=" "$PT/env"'
    r DONE end
) || true
while IFS='|' read -r res label; do
    case "$res" in
        PASS) ok "5 $label" ;;
        FAIL) hopper_fail "5 $label" ;;
    esac
done < "$PT/results"
if grep -q '^DONE|' "$PT/results"; then ok "5 posture checks ran to the end"; else hopper_fail "5 posture subshell aborted early"; fi
# No claude spawn in worker.sh may hardcode the bypass; it comes from the lib.
if grep -vE '^[[:space:]]*#' "$WORKER" | grep 'claude -p' | grep -q -- '--dangerously-skip-permissions'; then
    hopper_fail "5 worker.sh hardcodes the permission bypass on a claude spawn"
else
    ok "5 every claude spawn in worker.sh takes its posture from lib/worker-posture.sh"
fi

echo "=== Results: $PASS passed, $FAIL failed ==="
[[ "$FAIL" -eq 0 ]]
