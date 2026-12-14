#!/usr/bin/env bash
# INFRA-7757: user-scope rewrite strips User=/Group= and swaps WantedBy to default.target.
set -euo pipefail
cd "$(dirname "$0")/../.."
. scripts/ops/lib/organ-unit-install-lib.sh
t="$(mktemp -d)"; trap 'rm -rf "$t"' EXIT
printf '[Service]\nGroup=wheel\nExecStart=/bin/true\n[Install]\nWantedBy=multi-user.target\n' > "$t/a.service"
organ_unit_host_rewrite "$t/a.service" "$t/u.service" me "$t/home" 0 "$t/home/repo" user
grep -q '^WantedBy=default.target' "$t/u.service" || { echo FAIL wantedby; exit 1; }
! grep -qE '^(User|Group)=' "$t/u.service" || { echo FAIL user; exit 1; }
organ_unit_host_rewrite "$t/a.service" "$t/s.service" me "$t/home" 0 "$t/home/repo" system
grep -q '^WantedBy=multi-user.target' "$t/s.service" || { echo FAIL system; exit 1; }

# svc_status gate (chump-node-install.sh): non-root systemd -> `systemctl --user`, root -> plain.
f="scripts/setup/chump-node-install.sh"
{ sed -n '/^sd_user_scope()/,/^sd_ctl()/p' "$f"; sed -n '/^svc_status()/,/^}/p' "$f"; } > "$t/fn.sh"
grep -q svc_status "$t/fn.sh" || { echo FAIL extract; exit 1; }
mkdir -p "$t/bin"
cat > "$t/bin/systemctl" <<'S'
#!/usr/bin/env bash
if [ "$1" = --user ]; then echo "user $*" >> "$STUB_LOG"; echo "${STUB_USER_STATE:-inactive}"
else echo "sys $*" >> "$STUB_LOG"; echo "${STUB_SYS_STATE:-inactive}"; fi
S
cat > "$t/bin/id" <<'S'
#!/usr/bin/env bash
echo "${STUB_UID:-1000}"
S
chmod +x "$t/bin/"*
chk() { # uid user_state sys_state expect label
  : > "$t/log"
  got="$(PATH="$t/bin:$PATH" STUB_LOG="$t/log" STUB_UID="$1" STUB_USER_STATE="$2" STUB_SYS_STATE="$3" \
    bash -c 'SUPERVISOR=systemd; . "$1"; svc_status foo' _ "$t/fn.sh")"
  [ "$got" = "$4" ] || { echo "FAIL svc_status $5: got=$got"; exit 1; }
}
chk 1000 active inactive up nonroot-uses-user-manager
chk 1000 inactive active down nonroot-ignores-system-manager
grep -q '^user --user is-active chump-foo' "$t/log" || { echo FAIL nonroot-call; exit 1; }
chk 0 inactive active up root-uses-system-manager
chk 0 active inactive down root-ignores-user-manager
grep -q '^sys is-active chump-foo' "$t/log" || { echo FAIL root-call; exit 1; }

# _KEEP_ROOT gate in place_role_unit_files: non-root must skip BOTH deploy units, still place others.
sed -n '/^      if \[ -n "\${_KEEP_ROOT\[\$f\]:-}" \]; then/,/^      fi$/p' "$f" > "$t/keep.sh"
grep -q 'id -u' "$t/keep.sh" || { echo FAIL keep-extract; exit 1; }
keepchk() { # uid expected-placed
  got="$(PATH="$t/bin:$PATH" STUB_UID="$1" bash -c '
    info() { :; }
    declare -A _KEEP_ROOT=( [chump-organ-deploy.service]=1 [chump-organ-deploy.timer]=1 )
    placed=()
    for f in chump-organ-deploy.service chump-organ-deploy.timer chump-other.service; do
      keep=0
      . "$1"
      placed+=("$f:$keep")
    done
    echo "${placed[*]}"' _ "$t/keep.sh")"
  [ "$got" = "$2" ] || { echo "FAIL keep-root uid=$1: got=$got"; exit 1; }
}
keepchk 1000 "chump-other.service:0"
keepchk 0 "chump-organ-deploy.service:1 chump-organ-deploy.timer:1 chump-other.service:0"
echo PASS
