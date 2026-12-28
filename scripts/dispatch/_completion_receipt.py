#!/usr/bin/env python3
"""Completion-Receipt Model Lock (m-ch1mlock).

Stamps which model did the work into worker PRs and rejects receipts where L2
coding or architecture work was completed on a sub-floor L1a model. Pure text in,
text out: no network, no gap store, no clock.

A receipt is one line of the PR body:

  Completion-Receipt: task_class=code effort=m node=cj rail=claude model_id=claude-opus-5-6

Usage:
  printf '%s' "$gap_json" | GAP_ID=X _completion_receipt.py stamp --node N --rail R --model-id M
  _completion_receipt.py verify < pr_body      exit 0 accepted, 1 rejected (reason on stdout)
  CHUMP_COMPLETION_RECEIPT=<line> _completion_receipt.py upsert < pr_body > new_body
"""

from __future__ import annotations

import argparse
import json
import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from _resolve_model import is_l1a_gated, is_sub_floor, receipt_task_class  # noqa: E402

PREFIX = "Completion-Receipt:"
FIELDS = ("task_class", "effort", "node", "rail", "model_id")
REQUIRED = ("task_class", "node", "rail", "model_id")
UNRESOLVED = frozenset({"", "unknown", "unresolved", "default"})
# scripts/coord/lib/arm-policy.sh honours any body line starting "Auto-merge: hold".
HOLD_PREFIX = "Auto-merge: hold (completion receipt rejected:"


def _clean(value: object) -> str:
    return re.sub(r"[^A-Za-z0-9._:/@+-]+", "_", str(value or "").strip()) or "unknown"


def find_gap(raw: str, gap_id: str) -> dict:
    """Find the gap in either worker shape: a bare list or {"gaps": [...]}."""
    try:
        data = json.loads(raw)
    except ValueError:
        return {}
    items = data.get("gaps", [data]) if isinstance(data, dict) else data
    if not isinstance(items, list):
        return {}
    return next((g for g in items if isinstance(g, dict) and g.get("id") == gap_id), {})


def build_receipt(gap: dict, node: str, rail: str, model_id: str) -> dict:
    skills = gap.get("skills_required") or gap.get("tags") or ""
    if isinstance(skills, list):
        skills = ",".join(str(x) for x in skills)
    effort = str(gap.get("effort") or "").lower()
    return {
        "task_class": receipt_task_class(
            effort,
            str(gap.get("domain") or ""),
            str(skills),
            str(gap.get("title") or ""),
            str(gap.get("priority") or ""),
        ),
        "effort": effort,
        "node": node,
        "rail": rail,
        "model_id": model_id,
    }


def format_receipt(receipt: dict) -> str:
    return PREFIX + "".join(f" {k}={_clean(receipt.get(k))}" for k in FIELDS)


def parse_receipts(text: str) -> list[dict]:
    found = []
    for line in text.splitlines():
        line = line.strip()
        if line.startswith(PREFIX):
            pairs = (tok.split("=", 1) for tok in line[len(PREFIX):].split() if "=" in tok)
            found.append({k: v for k, v in pairs})
    return found


def verify_receipt(receipt: dict) -> tuple[bool, str]:
    missing = [k for k in REQUIRED if str(receipt.get(k) or "").lower() in UNRESOLVED]
    if missing:
        return False, "incomplete receipt, unresolved " + ",".join(missing)
    task_class, effort = receipt["task_class"], receipt.get("effort", "")
    rail, model_id = receipt["rail"], receipt["model_id"]
    if not is_sub_floor(rail, model_id):
        return True, "model at or above floor"
    if is_l1a_gated(task_class, effort):
        return True, f"mechanical {task_class}/{effort} permitted on L1a"
    return False, f"{task_class}/{effort or 'unknown'} is L2 work on sub-floor {rail}/{model_id}"


def verify_text(text: str) -> tuple[bool, str]:
    receipts = parse_receipts(text)
    if len(receipts) != 1:
        return False, f"expected exactly 1 completion receipt, found {len(receipts)}"
    return verify_receipt(receipts[0])


def upsert(body: str, receipt_line: str) -> str:
    """Replace any receipt in the body with this one, holding auto-merge if rejected."""
    kept = [
        ln for ln in body.splitlines() if not ln.strip().startswith((PREFIX, HOLD_PREFIX))
    ]
    lines = [receipt_line.strip()]
    ok, reason = verify_text(receipt_line)
    if not ok:
        lines += ["", f"{HOLD_PREFIX} {reason})"]
    return ("\n".join(kept).rstrip() + "\n\n" + "\n".join(lines)).lstrip("\n") + "\n"


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Completion-Receipt Model Lock")
    sub = parser.add_subparsers(dest="cmd", required=True)
    stamp = sub.add_parser("stamp")
    for flag in ("--node", "--rail", "--model-id"):
        stamp.add_argument(flag, required=True)
    sub.add_parser("verify")
    sub.add_parser("upsert")
    args = parser.parse_args(argv)
    text = sys.stdin.read()

    if args.cmd == "stamp":
        gap = find_gap(text, os.environ.get("GAP_ID", ""))
        print(format_receipt(build_receipt(gap, args.node, args.rail, args.model_id)))
        return 0
    if args.cmd == "upsert":
        line = os.environ.get("CHUMP_COMPLETION_RECEIPT", "")
        sys.stdout.write(upsert(text, line) if line.strip() else text)
        return 0
    ok, reason = verify_text(text)
    print(f"{'ACCEPTED' if ok else 'REJECTED'}: {reason}")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
