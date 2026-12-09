#!/usr/bin/env bash
# test-resilient-1905-organ-binary-refresh.sh — RESILIENT-1905
#
# node-refresh must build+install every organ binary a
# scripts/ops/organ-manifest.txt `requires=bin:*` token names (not just
# `chump` itself), and fleet-doctor must flag per-organ binary skew when one
# of those binaries falls behind its own crate. Both are driven by the same
# shared parser (scripts/ops/lib/organ-manifest-lib.sh) — this test exercises
# the REAL functions (organ_manifest_required_bins,
# organ_manifest_workspace_bin_crate_dir, and fleet-doctor-strict.sh's
# check_organ_binary_skew) against a synthetic fixture git repo + manifest,
# so it catches a regression in any of the three without a cargo build.
#
# AC1: a workspace binary named by `requires=bin:*` is identified and its
#      staleness computed from ITS OWN crate's newest touching commit.
# AC3: fleet doctor RED on a backdated organ binary (this test).
set -uo pipefail

PASS=0; FAIL=0
ok()   { echo "  PASS: $1"; PASS=$((PASS+1)); }
fail() { echo "  FAIL: $1"; FAIL=$((FAIL+1)); }

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
LIB="$REPO_ROOT/scripts/ops/lib/organ-manifest-lib.sh"
DOCTOR="$REPO_ROOT/scripts/coord/fleet-doctor-strict.sh"

echo "=== RESILIENT-1905 organ binary refresh + skew detection ==="

[[ -f "$LIB" ]] || { fail "missing $LIB"; echo "=== Results: 0 passed, 1 failed ==="; exit 1; }
[[ -f "$DOCTOR" ]] || { fail "missing $DOCTOR"; echo "=== Results: 0 passed, 1 failed ==="; exit 1; }

FIX="$(mktemp -d)"
trap 'rm -rf "$FIX"' EXIT

# --- build a synthetic fixture repo: one fake workspace crate, one git history ---
FIXREPO="$FIX/repo"
mkdir -p "$FIXREPO/crates/fake-organ/src"
(
    cd "$FIXREPO" || exit 1
    git init -q
    git config user.email test@example.com
    git config user.name test
    cat > Cargo.toml <<'TOML'
[workspace]
members = ["crates/fake-organ"]
resolver = "2"
TOML
    cat > crates/fake-organ/Cargo.toml <<'TOML'
[package]
name = "fake-organ"
version = "0.1.0"
edition = "2021"

[[bin]]
name = "fake-organ-bin"
path = "src/main.rs"
TOML
    printf 'fn main() {}\n' > crates/fake-organ/src/main.rs
    mkdir -p scripts/ops
    cat > scripts/ops/organ-manifest.txt <<'MANIFEST'
enabled     chump-fake-organ.timer  role=brain requires=bin:fake-organ-bin,bin:git home=any
MANIFEST
    mkdir -p scripts/ops/lib
    cp "$LIB" scripts/ops/lib/organ-manifest-lib.sh
    git add -A
    git commit -q -m "initial fake-organ crate"
)

echo "--- extracted-function checks (organ-manifest-lib.sh) ---"
# shellcheck disable=SC1090
source "$LIB"

req_bins="$(organ_manifest_required_bins "$FIXREPO/scripts/ops/organ-manifest.txt")"
if printf '%s\n' "$req_bins" | grep -qx 'fake-organ-bin'; then
    ok "organ_manifest_required_bins surfaces fake-organ-bin"
else
    fail "organ_manifest_required_bins did not surface fake-organ-bin (got: $req_bins)"
fi
if printf '%s\n' "$req_bins" | grep -qx 'git'; then
    ok "organ_manifest_required_bins also surfaces the system tool token (git)"
else
    fail "organ_manifest_required_bins dropped the git token"
fi

crate_dir="$(organ_manifest_workspace_bin_crate_dir "$FIXREPO" fake-organ-bin)"
if [[ "$crate_dir" == "$FIXREPO/crates/fake-organ" ]]; then
    ok "organ_manifest_workspace_bin_crate_dir resolves fake-organ-bin -> crates/fake-organ"
else
    fail "organ_manifest_workspace_bin_crate_dir resolved '$crate_dir', expected $FIXREPO/crates/fake-organ"
fi

if organ_manifest_workspace_bin_crate_dir "$FIXREPO" git >/dev/null 2>&1; then
    fail "organ_manifest_workspace_bin_crate_dir should NOT resolve a system tool (git) to a crate dir"
else
    ok "organ_manifest_workspace_bin_crate_dir correctly refuses a non-workspace bin (git)"
fi

echo "--- fleet-doctor check_organ_binary_skew (extracted, real source) ---"
CHECK_FUNCS="$FIX/doctor-funcs.sh"
awk '/^check_organ_binary_skew\(\)/,/^}/ { print }' "$DOCTOR" > "$CHECK_FUNCS"
grep -q '^check_organ_binary_skew()' "$CHECK_FUNCS" && ok "extracted check_organ_binary_skew" \
    || fail "could not extract check_organ_binary_skew from $DOCTOR"

RESULT_STATUS=""; RESULT_DETAIL=""
register_check() {
    # register_check <name> <pass|fail|skip> <detail> <remedy>
    RESULT_STATUS="$2"; RESULT_DETAIL="$3"
}
REPO_ROOT="$FIXREPO"
CHUMP_ORGAN_MANIFEST="$FIXREPO/scripts/ops/organ-manifest.txt"
# shellcheck disable=SC1090
source "$CHECK_FUNCS"

BINDIR="$FIX/bin"
mkdir -p "$BINDIR"
cat > "$BINDIR/fake-organ-bin" <<'EOF2'
#!/usr/bin/env bash
true
EOF2
chmod +x "$BINDIR/fake-organ-bin"
cat > "$BINDIR/git" <<EOF2
#!/usr/bin/env bash
exec $(command -v git) "\$@"
EOF2
chmod +x "$BINDIR/git"
export PATH="$BINDIR:$PATH"

# 1. binary built AFTER the crate's last commit -> PASS (fresh)
touch "$BINDIR/fake-organ-bin"
check_organ_binary_skew
if [[ "$RESULT_STATUS" == "pass" ]]; then
    ok "freshly built organ binary -> fleet-doctor PASS"
else
    fail "expected PASS for a fresh binary, got status=$RESULT_STATUS detail=$RESULT_DETAIL"
fi

# 2. crate changes (new commit) WITHOUT rebuilding the binary -> FAIL (skew)
sleep 1
(
    cd "$FIXREPO" || exit 1
    printf 'fn main() { println!("changed"); }\n' > crates/fake-organ/src/main.rs
    git add -A
    git commit -q -m "fake-organ crate changed, binary not rebuilt"
)
check_organ_binary_skew
if [[ "$RESULT_STATUS" == "fail" ]]; then
    ok "backdated organ binary (crate changed, binary stale) -> fleet-doctor RED"
else
    fail "expected FAIL for a backdated organ binary, got status=$RESULT_STATUS detail=$RESULT_DETAIL"
fi

# 3. "rebuild" (node-refresh's job) -> PASS again
touch "$BINDIR/fake-organ-bin"
check_organ_binary_skew
if [[ "$RESULT_STATUS" == "pass" ]]; then
    ok "rebuilding the organ binary clears the skew -> fleet-doctor PASS"
else
    fail "expected PASS after rebuild, got status=$RESULT_STATUS detail=$RESULT_DETAIL"
fi

echo
echo "=== Results: $PASS passed, $FAIL failed ==="
[[ "$FAIL" -eq 0 ]]
