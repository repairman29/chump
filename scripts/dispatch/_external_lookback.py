#!/usr/bin/env python3
"""ZERO-WASTE-161: look-back for external_repo gaps.

An open external gap whose ID appears in a MERGED PR (title/body) or recent
commit of its target repo is already done — never hand it to an agent.

Test seam: CHUMP_LOOKBACK_FIXTURE=<json file> maps "owner/repo" ->
[{"number": N, "mergedAt": "...", "title": "...", "body": "..."}] (no gh calls).
"""
import json
import os
import re
import subprocess
import time


def external_repo_of(skills) -> str:
    """Return owner/repo from an `external_repo:owner/repo` skill, else ''."""
    if isinstance(skills, str):
        s = skills.strip()
        try:
            parsed = json.loads(s) if s.startswith("[") else None
        except Exception:
            parsed = None
        skills = parsed if isinstance(parsed, list) else re.split(r"[,\s]+", s)
    for sk in skills or []:
        sk = str(sk).strip()
        if sk.lower().startswith("external_repo:"):
            return sk.split(":", 1)[1].strip()
    return ""


def _mentions(gid: str, text: str) -> bool:
    return bool(re.search(r"(?<![A-Za-z0-9-])" + re.escape(gid) + r"(?![0-9])", text or ""))


def _gh_json(args):
    try:
        r = subprocess.run(["gh"] + args, capture_output=True, text=True, timeout=60)
        return json.loads(r.stdout) if r.returncode == 0 and r.stdout.strip() else None
    except Exception:
        return None


def find_merged_hit(repo: str, gid: str, cache_dir: str = "", ttl: int = 3600):
    """Return {'pr': N, 'date': 'YYYY-MM-DD', 'title': ..., 'kind': 'pr'|'commit'} or None."""
    if not repo or not gid:
        return None
    fx = os.environ.get("CHUMP_LOOKBACK_FIXTURE")
    if fx:
        for pr in json.load(open(fx)).get(repo, []):
            if _mentions(gid, pr.get("title", "") + " " + pr.get("body", "")):
                return {"kind": "pr", "pr": pr.get("number"),
                        "date": (pr.get("mergedAt") or "")[:10], "title": pr.get("title", "")}
        return None
    cache = os.path.join(cache_dir, "external-lookback-cache.json") if cache_dir else ""
    data = {}
    if cache and os.path.exists(cache):
        try:
            data = json.load(open(cache))
        except Exception:
            data = {}
    key = f"{repo}|{gid}"
    ent = data.get(key)
    if ent and time.time() - ent.get("ts", 0) < ttl:
        return ent.get("hit")
    hit = None
    prs = _gh_json(["pr", "list", "--repo", repo, "--state", "merged", "--search",
                    f"{gid} in:title,body", "--limit", "20",
                    "--json", "number,title,body,mergedAt"])
    for pr in prs or []:
        if _mentions(gid, (pr.get("title") or "") + " " + (pr.get("body") or "")):
            hit = {"kind": "pr", "pr": pr["number"],
                   "date": (pr.get("mergedAt") or "")[:10], "title": pr.get("title", "")}
            break
    if hit is None:
        cms = _gh_json(["api", f"repos/{repo}/commits?per_page=100"])
        for c in cms or []:
            msg = (c.get("commit") or {}).get("message", "")
            if _mentions(gid, msg):
                hit = {"kind": "commit", "pr": None,
                       "date": ((c.get("commit") or {}).get("committer") or {}).get("date", "")[:10],
                       "title": msg.splitlines()[0] if msg else "", "sha": c.get("sha", "")[:10]}
                break
    if cache and prs is not None:
        data[key] = {"ts": time.time(), "hit": hit}
        try:
            os.makedirs(cache_dir, exist_ok=True)
            json.dump(data, open(cache, "w"))
        except Exception:
            pass
    return hit


def evidence(repo: str, gid: str, hit: dict) -> str:
    ref = f"PR #{hit['pr']}" if hit.get("pr") else f"commit {hit.get('sha', '')}"
    return (f"ZERO-WASTE-161 look-back: {gid} named in merged {ref} of {repo} "
            f"on {hit.get('date', '?')} ({hit.get('title', '')[:80]})")
