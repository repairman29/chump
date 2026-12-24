#!/usr/bin/env bash
# test-ci-gap-server-isolation.sh — INFRA-9823
#
# Guards against CI test fixtures leaking into a canonical production gap
# server when tests run on a fleet node that exports CHUMP_GAP_SERVER,
# CHUMP_GAP_SERVER_MODE, CHUMP_GAP_API_URL, or CHUMP_STORE_API_URL.
#
# Checks:
#   1. Functional: running test-gap-list-domain-summary.sh with CHUMP_GAP_SERVER
#      + CHUMP_GAP_SERVER_MODE=canonical + CHUMP_GAP_API_URL + CHUMP_STORE_API_URL
#      pointed at a live local sentinel HTTP server passes with ZERO requests
#      hitting the sentinel.
#   2. Functional: running test-gap-list-domain-summary.sh with an unreachable
#      sentinel URL (http://127.0.0.1:1) passes without attempting remote calls.
#   3. Functional: chump_test_sandbox_setup (scripts/coord/lib/test-sandbox.sh)
#      unsets all remote gap/store server env vars.
#   4. Static CI guard: every scripts/ci/*.sh that executes a state-writing
#      chump gap verb against a tempdir either sources test-sandbox.sh or
#      unsets all 8 remote vars (CHUMP_GAP_SERVER, CHUMP_GAP_SERVER_MODE,
#      CHUMP_GAP_API_URL, CHUMP_STORE_API_URL, CHUMP_GAP_URL,
#      CHUMP_STORE_BACKEND, CHUMP_TEAM_URL, CHUMP_STORE_SHADOW).
#   5. Mutant proof: stripping the isolation unset from test-gap-list-domain-summary.sh
#      fails both the static guard and the live sentinel check.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

# shellcheck source=scripts/ci/lib/discover-chump-bin.sh
source "$SCRIPT_DIR/lib/discover-chump-bin.sh"

PASS=0
FAIL=0
ok()   { echo "  PASS: $1"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $1"; FAIL=$((FAIL + 1)); }

TMP="$(mktemp -d)"
SENTINEL_PID=""
cleanup() {
    if [[ -n "$SENTINEL_PID" ]]; then
        kill "$SENTINEL_PID" 2>/dev/null || true
        wait "$SENTINEL_PID" 2>/dev/null || true
    fi
    rm -rf "$TMP"
}
trap cleanup EXIT

echo "=== INFRA-9823 CI gap-server isolation guard ==="
echo

# Start a local sentinel HTTP server on 127.0.0.1:<ephemeral> that logs every
# incoming request and returns 500 so any leak is caught immediately.
SENTINEL_LOG="$TMP/sentinel-requests.log"
SENTINEL_PORT_FILE="$TMP/sentinel.port"
: > "$SENTINEL_LOG"

python3 - "$SENTINEL_PORT_FILE" "$SENTINEL_LOG" <<'PY' &
import http.server, socketserver, sys

port_file, log_file = sys.argv[1], sys.argv[2]

class SentinelHandler(http.server.BaseHTTPRequestHandler):
    def _record(self):
        length = int(self.headers.get("Content-Length", "0") or "0")
        body = self.rfile.read(length).decode("utf-8", errors="replace") if length else ""
        with open(log_file, "a", encoding="utf-8") as fh:
            fh.write(f"{self.command} {self.path} {body[:200]}\n")
        self.send_response(500)
        self.end_headers()
        self.wfile.write(b'{"error":"sentinel_hit"}')
    do_GET = _record
    do_POST = _record
    do_PUT = _record
    do_DELETE = _record
    def log_message(self, fmt, *args):
        pass

with socketserver.TCPServer(("127.0.0.1", 0), SentinelHandler) as srv:
    with open(port_file, "w", encoding="utf-8") as fh:
        fh.write(str(srv.server_address[1]))
    srv.serve_forever()
PY
SENTINEL_PID=$!

for _ in $(seq 1 50); do
    [[ -s "$SENTINEL_PORT_FILE" ]] && break
    sleep 0.05
done
SENTINEL_PORT="$(cat "$SENTINEL_PORT_FILE" 2>/dev/null || true)"
if [[ -z "$SENTINEL_PORT" ]]; then
    echo "FATAL: sentinel HTTP server did not start" >&2
    exit 2
fi
SENTINEL_URL="http://127.0.0.1:${SENTINEL_PORT}"

# ── Check 1: live sentinel HTTP server ───────────────────────────────────────
echo "--- Check 1: test-gap-list-domain-summary.sh makes zero calls to sentinel server ---"
if env \
    CHUMP_BIN="$CHUMP_BIN" \
    CHUMP_GAP_SERVER="$SENTINEL_URL" \
    CHUMP_GAP_SERVER_MODE="canonical" \
    CHUMP_GAP_API_URL="$SENTINEL_URL" \
    CHUMP_STORE_API_URL="$SENTINEL_URL" \
    CHUMP_GAP_URL="${SENTINEL_URL}/api/gap" \
    bash "$REPO_ROOT/scripts/ci/test-gap-list-domain-summary.sh" >"$TMP/c1.out" 2>&1; then
    req_count="$(wc -l < "$SENTINEL_LOG" | tr -d '[:space:]')"
    if [[ "$req_count" -eq 0 ]]; then
        ok "test-gap-list-domain-summary.sh passed with 0 requests to sentinel ($SENTINEL_URL)"
    else
        fail "sentinel received $req_count request(s): $(head -3 "$SENTINEL_LOG")"
    fi
else
    fail "test-gap-list-domain-summary.sh failed under sentinel env: $(tail -10 "$TMP/c1.out")"
fi

# ── Check 2: unreachable sentinel URL ────────────────────────────────────────
echo "--- Check 2: test-gap-list-domain-summary.sh passes with unreachable sentinel URL ---"
if env \
    CHUMP_BIN="$CHUMP_BIN" \
    CHUMP_GAP_SERVER="http://127.0.0.1:1" \
    CHUMP_GAP_SERVER_MODE="canonical" \
    CHUMP_GAP_API_URL="http://127.0.0.1:1" \
    CHUMP_STORE_API_URL="http://127.0.0.1:1" \
    CHUMP_GAP_URL="http://127.0.0.1:1/api/gap" \
    bash "$REPO_ROOT/scripts/ci/test-gap-list-domain-summary.sh" >"$TMP/c2.out" 2>&1; then
    ok "test-gap-list-domain-summary.sh passed with unreachable sentinel URL (http://127.0.0.1:1)"
else
    fail "test-gap-list-domain-summary.sh failed under unreachable sentinel URL: $(tail -10 "$TMP/c2.out")"
fi

# ── Check 3: shared test-sandbox.sh clears all remote gap env vars ───────────
echo "--- Check 3: chump_test_sandbox_setup clears remote gap server env vars ---"
sb_check="$(
    export CHUMP_GAP_SERVER="$SENTINEL_URL"
    export CHUMP_GAP_SERVER_MODE="canonical"
    export CHUMP_GAP_API_URL="$SENTINEL_URL"
    export CHUMP_STORE_API_URL="$SENTINEL_URL"
    export CHUMP_GAP_URL="${SENTINEL_URL}/api/gap"
    # shellcheck source=scripts/coord/lib/test-sandbox.sh
    source "$REPO_ROOT/scripts/coord/lib/test-sandbox.sh"
    SB="$TMP/sandbox-check"
    chump_test_sandbox_setup "$SB"
    for v in CHUMP_GAP_SERVER CHUMP_GAP_SERVER_MODE CHUMP_GAP_API_URL CHUMP_STORE_API_URL CHUMP_GAP_URL; do
        if [[ -n "${!v+x}" ]]; then
            echo "STILL_SET:$v"
        fi
    done
    chump_test_sandbox_cleanup "$SB"
)"
if [[ -z "$sb_check" ]]; then
    ok "chump_test_sandbox_setup unsets all remote gap/store server env vars"
else
    fail "chump_test_sandbox_setup left env var(s) set: $sb_check"
fi

# ── Check 4: static lint over scripts/ci/*.sh ────────────────────────────────
echo "--- Check 4: static lint — all state-writing tempdir CI tests isolate remote gap env ---"
lint_remote_gap_isolation() {
    local target_dir="$1"
    python3 - "$target_dir" <<'PYLINT'
import glob, os, re, sys

ci_dir = sys.argv[1]
req_vars = [
    "CHUMP_GAP_SERVER",
    "CHUMP_GAP_SERVER_MODE",
    "CHUMP_GAP_API_URL",
    "CHUMP_STORE_API_URL",
    "CHUMP_GAP_URL",
    "CHUMP_STORE_BACKEND",
    "CHUMP_TEAM_URL",
    "CHUMP_STORE_SHADOW",
]

exec_verb_re = re.compile(
    r'(?:^|[;&|]\s*|\$\(\s*|(?<![A-Za-z0-9_])\(\s*|env\s+[^;\n]*\s+)'
    r'(?:[A-Z_][A-Z0-9_]*=\S+\s+)*'
    r'(?:"?\$\{?(?:CHUMP_BIN|CHUMP|BIN|CHUMP_CLI|BINARY|chump_bin)\}?"?|"?\$[A-Z_]*DIR/chump"?|\bchump\b)\s+'
    r'gap\s+(?:reserve|set|update|modify|edit|change|ship|close|close-decomposed|link-pr|unlink-pr|decompose|rebalance|consolidate|import|sync|restore|rate)\b'
)
help_re = re.compile(r'--help\b|-h\b')
log_re = re.compile(
    r'^\s*(?:#|grep|rg|awk|sed|echo|printf|ok\s|fail\s|ko\s|pass\s|skip\s|report\s|note_fail\s|!\s*grep\b|&&\s*(?:ok|pass|fail)\s)'
)

violations = []
for path in sorted(glob.glob(os.path.join(ci_dir, "*.sh"))):
    with open(path, errors="replace") as fh:
        raw = fh.read()
    lines = raw.splitlines()
    in_hd = None
    matched = []
    for idx, ln in enumerate(lines, 1):
        if in_hd:
            if ln.strip() == in_hd:
                in_hd = None
            continue
        hm = re.search(r'<<-?\s*[\'"]?([A-Za-z_][A-Za-z0-9_]*)[\'"]?', ln)
        if hm and not ln.lstrip().startswith("#") and re.search(r'(?:cat\s*>|python3|sqlite3)', ln):
            in_hd = hm.group(1)
            continue
        if log_re.search(ln) or help_re.search(ln):
            continue
        if exec_verb_re.search(ln):
            matched.append((idx, ln.strip()))
    if not matched:
        continue
    # Only check scripts operating on a tempdir/isolated store
    if "mktemp" not in raw and "test-sandbox.sh" not in raw:
        continue
    # Join backslash-continued lines for env/unset matching (excluding comment lines)
    nc_lines = [ln for ln in lines if not ln.lstrip().startswith("#")]
    joined = re.sub(r'\\\n\s*', ' ', "\n".join(nc_lines))

    uses_sandbox = (
        "test-sandbox.sh" in joined
        and bool(re.search(r'\b(?:chump_test_sandbox_setup|chump_test_unset_remote_gap_env)\b', joined))
    )
    if uses_sandbox:
        continue

    missing = []
    for v in req_vars:
        unset_ok = bool(re.search(rf'(?:\bunset\b[^\n]*\b{v}\b|\benv\b[^\n]*-u\s+{v}\b)', joined))
        # Allow tests that explicitly pin a var to a local 127.0.0.1 sentinel (e.g. test-store-unreachable.sh)
        local_pin_ok = bool(re.search(rf'\b{v}=(?:["\']?http://127\.0\.0\.1:|"\$UNREACHABLE_URL")', joined))
        if not (unset_ok or local_pin_ok):
            missing.append(v)
    if missing:
        lineno, sample = matched[0]
        violations.append(
            f"{path}:{lineno}: missing remote gap-server isolation ({', '.join(missing)}): {sample}"
        )

if violations:
    for v in violations:
        print(v, file=sys.stderr)
    sys.exit(1)
PYLINT
}

if lint_remote_gap_isolation "$REPO_ROOT/scripts/ci" >"$TMP/lint.out" 2>&1; then
    ok "all state-writing tempdir scripts in scripts/ci/ isolate remote gap server env vars"
else
    fail "static isolation lint found violation(s): $(cat "$TMP/lint.out")"
fi

# ── Check 5: mutant proof ────────────────────────────────────────────────────
echo "--- Check 5: mutant dropping isolation fails both static lint and live sentinel ---"
MUT_DIR="$TMP/mutant-ci"
mkdir -p "$MUT_DIR"
# Strip the INFRA-9823 unset lines from a copy of test-gap-list-domain-summary.sh
python3 - "$REPO_ROOT/scripts/ci/test-gap-list-domain-summary.sh" "$MUT_DIR/test-gap-list-domain-summary.sh" <<'PY'
import re, sys
src = open(sys.argv[1]).read()
# Collapse backslash continuations on the unset line, then remove the whole unset command
mut = re.sub(r'unset CHUMP_GAP_SERVER(?:[^\n\\]|\\(?!\n))*(?:\\\n(?:[^\n\\]|\\(?!\n))*)*\n', '', src)
assert "unset CHUMP_GAP_SERVER" not in mut, "mutant did not strip unset"
open(sys.argv[2], "w").write(mut)
PY

bash -n "$MUT_DIR/test-gap-list-domain-summary.sh" || { fail "mutant script has syntax error"; exit 1; }

if lint_remote_gap_isolation "$MUT_DIR" >/dev/null 2>&1; then
    fail "mutant without unset unexpectedly passed static lint"
else
    ok "mutant without unset fails static isolation lint"
fi

: > "$SENTINEL_LOG"
set +e
env \
    CHUMP_BIN="$CHUMP_BIN" \
    CHUMP_GAP_SERVER="$SENTINEL_URL" \
    CHUMP_GAP_SERVER_MODE="canonical" \
    CHUMP_GAP_API_URL="$SENTINEL_URL" \
    CHUMP_STORE_API_URL="$SENTINEL_URL" \
    CHUMP_GAP_URL="${SENTINEL_URL}/api/gap" \
    bash "$MUT_DIR/test-gap-list-domain-summary.sh" >"$TMP/mut.out" 2>&1
mut_rc=$?
set -e
mut_hits="$(wc -l < "$SENTINEL_LOG" | tr -d '[:space:]')"
if [[ "$mut_rc" -ne 0 && "$mut_hits" -gt 0 ]]; then
    ok "mutant without unset hits sentinel and fails (rc=$mut_rc, sentinel_hits=$mut_hits)"
else
    fail "mutant without unset did not hit sentinel as expected (rc=$mut_rc, sentinel_hits=$mut_hits)"
fi

# ── Check 6: partial mutant (only the original 4 vars unset) must fail lint ──
echo "--- Check 6: mutant unsetting only 4 of 8 vars fails static lint ---"
PART_DIR="$TMP/mutant-partial"
mkdir -p "$PART_DIR"
python3 - "$REPO_ROOT/scripts/ci/test-gap-list-domain-summary.sh" "$PART_DIR/test-gap-list-domain-summary.sh" <<'PY'
import re, sys
src = open(sys.argv[1]).read()
mut = re.sub(r'unset CHUMP_GAP_SERVER(?:[^\n\\]|\\(?!\n))*(?:\\\n(?:[^\n\\]|\\(?!\n))*)*\n',
             'unset CHUMP_GAP_SERVER CHUMP_GAP_SERVER_MODE CHUMP_GAP_API_URL CHUMP_STORE_API_URL\n', src)
assert mut != src, "partial mutant did not change script"
open(sys.argv[2], "w").write(mut)
PY
if lint_remote_gap_isolation "$PART_DIR" >/dev/null 2>&1; then
    fail "partial mutant (4 of 8 vars) unexpectedly passed static lint"
else
    ok "partial mutant (4 of 8 vars) fails static isolation lint"
fi

echo
echo "=== Results: $PASS passed, $FAIL failed ==="
[[ "$FAIL" -eq 0 ]]
