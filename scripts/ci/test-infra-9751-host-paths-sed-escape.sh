#!/usr/bin/env bash
# INFRA-9751: chump_render_template's sed fallback must survive a repo root /
# HOME containing the sed delimiter (#), & or backslash ("unknown option to `s'").
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
fail=0

printf 'R=__REPO_ROOT__ H=__HOME__\n' > "$tmp/t.service"
# CHUMP_BIN=/nonexistent forces the sed fallback path.
out="$(HOME='/home/x#y&z' CHUMP_BIN=/nonexistent bash -c '
  source "$1/scripts/lib/host-paths.sh"
  chump_render_template "$2/t.service" "$2/out.service" "/tmp/a#b&c\\d"
  cat "$2/out.service"' _ "$ROOT" "$tmp" 2>&1)"
want='R=/tmp/a#b&c\d H=/home/x#y&z'
[[ "$out" == "$want" ]] || { echo "FAIL: got '$out' want '$want'"; fail=1; }

grep -q '_qt_rr' "$ROOT/scripts/setup/install-queue-tender.sh" || { echo "FAIL install-queue-tender unescaped"; fail=1; }
[[ $fail -eq 0 ]] && echo PASS
exit $fail
