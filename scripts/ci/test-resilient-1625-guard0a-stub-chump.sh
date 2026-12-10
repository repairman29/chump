#!/usr/bin/env bash
# RESILIENT-1625: behavioral test of pre-push Guard 0a against stub `chump`
# binaries (new help advertising --structural, and stale help without it) for
# bot-merge on/off x preflight pass/fail. Asserts plain push never gets
# --structural, bot-merge push gets it only with a new binary, a failing
# preflight blocks (exit 1), and the right ambient kind is emitted.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
HOOK="$ROOT/scripts/git-hooks/pre-push"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
FAILS=0
chk() { if [[ "$2" == "$3" ]]; then echo "  PASS: $1"; else echo "  FAIL: $1 (got '$2' want '$3')"; FAILS=$((FAILS+1)); fi; }

# Extract Guard 0a (from its header up to the Guard 0 header).
awk '/^# Guard 0a:/,/^# Guard 0: cargo fmt/' "$HOOK" | sed '$d' >"$T/guard.sh"
[[ -s "$T/guard.sh" ]] || { echo "FAIL: could not extract Guard 0a"; exit 1; }

# Scratch repo with a push delta touching a .sh file.
R="$T/repo"; mkdir -p "$R/scripts" "$R/.chump-locks"
git -C "$R" init -q -b main
git -C "$R" -c user.name=t -c user.email=t@t commit -q --allow-empty -m base
git -C "$R" update-ref refs/remotes/origin/main HEAD
echo 'echo hi' >"$R/scripts/x.sh"; git -C "$R" add -A
git -C "$R" -c user.name=t -c user.email=t@t commit -q -m change
SHA="$(git -C "$R" rev-parse HEAD)"
STDIN="$SHA refs/heads/b 0000000000000000000000000000000000000000 refs/heads/b"

mkstub() { # $1=dir $2=new|stale $3=pass|fail
    mkdir -p "$1"
    local help="usage: chump preflight [--full]"; [[ "$2" == new ]] && help="usage: chump preflight [--full] [--structural]"
    local rc=0; [[ "$3" == fail ]] && rc=1
    cat >"$1/chump" <<STUB
#!/usr/bin/env bash
[[ "\$2" == "--help" ]] && { echo "$help"; exit 0; }
echo "\$@" >>"$T/calls"
exit $rc
STUB
    chmod +x "$1/chump"
}

run_case() { # name binary bm preflight want_rc want_structural want_kind
    local name="$1" bin="$2" bm="$3" pf="$4" wrc="$5" wst="$6" wkind="$7"
    rm -f "$T/calls" "$R/.chump-locks/ambient.jsonl"
    mkstub "$T/bin-$name" "$bin" "$pf"
    local rc=0
    ( cd "$R" && export PATH="$T/bin-$name:$PATH" _HOOK_STDIN="$STDIN"
      [[ "$bm" == on ]] && export CHUMP_BOT_MERGE_IN_PROGRESS=1 || unset CHUMP_BOT_MERGE_IN_PROGRESS
      bash ${DEBUG:+-x} -c "$(cat "$T/guard.sh")" >"$T/out-$name" 2>&1 ) || rc=$?
    local st="no"; grep -q -- '--structural' "$T/calls" 2>/dev/null && st="yes"
    local kind="none"
    for k in prepush_structural_subset_ran prepush_preflight_skipped_botmerge; do
        grep -q "\"kind\":\"$k\"" "$R/.chump-locks/ambient.jsonl" 2>/dev/null && kind="$k"
    done
    chk "$name rc" "$rc" "$wrc"; chk "$name --structural" "$st" "$wst"; chk "$name kind" "$kind" "$wkind"
}

#        name           bin   bm   pf    rc st   kind
run_case plain-pass     new   off  pass  0  no   none
run_case plain-fail     new   off  fail  1  no   none
run_case bm-new-pass    new   on   pass  0  yes  prepush_structural_subset_ran
run_case bm-new-fail    new   on   fail  1  yes  prepush_structural_subset_ran
run_case bm-stale-pass  stale on   pass  0  no   prepush_preflight_skipped_botmerge
run_case bm-stale-fail  stale on   fail  0  no   prepush_preflight_skipped_botmerge
run_case plain-stale-p  stale off  pass  0  no   none
run_case plain-stale-f  stale off  fail  1  no   none

[[ $FAILS -eq 0 ]] && echo "OK: all 8 Guard 0a cases pass" || { echo "FAILED: $FAILS check(s)"; exit 1; }
