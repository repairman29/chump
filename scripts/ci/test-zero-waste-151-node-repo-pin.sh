#!/usr/bin/env bash
# test-zero-waste-151-node-repo-pin.sh — ZERO-WASTE-151
# Pins: (1) write_node_env records CHUMP_NODE_REPO from the single NODE_REPO
# source; (2) node-converge / node-refresh-chump / node-refresh-fleet-server refuse
# (no fallback search) when CHUMP_NODE_REPO (e.g. from node.env) points
# at a path with no git checkout, so a stale pin is refused, never silently redirected.
# Mutants caught: delete the printf; write a wrong path; drop the .git check
# in any of the three resolvers.
set -uo pipefail
R="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
F=0
chk() { if eval "$2"; then echo "  PASS $1"; else echo "  FAIL $1"; F=1; fi; }
I="$R/scripts/setup/chump-node-install.sh"
wne="$(awk '/^write_node_env\(\)/,/^}/' "$I")"
if printf '%s\n' "$wne" | grep -qF 'printf '"'"'CHUMP_NODE_REPO=%s\n'"'"' "$NODE_REPO"'; then echo "  PASS node.env writes CHUMP_NODE_REPO from NODE_REPO"; else echo "  FAIL node.env writes CHUMP_NODE_REPO from NODE_REPO"; F=1; fi
chk "NODE_REPO has a single definition" \
  "[ \"\$(grep -c '^NODE_REPO=' '$I')\" = 1 ]"
# A set-but-invalid CHUMP_NODE_REPO must NOT silently fall back to another
# checkout (INFRA-8597 contract; converge would git reset --hard a dev tree).
# Behavioral: run the resolver block with a stale pin and a valid fallback.
for s in node-converge node-refresh-chump node-refresh-fleet-server; do
  T="$(mktemp -d)"; mkdir -p "$T/stale"; git init -q "$T/home/chump"; git init -q "$T/pinned"
  awk '/^REPO_ROOT="\$\{CHUMP_NODE_REPO:-\}"/{p=1} p{print} p&&/^fi$/{exit}' "$R/scripts/ops/$s.sh" > "$T/blk.sh"
  chk "$s resolver block extracted" "[ -s '$T/blk.sh' ]"
  out="$(HOME="$T/home" CHUMP_NODE_REPO="$T/stale" bash -c 'source "$1"; echo "$REPO_ROOT"' _ "$T/blk.sh")"
  chk "$s stale pin is NOT replaced by fallback checkout" "[ '$out' = '$T/stale' ]"
  out="$(HOME="$T/home" CHUMP_NODE_REPO="$T/pinned" bash -c 'source "$1"; echo "$REPO_ROOT"' _ "$T/blk.sh")"
  chk "$s valid pin honored" "[ '$out' = '$T/pinned' ]"
  out="$(HOME="$T/home" CHUMP_NODE_REPO= bash -c 'source "$1"; echo "$REPO_ROOT"' _ "$T/blk.sh")"
  chk "$s unset pin falls back" "[ '$out' = '$T/home/chump' ]"
  rm -rf "$T"
done
# End-to-end at the exact gate call site: node-converge with a stale pin and a
# dirty fallback checkout must SKIP (exit 0) and leave the fallback untouched.
T="$(mktemp -d)"; mkdir -p "$T/stale" "$T/home"
git init -q "$T/home/chump"; git -C "$T/home/chump" -c user.email=a@b -c user.name=t commit -q --allow-empty -m init
echo dirty > "$T/home/chump/wip.txt"; head0="$(git -C "$T/home/chump" rev-parse HEAD)"
HOME="$T/home" CHUMP_NODE_REPO="$T/stale" CHUMP_NODE_CONVERGE_LOGDIR="$T/log" NODE_AMBIENT="$T/amb.jsonl" \
  timeout 60 bash "$R/scripts/ops/node-converge.sh" >/dev/null 2>&1; rc=$?
chk "converge stale pin exits 0 (SKIP)" "[ $rc -eq 0 ]"
chk "converge stale pin leaves fallback checkout untouched" \
  "[ -f '$T/home/chump/wip.txt' ] && [ '$(git -C "$T/home/chump" rev-parse HEAD)' = '$head0' ]"
chk "converge stale pin emits no_repo skip" "grep -q node_converge_skipped '$T/amb.jsonl'"
rm -rf "$T"
# node.env (EnvironmentFile=) overrides Environment=: converge unit must re-pin in ExecStart
U="$R/scripts/dispatch/chump-node-converge.service"
chk "converge ExecStart re-pins CHUMP_NODE_REPO via env (beats node.env)" \
  "grep -E '^ExecStart=.*exec env CHUMP_NODE_REPO=__REPO_ROOT__ bash scripts/ops/node-converge.sh' '$U' >/dev/null"
exit $F
