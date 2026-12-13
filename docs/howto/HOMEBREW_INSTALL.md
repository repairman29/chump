# Installing Chump via Homebrew

Chump can be installed on macOS (and Linux with Homebrew) using the official tap.

## Prerequisites

Before installing, ensure you have the following:

- **Rust toolchain** — Chump is built from source. Install via [rustup](https://rustup.rs/):
  ```bash
  curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh
  ```
  Minimum required Rust version: 1.75 (stable).

- **sqlite3** — Chump uses SQLite for persistent state. On macOS this is bundled via Homebrew when you install chump. On Linux you may need to install `libsqlite3-dev` (Debian/Ubuntu) or `sqlite-devel` (Fedora/RHEL) first.

- **Homebrew** — Install from [brew.sh](https://brew.sh/) if you don't have it:
  ```bash
  /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
  ```

## Install

```bash
brew tap repairman29/chump
brew install chump
```

This will:
1. Add the `repairman29/chump` tap (pointing to `https://github.com/repairman29/chump`).
2. Build the `chump` binary from source using `cargo build --release`.
3. Install the binary to your Homebrew prefix (e.g. `/opt/homebrew/bin/chump` on Apple Silicon).
4. Install `sqlite` as a runtime dependency.

The build takes 2–5 minutes on a modern machine (compiling Rust from scratch).

## Verify the install

```bash
chump --version
```

## Upgrade

```bash
brew update && brew upgrade chump
```

## Uninstall

```bash
brew uninstall chump
brew untap repairman29/chump
```

## Tap repository

The formula lives in the tap repo, not in this repo:
`https://github.com/repairman29/homebrew-chump/blob/main/Formula/chump.rb`
(cargo-dist generates and publishes it on every release tag; it depends on the
`chumpd` formula from the same tap, so `brew install chump` installs both).

Homebrew locates it automatically when you run `brew tap repairman29/chump`.

## Notes

- The binary currently requires macOS code signing and notarization for Gatekeeper approval on macOS 13+. If you encounter a "cannot be opened because the developer cannot be verified" error, run:
  ```bash
  xattr -d com.apple.quarantine $(which chump)
  ```
  This will be resolved in a future release when CI signing is wired up.

- On Apple Silicon (M-series), the build defaults to `aarch64-apple-darwin`. Intel Macs build `x86_64-apple-darwin`. Cross-compilation is not required — Homebrew picks the native target automatically.

## Troubleshooting

### Formula not found / "No available formula"

If `brew tap repairman29/chump` succeeds but `brew install chump` fails with "No available formula",
the tap repository may be out of sync or the formula was not published correctly:

```bash
# Verify the tap was added
brew tap-info repairman29/chump

# Update Homebrew caches and try again
brew update
brew install chump
```

If it still fails, check that the formula is in the tap:
```bash
# View the tap directory
open https://github.com/repairman29/chump/tree/main/Formula
```

### build from source takes too long

The first Homebrew build from source can take 5–15 minutes (depending on machine specs).
To use pre-built bottles (binary packages) if available:

```bash
# Check if a bottle exists
brew info chump | grep bottle

# If a bottle is available, Homebrew will use it automatically
brew install chump
```

### Code signing error on macOS 13+

On macOS 13 and later, Gatekeeper may prevent running the unsigned binary. Remove the quarantine attribute:

```bash
xattr -d com.apple.quarantine $(which chump)
chump --version  # Should now work
```

This will be resolved in a future release when CI code signing is wired up (tracked in INFRA-172).

### Formula references stale SHA256 or version

The formula is auto-generated and published by CI on every release tag. If you see
a checksum mismatch or version mismatch after `brew update`:

1. Verify that the release was tagged correctly: `git tag -l | tail -5` on the main repo
2. Check the GitHub Actions workflow: https://github.com/repairman29/chump/actions/workflows/release.yml
3. If the release succeeded, force Homebrew to fetch the latest formula:
   ```bash
   brew update
   brew install --force chump
   ```

If manual tap updates are needed (e.g., if the auto-publish job fails), see the
[Release Procedure](../process/RELEASE.md) manual fallback section.
