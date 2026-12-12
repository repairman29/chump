---
doc_tag: canonical
owner_gap: DOC-202
last_audited: 2026-12-11
---

# Troubleshooting: the three day-1 errors

Start every report with the two verify commands from the quickstart. They are
quick, need no model, and tell you whether the problem is the install, the
config, or something further along:

```bash
chump --version && chump config validate
```

If `chump --version` fails, the binary is not on your `PATH`: restart your
shell after the installer, or run `brew link chump` / check
`~/.cargo/bin`. If `config validate` fails, it prints the bad key and line.
Fix that first.

---

## 1. "daemon not running": `chump up` / `chump service install` can't start `chumpd`

**What you see**

```text
$ chump up
chump up: failed spawning chumpd: No such file or directory (os error 2)

$ chump up --status
chumpd status: stopped (mode=off)
```

**Why:** `chump` and its background supervisor `chumpd` are two binaries.
`chump up` and `chump service install` look for `chumpd` next to `chump`, then
in `$CHUMPD_BIN`, then on your `PATH`. If none of those has it, the start
fails.

**Fix: install `chumpd` where `chump` can find it**

```bash
# Homebrew
brew install repairman29/chump/chumpd

# Cargo / from source
cargo install --git https://github.com/repairman29/chump chumpd --locked

# Or point at a binary you already have
export CHUMPD_BIN=/path/to/chumpd
```

Then `chump up` (foreground test: `chump up --foreground`) and confirm with
`chump up --status` / `chump service status`. The daemon log is
`~/.chump/logs/chumpd.log`.

> On Linux, `chump service status` can also print `Failed to connect to bus`.
> That means there is no `systemd --user` session (common over SSH or in
> containers). Run `chump up` directly, or enable lingering with
> `loginctl enable-linger $USER`.

---

## 2. "no provider configured": every prompt fails with *model HTTP unreachable*

**What you see**

```text
$ chump "summarize this repo"
chump: could not query http://127.0.0.1:11434/v1/models — using qwen2.5:7b as default (set OPENAI_MODEL to override)
Error: error sending request for url (http://127.0.0.1:11434/v1/chat/completions) — model HTTP unreachable (daemon down, crashed, or still starting).
```

and `chump config validate` reports `providers=0`.

**Why:** with no `[[providers]]` in `~/.chump/config.toml` and no API key in
the environment, Chump falls back to a local Ollama at `127.0.0.1:11434`. If
Ollama isn't running, every model call fails.

**Fix: give it at least one model. Pick one:**

- **Local, $0:** install and start Ollama, then pull a model:
  `ollama serve` (or `brew services start ollama`), then `ollama pull qwen2.5-coder:7b`.
  Check it with `curl -s http://127.0.0.1:11434/api/tags`.
- **Cloud API key:** `chump config init`, add a `[[providers]]` block
  (see the example in the [README](https://github.com/repairman29/chump#four-mix-and-match-model--harness-lanes)),
  and export the key named in `api_key_env`.
- **Claude subscription:** keep `[auth] mode = "auto"`; Chump picks up
  `CLAUDE_CODE_OAUTH_TOKEN` or your Claude Code credentials.

Re-run `chump config validate`. It should now report `providers=1` or more.
Fully offline setup: [QUICKSTART_OFFLINE.md](QUICKSTART_OFFLINE.md).

> You don't need a model for the coordinator layer. `chump hook install`,
> leases and worktrees work with any agent and no provider at all.

---

## 3. "the hook blocked my commit": `LEASE CONFLICT`

**What you see**

```text
$ git commit -m "edit auth"
[chump hook pre-commit] BLOCKED (lease_collision):
LEASE CONFLICT: staged file `src/auth.rs` is claimed by active session `claude-other-agent`.
Options:
- Coordinate with `claude-other-agent` or wait for lease expiry
(…)
```

**Why:** this is the hook working. Another agent session holds a lease on a
file you staged, and committing would overwrite its work. Leases are enforced
per **file**: a claim scoped to `src/auth.rs::verify` still locks all of
`src/auth.rs`.

**Fix, in order of preference:**

1. **See who holds it:** `ls .chump-locks/` and `cat .chump-locks/<session>.json`
   show the paths, `purpose` and `expires_at`.
2. **Wait or coordinate.** Leases expire on their own (`expires_at`). A
   crashed session's lease is reaped once its heartbeat is about 15 minutes stale.
3. **Unstage the file** and commit the rest: `git restore --staged src/auth.rs`.
4. **Stale lease from your own dead session?** Delete that one
   `.chump-locks/<session>.json` and retry.

Don't bypass the hook to get past a live agent's lease: that's exactly the
overwrite it exists to prevent.

The same hook also blocks commits that contain credentials (API keys,
tokens). Remove the secret from the staged change; don't bypass.

---

## Still stuck?

Open a [bug report](https://github.com/repairman29/chump/issues/new?template=bug_report.md)
with your install method and the output of
`chump --version && chump config validate`.
