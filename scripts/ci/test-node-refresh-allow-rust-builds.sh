#!/usr/bin/env bash
# Slice 4: node-refresh-chump.sh must honor CHUMP_ALLOW_RUST_BUILDS=0 (env or node.env)
# so constrained data/almanac hosts (e.g. 7.1 GiB closetjunky) never spawn local cargo builds.
set -uo pipefail
REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd -P)"
SRC="$REPO_ROOT/scripts/ops/node-refresh-chump.sh"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
ok()   { printf 'PASS %s\n' "$*"; }
fail() { printf 'FAIL %s\n' "$*"; exit 1; }

bash -n "$SRC" || fail "syntax error in node-refresh-chump.sh"

FN="$TMP/fns.sh"
{
  sed -n '/^_allow_rust_builds() {/,/^}/p' "$SRC"
  sed -n '/^_skip_cold_build_if_disabled() {/,/^}/p' "$SRC"
  sed -n '/^_refresh_other_organ_binaries() {/,/^}/p' "$SRC"
} > "$FN"
grep -q '^_allow_rust_builds()' "$FN" || fail "could not extract _allow_rust_builds"
grep -q '^_skip_cold_build_if_disabled()' "$FN" || fail "could not extract _skip_cold_build_if_disabled"
grep -q '^_refresh_other_organ_binaries()' "$FN" || fail "could not extract _refresh_other_organ_binaries"

# Isolate HOME so $HOME/.cargo/bin/cargo never bypasses our stub cargo
mkdir -p "$TMP/home/.cargo/bin" "$TMP/bin" "$TMP/state" "$TMP/empty_state" "$TMP/repo/crates/fake"
cat > "$TMP/bin/cargo" <<EOF
#!/usr/bin/env bash
touch "$TMP/cargo_was_called"
exit 0
EOF
chmod +x "$TMP/bin/cargo"
cp "$TMP/bin/cargo" "$TMP/home/.cargo/bin/cargo"
printf 'fn main() {}\n' > "$TMP/repo/crates/fake/main.rs"
touch -t 202601010000 "$TMP/bin/fakebin"
chmod +x "$TMP/bin/fakebin"
touch -t 202612010000 "$TMP/repo/crates/fake/main.rs"
printf 'enabled fake.service role=data requires=bin:fakebin\n' > "$TMP/manifest.txt"

# Case 1: env CHUMP_ALLOW_RUST_BUILDS=0 -> _allow_rust_builds returns 1 and cargo is NOT invoked
(
  export HOME="$TMP/home"
  export CHUMP_ALLOW_RUST_BUILDS=0
  export CHUMP_STATE_DIR="$TMP/state"
  export CHUMP_ORGAN_MANIFEST="$TMP/manifest.txt"
  export PATH="$TMP/bin:$PATH"
  REPO_ROOT="$TMP/repo"
  LOG="$TMP/test.log"
  log() { printf '%s\n' "$*" >> "$LOG"; }
  emit() { :; }
  organ_manifest_required_bins() { printf 'fakebin\n'; }
  organ_workspace_bin_crate_dir() { printf 'crates/fake\n'; }
  source "$FN"
  if _allow_rust_builds; then exit 10; fi
  _refresh_other_organ_binaries
) || fail "case 1 failed"
[[ ! -f "$TMP/cargo_was_called" ]] || fail "case 1 invoked cargo despite CHUMP_ALLOW_RUST_BUILDS=0"
grep -q 'CHUMP_ALLOW_RUST_BUILDS=0' "$TMP/test.log" || fail "case 1 did not log skip reason"
ok "env CHUMP_ALLOW_RUST_BUILDS=0 blocks _refresh_other_organ_binaries without invoking cargo"

# Case 2: node.env CHUMP_ALLOW_RUST_BUILDS=0 -> _allow_rust_builds returns 1
printf 'CHUMP_ALLOW_RUST_BUILDS=0\n' > "$TMP/state/node.env"
(
  export HOME="$TMP/home"
  unset CHUMP_ALLOW_RUST_BUILDS
  export CHUMP_STATE_DIR="$TMP/state"
  export CHUMP_ORGAN_MANIFEST="$TMP/manifest.txt"
  export PATH="$TMP/bin:$PATH"
  REPO_ROOT="$TMP/repo"
  LOG="$TMP/test2.log"
  log() { printf '%s\n' "$*" >> "$LOG"; }
  emit() { :; }
  organ_manifest_required_bins() { printf 'fakebin\n'; }
  organ_workspace_bin_crate_dir() { printf 'crates/fake\n'; }
  source "$FN"
  if _allow_rust_builds; then exit 11; fi
  _refresh_other_organ_binaries
) || fail "case 2 failed"
[[ ! -f "$TMP/cargo_was_called" ]] || fail "case 2 invoked cargo despite node.env CHUMP_ALLOW_RUST_BUILDS=0"
ok "node.env CHUMP_ALLOW_RUST_BUILDS=0 blocks _refresh_other_organ_binaries"

# Case 3a: unset env AND missing node.env (default) -> MUST allow builds (catches == "1" mutant)
(
  export HOME="$TMP/home"
  unset CHUMP_ALLOW_RUST_BUILDS
  export CHUMP_STATE_DIR="$TMP/empty_state"
  source "$FN"
  _allow_rust_builds
) || fail "case 3a failed: unset default must allow builds"
ok "unset env + missing node.env defaults to allowing builds"

# Case 3b: explicit CHUMP_ALLOW_RUST_BUILDS=1 in node.env -> allows builds
printf 'CHUMP_ALLOW_RUST_BUILDS=1\n' > "$TMP/state/node.env"
(
  export HOME="$TMP/home"
  unset CHUMP_ALLOW_RUST_BUILDS
  export CHUMP_STATE_DIR="$TMP/state"
  source "$FN"
  _allow_rust_builds
) || fail "case 3b should allow builds when CHUMP_ALLOW_RUST_BUILDS=1"
ok "CHUMP_ALLOW_RUST_BUILDS=1 allows builds"

# Case 4: behavioral test of _skip_cold_build_if_disabled (must exit 0, emit event, reconcile, and NEVER fall through)
rm -f "$TMP/fell_through" "$TMP/reconciled" "$TMP/emitted"
(
  export HOME="$TMP/home"
  export CHUMP_ALLOW_RUST_BUILDS=0
  export CHUMP_STATE_DIR="$TMP/empty_state"
  MAIN_SHA="deadbeef"
  log() { :; }
  emit() { printf '%s %s\n' "$1" "${2:-}" > "$TMP/emitted"; }
  _reconcile_role_organs() { touch "$TMP/reconciled"; }
  source "$FN"
  _skip_cold_build_if_disabled
  touch "$TMP/fell_through"
)
rc_cold=$?
[[ "$rc_cold" -eq 0 ]] || fail "case 4 expected exit 0 from _skip_cold_build_if_disabled, got $rc_cold"
[[ ! -f "$TMP/fell_through" ]] || fail "case 4 fell through past _skip_cold_build_if_disabled"
[[ -f "$TMP/reconciled" ]] || fail "case 4 did not run _reconcile_role_organs before exit 0"
grep -q 'rust_builds_disabled' "$TMP/emitted" || fail "case 4 did not emit rust_builds_disabled"
ok "_skip_cold_build_if_disabled exits 0 cleanly without falling through to cargo"

# Case 5: cold-build call-site invokes _skip_cold_build_if_disabled BEFORE node-refresh-cold-build halt-class & cargo build
awk '/^_skip_cold_build_if_disabled$/,/^# --- resolve cargo/' "$SRC" | grep -q 'node-refresh-cold-build' \
  || fail "case 5: _skip_cold_build_if_disabled must appear before node-refresh-cold-build and cargo resolution"
ok "cold-build call-site runs _skip_cold_build_if_disabled before halt-class and cargo resolution"
