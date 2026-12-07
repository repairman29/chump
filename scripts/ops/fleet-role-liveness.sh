#!/usr/bin/env bash
# scripts/ops/fleet-role-liveness.sh — RESILIENT-2240 (AC1)
#
# Fails LOUD when any organ-manifest role has ZERO live nodes. 2026-12-07: the
# only brain node (cuphead) sat offline 38 days; every brain organ is homed
# there and the role-scoped reconciler (correctly) reaps brain organs from the
# muscle node, so nothing ran pr-lander/pr-approval/integrator — and nothing
# alarmed. This closes that silence.
#
# A role R is DEAD when it has >=1 `role=R home=<node>` line in the manifest
# and NO such home node is live per `tailscale status` (node present and not
# marked "offline"). The local node (--self NAME, default hostname) is always
# live. Roles without any home= are not checkable and are ignored.
#
# Exit: 0 all roles live, 1 >=1 role dead (also emits fleet_role_no_live_node
# per dead role + a PAGE via notify-operator), 2 usage/tailscale unavailable.
#
# ENV (test stubs): CHUMP_TAILSCALE_BIN (default tailscale), CHUMP_AMBIENT_LOG,
#   CHUMP_ROLE_LIVENESS_MANIFEST (default organ-manifest.txt), CHUMP_ROLE_LIVENESS_NOTIFY=0
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
MANIFEST="${CHUMP_ROLE_LIVENESS_MANIFEST:-$SCRIPT_DIR/organ-manifest.txt}"
TS_BIN="${CHUMP_TAILSCALE_BIN:-tailscale}"
AMBIENT_LOG="${CHUMP_AMBIENT_LOG:-$REPO_ROOT/.chump-locks/ambient.jsonl}"
SELF="$(hostname 2>/dev/null || echo unknown)"
while [[ $# -gt 0 ]]; do
  case "$1" in
    --self) SELF="$2"; shift ;;
    --manifest) MANIFEST="$2"; shift ;;
    -h|--help) sed -n '2,20p' "$0"; exit 0 ;;
    *) echo "unknown flag: $1" >&2; exit 2 ;;
  esac
  shift
done
[[ -f "$MANIFEST" ]] || { echo "manifest not found: $MANIFEST" >&2; exit 2; }
ts_out="$("$TS_BIN" status 2>/dev/null)" || { echo "fleet-role-liveness: tailscale status unavailable" >&2; exit 2; }
[[ -n "$ts_out" ]] || { echo "fleet-role-liveness: empty tailscale status" >&2; exit 2; }

# node -> live? (tailscale: "<ip> <name> <user> <os> <state...>"; offline lines contain "offline")
node_live() {
  local n="$1"
  [[ "$n" == "$SELF" ]] && return 0
  local line
  line="$(awk -v n="$n" '$2==n {print; exit}' <<<"$ts_out")"
  [[ -n "$line" ]] || return 1
  [[ "$line" == *offline* ]] && return 1
  return 0
}

# role -> space-separated unique home nodes
declare -A HOMES
while IFS= read -r l; do
  [[ "$l" =~ ^[[:space:]]*# ]] && continue
  role="$(grep -oE '(^|[[:space:]])role=[A-Za-z0-9_-]+' <<<"$l" | head -1 | sed 's/.*role=//')"
  home="$(grep -oE '(^|[[:space:]])home=[A-Za-z0-9_.-]+' <<<"$l" | head -1 | sed 's/.*home=//')"
  [[ -n "$role" && -n "$home" ]] || continue
  case " ${HOMES[$role]:-} " in *" $home "*) ;; *) HOMES[$role]="${HOMES[$role]:-} $home" ;; esac
done < "$MANIFEST"

dead=0
for role in "${!HOMES[@]}"; do
  live=0
  for n in ${HOMES[$role]}; do node_live "$n" && { live=1; break; }; done
  if [[ $live -eq 0 ]]; then
    dead=1
    msg="role=$role has ZERO live nodes (homes:${HOMES[$role]} all offline/absent in tailscale status) — its organs run nowhere"
    echo "FLEET-ROLE-DEAD: $msg" >&2
    mkdir -p "$(dirname "$AMBIENT_LOG")" 2>/dev/null || true
    # scanner-anchor: "kind":"fleet_role_no_live_node"
    printf '{"ts":"%s","kind":"fleet_role_no_live_node","severity":"halt","role":"%s","homes":"%s","emitter":"fleet-role-liveness"}\n' \
      "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$role" "${HOMES[$role]# }" >> "$AMBIENT_LOG" 2>/dev/null || true
    notifier="$SCRIPT_DIR/../coord/lib/notify-operator.sh"
    if [[ "${CHUMP_ROLE_LIVENESS_NOTIFY:-1}" != "0" && -f "$notifier" ]]; then
      ( CHUMP_NOTIFY_KIND=fleet_role_no_live_node CHUMP_NOTIFY_SEVERITY=halt \
        bash -c 'source "$1"; notify_operator "$2"' _ "$notifier" "[role-liveness] $msg" ) >/dev/null 2>&1 || true
    fi
  fi
done
[[ $dead -eq 0 ]] && echo "fleet-role-liveness: all manifest roles have a live node"
exit $dead
