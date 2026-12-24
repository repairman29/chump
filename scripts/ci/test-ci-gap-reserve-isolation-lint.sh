#!/usr/bin/env bash
# scripts/ci/test-ci-gap-reserve-isolation-lint.sh — INFRA-9819
#
# CI lint guard: every scripts/ci/*.sh test script that invokes `gap reserve`
# (or scripts/coord/gap-reserve.sh) must unset the canonical/remote gap-server
# and host DB env vars before reserving fixtures:
#   - CHUMP_GAP_SERVER
#   - CHUMP_GAP_SERVER_MODE
#   - CHUMP_STORE_API_URL
#   - CHUMP_GAP_API_URL
#   - CHUMP_STATE_DB
#
# Without this unset, running CI tests on a fleet node configured with
# CHUMP_GAP_SERVER_MODE=canonical leaks test fixtures (e.g. SPIKE-004) into the
# live canonical gap server.
#
# Usage:
#   bash scripts/ci/test-ci-gap-reserve-isolation-lint.sh
#   bash scripts/ci/test-ci-gap-reserve-isolation-lint.sh --dir <DIR>   # lint only <DIR>

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
TARGET_DIR=""
if [[ "${1:-}" == "--dir" ]]; then
    TARGET_DIR="${2:-}"
    [[ -d "$TARGET_DIR" ]] || { echo "FAIL: --dir requires an existing directory" >&2; exit 2; }
fi

lint_dir() {
    local dir="$1"
    python3 - "$dir" <<'PYEOF'
import glob, os, re, sys

ci_dir = sys.argv[1]
REQUIRED_VARS = (
    "CHUMP_GAP_SERVER",
    "CHUMP_GAP_SERVER_MODE",
    "CHUMP_STORE_API_URL",
    "CHUMP_GAP_API_URL",
    "CHUMP_STATE_DB",
)

# Lines that only print/log/match mock cases rather than invoking gap reserve.
NON_EXEC_RE = re.compile(
    r'(?:^\s*(?:echo|printf|fail|ok|pass|skip|_ok|_fail|die|ko)\b'
    r'|^\s*"gap\s+reserve[^"]*"\*?\s*\)'
    r'|&&\s*(?:fail|ok|pass|skip)\b'
    r"|'Bash\(chump gap reserve\*\)'"
    r')'
)
# Setup lines copying/chmodding gap-reserve.sh (not executing it).
WRAPPER_SETUP_RE = re.compile(r'^\s*(?:cp|chmod)\b.*gap-reserve\.sh')

GAP_RESERVE_RE = re.compile(r'\bgap\s+reserve\b')
WRAPPER_EXEC_RE = re.compile(r'(?:^|\s|["\'])(?:\./|\$[^\s/]+/)?scripts/coord/gap-reserve\.sh\b')

def find_unset_vars_in_line(line):
    found = set()
    # Match `unset VAR1 VAR2 ...`
    for m in re.finditer(r'\bunset\b([^;&|\n#]*)', line):
        tokens = re.findall(r'\b[A-Z][A-Z0-9_]*\b', m.group(1))
        found.update(tokens)
    # Also accept `env ... -u VAR`
    for m in re.finditer(r'(?:^|\s)-u\s+([A-Z][A-Z0-9_]*)\b', line):
        found.add(m.group(1))
    return found

violations = []
checked = 0

for path in sorted(glob.glob(os.path.join(ci_dir, "*.sh"))):
    base = os.path.basename(path)
    if base == "test-ci-gap-reserve-isolation-lint.sh":
        continue
    with open(path, errors="replace") as fh:
        raw_lines = fh.readlines()

    # Join backslash-continued lines so a multi-line `unset A B \<newline> C`
    # is seen as one logical line (INFRA-9823). Keep the starting line number.
    lines = []
    starts = []
    buf = ""
    buf_start = 0
    for n, rl in enumerate(raw_lines, 1):
        if not buf:
            buf_start = n
        body = rl.rstrip("\n")
        if body.rstrip().endswith("\\") and not body.lstrip().startswith("#"):
            buf += body.rstrip()[:-1] + " "
            continue
        buf += body
        lines.append(buf + "\n")
        starts.append(buf_start)
        buf = ""
    if buf:
        lines.append(buf + "\n")
        starts.append(buf_start)

    first_exec_line = None
    first_exec_text = ""
    unset_before_exec = set()

    for idx0, raw in enumerate(lines):
        idx = starts[idx0]
        stripped = raw.strip()
        if not stripped or stripped.startswith("#"):
            continue
        # Track unsets seen prior to the first gap reserve invocation.
        if first_exec_line is None:
            unset_before_exec.update(find_unset_vars_in_line(raw))

        is_reserve_exec = False
        if GAP_RESERVE_RE.search(raw) and not NON_EXEC_RE.search(raw):
            is_reserve_exec = True
        elif WRAPPER_EXEC_RE.search(raw) and not WRAPPER_SETUP_RE.search(raw) and not NON_EXEC_RE.search(raw):
            is_reserve_exec = True

        if is_reserve_exec:
            first_exec_line = idx
            first_exec_text = stripped
            # Also include any inline `env -u ...` on the invocation line itself.
            unset_before_exec.update(find_unset_vars_in_line(raw))
            break

    if first_exec_line is None:
        continue

    checked += 1
    missing = [v for v in REQUIRED_VARS if v not in unset_before_exec]
    if missing:
        violations.append(
            f"{path}:{first_exec_line}: invokes gap reserve without unsetting {', '.join(missing)} beforehand "
            f"(line: {first_exec_text[:100]})"
        )

if violations:
    for v in violations:
        print(f"FAIL: {v}", file=sys.stderr)
    sys.exit(1)

print(f"PASS: all {checked} gap-reserve CI script(s) in {ci_dir} unset required isolation env vars")
PYEOF
}

if [[ -n "$TARGET_DIR" ]]; then
    lint_dir "$TARGET_DIR"
    exit 0
fi

echo "=== INFRA-9819: CI gap-reserve server-isolation lint ==="
PASS=0
FAIL=0
ok()   { echo "  PASS: $1"; PASS=$((PASS+1)); }
fail() { echo "  FAIL: $1" >&2; FAIL=$((FAIL+1)); }

# 1. Real scripts/ci directory must be clean.
if out="$(lint_dir "$REPO_ROOT/scripts/ci" 2>&1)"; then
    ok "$out"
else
    fail "live scripts/ci lint failed:\n$out"
fi

# 2. Mutant checks: prove the lint has teeth.
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# Mutant A: strip all unset lines from test-gap-list-domain-summary.sh
mkdir -p "$TMP/m1"
grep -v 'unset CHUMP_GAP_SERVER' "$REPO_ROOT/scripts/ci/test-gap-list-domain-summary.sh" \
    > "$TMP/m1/test-gap-list-domain-summary.sh"
if out="$(lint_dir "$TMP/m1" 2>&1)"; then
    fail "mutant A (missing unset) unexpectedly passed: $out"
elif grep -q "CHUMP_GAP_SERVER" <<<"$out" && grep -q "CHUMP_GAP_SERVER_MODE" <<<"$out"; then
    ok "mutant A (missing unset) rejected naming CHUMP_GAP_SERVER and CHUMP_GAP_SERVER_MODE"
else
    fail "mutant A failed with unexpected message: $out"
fi

# Mutant B: unset CHUMP_GAP_SERVER only (omit CHUMP_GAP_SERVER_MODE)
mkdir -p "$TMP/m2"
cat > "$TMP/m2/test-partial-unset.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
unset CHUMP_GAP_SERVER
"$CHUMP_BIN" gap reserve --domain INFRA --title "fixture" --priority P2 --effort xs --force
EOF
if out="$(lint_dir "$TMP/m2" 2>&1)"; then
    fail "mutant B (partial unset missing CHUMP_GAP_SERVER_MODE) unexpectedly passed"
elif grep -q "CHUMP_GAP_SERVER_MODE" <<<"$out"; then
    ok "mutant B (partial unset) rejected naming CHUMP_GAP_SERVER_MODE"
else
    fail "mutant B failed with unexpected message: $out"
fi

# Mutant C: unset appears AFTER gap reserve (too late)
mkdir -p "$TMP/m3"
cat > "$TMP/m3/test-late-unset.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
"$CHUMP_BIN" gap reserve --domain INFRA --title "fixture" --priority P2 --effort xs --force
unset CHUMP_GAP_SERVER CHUMP_GAP_SERVER_MODE CHUMP_STORE_API_URL CHUMP_GAP_API_URL CHUMP_STATE_DB
EOF
if out="$(lint_dir "$TMP/m3" 2>&1)"; then
    fail "mutant C (unset after gap reserve) unexpectedly passed"
else
    ok "mutant C (unset placed after gap reserve) rejected"
fi

# Mutant D: a backslash-continued unset covering all vars must PASS; the same
# with CHUMP_STATE_DB dropped from the continuation line must FAIL.
mkdir -p "$TMP/m4" "$TMP/m5"
cat > "$TMP/m4/test-continued-unset.sh" <<'EOF'
#!/usr/bin/env bash
unset CHUMP_GAP_SERVER CHUMP_GAP_SERVER_MODE CHUMP_GAP_API_URL CHUMP_STORE_API_URL \
    CHUMP_GAP_URL CHUMP_STATE_DB
"$CHUMP_BIN" gap reserve --domain INFRA --title "fixture" --priority P2 --effort xs --force
EOF
sed 's/ CHUMP_STATE_DB$//' "$TMP/m4/test-continued-unset.sh" > "$TMP/m5/test-continued-unset.sh"
if out="$(lint_dir "$TMP/m4" 2>&1)"; then
    ok "continuation-line unset (incl. CHUMP_STATE_DB) accepted"
else
    fail "continuation-line unset wrongly rejected: $out"
fi
if out="$(lint_dir "$TMP/m5" 2>&1)"; then
    fail "mutant D (continuation unset missing CHUMP_STATE_DB) unexpectedly passed"
elif grep -q "CHUMP_STATE_DB" <<<"$out"; then
    ok "mutant D (continuation unset missing CHUMP_STATE_DB) rejected"
else
    fail "mutant D unexpected message: $out"
fi

echo
echo "=== Results: $PASS passed, $FAIL failed ==="
[[ "$FAIL" -eq 0 ]]
