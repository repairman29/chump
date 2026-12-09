#!/usr/bin/env python3
"""vercel-resolve (INFRA-8174, slice 1 of INFRA-8170) — the one sanctioned Vercel target resolver.

Maps a repo slug / project name / domain to the VERIFIED Vercel project via the live API
(project link.repo is ground truth; domains via GET /v9/projects/<id>/domains), falling back
to a cached registry (~/.chump/vercel-registry.json, slice 3). Exits non-zero with the resolve
procedure when a name cannot be verified; NEVER echoes back a guessed name. Never prints the token.

Exit: 0 verified, 1 not verified / ambiguous, 2 usage/env error.
Env: VERCEL_TOKEN (or the vercel CLI auth.json), VERCEL_TEAM_ID,
     VERCEL_RESOLVE_REGISTRY (cache path), VERCEL_RESOLVE_FIXTURE (offline JSON; tests).
"""
import json, os, sys, urllib.request, urllib.error

STEPS = """\
Resolve procedure (do NOT guess a project/alias/domain name):
  1. vercel-resolve --list                 # every verified project (live API)
  2. Vercel API: GET https://api.vercel.com/v9/projects  -> link.repo is ground truth
  3. Domains:    GET https://api.vercel.com/v9/projects/<id>/domains
  4. Or MCP list_deployments -> meta.githubRepo for the repo slug
  5. Registrar domains: see porkbun hosting-integrations.md
Then re-run: vercel-resolve <repo|project|domain>"""


def token():
    t = os.environ.get("VERCEL_TOKEN")
    if t:
        return t.strip()
    for p in ("~/.local/share/com.vercel.cli/auth.json", "~/.config/com.vercel.cli/auth.json"):
        try:
            return json.load(open(os.path.expanduser(p))).get("token")
        except (OSError, ValueError):
            pass
    return None


def api(path, tok):
    team = os.environ.get("VERCEL_TEAM_ID")
    url = "https://api.vercel.com" + path
    if team:
        url += ("&" if "?" in url else "?") + "teamId=" + team
    req = urllib.request.Request(url, headers={"Authorization": "Bearer " + tok})
    with urllib.request.urlopen(req, timeout=20) as r:
        return json.load(r)


def norm(p, domains):
    link = p.get("link") or {}
    repo = link.get("repo") or ""
    if link.get("org") and "/" not in repo:
        repo = link["org"] + "/" + repo
    return {"id": p.get("id"), "name": p.get("name"), "repo": repo,
            "domains": sorted(set(domains))}


def live():
    fx = os.environ.get("VERCEL_RESOLVE_FIXTURE")
    if fx:
        d = json.load(open(fx))
        return [norm(p, d.get("domains", {}).get(p["id"], [])) for p in d["projects"]], "fixture"
    tok = token()
    if not tok:
        raise RuntimeError("no Vercel token")
    projs = api("/v9/projects?limit=100", tok).get("projects", [])
    out = []
    for p in projs:
        doms = list(((p.get("targets") or {}).get("production") or {}).get("alias", []))
        try:
            doms += [d["name"] for d in api("/v9/projects/%s/domains" % p["id"], tok).get("domains", [])]
        except (urllib.error.URLError, KeyError):
            pass
        out.append(norm(p, doms))
    return out, "live"


def cached():
    path = os.environ.get("VERCEL_RESOLVE_REGISTRY", os.path.expanduser("~/.chump/vercel-registry.json"))
    try:
        d = json.load(open(path))
    except (OSError, ValueError):
        return None
    return [norm({"id": p.get("id"), "name": p.get("name"), "link": {"repo": p.get("repo")}},
                 p.get("domains", [])) for p in d.get("projects", [])], "cache"


def match(projs, q):
    q = q.lower().strip().removeprefix("https://").rstrip("/")
    def keys(p):
        return [p["name"] or "", p["repo"], p["repo"].split("/")[-1]] + p["domains"]
    exact = [p for p in projs if any(q == k.lower() for k in keys(p) if k)]
    if exact:
        return exact
    return [p for p in projs if any(q in k.lower() for k in keys(p) if k)]


def show(p, src, as_json):
    prod = next((d for d in p["domains"] if not d.endswith(".vercel.app")), None) or \
        (p["domains"][0] if p["domains"] else "")
    alias = next((d for d in p["domains"] if d.endswith(".vercel.app")), "")
    rec = {"id": p["id"], "name": p["name"], "repo": p["repo"], "prod_domain": prod,
           "prod_alias": alias, "source": src}
    if as_json:
        print(json.dumps(rec))
    else:
        print("%s/%s" % (p["name"], prod))
        for k in ("id", "repo", "prod_domain", "prod_alias", "source"):
            print("  %s: %s" % (k, rec[k]))


def main(argv):
    as_json = "--json" in argv
    args = [a for a in argv if not a.startswith("--")]
    if not args and "--list" not in argv:
        print("usage: vercel-resolve [--json] [--list] <repo|project|domain>", file=sys.stderr)
        return 2
    src, projs = None, None
    try:
        projs, src = live()
    except Exception as e:  # noqa: BLE001 — any live failure falls back to cache
        c = cached()
        if c:
            projs, src = c
            print("warning: live API unavailable (%s); using cached registry" % type(e).__name__, file=sys.stderr)
    if projs is None:
        print("UNVERIFIED: Vercel API and cached registry both unavailable.\n" + STEPS, file=sys.stderr)
        return 1
    if "--list" in argv:
        for p in projs:
            show(p, src, as_json)
        return 0
    hits = match(projs, args[0])
    if len(hits) == 1:
        show(hits[0], src, as_json)
        return 0
    if hits:
        print("AMBIGUOUS: '%s' matches %d verified projects: %s" %
              (args[0], len(hits), ", ".join(h["name"] for h in hits)), file=sys.stderr)
    else:
        print("UNVERIFIED: '%s' matches no verified Vercel project (source=%s)." % (args[0], src), file=sys.stderr)
    print(STEPS, file=sys.stderr)
    return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
