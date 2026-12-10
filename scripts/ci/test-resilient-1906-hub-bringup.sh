#!/usr/bin/env bash
# RESILIENT-1906: organ-manifest.txt's home=cuphead lines (a box that no
# longer exists) are now home=hub; a role=hub reconcile raises the hub organ
# set on closetjunky (7 GB) in a documented tier order (store, fleet-server,
# worker, review organ, liaison, then the rest), gated tier-by-tier on
# MemAvailable. This test proves: (1) zero home=cuphead lines remain in the
# real manifest, (2) the bring-up tier mapping names the five documented
# organs correctly, (3) the memory floor gates later tiers before earlier
# ones, and (4) `organ-reconcile.sh --check` passes against a role=hub
# fixture manifest under a constrained-memory fixture without false DRIFT on
# memory-deferred tiers.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
LIB="$ROOT/scripts/ops/lib/organ-manifest-lib.sh"
RECONCILE="$ROOT/scripts/ops/organ-reconcile.sh"
# shellcheck disable=SC1090
source "$LIB"

pass=0; fail=0
ok() { echo "  ok: $1"; pass=$((pass + 1)); }
bad() { echo "  FAIL: $1"; fail=$((fail + 1)); }

# ── 1) zero home=cuphead lines remain ────────────────────────────────────────
if grep -qE 'home=cuphead([[:space:]]|$)' "$ROOT/scripts/ops/organ-manifest.txt"; then
  bad "organ-manifest.txt still has a home=cuphead line"
else
  ok "organ-manifest.txt has zero home=cuphead lines"
fi
if grep -qE '^\s*home:\s*cuphead\s*$' "$ROOT/scripts/ops/organ-manifest.yaml"; then
  bad "organ-manifest.yaml still has a home: cuphead line"
else
  ok "organ-manifest.yaml has zero home: cuphead lines"
fi

# ── 2) role=hub maps to the full tag breadth ────────────────────────────────
[[ "$(organ_role_filter_for hub)" == "brain,data,janitor,trust,muscle" ]] \
  && ok "organ_role_filter_for hub -> full role-tag breadth" \
  || bad "organ_role_filter_for hub -> '$(organ_role_filter_for hub)'"

# ── 3) bring-up tier names the five documented organs + "the rest" ─────────
chk_tier() { [[ "$(organ_hub_bringup_tier "$1")" == "$2" ]] && ok "tier($1)=$2" || bad "tier($1) -> $(organ_hub_bringup_tier "$1"), want $2"; }
chk_tier chump-postgrest.service 0
chk_tier chump-backlog-sync-writer.timer 0
chk_tier chump-fleet-server.service 1
chk_tier chump-cj-worker.service 2
chk_tier chump-review-organ.timer 3
chk_tier chump-mutants-organ.service 3
chk_tier chump-github-liaison.timer 4
chk_tier chump-digest.timer 5

# organ_hub_bringup_sort orders a mixed list by tier, stable on ties.
sorted="$(organ_hub_bringup_sort chump-digest.timer chump-github-liaison.timer chump-postgrest.service chump-cj-worker.service | tr '\n' ' ')"
[[ "$sorted" == "chump-postgrest.service chump-cj-worker.service chump-github-liaison.timer chump-digest.timer " ]] \
  && ok "organ_hub_bringup_sort orders store < worker < liaison < rest" \
  || bad "organ_hub_bringup_sort -> '$sorted'"

# ── 4) memory floors step UP by tier (later tiers deferred first) ──────────
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
meminfo() { printf 'MemTotal:       7000000 kB\nMemAvailable:   %d kB\n' "$(( $1 * 1024 ))" > "$T/meminfo"; }

meminfo 2000   # 2 GB available: clears every tier's floor (max 1536 MB)
export CHUMP_ORGAN_RECONCILE_MEMINFO_FILE="$T/meminfo"
all_allowed=1
for t in 0 1 2 3 4 5; do organ_hub_tier_allowed "$t" || all_allowed=0; done
[[ "$all_allowed" == 1 ]] && ok "2 GB available clears all 6 tiers" || bad "2 GB available did not clear all tiers"

meminfo 1024   # 1024 MB: clears tiers 0-3 (floors 256/512/768/1024) but not 4/5 (1280/1536)
organ_hub_tier_allowed 0 && organ_hub_tier_allowed 3 && ok "1024 MB clears store..review-organ tiers" || bad "1024 MB unexpectedly blocked an early tier"
if organ_hub_tier_allowed 4; then bad "1024 MB unexpectedly cleared the liaison tier (floor 1280 MB)"; else ok "1024 MB defers the liaison tier (floor 1280 MB)"; fi
if organ_hub_tier_allowed 5; then bad "1024 MB unexpectedly cleared the rest tier (floor 1536 MB)"; else ok "1024 MB defers the rest tier (floor 1536 MB)"; fi

meminfo 100    # 100 MB: only the store tier (floor 256 MB) ... actually below even that
if organ_hub_tier_allowed 0; then bad "100 MB unexpectedly cleared the store tier (floor 256 MB)"; else ok "100 MB defers even the store tier"; fi

unset CHUMP_ORGAN_RECONCILE_MEMINFO_FILE
# unreadable meminfo source -> fail OPEN (always allowed)
CHUMP_ORGAN_RECONCILE_MEMINFO_FILE="$T/does-not-exist" organ_hub_tier_allowed 5 \
  && ok "unreadable MemAvailable source fails open (tier always allowed)" \
  || bad "unreadable MemAvailable source should fail open, blocked instead"

# ── 5) organ-reconcile.sh --check passes on closetjunky at role=hub ────────
# Fixture manifest: the five named hub organs + one "rest" organ, all home=hub.
cat > "$T/manifest.txt" <<'MANIFEST'
enabled  chump-postgrest.service        role=data  home=hub
enabled  chump-fleet-server.service     role=data  home=hub
enabled  chump-cj-worker.service        role=muscle requires=bin:true,file:~/cj-worker-run.sh home=hub
enabled  chump-review-organ.timer       role=brain home=hub
enabled  chump-github-liaison.timer     role=data  home=hub
enabled  chump-digest.timer             role=data  home=hub
MANIFEST
# ~/cj-worker-run.sh needs to exist for chump-cj-worker.service's file: requires=
touch "$T/cj-worker-run.sh"

# 1024 MB available: store/fleet-server/worker/review-organ tiers (0-3) clear
# their floors and must report active; liaison/rest (tiers 4-5) are deferred
# and must be SKIPped rather than flagged DRIFT.
meminfo 1024

cat > "$T/systemctl" <<'STUB'
#!/usr/bin/env bash
# is-active --quiet <unit>: active only for units in $ACTIVE_UNITS (space-separated)
if [[ "$1" == "is-active" ]]; then
  unit="${@: -1}"
  for u in $ACTIVE_UNITS; do [[ "$u" == "$unit" ]] && exit 0; done
  exit 3
fi
exit 0
STUB
chmod +x "$T/systemctl"

out="$(
  HOME="$T" \
  CHUMP_ORGAN_MANIFEST="$T/manifest.txt" \
  CHUMP_ORGAN_RECONCILE_MEMINFO_FILE="$T/meminfo" \
  CHUMP_NODE_ROLE=hub \
  CHUMP_ORGAN_RECONCILE_SYSTEMCTL_BIN="$T/systemctl" \
  ACTIVE_UNITS="chump-postgrest.service chump-fleet-server.service chump-cj-worker.service chump-review-organ.timer" \
  CHUMP_AMBIENT_LOG=/dev/null \
  bash "$RECONCILE" --check 2>&1
)"
rc_out=$?
echo "$out" | sed 's/^/    /'

if echo "$out" | grep -q '^DRIFT:'; then
  bad "role=hub --check reported DRIFT against the memory-gated fixture"
else
  ok "role=hub --check reports no DRIFT for memory-deferred tiers"
fi
if echo "$out" | grep -q 'deferred (hub bring-up tier'; then
  ok "role=hub --check names the memory-deferred liaison/rest tiers as SKIP"
else
  bad "role=hub --check did not surface a hub-tier deferral SKIP line"
fi
[[ "$rc_out" == 0 ]] && ok "organ-reconcile.sh --check exits 0 on the role=hub fixture" || bad "organ-reconcile.sh --check exited $rc_out"

echo
echo "pass=$pass fail=$fail"
[[ "$fail" -eq 0 ]]
