# Chump

**Run several AI coding agents on one repository — without merge stomps or runaway API bills.**

Chump is a local coordinator for the coding agents you already use — **Claude Code**, **Antigravity (`agy`)**, **Codex CLI**, **OpenCode**, **Aider**, **goose**, or plain git commits — and for local models on **Ollama** / **vLLM**. It is vendor-neutral: it doesn't replace your agent or IDE (use it alongside raw terminals, Cursor, Zed, or multi-worktree ADEs like Orca), it keeps parallel agents from stepping on each other. Each agent gets its own git worktree and a lease on the files it is editing; a pre-commit hook blocks a commit that touches a file another agent holds; when one model provider rate-limits, work fails over to the next one you configured. It is a single Rust binary for **macOS, Linux, and Windows**, it runs on your machine, and your code and API keys never pass through a Chump server.

**Site:** [repairman29.github.io/chump](https://repairman29.github.io/chump/) · **Quickstart:** [repairman29.github.io/chump/docs](https://repairman29.github.io/chump/docs/) · **Reference:** [repairman29.github.io/chump/reference](https://repairman29.github.io/chump/reference/) · **Offline (Ollama):** [docs/QUICKSTART_OFFLINE.md](docs/QUICKSTART_OFFLINE.md) · **Stuck?** [docs/TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md)

**License:** the `chump` binary and applications are **AGPL-3.0**; **13 reusable library crates are Apache-2.0** (60 crates in the workspace: 47 AGPL-3.0, 13 Apache-2.0). Using Chump on your own code does not change your code's license. Details: [NOTICE](NOTICE).

---

## Why Chump Exists

Running one coding agent inside one terminal is solved. Running five in parallel against the same `main` branch breaks down in four predictable ways:

| Failure Mode | 5 Raw Agent Tabs (Without Chump) | Parallel Fleet Supervised by Chump |
|---|---|---|
| **Shared file edits** | Silent overwrites & painful git rebase conflicts | **Rust `pre-commit` file-lease firewall** (leases are enforced per file; see note below) |
| **Upstream HTTP 429 / quota hit** | Mid-refactor crash or stalled terminal session | **40-slot failover across OAuth, fast APIs & `$0` local Ollama** |
| **Agent claims “Done!” early** | Unpushed branch, failing tests, or hallucinated merge | **Proof-of-merge check verifies commit on `origin/main` before closing** |
| **CI & git hook edits** | Agent weakens `.github/workflows/` to pass checks | **Gate guard holds `--auto-merge` for human review** |

> **Lease granularity, honestly:** leases are enforced at **file** level. You can scope a claim to a symbol (`src/auth.rs::verify`) so other agents can see what you are working on, but the pre-commit firewall treats it as a lease on the whole file (`src/auth.rs`).

Chump ships two independent, composable layers in one binary:

- **1. The Coordinator (works with any coding agent):** SQLite WAL task queue (`.chump/state.db`), file and directory leases (`.chump-locks/`), isolated git worktrees, an `ambient.jsonl` event stream, native Rust `pre-commit` / `pre-push` guards (`chump hook`), and a gate-guarded PR shipper (`chump ship`).
- **2. The Built-in Local Agent (optional):** Connects directly to Ollama, LM Studio, llama.cpp, vLLM, or your configured provider cascade, keeps persistent SQLite FTS5 + graph memory, exposes 30+ approval-gated tools, and speaks CLI, web cockpit (`/v2/`), [Agent Client Protocol (`chump --acp`)](docs/architecture/ACP.md) for Zed and JetBrains, or [optional chat adapters](docs/architecture/MESSAGING_ADAPTERS.md).

---

## 60-Second Install & Quickstart

The same order everywhere (this README, [docs/README.md](docs/README.md), and the [site](https://repairman29.github.io/chump/)): **install → verify → guard a repo → configure models → run the supervisor.**

### 1. Install the binary

```bash
# macOS (Homebrew pre-built bottle, ~25s)
brew tap repairman29/chump && brew install chump

# Linux (POSIX shell binary installer — x86_64 & aarch64)
curl --proto '=https' --tlsv1.2 -LsSf https://github.com/repairman29/chump/releases/latest/download/chump-installer.sh | sh

# Windows (PowerShell pre-built binary installer — x86_64)
powershell -ExecutionPolicy ByPass -c "irm https://github.com/repairman29/chump/releases/latest/download/chump-installer.ps1 | iex"

# Any OS from source via Cargo (macOS / Linux / Windows)
cargo install --git https://github.com/repairman29/chump chump --locked
```

### 2. Verify the install

```bash
chump --version && chump config validate
# chump 1.0.0 (…)
# OK: ~/.chump/config.toml is valid (auth_mode=auto, fleet_mode=off, providers=0)
```

`providers=0` is expected on a fresh install. Step 4 adds them. If either command fails, see [docs/TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md).

### 3. Guard a repository (works with any agent, no model needed)

```bash
cd your-repo
chump hook install    # Rust pre-commit / pre-push: file-lease collisions + secret leaks
chump hook status
```

### 4. Configure models, then run the supervisor

```bash
# Scaffold & validate ~/.chump/config.toml (%USERPROFILE%\.chump\config.toml on Windows)
chump config init
chump config validate

# Register the native background supervisor (chumpd) + open the local cockpit
#   - macOS:   ~/Library/LaunchAgents/com.chump.chumpd.plist (launchctl)
#   - Linux:   ~/.config/systemd/user/chumpd.service (systemd --user)
#   - Windows: Scheduled Task "ChumpDaemon" (schtasks)
chump service install
chump up
chump --web --port 3847
```

---

## Four Mix-and-Match Model & Harness Lanes

Configure `~/.chump/config.toml` once to combine subscriptions, API keys, external CLIs, and local GPUs:

1. **Connected Subscriptions / OAuth (`[auth] mode = "auto"`):** Syncs `CLAUDE_CODE_OAUTH_TOKEN`, macOS Keychain `"Claude Code-credentials"`, or `~/.claude/.credentials.json` (`%USERPROFILE%\.claude\.credentials.json` on Windows) automatically via `chumpd`.
2. **Up to 40 Cascading API-Key Slots (`[[providers]]`):** Route across Gemini, Mistral Codestral, Groq, Cerebras, Together, DeepSeek, OpenRouter, Anthropic, or OpenAI with RPM headroom throttling, circuit breakers, and adaptive reliability scoring.
3. **Bring Your Own Coding Harness (`[fleet] harness` / `CHUMP_WORK_BACKEND`):** Dispatch parallel workers through `claude`, `agy` (Antigravity CLI), `codex`, `opencode`, `aider`, `goose`, or manual commits—all governed by the same file leases and `chump ship` firewall.
4. **`$0` Air-Gap Local Endpoints (`tier = "local"`):** Point `base_url` at local `Ollama` (`http://127.0.0.1:11434/v1`), `LM Studio` (`:1234/v1`), `llama.cpp` (`:8080/v1`), or `vLLM` (`:8000/v1`) with zero API keys or internet connection required.

### Plug Chump Under Any Agent IDE (Claude Code, Agy, Codex, Orca, Cursor)

Already running multiple worktrees in an agent IDE or tmux? Chump adds the headless coordination and safety layer underneath without forcing you into a new chat UI:

```bash
# 1. Sub-2ms Rust pre-commit lease-collision + secret-leak guard across all worktrees
chump hook install

# 2. Optional stdio MCP servers (MCP 2025-11-05) for file leases, gap preflight & ambient tail
cargo build --release --bin chump-mcp-coord --bin chump-mcp-gaps
```

See [`crates/mcp-servers/README.md`](crates/mcp-servers/README.md) for JSON-RPC tool definitions (`gap_preflight`, `gap_claim_lease`, `lease_list_active`, `ambient_tail`).

```toml
# Example ~/.chump/config.toml (validate anytime with: chump config validate)
[auth]
mode = "auto"

[fleet]
mode = "grind"
desired_workers = 4
harness = "claude"
disk_floor_gb = 5.0
auto_merge = true

[web]
bind_addr = "127.0.0.1"
port = 3847

[[providers]]
name = "gemini-flash"
base_url = "https://generativelanguage.googleapis.com/v1beta/openai"
api_key_env = "GEMINI_API_KEY"
model = "gemini-2.5-flash"
rpm_limit = 360
priority = 10
tier = "cloud"

[[providers]]
name = "ollama-local-floor"
base_url = "http://127.0.0.1:11434/v1"
model = "qwen2.5-coder:14b"
priority = 20
tier = "local"
```

---

## Core Coordinator Primitives

| Primitive | What It Does |
|---|---|
| **`chump gap` (`.chump/state.db`)** | SQLite WAL task queue (`reserve`, `list`, `preflight`, `link-pr`, `ship`) with duplicate-task detection and proof-of-merge verification. |
| **`chump claim` (`.chump-locks/*.json`)** | Atomic file and directory (`crates/foo/*`) leases with heartbeat TTLs and isolated git worktree creation. A symbol-scoped claim (`src/auth.rs::verify`) is recorded for visibility but enforced on the whole file. |
| **`chump hook` (`crates/chump-git-hooks`)** | Compiled Rust `pre-commit` and `pre-push` firewall blocking cross-session lease collisions, credential leaks, and formatting drift. |
| **`chump preflight` (`crates/chump-preflight`)** | Host-RAM-aware `CARGO_BUILD_JOBS` guard (`chump-pal`) + `cargo fmt`, `clippy -D warnings`, and scoped test suites before pushing. |
| **`chump ship` (`crates/chump-ship`)** | Single-instance PR shipper that rebases clean stacks, opens PRs, refuses `--auto-merge` on `.github/workflows/*` or hook edits, and verifies merge landing. |
| **`ambient.jsonl`** | Append-only RFC3339 coordination log of claims, commits, lease blocks, rate-limit signals, and ship receipts. |

---

## Five-Minute CLI Walkthrough

1. **Interactive first-run setup** (checks local Ollama or API credentials and initializes `.chump/state.db`):
   ```bash
   chump init
   ```
2. **One-shot a scoped task** (reads the repo, generates a patch, runs checks, and opens a PR):
   ```bash
   chump gen "add a /health endpoint to my axum server"
   # Or classify + dispatch CREATE / IMPROVE / INGEST automatically:
   chump trek "add a /health endpoint to my axum server" --yes
   ```
3. **Bootstrap a brand-new project from scratch**:
   ```bash
   chump bootstrap "A CLI tool that syncs files across machines" --dir /tmp/myproject --skip-arch-decision
   ```
4. **Drive or inspect a parallel worker pool**:
   ```bash
   chump fleet level 3             # Supervised 2-worker cap (0 = hard STOP kill-switch)
   chump fleet status              # Live claims, recent merges, and health grades
   chump orchestrate               # Conversational multi-agent command loop
   ```

---

## Build from Source

```bash
git clone https://github.com/repairman29/chump.git && cd chump
cp .env.minimal .env
cargo build --bin chump

# Launch the web cockpit (via helper wrapper or direct binary)
./run.sh web
# Or one-shot local prompt via helper wrapper:
./run.sh local -- --chump "Summarize open tasks"

# Verify clean-path setup without requiring a live model:
./scripts/ci/verify-external-golden-path.sh
```

> **Linux system packages (optional Tauri desktop build):** Run `bash scripts/setup/provision-chumpd-host.sh --install-deps` on Ubuntu 22.04/24.04 to install GTK/WebKit headers, Rust, and `gh`.

---

## Documentation & Architecture

Browse the full documentation hub at **[repairman29.github.io/chump/docs](https://repairman29.github.io/chump/docs/)**:

| Document | Purpose |
|----------|---------|
| [`AGENTS.md`](AGENTS.md) | Tool-agnostic contributor & coding-agent guide (build, test, lint, conventions) |
| [`CLAUDE.md`](CLAUDE.md) | Session lease, `ambient.jsonl`, and ship-pipeline rules for Chump fleet workers |
| [`docs/USER_GUIDE.md`](docs/USER_GUIDE.md) | Everyday workflows, model profiles, and troubleshooting |
| [`docs/QUICKSTART_OFFLINE.md`](docs/QUICKSTART_OFFLINE.md) | 5-step air-gapped local setup on Ollama |
| [`docs/PWA_USER_GUIDE.md`](docs/PWA_USER_GUIDE.md) | Local web cockpit (`/v2/`) operator guide |
| [`docs/process/EXTERNAL_GOLDEN_PATH.md`](docs/process/EXTERNAL_GOLDEN_PATH.md) | Clean-machine verification walkthrough |
| [`docs/architecture/ARCHITECTURE.md`](docs/architecture/ARCHITECTURE.md) | System and crate-level architecture reference |
| [`docs/process/AGENT_COORDINATION.md`](docs/process/AGENT_COORDINATION.md) | File leases, worktrees, failure recovery, and pre-commit firewall spec |
| [`docs/architecture/ACP.md`](docs/architecture/ACP.md) | Agent Client Protocol (`chump --acp`) integration for Zed & JetBrains |
| [`docs/operations/OPERATIONS.md`](docs/operations/OPERATIONS.md) | Daemon supervision, environment variables, and health checks |
| [`docs/ROADMAP.md`](docs/ROADMAP.md) & [`docs/strategy/NORTH_STAR.md`](docs/strategy/NORTH_STAR.md) | Active roadmap and founding product thesis |
| [`CONTRIBUTING.md`](CONTRIBUTING.md) & [`SECURITY.md`](SECURITY.md) | Contribution checklist and vulnerability reporting |

### Empirical Research Note

Alongside its production coordinator, Chump includes an opt-in evaluation harness (`experimental-cognition` Cargo feature, off by default in v1.0) for studying tier-dependent instruction injection and memory retrieval across local and frontier models. See [`docs/process/RESEARCH_INTEGRITY.md`](docs/process/RESEARCH_INTEGRITY.md) and [`docs/research/RESEARCH_COMMUNITY.md`](docs/research/RESEARCH_COMMUNITY.md) for methodology and reproducibility rules.
