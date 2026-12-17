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
  sed -n '/^_refresh_other_organ_binaries() {/,/^}/p' "$SRC"
} > "$FN"
grep -q '^_allow_rust_builds()' "$FN" || fail "could not extract _allow_rust_builds"
grep -q '^_refresh_other_organ_binaries()' "$FN" || fail "could not extract _refresh_other_organ_binaries"

# Stub cargo that writes a marker if ever invoked
mkdir -p "$TMP/bin" "$TMP/state" "$TMP/repo/crates/fake"
cat > "$TMP/bin/cargo" <<EOF
#!/usr/bin/env bash
touch "$TMP/cargo_was_called"
exit 0
EOF
chmod +x "$TMP/bin/cargo"
printf 'fn main() {}\n' > "$TMP/repo/crates/fake/main.rs"
touch -t 202601010000 "$TMP/bin/fakebin"
chmod +x "$TMP/bin/fakebin"
touch -t 202612010000 "$TMP/repo/crates/fake/main.rs"
printf 'enabled fake.service role=data requires=bin:fakebin\n' > "$TMP/manifest.txt"

# Case 1: env CHUMP_ALLOW_RUST_BUILDS=0 -> _allow_rust_builds returns 1 and cargo is NOT invoked
(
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

# Case 3: default (unset / 1) -> _allow_rust_builds returns 0 (allows builds)
printf 'CHUMP_ALLOW_RUST_BUILDS=1\n' > "$TMP/state/node.env"
(
  unset CHUMP_ALLOW_RUST_BUILDS
  export CHUMP_STATE_DIR="$TMP/state"
  source "$FN"
  _allow_rust_builds
) || fail "case 3 should allow builds when CHUMP_ALLOW_RUST_BUILDS=1"
ok "CHUMP_ALLOW_RUST_BUILDS=1 allows builds"

# Case 4: cold-build section also gates on ! _allow_rust_builds before cargo build
awk '/node-refresh-cold-build/,/cargo build --release --bin chump/' "$SRC" | grep -q 'if ! _allow_rust_builds; then' \
  || fail "cold-build path missing _allow_rust_builds guard"
ok "cold-build path guarded by _allow_rust_builds"
