#!/usr/bin/env bash
# test-first-pass-yield.sh - scripts/ops/first-pass-yield.sh must not flatter
# the factory. Hermetic: `gh` is a stub that serves fixtures and applies the
# --branch, --event and --created filters the script relies on.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
YIELD="$ROOT/scripts/ops/first-pass-yield.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
mkdir "$TMP/bin"

cat >"$TMP/bin/gh" <<'STUB'
#!/usr/bin/env python3
import json, os, sys
args = sys.argv[1:]
if os.environ.get("STUB_FAIL") == args[0]:
    sys.exit("HTTP 403: rate limited")
opt = lambda name: args[args.index(name) + 1]
data = json.load(open(os.environ["STUB_DATA"]))
if args[:2] == ["pr", "list"]:
    print(json.dumps(data["prs"][: int(opt("--limit"))]))
elif args[:2] == ["run", "list"]:
    lo, hi = opt("--created").split("..")
    print(json.dumps([r for r in data["runs"] if r["branch"] == opt("--branch")
                      and r["event"] == opt("--event") and lo <= r["createdAt"] <= hi]))
else:
    sys.exit(f"unexpected gh call: {args}")
STUB
chmod +x "$TMP/bin/gh"

python3 - "$TMP/data.json" <<'PY'
import json, sys
prs, runs = [], []
def pr(num, branch, day, state, results, path="src/a.rs"):
    closed = None if state == "OPEN" else f"2026-12-{day:02}T12:00:00Z"
    prs.append(dict(number=num, headRefName=branch, state=state,
                    createdAt=f"2026-12-{day:02}T01:00:00Z", closedAt=closed,
                    mergedAt=closed if state == "MERGED" else None, files=[{"path": path}]))
    for conclusion, attempt in results:
        run(branch, day, conclusion, attempt)
def run(branch, day, conclusion, attempt=1, event="pull_request"):
    runs.append(dict(branch=branch, event=event, createdAt=f"2026-12-{day:02}T02:00:00Z",
                     status="completed", conclusion=conclusion, attempt=attempt))
pr(1, "clean", 1, "MERGED", [("success", 1)])
pr(2, "rerun", 1, "MERGED", [("success", 2)])
pr(3, "timeout", 1, "MERGED", [("timed_out", 1), ("success", 1)])
pr(4, "superseded", 1, "MERGED", [("cancelled", 1), ("success", 1)])
pr(5, "nightly", 1, "MERGED", [("failure", 1), ("success", 1)], "docs/a.md")
pr(6, "nightly", 2, "MERGED", [("success", 1)], "docs/a.md")
pr(7, "dropped", 1, "CLOSED", [("success", 1)])
pr(8, "never-green", 1, "CLOSED", [("cancelled", 1)])
pr(9, "open", 1, "OPEN", [("failure", 1)])
pr(10, "no-ci", 1, "MERGED", [])
pr(11, "census/nightly", 1, "MERGED", [("success", 1)], "docs/observability/ci-test-census.json")
pr(12, "chore/capabilities-registry", 1, "MERGED", [("success", 1)], "docs/CAPABILITIES_REGISTRY.json")
pr(13, "chore/audit-weekly-2026-12-01", 1, "MERGED", [("failure", 1)], "docs/audit.json")
pr(14, "dependabot/cargo/all", 1, "CLOSED", [("failure", 1)], "Cargo.lock")
pr(15, "fix/census-nightly", 1, "CLOSED", [("failure", 1)], "docs/census.md")
run("clean", 1, "failure", event="workflow_dispatch")
json.dump(dict(prs=prs, runs=runs), open(sys.argv[1], "w"))
PY
echo '{"prs": [], "runs": []}' >"$TMP/empty.json"

export PATH="$TMP/bin:$PATH" STUB_DATA="$TMP/data.json"

bash "$YIELD" --json >"$TMP/out.json"
python3 - "$TMP/out.json" <<'PY'
import json, sys
rep = json.load(open(sys.argv[1]))
rows = {r["pr"]: r for r in rep["rows"]}
bad = 0
def check(desc, got, want):
    global bad
    bad += got != want
    print(f"{'PASS' if got == want else 'FAIL'}: {desc}" + ("" if got == want else f" (got {got}, want {want})"))
check("clean PR is first pass; other events ignored", (rows[1]["first_pass"], rows[1]["runs"]), (True, 1))
check("green on attempt 2 is rework", (rows[2]["first_pass"], rows[2]["runs"], rows[2]["reruns"]), (False, 2, 1))
check("a timed-out run is a failure", (rows[3]["first_pass"], rows[3]["failed"]), (False, 1))
check("a superseded run is not a failure", (rows[4]["first_pass"], rows[4]["runs"]), (True, 2))
check("reused branch: runs stay with their own PR", (rows[5]["runs"], rows[6]["runs"], rows[6]["first_pass"]), (2, 1, True))
check("a PR that never went green is not first pass", rows[8]["first_pass"], False)
check("open and CI-less PRs are counted, not scored", (sorted(rows), rep["open_prs"], rep["no_ci_prs"]), ([*range(1, 9), *range(11, 16)], 1, 1))
a = rep["all"]
check("totals", (a["prs"], a["first_pass"], a["first_pass_landed"], a["runs"], a["destroyed"]), (13, 6, 5, 17, 4))
check("doc, code and bot split", (rep["doc"]["prs"], rep["code"]["prs"], rep["bot"]["prs"]), (3, 6, 4))
check("only bot-owned branches are bots", [n for n, r in rows.items() if r["class"] == "bot"], [11, 12, 13, 14])
sys.exit(bool(bad))
PY

FAILS=0
# expect_rc <want> <description> <args...>
expect_rc() {
    local want="$1" desc="$2" rc=0
    shift 2
    bash "$YIELD" "$@" >"$TMP/out" 2>&1 || rc=$?
    if [[ "$rc" -eq "$want" ]]; then
        echo "PASS: $desc"
    else
        echo "FAIL: $desc (exit $rc, want $want)"; cat "$TMP/out"; FAILS=1
    fi
}
expect_rc 0 "text report renders"
grep -q 'landed-first-pass=38.5%' "$TMP/out" || { echo "FAIL: text report lacks landing yield"; cat "$TMP/out"; FAILS=1; }
expect_rc 0 "truncated window still reports" --limit 2
grep -q 'WARN: hit --limit 2' "$TMP/out" || { echo "FAIL: truncation is silent"; FAILS=1; }
STUB_FAIL=pr expect_rc 2 "failed PR query is an error, not an empty window"
STUB_FAIL=run expect_rc 2 "failed run query is an error, not a skipped PR"
STUB_DATA="$TMP/empty.json" expect_rc 0 "empty window is not an error" --json
expect_rc 1 "rejects a non-numeric window" --days soon

# Gate: the fixture has 6 settled code PRs, 2 of them landed first pass (33.3%).
expect_rc 3 "gate blocks below the floor" --gate 75 --min-prs 6
grep -q 'GATE BLOCK: 2/6 code PRs' "$TMP/out" || { echo "FAIL: gate gives no reason"; cat "$TMP/out"; FAILS=1; }
expect_rc 0 "gate passes above the floor" --gate 33 --min-prs 6
expect_rc 3 "gate blocks when yield is just under the floor" --gate 34 --min-prs 6
expect_rc 4 "too few code PRs is unmeasured, not a pass" --gate 33
expect_rc 4 "a truncated window is unmeasured, not a pass" --gate 1 --min-prs 1 --limit 2
STUB_DATA="$TMP/empty.json" expect_rc 4 "an empty window is unmeasured, not a pass" --gate 75
STUB_FAIL=pr expect_rc 2 "a failed query is not a gate verdict" --gate 75
expect_rc 1 "rejects an out-of-range gate" --gate 101
expect_rc 1 "rejects a gate without a value" --gate
expect_rc 3 "JSON output carries the gate exit code" --gate 75 --min-prs 6 --json
python3 -c 'import json,sys; g=json.load(open(sys.argv[1]))["gate"]; sys.exit(g["status"]!="block" or g["threshold_pct"]!=75)' "$TMP/out" \
    || { echo "FAIL: JSON report lacks the gate verdict"; FAILS=1; }

[[ "$FAILS" -eq 0 ]] || { echo "first-pass-yield: failed"; exit 1; }
echo "first-pass-yield: all checks passed"
