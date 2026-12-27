#!/usr/bin/env bash
# test-worker-run-node-aware.sh — INFRA-3659 smoke test.
#
# Verifies scripts/dispatch/worker-run.sh is node-agnostic (no hardcoded
# /root path baked into REPO_ROOT/CHUMP_REPO — that hardcoding is exactly
# what forced hand-placed cj-worker*-run.sh snowflakes on non-root nodes)
# and that it auto-computes CARGO_BUILD_JOBS from nproc / active-worker-count
# instead of relying on a hand-edited ~/.cargo/config.toml override.

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SCRIPT="$REPO_ROOT/scripts/dispatch/worker-run.sh"

[[ -f "$SCRIPT" ]] || { echo "FAIL: $SCRIPT not found"; exit 1; }

PASS=0; FAIL=0
ok()   { echo "PASS: $1"; PASS=$((PASS+1)); }
bad()  { echo "FAIL: $1"; FAIL=$((FAIL+1)); }

# 1. No hardcoded /root/Projects/chump path left in the script body.
if grep -q '/root/Projects/chump' "$SCRIPT"; then
    bad "worker-run.sh still hardcodes /root/Projects/chump (not node-agnostic)"
else
    ok "worker-run.sh has no hardcoded /root/Projects/chump path"
fi

# 2. REPO_ROOT is derived from the script's own location.
if grep -q 'BASH_SOURCE\[0\]' "$SCRIPT" && grep -q 'REPO_ROOT=' "$SCRIPT"; then
    ok "worker-run.sh derives REPO_ROOT from its own on-disk location"
else
    bad "worker-run.sh does not derive REPO_ROOT from BASH_SOURCE"
fi

# 3. CARGO_BUILD_JOBS auto-computation: replicate the exact snippet as a
#    probe (mirrors test-run-fleet-core-cap.sh's pattern) since the real
#    script execs worker.sh (which would try to run a fleet loop).
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
PROBE="$TMP/probe.sh"
cat > "$PROBE" <<'PROBE_EOF'
#!/usr/bin/env bash
set -uo pipefail
_cores="${1:?}"
_workers_up="${2:?}"
[ "${_workers_up:-0}" -lt 1 ] && _workers_up=1
_auto_jobs=$(( _cores / _workers_up ))
[ "$_auto_jobs" -lt 1 ] && _auto_jobs=1
CARGO_BUILD_JOBS="${CARGO_BUILD_JOBS:-$_auto_jobs}"
echo "CARGO_BUILD_JOBS=$CARGO_BUILD_JOBS"
PROBE_EOF
chmod +x "$PROBE"

out="$("$PROBE" 4 4)"
[[ "$out" == "CARGO_BUILD_JOBS=1" ]] && ok "4 cores / 4 active workers -> CARGO_BUILD_JOBS=1" || bad "expected CARGO_BUILD_JOBS=1, got $out"

out="$("$PROBE" 8 2)"
[[ "$out" == "CARGO_BUILD_JOBS=4" ]] && ok "8 cores / 2 active workers -> CARGO_BUILD_JOBS=4" || bad "expected CARGO_BUILD_JOBS=4, got $out"

out="$(CARGO_BUILD_JOBS=9 "$PROBE" 4 1)"
[[ "$out" == "CARGO_BUILD_JOBS=9" ]] && ok "explicit CARGO_BUILD_JOBS env still wins over auto-compute" || bad "expected explicit override to win, got $out"

grep -q '_cores / _workers_up' "$SCRIPT" || bad "worker-run.sh missing the nproc/active-worker CARGO_BUILD_JOBS computation"
[[ "$FAIL" -eq 0 ]] && grep -q '_cores / _workers_up' "$SCRIPT" && ok "worker-run.sh contains the INFRA-3659 auto-jobs computation"

# ── m-ch1mlock: Completion-Receipt Model Lock ────────────────────────────────
# Policy unit tests, then the three shell seams: worker-run.sh node stamp,
# lib/completion-receipt.sh, and the bot-merge.sh ship gate.
if python3 "$REPO_ROOT/tests/test_completion_receipt.py" >"$TMP/unit.log" 2>&1; then
    ok "completion receipt policy unit tests"
else
    bad "completion receipt policy unit tests"; tail -40 "$TMP/unit.log"
fi

# worker-run.sh, run for real against a stub worker loop.
NODE="$TMP/node/repo"
mkdir -p "$NODE/scripts/dispatch" "$TMP/home"
git init -q "$NODE"
cp "$SCRIPT" "$NODE/scripts/dispatch/worker-run.sh"
echo 'echo "node=${CHUMP_RECEIPT_NODE:-} receipt=${CHUMP_COMPLETION_RECEIPT-unset}"' > "$NODE/scripts/dispatch/worker.sh"
run_worker() { env -u CHUMP_REPO -u CHUMP_NODE_DIR -u CHUMP_NODE_BIN -u CHUMP_RECEIPT_NODE -u CHUMP_NODE_ID HOME="$TMP/home" "$@" bash "$NODE/scripts/dispatch/worker-run.sh" 1; }
out="$(run_worker CHUMP_NODE_ID=node-x CHUMP_COMPLETION_RECEIPT=stale)"
[[ "$out" == "node=node-x receipt=unset" ]] && ok "worker-run.sh stamps the node and drops an inherited receipt" || bad "worker-run.sh receipt env: $out"
out="$(run_worker CHUMP_COMPLETION_RECEIPT=stale)"
[[ "$out" =~ ^node=[^[:space:]]+\ receipt=unset$ ]] && ok "worker-run.sh falls back to the hostname" || bad "worker-run.sh hostname fallback: $out"

RECEIPT_LIB="$REPO_ROOT/scripts/dispatch/lib/completion-receipt.sh"
mkdir -p "$TMP/bin"
cat > "$TMP/bin/gh" <<'GH_EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$GH_T/gh.log"
case "$*" in
    *"-X PATCH"*) for a in "$@"; do [[ "$a" == body=* ]] && printf '%s' "${a#body=}" > "$GH_T/body"; done ;;
    "api "*) cat "$GH_T/body" ;;
esac
GH_EOF
chmod +x "$TMP/bin/gh"
if (
    set +e
    # shellcheck source=/dev/null
    source "$RECEIPT_LIB"
    export PATH="$TMP/bin:$PATH" GH_T="$TMP" CHUMP_RECEIPT_NODE=node-x
    die() { echo "  receipt lib: $1"; exit 1; }
    GAP_ID=INFRA-1; gap_json='[{"id":"INFRA-1","effort":"s","title":"Fix parser"}]'
    [[ "$(completion_receipt_local_rail 'm@http://127.0.0.1:11434/v1:K')" == local_ollama ]] || die "loopback rail"
    [[ "$(completion_receipt_local_rail 'http://100.64.0.9:11435/v1')" == local_ollama ]] || die "remote ollama rail"
    [[ "$(completion_receipt_local_rail 'm@https://api.groq.com/openai/v1:K')" == chump-local ]] || die "hosted rail"

    echo -n "Agent body" > "$TMP/body"; : > "$TMP/gh.log"
    completion_receipt_stamp agy gemini-4-neon-high
    completion_receipt_stamp_pr https://github.com/acme/widgets/pull/7 || die "stamp_pr rc"
    grep -q '^Agent body$' "$TMP/body" || die "body preserved"
    grep -qF 'Completion-Receipt: {"gap_id":"INFRA-1","task_class":"coding","effort":"s","node":"node-x","rail":"agy","model_id":"gemini-4-neon-high"}' "$TMP/body" || die "receipt line"
    completion_receipt_stamp_pr https://github.com/acme/widgets/pull/7
    [[ "$(grep -c 'PATCH repos/acme/widgets/pulls/7' "$TMP/gh.log")" == 1 ]] || die "second stamp must not write"
    grep -q 'disable-auto' "$TMP/gh.log" && die "accepted receipt must not disarm"

    completion_receipt_stamp local_ollama gemma
    completion_receipt_stamp_pr 7 && die "rejected receipt must return non-zero"
    grep -q 'pr merge 7 --disable-auto' "$TMP/gh.log" || die "rejected receipt must disarm"

    _COMPLETION_RECEIPT_PY_REAL="$_COMPLETION_RECEIPT_PY"
    _COMPLETION_RECEIPT_PY=/nonexistent completion_receipt_stamp agy gemini-4-neon-high
    _COMPLETION_RECEIPT_PY="$_COMPLETION_RECEIPT_PY_REAL"
    [[ "$CHUMP_COMPLETION_RECEIPT" == '{}' ]] || die "failed stamp must not keep the old receipt"
    completion_receipt_verify >/dev/null && die "empty receipt must be rejected"
    exit 0
); then ok "completion-receipt.sh stamps, upserts, disarms and fails closed"; else bad "completion-receipt.sh behaviour"; fi

# worker.sh: run the real per-cycle stamping blocks (claude/agy, then chump-local).
WORKER="$REPO_ROOT/scripts/dispatch/worker.sh"
awk '/m-ch1mlock: stamp the receipt with the model/{f=1} f{print} f && /^            fi$/{exit}' "$WORKER" > "$TMP/cli-block.sh"
awk '/m-ch1mlock: stamp the primary provider/{f=1} f{print} f && /^            fi$/{exit}' "$WORKER" > "$TMP/local-block.sh"
awk '/^_resolve_claude_cli_model\(\) \{/{f=1} f{print} f && /^}$/{exit}' "$WORKER" > "$TMP/cli-model.sh"
if (
    set +e
    # shellcheck source=/dev/null
    source "$RECEIPT_LIB"; source "$REPO_ROOT/scripts/dispatch/harness-cmd.sh"; source "$TMP/cli-model.sh"
    die() { echo "  worker stamping: $1 (receipt: $CHUMP_COMPLETION_RECEIPT)"; exit 1; }
    log() { :; }
    has() { grep -qF "$1" <<<"$CHUMP_COMPLETION_RECEIPT"; }
    export CHUMP_RECEIPT_NODE=node-x; unset OPENAI_API_BASE CHUMP_FREE_TIER_PROVIDERS
    GAP_ID=INFRA-1; gap_json='[{"id":"INFRA-1","effort":"s","title":"Fix parser"}]'
    cli() { FLEET_MODEL="$1"; _claude_cli_model="$(_resolve_claude_cli_model "$1")"; _model_arg=(--model "$_claude_cli_model"); source "$TMP/cli-block.sh"; }

    CHUMP_AGENT_HARNESS=claude HARNESS_SPAWN_MODE=claude-p; cli opus
    has '"rail":"claude","model_id":"claude-opus-5-6"' || die "claude opus"
    CHUMP_AGENT_HARNESS=agy HARNESS_SPAWN_MODE=agy-prompt; cli haiku
    [[ "$FLEET_MODEL" == sonnet && "${_model_arg[1]}" == claude-sonnet-5-5 ]] || die "agy haiku on L2 must be raised"
    has '"rail":"agy","model_id":"claude-sonnet-5-5-high"' || die "raised receipt"
    gap_json='[{"id":"INFRA-1","effort":"xs","title":"Fix typo in README"}]'; cli flash
    [[ "$FLEET_MODEL" == flash ]] && has '"model_id":"gemini-4-hydrogen-high"' || die "agy flash on L1a must be kept"

    gap_json='[{"id":"INFRA-1","effort":"s","title":"Fix parser"}]'; FLEET_MODEL=opus
    _model_display=default; source "$TMP/local-block.sh"
    has '"rail":"chump-local","model_id":"cascade:opus"' && completion_receipt_verify >/dev/null || die "cascade by class"
    _model_display=qwen CHUMP_FREE_TIER_PROVIDERS='qwen@http://localhost:11434/v1:K'; source "$TMP/local-block.sh"
    has '"rail":"local_ollama"' && ! completion_receipt_verify >/dev/null || die "local ollama on L2 must be rejected"
    exit 0
); then ok "worker.sh stamps the effective model and raises sub-floor L2 runs"; else bad "worker.sh stamping"; fi

# bot-merge.sh: run the real gate block with a stub _bm_fail.
BM="$REPO_ROOT/scripts/coord/bot-merge.sh"
{
    echo 'set -euo pipefail; _bm_fail() { exit "$2"; }'
    awk '/^_receipt_lib=/{f=1} f{print} /^unset _receipt_lib$/{exit}' "$BM"
    echo 'echo SHIPPED'
} > "$TMP/gate.body"
mkdir -p "$TMP/gate/scripts/coord"
ln -s "$REPO_ROOT/scripts/dispatch" "$TMP/gate/scripts/dispatch"
cp "$TMP/gate.body" "$TMP/gate/scripts/coord/gate.sh"
gate() { local rc=0; out="$(env -u CHUMP_COMPLETION_RECEIPT "$@" bash "$TMP/gate/scripts/coord/gate.sh" 2>&1)" || rc=$?; echo "$rc:$(tail -1 <<<"$out")"; }
r() { printf '{"task_class":"%s","effort":"s","node":"n","rail":"agy","model_id":"%s"}' "$1" "$2"; }
[[ "$(gate A=1)" == "0:SHIPPED" ]] && ok "bot-merge gate: manual ship is not gated" || bad "bot-merge gate: manual ship"
[[ "$(gate CHUMP_COMPLETION_RECEIPT="$(r coding claude-opus-5-6)")" == "0:SHIPPED" ]] && ok "bot-merge gate: L2 at floor ships" || bad "bot-merge gate: L2 at floor"
[[ "$(gate CHUMP_COMPLETION_RECEIPT="$(r typo haiku)")" == "0:SHIPPED" ]] && ok "bot-merge gate: L1a on haiku ships" || bad "bot-merge gate: L1a on haiku"
[[ "$(gate CHUMP_COMPLETION_RECEIPT="$(r coding haiku)")" == 22:* ]] && ok "bot-merge gate: L2 on haiku refused (exit 22)" || bad "bot-merge gate: L2 on haiku"
gate_line="$(grep -n '^_receipt_lib=' "$BM" | cut -d: -f1)"
push_line="$(grep -nE '^[^#]*git push ' "$BM" | head -1 | cut -d: -f1)"
[[ -n "$gate_line" && "$gate_line" -lt "$push_line" ]] && ok "bot-merge gate runs before the first push" || bad "bot-merge gate at $gate_line, first push at $push_line"

echo ""
echo "=== Results: $PASS passed, $FAIL failed ==="
[[ "$FAIL" -eq 0 ]] || exit 1
exit 0
