#!/usr/bin/env bash
# test-large-deletion-replay.sh - gate check-mass-deletion.sh and bot-merge.sh's
# scratch-commit guard on historical large-deletion PRs. Hermetic: no network,
# no cargo, no writes to this checkout.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
exec python3 "$ROOT/scripts/eval/test_large_deletion_replay.py"
