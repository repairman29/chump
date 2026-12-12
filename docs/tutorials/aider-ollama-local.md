# Using Aider with Ollama for Local AI-Assisted Development

This tutorial shows how to use **Aider** (an AI-powered code editor) with **Ollama** to run Chump gaps against a **local LLM** without cloud dependencies.

## Prerequisites

- **Ollama** installed: `brew install ollama` (macOS) or download from [ollama.com](https://ollama.com)
- **Aider** installed: `pip install aider-ai` or `brew install aider`
- A local Chump worktree: `chump claim <GAP-ID>`
- Ollama server running: `ollama serve` (default: `http://localhost:11434`)

## Quick Start

### 1. Start Ollama Server

```bash
# Start the Ollama service (runs on http://localhost:11434)
ollama serve
```

In a separate terminal, pull a recommended model:

```bash
# Pull Qwen2.5 14B (balanced speed/quality for coding tasks)
ollama pull qwen2.5:14b

# Or pull Deepseek-coder for stronger coding performance
ollama pull deepseek-coder:6.7b

# Or pull a faster model for iteration
ollama pull mistral:7b
```

### 2. Configure Aider to Use Ollama

Aider reads model configuration from environment variables or `.aider.conf.yml`. Use the OpenAI-compatible endpoint that Ollama provides:

```bash
# Point Aider to Ollama's OpenAI-compatible API
export OPENAI_API_BASE="http://localhost:11434/v1"
export OPENAI_API_KEY="ollama"
export OPENAI_MODEL_ID="qwen2.5:14b"

# Or for Deepseek-coder:
# export OPENAI_MODEL_ID="deepseek-coder:6.7b"
```

Alternatively, create `~/.aider.conf.yml`:

```yaml
openai-api-base: http://localhost:11434/v1
openai-api-key: ollama
model: qwen2.5:14b  # or your chosen model
```

### 3. Launch Aider from a Chump Worktree

```bash
# Navigate to your claimed Chump worktree
cd /private/tmp/chump-claim-EFFECTIVE-017-<uuid>

# Start Aider
aider
```

Aider opens an interactive REPL where you can:
- Ask it to review code: `/review`
- Request changes: Type your request and press Enter
- Stage/commit changes: `git add <file> && git commit -m "..."`
- Save a session: Use `:save` command

### 4. Integrate with Chump's Bot-Merge Pipeline

For unattended work (longer gap runs), use Chump's **Aider backend** (EFFECTIVE-017):

```bash
# Run a gap with Aider backend + Ollama
CHUMP_WORK_BACKEND=aider \
OPENAI_API_BASE="http://localhost:11434/v1" \
OPENAI_API_KEY="ollama" \
OPENAI_MODEL_ID="qwen2.5:14b" \
  chump --execute-gap EFFECTIVE-017 --model qwen2.5:14b
```

Or via the bot-merge flow:

```bash
# File a gap with an auto-merge ticket
chump gap reserve --domain INFRA --title "My task" --outcome MISSION-010

# Dispatch to Aider + Ollama backend
GH_TOKEN="$GH_TOKEN" \
CHUMP_WORK_BACKEND=aider \
OPENAI_API_BASE="http://localhost:11434/v1" \
  ./scripts/coord/bot-merge.sh --gap <GAP-ID> --auto-merge
```

The fleet worker will:
1. Spawn `aider --message "<gap-prompt>" --yes --git-commit-verify`
2. Trigger Chump's pre-commit lease hooks (see [monorepo-lease-hooks.md](./monorepo-lease-hooks.md))
3. Commit with the gap ID in the message
4. Push and auto-merge if CI passes

## Model Selection Guide

| Model | Speed | Quality | Use Case |
|-------|-------|---------|----------|
| `mistral:7b` | ⚡ Fast | Good | Quick iteration, testing |
| `qwen2.5:14b` | ⚡⚡ Moderate | Excellent | Default for most gaps |
| `deepseek-coder:6.7b` | ⚡⚡ Moderate | Excellent | Rust/systems code, strong reasoning |
| `llama2:70b` | 🐢 Slow | Excellent | Complex logic, final reviews |

Adjust with `ollama pull <model>` and set `OPENAI_MODEL_ID` accordingly.

## Key Aider Flags (Chump Integration)

The Chump dispatcher passes these to Aider (see `src/dispatch.rs`):

```bash
aider --message "<prompt>"    # The gap description + AC
      --yes                   # Auto-accept edits (no interactive dialog)
      --git-commit-verify     # Triggers pre-commit hooks + lease checks
      --model qwen2.5:14b     # Optional, if set via OPENAI_MODEL_ID
```

The `--git-commit-verify` flag is **critical**: it invokes git hooks that run Chump's lease enforcement, ensuring:
- The commit mentions the claimed gap ID (INFRA-025)
- Pre-commit gates pass (formatting, range checks, etc.)
- The claim lease is fresh and matches the branch (INFRA-1649)

**Without `--git-commit-verify`, Aider bypasses the entire Chump commitment discipline.**

## Troubleshooting

### Ollama Not Reachable

```bash
# Check if Ollama is running
curl http://localhost:11434/api/tags

# If not responding, start it:
ollama serve

# If you get "Connection refused":
# 1. Restart Ollama service
# 2. Check it's listening: lsof -i :11434
```

### Aider Hangs or Times Out

- **Too-large repository**: Aider reads all staged files into context. For the Chump monorepo, limit files:
  ```bash
  aider src/gap_store.rs src/dispatch.rs  # Stage specific files only
  ```

- **Model swap or memory pressure**: Reduce model size or give Ollama more RAM:
  ```bash
  # On macOS, adjust Settings → Preferences → Resource Allocation
  ```

- **Slow model inference**: Qwen is slower on first run. Expect 1–3 min on first request; subsequent requests cache.

### Pre-Commit Hooks Failing

```bash
# If Aider commits fail pre-commit checks:
# 1. Review the error (usually formatting or lease mismatch)
# 2. Fix manually or run chump preflight:
chump preflight

# 3. Retry Aider with the corrected state:
aider
```

For lease mismatches, see [monorepo-lease-hooks.md](./monorepo-lease-hooks.md#troubleshooting).

### Model Not Found in Ollama

```bash
# List available models
ollama list

# Download a model
ollama pull qwen2.5:14b

# Remove a model if disk is tight
ollama rm <model-name>

# Check disk usage
du -sh ~/.ollama/
```

## Performance Tuning

### Local Concurrency

If running multiple Aider instances (parallel gap workers), Ollama will queue requests:

```bash
# Start Ollama with explicit GPU allocation (macOS)
CUDA_VISIBLE_DEVICES=0 ollama serve

# Monitor Ollama load
# (Ollama CLI doesn't expose load; watch via activity monitor or ps)
```

### Context Window Limits

Aider's context is bounded by the model's max tokens. For large diffs:

```bash
# Stage fewer files to reduce context size
git reset  # Unstage everything
git add src/gap_store.rs  # Add only the file you're editing
aider
```

### Faster Commits

Skip interactive review with `--yes`:

```bash
aider --message "Fix the gap acceptance criteria" --yes --git-commit-verify
```

## Shipping with Aider + Ollama

After Aider commits:

```bash
# Push and ship (via pre-push hooks + bot-merge)
git push -u origin chump/EFFECTIVE-017-<uuid> --force-with-lease

# or via the bot-merge flow:
scripts/coord/bot-merge.sh --gap EFFECTIVE-017 --auto-merge
```

The pre-push hook verifies:
1. **Lease validity**: Claim is fresh and matches the branch (Guard 0, pre-push)
2. **Commit discipline**: HEAD mentions the claimed gap (Guard 5, pre-push)
3. **CI gates**: Preflight passes (cargo fmt/clippy, local tests)

See [monorepo-lease-hooks.md](./monorepo-lease-hooks.md) for lease enforcement details.

## Running the Discord Bot with Ollama (Chump Self-Dogfood)

Chump dogfoods Aider + Ollama in its own Discord bot (see `run-discord.sh`):

```bash
# Start Chump's Discord bot with Ollama backend
export OPENAI_API_KEY="ollama"
./run.sh discord

# or explicitly:
./run.sh discord-ollama
```

The bot runs `chump gen --local <prompt>` (the offline agent loop) and coordinates with Ollama. Watch the logs for inference timing and dispatch success/failure.

## Next Steps

- **Review the gap dispatch flow**: `src/dispatch.rs` (WorkBackend::Aider)
- **Understand lease enforcement**: [monorepo-lease-hooks.md](./monorepo-lease-hooks.md)
- **Configure Chump for unattended work**: `docs/process/SUBAGENT_DISPATCH.md`
- **Troubleshoot CI hangs**: `docs/process/CLAUDE_GOTCHAS.md` (binary wedge, rebase footgun)

---

**Last updated**: 2026-12-12  
**Canonical reference**: EFFECTIVE-017 (src/dispatch.rs)  
**Related issues**: INFRA-1964 (local backend), EFFECTIVE-017 (Aider integration)
