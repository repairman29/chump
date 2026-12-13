#!/usr/bin/env bash
# INFRA-2313 (g): daemon-activator bot-script extraction fallback.
# Verifies the BOT_SCRIPT parse + git-show extraction logic used by
# scripts/coord/daemon-activator-loop.sh when only the installer exists locally.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
grep -q 'INFRA-2313' "$ROOT/scripts/coord/daemon-activator-loop.sh" || { echo "FAIL: fallback missing"; exit 1; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
cd "$T"; git init -q; mkdir -p scripts/setup scripts/coord
printf '#!/usr/bin/env bash\necho bot\n' > scripts/coord/foo-bot.sh
printf '#!/usr/bin/env bash\nROOT="x"\nBOT_SCRIPT="$ROOT/scripts/coord/foo-bot.sh"\n' > scripts/setup/install-foo.sh
git add -A; git -c user.email=t@t -c user.name=t commit -qm init; git update-ref refs/remotes/origin/main HEAD
rm scripts/coord/foo-bot.sh
bot_rel="$(grep -m1 -E '^BOT_SCRIPT=' scripts/setup/install-foo.sh | sed -E 's#^BOT_SCRIPT="?\$(\{ROOT\}|ROOT)/([^"]+)"?.*#\2#')"
[[ "$bot_rel" == "scripts/coord/foo-bot.sh" ]] || { echo "FAIL: parse got '$bot_rel'"; exit 1; }
git show "origin/main:$bot_rel" > "$bot_rel"; chmod +x "$bot_rel"
[[ -x "$bot_rel" ]] || { echo "FAIL: not extracted"; exit 1; }
echo "PASS: test-quartermaster-auto-fixers (g)"
