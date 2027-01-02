# repo-sentinel

Find secrets and credential files in git repositories before they are pushed.

- **`scan`** checks tracked and untracked files for API tokens, private keys and files that should never be committed (`.env`, `.env.bak`, service account JSON, SSH keys).
- **`scan --staged`** checks only what a commit would add. Use it as a pre-commit hook.
- **`portfolio`** scans every repository in a folder and prints one line for each.
- **`harden`** lists gaps in `.gitignore`. It changes files only when you add `--apply`.

It runs offline, sends nothing anywhere, and never prints a full token.

## Install

Needs Rust and `git`. From a checkout:

```bash
cargo install --path .
```

## Use

```bash
repo-sentinel scan                      # this repository
repo-sentinel scan --staged             # what the next commit would add
repo-sentinel portfolio ~/code          # every repository directly inside ~/code
repo-sentinel harden                    # report .gitignore gaps, change nothing
repo-sentinel harden --apply --install-hook
```

`scan` and `portfolio` also take `--json`, `--markdown` and `--fail-on low|medium|high|critical` (default `high`).

`--install-hook` refuses to touch an existing pre-commit hook or a shared `core.hooksPath`, and tells you the line to add yourself.

| Exit code | Meaning |
|---|---|
| 0 | Nothing at or above the `--fail-on` level |
| 1 | Findings at or above that level |
| 2 | The check could not run: bad option, not a repository, git failed |

`portfolio` scans every repository it finds unless you set `--max-repos N`; it then says how many it left out.

A file or repository that cannot be read is reported and fails the default gate. It is never counted as clean.

To accept a finding in a test fixture, put `sentinel:ignore` in a comment on the same line.

## What it does not do

- **It does not read git history.** A secret that was committed and later deleted is not found. Use [gitleaks](https://github.com/gitleaks/gitleaks) for that.
- It knows 22 token formats, private keys and JWTs. It does not guess at generic passwords, so `password = "hunter2"` is not reported.
- Binary files, including UTF-16 text, are counted but not searched.
- Git-ignored files, submodules and repositories nested inside this one are not checked. Scan those on their own.
- It cannot tell a live key from a fake one in a test fixture.

If it finds a real secret, revoke the secret first. Removing it from the file is not enough once it has been pushed.

## License

AGPL-3.0-only
