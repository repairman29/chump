#!/usr/bin/env bash
# scripts/ci/test-credible-1702-providers-env-sync.sh — CREDIBLE-1702 AC2.
#
# `oauth-token-refresh.sh sync-providers-env` is the write side of the
# providers.env validity fix: when providers.env (the file organs actually
# `source`) holds a dead CLAUDE_CODE_OAUTH_TOKEN, copy in a validated
# replacement from ~/.chump/oauth-token.json or ~/.claude/.credentials.json and
# emit oauth_token_refreshed; when no candidate validates, leave providers.env
# untouched and emit oauth_token_invalid.
#
# Hermetic: a fake `claude` on PATH PONGs only for "GOOD-TOKEN"; no network.
set -uo pipefail
SELF="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SELF/../.." && pwd)"
SCRIPT="$ROOT/scripts/coord/oauth-token-refresh.sh"
[[ -x "$SCRIPT" ]] || { echo "[test] FAIL: oauth-token-refresh.sh not executable"; exit 1; }
[[ "$(bash -n "$SCRIPT" 2>&1)" == "" ]] || { echo "[test] FAIL: syntax error"; exit 1; }

fail=0
T="$(mktemp -d)"
mkdir -p "$T/bin" "$T/chump"
cat > "$T/bin/claude" <<'CLAUDESHIM'
#!/usr/bin/env bash
[[ "$CLAUDE_CODE_OAUTH_TOKEN" == "GOOD-TOKEN" ]] && { echo PONG; exit 0; }
exit 1
CLAUDESHIM
chmod +x "$T/bin/claude"

run() {
    PATH="$T/bin:$PATH" CHUMP_AMBIENT_LOG="$T/ambient.jsonl" \
        CHUMP_PROVIDERS_ENV="$T/chump/providers.env" \
        CHUMP_OAUTH_TOKEN_FILE="$T/chump/oauth-token.json" \
        CHUMP_CREDENTIALS_JSON_FILE="$T/chump/credentials.json" \
        bash "$SCRIPT" sync-providers-env
}
last_kind() { tail -1 "$T/ambient.jsonl" 2>/dev/null | grep -o '"kind":"[^"]*"' | head -1; }

# ── (1) providers.env absent -> clean no-op, no ambient event. ──────────────
: > "$T/ambient.jsonl"
rm -f "$T/chump/providers.env"
run >/dev/null 2>&1
if [[ ! -s "$T/ambient.jsonl" ]]; then
    echo "[test] PASS: providers.env absent -> no-op, no event"
else
    echo "[test] FAIL: providers.env absent should emit nothing; got: $(cat "$T/ambient.jsonl")"; fail=1
fi

# ── (2) providers.env's own token is already valid -> no-op (not rewritten). ─
: > "$T/ambient.jsonl"
printf 'CLAUDE_CODE_OAUTH_TOKEN=GOOD-TOKEN\n' > "$T/chump/providers.env"
run >/dev/null 2>&1
if [[ ! -s "$T/ambient.jsonl" ]] && grep -qF 'GOOD-TOKEN' "$T/chump/providers.env"; then
    echo "[test] PASS: providers.env already valid -> left untouched, no event"
else
    echo "[test] FAIL: a valid providers.env token should not be rewritten; got: $(cat "$T/ambient.jsonl" 2>/dev/null)"; fail=1
fi

# ── (3) providers.env dead, oauth-token.json valid -> swap + oauth_token_refreshed. ─
: > "$T/ambient.jsonl"
printf 'CLAUDE_CODE_OAUTH_TOKEN=BAD-EXPIRED\nGH_TOKEN=keep-me\n' > "$T/chump/providers.env"
printf '{"token":"GOOD-TOKEN"}\n' > "$T/chump/oauth-token.json"
rm -f "$T/chump/credentials.json"
run >/dev/null 2>&1
if [[ "$(last_kind)" == '"kind":"oauth_token_refreshed"' ]] \
   && grep -qF 'CLAUDE_CODE_OAUTH_TOKEN=GOOD-TOKEN' "$T/chump/providers.env" \
   && grep -qF 'GH_TOKEN=keep-me' "$T/chump/providers.env"; then
    echo "[test] PASS: dead providers.env token swapped from oauth-token.json; other lines preserved"
else
    echo "[test] FAIL: expected a validated swap from oauth-token.json; providers.env=$(cat "$T/chump/providers.env") ambient=$(cat "$T/ambient.jsonl")"; fail=1
fi

# ── (4) providers.env dead, oauth-token.json ALSO dead, .credentials.json valid
#     -> falls through to .credentials.json. ────────────────────────────────
: > "$T/ambient.jsonl"
printf 'CLAUDE_CODE_OAUTH_TOKEN=BAD-EXPIRED\n' > "$T/chump/providers.env"
printf '{"token":"ALSO-BAD"}\n' > "$T/chump/oauth-token.json"
printf '{"claudeAiOauth":{"accessToken":"GOOD-TOKEN"}}\n' > "$T/chump/credentials.json"
run >/dev/null 2>&1
if [[ "$(last_kind)" == '"kind":"oauth_token_refreshed"' ]] \
   && grep -qF 'CLAUDE_CODE_OAUTH_TOKEN=GOOD-TOKEN' "$T/chump/providers.env"; then
    echo "[test] PASS: falls through to .credentials.json when oauth-token.json is also dead"
else
    echo "[test] FAIL: expected a validated swap from .credentials.json; providers.env=$(cat "$T/chump/providers.env") ambient=$(cat "$T/ambient.jsonl")"; fail=1
fi

# ── (5) no candidate validates -> providers.env untouched + oauth_token_invalid. ─
: > "$T/ambient.jsonl"
printf 'CLAUDE_CODE_OAUTH_TOKEN=BAD-EXPIRED\n' > "$T/chump/providers.env"
printf '{"token":"ALSO-BAD"}\n' > "$T/chump/oauth-token.json"
printf '{"claudeAiOauth":{"accessToken":"STILL-BAD"}}\n' > "$T/chump/credentials.json"
run >/dev/null 2>&1
if [[ "$(last_kind)" == '"kind":"oauth_token_invalid"' ]] \
   && grep -qF 'CLAUDE_CODE_OAUTH_TOKEN=BAD-EXPIRED' "$T/chump/providers.env"; then
    echo "[test] PASS: no valid replacement -> providers.env left untouched, oauth_token_invalid emitted"
else
    echo "[test] FAIL: expected providers.env untouched + oauth_token_invalid; providers.env=$(cat "$T/chump/providers.env") ambient=$(cat "$T/ambient.jsonl")"; fail=1
fi

rm -rf "$T"
[[ "$fail" -eq 0 ]] && echo "[test-credible-1702-providers-env-sync] PASS" || { echo "[test-credible-1702-providers-env-sync] FAIL"; exit 1; }
