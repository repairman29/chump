#!/usr/bin/env bash
# INFRA-8172: distribute the use-vercel skill (canonical: .claude/skills/use-vercel)
# to every agent-visible skills dir. NEVER .agents/skills (never loaded).
# Usage: distribute-use-vercel-skill.sh [--check] [extra-skills-dir ...]
set -euo pipefail
ROOT="$(git -C "$(dirname "$0")" rev-parse --show-toplevel)"
SRC="$ROOT/.claude/skills/use-vercel/SKILL.md"
MODE=install
[ "${1:-}" = "--check" ] && { MODE=check; shift; }
[ -f "$SRC" ] || { echo "missing canonical $SRC" >&2; exit 1; }
TARGETS=("$HOME/.claude/skills" "$HOME/Projects/.claude/skills" "${CHUMP_FLEET_SKILLS_DIR:-}" "$@")
rc=0
for t in "${TARGETS[@]}"; do
  [ -n "$t" ] || continue
  case "$t" in */.agents/skills*) echo "refusing .agents/skills (never loaded): $t" >&2; rc=1; continue;; esac
  if [ "$MODE" = check ]; then
    cmp -s "$SRC" "$t/use-vercel/SKILL.md" && echo "ok   $t" || { echo "MISS $t"; rc=1; }
  else
    mkdir -p "$t/use-vercel" && cp "$SRC" "$t/use-vercel/SKILL.md" && echo "installed $t"
  fi
done
exit $rc
