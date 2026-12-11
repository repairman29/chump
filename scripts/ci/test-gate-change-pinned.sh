#!/usr/bin/env bash
# scripts/ci/test-gate-change-pinned.sh — EFFECTIVE-1970
#
# Fleet quality rule 11 (docs/process/SUBAGENT_DEFAULT_BRIEFING.md): any diff
# that changes an exit code, refusal, or gate condition ships with a
# scripts/ci/test-*.sh pinning test naming at least one mutant it catches.
#
# Measured 2026-12-11T03:30Z: a missing pinning test was the blockers line on
# 30 of 37 open PRs — but it was only ever enforced by the independent review
# organ (review-organ-tick.sh:908) AFTER a review slot (and up to
# REPAIR_MAX_ATTEMPTS=3 repair dispatches) had already been spent. This script
# is the cheap structural pre-check that catches it BEFORE any of that:
#   * preflight --structural and the pre-push hook run it against the push
#     range before a push ever leaves the machine;
#   * review-organ-tick.sh runs it (--check --diff-file --skip-self-test)
#     against the PR diff before build_prompt_file and posts a mechanical
#     CHANGES REQUIRED with no model call when it fails.
#
# A "gate change" is either:
#   (a) the diff touches a file matching CHUMP_SHIP_GATE_GLOBS
#       (scripts/coord/lib/ship-gate-files.sh, the one true ship-gate list), or
#   (b) the diff ADDS a line under scripts/** (excluding scripts/ci/** — those
#       files ARE the ci tests, reviewed as such, not gated here) setting a
#       non-zero exit/return code: `exit N` / `return N`, N > 0.
# It is PINNED if the same diff also touches a scripts/ci/test-*.sh file.
#
# USAGE
#   test-gate-change-pinned.sh                                  self-test only
#   test-gate-change-pinned.sh --check [--base REF] [--head REF]
#       self-test, then lint the real range (default origin/main...HEAD)
#   test-gate-change-pinned.sh --check --diff-file PATH [--skip-self-test]
#       lint an arbitrary unified diff — no local checkout of its source
#       branch required (how review-organ-tick.sh uses it against a PR diff)
#
# EXIT  0 pass   1 FAIL (a self-test assertion, or an unpinned gate change)
#       2 usage/env error
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=scripts/coord/lib/ship-gate-files.sh
source "$REPO_ROOT/scripts/coord/lib/ship-gate-files.sh"
command -v python3 >/dev/null || { echo "test-gate-change-pinned: python3 required" >&2; exit 2; }

RULE_TEXT='Fleet quality rule 11 (docs/process/SUBAGENT_DEFAULT_BRIEFING.md): any diff that changes an exit code, refusal, or gate condition ships with a scripts/ci pinning test that names at least one mutant it catches.'

DIFF_FILE=""; BASE_REF="origin/main"; HEAD_REF="HEAD"; SKIP_SELF_TEST=0
while [[ $# -gt 0 ]]; do
    case "$1" in
        --check)           shift ;;  # default behavior; flag kept for callers that pass it explicitly
        --diff-file)       DIFF_FILE="$2"; shift 2 ;;
        --base)            BASE_REF="$2"; shift 2 ;;
        --head)            HEAD_REF="$2"; shift 2 ;;
        --skip-self-test)  SKIP_SELF_TEST=1; shift ;;
        -h|--help)         sed -n '2,33p' "${BASH_SOURCE[0]}"; exit 0 ;;
        *) echo "test-gate-change-pinned: unknown arg: $1" >&2; exit 2 ;;
    esac
done

PASS=0; FAIL=0
ok()  { PASS=$((PASS + 1)); echo "  ok   $*"; }
bad() { FAIL=$((FAIL + 1)); echo "  FAIL $*"; }

# The lint itself: reads a unified diff on stdin, a newline-joined glob list
# via $GATE_GLOBS, prints the first gate-hit file and exits 1 when that file's
# change is unpinned (no scripts/ci/test-*.sh in the same diff); exits 0
# (silent) otherwise.
LINT_PY='
import sys, os, re, fnmatch
diff_text = sys.stdin.read()
globs = [g for g in os.environ.get("GATE_GLOBS", "").split("\n") if g]
files = []
added = {}
cur = None
for line in diff_text.splitlines():
    m = re.match(r"^diff --git a/.+ b/(.+)$", line)
    if m:
        cur = m.group(1)
        files.append(cur)
        added[cur] = []
        continue
    if cur is None:
        continue
    if line.startswith("+++") or line.startswith("---"):
        continue
    if line.startswith("+"):
        added[cur].append(line[1:])

def hits_glob(p):
    return any(fnmatch.fnmatchcase(p, g) for g in globs)

gate_hit = None
for f in files:
    if hits_glob(f):
        gate_hit = f
        break

if gate_hit is None:
    pat = re.compile(r"^\s*(exit|return)\s+([1-9][0-9]*)\b")
    for f in files:
        if not f.startswith("scripts/") or f.startswith("scripts/ci/"):
            continue
        for l in added.get(f, []):
            s = l.strip()
            if s.startswith("#"):
                continue
            if pat.match(s):
                gate_hit = f
                break
        if gate_hit:
            break

test_touched = any(re.match(r"^scripts/ci/test-[A-Za-z0-9._-]+\.sh$", f) for f in files)

if gate_hit and not test_touched:
    print(gate_hit)
    sys.exit(1)
sys.exit(0)
'

# lint_diff <globs-newline-joined> <diff-file> — prints the gate-hit file to
# stdout and exits 1 on an unpinned gate change; silent exit 0 otherwise.
lint_diff() {
    GATE_GLOBS="$1" python3 -c "$LINT_PY" < "$2"
}

REAL_GLOBS="$(printf '%s\n' "${CHUMP_SHIP_GATE_GLOBS[@]}")"

if [[ "$SKIP_SELF_TEST" != 1 ]]; then
    T="$(mktemp -d "${TMPDIR:-/tmp}/gate-change-pinned.XXXXXX")"
    trap 'rm -rf "$T"' EXIT

    # Fixture 1: a diff touching a real ship-gate file matched ONLY by the glob
    # list (.github/workflows/*, no exit/return line — so path (b)'s exit-code
    # heuristic can't ALSO flag it; this isolates the glob check for the mutant
    # test below), no scripts/ci test paired.
    cat > "$T/f1.patch" <<'EOF'
diff --git a/.github/workflows/ci.yml b/.github/workflows/ci.yml
index 1111111..2222222 100644
--- a/.github/workflows/ci.yml
+++ b/.github/workflows/ci.yml
@@ -10,0 +11,1 @@
+      - run: echo rewired-step
EOF
    out="$(lint_diff "$REAL_GLOBS" "$T/f1.patch")" && rc=0 || rc=$?
    if [[ "$rc" == 1 && "$out" == ".github/workflows/ci.yml" ]]; then
        ok "gate-glob change with no pinning test -> FAIL (named: $out)"
    else
        bad "gate-glob change with no pinning test did not FAIL as expected (rc=$rc out=$out)"
    fi

    # Mutant: drop the gate-glob check (simulated by emptying GATE_GLOBS). The
    # SAME fixture that just failed above must now wrongly PASS — proving
    # fixture 1's assertion is the pinning test for exactly this mutant (a
    # regression that empties, bypasses, or no-ops CHUMP_SHIP_GATE_GLOBS would
    # flip fixture 1 from FAIL to PASS, and this assertion catches that flip).
    if lint_diff "" "$T/f1.patch" >/dev/null 2>&1; then
        ok "mutant check: dropping the gate-glob list flips fixture 1 to PASS (confirms fixture 1 is load-bearing on the real glob list)"
    else
        bad "mutant check: dropping the gate-glob list should have made fixture 1 PASS (mutant not demonstrated — lint may not actually depend on GATE_GLOBS)"
    fi

    # Fixture 2: same gate-file diff, PAIRED with a scripts/ci/test-*.sh change.
    cat > "$T/f2.patch" <<'EOF'
diff --git a/.github/workflows/ci.yml b/.github/workflows/ci.yml
index 1111111..2222222 100644
--- a/.github/workflows/ci.yml
+++ b/.github/workflows/ci.yml
@@ -10,0 +11,1 @@
+      - run: echo rewired-step
diff --git a/scripts/ci/test-ci-yml-rewire.sh b/scripts/ci/test-ci-yml-rewire.sh
new file mode 100644
index 0000000..3333333
--- /dev/null
+++ b/scripts/ci/test-ci-yml-rewire.sh
@@ -0,0 +1,2 @@
+#!/usr/bin/env bash
+exit 0
EOF
    if lint_diff "$REAL_GLOBS" "$T/f2.patch" >/dev/null 2>&1; then
        ok "gate-glob change PAIRED with a scripts/ci pinning test -> PASS"
    else
        bad "a paired gate-glob change should have PASSed"
    fi

    # Fixture 3: a NEW non-zero exit code outside the glob list, unpinned.
    cat > "$T/f3.patch" <<'EOF'
diff --git a/scripts/coord/some-helper.sh b/scripts/coord/some-helper.sh
index 1111111..2222222 100755
--- a/scripts/coord/some-helper.sh
+++ b/scripts/coord/some-helper.sh
@@ -5,0 +6,1 @@
+  exit 7
EOF
    out3="$(lint_diff "$REAL_GLOBS" "$T/f3.patch")" && rc3=0 || rc3=$?
    if [[ "$rc3" == 1 && "$out3" == "scripts/coord/some-helper.sh" ]]; then
        ok "new non-zero exit code outside the glob list, unpinned -> FAIL"
    else
        bad "new unpinned exit code should have FAILed (rc=$rc3 out=$out3)"
    fi

    # Fixture 4: scripts/ci/*.sh (non-test) files are excluded from the
    # exit-code scan — those files ARE the ci tests, reviewed as such.
    cat > "$T/f4.patch" <<'EOF'
diff --git a/scripts/ci/census.sh b/scripts/ci/census.sh
index 1111111..2222222 100755
--- a/scripts/ci/census.sh
+++ b/scripts/ci/census.sh
@@ -5,0 +6,1 @@
+  exit 7
EOF
    if lint_diff "$REAL_GLOBS" "$T/f4.patch" >/dev/null 2>&1; then
        ok "scripts/ci/* exit-code change is excluded from the gate (reviewed as a test, not gated here)"
    else
        bad "scripts/ci/* exit-code change should NOT have been gated"
    fi

    # Fixture 5: touching a non-test file under scripts/ci/ alongside a gate change
    # does NOT satisfy the pinning-test requirement (kills widening scripts/ci/test-*.sh -> scripts/ci/*).
    cat > "$T/f5.patch" <<'EOF'
diff --git a/scripts/coord/some-helper.sh b/scripts/coord/some-helper.sh
index 1111111..2222222 100755
--- a/scripts/coord/some-helper.sh
+++ b/scripts/coord/some-helper.sh
@@ -5,0 +6,1 @@
+  exit 7
diff --git a/scripts/ci/README.txt b/scripts/ci/README.txt
index 1111111..2222222 100644
--- a/scripts/ci/README.txt
+++ b/scripts/ci/README.txt
@@ -1,0 +2,1 @@
+unrelated ci note
EOF
    out5="$(lint_diff "$REAL_GLOBS" "$T/f5.patch")" && rc5=0 || rc5=$?
    if [[ "$rc5" == 1 && "$out5" == "scripts/coord/some-helper.sh" ]]; then
        ok "gate change paired only with non-test scripts/ci/README.txt still FAILs"
    else
        bad "non-test scripts/ci/ file should NOT satisfy pinning test (rc=$rc5 out=$out5)"
    fi

    rm -rf "$T"
    trap - EXIT
fi

if true; then  # always runs the real check (kept as an `if` for symmetry with the self-test block above)
    REAL_T="$(mktemp -d "${TMPDIR:-/tmp}/gate-change-pinned-real.XXXXXX")"
    trap 'rm -rf "$REAL_T"' EXIT
    REAL_DIFF="$REAL_T/diff.patch"
    if [[ -n "$DIFF_FILE" ]]; then
        [[ -r "$DIFF_FILE" ]] || { echo "test-gate-change-pinned: cannot read --diff-file $DIFF_FILE" >&2; exit 2; }
        cp "$DIFF_FILE" "$REAL_DIFF"
    else
        git -C "$REPO_ROOT" diff --no-color "$BASE_REF...$HEAD_REF" -- . > "$REAL_DIFF" 2>/dev/null || : > "$REAL_DIFF"
    fi
    out="$(lint_diff "$REAL_GLOBS" "$REAL_DIFF")" && rc=0 || rc=$?
    if [[ "$rc" == 0 ]]; then
        ok "real range ($BASE_REF...$HEAD_REF${DIFF_FILE:+ / --diff-file $DIFF_FILE}): no unpinned gate change"
    else
        bad "real range: unpinned gate change in '$out' -- $RULE_TEXT"
    fi
    rm -rf "$REAL_T"
    trap - EXIT
fi

echo
echo "test-gate-change-pinned: $PASS passed, $FAIL failed"
[[ "$FAIL" -eq 0 ]]
