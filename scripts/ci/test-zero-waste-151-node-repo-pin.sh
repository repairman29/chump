#!/usr/bin/env bash
# test-zero-waste-151-node-repo-pin.sh — ZERO-WASTE-151
# Pins: (1) write_node_env records CHUMP_NODE_REPO from the single NODE_REPO
# source; (2) node-converge / node-refresh-chump / node-refresh-fleet-server keep
# the fallback checkout search when CHUMP_NODE_REPO (e.g. from node.env) points
# at a path with no git checkout, so they don't newly SKIP/FATAL.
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
for s in node-converge node-refresh-chump; do
  chk "$s falls back when CHUMP_NODE_REPO has no .git" \
    "grep -qF '[[ -z \"\$REPO_ROOT\" || ! -d \"\$REPO_ROOT/.git\" ]]' '$R/scripts/ops/$s.sh'"
  # behavioral: extract the resolver block and run it
  T="$(mktemp -d)"; mkdir -p "$T/home/chump/.git" "$T/pinned/.git" "$T/stale"
  # extract the resolver block (REPO_ROOT=... through its closing fi)
  awk '/^REPO_ROOT="\$\{CHUMP_NODE_REPO:-\}"/{p=1} p{print} p&&/^fi$/{exit}' "$R/scripts/ops/$s.sh" > "$T/blk.sh"
  chk "$s resolver block extracted" "[ -s '$T/blk.sh' ]"
  out="$(HOME="$T/home" CHUMP_NODE_REPO="$T/stale" bash -c 'source "$1"; echo "$REPO_ROOT"' _ "$T/blk.sh")"
  chk "$s resolves fallback checkout" "[ '$out' = '$T/home/chump' ]"
  out="$(HOME="$T/home" CHUMP_NODE_REPO="$T/pinned" bash -c 'source "$1"; echo "$REPO_ROOT"' _ "$T/blk.sh")"
  chk "$s honors valid CHUMP_NODE_REPO (distinct from fallback)" "[ '$out' = '$T/pinned' ]"
  rm -rf "$T"
done
# fleet-server: behavioral (real git work trees)
T="$(mktemp -d)"; git init -q "$T/home/chump"; git init -q "$T/pinned"; mkdir -p "$T/stale"
awk '/^REPO_ROOT="\$\{CHUMP_NODE_REPO:-\}"/{p=1} p{print} p&&/^fi$/{exit}' "$R/scripts/ops/node-refresh-fleet-server.sh" > "$T/blk.sh"
chk "fleet-server resolver block extracted" "[ -s '$T/blk.sh' ]"
out="$(HOME="$T/home" CHUMP_NODE_REPO="$T/stale" bash -c 'source "$1"; echo "$REPO_ROOT"' _ "$T/blk.sh")"
chk "fleet-server stale pin -> fallback checkout" "[ '$out' = '$T/home/chump' ]"
out="$(HOME="$T/home" CHUMP_NODE_REPO="$T/pinned" bash -c 'source "$1"; echo "$REPO_ROOT"' _ "$T/blk.sh")"
chk "fleet-server valid pin honored" "[ '$out' = '$T/pinned' ]"
rm -rf "$T"
# node.env (EnvironmentFile=) overrides Environment=: converge unit must re-pin in ExecStart
U="$R/scripts/dispatch/chump-node-converge.service"
chk "converge ExecStart re-pins CHUMP_NODE_REPO via env (beats node.env)" \
  "grep -E '^ExecStart=.*exec env CHUMP_NODE_REPO=__REPO_ROOT__ bash scripts/ops/node-converge.sh' '$U' >/dev/null"
exit $F
