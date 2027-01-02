# Release call: repo-sentinel 0.1.0

**Jeff, one decision:** release repo-sentinel as its own public MIT repository, yes or no?

Nothing has been published, and merging this file publishes nothing. The code is already visible inside the public chump repo under AGPL, the default in `NOTICE`.

## Why this needs you

- **MIT cannot be taken back** for a version once it is out.
- **It is an exception to your 2026-07-18 decision** (AGPL for apps, Apache-2.0 for libraries, "I don't want others making money off our stuff"). The mission asked for MIT. MIT lets anyone sell it.
- A new public repository is always your call.

## What it is

A small offline command that finds API tokens, private keys and stray `.env` files before you push them. It can scan a whole folder of repositories at once and can install a pre-commit hook.

## Recommendation

**Yes, as a small, honest tool, not a headline launch.** gitleaks is the stronger scanner: it knows far more formats and reads git history, and our README sends people there for that. Ours adds the one-line-per-repository view, the `.gitignore` fixer and checks on file names. If that is not enough reason to own another public repository, "no" costs nothing: the fixes still help here.

## Receipts (2027-01-02)

| Check | Result |
|---|---|
| Tests, run in the exported copy outside this repo | 27 of 27 pass |
| Same 18 integration tests on the code before this change | 14 fail |
| gitleaks on the exported copy | no leaks |
| Private strings (hosts, paths, emails, fleet names) in the export | none |
| Name on crates.io | free. On GitHub, other accounts already use it |

High and critical findings on real code, current files only:

| Repository | Before | Now | gitleaks 8.30.1 |
|---|---|---|---|
| chump (18,389 files) | 103 | 11 | 29 |
| requests | 3 | 4 | 4 |
| gin | 2 | 1 | 4 |
| supabase/auth | 32 | 3 | 189 |
| upshift-cli | 5 | 0 | 5 |
| express, ripgrep | 0 | 0 | 0 |

Fewer is not the same as better: gitleaks also guesses at generic keys, which we do not. The 11 in chump are test fixtures and the `.env.minimal` template.

## The embarrassing part

The version already in this repo was not fit to release. All of these are fixed, each with a test:

- `harden --install-hook` overwrote an existing pre-commit hook.
- The staged check passed with a live token if git colour was set to `always`, if the index was corrupt, or if the file was marked `-diff`.
- Files over 1 MB or not in UTF-8 were skipped without a word, and so was a second token on the same line.
- Private keys were recognised only by file name.
- One broken symlink stopped the whole scan.
- Committing the removal of a leaked `.env` was blocked.
- The README had the wrong exit codes and a command that did not exist.

## If yes

```bash
tools/repo-sentinel/release/export.sh ~/Projects/repo-sentinel
cd ~/Projects/repo-sentinel && git init -b main && git add . && git commit -m "repo-sentinel 0.1.0"
gh repo create repairman29/repo-sentinel --public --source . --push
```

Prefer Apache-2.0, in line with your standing decision? Say so and the export changes before anything goes out. Publishing to crates.io is a separate call and can wait.
