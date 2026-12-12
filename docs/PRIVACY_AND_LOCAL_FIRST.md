# Privacy and Local-First Architecture

Chump is designed with **privacy-by-default** and a **local-first** architecture. This document explains what data stays on your machine, what is optional and user-configured, and the security implications of each.

## Core principle

**By default, Chump operates entirely on your machine.** No data is sent to any external service unless you explicitly configure and authorize it. The only mandatory network operations are:

- **Git operations** (pulling/pushing via GitHub or your git host) — these are standard `git` / `gh` CLI operations
- **Model inference** — only if you configure a Claude subscription, Ollama, or other provider

Everything else is optional and disabled by default.

---

## 🔒 What stays 100% local (never leaves your machine)

### State database

**File:** `.chump/state.db` (SQLite)

The authoritative store for:
- All gap records (task ID, title, description, acceptance criteria, priority, status)
- Fleet worker leases (atomic claims preventing concurrent edits)
- Dispatch metadata (gaps assigned to workers, in-progress claims)
- Ambient event stream (gap transitions, ship events, CI results)

**Why:** Gaps contain user-defined acceptance criteria and sensitive project info. This must never leave your machine. Chump never uploads state to any server.

### Lease firewall

**Files:** `.chump-locks/*.json` (atomic JSON lease records)

Coordinates multi-worker access to shared state without a central broker:
- Each worker atomically claims a gap by creating a lease file
- Concurrent claims are prevented by filesystem atomicity
- Leases auto-expire after a configurable TTL

**Why:** Prevents race conditions and data corruption when multiple agents work on the same codebase. All coordination is local; no central service required.

### Git configuration and approvals

**File:** `.chump/config.yaml`

Stores:
- Model selection (which inference provider to use)
- Tool approvals (which commands are allowed in this project)
- Pre-commit hook configuration
- Worker pool size and scheduling preferences

**Why:** These are project-specific decisions that should not leave your machine. Different teams may have different tool approval policies.

### Pre-commit hooks

**Files:** `scripts/git-hooks/*`

Run **before** every commit to:
- Enforce formatting (`cargo fmt`, markdown lint)
- Check for accidentally-committed secrets (`.env`, API keys)
- Validate YAML and configuration files
- Ensure gap references are valid

**Why:** Pre-commit hooks are your first line of defense against committing broken code or secrets. They run locally and affect only your repository.

### Credential tokens

**File:** `~/.chump/oauth-token.json` (macOS Keychain-backed; Linux support pending)

Stores:
- Subscription tokens for model providers (Claude, Anthropic API, etc.)
- Personal access tokens for GitHub (if configured)
- OAuth credentials for third-party services (optional)

**Why:** These are authentication secrets and must never be transmitted outside your machine. Chump reads them from local storage only when making authorized requests to external services.

**Security note:** Credentials stored in `~/.chump/` are readable by any process running as your user. Use standard OS-level security (file permissions, disk encryption, Keychain).

### Ambient event stream

**File:** `.chump-locks/ambient.jsonl` (newline-delimited JSON)

Log of all fleet events:
- Gap state transitions (open → in_progress → shipped)
- Worker health signals (heartbeat, task completion)
- CI results (checks passed/failed)
- Performance metrics (ship time, waste rate, throughput)

**Why:** This is diagnostic data for the local fleet. It helps detect stuck workers, failed jobs, and performance trends. It never leaves your machine.

---

## 🌐 What is optional and user-configured

### Model inference endpoints

**Configuration:** `.chump/config.yaml` or environment variables

You choose **one** of:

- **Claude via Anthropic subscription** (send inference requests to Claude API)
  - **Env:** `ANTHROPIC_API_KEY` or `CLAUDE_CODE_OAUTH_TOKEN`
  - **What is sent:** Code snippets, gap descriptions, test failures (depending on the task)
  - **What you control:** You choose which gaps to run against Claude; each invocation sends only that gap's context

- **Ollama (local inference, no network)**
  - **Env:** `OLLAMA_BASE_URL=http://localhost:11434`
  - **What is sent:** Nothing leaves your machine; Ollama runs locally
  - **What you control:** Fully local; no external service needed

- **Other providers** (OpenAI, Gemini, etc.)
  - **Env:** Provider-specific variables (e.g., `OPENAI_API_KEY`)
  - **What is sent:** Code and context, in accordance with that provider's API
  - **What you control:** You choose the provider and model

**Default:** If `ANTHROPIC_API_KEY` is not set, Chump defaults to Ollama (requires manual setup). If neither is configured, Chump refuses to run.

**What is NOT sent:**
- Your entire codebase (only the specific files relevant to the current gap)
- Your state database or lease records
- Configuration files (except the gap description)
- Private environment variables (unless you explicitly pass them in a prompt)

### NATS broker (optional, multi-worker coordination)

**Configuration:** `CHUMP_NATS_URL=nats://localhost:4222` (or external URL)

For deployments with multiple workers, an optional NATS broker can:
- Coordinate work distribution (which worker picks which gap)
- Broadcast health signals between workers
- Enable inter-agent communication (agent-to-agent consensus)

**Default:** Disabled. Single-worker setups use local SQLite polling (no NATS needed).

**What is sent:**
- Gap metadata (ID, priority, class) for routing
- Worker health signals (alive / idle / working)
- Consensus votes on fleet decisions

**What is NOT sent:**
- State database contents
- Credential tokens
- Source code or test results

**Security note:** If you configure a remote NATS broker, it should be on your private network or behind VPN/mTLS. Chump does not encrypt NATS traffic by default.

### Git repository operations

**Configuration:** Via `gh` CLI and standard git config

Chump uses `git` and `gh` to:
- Fetch the latest code from your repository
- Create branches for work
- Push commits and open PRs
- Merge PRs

**Default:** Uses your existing GitHub credentials (macOS Keychain or `.ssh` keys).

**What is sent:**
- Your code (via `git push` to your repository)
- Pull request metadata (title, description, labels)

**What you control:**
- Which repository to work on
- Credentials and access tokens (via GitHub CLI)
- Branch naming and PR targeting

**Security note:** This is standard `git` / `gh` behavior and not Chump-specific. Chump does not handle GitHub credentials directly; it delegates to `gh` CLI.

---

## 🔄 Data flow diagram

```
┌────────────────────────────────────────────────────────┐
│                   Your Machine                         │
│                                                        │
│  ┌────────────────────────────────────────────────┐  │
│  │          Chump Local State                     │  │
│  ├────────────────────────────────────────────────┤  │
│  │ • .chump/state.db (gaps, leases, events)      │  │
│  │ • .chump-locks/*.json (atomic claims)         │  │
│  │ • .chump/config.yaml (approvals, tools)       │  │
│  │ • ~/.chump/oauth-token.json (credentials)     │  │
│  │ • scripts/git-hooks/* (pre-commit checks)     │  │
│  │ • .chump-locks/ambient.jsonl (event log)      │  │
│  └────────────────────────────────────────────────┘  │
│          ↑                 ↑                 ↑         │
│      (never leaves)    (never leaves)  (never leaves) │
│          │                 │                 │        │
└──────────┼─────────────────┼─────────────────┼────────┘
           │                 │                 │
    ┌──────▼──────┐  ┌───────▼─────────┐  ┌───▼──────────┐
    │ Optional:   │  │  Optional:      │  │ Optional:    │
    │ Claude API  │  │  NATS Broker    │  │ GitHub (git) │
    │             │  │  (multi-worker) │  │              │
    │ [encrypted] │  │  [optional TLS] │  │ [standard]   │
    └─────────────┘  └─────────────────┘  └──────────────┘
```

---

## 🛡️ Security checklist

### On installation

- [ ] Review `.env.example` and create `.env` with your credentials
- [ ] Add `.env` and `.chump/config.yaml` to `.gitignore` (they are sensitive)
- [ ] Choose your inference provider: Claude, Ollama, or other
- [ ] Set `ANTHROPIC_API_KEY`, `OLLAMA_BASE_URL`, or equivalent

### During operation

- [ ] Keep your credentials file (`~/.chump/oauth-token.json`) backed up safely
- [ ] Review the pre-commit hook output before each commit
- [ ] Periodically audit `.chump/config.yaml` for unexpected tool approvals
- [ ] If using NATS, ensure it's on a private network or behind VPN

### Before sharing

- [ ] **Never** commit `.env`, `.chump/config.yaml`, or credential files
- [ ] `.chump/state.db` can be shared with teammates if they have write permissions (it's your project's shared state)
- [ ] Sensitive gap descriptions (e.g., security vulns) should be cleared before backing up state

### For multi-worker setups

- [ ] If using NATS: configure mTLS or run on a private network
- [ ] Regularly inspect `.chump-locks/` for stale leases (should auto-cleanup)
- [ ] Monitor `ambient.jsonl` for unusual worker behavior

---

## 📋 Transparency report

**What external services Chump can connect to (if configured):**

| Service | Purpose | Default | Configured by |
|---------|---------|---------|---|
| Anthropic API | Model inference for gap work | Opt-in | `ANTHROPIC_API_KEY` |
| Ollama (local) | Local model inference | Fallback | `OLLAMA_BASE_URL` |
| GitHub | Git operations (clone, push, PR) | Opt-in | GitHub CLI config |
| NATS (optional) | Multi-worker coordination | Disabled | `CHUMP_NATS_URL` |
| Other LLM providers | Alternative inference | None | Custom config |

**What is never shared without your explicit action:**

- State database or task records
- Credential tokens
- Full source code (only snippet context for the current task)
- Private repository data beyond what `git push` already shares

---

## 🔐 Threat model

### Threats Chump mitigates

- **Accidental credential commits:** Pre-commit hooks scan for secrets
- **Concurrent edit conflicts:** Lease firewall prevents race conditions
- **Unauthorized tool execution:** Tool approvals are stored locally and enforced
- **Loss of work:** State persisted in SQLite and Git history

### Threats outside Chump's scope

- **Stolen machine:** If an attacker has physical access, they can read credentials and state files (use full-disk encryption)
- **Compromised inference provider:** If your model provider is breached, inferred code snippets sent to it could be leaked (use Ollama to avoid external calls)
- **Network sniffing (if using remote NATS):** Use mTLS or VPN; Chump does not encrypt NATS by default
- **Malicious git hooks:** Only use pre-commit hooks from sources you trust

---

## Questions?

- **Is my code sent to Anthropic?** Only if you configure `ANTHROPIC_API_KEY`. Otherwise, Ollama is used (fully local).
- **Can you read my state database?** No. It stays on your machine. Chump never uploads it anywhere.
- **What if I use a remote NATS broker?** Only gap metadata and health signals are sent; source code and state are never sent to NATS.
- **Is my `.env` backed up?** No. You must manage `.env` backups separately; Chump treats it as a local configuration file.

For more details, see [SECURITY.md](../SECURITY.md) and [docs/operations/OPERATIONS.md](./operations/OPERATIONS.md).
