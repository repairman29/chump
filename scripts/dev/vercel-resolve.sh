#!/usr/bin/env bash
# vercel-resolve.sh — INFRA-8174 (INFRA-8170 slice 1): the one sanctioned Vercel target resolver.
#
# Maps a repo slug / project name / domain to the VERIFIED Vercel project.
# Ground truth: live API (GET /v9/projects: project.link.repo, targets.production.alias,
# GET /v9/projects/<id>/domains). Falls back to a cached registry when no token/API.
# NEVER echoes a guessed name: unverifiable => exit 1 + resolve procedure on stderr.
#
# Usage: scripts/dev/vercel-resolve.sh [--json] <repo-slug|project-name|domain>
# Exit: 0 resolved (single verified match) | 1 unverified/ambiguous | 2 usage
# Env:  VERCEL_TOKEN (never printed), VERCEL_TEAM_ID (optional),
#       VERCEL_RESOLVE_PROJECTS_JSON (file with a /v9/projects response; test/offline),
#       VERCEL_RESOLVE_REGISTRY (cached registry, same shape; default .chump/vercel-registry.json)
set -uo pipefail

json=0
[ "${1:-}" = "--json" ] && { json=1; shift; }
q="${1:-}"
[ -z "$q" ] && { echo "usage: vercel-resolve.sh [--json] <repo-slug|project-name|domain>" >&2; exit 2; }
command -v jq >/dev/null || { echo "vercel-resolve: jq required" >&2; exit 2; }

steps() {
  cat >&2 <<STEPS
vercel-resolve: could NOT verify '$q' -- do not guess a Vercel project/alias/domain name.
Resolve procedure:
  1. Vercel MCP list_projects / list_deployments; meta.githubRepo is ground truth for repo->project.
  2. curl -H "Authorization: Bearer \$VERCEL_TOKEN" https://api.vercel.com/v9/projects/<id>/domains
  3. Registrar/DNS hosting notes: porkbun hosting-integrations.md (domain -> project).
  4. Re-run: scripts/dev/vercel-resolve.sh <verified-name>
STEPS
}

src=""
tmp="$(mktemp)"; trap 'rm -f "$tmp"' EXIT
if [ -n "${VERCEL_RESOLVE_PROJECTS_JSON:-}" ] && [ -f "$VERCEL_RESOLVE_PROJECTS_JSON" ]; then
  cp "$VERCEL_RESOLVE_PROJECTS_JSON" "$tmp"; src="fixture"
elif [ -n "${VERCEL_TOKEN:-}" ]; then
  team=""; [ -n "${VERCEL_TEAM_ID:-}" ] && team="&teamId=$VERCEL_TEAM_ID"
  if curl -fsS --max-time 20 -H "Authorization: Bearer $VERCEL_TOKEN" \
       "https://api.vercel.com/v9/projects?limit=100$team" -o "$tmp" 2>/dev/null; then
    src="live"
  fi
fi
if [ -z "$src" ]; then
  reg="${VERCEL_RESOLVE_REGISTRY:-.chump/vercel-registry.json}"
  if [ -f "$reg" ]; then cp "$reg" "$tmp"; src="registry"; else steps; exit 1; fi
fi

lq="$(printf '%s' "$q" | tr '[:upper:]' '[:lower:]')"
# Normalise each project: id, name, repo, aliases. Exact match wins; else unique substring.
matches="$(jq -c --arg q "$lq" '
  [(.projects // .)[] | {
     id, name,
     repo: (.link.repo // .repo // ""),
     aliases: ([(.targets.production.alias // .aliases // [])[]?] | unique)
   }
   | . as $p
   | ([$p.name, ($p.repo|split("/")|last)] + $p.aliases | map(ascii_downcase)) as $keys
   | select(any($keys[]; . == $q))
   | . + {m:"exact"}] as $ex
  | if ($ex|length) > 0 then $ex else
    [(.projects // .)[] | {
       id, name, repo: (.link.repo // .repo // ""),
       aliases: ([(.targets.production.alias // .aliases // [])[]?] | unique)
     }
     | . as $p
     | ([$p.name, $p.repo] + $p.aliases | map(ascii_downcase)) as $keys
     | select(any($keys[]; contains($q)))
     | . + {m:"partial"}] end' "$tmp" 2>/dev/null)" || { steps; exit 1; }

n="$(printf '%s' "$matches" | jq 'length')"
if [ "$n" != "1" ]; then
  [ "$n" -gt 1 ] && echo "vercel-resolve: '$q' is ambiguous ($n projects: $(printf '%s' "$matches" | jq -r 'map(.name)|join(", ")'))" >&2
  steps; exit 1
fi

# Live: confirm domains via the project domains endpoint.
if [ "$src" = "live" ]; then
  pid="$(printf '%s' "$matches" | jq -r '.[0].id')"
  team=""; [ -n "${VERCEL_TEAM_ID:-}" ] && team="?teamId=$VERCEL_TEAM_ID"
  if d="$(curl -fsS --max-time 20 -H "Authorization: Bearer $VERCEL_TOKEN" "https://api.vercel.com/v9/projects/$pid/domains$team" 2>/dev/null)"; then
    matches="$(printf '%s' "$matches" | jq -c --argjson d "$d" '.[0].aliases = (.[0].aliases + [$d.domains[]?.name] | unique) | .')"
  fi
fi

out="$(printf '%s' "$matches" | jq -c --arg src "$src" '.[0] | {project_id:.id, project:.name, repo, prod_domain:((.aliases | map(select(endswith(".vercel.app")|not)) | .[0]) // .aliases[0] // ""), prod_aliases:.aliases, source:$src}')"
if [ "$json" = 1 ]; then printf '%s\n' "$out"; else
  printf '%s' "$out" | jq -r '"project: \(.project)\nproject_id: \(.project_id)\nrepo: \(.repo)\nprod_domain: \(.prod_domain)\nprod_aliases: \(.prod_aliases|join(","))\nsource: \(.source)"'
fi
