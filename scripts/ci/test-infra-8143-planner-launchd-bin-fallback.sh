#!/usr/bin/env bash
# scripts/ci/test-infra-8143-planner-launchd-bin-fallback.sh — INFRA-8143
#
# install-chump-planner-launchd.sh's --once path resolves the chump-plan
# binary via `command -v` (needs it on PATH) before falling back to
# $REPO_ROOT/target/{release,debug}/chump-plan and then — new in this
# change — $HOME/.cargo/bin/chump-plan. That last fallback exists because
# the chump-gap-priority-writer.service housekeeping organ runs under
# systemd's bare service PATH (no ~/.cargo/bin), so `command -v chump-plan`
# fails there even though the cargo-installed binary exists. Pins:
#   1. With only $HOME/.cargo/bin/chump-plan present (PATH stripped of it,
#      no target/{release,debug} binary) --once exits 0 and writes
#      .chump-locks/gap-priority.json with the stub's content.
#   2. With no binary anywhere in the resolution chain, --once exits 1 and
#      prints "chump-plan binary not found".
# Hermetic: synthetic $HOME/$REPO_ROOT, no real cargo/chump-plan install
# touched, no network.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT_REAL="$(cd "$SCRIPT_DIR/../.." && pwd)"
INSTALLER="$REPO_ROOT_REAL/scripts/setup/install-chump-planner-launchd.sh"

pass() { echo "  PASS: $*"; }
fail() { echo "  FAIL: $*" >&2; exit 1; }

echo "=== test-infra-8143-planner-launchd-bin-fallback.sh (INFRA-8143) ==="
bash -n "$INSTALLER" || fail "install-chump-planner-launchd.sh bash -n"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

FAKE_HOME="$TMP/home"
FAKE_REPO="$TMP/repo"
mkdir -p "$FAKE_HOME/.cargo/bin" "$FAKE_REPO/docs/gaps" "$FAKE_REPO/.chump-locks"

# --- test 1: only ~/.cargo/bin/chump-plan present -> --once succeeds ---
cat > "$FAKE_HOME/.cargo/bin/chump-plan" <<'STUB'
#!/usr/bin/env bash
echo '{"version":"0.2","items":[]}'
STUB
chmod +x "$FAKE_HOME/.cargo/bin/chump-plan"

OUT="$(
  HOME="$FAKE_HOME" \
  PATH="/usr/bin:/bin" \
  CHUMP_PLANNER_REPO_ROOT="$FAKE_REPO" \
  bash "$INSTALLER" --once 2>&1
)"
rc=$?
if [[ $rc -ne 0 ]]; then
  fail "expected exit 0 with only ~/.cargo/bin/chump-plan present, got rc=$rc; output: $OUT"
fi
pass "exits 0 when chump-plan is only under \$HOME/.cargo/bin (not on PATH)"

if [[ ! -f "$FAKE_REPO/.chump-locks/gap-priority.json" ]]; then
  fail "gap-priority.json was not written"
fi
if ! grep -q '"version":"0.2"' "$FAKE_REPO/.chump-locks/gap-priority.json"; then
  fail "gap-priority.json does not contain the stub's output"
fi
pass "gap-priority.json written with the resolved binary's output"

# --- test 2: no binary anywhere -> --once fails closed with exit 1 ---
rm -f "$FAKE_REPO/.chump-locks/gap-priority.json"
rm -rf "$FAKE_HOME/.cargo"
OUT2="$(
  HOME="$FAKE_HOME" \
  PATH="/usr/bin:/bin" \
  CHUMP_PLANNER_REPO_ROOT="$FAKE_REPO" \
  bash "$INSTALLER" --once 2>&1
)"
rc2=$?
if [[ $rc2 -eq 0 ]]; then
  fail "expected non-zero exit with no chump-plan binary anywhere, got rc=0"
fi
if ! grep -q "chump-plan binary not found" <<<"$OUT2"; then
  fail "expected 'chump-plan binary not found' error, got: $OUT2"
fi
pass "fails closed (non-zero, clear error) when no chump-plan binary is resolvable"

echo
echo "=== Summary: all checks passed ==="
