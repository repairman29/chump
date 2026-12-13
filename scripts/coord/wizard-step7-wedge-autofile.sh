#!/usr/bin/env bash
# INFRA-2068 (META-118 sub-gap 2): wizard-daemon Step 7 — auto-file a gap for
# each kind=wedge_class_detected ambient event (emitted by novel-wedge-classifier.sh).
#
# Per new event:
#   * dedup: open gap whose title carries "sig <hash>" exists -> append
#     auto_refile_count + new sample to its notes (no new gap)
#   * else rate-limit (max CHUMP_WEDGE_AUTOFILE_MAX_PER_HOUR, default 5) then
#     `chump gap reserve` P1/xs + `chump gap set` AC stub + notes tags
#   * emit kind=wedge_auto_filed {gap_id, signature_hash, sample_pr_numbers}
# Cursor (byte offset) + emit log live in .chump-locks/wedge-autofile/state.json.
#
# Env: CHUMP_AMBIENT_LOG, CHUMP_REPO_ROOT, CHUMP_WIZARD_TEST_CHUMP (chump bin),
#      CHUMP_WEDGE_AUTOFILE_OUTCOME (outcome id for P1 reserve; if unset the
#      audited CHUMP_GAP_RESERVE_NO_OUTCOME=1 intake bypass is used),
#      CHUMP_WIZARD_DAEMON_DRY_RUN=1 (log only).
#
# scanner-anchor: "kind":"wedge_auto_filed"
set -uo pipefail

REPO_ROOT="${CHUMP_REPO:-${CHUMP_REPO_ROOT:-$(git rev-parse --show-toplevel 2>/dev/null || pwd)}}"
AMBIENT="${CHUMP_AMBIENT_LOG:-$REPO_ROOT/.chump-locks/ambient.jsonl}"
CHUMP_BIN="${CHUMP_WIZARD_TEST_CHUMP:-chump}"
STATE_DIR="${CHUMP_WEDGE_AUTOFILE_DIR:-$REPO_ROOT/.chump-locks/wedge-autofile}"
MAX_PER_HOUR="${CHUMP_WEDGE_AUTOFILE_MAX_PER_HOUR:-5}"
DRY_RUN="${CHUMP_WIZARD_DAEMON_DRY_RUN:-0}"
mkdir -p "$STATE_DIR" 2>/dev/null || true
[[ -f "$AMBIENT" ]] || exit 0

export AMBIENT CHUMP_BIN STATE_DIR MAX_PER_HOUR DRY_RUN
export OUTCOME="${CHUMP_WEDGE_AUTOFILE_OUTCOME:-}"
python3 -I - <<'PY'
import json, os, subprocess, time

ambient = os.environ["AMBIENT"]; chump = os.environ["CHUMP_BIN"]
state_path = os.path.join(os.environ["STATE_DIR"], "state.json")
max_per_hour = int(os.environ["MAX_PER_HOUR"]); dry = os.environ["DRY_RUN"] == "1"
outcome = os.environ.get("OUTCOME", "")

try:
    st = json.load(open(state_path))
except Exception:
    st = {}
st.setdefault("offset", 0); st.setdefault("emit_log", [])
size = os.path.getsize(ambient)
if st["offset"] > size:
    st["offset"] = 0
now = time.time()
st["emit_log"] = [t for t in st["emit_log"] if now - t < 3600]

with open(ambient, "rb") as f:
    f.seek(st["offset"]); data = f.read(); st["offset"] += len(data)

def run(args, env_extra=None):
    env = dict(os.environ); env.update(env_extra or {})
    return subprocess.run([chump] + args, capture_output=True, text=True, env=env)

def emit(obj):
    obj = {"ts": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()), "source": "wizard_daemon", **obj}
    with open(ambient, "a") as f:
        f.write(json.dumps(obj, separators=(",", ":")) + "\n")

for line in data.decode("utf-8", "replace").splitlines():
    try:
        ev = json.loads(line)
    except Exception:
        continue
    if ev.get("kind") != "wedge_class_detected":
        continue
    h = str(ev.get("signature_hash", ""))[:16]
    if not h:
        continue
    test = ev.get("failing_test_name", "unknown")
    err = ev.get("first_error_line", "")
    prs = ",".join(str(p) for p in ev.get("sample_pr_numbers", []))
    ev_ts = ev.get("ts", "")

    # dedup: open gap carrying this signature in its title
    existing = None
    lst = run(["gap", "list", "--status", "open"])
    for l in lst.stdout.splitlines():
        if f"sig {h}" in l:
            for tok in l.split():
                if "-" in tok and tok.rstrip(":").split("-")[-1].isdigit():
                    existing = tok.rstrip(":"); break
            if existing: break
    if existing:
        if not dry:
            run(["gap", "set", existing, "--add-note",
                 f"auto_refile_count: +1 signature_hash: {h} source_event_ts: {ev_ts} "
                 f"source_pr_numbers: {prs} sample: {err}"])
        print(f"[wizard step7] dedup sig={h} -> {existing}")
        continue

    if len(st["emit_log"]) >= max_per_hour:
        print(f"[wizard step7] rate-limited ({max_per_hour}/h) sig={h}")
        continue
    if dry:
        print(f"[wizard step7] dry-run would file sig={h}"); continue

    title = f"auto-filed wedge: {test} sig {h}"
    env = {} if outcome else {"CHUMP_GAP_RESERVE_NO_OUTCOME": "1"}
    args = ["gap", "reserve", "--domain", "INFRA", "--priority", "P1", "--effort", "xs",
            "--title", title, "--quiet"]
    if outcome:
        args += ["--outcome", outcome]
    r = run(args, env)
    gid = (r.stdout.strip().splitlines() or [""])[-1].strip()
    if r.returncode != 0 or not gid:
        print(f"[wizard step7] reserve failed sig={h}: {r.stderr.strip()[:200]}")
        continue
    run(["gap", "set", gid,
         "--acceptance-criteria", f"Reproduce failing signature via fixture: {err}",
         "--acceptance-criteria", "Fix root cause + 4 fixture cases pass",
         "--acceptance-criteria", "Smoke test green",
         "--notes", f"wedge_auto_filed: true\nsignature_hash: {h}\nsource_event_ts: {ev_ts}\n"
                    f"source_pr_numbers: {prs}\nauto_refile_count: 0"])
    st["emit_log"].append(now)
    emit({"kind": "wedge_auto_filed", "gap_id": gid, "signature_hash": h,
          "sample_pr_numbers": ev.get("sample_pr_numbers", [])})
    print(f"[wizard step7] filed {gid} sig={h}")

if not dry:
    json.dump(st, open(state_path, "w"))
PY
exit 0
