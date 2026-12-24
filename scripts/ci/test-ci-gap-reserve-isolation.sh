#!/usr/bin/env bash
# test-ci-gap-reserve-isolation.sh — INFRA-9829
#
# Prevents tempdir-scoped CI tests that call `gap reserve` from leaking fixture
# rows into a live canonical gap server (CHUMP_GAP_SERVER_MODE=canonical /
# CHUMP_GAP_SERVER / CHUMP_STORE_API_URL / CHUMP_GAP_API_URL / CHUMP_STATE_DB).
#
# Asserts:
#   1. Static lint: every tempdir-scoped scripts/ci/test-*.sh invoking
#      `gap reserve` (or `gap-reserve.sh`) isolates canonical-server & store
#      env vars (via lib/isolate-gap-env.sh, test-sandbox.sh, or explicit unset).
#   2. Helper verification: both lib/isolate-gap-env.sh and
#      scripts/coord/lib/test-sandbox.sh clear all canonical-server routing vars
#      from a poisoned caller environment.
#   3. Mutant kill: dropping isolation from a tempdir-scoped `gap reserve` test
#      fails the static lint.
#   4. Live regression: test-gap-list-domain-summary.sh passes when
#      CHUMP_GAP_SERVER_MODE=canonical, CHUMP_GAP_SERVER=http://127.0.0.1:1,
#      CHUMP_STORE_API_URL=http://127.0.0.1:1, CHUMP_GAP_API_URL=http://127.0.0.1:1,
#      and a decoy CHUMP_STATE_DB are exported in the caller environment, and
#      writes nothing to the decoy DB.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

PASS=0
FAIL=0
ok()   { echo "  PASS: $1"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $1" >&2; FAIL=$((FAIL + 1)); }

echo "=== INFRA-9829 CI gap-reserve canonical-server isolation gate ==="

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# ── Helper: static lint over a directory of test-*.sh scripts ────────────────
lint_gap_reserve_isolation() {
    local target_dir="$1"
    python3 - "$target_dir" <<'PY'
import glob, os, re, sys

ci_dir = sys.argv[1]
required_remote_vars = (
    "CHUMP_GAP_SERVER_MODE",
    "CHUMP_GAP_SERVER",
    "CHUMP_STORE_API_URL",
    "CHUMP_GAP_API_URL",
)

# Real CLI invocation of `gap reserve` (not help/usage checks, comments, echo/fail
# messages, or mock shell case arms like `"gap reserve")`).
invoke_re = re.compile(
    r'(?:(?:\$\{?(?:CHUMP_BIN|CHUMP|BIN)[^}\s]*\}?|\bchump)"?\s+gap\s+reserve\b'
    r'|scripts/coord/gap-reserve\.sh\b)'
)
non_exec_prefix_re = re.compile(
    r'^\s*(?:(?:&&|\|\|)\s*)?(?:echo|printf|fail|ok|pass|skip|ko|die|cp|chmod)\b'
)
help_or_mock_re = re.compile(r'(?:--help\b|^\s*"gap\s+reserve"|^\s*\'Bash\()')

def has_explicit_clear(text: str, var: str) -> bool:
    if re.search(rf'\bunset\b[^\n;#]*\b{var}\b', text):
        return True
    if re.search(rf'\benv\b[^\n;#]*-u\s+{var}\b', text):
        return True
    return False

violations = []
checked = 0

for path in sorted(glob.glob(os.path.join(ci_dir, "test-*.sh"))):
    with open(path, errors="replace") as f:
        lines = f.readlines()

    non_comment = [ln for ln in lines if not ln.lstrip().startswith("#")]
    nc_text = "".join(non_comment)

    # Only tempdir-scoped tests are subject to the isolation gate.
    is_tempdir = (
        "mktemp" in nc_text
        or "chump_test_sandbox_setup" in nc_text
        or "test-sandbox.sh" in nc_text
    )
    if not is_tempdir:
        continue

    matched = []
    for idx, ln in enumerate(lines, 1):
        stripped = ln.lstrip()
        if stripped.startswith("#"):
            continue
        if not invoke_re.search(ln):
            continue
        if non_exec_prefix_re.search(ln) or help_or_mock_re.search(ln):
            continue
        matched.append((idx, ln.strip()))

    if not matched:
        continue

    checked += 1

    # Accepted isolation mechanisms:
    #   (a) sources scripts/ci/lib/isolate-gap-env.sh (or lib/isolate-gap-env.sh)
    #   (b) sources scripts/coord/lib/test-sandbox.sh AND invokes chump_test_sandbox_setup
    #   (c) explicitly unsets all 4 remote routing vars AND unsets or pins CHUMP_STATE_DB
    sources_isolate = bool(
        re.search(r'(?:^|[;&|]\s*)(?:source|\.)\s+[^\n;#]*isolate-gap-env\.sh\b', nc_text, re.M)
    )
    uses_sandbox = (
        bool(re.search(r'(?:^|[;&|]\s*)(?:source|\.)\s+[^\n;#]*test-sandbox\.sh\b', nc_text, re.M))
        and "chump_test_sandbox_setup" in nc_text
    )
    explicit_all = (
        all(has_explicit_clear(nc_text, v) for v in required_remote_vars)
        and (
            has_explicit_clear(nc_text, "CHUMP_STATE_DB")
            or bool(re.search(r'\bCHUMP_STATE_DB=', nc_text))
        )
    )

    if not (sources_isolate or uses_sandbox or explicit_all):
        lineno, sample = matched[0]
        violations.append(
            f"{os.path.basename(path)}:{lineno}: tempdir-scoped `gap reserve` test "
            f"does not isolate canonical-server env vars (source lib/isolate-gap-env.sh, "
            f"use test-sandbox.sh, or unset CHUMP_GAP_SERVER_MODE/CHUMP_GAP_SERVER/"
            f"CHUMP_STORE_API_URL/CHUMP_GAP_API_URL/CHUMP_STATE_DB): {sample}"
        )

if checked == 0:
    print("ERROR: lint matched 0 scripts/ci/test-*.sh files", file=sys.stderr)
    sys.exit(2)

if violations:
    for v in violations:
        print(v, file=sys.stderr)
    sys.exit(1)

print(f"checked {checked} tempdir-scoped gap-reserve test(s): all isolated")
PY
}

# ── 1. Static lint over scripts/ci ───────────────────────────────────────────
if out="$(lint_gap_reserve_isolation "$REPO_ROOT/scripts/ci" 2>&1)"; then
    ok "static lint passed ($out)"
else
    fail "static lint failed:"
    printf '%s\n' "$out" >&2
fi

# ── 2. Helper verification under poisoned env ────────────────────────────────
if env \
    CHUMP_GAP_SERVER_MODE=canonical \
    CHUMP_GAP_SERVER=http://127.0.0.1:1 \
    CHUMP_STORE_API_URL=http://127.0.0.1:1 \
    CHUMP_GAP_API_URL=http://127.0.0.1:1 \
    CHUMP_GAP_URL=http://127.0.0.1:1/api/gap \
    CHUMP_STATE_DB="$TMP/poison.db" \
    bash -c '
        set -euo pipefail
        source "$1"
        for v in CHUMP_GAP_SERVER_MODE CHUMP_GAP_SERVER CHUMP_STORE_API_URL CHUMP_GAP_API_URL CHUMP_GAP_URL CHUMP_STATE_DB; do
            if [[ -n "${!v+x}" ]]; then
                echo "still set: $v=${!v}" >&2
                exit 1
            fi
        done
    ' _ "$REPO_ROOT/scripts/ci/lib/isolate-gap-env.sh"; then
    ok "lib/isolate-gap-env.sh unsets all canonical-server & store env vars"
else
    fail "lib/isolate-gap-env.sh left a poisoned env var set"
fi

if env \
    CHUMP_GAP_SERVER_MODE=canonical \
    CHUMP_GAP_SERVER=http://127.0.0.1:1 \
    CHUMP_STORE_API_URL=http://127.0.0.1:1 \
    CHUMP_GAP_API_URL=http://127.0.0.1:1 \
    CHUMP_GAP_URL=http://127.0.0.1:1/api/gap \
    CHUMP_STATE_DB="$TMP/poison.db" \
    bash -c '
        set -euo pipefail
        source "$1"
        chump_test_sandbox_setup "$2"
        for v in CHUMP_GAP_SERVER_MODE CHUMP_GAP_SERVER CHUMP_STORE_API_URL CHUMP_GAP_API_URL CHUMP_GAP_URL; do
            if [[ -n "${!v+x}" ]]; then
                echo "still set after sandbox setup: $v=${!v}" >&2
                exit 1
            fi
        done
        [[ "$CHUMP_STATE_DB" == "$2/.chump/state.db" ]] || {
            echo "CHUMP_STATE_DB not pinned to sandbox: $CHUMP_STATE_DB" >&2
            exit 1
        }
    ' _ "$REPO_ROOT/scripts/coord/lib/test-sandbox.sh" "$TMP/sb"; then
    ok "scripts/coord/lib/test-sandbox.sh clears remote vars and pins CHUMP_STATE_DB"
else
    fail "scripts/coord/lib/test-sandbox.sh failed poisoned-env isolation check"
fi

# ── 3. Mutant kill: stripping isolation must fail the lint ───────────────────
MUTANT_DIR="$TMP/mutant-ci"
mkdir -p "$MUTANT_DIR"
sed '/isolate-gap-env\.sh/d; /unset CHUMP_GAP_SERVER/d' \
    "$REPO_ROOT/scripts/ci/test-gap-list-domain-summary.sh" \
    > "$MUTANT_DIR/test-gap-list-domain-summary.sh"
if lint_gap_reserve_isolation "$MUTANT_DIR" >/dev/null 2>&1; then
    fail "mutant kill failed: unisolated copy of test-gap-list-domain-summary.sh passed lint"
else
    ok "mutant kill: dropping isolation from test-gap-list-domain-summary.sh fails lint"
fi

# ── 4. Live regression: test-gap-list-domain-summary.sh under poisoned env ───
# shellcheck source=lib/discover-chump-bin.sh
source "$SCRIPT_DIR/lib/discover-chump-bin.sh"

DECOY_DB="$TMP/poisoned-canonical.db"
if out="$(
    env \
        CHUMP_GAP_SERVER_MODE=canonical \
        CHUMP_GAP_SERVER=http://127.0.0.1:1 \
        CHUMP_STORE_API_URL=http://127.0.0.1:1 \
        CHUMP_GAP_API_URL=http://127.0.0.1:1 \
        CHUMP_STATE_DB="$DECOY_DB" \
        CHUMP_BIN="$CHUMP_BIN" \
        bash "$REPO_ROOT/scripts/ci/test-gap-list-domain-summary.sh" 2>&1
)"; then
    ok "test-gap-list-domain-summary.sh passed under CHUMP_GAP_SERVER_MODE=canonical CHUMP_GAP_SERVER=http://127.0.0.1:1"
else
    fail "test-gap-list-domain-summary.sh failed under poisoned canonical env:"
    printf '%s\n' "$out" >&2
fi

if [[ ! -e "$DECOY_DB" ]]; then
    ok "poisoned CHUMP_STATE_DB was untouched ($DECOY_DB does not exist)"
else
    fail "test-gap-list-domain-summary.sh wrote into poisoned CHUMP_STATE_DB ($DECOY_DB)"
fi

echo
echo "=== Results: $PASS passed, $FAIL failed ==="
[[ "$FAIL" -eq 0 ]]
