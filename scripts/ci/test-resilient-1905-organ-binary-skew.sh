#!/usr/bin/env bash
# scripts/ci/test-resilient-1905-organ-binary-skew.sh — RESILIENT-1905
#
# node-refresh-chump.sh kept `chump` current with origin/main but nothing
# watched the OTHER binaries an organ-manifest.txt `requires=bin:*` declares
# — chump-fleet-server on the hub sat 48 days stale (built 2026-09-12) while
# /api/store/gaps answered 404, because no per-binary staleness check and no
# per-tick rebuild ever looked past `chump` itself.
#
# This test guards the two-sided fix:
#   1. scripts/coord/fleet-doctor-strict.sh's check_organ_binary_skew goes
#      RED when a requires=bin:* workspace binary (chump-integrator, in the
#      fixture) is older than a source file under its crate — and PASSes
#      once the binary is "rebuilt" (mtime bumped past the source).
#   2. scripts/ops/node-refresh-chump.sh's _refresh_other_organ_binaries
#      rebuilds + installs a stale organ binary found via organ-manifest.txt
#      (stubbed cargo so no real compile happens in CI) and restarts any
#      enabled unit whose requires= names it.
#
# This file is intentionally self-contained (no network, no real cargo
# build) — see scripts/coord/wire-unwired-tests.sh wiring in ci.yml +
# src/preflight.rs.
set -uo pipefail

REAL_REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
pass() { printf 'PASS: %s\n' "$*"; }
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }

DOCTOR="$REAL_REPO/scripts/coord/fleet-doctor-strict.sh"
REFRESH="$REAL_REPO/scripts/ops/node-refresh-chump.sh"
[[ -f "$DOCTOR" ]] || fail "fleet-doctor-strict.sh missing"
[[ -f "$REFRESH" ]] || fail "node-refresh-chump.sh missing"

TMPDIR_BASE="$(mktemp -d -t test-resilient-1905-organ-binary-skew-XXXXXX)"
trap 'rm -rf "$TMPDIR_BASE"' EXIT

# --- fixture: a tiny "workspace" with one organ binary (chump-integrator) --
FIXTURE="$TMPDIR_BASE/repo"
mkdir -p "$FIXTURE/crates/chump-integrator/src" "$FIXTURE/.chump-locks" "$FIXTURE/bin"
MANIFEST="$FIXTURE/scripts/ops/organ-manifest.txt"
mkdir -p "$(dirname "$MANIFEST")"
cat > "$MANIFEST" <<'EOF'
enabled     chump-integrator.timer  role=muscle requires=bin:chump-integrator home=any
EOF
echo 'fn main() {}' > "$FIXTURE/crates/chump-integrator/src/main.rs"

AMB="$FIXTURE/.chump-locks/ambient.jsonl"

# ── Part 1: check_organ_binary_skew (fleet-doctor-strict.sh) ───────────────
export FLEET_DOCTOR_SOURCED=1
# shellcheck disable=SC1090
source "$DOCTOR"

last_status() { printf '%s' "${STATUSES[-1]:-}"; }
last_detail() { printf '%s' "${DETAILS[-1]:-}"; }

# Backdated binary: binary older than the crate's source file -> RED.
touch -d '2 hours ago' "$FIXTURE/bin/chump-integrator"
chmod +x "$FIXTURE/bin/chump-integrator"
touch "$FIXTURE/crates/chump-integrator/src/main.rs"

CHECKS=(); STATUSES=(); DETAILS=(); REMEDIES=(); PASS_COUNT=0; FAIL_COUNT=0
REPO_ROOT="$FIXTURE"
PATH="$FIXTURE/bin:$PATH" CHUMP_ORGAN_MANIFEST="$MANIFEST" CHUMP_AMBIENT_LOG="$AMB" check_organ_binary_skew
if [[ "$(last_status)" == "fail" ]] && [[ "$(last_detail)" == *"chump-integrator"* ]]; then
    pass "RESILIENT-1905: check_organ_binary_skew RED on a backdated organ binary, names chump-integrator"
else
    fail "expected fail naming chump-integrator, got status=$(last_status) detail=$(last_detail)"
fi
if grep -q '"kind":"organ_binary_skew"' "$AMB" 2>/dev/null; then
    pass "RESILIENT-1905: kind=organ_binary_skew written to ambient.jsonl"
else
    fail "expected kind=organ_binary_skew in $AMB"
fi

# MUTANT KILLER: `chump` itself must be excluded from this check (Check 1
# above already owns it) — a mutant that dropped the chump-skip would double
# count or crash on the main repo's own chump binary during a real run.
CHECKS=(); STATUSES=(); DETAILS=(); REMEDIES=(); PASS_COUNT=0; FAIL_COUNT=0
CHUMP_ONLY_MANIFEST="$TMPDIR_BASE/chump-only-manifest.txt"
printf 'enabled     chump-node-refresh.timer  role=brain requires=bin:chump home=any\n' > "$CHUMP_ONLY_MANIFEST"
REPO_ROOT="$FIXTURE"
CHUMP_ORGAN_MANIFEST="$CHUMP_ONLY_MANIFEST" CHUMP_AMBIENT_LOG="$AMB" check_organ_binary_skew
if [[ "$(last_status)" == "pass" ]] && [[ "$(last_detail)" == *"0 organ-manifest"* ]]; then
    pass "RESILIENT-1905: bin:chump alone is skipped (owned by Check 1), 0 checked"
else
    fail "expected pass/0-checked for a chump-only manifest, got status=$(last_status) detail=$(last_detail)"
fi

# Rebuild (bump mtime past source) -> PASS.
sleep 0.05
touch "$FIXTURE/bin/chump-integrator"
CHECKS=(); STATUSES=(); DETAILS=(); REMEDIES=(); PASS_COUNT=0; FAIL_COUNT=0
REPO_ROOT="$FIXTURE"
PATH="$FIXTURE/bin:$PATH" CHUMP_ORGAN_MANIFEST="$MANIFEST" CHUMP_AMBIENT_LOG="$AMB" check_organ_binary_skew
if [[ "$(last_status)" == "pass" ]]; then
    pass "RESILIENT-1905: check_organ_binary_skew PASSes once the binary is current"
else
    fail "expected pass after rebuild, got status=$(last_status) detail=$(last_detail)"
fi

# A binary this workspace does NOT build (e.g. a system tool like git) must
# never be flagged — organ_workspace_bin_crate_dir returns empty for it.
SYS_MANIFEST="$TMPDIR_BASE/sys-manifest.txt"
printf 'enabled     chump-almanac-liveness.timer  role=data requires=bin:git home=any\n' > "$SYS_MANIFEST"
CHECKS=(); STATUSES=(); DETAILS=(); REMEDIES=(); PASS_COUNT=0; FAIL_COUNT=0
REPO_ROOT="$FIXTURE"
CHUMP_ORGAN_MANIFEST="$SYS_MANIFEST" CHUMP_AMBIENT_LOG="$AMB" check_organ_binary_skew
if [[ "$(last_status)" == "pass" ]]; then
    pass "RESILIENT-1905: a non-workspace bin (git) is never flagged"
else
    fail "expected pass for a git-only manifest, got status=$(last_status) detail=$(last_detail)"
fi

# ── Part 2: organ_workspace_bin_crate_dir / organ_manifest_required_bins ───
# (sourced via organ-manifest-lib.sh inside fleet-doctor-strict.sh above)
if [[ "$(organ_workspace_bin_crate_dir chump-fleet-server)" == "crates/chump-fleet-server/src" ]]; then
    pass "RESILIENT-1905: organ_workspace_bin_crate_dir maps chump-fleet-server -> its crate"
else
    fail "organ_workspace_bin_crate_dir chump-fleet-server returned '$(organ_workspace_bin_crate_dir chump-fleet-server)'"
fi
if [[ -z "$(organ_workspace_bin_crate_dir gh)" ]]; then
    pass "RESILIENT-1905: organ_workspace_bin_crate_dir is empty for a non-workspace bin (gh)"
else
    fail "expected empty crate dir for gh"
fi
REQUIRED_BINS="$(organ_manifest_required_bins "$MANIFEST")"
if [[ "$REQUIRED_BINS" == "chump-integrator" ]]; then
    pass "RESILIENT-1905: organ_manifest_required_bins extracts bin:chump-integrator from the fixture manifest"
else
    fail "expected 'chump-integrator', got '$REQUIRED_BINS'"
fi

# ── Part 3: node-refresh-chump.sh's _refresh_other_organ_binaries ──────────
# Source just the function definitions (set -u safe) by extracting them into
# a subshell test harness rather than running the whole refresh script (which
# does network/gh/git-mirror work unrelated to this unit).
REFRESH_FIXTURE="$TMPDIR_BASE/refresh"
mkdir -p "$REFRESH_FIXTURE/crates/chump-integrator/src" "$REFRESH_FIXTURE/target/release" "$REFRESH_FIXTURE/bin" "$REFRESH_FIXTURE/scripts/ops"
cp "$MANIFEST" "$REFRESH_FIXTURE/scripts/ops/organ-manifest.txt"
echo 'fn main() {}' > "$REFRESH_FIXTURE/crates/chump-integrator/src/main.rs"
touch -d '2 hours ago' "$REFRESH_FIXTURE/bin/chump-integrator"
chmod +x "$REFRESH_FIXTURE/bin/chump-integrator"
touch "$REFRESH_FIXTURE/crates/chump-integrator/src/main.rs"

# Fake cargo: "build --release --bin X" just drops an executable stub into
# target/release/X, standing in for a real compile (no cargo in CI sandbox
# needed for this unit test).
FAKE_CARGO_DIR="$TMPDIR_BASE/fakebin"
mkdir -p "$FAKE_CARGO_DIR"
cat > "$FAKE_CARGO_DIR/cargo" <<'CARGOEOF'
#!/usr/bin/env bash
set -uo pipefail
bin=""
prev=""
for a in "$@"; do
    if [[ "$prev" == "--bin" ]]; then bin="$a"; fi
    prev="$a"
done
mkdir -p "$CARGO_TARGET_DIR/release"
printf '#!/bin/sh\n' > "$CARGO_TARGET_DIR/release/$bin"
chmod +x "$CARGO_TARGET_DIR/release/$bin"
exit 0
CARGOEOF
chmod +x "$FAKE_CARGO_DIR/cargo"

LOG="$TMPDIR_BASE/refresh.log"
: > "$LOG"
AMB2="$TMPDIR_BASE/refresh-ambient.jsonl"

( set -uo pipefail
  REPO_ROOT="$REFRESH_FIXTURE"
  NODE_AMBIENT="$AMB2"
  LOG="$LOG"
  # Fake, empty HOME so the cargo-resolution order's first candidate
  # ($HOME/.cargo/bin/cargo) never shadows the fake cargo stub on PATH.
  HOME="$TMPDIR_BASE/fake_home"
  mkdir -p "$HOME"
  # shellcheck disable=SC1090
  source "$REAL_REPO/scripts/ops/lib/organ-manifest-lib.sh"
  log() { printf '[%s] %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*" >> "$LOG"; }
  emit() {
      local kind="$1" extra="${2:-}" ts line
      ts="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
      if [[ -n "$extra" ]]; then line="{\"ts\":\"$ts\",\"kind\":\"$kind\",$extra}"
      else line="{\"ts\":\"$ts\",\"kind\":\"$kind\"}"; fi
      printf '%s\n' "$line" >> "$NODE_AMBIENT"
  }
  # Extract _allow_rust_builds, _skip_cold_build_if_disabled, and
  # _refresh_other_organ_binaries from the real script so this test exercises
  # the SAME code the real organ runs, not a reimplementation.
  # shellcheck disable=SC1090
  eval "$(sed -n '/^_allow_rust_builds() {/,/^}$/p' "$REAL_REPO/scripts/ops/node-refresh-chump.sh")"
  eval "$(sed -n '/^_skip_cold_build_if_disabled() {/,/^}$/p' "$REAL_REPO/scripts/ops/node-refresh-chump.sh")"
  eval "$(sed -n '/^_refresh_other_organ_binaries() {/,/^}$/p' "$REAL_REPO/scripts/ops/node-refresh-chump.sh")"
  PATH="$FAKE_CARGO_DIR:$REFRESH_FIXTURE/bin:$PATH" _refresh_other_organ_binaries
)

if [[ -x "$REFRESH_FIXTURE/bin/chump-integrator" ]] \
   && grep -q '"kind":"other_organ_binary_refreshed"' "$AMB2" 2>/dev/null \
   && grep -q '"bin":"chump-integrator"' "$AMB2" 2>/dev/null; then
    pass "RESILIENT-1905: _refresh_other_organ_binaries rebuilds+installs a stale organ binary, emits other_organ_binary_refreshed"
else
    fail "expected chump-integrator rebuilt + kind=other_organ_binary_refreshed; ambient=$(cat "$AMB2" 2>/dev/null)"
fi

echo "=== all RESILIENT-1905 organ-binary-skew tests passed ==="
