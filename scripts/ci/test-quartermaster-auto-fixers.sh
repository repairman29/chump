#!/usr/bin/env bash
# INFRA-2313 (g): daemon-activator bot-script extraction fallback.
# Drives the REAL scripts/coord/daemon-activator-loop.sh (copied into a sandbox
# repo so REPO_ROOT is the sandbox) in non-dry-run mode with a fake installer
# that exits 2 unless its BOT_SCRIPT exists and is executable (mirrors the
# production installers). Pins:
#   case A: bot script missing locally -> extracted from origin/main, +x,
#           daemon_auto_activated emitted (not daemon_activator_failed)
#   case B: bot script already present locally -> NOT overwritten
# Mutants caught: delete extraction block; break sed regex; drop `! -f` guard;
# chmod +x -> chmod -x.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT

run_case() { # $1=name $2=present(0|1)
    local d="$T/$1"; mkdir -p "$d"; cd "$d"
    git init -q; mkdir -p scripts/setup scripts/coord
    cp "$ROOT/scripts/coord/daemon-activator-loop.sh" scripts/coord/
    printf '#!/usr/bin/env bash\necho origin-bot\n' > scripts/coord/foo-bot.sh
    cat > scripts/setup/install-foo.sh <<'INST'
#!/usr/bin/env bash
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
LABEL="com.chump.foo"
BOT_SCRIPT="$ROOT/scripts/coord/foo-bot.sh"
[[ -x "$BOT_SCRIPT" ]] || { echo "BOT_SCRIPT not found/executable" >&2; exit 2; }
INST
    git add -A; git -c user.email=t@t -c user.name=t commit -qm init
    git update-ref refs/remotes/origin/main HEAD
    if [[ "$2" == 1 ]]; then
        printf '#!/usr/bin/env bash\necho LOCAL-EDIT\n' > scripts/coord/foo-bot.sh
        chmod +x scripts/coord/foo-bot.sh
    else
        rm scripts/coord/foo-bot.sh
    fi
    printf 'scripts/setup/install-foo.sh\n' > "$d/changed.txt"
    printf '#!/usr/bin/env bash\nexit 0\n' > "$d/lctl"; chmod +x "$d/lctl"
    CHUMP_DAEMON_ACTIVATOR_GIT_LOG="$d/changed.txt" \
    CHUMP_DAEMON_ACTIVATOR_LAUNCHCTL_CMD="$d/lctl" \
    CHUMP_DAEMON_ACTIVATOR_AMBIENT_FILE="$d/ambient.jsonl" \
    CHUMP_DAEMON_ACTIVATOR_STATE_FILE="$d/state.json" \
    CHUMP_DAEMON_ACTIVATOR_DRY_RUN=0 \
        bash scripts/coord/daemon-activator-loop.sh >"$d/out.log" 2>&1 || true
}

run_case A 0
cd "$T/A"
grep -q '"kind":"daemon_auto_activated"' ambient.jsonl 2>/dev/null \
    || { echo "FAIL A: no daemon_auto_activated"; cat out.log; exit 1; }
! grep -q 'daemon_activator_failed' ambient.jsonl \
    || { echo "FAIL A: activator failed"; exit 1; }
[[ -x scripts/coord/foo-bot.sh ]] || { echo "FAIL A: bot script not extracted +x"; exit 1; }
grep -q 'origin-bot' scripts/coord/foo-bot.sh || { echo "FAIL A: wrong content"; exit 1; }

run_case B 1
cd "$T/B"
grep -q 'LOCAL-EDIT' scripts/coord/foo-bot.sh \
    || { echo "FAIL B: existing local bot script was overwritten"; exit 1; }
grep -q '"kind":"daemon_auto_activated"' ambient.jsonl \
    || { echo "FAIL B: not activated"; cat out.log; exit 1; }
echo "PASS: test-quartermaster-auto-fixers (g)"
