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
# INFRA-9823: sourcing scripts/ci/lib/isolate-gap-env.sh (the shared helper)
# counts as unsetting every required var, and backslash-continued
# `unset A \<newline> B` lines are joined before matching. The self-test also
# proves the helper and chump_test_sandbox_setup clear the same var set from a
# poisoned environment.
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
    "CHUMP_GAP_URL",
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
# `source .../isolate-gap-env.sh` or `. .../isolate-gap-env.sh` (INFRA-9823).
ISOLATE_HELPER_RE = re.compile(r'^\s*(?:source|\.)\s+.*isolate-gap-env\.sh\b')

def find_unset_vars_in_line(line):
    found = set()
    # Match `unset VAR1 VAR2 ...`
    for m in re.finditer(r'\bunset\b([^;&|\n#]*)', line):
        tokens = re.findall(r'\b[A-Z][A-Z0-9_]*\b', m.group(1))
        found.update(tokens)
    # Also accept `env ... -u VAR`
    for m in re.finditer(r'(?:^|\s)-u\s+([A-Z][A-Z0-9_]*)\b', line):
        found.add(m.group(1))
    # INFRA-9823: the shared helper unsets every required var.
    if ISOLATE_HELPER_RE.match(line):
        found.update(REQUIRED_VARS)
    return found

def logical_lines(raw_lines):
    """Join backslash-continued lines; yield (start_lineno, joined_text)."""
    buf, start = "", None
    for idx, raw in enumerate(raw_lines, 1):
        text = raw.rstrip("\n")
        if start is None:
            start = idx
        if text.endswith("\\") and not text.lstrip().startswith("#"):
            buf += text[:-1] + " "
            continue
        yield start, buf + text
        buf, start = "", None
    if start is not None:
        yield start, buf

violations = []
checked = 0

for path in sorted(glob.glob(os.path.join(ci_dir, "*.sh"))):
    base = os.path.basename(path)
    if base in ("test-ci-gap-reserve-isolation-lint.sh", "test-ci-gap-reserve-env-guard.sh"):
        continue
    with open(path, errors="replace") as fh:
        raw_lines = fh.readlines()

    first_exec_line = None
    first_exec_text = ""
    unset_before_exec = set()

    for idx, raw in logical_lines(raw_lines):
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

# Mutant A: strip all isolation lines (inline unset + helper source) from
# test-gap-list-domain-summary.sh
mkdir -p "$TMP/m1"
grep -v -e 'unset CHUMP_GAP_SERVER' -e 'isolate-gap-env' "$REPO_ROOT/scripts/ci/test-gap-list-domain-summary.sh" \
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
unset CHUMP_GAP_SERVER CHUMP_GAP_SERVER_MODE CHUMP_STORE_API_URL CHUMP_GAP_API_URL CHUMP_GAP_URL CHUMP_STATE_DB
EOF
if out="$(lint_dir "$TMP/m3" 2>&1)"; then
    fail "mutant C (unset after gap reserve) unexpectedly passed"
else
    ok "mutant C (unset placed after gap reserve) rejected"
fi

# INFRA-9823 — Mutant D: shared helper sourced AFTER gap reserve (too late).
mkdir -p "$TMP/m4"
cat > "$TMP/m4/test-late-source.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
"$CHUMP_BIN" gap reserve --domain INFRA --title "fixture" --priority P2 --effort xs --force
source "$(dirname "$0")/lib/isolate-gap-env.sh"
EOF
if out="$(lint_dir "$TMP/m4" 2>&1)"; then
    fail "mutant D (helper sourced after gap reserve) unexpectedly passed"
else
    ok "mutant D (isolate-gap-env.sh sourced after gap reserve) rejected"
fi

# Positive: helper sourced BEFORE gap reserve (either spelling) is accepted.
mkdir -p "$TMP/p1"
cat > "$TMP/p1/test-early-source.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/isolate-gap-env.sh"
"$CHUMP_BIN" gap reserve --domain INFRA --title "fixture" --priority P2 --effort xs --force
EOF
cat > "$TMP/p1/test-early-dot.sh" <<'EOF'
#!/usr/bin/env bash
. "$SCRIPT_DIR/lib/isolate-gap-env.sh"
"$CHUMP_BIN" gap reserve --domain INFRA --title "fixture" --priority P2 --effort xs --force
EOF
if out="$(lint_dir "$TMP/p1" 2>&1)"; then
    ok "helper sourced before gap reserve accepted (source + dot forms)"
else
    fail "early helper source wrongly rejected: $out"
fi

# Positive + Mutant E: backslash-continued unset is joined; dropping a var
# from the continuation line is still caught.
mkdir -p "$TMP/p2" "$TMP/m5"
cat > "$TMP/p2/test-continued-unset.sh" <<'EOF'
#!/usr/bin/env bash
unset CHUMP_GAP_SERVER CHUMP_GAP_SERVER_MODE CHUMP_STORE_API_URL \
    CHUMP_GAP_API_URL CHUMP_GAP_URL CHUMP_STATE_DB
"$CHUMP_BIN" gap reserve --domain INFRA --title "fixture" --priority P2 --effort xs --force
EOF
sed 's/ CHUMP_STATE_DB$//' "$TMP/p2/test-continued-unset.sh" > "$TMP/m5/test-continued-unset.sh"
if out="$(lint_dir "$TMP/p2" 2>&1)"; then
    ok "backslash-continued unset accepted"
else
    fail "backslash-continued unset wrongly rejected: $out"
fi
if out="$(lint_dir "$TMP/m5" 2>&1)"; then
    fail "mutant E (continued unset missing CHUMP_STATE_DB) unexpectedly passed"
elif grep -q "CHUMP_STATE_DB" <<<"$out"; then
    ok "mutant E (continued unset missing CHUMP_STATE_DB) rejected"
else
    fail "mutant E unexpected message: $out"
fi

# INFRA-9823 — behavioural: the shared helper and chump_test_sandbox_setup
# both clear every remote-routing var from a poisoned caller environment.
REMOTE_VARS=(CHUMP_GAP_SERVER CHUMP_GAP_SERVER_MODE CHUMP_STORE_API_URL CHUMP_GAP_API_URL
    CHUMP_GAP_URL CHUMP_STORE_SHADOW CHUMP_TEAM_URL CHUMP_STORE_BACKEND)
poison_env() {
    local v
    for v in "${REMOTE_VARS[@]}" CHUMP_STATE_DB; do export "$v=http://127.0.0.1:1/poison"; done
}
leaked_vars() {
    local v out=""
    for v in "$@"; do [[ -n "${!v+set}" ]] && out+="$v "; done
    printf '%s' "$out"
}
helper_left="$(
    poison_env
    # shellcheck source=lib/isolate-gap-env.sh
    source "$REPO_ROOT/scripts/ci/lib/isolate-gap-env.sh"
    leaked_vars "${REMOTE_VARS[@]}" CHUMP_STATE_DB
)"
if [[ -z "$helper_left" ]]; then
    ok "isolate-gap-env.sh clears all ${#REMOTE_VARS[@]} remote vars + CHUMP_STATE_DB"
else
    fail "isolate-gap-env.sh left vars set: $helper_left"
fi
sandbox_left="$(
    poison_env
    # shellcheck source=../coord/lib/test-sandbox.sh
    source "$REPO_ROOT/scripts/coord/lib/test-sandbox.sh"
    chump_test_sandbox_setup "$TMP/sandbox" >/dev/null 2>&1
    leaked_vars "${REMOTE_VARS[@]}"
    [[ "$CHUMP_STATE_DB" == "$TMP/sandbox/.chump/state.db" ]] || printf 'CHUMP_STATE_DB=%s' "$CHUMP_STATE_DB"
)"
if [[ -z "$sandbox_left" ]]; then
    ok "chump_test_sandbox_setup clears all ${#REMOTE_VARS[@]} remote vars and pins CHUMP_STATE_DB"
else
    fail "chump_test_sandbox_setup left vars set: $sandbox_left"
fi

echo
echo "=== Results: $PASS passed, $FAIL failed ==="
[[ "$FAIL" -eq 0 ]]
