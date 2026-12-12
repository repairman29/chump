#!/usr/bin/env bash
# scripts/coord/oauth-token-refresh.sh — INFRA-2124
#
# Standalone OAuth refresh daemon: extracts the current Claude Code OAuth
# access token from macOS Keychain ("Claude Code-credentials") and writes
# it atomically to ~/.chump/oauth-token.json every 5 min (per CLAUDE.md
# INFRA-622 spec). Independent of run-fleet.sh — works whether the fleet is
# up or not, so headless `claude -p` subprocesses (Oracle, JIT scheduler,
# dispatch_flatline) always have a fresh token to inherit.
#
# Background: the original token refresher (scripts/dispatch/run-fleet.sh
# lines 574–614) only runs while a subscription-mode fleet is alive. When
# the fleet stops, the refresher dies and ~/.chump/oauth-token.json goes
# stale; downstream subprocesses that read CLAUDE_CODE_OAUTH_TOKEN from
# this file silently return "Not logged in". Symptom cascade: Oracle silent
# fail (INFRA-2122), JIT stale priorities, dispatch_flatline. This daemon
# decouples token freshness from fleet liveness.
#
# Subcommands:
#   refresh-once   — one extraction + write cycle (idempotent)
#   loop           — refresh-once every CHUMP_OAUTH_REFRESH_INTERVAL_S (default 300)
#
# Emits to ambient.jsonl:
#   kind=oauth_token_refreshed       — successful extraction + atomic write (token CHANGED)
#   kind=oauth_token_refresh_failed  — keychain miss / JSON parse fail / write fail
#   kind=oauth_token_invalid         — extracted token failed API validation; old file kept
#   kind=oauth_refresh_unsupported_platform — non-macOS host (INFRA-1865, see AC5)
#
# INFRA-1865 additions on top of the original INFRA-2124 daemon:
#   - hash-compare: skip the rewrite (and the ambient emit) when the extracted
#     token is identical to what's already on disk, so a 5-min cron doesn't
#     spam oauth_token_refreshed every cycle when nothing changed.
#   - validate-before-write: the freshly extracted token is smoke-tested
#     against the real Claude Code API path (`claude -p ... PONG`) before it
#     replaces the existing file, so a corrupt/expired keychain blob never
#     clobbers a still-good token.
#   - platform gate: this daemon is macOS-only (keychain-backed). Linux hosts
#     get a clear, loud error rather than a silent no-op — the operator
#     decision on a Linux-native keystore/env-fallback is still open.
#
# Rust-First-Bypass: bash-glue over `security` (macOS-only keychain CLI), `python3 -c`
# for JSON parsing, and atomic mv. Same shape as fleet-restart.sh path-2 keychain
# probe; no state mutation outside the well-known token file.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="${REPO_ROOT:-$(cd "${SCRIPT_DIR}/../.." && pwd)}"
AMBIENT_LOG="${CHUMP_AMBIENT_LOG:-${REPO_ROOT}/.chump-locks/ambient.jsonl}"
TOKEN_FILE="${CHUMP_OAUTH_TOKEN_FILE:-${HOME}/.chump/oauth-token.json}"
KEYCHAIN_SERVICE="${CHUMP_OAUTH_KEYCHAIN_SERVICE:-Claude Code-credentials}"
INTERVAL_S="${CHUMP_OAUTH_REFRESH_INTERVAL_S:-300}"

_ts() { date -u +"%Y-%m-%dT%H:%M:%SZ"; }

_age_seconds() {
    local path="$1"
    [[ -f "$path" ]] || { echo "-1"; return; }
    local now mtime
    now="$(date +%s)"
    if stat -f %m "$path" >/dev/null 2>&1; then
        mtime="$(stat -f %m "$path")"
    else
        mtime="$(stat -c %Y "$path")"
    fi
    echo "$((now - mtime))"
}

_emit_ambient() {
    local kind="$1"
    local extra="$2"   # already-formatted JSON snippet, e.g. ',"prev_age_seconds":1234'
    mkdir -p "$(dirname "$AMBIENT_LOG")" 2>/dev/null || true
    printf '{"ts":"%s","kind":"%s"%s}\n' "$(_ts)" "$kind" "$extra" >> "$AMBIENT_LOG"
}

# sha256 of a token string — used to skip no-op rewrites (AC3).
_token_hash() {
    printf '%s' "$1" | shasum -a 256 2>/dev/null | cut -d' ' -f1 \
        || printf '%s' "$1" | sha256sum 2>/dev/null | cut -d' ' -f1
}

# Current token stored in TOKEN_FILE, or empty if missing/unparseable.
_current_token() {
    [[ -f "$TOKEN_FILE" ]] || return 0
    python3 -c "
import json,sys
try:
    print(json.load(open('$TOKEN_FILE')).get('token',''))
except Exception:
    pass
" 2>/dev/null
}

# AC4: smoke-test the freshly-extracted token against the real Claude Code
# API path before it's allowed to replace whatever is currently on disk.
# Tests stub the `claude` binary on PATH rather than bypassing this function,
# so the real validation code path is what's under test.
_validate_token() {
    local token="$1"
    if ! command -v claude >/dev/null 2>&1; then
        # RESILIENT-1566: fail CLOSED when it would replace a different on-disk token
        # (an unvalidated rewrite is how a bad token clobbered a working one).
        [[ -n "$(_current_token)" && "$(_current_token)" != "$token" ]] && return 1
        return 0
    fi
    (cd /tmp && CLAUDE_CODE_OAUTH_TOKEN="$token" ANTHROPIC_API_KEY= \
        timeout "${CHUMP_OAUTH_VALIDATE_TIMEOUT_S:-60}" claude -p "Reply with exactly: PONG" \
        --model haiku 2>/dev/null | grep -q PONG)
}

# RESILIENT-1566: stable `claude setup-token` tokens (sk-ant-oat*, ~1yr) are pinned —
# never replaced by an expiring keychain/env token. Opt out: CHUMP_OAUTH_PIN_SETUP_TOKEN=0.
_is_stable_token() { [[ "$1" == sk-ant-oat* ]]; }
_pinned_stable_token() {
    [[ "${CHUMP_OAUTH_PIN_SETUP_TOKEN:-1}" == "1" ]] || return 1
    local cur; cur="$(_current_token)"
    _is_stable_token "$cur"
}

# RESILIENT-1566: atomically publish a token, then re-probe the WRITTEN file;
# on failure restore the previous file so a bad refresh never leaves us dark.
# args: token json_line prev_age
_publish_token_verified() {
    local token="$1" json="$2" prev_age="$3"
    local tmp="${TOKEN_FILE}.tmp.$$" bak="${TOKEN_FILE}.last-good"
    mkdir -p "$(dirname "$TOKEN_FILE")"
    chmod 700 "$(dirname "$TOKEN_FILE")" 2>/dev/null || true
    [[ -f "$TOKEN_FILE" ]] && cp -p "$TOKEN_FILE" "$bak" 2>/dev/null || true
    printf '%s\n' "$json" > "$tmp"
    chmod 600 "$tmp"
    mv "$tmp" "$TOKEN_FILE"
    if ! _validate_token "$(_current_token)"; then
        if [[ -f "$bak" ]]; then mv "$bak" "$TOKEN_FILE"; else rm -f "$TOKEN_FILE"; fi
        _emit_ambient "oauth_token_invalid" \
            ",\"reason\":\"post_write_probe_failed_rolled_back\",\"prev_age_seconds\":${prev_age}"
        echo "[oauth-refresh] WARN: written token failed post-write probe; rolled back $TOKEN_FILE" >&2
        return 1
    fi
    return 0
}

# scanner-anchor: "kind":"oauth_token_refreshed"
# scanner-anchor: "kind":"oauth_token_refresh_failed"
# scanner-anchor: "kind":"oauth_refresh_not_applicable"
# scanner-anchor: "kind":"oauth_token_invalid"
# scanner-anchor: "kind":"oauth_refresh_unsupported_platform"
# RESILIENT-410 (AC-C): Linux-native OAuth freshness (INFRA-1865 resolved).
#
# CRUX (verified 2026-08-25): the subscription token here is a LONG-LIVED
# `claude setup-token` OAuth token (sk-ant-oat01-..., ~1yr TTL), NOT the macOS
# keychain's short-lived rotating access token. A 32-day-old token authenticated
# live (`claude -p` -> PONG). So there is nothing to re-extract on Linux — the
# ONLY failure this closes is oauth-token.json's *mtime* going stale (farmer
# OAUTH_TOKEN_MAX_AGE_S=3600) + workers re-reading a stale file. Fix = re-publish
# the current token every cycle to refresh mtime. This fully decouples a Linux
# node (CJ) from the Mac keychain refresher.
#
# DELIBERATE difference from the macOS path: we DO NOT hash-skip the rewrite when
# the token is unchanged. The token never changes, so a skip would let mtime go
# stale and trip farmer RED — the exact 788h-stale bug this fix closes. We only
# use the hash to decide whether to burn a `claude -p` validation call.
cmd_refresh_once_linux() {
    local prev_age
    prev_age="$(_age_seconds "$TOKEN_FILE")"

    # api-key mode: OAuth freshness irrelevant (mirrors macOS path + farmer.sh).
    if [[ -z "${ANTHROPIC_API_KEY:-}" && -f "$REPO_ROOT/.env" ]]; then
        local _ak
        _ak="$(grep -E '^ANTHROPIC_API_KEY=' "$REPO_ROOT/.env" 2>/dev/null | head -1 | cut -d= -f2- | sed 's/^"//;s/"$//;s/^'"'"'//;s/'"'"'$//')" || true
        [[ -n "${_ak:-}" ]] && export ANTHROPIC_API_KEY="$_ak"
    fi
    local auth_mode="${CHUMP_AUTH_MODE:-auto}"
    if [[ "${CHUMP_OAUTH_FORCE_REFRESH:-0}" != "1" ]]; then
        if [[ "$auth_mode" == "api-key" ]]; then
            _emit_ambient "oauth_refresh_not_applicable" \
                ",\"reason\":\"auth_mode_api_key\",\"platform\":\"linux\",\"prev_age_seconds\":${prev_age}"
            return 0
        fi
        if [[ "$auth_mode" == "auto" && -n "${ANTHROPIC_API_KEY:-}" ]]; then
            _emit_ambient "oauth_refresh_not_applicable" \
                ",\"reason\":\"auto_mode_with_api_key_present\",\"platform\":\"linux\",\"prev_age_seconds\":${prev_age}"
            return 0
        fi
    fi

    # Source the token: prefer the exported env, else providers.env, else .env.
    local token="${CLAUDE_CODE_OAUTH_TOKEN:-}"
    if [[ -z "$token" ]]; then
        local f
        for f in "${CHUMP_PROVIDERS_ENV:-$HOME/.chump/providers.env}" "$REPO_ROOT/.env"; do
            [[ -f "$f" ]] || continue
            token="$(grep -E '^CLAUDE_CODE_OAUTH_TOKEN=' "$f" 2>/dev/null | head -1 | cut -d= -f2- | sed 's/^"//;s/"$//;s/^'"'"'//;s/'"'"'$//')" || true
            [[ -n "$token" ]] && break
        done
    fi
    if [[ -z "$token" ]]; then
        _emit_ambient "oauth_token_refresh_failed" \
            ",\"reason\":\"no_oauth_token_in_env_or_providers\",\"platform\":\"linux\",\"prev_age_seconds\":${prev_age}"
        echo "[oauth-refresh] FAIL(linux): no CLAUDE_CODE_OAUTH_TOKEN in env, providers.env, or .env" >&2
        return 1
    fi

    if _pinned_stable_token && ! _is_stable_token "$token"; then
        token="$(_current_token)"   # keep the stable setup-token; just refresh mtime
    fi

    # Validate ONLY when the value changed vs disk — a long-lived token that
    # hasn't changed was already good; skip the per-cycle claude -p cost.
    local _new_hash _cur_hash
    _new_hash="$(_token_hash "$token")"
    _cur_hash="$(_token_hash "$(_current_token)")"
    if [[ "$_new_hash" != "$_cur_hash" ]]; then
        if ! _validate_token "$token"; then
            _emit_ambient "oauth_token_invalid" \
                ",\"reason\":\"validation_failed\",\"platform\":\"linux\",\"prev_age_seconds\":${prev_age}"
            echo "[oauth-refresh] WARN(linux): new token failed validation; keeping existing $TOKEN_FILE" >&2
            return 1
        fi
    fi

    # Always rewrite to refresh mtime (the freshness heuristic) even when unchanged.
    _publish_token_verified "$token" \
        "$(printf '{"token":"%s","written_at":"%s","source":"systemd-refresher-linux"}' "$token" "$(_ts)")" \
        "$prev_age" || return 1

    _emit_ambient "oauth_token_refreshed" \
        ",\"source\":\"systemd-refresher-linux\",\"prev_age_seconds\":${prev_age},\"new_age_seconds\":0,\"token_len\":${#token}"
    echo "[oauth-refresh] OK(linux): refreshed $TOKEN_FILE mtime (prev_age=${prev_age}s, token_len=${#token})"

    # CREDIBLE-1702: also heal providers.env itself — the file organs actually
    # source. Non-fatal: a providers.env sync failure never fails the tick that
    # just successfully refreshed oauth-token.json.
    cmd_sync_providers_env || true
}

cmd_refresh_once() {
    local prev_age
    prev_age="$(_age_seconds "$TOKEN_FILE")"

    # RESILIENT-410 (AC-C): platform dispatch. macOS re-extracts the rotating
    # keychain access token below; Linux has no keychain, so it re-publishes the
    # LONG-LIVED setup-token from the launch env / providers.env to keep the
    # freshness heuristic (mtime) green and workers re-reading a fresh file.
    local _plat
    _plat="${CHUMP_OAUTH_PLATFORM_OVERRIDE:-$(uname -s)}"
    if [[ "$_plat" != "Darwin" ]]; then
        cmd_refresh_once_linux
        return $?
    fi

    # RESILIENT-115 (2026-06-05): if operator is on api-key auth, OAuth refresh
    # is irrelevant — skip cleanly with an informational event, NOT a
    # failure event. Pre-fix, this daemon spammed oauth_token_refresh_failed
    # every 5 min for 17h+ on operators using ANTHROPIC_API_KEY, which
    # farmer.sh tripped on as AUTH_DEAD (~1.1 false-positive pages/min).
    # Two short-circuit conditions:
    #   (1) CHUMP_AUTH_MODE explicitly api-key
    #   (2) auto-mode + ANTHROPIC_API_KEY non-empty (the auto-mode preference)
    # In either case the OAuth path is dormant by design; this daemon should
    # honor that. Operator can force-run via CHUMP_OAUTH_FORCE_REFRESH=1.
    #
    # Launchd plists use `bash -lc` which sources login rc, but operator's
    # `.env` isn't guaranteed to be auto-sourced. Read ANTHROPIC_API_KEY
    # explicitly from $REPO_ROOT/.env if it's not already in env. Safe parse:
    # match the exact key, strip quotes, do NOT eval arbitrary content.
    if [[ -z "${ANTHROPIC_API_KEY:-}" && -f "$REPO_ROOT/.env" ]]; then
        local _api_key
        _api_key="$(grep -E '^ANTHROPIC_API_KEY=' "$REPO_ROOT/.env" 2>/dev/null \
                  | head -1 | cut -d= -f2- \
                  | sed 's/^"//;s/"$//;s/^'"'"'//;s/'"'"'$//')"
        [[ -n "$_api_key" ]] && export ANTHROPIC_API_KEY="$_api_key"
    fi
    local auth_mode="${CHUMP_AUTH_MODE:-auto}"
    if [[ "${CHUMP_OAUTH_FORCE_REFRESH:-0}" != "1" ]]; then
        if [[ "$auth_mode" == "api-key" ]]; then
            _emit_ambient "oauth_refresh_not_applicable" \
                ",\"reason\":\"auth_mode_api_key\",\"prev_age_seconds\":${prev_age}"
            return 0
        fi
        if [[ "$auth_mode" == "auto" && -n "${ANTHROPIC_API_KEY:-}" ]]; then
            _emit_ambient "oauth_refresh_not_applicable" \
                ",\"reason\":\"auto_mode_with_api_key_present\",\"prev_age_seconds\":${prev_age}"
            return 0
        fi
    fi

    # RESILIENT-1566: a stable setup-token on disk wins over the expiring keychain token.
    if _pinned_stable_token; then
        local _st; _st="$(_current_token)"
        _publish_token_verified "$_st" \
            "$(printf '{"token":"%s","written_at":"%s","source":"setup-token-pinned"}' "$_st" "$(_ts)")" \
            "$prev_age" || return 1
        _emit_ambient "oauth_refresh_not_applicable" \
            ",\"reason\":\"stable_setup_token_pinned\",\"prev_age_seconds\":${prev_age}"
        echo "[oauth-refresh] PINNED: stable setup-token kept; keychain token ignored"
        return 0
    fi

    # 1. Extract the credential blob from keychain
    local blob
    if ! blob="$(security find-generic-password -w -a "$(whoami)" -s "$KEYCHAIN_SERVICE" 2>&1)"; then
        # Try without -a fallback (some installs don't scope by account)
        if ! blob="$(security find-generic-password -w -s "$KEYCHAIN_SERVICE" 2>&1)"; then
            _emit_ambient "oauth_token_refresh_failed" \
                ",\"reason\":\"keychain_miss\",\"service\":\"${KEYCHAIN_SERVICE}\",\"prev_age_seconds\":${prev_age}"
            echo "[oauth-refresh] FAIL: keychain entry '$KEYCHAIN_SERVICE' not found" >&2
            return 1
        fi
    fi

    # 2. Parse JSON, pull claudeAiOauth.accessToken + claudeAiOauth.expiresAt
    # (RESILIENT-056: expires_at is captured alongside the token so downstream
    # watchdogs can flag a token as stale from its own claimed expiry, not
    # just from file mtime.)
    local parsed token expires_at
    parsed="$(printf '%s' "$blob" | python3 -c '
import json, sys
try:
    d = json.loads(sys.stdin.read())
    oauth = d.get("claudeAiOauth", {})
    t = oauth.get("accessToken", "")
    exp = oauth.get("expiresAt", "")
    if t:
        print(f"{t}\t{exp}")
        sys.exit(0)
    sys.exit(2)
except Exception:
    sys.exit(3)
' 2>/dev/null)" || {
        _emit_ambient "oauth_token_refresh_failed" \
            ",\"reason\":\"json_parse_or_missing_field\",\"prev_age_seconds\":${prev_age}"
        echo "[oauth-refresh] FAIL: keychain blob missing claudeAiOauth.accessToken" >&2
        return 1
    }
    token="${parsed%%$'\t'*}"
    expires_at="${parsed#*$'\t'}"

    if [[ -z "$token" ]]; then
        _emit_ambient "oauth_token_refresh_failed" \
            ",\"reason\":\"empty_access_token\",\"prev_age_seconds\":${prev_age}"
        echo "[oauth-refresh] FAIL: claudeAiOauth.accessToken empty" >&2
        return 1
    fi

    # 3. Rotation-safe hash compare (AC3): skip the rewrite + ambient emit
    # entirely when the extracted token is identical to what's already on
    # disk. Avoids a kind=oauth_token_refreshed line every 5 min forever.
    local _new_hash _cur_hash
    _new_hash="$(_token_hash "$token")"
    _cur_hash="$(_token_hash "$(_current_token)")"
    if [[ -n "$_cur_hash" && "$_new_hash" == "$_cur_hash" ]]; then
        echo "[oauth-refresh] SKIP: token unchanged (prev_age=${prev_age}s)"
        return 0
    fi

    # 4. Validate before write (AC4): a corrupt/expired keychain blob must
    # never clobber a still-good token file. On failure, leave the old file
    # in place and emit a distinct warning event.
    if ! _validate_token "$token"; then
        _emit_ambient "oauth_token_invalid" \
            ",\"reason\":\"validation_failed\",\"prev_age_seconds\":${prev_age}"
        echo "[oauth-refresh] WARN: freshly-extracted token failed validation; keeping existing $TOKEN_FILE (prev_age=${prev_age}s)" >&2
        return 1
    fi

    # 5. Atomic write + post-write probe/rollback
    _publish_token_verified "$token" \
        "$(printf '{"token":"%s","written_at":"%s","source":"launchd-refresher","expires_at":"%s"}' "$token" "$(_ts)" "$expires_at")" \
        "$prev_age" || return 1

    _emit_ambient "oauth_token_refreshed" \
        ",\"source\":\"launchd-refresher\",\"prev_age_seconds\":${prev_age},\"new_age_seconds\":0,\"token_len\":${#token}"
    echo "[oauth-refresh] OK: wrote $TOKEN_FILE (prev_age=${prev_age}s, token_len=${#token})"
}

cmd_loop() {
    echo "[oauth-refresh] starting loop interval=${INTERVAL_S}s token_file=$TOKEN_FILE keychain=$KEYCHAIN_SERVICE"
    while true; do
        cmd_refresh_once || true   # never exit on a single failure; daemon stays alive
        sleep "$INTERVAL_S"
    done
}

# ── CREDIBLE-1702: providers.env sync ────────────────────────────────────────
# The organs source providers.env (EnvironmentFile= / `set -a; source …`), NOT
# oauth-token.json directly — so a providers.env whose CLAUDE_CODE_OAUTH_TOKEN
# had gone stale (401) kept organs dead even while oauth-token.json held a
# perfectly valid token (auth-status.sh now probes providers.env itself, see
# CREDIBLE-1702 AC1). This closes the write side: when providers.env's own
# token fails validation, copy in a VALIDATED replacement from
# ~/.chump/oauth-token.json or ~/.claude/.credentials.json so organs recover
# without a human editing providers.env by hand.
PROVIDERS_ENV_FILE="${CHUMP_PROVIDERS_ENV:-${HOME}/.chump/providers.env}"
CREDENTIALS_JSON_FILE="${CHUMP_CREDENTIALS_JSON_FILE:-${HOME}/.claude/.credentials.json}"

# Current CLAUDE_CODE_OAUTH_TOKEN= value in providers.env, or empty.
_providers_env_token() {
    [[ -f "$PROVIDERS_ENV_FILE" ]] || return 0
    grep -E '^CLAUDE_CODE_OAUTH_TOKEN=' "$PROVIDERS_ENV_FILE" 2>/dev/null | head -1 \
        | cut -d= -f2- | sed 's/^"//;s/"$//;s/^'"'"'//;s/'"'"'$//'
}

# The subscription OAuth access token from ~/.claude/.credentials.json
# (`claude -p`'s own on-disk credential store), or empty if absent/unparseable.
_credentials_json_token() {
    [[ -f "$CREDENTIALS_JSON_FILE" ]] || return 0
    python3 -c "
import json
try:
    d = json.load(open('$CREDENTIALS_JSON_FILE'))
    print(d.get('claudeAiOauth', {}).get('accessToken', ''))
except Exception:
    pass
" 2>/dev/null
}

# Atomically set (or add) CLAUDE_CODE_OAUTH_TOKEN= in providers.env, preserving
# every other line. Creates the file (mode 600) if it does not exist yet.
_write_providers_env_token() {
    local token="$1" tmp
    mkdir -p "$(dirname "$PROVIDERS_ENV_FILE")" 2>/dev/null
    chmod 700 "$(dirname "$PROVIDERS_ENV_FILE")" 2>/dev/null || true
    tmp="${PROVIDERS_ENV_FILE}.tmp.$$"
    if [[ -f "$PROVIDERS_ENV_FILE" ]]; then
        grep -vE '^CLAUDE_CODE_OAUTH_TOKEN=' "$PROVIDERS_ENV_FILE" > "$tmp" 2>/dev/null || : > "$tmp"
    else
        : > "$tmp"
    fi
    printf 'CLAUDE_CODE_OAUTH_TOKEN=%s\n' "$token" >> "$tmp"
    chmod 600 "$tmp"
    mv "$tmp" "$PROVIDERS_ENV_FILE"
}

# cmd_sync_providers_env — refresh-once's providers.env counterpart.
#   * providers.env absent, or its token already validates -> no-op (quiet).
#   * providers.env's token fails validation -> try oauth-token.json's token,
#     then ~/.claude/.credentials.json's accessToken, as replacements. The
#     FIRST candidate that validates is written; emits oauth_token_refreshed.
#   * no candidate validates -> providers.env is left untouched (never clobber
#     a readable file with an equally-dead token); emits oauth_token_invalid.
cmd_sync_providers_env() {
    if [[ ! -f "$PROVIDERS_ENV_FILE" ]]; then
        echo "[oauth-refresh] SKIP(providers-env-sync): $PROVIDERS_ENV_FILE does not exist"
        return 0
    fi
    local pe_tok; pe_tok="$(_providers_env_token)"
    if [[ -n "$pe_tok" ]] && _validate_token "$pe_tok"; then
        echo "[oauth-refresh] SKIP(providers-env-sync): providers.env token already valid"
        return 0
    fi

    local candidate cand_source
    for cand_source in oauth-token.json credentials.json; do
        case "$cand_source" in
            oauth-token.json)  candidate="$(_current_token)" ;;
            credentials.json)  candidate="$(_credentials_json_token)" ;;
        esac
        [[ -n "$candidate" && "$candidate" != "$pe_tok" ]] || continue
        if _validate_token "$candidate"; then
            _write_providers_env_token "$candidate"
            _emit_ambient "oauth_token_refreshed" \
                ",\"source\":\"providers-env-sync\",\"replacement_source\":\"${cand_source}\",\"token_len\":${#candidate}"
            echo "[oauth-refresh] OK(providers-env-sync): providers.env token replaced from $cand_source"
            return 0
        fi
    done

    _emit_ambient "oauth_token_invalid" \
        ",\"source\":\"providers-env-sync\",\"reason\":\"providers_env_token_dead_no_valid_replacement\""
    echo "[oauth-refresh] WARN(providers-env-sync): providers.env token is invalid and no valid replacement was found (oauth-token.json / .credentials.json); leaving providers.env untouched" >&2
    return 1
}

CMD="${1:-refresh-once}"
shift || true
case "$CMD" in
    refresh-once)          cmd_refresh_once "$@" ;;
    loop)                  cmd_loop "$@" ;;
    sync-providers-env)    cmd_sync_providers_env "$@" ;;
    *)
        echo "Usage: $(basename "$0") {refresh-once|loop|sync-providers-env}" >&2
        echo "  Env: CHUMP_OAUTH_REFRESH_INTERVAL_S=300  CHUMP_OAUTH_TOKEN_FILE=~/.chump/oauth-token.json" >&2
        echo "       CHUMP_OAUTH_KEYCHAIN_SERVICE='Claude Code-credentials'  CHUMP_AMBIENT_LOG=...ambient.jsonl" >&2
        echo "       CHUMP_PROVIDERS_ENV=~/.chump/providers.env  CHUMP_CREDENTIALS_JSON_FILE=~/.claude/.credentials.json" >&2
        exit 1
        ;;
esac
