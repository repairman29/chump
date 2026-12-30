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
"""

from __future__ import annotations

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
# Mechanical L1a classes a sub-floor model may complete, and only at xs/s effort.
# Every other class (code, architecture, or anything unrecognised) is L2.
L1A_MECHANICAL_CLASSES = frozenset(
    {"triage", "summarize", "scout", "format", "typo", "status", "brief", "classify", "lint"}
)
L1A_EFFORTS = frozenset({"xs", "s"})
# Sub-floor model families, matched as whole tokens of the model id. hydrogen and
# carbon are here because this repo serves its flash class on them (harness-cmd.sh
# maps flash/haiku to gemini-4-hydrogen; routing.yaml serves flash on carbon), so
# renaming the model must not launder it past the lock.
SUB_FLOOR_MODEL_TOKENS = frozenset(
    {"haiku", "flash", "flashlite", "ollama", "hydrogen", "carbon"}
)
SUB_FLOOR_RAILS = frozenset({"local_ollama", "ollama"})

_TITLE_PREFIX_RE = re.compile(r"^\s*(?:\[[^\]]*\]\s*|[A-Z][A-Z0-9-]*:\s*)*")
# The title must open with the mechanical job itself. A keyword anywhere else
# ("fix race in status endpoint") is coding work about that subject.
_MECHANICAL_TITLE_RE = (
    ("typo", re.compile(r"^(?:fix |correct )?(?:a |the )?typos?\b")),
    ("lint", re.compile(r"^(?:fix |run |clear )?lint(?: warnings?| errors?)?(?: in\b|$)")),
    ("format", re.compile(r"^(?:re)?format\b|^(?:run )?cargo fmt\b")),
    ("status", re.compile(r"^status (?:report|update|check|summary)\b")),
    ("brief", re.compile(r"^(?:write (?:a |the )?)?(?:\w+ )?brief(?:$| for\b| on\b)")),
    ("triage", re.compile(r"^triage\b")),
    ("summarize", re.compile(r"^summari[sz]e\b")),
    ("scout", re.compile(r"^scout\b")),
    ("classify", re.compile(r"^classify\b")),
)
_COMPOUND_WORK_RE = re.compile(
    r"\b(?:implement|add|build|refactor|rewrite|port|migrate|wire|design|create|replace)\b"
)


def is_sub_floor(rail: str, model_id: str) -> bool:
    """True for L1a models: haiku, flash-lite, flash (and its aliases), local_ollama."""
    if (rail or "").strip().lower().replace("-", "_") in SUB_FLOOR_RAILS:
        return True
    tokens = re.split(r"[^a-z0-9]+", (model_id or "").lower())
    return any(tok in SUB_FLOOR_MODEL_TOKENS for tok in tokens)


def is_l1a_gated(task_class: str, effort: str) -> bool:
    """True when this class and effort may complete on a sub-floor model."""
    return (task_class or "").strip().lower() in L1A_MECHANICAL_CLASSES and (
        effort or ""
    ).strip().lower() in L1A_EFFORTS


def receipt_task_class(
    effort: str, domain: str, skills_or_tags: str, title: str, priority: str = ""
) -> str:
    """Classify a gap for its completion receipt. Doubt resolves to L2 (`code`)."""
    eff = (effort or "").strip().lower()
    hay = f"{domain or ''} {skills_or_tags or ''} {title or ''}".lower()
    if eff in ("l", "xl") or "architect" in hay:
        return "architecture"
    if _is_floor_gap(priority, skills_or_tags, title):
        return "code"
    if any(kw in hay for kw in _FRONTIER_CODE_KEYWORDS) or _COMPOUND_WORK_RE.search(hay):
        return "code"
    tagged = re.search(r"\btask_class:([a-z_]+)", (skills_or_tags or "").lower())
    if tagged:
        return tagged.group(1)
    if (domain or "").strip().lower() == "triage":
        return "triage"
    head = _TITLE_PREFIX_RE.sub("", title or "").strip().lower()
    for cls, pattern in _MECHANICAL_TITLE_RE:
        if pattern.search(head):
            return cls
    return "code"


def _enforce_floor(
    model_class: str,
    priority: str,
    skills_or_tags: str,
    title: str,
    *,
    effort: str = "",
    domain: str = "",
    backend: str = "",
) -> str:
    mc = (model_class or "").strip().lower()
    be = (backend or "").strip().lower()
    if _is_floor_gap(priority, skills_or_tags, title):
        return "opus"
    # Opus 4.6+ floor on Claude paths: Sonnet and Haiku are retired.
    if be == "claude" or "sonnet" in mc or "haiku" in mc:
        return "opus"
    if mc in ("flash", "pro", "") or is_sub_floor("", mc):
        if not _is_bounded_lesser_capable(effort, domain, skills_or_tags, title):
            return "opus"
        # m-ch1mlock: never dispatch L2 work to a model whose completion receipt
        # the lock would reject.
        if not mc or is_sub_floor("", mc):
            task_class = receipt_task_class(effort, domain, skills_or_tags, title, priority)
            if not is_l1a_gated(task_class, effort):
                return "opus"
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
            effort=effort,
            domain=domain,
            backend=backend,
        )

    return _enforce_floor(
        fallback,
        priority,
        skills_or_tags,
        title,
        effort=effort,
        domain=domain,
        backend=backend,
    )


def main() -> int:
    gap_id = os.environ.get("GAP_ID", "")
    repo_root = os.environ.get("REPO_ROOT", ".")
    fallback = os.environ.get("FLEET_MODEL", "opus")

    # Read gap JSON from stdin to extract effort/domain/priority/tags for the picked gap.
    effort = ""
    domain = ""
    priority = ""
    skills_or_tags = ""
    title = ""
    try:
        raw = sys.stdin.read()
        if raw.strip():
            gaps = json.loads(raw)
            for g in gaps:
                if g.get("id") == gap_id:
                    effort = (g.get("effort") or "").lower()
                    domain = (g.get("domain") or "").lower()
                    priority = (g.get("priority") or "").upper()
                    skills_raw = g.get("skills_required") or g.get("tags") or ""
                    if isinstance(skills_raw, list):
                        skills_or_tags = ",".join(str(x) for x in skills_raw)
                    else:
                        skills_or_tags = str(skills_raw)
                    title = str(g.get("title") or "")
                    break
    except Exception:
        pass

    model = resolve_model(
        gap_id,
        effort,
        domain,
        repo_root,
        fallback,
        priority=priority,
        skills_or_tags=skills_or_tags,
        title=title,
    )
    print(model)
    return 0


if __name__ == "__main__":
    sys.exit(main())
