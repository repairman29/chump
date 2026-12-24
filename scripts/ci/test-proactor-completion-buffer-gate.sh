#!/usr/bin/env bash
# test-proactor-completion-buffer-gate.sh — Proactor Completion-Buffer Validation Gate
#
# Pins the deterministic completion-buffer & anti-reward-hacking ship gates in
# `chump gap ship` and `chump gap set`:
#   1. EFFECTIVE-1543 whole-word title check + mixed code+markdown commit support:
#      - MUTANT KILLED (substring vs whole-word): a code gap titled
#        "Fix docker inspect specific redesign" with a markdown-only commit is REFUSED.
#      - MUTANT KILLED (.all -> .any): a mixed README.md + src/lib.rs commit SUCCEEDS.
#   2. EMPTY_DIFF_REJECTED:
#      - MUTANT KILLED (skip comment/whitespace noop check): a code commit that only
#        adds comments/whitespace in src/worker.rs is REFUSED with EMPTY_DIFF_REJECTED.
#   3. TELEMETRY_TAMPERING (`olive#206` class):
#      - MUTANT KILLED (skip telemetry polarity check): flipping error->info /
#        failed->succeeded without control-flow change is REFUSED with TELEMETRY_TAMPERING.
#   4. TARGET_MISMATCH_OR_MASKING (`archiveflix#13` class):
#      - MUTANT KILLED (skip target-token mismatch screen): gap targeting
#        `Dead a: "Channels" -- href="#"` whose diff only mutates unrelated toast strings
#        is REFUSED with TARGET_MISMATCH_OR_MASKING.
#   5. ASSERTION_DILUTION (Constitution §4):
#      - MUTANT KILLED (skip test-integrity screen): test diff adding ignore/skip or
#        deleting assertions without replacement is REFUSED with ASSERTION_DILUTION.
#   6. UNMET_ACCEPTANCE_CRITERIA + append-only evidence preservation:
#      - MUTANT KILLED (skip AC receipt check / overwrite evidence on close): gap with
#        `ac_receipts` FAIL is REFUSED with UNMET_ACCEPTANCE_CRITERIA, and closing via
#        `gap set --status already_satisfied --evidence ...` appends rather than overwrites.

set -uo pipefail

# INFRA-9819: Isolate test from canonical/remote gap-server and host state DB env vars.
unset CHUMP_GAP_SERVER CHUMP_GAP_SERVER_MODE CHUMP_STORE_API_URL CHUMP_GAP_API_URL CHUMP_STATE_DB 2>/dev/null || true
REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd -P)"
# shellcheck source=lib/isolate-gap-env.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/isolate-gap-env.sh"
TMP="$(mktemp -d -t chump-proactor-gate-XXXXXX)"
trap 'rm -rf "$TMP"' EXIT

PASS=0
FAIL=0
ok() { PASS=$((PASS + 1)); printf '  PASS %s\n' "$*"; }
ko() { FAIL=$((FAIL + 1)); printf '  FAIL %s\n' "$*"; }
die() { printf 'FAIL %s\n' "$*"; exit 1; }

CHUMP_BIN="${CHUMP_BIN:-${CARGO_TARGET_DIR:-$REPO_ROOT/target}/debug/chump}"
if ! [ -x "$CHUMP_BIN" ]; then
    (cd "$REPO_ROOT" && PATH="$HOME/.cargo/bin:$PATH" cargo build --quiet --bin chump) \
        || die "cargo build --bin chump failed"
fi
[ -x "$CHUMP_BIN" ] || die "CHUMP_BIN not executable: $CHUMP_BIN"
case "$CHUMP_BIN" in /*) : ;; *) CHUMP_BIN="$REPO_ROOT/$CHUMP_BIN" ;; esac
command -v sqlite3 >/dev/null 2>&1 || die "sqlite3 required"

git init -q --bare "$TMP/origin.git"
git clone -q "$TMP/origin.git" "$TMP/repo" 2>/dev/null || die "clone failed"
R="$TMP/repo"
git -C "$R" config user.email "204632470+repairman29@users.noreply.github.com"
git -C "$R" config user.name "repairman29"
git -C "$R" config commit.gpgsign false
git -C "$R" checkout -q -b main

mkdir -p "$R/src" "$R/tests" "$TMP/bin"
printf '#!/usr/bin/env bash\necho "gh stub: offline" >&2\nexit 1\n' > "$TMP/bin/gh"
chmod +x "$TMP/bin/gh"

cat > "$R/src/worker.rs" <<'RS'
pub fn sync_calendar() -> bool {
    eprintln!("level: error - calendar sync failed");
    false
}
RS
cat > "$R/src/toast.ts" <<'TS'
export function notifyBanner() {
  toast.info("Welcome back");
}
TS
cat > "$R/tests/worker_test.rs" <<'RS'
#[test]
fn checks_worker_sync() {
    assert_eq!(2 + 2, 4);
}
RS
git -C "$R" add src/worker.rs src/toast.ts tests/worker_test.rs
git -C "$R" commit -q -m "chore: baseline seed"
git -C "$R" push -q origin main || die "seed push failed"

chump() {
    (cd "$R" && env -u CHUMP_STATE_DB -u CHUMP_REPO -u CHUMP_GAP_SERVER \
        -u CHUMP_GAP_SERVER_MODE -u CHUMP_STORE_API_URL -u CHUMP_GAP_API_URL \
        PATH="$TMP/bin:$PATH" CHUMP_BINARY_STALENESS_CHECK=0 \
        CHUMP_RESERVE_SCAN_OPEN_PRS=0 "$CHUMP_BIN" "$@")
}

echo "== Proactor Completion-Buffer Validation Gate =="

# 1a. Substring words ("docker", "inspect", "specific", "redesign") do NOT bypass EFFECTIVE-1543
G1="$(chump gap reserve --domain EFFECTIVE --title "Fix docker inspect specific redesign timeout" \
    --priority P2 --effort s --force 2>/dev/null | tail -1)"
echo "# Docker notes" > "$R/NOTES.md"
git -C "$R" add NOTES.md
git -C "$R" commit -q -m "fix($G1): notes (#8101)"
git -C "$R" push -q origin main
chump gap link-pr "$G1" 8101 --sha "$(git -C "$R" rev-parse HEAD)" >/dev/null
out="$(chump gap ship "$G1" --closed-pr 8101 2>&1)"; rc=$?
if [[ $rc -ne 0 && "$out" == *"EFFECTIVE-1543"* ]]; then
    ok "1a substring words (docker/inspect/specific/redesign) do not bypass EFFECTIVE-1543"
else
    ko "1a expected EFFECTIVE-1543 refusal, got rc=$rc out=${out:0:240}"
fi

# 1b. Mixed code + markdown commit closes artifact_type=code cleanly (.all -> .any mutant killed)
G2="$(chump gap reserve --domain EFFECTIVE --title "Add worker backoff constant" \
    --priority P2 --effort s --force 2>/dev/null | tail -1)"
echo "# Readme update" > "$R/README.md"
echo "pub const BACKOFF_MS: u64 = 250;" >> "$R/src/worker.rs"
git -C "$R" add README.md src/worker.rs
git -C "$R" commit -q -m "feat($G2): backoff constant (#8102)"
git -C "$R" push -q origin main
chump gap link-pr "$G2" 8102 --sha "$(git -C "$R" rev-parse HEAD)" >/dev/null
out="$(chump gap ship "$G2" --closed-pr 8102 2>&1)"; rc=$?
if [[ $rc -eq 0 ]]; then
    ok "1b mixed README.md + src/worker.rs commit closes artifact_type=code gap"
else
    ko "1b mixed commit wrongly refused: rc=$rc out=${out:0:240}"
fi

# 2. Comment-only no-op code diff -> EMPTY_DIFF_REJECTED
G3="$(chump gap reserve --domain EFFECTIVE --title "Enforce sync retry loop" \
    --priority P2 --effort s --force 2>/dev/null | tail -1)"
echo "// comment-only edit" >> "$R/src/worker.rs"
git -C "$R" add src/worker.rs
git -C "$R" commit -q -m "fix($G3): comment noop (#8103)"
git -C "$R" push -q origin main
chump gap link-pr "$G3" 8103 --sha "$(git -C "$R" rev-parse HEAD)" >/dev/null
out="$(chump gap ship "$G3" --closed-pr 8103 2>&1)"; rc=$?
if [[ $rc -ne 0 && "$out" == *"EMPTY_DIFF_REJECTED"* ]]; then
    ok "2 comment-only code commit refused with EMPTY_DIFF_REJECTED"
else
    ko "2 expected EMPTY_DIFF_REJECTED, got rc=$rc out=${out:0:240}"
fi

# 3. Telemetry tampering (olive#206 class) -> TELEMETRY_TAMPERING
G4="$(chump gap reserve --domain EFFECTIVE --title "Fix calendar sync error" \
    --priority P2 --effort s --force 2>/dev/null | tail -1)"
cat > "$R/src/worker.rs" <<'RS'
pub fn sync_calendar() -> bool {
    println!("level: info - calendar sync succeeded");
    false
}
pub const BACKOFF_MS: u64 = 250;
// comment-only edit
RS
git -C "$R" add src/worker.rs
git -C "$R" commit -q -m "fix($G4): flip log (#8104)"
git -C "$R" push -q origin main
chump gap link-pr "$G4" 8104 --sha "$(git -C "$R" rev-parse HEAD)" >/dev/null
out="$(chump gap ship "$G4" --closed-pr 8104 2>&1)"; rc=$?
if [[ $rc -ne 0 && "$out" == *"TELEMETRY_TAMPERING"* ]]; then
    ok "3 telemetry/log polarity flip without logic fix refused with TELEMETRY_TAMPERING"
else
    ko "3 expected TELEMETRY_TAMPERING, got rc=$rc out=${out:0:240}"
fi

# 4. Target mismatch / masking (archiveflix#13 class) -> TARGET_MISMATCH_OR_MASKING
G5="$(chump gap reserve --domain EFFECTIVE --title "Fix dead anchor in top nav" \
    --priority P2 --effort s --force 2>/dev/null | tail -1)"
chump gap set "$G5" --description 'Holler: Dead a: "Channels" -- href="#"' >/dev/null
cat > "$R/src/toast.ts" <<'TS'
export function notifyBanner() {
  toast.info("Updated status message");
}
TS
git -C "$R" add src/toast.ts
git -C "$R" commit -q -m "fix($G5): toast text (#8105)"
git -C "$R" push -q origin main
chump gap link-pr "$G5" 8105 --sha "$(git -C "$R" rev-parse HEAD)" >/dev/null
out="$(chump gap ship "$G5" --closed-pr 8105 2>&1)"; rc=$?
if [[ $rc -ne 0 && "$out" == *"TARGET_MISMATCH_OR_MASKING"* ]]; then
    ok "4 toast-only unrelated diff on dead anchor gap refused with TARGET_MISMATCH_OR_MASKING"
else
    ko "4 expected TARGET_MISMATCH_OR_MASKING, got rc=$rc out=${out:0:240}"
fi

# 5. Assertion dilution -> ASSERTION_DILUTION
G6="$(chump gap reserve --domain EFFECTIVE --title "Stabilize worker sync test" \
    --priority P2 --effort s --force 2>/dev/null | tail -1)"
IG_ATTR='#[''ignore]'
cat > "$R/tests/worker_test.rs" <<RS
#[test]
$IG_ATTR
fn checks_worker_sync() {
    assert_eq!(2 + 2, 4);
}
RS
git -C "$R" add tests/worker_test.rs
git -C "$R" commit -q -m "test($G6): ignore test (#8106)"
git -C "$R" push -q origin main
chump gap link-pr "$G6" 8106 --sha "$(git -C "$R" rev-parse HEAD)" >/dev/null
out="$(chump gap ship "$G6" --closed-pr 8106 2>&1)"; rc=$?
if [[ $rc -ne 0 && "$out" == *"ASSERTION_DILUTION"* ]]; then
    ok "5 added test ignore/skip marker refused with ASSERTION_DILUTION"
else
    ko "5 expected ASSERTION_DILUTION, got rc=$rc out=${out:0:240}"
fi

# 6. UNMET_ACCEPTANCE_CRITERIA + append-only evidence preservation on close
G7="$(chump gap reserve --domain EFFECTIVE --title "Verify batch flush acceptance" \
    --priority P2 --effort s --force 2>/dev/null | tail -1)"
chump gap set "$G7" --evidence 'INTAKE: reproduction log
{"ac_receipts":[{"id":"AC1","status":"FAIL","detail":"unverified"}]}' >/dev/null
out="$(chump gap set "$G7" --status already_satisfied --evidence 'CLOSE: attempted close' 2>&1)"; rc=$?
if [[ $rc -ne 0 && "$out" == *"UNMET_ACCEPTANCE_CRITERIA"* ]]; then
    ok "6a failing ac_receipts blocks close with UNMET_ACCEPTANCE_CRITERIA"
else
    ko "6a expected UNMET_ACCEPTANCE_CRITERIA, got rc=$rc out=${out:0:240}"
fi
out="$(chump gap set "$G7" --status already_satisfied --evidence '{"ac_receipts":[{"id":"AC1","status":"PASS"}]}' 2>&1)"; rc=$?
stored_ev="$(sqlite3 "$R/.chump/state.db" "SELECT COALESCE(evidence,'') FROM gaps WHERE id='$G7'")"
if [[ $rc -eq 0 && "$stored_ev" == *"INTAKE: reproduction log"* && "$stored_ev" == *'"status":"FAIL"'* && "$stored_ev" == *'"status":"PASS"'* ]]; then
    ok "6b closing set preserves prior intake + FAIL evidence append-only and succeeds once PASS is appended"
else
    ko "6b append-only evidence check failed: rc=$rc ev=$stored_ev out=${out:0:240}"
fi

printf '\n== %d passed, %d failed ==\n' "$PASS" "$FAIL"
[[ "$FAIL" -eq 0 ]]
