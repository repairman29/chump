#!/usr/bin/env bash
# test-pr-title-gap-id.sh — INFRA-8594
#
# Refuses a PR whose title:
#   1. Equals or derives from its head branch name (e.g. 'claude/infra 8588'
#      derived from branch 'claude/infra-8588', or any '<prefix>/<slug>'
#      branch-shaped title without a colon), OR
#   2. Lacks a canonical uppercase gap ID (DOMAIN-NNNN, e.g. 'INFRA-8594: ...',
#      'fix(INFRA-8594): ...', or 'fix(ci): ... (INFRA-8594)').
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
    printf '  How to bypass cleanly: retitle the PR with a leading gap ID (e.g. "INFRA-8594: <summary>" or "fix(INFRA-8594): <summary>"), or if this is a sanctioned automated bot PR, add its pattern + reason to allowlist_reason() in scripts/ci/test-pr-title-gap-id.sh\n' >&2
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

    printf "title '%s' lacks a leading or conventional-commit gap ID (DOMAIN-NNNN) or Single-Hopper mission ID ([m-<id>])" "$title"
    return 1
}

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
    "[x-37af53cb] wrong bracket prefix|prime/x|repairman29|bracketed non-mission prefix" \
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
check("mode: missions_db by default when CHIEF_PRIME_API_BASE set",
      h.hopper_mode({"CHIEF_PRIME_API_BASE": "http://127.0.0.1:1"}) == "missions_db")
check("mode: explicit missions_db", h.hopper_mode({"CHUMP_HOPPER_SOURCE": "missions_db"}) == "missions_db")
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
check("cli mode: missions_db when API base set", r.stdout.strip() == "missions_db")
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
if grep -q '_hopper_claim.py" mode' "$WORKER" && grep -q '_hopper_claim.py" pick --out' "$WORKER"; then
    ok "worker.sh calls the hopper adapter (mode + pick)"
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

echo "=== Results: $PASS passed, $FAIL failed ==="
[[ "$FAIL" -eq 0 ]]
