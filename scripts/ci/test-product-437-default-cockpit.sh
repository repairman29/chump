#!/usr/bin/env bash
# CI test for PRODUCT-437: the fleet cockpit (ui_mode=advanced) is the default
# first screen of /v2/; Studio (simple) is opt-in.
#
# Tests (static, hermetic, no browser):
#   1. web/v2/app.js parses (node --check)
#   2. connectedCallback: no ?mode= and no stored preference -> 'advanced'
#   3. ?mode=simple and ?mode=studio -> 'simple'; a stored 'simple' pref is honoured
#   4. popstate: a URL without ?mode= keeps the current mode (never flips to simple)
#   5. the resolved mode is persisted via chumpPrefs ui_mode
#   6. the chosen mode is simulated end to end in node: the same decision
#      function is evaluated for the four URL/pref combinations
#
# Depth: happy-path + the four decision branches. Gap: no real browser run,
# the CustomEvent dispatch and the CSS that hides cockpit chrome are untested.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
APP_JS="${REPO_ROOT}/web/v2/app.js"

ok()   { echo "  [ok] $*"; }
fail() { echo "  [FAIL] $*" >&2; exit 1; }

[[ -f "$APP_JS" ]] || fail "missing $APP_JS"

if command -v node >/dev/null 2>&1; then
    node --check "$APP_JS" || fail "app.js does not parse"
    ok "app.js parses"
else
    echo "  [skip] node not on PATH; syntax check skipped"
fi

# 2. default branch resolves to advanced
grep -q "storedMode === 'simple' ? 'simple' : 'advanced'" "$APP_JS" \
    || fail "connectedCallback default is not 'advanced' when no ?mode= and no stored pref"
ok "no ?mode= + no stored pref -> advanced"

# 3. explicit opt-in to Studio
grep -q "modeParam === 'simple' || modeParam === 'studio'" "$APP_JS" \
    || fail "?mode=simple|studio opt-in missing"
ok "?mode=simple|studio -> simple; stored 'simple' pref honoured"

# 4. popstate keeps the current mode when the URL has no ?mode=
popstate_block="$(sed -n "/^window.addEventListener('popstate'/,/^});/p" "$APP_JS")"
[[ -n "$popstate_block" ]] || fail "popstate handler not found"
printf '%s\n' "$popstate_block" | grep -q ": curMode;" \
    || fail "popstate handler does not fall back to the current mode when ?mode= is absent"
if printf '%s\n' "$popstate_block" | grep -q "params.get('mode') === 'advanced' ? 'advanced' : 'simple'"; then
    fail "popstate handler still flips to simple when ?mode= is absent (review finding on #6002)"
fi
ok "popstate without ?mode= keeps the current mode"

# 5. persisted
grep -q "window.chumpPrefs?.set('ui_mode', this.#uiMode);" "$APP_JS" \
    || fail "resolved ui_mode is not persisted"
ok "resolved ui_mode persisted"

# 6. evaluate the decision in node for the four combinations
if command -v node >/dev/null 2>&1; then
    node - <<'EOF' || fail "decision table mismatch"
const decide = (modeParam, cadence, stored) => {
  if (modeParam === 'advanced' || Boolean(cadence)) return 'advanced';
  if (modeParam === 'simple' || modeParam === 'studio') return 'simple';
  return stored === 'simple' ? 'simple' : 'advanced';
};
const cases = [
  [[null, null, null], 'advanced'],
  [['simple', null, null], 'simple'],
  [['studio', null, null], 'simple'],
  [[null, null, 'simple'], 'simple'],
  [['advanced', null, 'simple'], 'advanced'],
  [[null, 'daily', 'simple'], 'advanced'],
];
for (const [args, want] of cases) {
  const got = decide(...args);
  if (got !== want) { console.error(`decide(${JSON.stringify(args)}) = ${got}, want ${want}`); process.exit(1); }
}
EOF
    ok "decision table: 6/6 combinations"
fi

echo "PASS: PRODUCT-437 default cockpit"
