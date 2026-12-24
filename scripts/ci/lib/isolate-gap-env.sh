#!/usr/bin/env bash
# scripts/ci/lib/isolate-gap-env.sh — INFRA-9829
#
# Source from any tempdir-scoped CI test script that invokes `chump gap ...`
# (especially `gap reserve`, `gap set`, `gap ship`, `gap close`, `gap link-pr`).
# Clears canonical-server routing and store-override env vars inherited from
# fleet nodes (CHUMP_GAP_SERVER_MODE, CHUMP_GAP_SERVER, CHUMP_STORE_API_URL,
# CHUMP_GAP_API_URL, CHUMP_GAP_URL, CHUMP_STATE_DB) so fixture writes stay
# strictly inside the test's tempdir and never leak into the live canonical
# state.db or fail closed against a remote store.
#
# Usage (before setting CHUMP_REPO / CHUMP_STATE_DB to your tempdir):
#   # shellcheck source=lib/isolate-gap-env.sh
#   source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/isolate-gap-env.sh"

unset CHUMP_GAP_SERVER_MODE \
      CHUMP_GAP_SERVER \
      CHUMP_STORE_API_URL \
      CHUMP_GAP_API_URL \
      CHUMP_GAP_URL \
      CHUMP_STATE_DB
