#!/usr/bin/env bash
# test-install-almanac-sha-skip.sh — INFRA-3635
#
# Pins install-almanac.sh binary_is_current / do_install SHA-skip and the
# legacy /usr/local/bin probe in --check:
#   1. installed SHA == checkout HEAD, clean tree -> no build, exit 0,
#      almanac_install_skipped emitted
#   2. SHA mismatch -> build runs
#   3. SHA matches but tree dirty -> build runs
#   4. --dry-run never takes the skip path
#   5. default install dir is ~/.cargo/bin (build output lands there)
#   6-8. legacy dir probe (ALMANAC_LEGACY_INSTALL_DIR): --check/--wire-only fall
#      back only when ALMANAC_INSTALL_DIR is unset; almanac-mcp required
set -uo pipefail
cd "$(git rev-parse --show-toplevel)"
SCRIPT="$PWD/scripts/setup/install-almanac.sh"
TMP="$(mktemp -d -t install-almanac-skip.XXXXXX)"
trap 'rm -rf "$TMP"' EXIT
FAIL=0
ok(){ echo "PASS: $*"; }
bad(){ echo "FAIL: $*"; FAIL=1; }

REPO="$TMP/almanac"
git init --quiet "$REPO"
git -C "$REPO" config user.email t@example.com
git -C "$REPO" config user.name T
echo x > "$REPO/README.md"; echo target/ > "$REPO/.gitignore"
git -C "$REPO" add -A && git -C "$REPO" commit --quiet -m init
SHA="$(git -C "$REPO" rev-parse --short=7 HEAD)"

mkdir -p "$REPO/target/release"
mk_fake() {  # mk_fake <path> <version-sha>
  cat > "$1" <<FEOF
#!/bin/sh
case "\$1" in
  --version) echo "almanac 0.1.0 ($2)";;
  repos) echo "[$TMP/chump]";;
  hook) [ "\$2" = status ] && printf 'post-commit present\npost-merge present\n';;
esac
exit 0
FEOF
  chmod +x "$1"
}
mk_fake "$REPO/target/release/almanac" "$SHA"
mk_fake "$REPO/target/release/almanac-mcp" "$SHA"

mkdir -p "$TMP/chump/.chump-locks"
BUILD_LOG="$TMP/build.log"

run_install() {  # run_install <install-dir> [extra args]; HOME isolated
  local dir="$1"; shift
  : > "$BUILD_LOG"
  local extra=(); [ -n "$dir" ] && extra=(ALMANAC_INSTALL_DIR="$dir")
  env "${extra[@]}" HOME="$TMP/home" CHUMP_REPO_ROOT="$TMP/chump" CHUMP_ALMANAC_REPO="$REPO" \
    CHUMP_ENV_FILE="$TMP/env" CHUMP_MCP_CONFIG="$TMP/mcp.json" \
    CHUMP_ALMANAC_RC_FILES="$TMP/rc" \
    ALMANAC_BUILD_CMD="echo built >> '$BUILD_LOG'" \
    bash "$SCRIPT" "$@" >"$TMP/out.log" 2>&1
}
mkdir -p "$TMP/home"
AMB="$TMP/chump/.chump-locks/ambient.jsonl"

INST="$TMP/inst"; mkdir -p "$INST"
mk_fake "$INST/almanac" "$SHA"; mk_fake "$INST/almanac-mcp" "$SHA"

# 1. current + clean -> skip
: > "$AMB"
run_install "$INST"; rc=$?
[ "$rc" = 0 ] && ok "skip exits 0" || { bad "skip exit=$rc"; cat "$TMP/out.log"; }
[ ! -s "$BUILD_LOG" ] && ok "no build when SHA current" || bad "built despite current SHA"
grep -q '"kind":"almanac_install_skipped"' "$AMB" && ok "skipped event emitted" || bad "no skipped event"

# 2. mismatch -> build
mk_fake "$INST/almanac" "deadbee"
run_install "$INST"
[ -s "$BUILD_LOG" ] && ok "SHA mismatch builds" || bad "mismatch did not build"
mk_fake "$INST/almanac" "$SHA"

# 3. dirty tree -> build
echo dirty >> "$REPO/README.md"
run_install "$INST"
[ -s "$BUILD_LOG" ] && ok "dirty tree builds" || bad "dirty tree skipped build"
git -C "$REPO" checkout --quiet README.md

# 4. dry-run never skips
: > "$AMB"
run_install "$INST" --dry-run
! grep -q almanac_install_skipped "$AMB" && ok "dry-run does not take skip path" || bad "dry-run skipped"

# 5. default dir is ~/.cargo/bin
mkdir -p "$TMP/home/.cargo/bin"
run_install ""
[ -x "$TMP/home/.cargo/bin/almanac" ] && ok "default install dir is ~/.cargo/bin" || bad "default dir not ~/.cargo/bin"

# 6. legacy probe: ALMANAC_INSTALL_DIR unset, binaries only in legacy dir -> --check passes
LEG="$TMP/legacy"; mkdir -p "$LEG" "$TMP/home2"
mk_fake "$LEG/almanac" "$SHA"; mk_fake "$LEG/almanac-mcp" "$SHA"
run_check() {  # run_check <explicit-dir-or-empty> [args]
  local dir="$1"; shift
  local extra=(); [ -n "$dir" ] && extra=(ALMANAC_INSTALL_DIR="$dir")
  env "${extra[@]}" HOME="$TMP/home2" ALMANAC_LEGACY_INSTALL_DIR="$LEG" \
    CHUMP_REPO_ROOT="$TMP/chump" CHUMP_ALMANAC_REPO="$REPO" \
    CHUMP_ENV_FILE="$TMP/env" CHUMP_MCP_CONFIG="$TMP/mcp.json" \
    CHUMP_ALMANAC_RC_FILES="$TMP/rc" \
    bash "$SCRIPT" "$@" >"$TMP/check.log" 2>&1
}
# wire first so --check has config to verify
run_check "" --wire-only; wrc=$?
[ "$wrc" = 0 ] && ok "--wire-only picks up legacy binaries" || { bad "--wire-only legacy rc=$wrc"; cat "$TMP/check.log"; }
run_check "" --check; rc=$?
[ "$rc" = 0 ] && ok "--check passes via legacy dir when INSTALL_DIR unset" || { bad "--check legacy fallback rc=$rc"; cat "$TMP/check.log"; }

# 7. explicit empty dir must NOT fall back to legacy
EMPTY="$TMP/empty"; mkdir -p "$EMPTY"
run_check "$EMPTY" --check; rc=$?
[ "$rc" != 0 ] && ok "--check fails for explicit empty dir (no legacy fallback)" || bad "explicit dir fell back to legacy"

# 8. almanac present without almanac-mcp -> --check fails
HALF="$TMP/half"; mkdir -p "$HALF"; mk_fake "$HALF/almanac" "$SHA"
run_check "$HALF" --check; rc=$?
[ "$rc" != 0 ] && ok "--check fails when almanac-mcp missing" || bad "--check passed without almanac-mcp"

exit $FAIL
