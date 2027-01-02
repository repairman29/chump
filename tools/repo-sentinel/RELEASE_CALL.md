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

One caution: two checks on the same day each found ways for a live secret to pass (below). The ones we found are closed, but expect more. Run it alongside gitleaks, not instead of it.

## Receipts (2027-01-02)

| Check | Result |
|---|---|
| Tests, run in the exported copy outside this repo | 34 of 34 pass |
| First pass: 18 integration tests on the original code | 14 fail |
| Second pass: 24 integration tests on the first pass's code | 6 fail, plus 2 of 10 unit tests |
| 5,000 random AWS key IDs, GitLab tokens and Stripe keys | missed 176, 177 and 70 before the second pass; now 0, 0 and 1 |
| gitleaks on the exported copy | no leaks |
| Private strings (hosts, paths, emails, fleet names) in the export | none |
| Name on crates.io | free. On GitHub, other accounts already use it |

High and critical findings on real code, current files only:

| Repository | Before | Now | gitleaks 8.30.1 |
|---|---|---|---|
| chump (18,396 files) | 103 | 12 | 29 |
| requests | 3 | 4 | 4 |
| gin | 2 | 1 | 4 |
| supabase/auth | 32 | 3 | 189 |
| upshift-cli | 5 | 0 | 5 |
| express, ripgrep | 0 | 0 | 0 |

Fewer is not the same as better: gitleaks also guesses at generic keys, which we do not. The 12 in chump are test fixtures and the `.env.minimal` template.

## The embarrassing part

The version already in this repo was not fit to release. All of these are fixed, each with a test:

- `harden --install-hook` overwrote an existing pre-commit hook.
- The staged check passed with a live token if git colour was set to `always`, if the index was corrupt, or if the file was marked `-diff`.
- Files over 1 MB or not in UTF-8 were skipped without a word, and so was a second token on the same line.
- Private keys were recognised only by file name.
- One broken symlink stopped the whole scan.
- Committing the removal of a leaked `.env` was blocked.
- The README had the wrong exit codes and a command that did not exist.

### Second pass, same day

The first version of this file said "all of these are fixed" and recommended yes. A second attack, using keys from real generators, still got live secrets past it. Now fixed, each with a test that fails on the earlier code:

- **PGP private keys were never found.** The README said private keys were covered, but `gpg` puts a blank line after the header and the scanner gave up there. Commented-out keys, and keys squeezed onto one line in most styles, were missed too.
- Pasting a real key over a placeholder passed the pre-commit check, because only the changed lines were looked at.
- About 1 in 28 AWS key IDs, and 1 in 30 GitLab tokens, were ignored because they happen to contain no digit.
- A file whose name is not UTF-8 was skipped without a word. So was a tracked file missing from disk (deleted but not committed, or a sparse checkout).
- With git's `diff.relative` set, the staged check run from a subfolder saw only that subfolder.
- Scanning a bare repository said PASS without being able to read it.
- `portfolio` stopped at 50 repositories and could still exit 0. It now scans them all.

## If yes

```bash
tools/repo-sentinel/release/export.sh ~/Projects/repo-sentinel
cd ~/Projects/repo-sentinel && git init -b main && git add . && git commit -m "repo-sentinel 0.1.0"
gh repo create repairman29/repo-sentinel --public --source . --push
```

Prefer Apache-2.0, in line with your standing decision? Say so and the export changes before anything goes out. Publishing to crates.io is a separate call and can wait.
