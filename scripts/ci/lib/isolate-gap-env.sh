#!/usr/bin/env bash
# scripts/ci/lib/isolate-gap-env.sh — INFRA-9823 (consolidates INFRA-9829)
#
# Single shared helper that clears every env var able to route a CI test's
# `chump gap ...` writes OUT of its tempdir, so fixtures never leak into a live
# fleet store when the suite runs on a node with fleet env exported:
#
#   canonical gap-server routing (src/gap_route.rs, src/cli_dispatch/gap_modes.rs,
#   src/gap_file.rs):
#     CHUMP_GAP_SERVER  CHUMP_GAP_SERVER_MODE  CHUMP_STORE_API_URL
#     CHUMP_GAP_API_URL CHUMP_GAP_URL
#   host state DB override:
#     CHUMP_STATE_DB
#   team-store shadow dual-write (crates/chump-gap-store/src/shadow.rs —
#   every reserve/set/claim/ship/close POSTs to CHUMP_TEAM_URL when
#   CHUMP_STORE_SHADOW=1) and the node.env team-store selector:
#     CHUMP_STORE_SHADOW CHUMP_TEAM_URL CHUMP_STORE_BACKEND
#
# Both CI lints (test-ci-gap-reserve-isolation-lint.sh, test-ci-gap-reserve-
# env-guard.sh) treat sourcing this file as unsetting all required vars, so a
# future new routing var is added HERE once instead of on ~40 inline lines.
# Keep in sync with chump_test_sandbox_setup (scripts/coord/lib/test-sandbox.sh)
# and REMOTE_GAP_SERVER_VARS (crates/chump-test-helpers/src/sandbox.rs);
# test-ci-gap-reserve-isolation-lint.sh asserts the shell copies agree.
#
# Usage (before the first `chump gap` call and before pointing CHUMP_REPO /
# CHUMP_STATE_DB at your tempdir):
#   # shellcheck source=lib/isolate-gap-env.sh
#   source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/isolate-gap-env.sh"

unset CHUMP_GAP_SERVER \
      CHUMP_GAP_SERVER_MODE \
      CHUMP_STORE_API_URL \
      CHUMP_GAP_API_URL \
      CHUMP_GAP_URL \
      CHUMP_STATE_DB \
      CHUMP_STORE_SHADOW \
      CHUMP_TEAM_URL \
      CHUMP_STORE_BACKEND
