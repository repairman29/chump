#!/usr/bin/env bash
# scripts/ci/test-ci-gap-reserve-env-guard.sh — INFRA-9824
#
# Prevents CI test scripts from leaking fixture gaps into a live canonical fleet
# gap server when run on a fleet node with CHUMP_GAP_SERVER_MODE=canonical or
# CHUMP_GAP_SERVER / CHUMP_STORE_API_URL / CHUMP_GAP_API_URL / CHUMP_GAP_URL
# exported.
#
# Modes:
#   default        Run the repo lint, mutant self-tests, and AC3 functional
#                  proof (test-gap-list-domain-summary.sh under
#                  CHUMP_GAP_SERVER_MODE=canonical against a local mock server).
#   --lint-only [DIR]
#                  Run only the static lint against DIR (default: scripts/ci).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

REQUIRED_VARS=(
    CHUMP_GAP_SERVER
    CHUMP_GAP_SERVER_MODE
    CHUMP_STORE_API_URL
    CHUMP_GAP_API_URL
    CHUMP_GAP_URL
)

lint_dir() {
    local target_dir="$1"
    python3 - "$target_dir" "${REQUIRED_VARS[@]}" <<'PYLINT'
import glob, os, re, sys

ci_dir = sys.argv[1]
required = sys.argv[2:]

# Match actual invocations of `gap reserve` or `gap-reserve.sh` (excluding
# comments, echo/log messages, stub case arms, cp/chmod setup, and --help).
skip_prefix_re = re.compile(
    r'^\s*(?:#|(?:(?:&&|\|\|)\s*)?(?:echo|ok|fail|skip|pass|bad|ko|printf)\b|["\']?gap reserve|(?:cp|chmod|\[|test)\b)'
)
gap_reserve_exec_re = re.compile(
    r'(?:(?:^|[;&|`=]|(?<!\w)\(|\s(?:if|elif|while|then|do|else|env|!)|[A-Za-z_][A-Za-z0-9_]*=\S+)\s*'
    r'(?:\$?\{?(?:CHUMP_BIN|CHUMP|BIN|BIN_DIR/chump)\}?|"\$(?:CHUMP_BIN|CHUMP|BIN|BIN_DIR/chump)"|"\$\{(?:CHUMP_BIN|CHUMP|BIN)[^"]*\}"|chump)\s+gap\s+reserve\b'
    r'|(?:^|[;&|`\s])(?:scripts/coord/|\./)?gap-reserve\.sh\b'
    r'|\bcheck_(?:any|error|ok)\b[^\n]*\bgap\s+reserve\b)'
)
help_only_re = re.compile(r'--help\b')
# INFRA-9823: `source|. .../isolate-gap-env.sh` (shared helper) unsets every
# required var.
isolate_helper_re = re.compile(r'^\s*(?:source|\.)\s+.*isolate-gap-env\.sh\b')

def find_unset_vars(non_comment_text: str) -> set[str]:
    """Return env var names explicitly unset via `unset ...` or `env ... -u VAR`."""
    found = set()
    # Join backslash-continued lines so multi-line `env -u ... \` or `unset ... \` works.
    joined = re.sub(r'\\\n', ' ', non_comment_text)
    for line in joined.splitlines():
        s = line.strip()
        if not s or s.startswith("#"):
            continue
        if isolate_helper_re.match(s):
            found.update(required)
            continue
        # Handle `unset VAR1 VAR2 ...` (possibly after `;`, `&&`, `||`, or `(`)
        for m in re.finditer(r'(?:^|[;&|(\s])unset\s+([^;&|)\n#]+)', s):
            tokens = re.split(r'\s+', m.group(1).strip())
            for tok in tokens:
                if re.fullmatch(r'[A-Z_][A-Z0-9_]*', tok):
                    found.add(tok)
        # Handle `env ... -u VAR ...` or `--unset=VAR`
        for m in re.finditer(r'(?:-u\s+|--unset=)([A-Z_][A-Z0-9_]*)', s):
            found.add(m.group(1))
    return found

violations = []
checked = 0
# The lint scripts themselves carry `gap reserve` heredoc fixtures; skip them.
SELF_LINTS = {"test-ci-gap-reserve-env-guard.sh", "test-ci-gap-reserve-isolation-lint.sh"}
for path in sorted(glob.glob(os.path.join(ci_dir, "*.sh"))):
    if os.path.basename(path) in SELF_LINTS:
        continue
    with open(path, errors="replace") as f:
        lines = f.readlines()
    non_comment_lines = [ln for ln in lines if not ln.lstrip().startswith("#")]
    matched = []
    for idx, ln in enumerate(lines, 1):
        if skip_prefix_re.match(ln):
            continue
        if gap_reserve_exec_re.search(ln) and not help_only_re.search(ln):
            matched.append((idx, ln.strip()))
    if not matched:
        continue
    checked += 1
    # Order matters: only unsets that appear BEFORE the first gap-reserve call count.
    first_idx = matched[0][0]
    unset_vars = find_unset_vars("".join(ln for i, ln in enumerate(lines, 1)
                                         if i < first_idx and not ln.lstrip().startswith("#")))
    missing = [v for v in required if v not in unset_vars]
    if missing:
        lineno, sample = matched[0]
        violations.append(
            f"{path}:{lineno}: invokes gap reserve without unsetting {', '.join(missing)} (sample: {sample[:100]})"
        )

if violations:
    for v in violations:
        print(v, file=sys.stderr)
    sys.exit(1)

print(f"lint ok: {checked} scripts/ci gap-reserve script(s) unset all {len(required)} canonical server env vars")
PYLINT
}

if [[ "${1:-}" == "--lint-only" ]]; then
    lint_dir "${2:-$REPO_ROOT/scripts/ci}"
    exit 0
fi

PASS=0
FAIL=0
ok()   { echo "  PASS: $1"; PASS=$((PASS+1)); }
fail() { echo "  FAIL: $1" >&2; FAIL=$((FAIL+1)); }

echo "=== INFRA-9824: CI gap-reserve canonical server env isolation guard ==="

# ── 1. Repo lint (AC1 + AC2) ─────────────────────────────────────────────────
if out="$(lint_dir "$REPO_ROOT/scripts/ci" 2>&1)"; then
    ok "AC1/AC2 repo lint: $out"
else
    fail "AC1/AC2 repo lint failed: $out"
fi

# ── 2. Mutant tests proving the guard catches regressions (AC2) ──────────────
TMP="$(mktemp -d)"
MOCK_PID=""
cleanup() {
    if [[ -n "$MOCK_PID" ]]; then
        kill "$MOCK_PID" 2>/dev/null || true
        wait "$MOCK_PID" 2>/dev/null || true
    fi
    rm -rf "$TMP"
}
trap cleanup EXIT

MUTANT_STRIP="$TMP/mutant-strip"
mkdir -p "$MUTANT_STRIP"
grep -v -e 'unset CHUMP_GAP_SERVER' -e 'isolate-gap-env' "$REPO_ROOT/scripts/ci/test-gap-list-domain-summary.sh" \
    > "$MUTANT_STRIP/test-gap-list-domain-summary.sh"
if out="$(lint_dir "$MUTANT_STRIP" 2>&1)"; then
    fail "AC2 mutant (stripped unset) unexpectedly passed lint: $out"
else
    if grep -q 'CHUMP_GAP_SERVER_MODE' <<<"$out"; then
        ok "AC2 mutant (stripped unset from test-gap-list-domain-summary.sh) rejected by lint"
    else
        fail "AC2 mutant failed lint but did not name missing vars: $out"
    fi
fi

MUTANT_PARTIAL="$TMP/mutant-partial"
mkdir -p "$MUTANT_PARTIAL"
cat > "$MUTANT_PARTIAL/test-partial.sh" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
unset CHUMP_GAP_SERVER
"$CHUMP_BIN" gap reserve --domain INFRA --title "partial unset fixture" --force
SH
if out="$(lint_dir "$MUTANT_PARTIAL" 2>&1)"; then
    fail "AC2 mutant (partial unset) unexpectedly passed lint: $out"
else
    if grep -q 'CHUMP_GAP_SERVER_MODE' <<<"$out" && grep -q 'CHUMP_STORE_API_URL' <<<"$out" && grep -q 'CHUMP_GAP_URL' <<<"$out"; then
        ok "AC2 mutant (partial unset missing 4 vars) rejected by lint"
    else
        fail "AC2 partial-unset mutant message missing expected vars: $out"
    fi
fi

# M3: all vars unset EXCEPT CHUMP_GAP_URL must be rejected naming CHUMP_GAP_URL.
MUTANT_NOURL="$TMP/mutant-nourl"
mkdir -p "$MUTANT_NOURL"
cat > "$MUTANT_NOURL/test-nourl.sh" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
unset CHUMP_GAP_SERVER CHUMP_GAP_SERVER_MODE CHUMP_STORE_API_URL CHUMP_GAP_API_URL
"$CHUMP_BIN" gap reserve --domain INFRA --title "no url unset" --force
SH
if out="$(lint_dir "$MUTANT_NOURL" 2>&1)"; then
    fail "AC2 mutant (CHUMP_GAP_URL not unset) unexpectedly passed lint: $out"
elif grep -q 'CHUMP_GAP_URL' <<<"$out"; then
    ok "AC2 mutant (CHUMP_GAP_URL not unset) rejected naming CHUMP_GAP_URL"
else
    fail "AC2 no-URL mutant message missing CHUMP_GAP_URL: $out"
fi

# M4: unset placed AFTER the gap reserve call is too late and must be rejected.
MUTANT_LATE="$TMP/mutant-late"
mkdir -p "$MUTANT_LATE"
cat > "$MUTANT_LATE/test-late.sh" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
"$CHUMP_BIN" gap reserve --domain INFRA --title "late unset" --force
unset CHUMP_GAP_SERVER CHUMP_GAP_SERVER_MODE CHUMP_STORE_API_URL CHUMP_GAP_API_URL CHUMP_GAP_URL
SH
if out="$(lint_dir "$MUTANT_LATE" 2>&1)"; then
    fail "AC2 mutant (unset after gap reserve) unexpectedly passed lint: $out"
else
    ok "AC2 mutant (unset after gap reserve) rejected by lint"
fi

GOOD_FIXTURE="$TMP/good-fixture"
mkdir -p "$GOOD_FIXTURE"
cat > "$GOOD_FIXTURE/test-good.sh" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
unset CHUMP_GAP_SERVER CHUMP_GAP_SERVER_MODE CHUMP_STORE_API_URL CHUMP_GAP_API_URL CHUMP_GAP_URL 2>/dev/null || true
"$CHUMP_BIN" gap reserve --domain INFRA --title "good fixture" --force
SH
if out="$(lint_dir "$GOOD_FIXTURE" 2>&1)"; then
    ok "AC2 positive fixture (all 5 vars unset) passes lint"
else
    fail "AC2 positive fixture unexpectedly failed lint: $out"
fi

# INFRA-9823: shared helper sourced before gap reserve passes; sourced after
# (too late) is rejected.
HELPER_EARLY="$TMP/helper-early"
HELPER_LATE="$TMP/helper-late"
mkdir -p "$HELPER_EARLY" "$HELPER_LATE"
cat > "$HELPER_EARLY/test-helper-early.sh" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/isolate-gap-env.sh"
"$CHUMP_BIN" gap reserve --domain INFRA --title "helper fixture" --force
SH
cat > "$HELPER_LATE/test-helper-late.sh" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
"$CHUMP_BIN" gap reserve --domain INFRA --title "helper fixture" --force
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/isolate-gap-env.sh"
SH
if out="$(lint_dir "$HELPER_EARLY" 2>&1)"; then
    ok "AC2 positive fixture (isolate-gap-env.sh sourced first) passes lint"
else
    fail "AC2 helper-sourced fixture unexpectedly failed lint: $out"
fi
if out="$(lint_dir "$HELPER_LATE" 2>&1)"; then
    fail "AC2 mutant (helper sourced after gap reserve) unexpectedly passed lint: $out"
else
    ok "AC2 mutant (helper sourced after gap reserve) rejected by lint"
fi

# ── 3. AC3 functional proof: test-gap-list-domain-summary.sh under canonical
#       server env writes ZERO rows/requests to the remote server ────────────
# shellcheck source=lib/discover-chump-bin.sh
source "$SCRIPT_DIR/lib/discover-chump-bin.sh"

REQ_LOG="$TMP/mock-server-requests.log"
PORT_FILE="$TMP/mock-server.port"
: > "$REQ_LOG"

python3 - "$REQ_LOG" "$PORT_FILE" <<'PYSERVER' &
import http.server, json, sys

req_log = sys.argv[1]
port_file = sys.argv[2]

class Handler(http.server.BaseHTTPRequestHandler):
    def _record(self):
        length = int(self.headers.get("Content-Length", "0") or "0")
        body = self.rfile.read(length).decode("utf-8", errors="replace") if length else ""
        with open(req_log, "a") as fh:
            fh.write(f"{self.command} {self.path} {body}\n")
        resp = json.dumps({"ok": True, "id": "LEAKED-999"}).encode("utf-8")
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(resp)))
        self.end_headers()
        self.wfile.write(resp)

    def do_GET(self): self._record()
    def do_POST(self): self._record()
    def do_PUT(self): self._record()
    def do_PATCH(self): self._record()
    def log_message(self, fmt, *args): pass

srv = http.server.HTTPServer(("127.0.0.1", 0), Handler)
with open(port_file, "w") as fh:
    fh.write(str(srv.server_address[1]))
srv.serve_forever()
PYSERVER
MOCK_PID=$!

for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
    [[ -s "$PORT_FILE" ]] && break
    sleep 0.1
done

if [[ ! -s "$PORT_FILE" ]]; then
    fail "AC3 mock canonical HTTP server failed to start"
else
    MOCK_PORT="$(cat "$PORT_FILE")"
    MOCK_URL="http://127.0.0.1:${MOCK_PORT}"
    DECOY_DB="$TMP/decoy-canonical-state.db"

    if (
        export CHUMP_BIN="$CHUMP_BIN"
        export CHUMP_GAP_SERVER_MODE="canonical"
        export CHUMP_GAP_SERVER="$MOCK_URL"
        export CHUMP_STORE_API_URL="$MOCK_URL"
        export CHUMP_GAP_API_URL="$MOCK_URL"
        export CHUMP_GAP_URL="$MOCK_URL"
        export CHUMP_STATE_DB="$DECOY_DB"
        # INFRA-9823: team-store shadow dual-write must not leak either.
        export CHUMP_STORE_SHADOW=1
        export CHUMP_TEAM_URL="$MOCK_URL"
        export CHUMP_TEAM_API_KEY="test-dummy-key"
        export CHUMP_TEAM_ID="00000000-0000-0000-0000-000000000001"
        bash "$REPO_ROOT/scripts/ci/test-gap-list-domain-summary.sh" >"$TMP/summary.out" 2>&1
    ); then
        ok "AC3 test-gap-list-domain-summary.sh passed with CHUMP_GAP_SERVER_MODE=canonical exported"
    else
        fail "AC3 test-gap-list-domain-summary.sh failed under canonical env: $(tail -20 "$TMP/summary.out")"
    fi

    req_count="$(wc -l < "$REQ_LOG" | tr -d '[:space:]')"
    if [[ "$req_count" -eq 0 ]]; then
        ok "AC3 zero HTTP requests/rows sent to remote canonical server ($MOCK_URL)"
    else
        fail "AC3 leaked $req_count request(s) to remote canonical server: $(cat "$REQ_LOG")"
    fi

    if [[ ! -e "$DECOY_DB" ]]; then
        ok "AC3 decoy inherited CHUMP_STATE_DB remained untouched"
    else
        fail "AC3 inherited CHUMP_STATE_DB ($DECOY_DB) was written"
    fi
fi

echo
echo "=== Results: $PASS passed, $FAIL failed ==="
[[ "$FAIL" -eq 0 ]]
