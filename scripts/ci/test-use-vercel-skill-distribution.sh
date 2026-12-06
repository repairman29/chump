#!/usr/bin/env bash
# INFRA-8172: use-vercel skill ships in repo and distributes to skills dirs.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
S=scripts/setup/distribute-use-vercel-skill.sh
head -5 .claude/skills/use-vercel/SKILL.md | grep -q '^name: use-vercel' || { echo FAIL frontmatter; exit 1; }
grep -q 'use-vercel' CLAUDE.md || { echo "FAIL CLAUDE.md pointer"; exit 1; }
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
HOME="$T/h" CHUMP_FLEET_SKILLS_DIR="$T/fleet" bash $S "$T/extra" >/dev/null
for d in h/.claude/skills h/Projects/.claude/skills fleet extra; do
  [ -f "$T/$d/use-vercel/SKILL.md" ] || { echo "FAIL not installed: $d"; exit 1; }
done
HOME="$T/h" CHUMP_FLEET_SKILLS_DIR="$T/fleet" bash $S --check "$T/extra" >/dev/null
if bash $S "$T/x/.agents/skills" >/dev/null 2>&1; then echo "FAIL .agents/skills accepted"; exit 1; fi
echo "PASS"
