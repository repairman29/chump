#!/usr/bin/env bash
# scripts/ci/test-resilient-2322-scope-pid.sh — RESILIENT-2322 regression guard.
#
# systemd-run --user --scope unescapes `$$` -> `$` in its command argv, so
# REPAIR_CHILD_CMD containing `$$` writes literal `$` into the .pid file and
# reconcile_detached_repairs() marks every in-flight repair dead (pid $ alive=0).
# Pin REPAIR_CHILD_CMD to $BASHPID (zero `$$`), verify bash -c writes a numeric
# PID + rc file under both direct bash and systemd-run --scope (when available),
# and pin KillMode=process in chump-review-organ.service.
set -uo pipefail
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
ORGAN="$REPO_ROOT/scripts/dispatch/review-organ-tick.sh"
UNIT="$REPO_ROOT/scripts/dispatch/chump-review-organ.service"
PASS=0; FAIL=0
ok()  { echo "  PASS: $*"; PASS=$((PASS+1)); }
bad() { echo "  FAIL: $*" >&2; FAIL=$((FAIL+1)); }

cmd_line="$(grep -m1 '^REPAIR_CHILD_CMD=' "$ORGAN" || true)"
[[ -n "$cmd_line" ]] && ok 'REPAIR_CHILD_CMD found in review-organ-tick.sh' || bad 'REPAIR_CHILD_CMD missing'

# 1. Must NOT contain $$ (mutant: restore $$ -> fails here)
if [[ "$cmd_line" == *'$$'* ]]; then
    bad 'REPAIR_CHILD_CMD contains $$ (systemd-run --scope unescapes $$ to literal $)'
else
    ok 'REPAIR_CHILD_CMD contains no $$'
fi

# 2. Must reference $BASHPID for both pid write and ownership check
if [[ "$cmd_line" == *'$BASHPID'* ]]; then
    ok 'REPAIR_CHILD_CMD uses $BASHPID'
else
    bad 'REPAIR_CHILD_CMD does not use $BASHPID'
fi

# 3. Runtime check: execute REPAIR_CHILD_CMD with a stub chump binary and verify numeric PID + rc=0
eval "$cmd_line"
TMPD="$(mktemp -d)"
trap 'rm -rf "$TMPD"' EXIT
mkdir -p "$TMPD/bin"
cat >"$TMPD/bin/chump" <<'STUB'
#!/usr/bin/env bash
echo "stub-ok $*"
exit 0
STUB
chmod +x "$TMPD/bin/chump"

PATH="$TMPD/bin:$PATH" bash -c "$REPAIR_CHILD_CMD" _ "RESILIENT-2322" "$TMPD/out" "$TMPD/rc" "$TMPD/pid"
pid_val="$(cat "$TMPD/pid" 2>/dev/null || true)"
rc_val="$(cat "$TMPD/rc" 2>/dev/null || true)"
[[ "$pid_val" =~ ^[0-9]+$ ]] && ok "direct bash -c wrote numeric pid ($pid_val)" || bad "direct bash -c wrote non-numeric pid: '$pid_val'"
[[ "$rc_val" == "0" ]] && ok "direct bash -c ownership check matched and wrote rc=0" || bad "direct bash -c failed rc write: '$rc_val'"

# 4. If systemd-run --user --scope is available on this host, verify live under scope too
if command -v systemd-run >/dev/null 2>&1 && systemd-run --user --scope --quiet --collect -- true >/dev/null 2>&1; then
    rm -f "$TMPD/out" "$TMPD/rc" "$TMPD/pid"
    PATH="$TMPD/bin:$PATH" systemd-run --user --scope --quiet --collect --         bash -c "$REPAIR_CHILD_CMD" _ "RESILIENT-2322" "$TMPD/out" "$TMPD/rc" "$TMPD/pid"
    spid="$(cat "$TMPD/pid" 2>/dev/null || true)"
    src="$(cat "$TMPD/rc" 2>/dev/null || true)"
    [[ "$spid" =~ ^[0-9]+$ ]] && ok "systemd-run --scope wrote numeric pid ($spid)" || bad "systemd-run --scope wrote non-numeric pid: '$spid'"
    [[ "$src" == "0" ]] && ok "systemd-run --scope ownership check matched and wrote rc=0" || bad "systemd-run --scope failed rc write: '$src'"
fi

# 5. Service unit pins KillMode=process
grep -q '^KillMode=process$' "$UNIT" && ok 'chump-review-organ.service sets KillMode=process' || bad 'chump-review-organ.service missing KillMode=process'

echo "passed=$PASS failed=$FAIL"
[[ "$FAIL" == 0 ]]
