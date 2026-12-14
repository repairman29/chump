#!/usr/bin/env bash
# INFRA-9728: pr-hygiene-unhold.sh removes review-held only from stale CLEAN
# MERGEABLE undecided PRs; protected/young/dirty PRs are untouched.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin"
cat > "$T/bin/gh" <<'GH'
#!/usr/bin/env bash
if [[ "$1 $2" == "pr list" ]]; then cat "$GH_FIXTURE"; exit 0; fi
if [[ "$1 $2" == "pr edit" ]]; then echo "$3" >> "$GH_EDITS"; exit 0; fi
exit 1
GH
chmod +x "$T/bin/gh"
L='[{"name":"review-held"}]'
cat > "$T/fx.json" <<JSON
[{"number":1,"labels":$L,"mergeStateStatus":"CLEAN","mergeable":"MERGEABLE","reviewDecision":"","updatedAt":"2026-12-14T00:00:00Z"},
 {"number":2,"labels":$L,"mergeStateStatus":"DIRTY","mergeable":"CONFLICTING","reviewDecision":"","updatedAt":"2026-12-14T00:00:00Z"},
 {"number":3,"labels":$L,"mergeStateStatus":"CLEAN","mergeable":"MERGEABLE","reviewDecision":"","updatedAt":"2026-12-14T01:50:00Z"},
 {"number":4,"labels":[{"name":"review-held"},{"name":"needs-human"}],"mergeStateStatus":"CLEAN","mergeable":"MERGEABLE","reviewDecision":"","updatedAt":"2026-12-14T00:00:00Z"},
 {"number":5,"labels":$L,"mergeStateStatus":"CLEAN","mergeable":"MERGEABLE","reviewDecision":"CHANGES_REQUESTED","updatedAt":"2026-12-14T00:00:00Z"}]
JSON
export PATH="$T/bin:$PATH" GH_FIXTURE="$T/fx.json" GH_EDITS="$T/edits" CHUMP_AMBIENT_LOG="$T/amb.jsonl"
export CHUMP_UNHOLD_NOW_EPOCH="$(date -u -d 2026-12-14T02:00:00Z +%s)"
: > "$T/edits"
out="$(bash "$ROOT/scripts/coord/pr-hygiene-unhold.sh")"
[[ -z "$(cat "$T/edits")" ]] || { echo "FAIL: dry-run edited"; exit 1; }
grep -q "#1:" <<<"$out" || { echo "FAIL: PR1 not targeted"; exit 1; }
bash "$ROOT/scripts/coord/pr-hygiene-unhold.sh" --apply >/dev/null
[[ "$(cat "$T/edits")" == "1" ]] || { echo "FAIL: edits=$(cat "$T/edits")"; exit 1; }
grep -q '"kind":"pr_hygiene_unheld","pr":1' "$T/amb.jsonl" || { echo "FAIL: no ambient event"; exit 1; }
echo "PASS: test-infra-9728-pr-hygiene-unhold"
