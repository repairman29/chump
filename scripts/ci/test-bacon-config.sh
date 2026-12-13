#!/usr/bin/env bash
# INFRA-2245: assert bacon.toml parses and defines the 3 required jobs.
set -euo pipefail
cd "$(dirname "$0")/../.."

[ -f bacon.toml ] || { echo "FAIL: bacon.toml missing"; exit 1; }

python3 -I - <<'PY'
import sys
try:
    import tomllib
except ImportError:
    print("SKIP: tomllib unavailable"); sys.exit(0)
d = tomllib.load(open("bacon.toml", "rb"))
jobs = d.get("jobs", {})
for j in ("check", "clippy", "test-quick"):
    if j not in jobs:
        print(f"FAIL: missing job {j}"); sys.exit(1)
    if "command" not in jobs[j]:
        print(f"FAIL: job {j} has no command"); sys.exit(1)
print("OK: bacon.toml valid with check, clippy, test-quick")
PY
