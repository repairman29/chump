# Fleet binary-deploy authority (INFRA-8051)

**Live authority:** `scripts/ops/node-refresh-chump.sh` (systemd timer, Linux nodes).
After every successful refresh/skip it verifies the binary a worker's PATH
resolves `chump` to (`_verify_worker_path_binary`, ported from RESILIENT-408);
a stale earlier-on-PATH binary emits `binary_auto_deploy_failed
reason=worker_binary_sha_mismatch` plus a `halt_class_emit`.
Test: `scripts/ci/test-infra-8051-node-refresh-worker-path-verify.sh`.

**Dead, macOS-only (not the deploy authority):** `scripts/ops/auto-deploy.sh`,
`scripts/setup/refresh-runner-binary.sh`. Neither is scheduled on any live node.
