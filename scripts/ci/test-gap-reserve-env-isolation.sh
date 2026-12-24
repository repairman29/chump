#!/usr/bin/env bash
# test-gap-reserve-env-isolation.sh — INFRA-9820
#
# Lint + self-test ensuring every scripts/ci/*.sh test script that invokes
# `chump gap reserve` (or `scripts/coord/gap-reserve.sh`) clears all four
# canonical fleet-server routing env vars BEFORE reserving fixture gaps:
#   - CHUMP_GAP_SERVER
#   - CHUMP_GAP_SERVER_MODE
#   - CHUMP_STORE_API_URL
#   - CHUMP_GAP_API_URL
#
# Without clearing these, running CI tests on a muscle/shard host where
# CHUMP_GAP_SERVER_MODE=canonical is exported bypasses CHUMP_REPO=$TMP and
# leaks fixture gaps directly into the production canonical fleet-server.
#
# Usage:
#   bash scripts/ci/test-gap-reserve-env-isolation.sh          # self-tests + repo scan
#   bash scripts/ci/test-gap-reserve-env-isolation.sh --scan <dir>  # scan one dir only

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd -P)"

scan_dir() {
    local target_dir="$1"
    python3 - "$target_dir" <<'PYEOF'
import glob
import os
import re
import sys

target_dir = sys.argv[1]
REQUIRED_VARS = (
    "CHUMP_GAP_SERVER",
    "CHUMP_GAP_SERVER_MODE",
    "CHUMP_STORE_API_URL",
    "CHUMP_GAP_API_URL",
)

# Match shell invocations of `gap reserve` or `gap-reserve.sh`.
GAP_RESERVE_RE = re.compile(r'(?:^|[\s"\'`(])gap\s+reserve(?:\s|$|["\'`;)&|])')
GAP_RESERVE_SH_RE = re.compile(r'gap-reserve\.sh(?:\s|$|["\'`;)&|])')
IGNORE_PREFIX_RE = re.compile(
    r'^(?:echo|printf|fail|ok|pass|bad|ko|skip|die|warn|cp|chmod|ln)\b'
)
CASE_ARM_RE = re.compile(r'^["\']gap reserve')
ALLOWED_TOOL_RE = re.compile(r"^'Bash\(chump gap")


def cleared_vars_on_line(line: str) -> set[str]:
    found: set[str] = set()
    # Match `unset ... VAR ...`
    if re.search(r'(?:^|[;&|(\s])unset\s+', line):
        for var in REQUIRED_VARS:
            if re.search(rf'(?:^|\s){var}(?:\s|$|[;&|)])', line):
                found.add(var)
    # Match `env ... -u VAR ...`
    for var in REQUIRED_VARS:
        if re.search(rf'-u\s+{var}(?:\s|$|[;&|)\\])', line):
            found.add(var)
    return found


def is_reserve_invocation(stripped: str) -> bool:
    if not stripped or stripped.startswith("#"):
        return False
    if CASE_ARM_RE.match(stripped) or ALLOWED_TOOL_RE.match(stripped):
        return False
    if IGNORE_PREFIX_RE.match(stripped):
        return False
    if GAP_RESERVE_SH_RE.search(stripped):
        return True
    if GAP_RESERVE_RE.search(stripped):
        # Ignore lines that only quote "gap reserve" inside a message after `&& fail` / `|| fail`
        if re.match(r'^(?:&&|\|\|)\s*(?:fail|ok|pass|bad|ko|skip|die|echo|printf)\b', stripped):
            return False
        return True
    return False


files = sorted(glob.glob(os.path.join(target_dir, "*.sh")))
violations = []
checked = 0

for path in files:
    base = os.path.basename(path)
    if base == "test-gap-reserve-env-isolation.sh":
        continue
    with open(path, "r", encoding="utf-8", errors="replace") as fh:
        lines = fh.readlines()

    cleared_before_first_reserve: set[str] = set()
    first_reserve_line = None

    for idx, raw in enumerate(lines, 1):
        stripped = raw.strip()
        if not stripped or stripped.startswith("#"):
            continue
        if first_reserve_line is None:
            cleared_before_first_reserve |= cleared_vars_on_line(stripped)
            if is_reserve_invocation(stripped):
                first_reserve_line = idx
                break

    if first_reserve_line is None:
        continue

    checked += 1
    missing = [v for v in REQUIRED_VARS if v not in cleared_before_first_reserve]
    if missing:
        violations.append((path, first_reserve_line, missing))

if violations:
    for path, lineno, missing in violations:
        print(
            f"FAIL: {path}:{lineno} invokes gap reserve without clearing: {', '.join(missing)}",
            file=sys.stderr,
        )
    sys.exit(1)

print(f"OK: {checked} gap-reserve script(s) in {target_dir} clear all 4 server env vars")
PYEOF
}

if [[ "${1:-}" == "--scan" ]]; then
    shift
    scan_dir "${1:?--scan requires a directory}"
    exit 0
fi

PASS=0
FAIL=0
ok()   { echo "  PASS: $1"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $1" >&2; FAIL=$((FAIL + 1)); }

echo "=== INFRA-9820: CI gap-reserve canonical server env isolation lint ==="

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# ── Self-test 1: missing all 4 unsets must FAIL ──────────────────────────────
mkdir -p "$TMP/case1"
cat > "$TMP/case1/test-bad-missing.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
"$CHUMP_BIN" gap reserve --domain SPIKE --title "leak" --priority P2 --force
EOF
if out="$(scan_dir "$TMP/case1" 2>&1)"; then
    fail "case1: expected failure for script missing server env unsets (got: $out)"
else
    if grep -q "CHUMP_GAP_SERVER" <<<"$out" && grep -q "CHUMP_GAP_SERVER_MODE" <<<"$out"; then
        ok "case1: script missing server env unsets rejected"
    else
        fail "case1: failure message did not name missing vars: $out"
    fi
fi

# ── Self-test 2: partial unset (missing CHUMP_GAP_SERVER_MODE) must FAIL ─────
mkdir -p "$TMP/case2"
cat > "$TMP/case2/test-bad-partial.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
unset CHUMP_GAP_SERVER
"$CHUMP_BIN" gap reserve --domain SPIKE --title "leak" --priority P2 --force
EOF
if out="$(scan_dir "$TMP/case2" 2>&1)"; then
    fail "case2: expected failure for partial unset (got: $out)"
else
    if grep -q "CHUMP_GAP_SERVER_MODE" <<<"$out"; then
        ok "case2: partial unset missing CHUMP_GAP_SERVER_MODE rejected"
    else
        fail "case2: failure message did not name CHUMP_GAP_SERVER_MODE: $out"
    fi
fi

# ── Self-test 3: unset AFTER gap reserve must FAIL ───────────────────────────
mkdir -p "$TMP/case3"
cat > "$TMP/case3/test-bad-order.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
"$CHUMP_BIN" gap reserve --domain SPIKE --title "too-early" --priority P2 --force
unset CHUMP_GAP_SERVER CHUMP_GAP_SERVER_MODE CHUMP_STORE_API_URL CHUMP_GAP_API_URL
EOF
if out="$(scan_dir "$TMP/case3" 2>&1)"; then
    fail "case3: expected failure when unset occurs after gap reserve (got: $out)"
else
    ok "case3: unset after gap reserve rejected"
fi

# ── Self-test 4: all 4 unset before gap reserve must PASS ────────────────────
mkdir -p "$TMP/case4"
cat > "$TMP/case4/test-good.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
unset CHUMP_GAP_SERVER CHUMP_GAP_SERVER_MODE CHUMP_STORE_API_URL CHUMP_GAP_API_URL 2>/dev/null || true
"$CHUMP_BIN" gap reserve --domain SPIKE --title "isolated" --priority P2 --force
EOF
if out="$(scan_dir "$TMP/case4" 2>&1)"; then
    ok "case4: properly isolated script passes ($out)"
else
    fail "case4: properly isolated script failed unexpectedly: $out"
fi

# ── Self-test 5: comment/stub-only script must PASS (no false positive) ──────
mkdir -p "$TMP/case5"
cat > "$TMP/case5/test-stub-only.sh" <<'EOF'
#!/usr/bin/env bash
# mentions chump gap reserve in a comment
case "$1 $2" in
  "gap reserve") echo INFRA-9999 ;;
esac
echo "expected gap reserve call"
EOF
if out="$(scan_dir "$TMP/case5" 2>&1)"; then
    ok "case5: comment/stub-only script passes without false positive ($out)"
else
    fail "case5: comment/stub-only script falsely flagged: $out"
fi

# ── Live check 6: canonical sandbox primitive clears all 4 vars ──────────────
SANDBOX_LIB="$REPO_ROOT/scripts/coord/lib/test-sandbox.sh"
missing_sandbox=()
for v in CHUMP_GAP_SERVER CHUMP_GAP_SERVER_MODE CHUMP_STORE_API_URL CHUMP_GAP_API_URL; do
    grep -qE "^[[:space:]]*unset([[:space:]]+[A-Za-z0-9_]+)*[[:space:]]+${v}([[:space:]]|$)" "$SANDBOX_LIB" || missing_sandbox+=("$v")
done
if [[ ${#missing_sandbox[@]} -eq 0 ]]; then
    ok "live: scripts/coord/lib/test-sandbox.sh unsets all 4 server env vars"
else
    fail "live: scripts/coord/lib/test-sandbox.sh missing unset for: ${missing_sandbox[*]}"
fi

# ── Live check 7: entire scripts/ci/ tree passes ─────────────────────────────
if out="$(scan_dir "$REPO_ROOT/scripts/ci" 2>&1)"; then
    ok "live: $out"
else
    fail "live: scripts/ci scan failed:\n$out"
fi

echo
echo "=== Results: $PASS passed, $FAIL failed ==="
[[ "$FAIL" -eq 0 ]]
