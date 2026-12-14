#!/usr/bin/env bash
# test-fleet-clone-index.sh — RESILIENT-1351
#
# Hermetic pinning test for scripts/ops/fleet-clone-index.sh (fake gh/almanac,
# zero network, throwaway HOME). Covers:
#   1. script present + executable
#   2. --dry-run enumerates org, emits almanac_fleet_clone_started, makes zero clones
#   3. full run skips already-registered repos, clones+indexes+untethers the rest,
#      drops worktrees, runs refresh, and emits accurate counts
#   4. disk-floor escalation stops before cloning and exits 0 with partial index
#   5. ALMANAC_EXCLUDE_FILE denylist:
#      - excludes by mixed-case exact name, inline `# comment`, slug, and `org/repo`
#      - NEVER calls fake `gh repo clone` or `almanac index` for excluded repos (kills M1, M2, M3)
#      - NEVER substring-excludes non-matching repos like `widget-beta` when `beta` is listed (kills M5)
#      - reports exclusions in `excluded` separately from `already_registered`
#   6. already-registered excluded repo guard (kills M4):
#      - detects excluded repo even when already present in `almanac repos`
#      - increments `excluded` and `excluded_registered` (NOT `already_registered`)
#      - logs WARN and skips trailing `almanac refresh` so refresh cannot re-clone it

set -uo pipefail

PASS=0; FAIL=0
ok()   { echo "  PASS: $1"; PASS=$((PASS+1)); }
bad()  { echo "  FAIL: $1"; FAIL=$((FAIL+1)); }

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
SWEEP="$REPO_ROOT/scripts/ops/fleet-clone-index.sh"

echo "=== RESILIENT-1351 fleet-clone-index sweep & denylist tests ==="

# ── Test 1: script present + executable ───────────────────────────────────────
if [[ -x "$SWEEP" ]]; then ok "sweep script present + executable"
else bad "sweep script missing/non-executable at $SWEEP"; echo "FAIL"; exit 1; fi

# ── Build the hermetic fixture ────────────────────────────────────────────────
WORK="$(mktemp -d -t fleet-clone-index.XXXXXX)"
cleanup(){ rm -rf "$WORK"; }
trap cleanup EXIT

FAKEBIN="$WORK/bin"; mkdir -p "$FAKEBIN"
CACHE="$WORK/repos-cache"
CHUMP_ROOT="$WORK/chump-root"; mkdir -p "$CHUMP_ROOT/.chump-locks"
AMBIENT="$CHUMP_ROOT/.chump-locks/ambient.jsonl"
CALLS="$WORK/calls.log"
REPOS_LIST="$WORK/org-repos.txt"

printf '%s\n' almanac widget-alpha widget-beta > "$REPOS_LIST"

cat > "$FAKEBIN/gh" <<'GH'
#!/usr/bin/env bash
case "$1 $2" in
  "auth status") exit 0 ;;
  "repo list")
    cat "${FAKE_REPOS_LIST:?}" ;;
  "repo clone")
    printf 'gh_clone %s\n' "$3" >> "${FAKE_CALLS:?}"
    dir="$4"
    mkdir -p "$dir/.git" "$dir/src"
    echo "fn main() {}" > "$dir/src/main.rs"
    exit 0 ;;
  *) exit 0 ;;
esac
GH
chmod +x "$FAKEBIN/gh"

cat > "$FAKEBIN/almanac" <<'ALM'
#!/usr/bin/env bash
case "$1" in
  repos)
    echo "1 repo(s):"
    echo "almanac              deadbeef  worktree  [/somewhere/almanac]" ;;
  index)
    printf 'almanac_index %s\n' "$2" >> "${FAKE_CALLS:?}"
    exit 0 ;;
  untether)
    printf 'almanac_untether %s\n' "$2" >> "${FAKE_CALLS:?}"
    [ -n "${ALMANAC_REPO_CACHE:-}" ] && rm -rf "${ALMANAC_REPO_CACHE:?}/$2"
    exit 0 ;;
  refresh)
    printf 'almanac_refresh\n' >> "${FAKE_CALLS:?}"
    exit 0 ;;
  *) exit 0 ;;
esac
ALM
chmod +x "$FAKEBIN/almanac"

run_sweep() {
  PATH="$FAKEBIN:$PATH" \
  FAKE_CALLS="$CALLS" \
  FAKE_REPOS_LIST="$REPOS_LIST" \
  ALMANAC_BIN="$FAKEBIN/almanac" \
  CHUMP_FLEET_ORG="repairman29" \
  ALMANAC_REPO_CACHE="$CACHE" \
  ALMANAC_HOME="$WORK/almanac-home" \
  CHUMP_REPO_ROOT="$CHUMP_ROOT" \
  ALMANAC_CLONE_MARKER="$WORK/marker.last" \
  ALMANAC_CLONE_LOG="$WORK/sweep.log" \
  "${BASH:-bash}" "$SWEEP" "$@"
}

# ── Test 2: --dry-run enumerates, emits started, clones nothing ───────────────
: > "$AMBIENT"; : > "$CALLS"; rm -rf "$CACHE"
if run_sweep --dry-run >/dev/null 2>&1; then ok "dry-run exits 0"
else bad "dry-run exited non-zero"; fi
if grep -q '"kind":"almanac_fleet_clone_started"' "$AMBIENT"; then ok "dry-run emitted almanac_fleet_clone_started"
else bad "dry-run did not emit almanac_fleet_clone_started"; fi
if [[ ! -s "$CALLS" ]]; then ok "dry-run made zero clones"
else bad "dry-run invoked fake tools: $(cat "$CALLS")"; fi

# ── Test 3: full run — skip registered, clone+index+untether, run refresh ─────
: > "$AMBIENT"; : > "$CALLS"; rm -rf "$CACHE"
if run_sweep >/dev/null 2>&1; then ok "full run exits 0"
else bad "full run exited non-zero"; fi
comp="$(grep '"kind":"almanac_fleet_clone_completed"' "$AMBIENT" | tail -1)"
if grep -q '"newly_indexed":2' <<<"$comp" && grep -q '"already_registered":1' <<<"$comp" && grep -q '"excluded":0' <<<"$comp"; then
  ok "full run indexed 2 new repos, skipped 1 registered, excluded 0"
else bad "unexpected completion counts: $comp"; fi
if grep -q '^almanac_refresh$' "$CALLS"; then ok "normal run executed trailing almanac refresh"
else bad "normal run did not call almanac refresh"; fi
if [[ -z "$(ls -A "$CACHE" 2>/dev/null)" ]]; then ok "worktrees dropped after index"
else bad "cache still holds clones: $(ls -A "$CACHE" 2>/dev/null)"; fi

# ── Test 4: DISK-FLOOR ESCALATION ─────────────────────────────────────────────
: > "$AMBIENT"; : > "$CALLS"; rm -rf "$CACHE"
if ALMANAC_DISK_FLOOR_GB=99999999 run_sweep --no-refresh >/dev/null 2>&1; then ok "disk-floor exits 0 (partial)"
else bad "disk-floor exited non-zero"; fi
esc="$(grep '"kind":"almanac_fleet_clone_disk_floor"' "$AMBIENT" | tail -1)"
if grep -q '"newly_indexed":0' <<<"$esc" && grep -q '"stopped_before":' <<<"$esc"; then
  ok "disk-floor escalation carries exact numbers"
else bad "disk-floor event missing numbers: $esc"; fi

# ── Test 5: ALMANAC_EXCLUDE_FILE kills M1, M2, M3, M5 & separates EXCL count ──
printf '%s\n' \
  almanac \
  widget-alpha \
  widget-beta \
  Mixed.Name.Repo \
  OrgQualifiedRepo \
  SlugMatch.Repo \
  > "$REPOS_LIST"

EXCL_FILE="$WORK/exclude-repos.txt"
cat > "$EXCL_FILE" <<'EX'
# Comment line
  Mixed.Name.Repo   # inline comment should be stripped (kills M3)
REPAIRMAN29/OrgQualifiedRepo
slugmatch-repo
beta
EX

: > "$AMBIENT"; : > "$CALLS"; rm -rf "$CACHE"
if ALMANAC_EXCLUDE_FILE="$EXCL_FILE" run_sweep >/dev/null 2>&1; then ok "denylist run exits 0"
else bad "denylist run exited non-zero"; fi

# Kills M1, M2, M3: excluded repos must never be cloned or indexed.
for forbidden in Mixed.Name.Repo OrgQualifiedRepo SlugMatch.Repo; do
  if ! grep -q "$forbidden" "$CALLS"; then
    ok "excluded repo '$forbidden' never cloned or indexed"
  else
    bad "excluded repo '$forbidden' leaked into calls: $(cat "$CALLS")"
  fi
done

# Kills M5: listing `beta` must NOT substring-exclude `widget-beta`.
if grep -q '^gh_clone repairman29/widget-beta$' "$CALLS" && grep -q "almanac_index .*/widget-beta$" "$CALLS"; then
  ok "exact-line match allows widget-beta when denylist contains only 'beta' (kills M5)"
else
  bad "substring match falsely excluded widget-beta: $(cat "$CALLS")"
fi
if grep -q '^gh_clone repairman29/widget-alpha$' "$CALLS"; then
  ok "non-excluded widget-alpha still cloned and indexed"
else
  bad "widget-alpha missing from calls: $(cat "$CALLS")"
fi

comp="$(grep '"kind":"almanac_fleet_clone_completed"' "$AMBIENT" | tail -1)"
if grep -q '"newly_indexed":2' <<<"$comp" && grep -q '"already_registered":1' <<<"$comp" && grep -q '"excluded":3' <<<"$comp" && grep -q '"excluded_registered":0' <<<"$comp"; then
  ok "completion event separates excluded:3 from already_registered:1"
else
  bad "unexpected denylist completion counts: $comp"
fi
if grep -q '^almanac_refresh$' "$CALLS"; then
  ok "refresh still runs when no excluded repo is already registered"
else
  bad "refresh skipped unexpectedly when excluded_registered=0"
fi

# ── Test 6: already-registered excluded repo kills M4 & guards refresh ────────
EXCL_REG_FILE="$WORK/exclude-registered.txt"
printf '%s\n' "ALMANAC # already registered in fake almanac repos" > "$EXCL_REG_FILE"
printf '%s\n' almanac widget-alpha > "$REPOS_LIST"
: > "$AMBIENT"; : > "$CALLS"; rm -rf "$CACHE"; : > "$WORK/sweep.log"

out="$(ALMANAC_EXCLUDE_FILE="$EXCL_REG_FILE" run_sweep 2>&1)"
rc=$?
if [[ $rc -eq 0 ]]; then ok "already-registered excluded run exits 0"
else bad "already-registered excluded run exited $rc"; fi
comp="$(grep '"kind":"almanac_fleet_clone_completed"' "$AMBIENT" | tail -1)"
if grep -q '"excluded":1' <<<"$comp" && grep -q '"excluded_registered":1' <<<"$comp" && grep -q '"already_registered":0' <<<"$comp"; then
  ok "already-registered excluded repo counted as excluded:1 (not already_registered) (kills M4)"
else
  bad "expected excluded:1, excluded_registered:1, already_registered:0 — got: $comp"
fi
if grep -q "ALREADY registered in almanac" <<<"$out"; then
  ok "logged loud WARN for already-registered excluded repo"
else
  bad "missing WARN for already-registered excluded repo: $out"
fi
if ! grep -q '^almanac_refresh$' "$CALLS"; then
  ok "skipped trailing almanac refresh when an excluded repo is still registered"
else
  bad "trailing almanac refresh ran despite an excluded repo still being registered"
fi

echo ""
echo "=== fleet-clone-index: $PASS passed, $FAIL failed ==="
[[ $FAIL -eq 0 ]] || exit 1
exit 0
