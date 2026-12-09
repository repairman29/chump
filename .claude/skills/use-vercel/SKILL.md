---
name: use-vercel
description: Deploy doctrine for Vercel. Use whenever an agent is about to deploy, preview, promote, roll back, or configure a web app on Vercel, set Vercel env vars, or debug a Vercel build. Encodes the deploy path to follow and the footguns to avoid.
---

# use-vercel — deploy doctrine

Distributed to every agent surface (INFRA-8172, salvaged into Studio Cloud Publish). Canonical copy: `.claude/skills/use-vercel/SKILL.md` in the chump repo.

## Rules
1. **Preview first, production second.** Deploy with `vercel deploy --yes` (preview), verify the preview URL, then promote with `vercel promote <url>` or merge to the production branch. Never run `vercel --prod` straight from an unreviewed working tree.
2. **Prefer git-driven deploys.** Push a branch / open a PR and let the Vercel Git integration build it. Use the CLI when no Git integration exists yet (e.g., greenfield Studio previews).
3. **Secrets live in Vercel env, not in the repo.** Manage with `vercel env add|ls|pull`. Never commit `.env*` or `.vercel/` contents; keep `.vercel` in `.git/info/exclude` or `.gitignore`; never echo token values into logs.
4. **Pull env before building locally:** `vercel env pull .env.local`, and confirm the right environment (`development|preview|production`).
5. **Roll back, don't hot-patch.** If production is bad, `vercel rollback` (or promote the previous deployment) first, then fix forward through a PR.
6. **Link before deploying.** Confirm `vercel link` points at the intended project/scope (`vercel whoami`, `.vercel/project.json`).
7. **Non-interactive in agents.** Pass `--yes`, `CI=1`, `NO_UPDATE_NOTIFIER=1`, and closed stdin (`/dev/null`) so deploys never block on CLI upgrade or project-link prompts.
8. **Verify after deploy:** fetch the deployment URL and check HTTP status before reporting success. Build logs: `vercel logs <url>` / `vercel inspect <url>`.
9. **Resolve targets, never guess.** Before touching any Vercel project/alias/domain, run `scripts/dev/vercel-resolve.sh <repo|project|domain>` (INFRA-8174). Non-zero exit = unverified name; follow the printed resolve procedure instead of inventing one.
