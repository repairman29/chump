#!/usr/bin/env python3
"""INFRA-471: resolve per-gap Claude model class from routing.yaml.

Reads gap JSON from stdin (same chump gap list --json format as the picker),
finds the gap matching GAP_ID env var, derives its task_class from the gap ID
prefix, then walks routing.yaml to find the first matching route's model_class.

Usage (worker.sh):
  printf '%s' "$gap_json" | GAP_ID=INFRA-123 REPO_ROOT=... python3 _resolve_model.py

Prints: haiku | sonnet | opus  (or the current FLEET_MODEL if no route matches)

task_class derivation (mirrors crates/chump-orchestrator/src/dispatch.rs):
  COG-*                 → cognition
  EVAL-* / RESEARCH-*   → research
  INFRA-*               → coord
  (all others)          → ""

m-ch1mlock: Completion-Receipt Model Lock. The same file also stamps and
verifies the worker completion receipt, so the router and the lock share one
definition of "sub-floor" and cannot disagree:

  printf '%s' "$gap_json" | GAP_ID=... _resolve_model.py receipt-stamp \\
      --node N --rail R --model-id M      # prints one-line receipt JSON
  _resolve_model.py receipt-verify        # stdin: receipt JSON or a PR body
  _resolve_model.py receipt-upsert --receipt JSON   # stdin: PR body, stdout: new body

receipt-verify exits 0 (accepted), 1 (rejected) or 2 (usage error).
"""

from __future__ import annotations

import argparse
import json
import os
import re
import sys
from pathlib import Path


def task_class_for_gap_id(gap_id: str) -> str:
    upper = gap_id.strip().upper()
    if upper.startswith("COG-"):
        return "cognition"
    if upper.startswith(("EVAL-", "RESEARCH-")):
        return "research"
    if upper.startswith("INFRA-"):
        return "coord"
    return ""


def _parse_inline_yaml_value(raw: str):
    """Parse a simple scalar or list from a YAML inline value string."""
    raw = raw.strip()
    if raw.startswith("[") and raw.endswith("]"):
        # List: [l, xl]
        inner = raw[1:-1]
        return [item.strip() for item in inner.split(",") if item.strip()]
    return raw


def _parse_inline_dict(raw: str) -> dict:
    """Parse a YAML inline dict like { task_class: cognition } or { effort: [l, xl] }."""
    raw = raw.strip().lstrip("{").rstrip("}")
    result: dict = {}
    # Split on ", " but not inside [ ]
    parts: list[str] = []
    depth = 0
    current = ""
    for ch in raw:
        if ch == "[":
            depth += 1
            current += ch
        elif ch == "]":
            depth -= 1
            current += ch
        elif ch == "," and depth == 0:
            parts.append(current)
            current = ""
        else:
            current += ch
    if current.strip():
        parts.append(current)
    for part in parts:
        if ":" not in part:
            continue
        k, _, v = part.partition(":")
        result[k.strip()] = _parse_inline_yaml_value(v)
    return result


def load_routing_yaml(path: str) -> dict:
    """Load routing.yaml. Tries PyYAML first; falls back to hand-rolled parser."""
    try:
        import yaml  # type: ignore
        with open(path) as f:
            return yaml.safe_load(f) or {}
    except ImportError:
        pass
    return _parse_routing_yaml_fallback(path)


def _parse_routing_yaml_fallback(path: str) -> dict:
    """Minimal hand-rolled parser for routing.yaml structure (no PyYAML required)."""
    routes: list[dict] = []
    current: dict | None = None

    with open(path) as f:
        for raw_line in f:
            line = raw_line.rstrip()
            stripped = line.lstrip()

            if re.match(r"- match:", stripped):
                current = {"match": {}, "model_class": ""}
                routes.append(current)
                m = re.search(r"\{(.+)\}", stripped)
                if m:
                    current["match"] = _parse_inline_dict(m.group(1))
            elif current is not None:
                if re.match(r"model_class:", stripped):
                    current["model_class"] = stripped.split("model_class:", 1)[1].strip()

    return {"routes": routes}


_BOUNDED_LESSER_DOMAINS = frozenset({"docs", "doc", "triage", "chore"})
_BOUNDED_LESSER_KEYWORDS = (
    "readme",
    "doc",
    "docs",
    "comment",
    "typo",
    "lint",
    "format",
    "banner",
    "changelog",
    "triage",
    "copy",
    "label",
)
_FRONTIER_CODE_KEYWORDS = (
    "rust",
    "auth",
    "security",
    "cascade",
    "orchestrat",
    "concurren",
    "deadlock",
    "race",
    "schema",
    "migration",
    "sqlite",
    "preflight",
    "sandbox",
)


def _is_floor_gap(priority: str, skills_or_tags: str, title: str) -> bool:
    """INFRA-8177 + Opus-first floor: P0/critical or keystone/unwedge gaps must route to opus."""
    p = (priority or "").strip().upper()
    if p in ("P0", "CRITICAL"):
        return True
    hay = f"{skills_or_tags or ''} {title or ''}".lower()
    for kw in ("keystone", "unwedge"):
        if kw in hay:
            return True
    return False


def _is_bounded_lesser_capable(effort: str, domain: str, skills_or_tags: str, title: str) -> bool:
    """Return True only for bounded xs/s tasks that lesser models reliably handle without waste."""
    eff = (effort or "").strip().lower()
    if eff not in ("xs", "s"):
        return False
    dom = (domain or "").strip().lower()
    hay = f"{dom} {skills_or_tags or ''} {title or ''}".lower()
    if any(kw in hay for kw in _FRONTIER_CODE_KEYWORDS):
        return False
    if eff == "xs":
        return True
    if dom in _BOUNDED_LESSER_DOMAINS:
        return True
    return any(kw in hay for kw in _BOUNDED_LESSER_KEYWORDS)


# ── Completion-Receipt Model Lock (m-ch1mlock) ───────────────────────────────
# L1a = mechanical work a sub-floor model may complete, at xs/s only.
# Everything else, including a class we do not recognise, is L2.
L1A_TASK_CLASSES = frozenset(
    {"triage", "summarize", "scout", "format", "typo", "status", "brief", "classify", "lint"}
)
L1A_EFFORTS = frozenset({"xs", "s"})
# "status" and "brief" are ordinary nouns in coding titles, so they count only
# as an explicit tag or domain, never from the title.
_L1A_TITLE_VERBS = ("triage", "summarize", "scout", "format", "classify", "lint")
_CODING_TITLE_RE = re.compile(
    r"\b(add|adds|bug|build|crash\w*|fail\w*|fix\w*|implement\w*|refactor\w*|"
    r"rewrite|wire|port|support|test|tests|leak\w*|lose\w*|broken|engine|parser)\b"
)
# haiku, flash and flash-lite, plus the Gemini 4 names those classes run as here:
# harness-cmd.sh maps haiku/flash to hydrogen, routing.yaml maps flash to carbon.
_SUB_FLOOR_MODEL_RE = re.compile(r"(?<![a-z])(haiku|flash|carbon|hydrogen|ollama)(?![a-z])")
_SUB_FLOOR_RAILS = frozenset({"local_ollama", "local-ollama", "ollama"})
_UNPROVEN_VALUES = frozenset({"", "unknown", "default", "none", "null"})
RECEIPT_FIELDS = ("task_class", "node", "rail", "model_id")
RECEIPT_PREFIX = "Completion-Receipt:"
_RECEIPT_LINE_RE = re.compile(r"^Completion-Receipt:[ \t]*(.*?)[ \t]*\r?$", re.MULTILINE)


def is_sub_floor(model_id: str, rail: str = "") -> bool:
    """True when the model (or the rail serving it) is below the L2 floor."""
    if (rail or "").strip().lower() in _SUB_FLOOR_RAILS:
        return True
    return bool(_SUB_FLOOR_MODEL_RE.search((model_id or "").lower()))


def receipt_task_class(
    gap_id: str, effort: str, domain: str, priority: str, skills_or_tags: str, title: str
) -> str:
    """Classify a task for its receipt. Defaults to an L2 class when in doubt."""
    eff = (effort or "").strip().lower()
    dom = (domain or "").strip().lower()
    ttl = (title or "").strip().lower()
    routed = task_class_for_gap_id(gap_id)
    if routed in ("cognition", "research"):
        return routed

    hay = f"{dom} {skills_or_tags or ''} {ttl}".lower()
    mechanical_ok = (
        eff in L1A_EFFORTS
        and not _is_floor_gap(priority, skills_or_tags, title)
        and not any(kw in hay for kw in _FRONTIER_CODE_KEYWORDS)
    )
    if mechanical_ok:
        tags = [t for t in re.split(r"[^a-z0-9_-]+", (skills_or_tags or "").lower()) if t]
        for candidate in [*tags, dom]:
            if candidate in L1A_TASK_CLASSES:
                return candidate
        # Drop "[m-xxxx]" and pillar prefixes such as "EFFECTIVE:".
        bare = re.sub(r"^(\[[^\]]*\]\s*|[a-z-]+:\s*)+", "", ttl)
        if re.match(r"(fix(es)?\s+)?(a\s+)?typos?\b", bare):
            return "typo"
        verb = bare.split(" ", 1)[0]
        if verb in _L1A_TITLE_VERBS and not _CODING_TITLE_RE.search(bare):
            return verb

    if eff in ("l", "xl") or "architect" in hay:
        return "architecture"
    return "coding"


def build_receipt(gap: dict, gap_id: str, node: str, rail: str, model_id: str) -> dict:
    def clean(value: str) -> str:
        return re.sub(r"[^A-Za-z0-9._:/@+-]+", "_", (value or "").strip())[:120]

    f = _gap_fields(gap)
    return {
        "gap_id": clean(gap_id),
        "task_class": receipt_task_class(gap_id, **f),
        "effort": clean(f["effort"]),
        "node": clean(node),
        "rail": clean(rail),
        "model_id": clean(model_id),
    }


def verify_receipt(receipt: object) -> tuple[bool, str]:
    """Return (accepted, reason). Pure: depends only on the receipt itself."""
    if not isinstance(receipt, dict):
        return False, "receipt is not a JSON object"
    for field in RECEIPT_FIELDS:
        value = receipt.get(field)
        if not isinstance(value, str) or value.strip().lower() in _UNPROVEN_VALUES:
            return False, f"receipt field {field} is missing or unproven"
    task_class = receipt["task_class"].strip().lower()
    effort = str(receipt.get("effort") or "").strip().lower()
    model_id, rail = receipt["model_id"], receipt["rail"]
    if not is_sub_floor(model_id, rail):
        return True, f"{model_id} on {rail} meets the L2 floor"
    if task_class in L1A_TASK_CLASSES and effort in L1A_EFFORTS:
        return True, f"L1a class {task_class} at {effort} may run on {model_id}"
    return False, (
        f"task_class={task_class} effort={effort or 'unset'} may not complete on "
        f"sub-floor model {model_id} (rail {rail})"
    )


def parse_receipt(text: str) -> tuple[object, str]:
    """Read a receipt from raw JSON or a PR body. Returns (receipt or None, error)."""
    raw = (text or "").strip()
    if not raw.startswith("{"):
        lines = _RECEIPT_LINE_RE.findall(text or "")
        if len(lines) != 1:
            return None, f"expected exactly one {RECEIPT_PREFIX} line, found {len(lines)}"
        raw = lines[0]
    try:
        return json.loads(raw), ""
    except ValueError:
        return None, "receipt is not valid JSON"


def upsert_receipt(body: str, receipt_json: str) -> str:
    """Return the PR body carrying exactly one receipt line."""
    stripped = _RECEIPT_LINE_RE.sub("", body or "").rstrip()
    line = f"{RECEIPT_PREFIX} {receipt_json}"
    return f"{stripped}\n\n{line}\n" if stripped else f"{line}\n"


def _enforce_floor(
    model_class: str,
    priority: str,
    skills_or_tags: str,
    title: str,
    *,
    gap_id: str = "",
    effort: str = "",
    domain: str = "",
    backend: str = "",
) -> str:
    mc = (model_class or "").strip().lower()
    if _is_floor_gap(priority, skills_or_tags, title):
        return "opus"
    if mc in ("haiku", "flash", "sonnet", "pro", ""):
        if not _is_bounded_lesser_capable(effort, domain, skills_or_tags, title):
            return "opus"
        if (backend or "").strip().lower() == "claude" and mc in ("haiku", "flash", ""):
            return "sonnet"
        # m-ch1mlock: never route work to a model its receipt would be rejected for.
        if not mc or is_sub_floor(mc):
            task_class = receipt_task_class(
                gap_id, effort, domain, priority, skills_or_tags, title
            )
            if task_class not in L1A_TASK_CLASSES:
                return "sonnet"
    return model_class


def resolve_model(
    gap_id: str,
    effort: str,
    domain: str,
    repo_root: str,
    fallback: str,
    priority: str = "",
    skills_or_tags: str = "",
    title: str = "",
) -> str:
    backend = os.environ.get("FLEET_BACKEND", os.environ.get("CHUMP_WORK_BACKEND", ""))
    routing_path = os.path.join(repo_root, "docs", "dispatch", "routing.yaml")
    if not os.path.exists(routing_path):
        return _enforce_floor(
            fallback,
            priority,
            skills_or_tags,
            title,
            gap_id=gap_id,
            effort=effort,
            domain=domain,
            backend=backend,
        )

    config = load_routing_yaml(routing_path)
    task_class = task_class_for_gap_id(gap_id)
    prio_upper = (priority or "").strip().upper()

    for route in config.get("routes", []):
        match = route.get("match", {})
        model_class = (route.get("model_class") or "").strip()
        if not model_class:
            continue

        # All-match semantics: every key in `match` must match.
        if "task_class" in match:
            if match["task_class"] != task_class:
                continue
        if "effort" in match:
            allowed = match["effort"]
            if isinstance(allowed, str):
                allowed = [allowed]
            if effort not in allowed:
                continue
        if "priority" in match:
            allowed_p = match["priority"]
            if isinstance(allowed_p, str):
                allowed_p = [allowed_p]
            allowed_p_upper = [str(x).strip().upper() for x in allowed_p]
            if not prio_upper or prio_upper not in allowed_p_upper:
                continue

        return _enforce_floor(
            model_class,
            priority,
            skills_or_tags,
            title,
            gap_id=gap_id,
            effort=effort,
            domain=domain,
            backend=backend,
        )

    return _enforce_floor(
        fallback,
        priority,
        skills_or_tags,
        title,
        gap_id=gap_id,
        effort=effort,
        domain=domain,
        backend=backend,
    )


def _gap_fields(gap: dict) -> dict:
    skills = gap.get("skills_required") or gap.get("tags") or ""
    if isinstance(skills, list):
        skills = ",".join(str(x) for x in skills)
    return {
        "effort": str(gap.get("effort") or "").lower(),
        "domain": str(gap.get("domain") or "").lower(),
        "priority": str(gap.get("priority") or "").upper(),
        "skills_or_tags": str(skills),
        "title": str(gap.get("title") or ""),
    }


def _find_gap(raw: str, gap_id: str) -> dict:
    """Find a gap in `chump gap list --json` (a list) or a hopper claim ({"gaps": [...]})."""
    try:
        data = json.loads(raw)
    except ValueError:
        return {}
    items = data.get("gaps") if isinstance(data, dict) else data
    for g in items if isinstance(items, list) else []:
        if isinstance(g, dict) and g.get("id") == gap_id:
            return g
    return {}


def receipt_main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(prog="_resolve_model.py")
    sub = parser.add_subparsers(dest="cmd", required=True)
    stamp = sub.add_parser("receipt-stamp")
    for flag in ("--node", "--rail", "--model-id"):
        stamp.add_argument(flag, required=True)
    sub.add_parser("receipt-verify")
    upsert = sub.add_parser("receipt-upsert")
    upsert.add_argument("--receipt", required=True)
    args = parser.parse_args(argv)

    text = sys.stdin.read()
    if args.cmd == "receipt-stamp":
        gap_id = os.environ.get("GAP_ID", "")
        receipt = build_receipt(
            _find_gap(text, gap_id), gap_id, args.node, args.rail, args.model_id
        )
        print(json.dumps(receipt, separators=(",", ":")))
        return 0
    if args.cmd == "receipt-upsert":
        sys.stdout.write(upsert_receipt(text, args.receipt))
        return 0
    receipt, error = parse_receipt(text)
    accepted, reason = (False, error) if error else verify_receipt(receipt)
    print(f"{'ACCEPTED' if accepted else 'REJECTED'}: {reason}")
    return 0 if accepted else 1


def main() -> int:
    gap_id = os.environ.get("GAP_ID", "")
    repo_root = os.environ.get("REPO_ROOT", ".")
    fallback = os.environ.get("FLEET_MODEL", "opus")

    # Read gap JSON from stdin to extract effort/domain/priority/tags for the picked gap.
    raw = ""
    try:
        raw = sys.stdin.read()
    except Exception:
        pass
    fields = _gap_fields(_find_gap(raw, gap_id)) if raw.strip() else {
        "effort": "",
        "domain": "",
        "priority": "",
        "skills_or_tags": "",
        "title": "",
    }

    model = resolve_model(
        gap_id,
        fields["effort"],
        fields["domain"],
        repo_root,
        fallback,
        priority=fields["priority"],
        skills_or_tags=fields["skills_or_tags"],
        title=fields["title"],
    )
    print(model)
    return 0


if __name__ == "__main__":
    sys.exit(receipt_main(sys.argv[1:]) if len(sys.argv) > 1 else main())
