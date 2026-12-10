#!/usr/bin/env python3
"""RESILIENT-2346: drop check runs from superseded workflow runs.

stdin: `gh pr view --json statusCheckRollup,...` JSON. For every workflowName,
only checks from the LATEST run (highest run id parsed from detailsUrl
/actions/runs/<id>/) are kept. Checks without workflowName/run id are kept.
"""
import json, re, sys

d = json.load(sys.stdin)
checks = d.get("statusCheckRollup") or []

def run_id(c):
    m = re.search(r"/actions/runs/(\d+)", c.get("detailsUrl") or "")
    return int(m.group(1)) if m else None

latest = {}
for c in checks:
    w, r = c.get("workflowName"), run_id(c)
    if w and r is not None:
        latest[w] = max(latest.get(w, 0), r)
d["statusCheckRollup"] = [
    c for c in checks
    if not (c.get("workflowName") and run_id(c) is not None
            and run_id(c) < latest[c["workflowName"]])
]
json.dump(d, sys.stdout)
