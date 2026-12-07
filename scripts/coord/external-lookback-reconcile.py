#!/usr/bin/env python3
"""ZERO-WASTE-161: fold open external_repo gaps already merged in their target repo.

Marks the gap already_satisfied (needs_verification when tagged live_surface)
with a PR/date receipt. Never closes silently. --dry-run prints only.
GAP_JSON_FILE overrides `chump gap list`; CHUMP_BIN overrides the binary.
"""
import json
import os
import subprocess
import sys

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "dispatch"))
from _external_lookback import evidence, external_repo_of, find_merged_hit  # noqa: E402


def main() -> int:
    dry = "--dry-run" in sys.argv
    chump = os.environ.get("CHUMP_BIN", "chump")
    gf = os.environ.get("GAP_JSON_FILE")
    raw = open(gf).read() if gf else subprocess.run(
        [chump, "gap", "list", "--status", "open", "--json"], capture_output=True, text=True).stdout
    d = json.loads(raw or "[]")
    rows = d if isinstance(d, list) else d.get("gaps", [])
    cache_dir = os.path.join(os.environ.get("CHUMP_LOCK_DIR", ".chump-locks"))
    folded = 0
    for g in rows:
        gid, skills = g.get("id", ""), g.get("skills_required", "")
        repo = external_repo_of(skills)
        if not repo or g.get("status", "open") != "open":
            continue
        hit = find_merged_hit(repo, gid, cache_dir=cache_dir)
        if not hit:
            continue
        ev = evidence(repo, gid, hit)
        status = "needs_verification" if "live_surface" in str(skills) else "already_satisfied"
        print(f"{gid} -> {status}: {ev}")
        if not dry:
            subprocess.run([chump, "gap", "set", gid, "--status", status, "--add-note", ev], check=False)
        folded += 1
    print(f"external-lookback-reconcile: folded={folded}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
