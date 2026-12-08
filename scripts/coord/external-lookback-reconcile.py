#!/usr/bin/env python3
"""external-lookback-reconcile.py — ZERO-WASTE-161.

Look-back reconcile for external_repo:<owner>/<repo> gaps. INFRA-154 auto-close
only watches chump's own merged PR titles, so an external gap already fixed by
a merged PR in the *target* repo stayed open and the picker handed it to an
agent that honestly no-op'd. This scans each target repo's merged PRs + recent
commits for the gap ID and, on a hit:

  * marks the gap already_satisfied (or needs_verification for live-surface
    gaps) via `chump gap set`, with the PR number + date as evidence
    (never a silent close), and
  * records the hit in a ledger (JSON) that the picker consults so it refuses
    to dispatch the gap even if the status write failed / was needs_verification.

Usage:
  external-lookback-reconcile.py [--apply] [--gaps-json FILE] [--ledger FILE]
                                 [--min-interval-s N]
Env:
  GH_BIN     gh executable (default: gh)     CHUMP_BIN  chump executable
  CHUMP_LOCK_DIR / CHUMP_REPO  ledger location (.chump-locks/external-lookback-hits.json)
No new secrets: relies on the ambient `gh auth`.
"""
import argparse, json, os, re, subprocess, sys, time

LIVE_SURFACE_RE = re.compile(r"\b(live|deployed?|production|prod|vercel|dns|domain|smoke)\b", re.I)


def ledger_path(arg=None):
    if arg:
        return arg
    d = os.environ.get("CHUMP_LOCK_DIR") or os.path.join(
        os.environ.get("CHUMP_REPO") or os.getcwd(), ".chump-locks")
    return os.path.join(d, "external-lookback-hits.json")


def load_ledger(path):
    try:
        with open(path) as f:
            d = json.load(f)
        return d if isinstance(d, dict) else {}
    except Exception:
        return {}


def external_repo(g):
    raw = " ".join(str(g.get(k) or "") for k in ("skills_required", "notes"))
    for tok in re.split(r"[,\s\[\]\"']+", raw):
        if tok.startswith("external_repo:"):
            v = tok[len("external_repo:"):]
            if re.fullmatch(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+", v):
                return v
    return None


def gh_json(gh, args):
    r = subprocess.run([gh] + args, capture_output=True, text=True, timeout=120)
    if r.returncode != 0:
        raise RuntimeError(r.stderr.strip()[:200])
    return json.loads(r.stdout or "[]")


def scan_repo(gh, repo):
    """Return list of (text, ref, date) for merged PRs + recent commits."""
    out = []
    prs = gh_json(gh, ["pr", "list", "--repo", repo, "--state", "merged", "--limit", "300",
                       "--json", "number,title,body,mergedAt,headRefName"])
    for p in prs:
        text = " ".join(str(p.get(k) or "") for k in ("title", "body", "headRefName"))
        out.append((text, "PR #%s" % p.get("number"), (p.get("mergedAt") or "")[:10]))
    try:
        commits = gh_json(gh, ["api", "repos/%s/commits?per_page=100" % repo])
        for c in commits:
            cm = c.get("commit", {})
            out.append((cm.get("message", ""), "commit %s" % str(c.get("sha", ""))[:8],
                        (cm.get("committer", {}).get("date") or "")[:10]))
    except Exception:
        pass  # commits are best-effort; PRs are the primary signal
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--apply", action="store_true")
    ap.add_argument("--gaps-json")
    ap.add_argument("--ledger")
    ap.add_argument("--min-interval-s", type=int, default=0)
    a = ap.parse_args()
    gh = os.environ.get("GH_BIN", "gh")
    chump = os.environ.get("CHUMP_BIN", "chump")
    lp = ledger_path(a.ledger)

    stamp = lp + ".ran"
    if a.min_interval_s and os.path.exists(stamp) and time.time() - os.path.getmtime(stamp) < a.min_interval_s:
        print("external-lookback: ran recently, skipping")
        return 0

    if a.gaps_json:
        gaps = json.load(open(a.gaps_json))
    else:
        r = subprocess.run([chump, "gap", "list", "--status", "open", "--json"],
                           capture_output=True, text=True)
        gaps = json.loads(r.stdout or "[]")
    if isinstance(gaps, dict):
        gaps = gaps.get("gaps", [])

    by_repo = {}
    for g in gaps:
        if g.get("status", "open") != "open":
            continue
        repo = external_repo(g)
        if repo and g.get("id"):
            by_repo.setdefault(repo, []).append(g)

    ledger = load_ledger(lp)
    for repo, gs in by_repo.items():
        try:
            items = scan_repo(gh, repo)
        except Exception as e:
            print("external-lookback: %s scan failed: %s" % (repo, e), file=sys.stderr)
            continue
        for g in gs:
            gid = g["id"]
            pat = re.compile(r"(?<![A-Za-z0-9-])%s(?![A-Za-z0-9-])" % re.escape(gid))
            hit = next(((ref, d) for (t, ref, d) in items if pat.search(t)), None)
            if not hit:
                continue
            ref, date = hit
            status = ("needs_verification"
                      if LIVE_SURFACE_RE.search(" ".join(str(g.get(k) or "") for k in ("title", "description")))
                      else "already_satisfied")
            evidence = "ZERO-WASTE-161 look-back: %s named in merged %s in %s (%s)" % (gid, ref, repo, date)
            entry = {"repo": repo, "ref": ref, "date": date, "status": status, "evidence": evidence}
            print("external-lookback: HIT %s -> %s [%s]" % (gid, status, evidence))
            if a.apply:
                cmd = [chump, "gap", "set", gid, "--status", status]
                m = re.match(r"PR #(\d+)", ref)
                if m and status == "already_satisfied":
                    cmd += ["--closed-pr", m.group(1)]
                r = subprocess.run(cmd, capture_output=True, text=True,
                                   env=dict(os.environ, CHUMP_REPO=os.environ.get("CHUMP_REPO", os.getcwd())))
                entry["applied"] = r.returncode == 0
                subprocess.run([chump, "gap", "set", gid, "--notes", evidence],
                               capture_output=True, text=True)
            ledger[gid] = entry

    os.makedirs(os.path.dirname(lp) or ".", exist_ok=True)
    with open(lp, "w") as f:
        json.dump(ledger, f, indent=1)
    open(stamp, "w").close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
