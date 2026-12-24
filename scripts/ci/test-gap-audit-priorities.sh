#!/usr/bin/env bash
# test-gap-audit-priorities.sh — CREDIBLE-095
# Exercises the phantom_ref_allowlist frontmatter directive in
# `chump gap audit-priorities --json`: allowlist hit => 0 phantom refs,
# allowlist miss (no directive) => phantom refs reported.
set -euo pipefail

# INFRA-9823: isolate from fleet canonical gap/store server env vars
unset CHUMP_GAP_SERVER CHUMP_GAP_SERVER_MODE CHUMP_GAP_API_URL CHUMP_STORE_API_URL \
    CHUMP_GAP_URL CHUMP_STORE_BACKEND CHUMP_TEAM_URL CHUMP_STORE_SHADOW
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
CHUMP="${CHUMP_BIN:-$(command -v chump || true)}"
[[ -x "$CHUMP" ]] || { echo "SKIP: no chump binary"; exit 0; }

TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/docs/process" "$TMP/docs/gaps"
run() { (cd "$TMP" && CHUMP_REPO="$TMP" "$CHUMP" gap audit-priorities --json 2>/dev/null || true) \
  | grep -o '"phantom_doc_refs": *[0-9]*' | head -1 | grep -o '[0-9]*$'; }

# Miss: no allowlist -> phantoms reported.
printf -- '---\ndoc_tag: canonical\n---\nSee EVAL-010 and EVAL-029.\n' > "$TMP/docs/process/RESEARCH_INTEGRITY.md"
n=$(run); [[ -n "$n" && "$n" -ge 1 ]] || { echo "FAIL: expected phantoms without allowlist, got '${n:-none}'"; exit 1; }
echo "ok: allowlist miss reports $n phantom refs"

# Hit: allowlist declared -> 0.
printf -- '---\ndoc_tag: canonical\nphantom_ref_allowlist: [EVAL-*, RESEARCH-*]\n---\nSee EVAL-010 and EVAL-029.\n' > "$TMP/docs/process/RESEARCH_INTEGRITY.md"
n=$(run); [[ "$n" == "0" ]] || { echo "FAIL: expected 0 phantoms with allowlist, got '${n:-none}'"; exit 1; }
echo "ok: allowlist hit reports 0 phantom refs"

# Real doc declares the allowlist.
grep -q '^phantom_ref_allowlist: \[EVAL-\*, RESEARCH-\*\]' "$REPO_ROOT/docs/process/RESEARCH_INTEGRITY.md" \
  || { echo "FAIL: RESEARCH_INTEGRITY.md missing allowlist"; exit 1; }
echo "ok: doc frontmatter declares allowlist"
