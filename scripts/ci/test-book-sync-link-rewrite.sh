#!/usr/bin/env bash
# ZERO-WASTE-159: runs the REAL scripts/dev/sync-book-from-docs.sh in a sandbox
# repo and pins its four link-rewrite rules plus the python3 guard.
#
#   1. a relative link to another synced doc becomes a link to that chapter
#   2. a relative link to any other existing repo file becomes a GitHub blob URL
#   3. a relative link to a missing file is left untouched (link checker still sees it)
#   4. running the script twice is a no-op (idempotent); links with a scheme are skipped
#   5. without python3 on PATH the script exits 2 and leaves book/src unchanged
#
# Depth: happy-path + the five rule branches on a synthetic tree. Gaps: anchors
# and fenced-code links are not asserted; the real docs/ tree is not exercised.
set -euo pipefail
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SCRIPT="$REPO_ROOT/scripts/dev/sync-book-from-docs.sh"
[[ -f "$SCRIPT" ]] || { echo "[FAIL] missing $SCRIPT" >&2; exit 1; }

SANDBOX=$(mktemp -d); trap 'rm -rf "$SANDBOX"' EXIT
ok()   { echo "  [ok] $*"; }
fail() { echo "  [FAIL] $*" >&2; exit 1; }

# The script hard-codes its source list, so the sandbox provides every source it
# copies (empty is fine) and puts the probes in two that link to each other.
mkdir -p "$SANDBOX"/{book/src,docs/briefs,docs/process,docs/operations,docs/architecture,docs/strategy,docs/research,docs/api,scripts/dev}
for f in docs/briefs/CHUMP_PROJECT_BRIEF.md docs/architecture/RUST_INFRASTRUCTURE.md docs/operations/METRICS.md \
         docs/strategy/CHUMP_TO_CHAMP.md docs/ROADMAP.md docs/research/consciousness-framework-paper.md \
         docs/research/RESEARCH_COMMUNITY.md docs/process/RESEARCH_INTEGRITY.md docs/operations/OOPS.md; do
    echo "# $(basename "$f")" > "$SANDBOX/$f"
done
echo "# api" > "$SANDBOX/docs/api/WEB_API_REFERENCE.md"
cat > "$SANDBOX/docs/operations/OPERATIONS.md" <<'MD'
# Ops
See [golden path](../process/EXTERNAL_GOLDEN_PATH.md#setup) and [api](../api/WEB_API_REFERENCE.md).
Missing: [gone](../GONE.md). External: [gh](https://example.com/x.md) and [anchor](#ops).
MD
cat > "$SANDBOX/docs/process/EXTERNAL_GOLDEN_PATH.md" <<'MD'
# Golden
Back to [ops](../operations/OPERATIONS.md).
MD
cp "$SCRIPT" "$SANDBOX/scripts/dev/sync-book-from-docs.sh"

bash "$SANDBOX/scripts/dev/sync-book-from-docs.sh"
OPS="$SANDBOX/book/src/operations.md"; GS="$SANDBOX/book/src/getting-started.md"
[[ -f "$OPS" && -f "$GS" ]] || fail "chapters not produced"

grep -q '](getting-started.md#setup)' "$OPS" || fail "rule 1: synced-doc link not rewritten to chapter (anchor kept)"
grep -q '](operations.md)' "$GS" || fail "rule 1: reverse chapter link not rewritten"
ok "rule 1: synced-doc links become chapter links"

grep -q '](https://github.com/repairman29/chump/blob/main/docs/api/WEB_API_REFERENCE.md)' "$OPS" || fail "rule 2: existing repo file not rewritten to blob URL"
ok "rule 2: other existing files become blob URLs"

grep -q '](../GONE.md)' "$OPS" || fail "rule 3: missing target was rewritten (must stay for the link checker)"
ok "rule 3: missing targets left untouched"

grep -q '](https://example.com/x.md)' "$OPS" && grep -q '](#ops)' "$OPS" || fail "rule 4: scheme/anchor links altered"
before=$(cat "$OPS" "$GS" | shasum); bash "$SANDBOX/scripts/dev/sync-book-from-docs.sh"; after=$(cat "$OPS" "$GS" | shasum)
[[ "$before" == "$after" ]] || fail "rule 4: second run changed output (not idempotent)"
ok "rule 4: idempotent; scheme and anchor links untouched"

snap=$(cat "$OPS" | shasum)
mkdir -p "$SANDBOX/nopy"; for b in bash cp dirname; do ln -s "$(command -v $b)" "$SANDBOX/nopy/$b"; done
set +e
PATH="$SANDBOX/nopy" "$SANDBOX/nopy/bash" "$SANDBOX/scripts/dev/sync-book-from-docs.sh" 2>"$SANDBOX/err"; rc=$?
set -e
[[ $rc -eq 2 ]] || { cat "$SANDBOX/err" >&2; fail "rule 5: expected exit 2 without python3, got $rc"; }
grep -q 'python3 is required' "$SANDBOX/err" || fail "rule 5: no clear python3 message"
[[ "$(cat "$OPS" | shasum)" == "$snap" ]] || fail "rule 5: book/src changed despite failure"
ok "rule 5: missing python3 → exit 2, clear message, book/src untouched"

echo "PASS: ZERO-WASTE-159 book sync link rewrite"
