---
name: Bug report
about: Report a defect (include a minimal repro for fastest triage)
title: "[bug] "
labels: []
---

## Summary

What went wrong (one or two sentences)?

> **Before filing:** Check these first:
> - **Day-1 errors?** See [docs/TROUBLESHOOTING.md](https://github.com/repairman29/chump/blob/main/docs/TROUBLESHOOTING.md) (daemon not running, no provider configured, hook blocked my commit)
> - **Security/privacy concern?** See [docs/PRIVACY_AND_LOCAL_FIRST.md](https://github.com/repairman29/chump/blob/main/docs/PRIVACY_AND_LOCAL_FIRST.md) first; use private vulnerability reporting for security issues (see SECURITY.md)

## Environment

- **Install method:** Homebrew (`brew install chump`) / shell installer (`chump-installer.sh`) / PowerShell installer / `cargo install` / built from source (commit: ___)
- **OS + arch** (e.g. macOS 15 arm64, Ubuntu 24.04 x86_64, Windows 11):
- **Model / provider** (Ollama + model, a cloud provider name, or Claude subscription; never paste keys):
- **Coding agent(s), if any** (Claude Code, Codex CLI, OpenCode, Aider, goose, none):

**Output of the verify step** (paste in full; redact tokens and any paths you consider private):

```text
$ chump --version && chump config validate

```

## Minimal repro

1. Commands, in order (starting from a fresh shell if possible):
2. Expected behavior:
3. Actual behavior (paste the full error; for daemon issues include the end of `~/.chump/logs/chumpd.log`):

## Optional

- Building from source? Output of `./scripts/ci/verify-external-golden-path.sh` (pass/fail).
- Did this work in an earlier version? Which one?

See `CONTRIBUTING.md` for PR expectations.
