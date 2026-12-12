# Security

## Supported versions

Chump follows semantic versioning. Only the **latest released version** receives security updates. We recommend upgrading to the latest release as soon as possible.

| Version | Status | End-of-Life |
|---------|--------|-------------|
| 1.x (latest) | ✅ Supported | — |
| < 1.0 | ⚠️ Unsupported | Deprecated; no security updates |

Homebrew (`brew install chump`) and GitHub releases always point to the latest version. Building from `main` gives the development version; for production use the latest tagged release.

## Reporting a vulnerability

**Do not** open a public GitHub issue for undisclosed security problems. Instead:

1. **Preferred:** Use [GitHub private vulnerability reporting](https://docs.github.com/en/code-security/security-advisories/guidance-on-reporting-and-writing-information-about-vulnerabilities/privately-reporting-a-security-vulnerability) for this repository.
   - Navigate to **Settings > Security > Private vulnerability reporting** on the repository
   - Click "Report a vulnerability"
   - Fill in the advisory details

2. **Alternative:** Email security concerns directly to maintainers at the email listed in GitHub if private reporting is not available.

**Include in your report:**
- Affected version(s) or commit hash
- Step-by-step reproduction instructions
- Impact assessment: does this affect confidentiality (data leakage), integrity (unauthorized modification), or availability (DoS / crash)?
- Any proof-of-concept code or logs (redact sensitive paths/tokens)

We aim to acknowledge reports within 72 hours and to provide fixes for supported versions within 30 days when feasible.

## Scope: local-first security model

Chump is **self-hosted and local-first**. By design:

**What stays 100% local (never sent to any server):**
- **State database:** `.chump/state.db` (SQLite, all gap/lease/task records)
- **Lease firewall:** `.chump-locks/*.json` (atomic claims prevent concurrent edits)
- **Pre-commit hooks:** `scripts/git-hooks/*` (run before commits; enforce consistency)
- **Configuration:** `.chump/config.yaml` (inference keys, model names, tool approvals stored locally)
- **Credential tokens:** `~/.chump/oauth-token.json` (subscription tokens, API keys — never transmitted outside your machine)

**What is optional and user-configured:**
- **Inference endpoints:** Chump can call Claude via Anthropic API, local Ollama, or other providers — only if explicitly configured
- **NATS broker (optional):** Some deployments use a local NATS broker for multi-worker coordination; this is opt-in and self-hosted
- **Git hosting:** Chump reads from and pushes to your GitHub repository; this is a standard `git` / `gh` operation and not Chump-specific

**Security implications:**
- Keep your `.env` and `.chump/config.yaml` out of version control (see `.gitignore` and `.env.example`)
- Credentials in `.chump/` are on-disk and readable by any process running as your user; use standard OS file permissions and disk encryption
- Review [docs/operations/OPERATIONS.md](docs/operations/OPERATIONS.md) for tool approvals and `run_cli` policy

## Disclosure and credits

We are grateful to security researchers who report vulnerabilities responsibly. Once a fix is released, we will credit the reporter in release notes and GitHub security advisory (unless they prefer to remain anonymous).

For questions about this policy, contact the maintainers through private vulnerability reporting or GitHub discussions.
