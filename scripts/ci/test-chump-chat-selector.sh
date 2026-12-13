#!/usr/bin/env bash
# INFRA-1433 AC4: assert the Selenium selector(s) in e2e-tauri/run.mjs for the
# chat surface point at a custom element actually defined in web/v2/.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
RUN="$ROOT/e2e-tauri/run.mjs"
[ -f "$RUN" ] || { echo "FAIL: $RUN missing"; exit 1; }
sels=$(grep -oE "By\.css\('[a-z]+-[a-z0-9-]+'\)" "$RUN" | sed -E "s/By\.css\('([^']+)'\)/\1/" | sort -u)
[ -n "$sels" ] || { echo "FAIL: no custom-element By.css selectors found in run.mjs"; exit 1; }
rc=0
for s in $sels; do
  if grep -rqE "customElements\.define\(\s*['\"]$s['\"]" "$ROOT/web/v2/"; then
    echo "ok: <$s> defined in web/v2/"
  else
    echo "FAIL: e2e selector '$s' has no customElements.define in web/v2/"; rc=1
  fi
done
grep -q "By.css('chump-chat')" "$RUN" || { echo "FAIL: run.mjs no longer waits on chump-chat"; rc=1; }
exit $rc
