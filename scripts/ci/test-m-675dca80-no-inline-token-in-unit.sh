#!/usr/bin/env bash
# scripts/ci/test-m-675dca80-no-inline-token-in-unit.sh
#
# Node installers must never write a secret inline into a systemd unit: unit
# files are readable by more processes than a mode-600 env file. Renders the
# real install-fleet-server-node.sh with GH_TOKEN set (systemctl/sudo stubbed,
# throwaway HOME), then statically guards every other installer.
# Sibling: install-node-refresh-systemd.sh is rendered by test-infra-8597-*.sh (e).
set -uo pipefail
REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd -P)"
TMP="$(cd "$(mktemp -d)" && pwd -P)"
trap 'rm -rf "$TMP"' EXIT
ok()   { printf 'PASS %s\n' "$*"; }
fail() { printf 'FAIL %s\n' "$*"; exit 1; }

SECRET="fake-token-for-unit-leak-test"
NODE="$TMP/node"; STUB="$TMP/bin"
mkdir -p "$NODE/scripts/ops" "$STUB"
git init -q "$NODE"
# Refresh stub: "installs" a runnable binary so the installer can finish.
cat > "$NODE/scripts/ops/node-refresh-fleet-server.sh" <<'S'
#!/usr/bin/env bash
mkdir -p "$(dirname "$CHUMP_FLEET_SERVER_BIN")"
printf '#!/bin/sh\n' > "$CHUMP_FLEET_SERVER_BIN"; chmod +x "$CHUMP_FLEET_SERVER_BIN"
S
# `systemctl cat` fails = no existing unit; everything else succeeds.
printf '#!/usr/bin/env bash\n[[ " $* " == *" cat "* ]] && exit 1\nexit 0\n' > "$STUB/systemctl"
printf '#!/usr/bin/env bash\nexit 1\n' > "$STUB/sudo"
printf '#!/usr/bin/env bash\nexit 0\n' > "$STUB/loginctl"
chmod +x "$STUB"/*

run_installer() { # $1=home $2=log $3=providers.env
    env -u CHUMP_NODE_DIR -u CHUMP_FLEET_SERVER_BIN -u CHUMP_FLEET_SERVER_UNIT \
        HOME="$1" PATH="$STUB:$PATH" CHUMP_NODE_REPO="$NODE" CHUMP_PROVIDERS_ENV="$3" \
        GH_TOKEN="$SECRET" GITHUB_TOKEN="$SECRET" \
        bash "$REPO_ROOT/scripts/setup/install-fleet-server-node.sh" > "$2" 2>&1
}

# (a) Token in env and in a custom creds file; a leaky unit from an old install exists.
H="$TMP/home"; UNITS="$H/.config/systemd/user"; CREDS="$TMP/creds.env"
SVC="$UNITS/chump-fleet-server-refresh.service"
mkdir -p "$UNITS"
( umask 077; printf 'GH_TOKEN=%s\n' "$SECRET" > "$CREDS" )
printf '[Service]\nEnvironment=GH_TOKEN=%s\n' "$SECRET" > "$SVC"
run_installer "$H" "$TMP/a.log" "$CREDS" || { cat "$TMP/a.log"; fail "(a) installer exited non-zero"; }
[[ -f "$UNITS/chump-fleet-server.service" && -f "$SVC" ]] || fail "(a) units not rendered"
grep -rqF "$SECRET" "$UNITS" && fail "(a) token value written into a unit"
grep -rqE '^Environment="?(GH_TOKEN|GITHUB_TOKEN)=' "$UNITS" && fail "(a) token key written into a unit"
grep -qF "$SECRET" "$TMP/a.log" && fail "(a) token value printed by the installer"
ok "(a) no token in any rendered unit or log; re-install scrubs an old inline token"
grep -qxF "Environment=CHUMP_PROVIDERS_ENV=$CREDS" "$SVC" || fail "(a) refresh unit lacks the creds file path"
grep -q 'WARN: GH_TOKEN is set' "$TMP/a.log" && fail "(a) spurious missing-creds warning"
ok "(a) refresh unit points at the creds file instead"

# (b) Token only in the installing shell: say so, without printing the value.
run_installer "$TMP/home-b" "$TMP/b.log" "$TMP/absent.env" || { cat "$TMP/b.log"; fail "(b) installer exited non-zero"; }
grep -q 'WARN: GH_TOKEN is set' "$TMP/b.log" || fail "(b) no warning when the creds file lacks GH_TOKEN"
grep -rqF "$SECRET" "$TMP/home-b/.config" "$TMP/b.log" && fail "(b) token value leaked"
ok "(b) env-only token warns and is not written"

# (c) No script may interpolate a secret into an Environment= line.
PAT='Environment=["\\]*[A-Z0-9_]*(TOKEN|SECRET|PASSWORD|API_KEY)=["\\]*\$'
printf '%s\n' 'echo "Environment=GH_TOKEN=${GH_TOKEN}"' | grep -qE "$PAT" || fail "(c) guard pattern is inert"
hits="$(grep -rnE "$PAT" "$REPO_ROOT/scripts" --include='*.sh' --exclude="$(basename "$0")" || true)"
[[ -z "$hits" ]] || { printf '%s\n' "$hits"; fail "(c) inline secret in a systemd unit template; use EnvironmentFile= or a creds path"; }
ok "(c) no script templates a secret into Environment="
echo "ALL PASS"
