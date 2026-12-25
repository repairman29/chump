#!/usr/bin/env bash
# test-hopper-claim.sh — Single Hopper (missions.db) claim adapter (m-37af53cb)
#
# Hermetic: drives scripts/dispatch/_hopper_claim.py against an in-process
# mock mission console bound to 127.0.0.1, and asserts worker.sh is wired to
# it so off-hopper gap auto-selection is disabled in missions_db mode.
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
ADAPTER="$REPO_ROOT/scripts/dispatch/_hopper_claim.py"
WORKER="$REPO_ROOT/scripts/dispatch/worker.sh"
PASS=0; FAIL=0
ok()   { echo "  [PASS] $1"; PASS=$((PASS+1)); }
fail() { echo "  [FAIL] $1"; FAIL=$((FAIL+1)); }

echo "=== m-37af53cb: Single Hopper claim adapter ==="

# ── 1. Adapter unit + mock-API tests ─────────────────────────────────────────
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
then ok "adapter unit + mock-API suite"; else fail "adapter unit + mock-API suite"; fi

# ── 2. worker.sh wiring ──────────────────────────────────────────────────────
if bash -n "$WORKER"; then ok "worker.sh parses"; else fail "worker.sh syntax error"; fi
if grep -q '_hopper_claim.py" mode' "$WORKER" && grep -q '_hopper_claim.py" pick --out' "$WORKER"; then
    ok "worker.sh calls the hopper adapter (mode + pick)"
else
    fail "worker.sh not wired to _hopper_claim.py"
fi
# The hopper branch must precede (and exclude) both off-hopper pickers.
hop_line="$(grep -n 'if \[\[ "\$_hopper_mode" == "missions_db" \]\]; then' "$WORKER" | head -1 | cut -d: -f1)"
api_line="$(grep -n 'elif \[\[ -n "\${CHUMP_GAP_API_URL:-}" \]\]; then' "$WORKER" | head -1 | cut -d: -f1)"
local_line="$(grep -n '_pick_and_claim_gap.py" 2>' "$WORKER" | head -1 | cut -d: -f1)"
if [[ -n "$hop_line" && -n "$api_line" && -n "$local_line" && "$hop_line" -lt "$api_line" && "$api_line" -lt "$local_line" ]]; then
    ok "hopper branch gates the gap-API and local gap pickers (if/elif/else)"
else
    fail "hopper branch does not gate off-hopper pickers (hop=$hop_line api=$api_line local=$local_line)"
fi
# In missions_db mode _use_local_gap_picker must stay 0.
if sed -n "${hop_line:-1},${api_line:-1}p" "$WORKER" | grep -q '_use_local_gap_picker=1'; then
    fail "hopper branch enables the local gap picker"
else
    ok "hopper branch never enables the local gap picker"
fi

echo "=== Results: $PASS passed, $FAIL failed ==="
[[ "$FAIL" -eq 0 ]]
