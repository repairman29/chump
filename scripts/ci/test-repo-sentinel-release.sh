#!/usr/bin/env bash
# scripts/ci/test-repo-sentinel-release.sh — m-9dad84a3.
#
# tools/repo-sentinel is its own cargo workspace, so no workspace-wide cargo step
# covers it. This exports the standalone copy and proves the copy, not the source
# tree: license, no private strings, builds and passes its tests outside this repo,
# packages, and finds nothing in itself.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SRC="$ROOT/tools/repo-sentinel"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_PREFIX
export CARGO_TARGET_DIR="${REPO_SENTINEL_TARGET_DIR:-$TMP/target}"
fail() { echo "FAIL: $*" >&2; exit 1; }

echo "[1] the MIT grant exists only in the export"
grep -q '^license = "AGPL-3.0-only"$' "$SRC/Cargo.toml" || fail "in-repo license changed"
grep -q '^publish = false$' "$SRC/Cargo.toml" || fail "in-repo crate became publishable"
[[ ! -e "$SRC/LICENSE" ]] || fail "in-repo LICENSE would grant rights on merge"
X="$TMP/repo-sentinel"
bash "$SRC/release/export.sh" "$X"
grep -q '^license = "MIT"$' "$X/Cargo.toml" || fail "export is not MIT"
head -1 "$X/LICENSE" | grep -qx 'MIT License' || fail "export has no MIT text"
! bash "$SRC/release/export.sh" "$X" 2>/dev/null || fail "export overwrote a directory"

echo "[2] nothing private in the export"
private='AGPL|chump|fleet|almanac|tailscale|/home/|/Users/|100\.[0-9]+\.[0-9]+\.[0-9]+|192\.168\.|10\.1\.10\.|@gmail'
! grep -rniE "$private" "$X" || fail "private or in-repo string in the export"

# The shippers refuse any added line that looks like a token, even a fake one.
token='sk-(ant-)?[A-Za-z0-9_-]{16,}|gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,}|sb_secret_[A-Za-z0-9_-]{16,}'
! grep -rnE "$token" "$X" "$SRC/RELEASE_CALL.md" || fail "token-shaped text: build test tokens at run time"

echo "[3] the export builds, passes, packages and scans clean on its own"
cd "$X"
cargo fmt -- --check
cargo clippy --quiet --locked --all-targets -- -D warnings
cargo test --quiet --locked
git init -q . && git add .
cargo package --quiet --locked --allow-dirty --no-verify
"$CARGO_TARGET_DIR/debug/repo-sentinel" scan --fail-on low
if command -v gitleaks >/dev/null; then gitleaks dir . --no-banner --redact; fi
echo "PASS: repo-sentinel release candidate"
