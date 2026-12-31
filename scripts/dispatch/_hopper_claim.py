#!/usr/bin/env python3
"""Single-Hopper (missions.db) claim adapter for Chump workers (m-37af53cb).

One brain: when the worker runs with CHUMP_HOPPER_SOURCE=missions_db it
leases work ONLY from the Single Hopper mission console API instead of
auto-selecting from the local gap store. The mode is an explicit opt-in:
CHIEF_PRIME_API_BASE being present in the ambient environment is NOT enough
to turn it on (the default stays the legacy gap store). This module is the
claim bridge + CLI entrypoint used by scripts/dispatch/worker.sh.

API contract (mission console):
  GET  {base}/api/missions?status=active&limit=40      -> {"items": [...]}
  POST {base}/api/missions/{id}/action
       {"action": "set_status", "status": "active", "owner": w, "actor": w, "note": ...}
       {"action": "progress", "actor": w, "note": ...}
       {"action": "awaiting_merge", "actor": w, "pr_url": url, "note": ...}

Lease rules (fail closed — an item we cannot positively clear is skipped):
  * only status == "active" items, never one that already has a pr_url
  * repo must be on the allowlist (CHUMP_HOPPER_REPO_ALLOW, CSV of owner/name;
    worker.sh defaults it to this checkout's own repo) and must not match any
    entry in the sovereign blocklist (CHUMP_HOPPER_SOVEREIGN_REPOS, CSV of
    case-insensitive substrings, supplied by the operator's environment)
  * FLEET_FREEZE_SELF_MUTATION: fleet-ops missions need overseer approval
    (overseer_approved true, source in jeff/overseer/console, or
    autonomy_mode == deep_prime)
  * 12h lease TTL: an item owned by another Chump worker is skipped until its
    lease is older than CHUMP_HOPPER_LEASE_TTL_S (default 43200)
  * local cooldown: mission IDs listed in CHUMP_HOPPER_EXCLUDE (CSV, set by
    worker.sh from its cooldown files) are skipped, so a mission that just
    failed on this worker is not re-leased every cycle

CLI:
  _hopper_claim.py mode                       # prints missions_db | gaps
  _hopper_claim.py pick [--out FILE] [--dry-run]
  _hopper_claim.py progress <id> <note>
  _hopper_claim.py awaiting-merge --mission-id <id> --pr-url <url> [--note N]
      (positional `awaiting-merge <id> <pr_url> [note]` is also accepted)
Exit codes: 0 ok / claimed, 1 nothing leasable or rejected, 2 transport error.
"""
from __future__ import annotations

import argparse
import datetime as _dt
import json
import os
import re
import socket
import sys
import urllib.error
import urllib.parse
import urllib.request

FLEET_OPS_REPO = "repairman29/fleet-ops"
APPROVED_SOURCES = ("jeff", "overseer", "console")
WORKER_PREFIX = "chump-worker-"
MISSION_ID_RE = re.compile(r"^m-[0-9a-zA-Z_-]{6,20}$")
PR_URL_RE = re.compile(r"^https?://\S+$")
PRIORITY_RANK = {"P0": 0, "P1": 1, "P2": 2, "P3": 3}
DEFAULT_TTL_S = 12 * 3600


class HopperTransportError(Exception):
    """Hopper unreachable / 5xx — caller must NOT fall back off-hopper."""


def hopper_mode(env=None) -> str:
    """missions_db ONLY on an explicit CHUMP_HOPPER_SOURCE=missions_db.

    Anything else — unset, empty, any other value — is the legacy gap store,
    even when CHIEF_PRIME_API_BASE is set: that variable is ambient on fleet
    hosts for unrelated tooling, so it must never switch the picker implicitly.
    """
    env = os.environ if env is None else env
    src = (env.get("CHUMP_HOPPER_SOURCE") or "").strip().lower()
    return "missions_db" if src == "missions_db" else "gaps"


def worker_id(env=None) -> str:
    env = os.environ if env is None else env
    explicit = (env.get("CHUMP_HOPPER_WORKER_ID") or "").strip()
    if explicit:
        return explicit
    agent = (env.get("AGENT_ID") or env.get("WORKER_ID") or "0").strip() or "0"
    host = socket.gethostname().split(".")[0] or "host"
    return f"{WORKER_PREFIX}{host}-{agent}"


def _csv(value) -> list:
    return [p.strip().lower() for p in (value or "").split(",") if p.strip()]


def _truthy(value) -> bool:
    if isinstance(value, bool):
        return value
    return str(value or "").strip().lower() in ("1", "true", "yes", "on")


def _parse_ts(value):
    if value in (None, ""):
        return None
    if isinstance(value, (int, float)):
        return float(value)
    try:
        text = str(value).strip().replace("Z", "+00:00")
        parsed = _dt.datetime.fromisoformat(text)
        if parsed.tzinfo is None:
            parsed = parsed.replace(tzinfo=_dt.timezone.utc)
        return parsed.timestamp()
    except ValueError:
        return None


def skip_reason(item, *, me, allow, sovereign, now, ttl_s=DEFAULT_TTL_S, exclude=()):
    """Return None if `item` is leasable by `me`, else a short reason."""
    mid = str(item.get("id") or "")
    if not MISSION_ID_RE.match(mid):
        return "bad_id"
    if mid.lower() in exclude:
        return "local_cooldown"
    if str(item.get("status") or "").lower() != "active":
        return "not_active"
    if str(item.get("pr_url") or "").strip():
        return "has_pr"
    repo = str(item.get("repo") or "").strip().lower()
    if not repo:
        return "no_repo"
    if any(block in repo for block in sovereign):
        return "sovereign_repo"
    if not allow or repo not in allow:
        return "repo_not_allowlisted"
    if repo == FLEET_OPS_REPO:
        approved = (
            _truthy(item.get("overseer_approved"))
            or str(item.get("source") or "").lower() in APPROVED_SOURCES
            or str(item.get("autonomy_mode") or "").lower() == "deep_prime"
        )
        if not approved:
            return "self_mutation_frozen"
    owner = str(item.get("owner") or "").strip()
    if owner and owner != me and owner.startswith(WORKER_PREFIX):
        leased_at = None
        for key in ("claimed_at", "lease_at", "updated_at"):
            leased_at = _parse_ts(item.get(key))
            if leased_at is not None:
                break
        # Unknown lease age => treat as live (fail closed).
        if leased_at is None or (now - leased_at) < ttl_s:
            return "leased_by_other_worker"
    return None


def select(items, **kw):
    """Leasable items, best first (priority, then hopper order)."""
    ranked = []
    for idx, item in enumerate(items or []):
        if isinstance(item, dict) and skip_reason(item, **kw) is None:
            ranked.append((PRIORITY_RANK.get(str(item.get("priority") or ""), 9), idx, item))
    ranked.sort(key=lambda t: (t[0], t[1]))
    return [t[2] for t in ranked]


def _request(base, path, payload=None, timeout=10.0):
    url = base.rstrip("/") + path
    data = None
    headers = {"Accept": "application/json"}
    if payload is not None:
        data = json.dumps(payload).encode("utf-8")
        headers["Content-Type"] = "application/json"
    token = (os.environ.get("CHIEF_PRIME_API_TOKEN") or "").strip()
    if token:
        headers["Authorization"] = f"Bearer {token}"
    req = urllib.request.Request(url, data=data, headers=headers,
                                 method="POST" if data is not None else "GET")
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            body = resp.read().decode("utf-8", "replace")
            return resp.status, (json.loads(body) if body.strip() else {})
    except urllib.error.HTTPError as exc:
        if exc.code >= 500:
            raise HopperTransportError(f"HTTP {exc.code}") from exc
        return exc.code, {}
    except (urllib.error.URLError, OSError, ValueError) as exc:
        raise HopperTransportError(str(exc)) from exc


def list_active(base, limit=40):
    status, body = _request(base, f"/api/missions?status=active&limit={int(limit)}")
    if status != 200:
        return []
    items = body.get("items") if isinstance(body, dict) else body
    return items if isinstance(items, list) else []


def post_action(base, mission_id, payload) -> bool:
    if not MISSION_ID_RE.match(mission_id):
        return False
    path = f"/api/missions/{urllib.parse.quote(mission_id, safe='')}/action"
    status, _ = _request(base, path, payload)
    return 200 <= status < 300


def claim(base, mission_id, me) -> bool:
    return post_action(base, mission_id, {
        "action": "set_status", "status": "active", "owner": me, "actor": me,
        "note": f"Chump worker ({me}) claimed mission",
    })


def report_progress(base, mission_id, me, note) -> bool:
    return post_action(base, mission_id, {"action": "progress", "actor": me, "note": note})


def report_awaiting_merge(base, mission_id, me, pr_url, note="") -> bool:
    return post_action(base, mission_id, {
        "action": "awaiting_merge", "actor": me, "pr_url": pr_url,
        "note": note or f"Chump worker ({me}) opened PR",
    })


def as_gap(item) -> dict:
    """Gap-shaped view of a mission so worker.sh's per-gap plumbing works."""
    return {
        "id": item.get("id"),
        "title": item.get("title") or "",
        "description": item.get("description") or "",
        "priority": item.get("priority") or "P2",
        "status": "open",
        "domain": "MISSION",
        "effort": item.get("effort") or "m",
        "repo": item.get("repo") or "",
        "source": "single_hopper",
        # m-455f59e5: who filed it; lib/worker-posture.sh tightens holler work.
        "origin_source": item.get("source") or "",
    }


def pick_and_claim(base, *, me, allow, sovereign, ttl_s=DEFAULT_TTL_S, dry_run=False, now=None,
                   exclude=()):
    now = _dt.datetime.now(_dt.timezone.utc).timestamp() if now is None else now
    for item in select(list_active(base), me=me, allow=allow, sovereign=sovereign,
                       now=now, ttl_s=ttl_s, exclude=exclude):
        if dry_run or claim(base, str(item["id"]), me):
            return item
    return None


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    sub = parser.add_subparsers(dest="cmd", required=True)
    sub.add_parser("mode")
    p_pick = sub.add_parser("pick")
    p_pick.add_argument("--out")
    p_pick.add_argument("--dry-run", action="store_true")
    p_prog = sub.add_parser("progress")
    p_prog.add_argument("mission_id")
    p_prog.add_argument("note")
    p_am = sub.add_parser("awaiting-merge")
    p_am.add_argument("pos", nargs="*", metavar="ID PR_URL [NOTE]")
    p_am.add_argument("--mission-id", dest="mission_id", default="")
    p_am.add_argument("--pr-url", dest="pr_url", default="")
    p_am.add_argument("--note", default="")
    args = parser.parse_args(argv)
    if args.cmd == "awaiting-merge":
        pos = list(args.pos)
        args.mission_id = (args.mission_id or (pos.pop(0) if pos else "")).strip()
        args.pr_url = (args.pr_url or (pos.pop(0) if pos else "")).strip()
        args.note = args.note or (pos.pop(0) if pos else "")
        # Fail closed before any network I/O: a blank or non-URL pr_url would
        # record a mission as awaiting merge with nothing to merge.
        if not MISSION_ID_RE.match(args.mission_id) or not PR_URL_RE.match(args.pr_url):
            print("hopper: awaiting-merge needs --mission-id m-<id> and --pr-url http(s)://...",
                  file=sys.stderr)
            return 1

    if args.cmd == "mode":
        print(hopper_mode())
        return 0

    base = (os.environ.get("CHIEF_PRIME_API_BASE") or "").strip()
    if not base:
        print("hopper: CHIEF_PRIME_API_BASE unset", file=sys.stderr)
        return 1
    me = worker_id()
    try:
        if args.cmd == "pick":
            try:
                ttl_s = int(os.environ.get("CHUMP_HOPPER_LEASE_TTL_S") or DEFAULT_TTL_S)
            except ValueError:
                ttl_s = DEFAULT_TTL_S
            item = pick_and_claim(
                base, me=me,
                allow=_csv(os.environ.get("CHUMP_HOPPER_REPO_ALLOW")),
                sovereign=_csv(os.environ.get("CHUMP_HOPPER_SOVEREIGN_REPOS")),
                ttl_s=ttl_s,
                exclude=_csv(os.environ.get("CHUMP_HOPPER_EXCLUDE")),
                dry_run=args.dry_run or _truthy(os.environ.get("CHUMP_FLEET_DRY_RUN")),
            )
            if item is None:
                return 1
            if args.out:
                with open(args.out, "w", encoding="utf-8") as fh:
                    json.dump({"gaps": [as_gap(item)]}, fh)
            print(item["id"])
            return 0
        if args.cmd == "progress":
            return 0 if report_progress(base, args.mission_id, me, args.note) else 1
        return 0 if report_awaiting_merge(base, args.mission_id, me, args.pr_url, args.note) else 1
    except HopperTransportError as exc:
        print(f"hopper: transport error: {exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
