#!/usr/bin/env python3
"""_diff_line_mutants.py — RESILIENT-2332.

Deterministic, bounded diff-line mutation runner for `mutants-organ-tick.sh`.
Covers ship-gate PRs that `cargo-mutants` cannot mutate:
  1. Non-Rust ship gates (bash scripts such as scripts/coord/bot-merge.sh,
     scripts/git-hooks/*, and workflow YAML files under .github/workflows/*).
  2. Rust gate diffs where `cargo-mutants` ran cleanly and found zero mutatable
     function bodies (e.g. static table entries in crates/chump-preflight/src/preflight.rs).

Invariants (fail closed — never produce a false pass):
  - Zero CHUMP_* env var reads; all inputs and bounds are explicit CLI args.
  - All --gate-file and --test-script paths are validated strictly inside
    --worktree, and --test-script is restricted to scripts/ci/test-*.sh.
  - Baseline run is mandatory: if ANY candidate test fails, errors, or times out
    on the unmutated worktree, exits non-zero and prints nothing to stdout.
  - Bash mutants are syntax-checked with `bash -n`; unviable mutants are dropped.
  - Each applied mutant is restored unconditionally in a `finally` block.
  - Timeouts during mutant execution are recorded as `SURVIVED (timeout)`,
    matching `cargo-mutants`'s `timeout.txt` handling in `mutants-organ-tick.sh`.
  - If zero viable mutants can be generated or executed, exits non-zero and
    prints nothing to stdout so the caller posts no record (PR stays held).
"""

from __future__ import annotations

import argparse
import os
import re
import subprocess
import sys
import tempfile
import time
from dataclasses import dataclass
from typing import List, Optional, Sequence, Tuple

TEST_SCRIPT_RE = re.compile(r"^scripts/ci/test-[A-Za-z0-9._-]+\.sh$")
HUNK_RE = re.compile(r"^@@ -\d+(?:,\d+)? \+(\d+)(?:,\d+)? @@")
SHELL_SHEBANG_RE = re.compile(r"^#!.*\b(?:ba|da|z|k)?sh\b")

SHELL_STRUCTURAL_EXACT = {
    "fi", "done", "esac", ";;", ";&", ";;&", "{", "}", "else", "then", "do", "(", ")",
}
SHELL_CONTROL_PREFIXES = (
    "if ", "elif ", "case ", "for ", "while ", "until ", "select ", "function ",
)
SHELL_EXIT_NZ_RE = re.compile(r"(^|[;&|{(]\s*|\b(?:then|else|do)\s+)(exit\s+([1-9][0-9]*))\b")
SHELL_RET_NZ_RE = re.compile(r"(^|[;&|{(]\s*|\b(?:then|else|do)\s+)(return\s+([1-9][0-9]*))\b")
SHELL_EXIT_Z_RE = re.compile(r"(^|[;&|{(]\s*|\b(?:then|else|do)\s+)(exit\s+0)\b")
SHELL_RET_Z_RE = re.compile(r"(^|[;&|{(]\s*|\b(?:then|else|do)\s+)(return\s+0)\b")
SHELL_ASSIGN_RE = re.compile(
    r'^(\s*(?:(?:local|export|readonly|declare)\s+(?:-[a-zA-Z]+\s+)*)?)([A-Za-z_][A-Za-z0-9_]*)=("[^"]*"|\x27[^\x27]*\x27|[^\s#;]+)(\s*(?:#.*)?)$'
)
SHELL_FUNC_DEF_RE = re.compile(r"^\s*[A-Za-z_][A-Za-z0-9_-]*\s*\(\s*\)\s*\{?\s*$")

YAML_IF_RE = re.compile(r"^(\s*(?:-\s+)?)if:\s+(.+?)\s*$")
YAML_RUN_RE = re.compile(r"^(\s*(?:-\s+)?)run:\s+(?![|>][-+]?\s*$)(.+?)\s*$")
YAML_BLOCK_OPEN_RE = re.compile(r"^\s*(?:-\s+)?[A-Za-z0-9_.-]+:\s*(?:[|>][-+]?)?\s*(?:#.*)?$")
YAML_LIST_NAME_RE = re.compile(r"^\s*-\s+name:\s+")

RUST_STRING_RE = re.compile(r'"([^"\\]{2,})"')


@dataclass(frozen=True)
class CandidateMutant:
    rel_path: str
    line_idx: int          # 0-based index in file lines
    line_no: int           # 1-based line number for reporting
    priority: int          # lower number = higher semantic priority
    desc: str
    mutated_line: str      # includes original line ending


def _eprint(msg: str) -> None:
    sys.stderr.write(f"[diff-line-mutants] {msg}\n")


def _safe_rel_path(worktree_real: str, raw: str) -> Optional[Tuple[str, str]]:
    rel = raw.strip()
    while rel.startswith("./"):
        rel = rel[2:]
    if not rel or os.path.isabs(raw) or ".." in rel.split("/"):
        return None
    full = os.path.realpath(os.path.join(worktree_real, rel))
    if full != worktree_real and not full.startswith(worktree_real + os.sep):
        return None
    if not os.path.isfile(full):
        return None
    return rel, full


def parse_added_lines(diff_text: str, allowed_files: set[str]) -> List[Tuple[str, int, str]]:
    """Return list of (rel_path, 1-based new_line_no, line_text) for + lines."""
    results: List[Tuple[str, int, str]] = []
    cur_file: Optional[str] = None
    new_line = 0
    in_hunk = False

    for raw in diff_text.splitlines():
        if raw.startswith("diff --git "):
            in_hunk = False
            cur_file = None
            m = re.match(r"^diff --git a/.+ b/(.+)$", raw)
            if m:
                cand = m.group(1).strip()
                if cand in allowed_files:
                    cur_file = cand
            continue
        if cur_file is None:
            continue
        if raw.startswith("+++ "):
            if raw.strip() == "+++ /dev/null":
                cur_file = None
            continue
        if raw.startswith("--- "):
            continue
        if raw.startswith("@@ "):
            hm = HUNK_RE.match(raw)
            if hm:
                new_line = int(hm.group(1))
                in_hunk = True
            else:
                in_hunk = False
            continue
        if not in_hunk:
            continue
        if raw.startswith("+"):
            results.append((cur_file, new_line, raw[1:]))
            new_line += 1
        elif raw.startswith(" "):
            new_line += 1
    return results


def locate_line(lines: Sequence[str], approx_line_no: int, expected: str) -> Optional[int]:
    """Find 0-based index matching expected text near approx_line_no (within ±5)."""
    target = expected.rstrip("\r\n")
    idx0 = approx_line_no - 1
    if 0 <= idx0 < len(lines) and lines[idx0].rstrip("\r\n") == target:
        return idx0
    for delta in range(1, 6):
        for cand in (idx0 - delta, idx0 + delta):
            if 0 <= cand < len(lines) and lines[cand].rstrip("\r\n") == target:
                return cand
    return None


def _line_ending(line: str) -> str:
    if line.endswith("\r\n"):
        return "\r\n"
    if line.endswith("\n"):
        return "\n"
    return ""


def _is_shell_file(rel_path: str, lines: Sequence[str]) -> bool:
    if rel_path.endswith(".sh") or rel_path.startswith("scripts/git-hooks/"):
        return True
    if lines and SHELL_SHEBANG_RE.match(lines[0]):
        return True
    return False


def _is_yaml_file(rel_path: str) -> bool:
    return rel_path.endswith(".yml") or rel_path.endswith(".yaml")


def _bash_syntax_ok(lines: Sequence[str]) -> bool:
    tmp_path = None
    try:
        with tempfile.NamedTemporaryFile("w", suffix=".sh", delete=False, encoding="utf-8") as tf:
            tf.writelines(lines)
            tmp_path = tf.name
        proc = subprocess.run(
            ["bash", "-n", tmp_path],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            timeout=10,
            check=False,
        )
        return proc.returncode == 0
    except Exception:
        return False
    finally:
        if tmp_path and os.path.exists(tmp_path):
            try:
                os.unlink(tmp_path)
            except OSError:
                pass


def _mutate_shell_line(rel_path: str, lines: Sequence[str], idx: int) -> Optional[CandidateMutant]:
    orig = lines[idx]
    eol = _line_ending(orig)
    body = orig.rstrip("\r\n")
    stripped = body.strip()
    if not stripped or stripped.startswith("#") or stripped in SHELL_STRUCTURAL_EXACT:
        return None
    if "<<" in body or SHELL_FUNC_DEF_RE.match(body):
        return None

    indent = body[: len(body) - len(body.lstrip(" \t"))]
    proposals: List[Tuple[int, str, str]] = []

    # 1. Non-zero exit / return at command position -> 0
    m = SHELL_EXIT_NZ_RE.search(body)
    if m:
        mut = body[: m.start(2)] + "exit 0" + body[m.end(2) :]
        proposals.append((1, f"replace exit {m.group(3)} with exit 0", mut))
    m = SHELL_RET_NZ_RE.search(body)
    if m:
        mut = body[: m.start(2)] + "return 0" + body[m.end(2) :]
        proposals.append((1, f"replace return {m.group(3)} with return 0", mut))
    if re.search(r"(^|[;&|{(]\s*|\b(?:then|else|do)\s+)_bm_fail\b", body):
        proposals.append((1, "disable _bm_fail call", f"{indent}: # mutant-disabled _bm_fail"))

    # 2. Zero exit / return at command position -> 1
    m = SHELL_EXIT_Z_RE.search(body)
    if m:
        mut = body[: m.start(2)] + "exit 1" + body[m.end(2) :]
        proposals.append((2, "replace exit 0 with exit 1", mut))
    m = SHELL_RET_Z_RE.search(body)
    if m:
        mut = body[: m.start(2)] + "return 1" + body[m.end(2) :]
        proposals.append((2, "replace return 0 with return 1", mut))

    # 3. Condition / comparison flips
    if any(tok in body for tok in ("if ", "elif ", "[[", "[ ", " && ", " || ")):
        for src, dst, label in (
            (" == ", " != ", "flip == to !="),
            (" != ", " == ", "flip != to =="),
            (" -eq ", " -ne ", "flip -eq to -ne"),
            (" -ne ", " -eq ", "flip -ne to -eq"),
            (" -gt ", " -le ", "flip -gt to -le"),
            (" -ge ", " -lt ", "flip -ge to -lt"),
            (" -lt ", " -ge ", "flip -lt to -ge"),
            (" -le ", " -gt ", "flip -le to -gt"),
            (" && ", " || ", "flip && to ||"),
            (" || ", " && ", "flip || to &&"),
        ):
            if src in body:
                proposals.append((3, label, body.replace(src, dst, 1)))
                break
        if re.search(r"\bif\s+!\s+", body):
            mut = re.sub(r"\bif\s+!\s+", "if ", body, count=1)
            proposals.append((3, "drop negation on if !", mut))
        elif re.search(r"\[\[\s+!\s+", body):
            mut = re.sub(r"\[\[\s+!\s+", "[[ ", body, count=1)
            proposals.append((3, "drop negation in [[ !", mut))
        elif re.search(r"\[\[\s+-([a-zA-Z])\s+", body):
            mut = re.sub(r"\[\[\s+(-[a-zA-Z])\s+", r"[[ ! \1 ", body, count=1)
            proposals.append((3, "invert unary test in [[", mut))

    # 4. Assignment corruption
    am = SHELL_ASSIGN_RE.match(body)
    if am:
        var = am.group(2)
        mut = f'{am.group(1)}{var}="__MUTANT__"{am.group(4)}'
        if mut != body:
            proposals.append((4, f"corrupt assignment {var}", mut))

    # 5. Standalone statement disable (skip control/line-continuation/case patterns)
    if (
        not proposals
        and not any(stripped.startswith(p) for p in SHELL_CONTROL_PREFIXES)
        and not stripped.endswith(("\\", "{", "then", "do", "|", "&&", "||", "(", ")"))
        and not re.match(r"^[^#\"']+\)\s*$", stripped)
    ):
        proposals.append((5, "disable added statement", f"{indent}: # mutant-deleted"))

    for prio, desc, mut_body in proposals:
        if mut_body == body:
            continue
        trial = list(lines)
        trial[idx] = mut_body + eol
        if _bash_syntax_ok(trial):
            return CandidateMutant(rel_path, idx, idx + 1, prio, desc, mut_body + eol)
    return None


def _next_nonblank_indent(lines: Sequence[str], idx: int) -> int:
    for j in range(idx + 1, len(lines)):
        s = lines[j].rstrip("\r\n")
        if not s.strip() or s.lstrip().startswith("#"):
            continue
        return len(s) - len(s.lstrip(" "))
    return 0


def _mutate_yaml_line(rel_path: str, lines: Sequence[str], idx: int) -> Optional[CandidateMutant]:
    orig = lines[idx]
    eol = _line_ending(orig)
    body = orig.rstrip("\r\n")
    stripped = body.strip()
    if not stripped or stripped.startswith("#"):
        return None
    if YAML_BLOCK_OPEN_RE.match(body) or YAML_LIST_NAME_RE.match(body):
        return None

    indent = body[: len(body) - len(body.lstrip(" "))]
    cur_ind = len(indent)

    # 1. Embedded exit N at command position -> exit 0
    m = SHELL_EXIT_NZ_RE.search(body)
    if m:
        mut = body[: m.start(2)] + "exit 0" + body[m.end(2) :]
        return CandidateMutant(rel_path, idx, idx + 1, 1, f"replace exit {m.group(3)} with exit 0", mut + eol)

    # 2. if: <cond> -> if: false
    im = YAML_IF_RE.match(body)
    if im and im.group(2).strip().lower() != "false":
        mut = f"{im.group(1)}if: false"
        return CandidateMutant(rel_path, idx, idx + 1, 2, "replace if condition with false", mut + eol)

    # 3. Single-line run: <cmd> -> run: true
    rm = YAML_RUN_RE.match(body)
    if rm and rm.group(2).strip() != "true":
        mut = f"{rm.group(1)}run: true"
        return CandidateMutant(rel_path, idx, idx + 1, 2, "replace run command with true", mut + eol)

    # 4. Comparison flip inside embedded run script / expression
    if " == " in body:
        return CandidateMutant(rel_path, idx, idx + 1, 3, "flip == to !=", body.replace(" == ", " != ", 1) + eol)
    if " != " in body:
        return CandidateMutant(rel_path, idx, idx + 1, 3, "flip != to ==", body.replace(" != ", " == ", 1) + eol)

    # 5. Leaf line comment-out (only when next non-blank line is not indented deeper)
    if _next_nonblank_indent(lines, idx) <= cur_ind and not stripped.startswith("- "):
        return CandidateMutant(rel_path, idx, idx + 1, 5, "comment out YAML line", f"{indent}# mutant-deleted{eol}")

    return None


def _mutate_rust_static_line(rel_path: str, lines: Sequence[str], idx: int) -> Optional[CandidateMutant]:
    """Fallback for 0-mutant Rust gate diffs (e.g. static table entries in preflight.rs)."""
    orig = lines[idx]
    eol = _line_ending(orig)
    body = orig.rstrip("\r\n")
    stripped = body.strip()
    if (
        not stripped
        or stripped.startswith("//")
        or stripped.startswith("/*")
        or stripped.startswith("*")
        or stripped in {"{", "}", "[", "]", "];", "};", "),", ");"}
    ):
        return None
    indent = body[: len(body) - len(body.lstrip(" \t"))]

    # 1. Self-contained tuple/table row ending in comma, e.g. ("gate", "scripts/ci/test-x.sh"),
    if stripped.startswith("(") and stripped.endswith("),"):
        return CandidateMutant(rel_path, idx, idx + 1, 2, "remove static table entry", f"{indent}// mutant-deleted{eol}")

    # 2. String literal mutation (e.g. script path or gate name inside a static slice)
    sm = RUST_STRING_RE.search(body)
    if sm:
        mut = body[: sm.start()] + '"__MUTANT__"' + body[sm.end() :]
        return CandidateMutant(rel_path, idx, idx + 1, 3, "corrupt static string literal", mut + eol)

    # 3. Boolean literal flip
    if re.search(r"\btrue\b", body):
        mut = re.sub(r"\btrue\b", "false", body, count=1)
        return CandidateMutant(rel_path, idx, idx + 1, 3, "flip true to false", mut + eol)
    if re.search(r"\bfalse\b", body):
        mut = re.sub(r"\bfalse\b", "true", body, count=1)
        return CandidateMutant(rel_path, idx, idx + 1, 3, "flip false to true", mut + eol)

    return None


def generate_mutants(
    worktree_real: str,
    diff_text: str,
    gate_files: Sequence[Tuple[str, str]],
    max_mutants: int,
) -> List[CandidateMutant]:
    # Prioritize non-ci.yml gate files ahead of .github/workflows/ci.yml
    ordered = sorted(gate_files, key=lambda pair: (1 if pair[0] == ".github/workflows/ci.yml" else 0, pair[0]))
    path_map = dict(ordered)
    allowed = set(path_map.keys())
    added = parse_added_lines(diff_text, allowed)
    if not added:
        return []

    file_lines_cache: dict[str, List[str]] = {}
    for rel, full in ordered:
        with open(full, "r", encoding="utf-8", errors="replace") as fh:
            file_lines_cache[rel] = fh.readlines()

    seen_locs: set[Tuple[str, int]] = set()
    candidates: List[CandidateMutant] = []
    for rel, approx_line_no, expected in added:
        lines = file_lines_cache[rel]
        idx = locate_line(lines, approx_line_no, expected)
        if idx is None or (rel, idx) in seen_locs:
            continue
        seen_locs.add((rel, idx))

        cand: Optional[CandidateMutant] = None
        if _is_shell_file(rel, lines):
            cand = _mutate_shell_line(rel, lines, idx)
        elif _is_yaml_file(rel):
            cand = _mutate_yaml_line(rel, lines, idx)
        elif rel.endswith(".rs"):
            cand = _mutate_rust_static_line(rel, lines, idx)
        if cand is not None:
            candidates.append(cand)

    if not candidates:
        return []

    candidates.sort(
        key=lambda c: (
            1 if c.rel_path == ".github/workflows/ci.yml" else 0,
            c.priority,
            c.rel_path,
            c.line_no,
        )
    )
    return candidates[:max_mutants]


def run_test_script(worktree_real: str, rel_script: str, timeout_secs: float) -> str:
    """Return 'PASS', 'FAIL', 'TIMEOUT', or 'ERROR'."""
    try:
        proc = subprocess.run(
            ["bash", rel_script],
            cwd=worktree_real,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            timeout=max(1.0, timeout_secs),
            check=False,
        )
        return "PASS" if proc.returncode == 0 else "FAIL"
    except subprocess.TimeoutExpired:
        return "TIMEOUT"
    except OSError:
        return "ERROR"


def main(argv: Sequence[str]) -> int:
    parser = argparse.ArgumentParser(description="Deterministic diff-line mutant runner (RESILIENT-2332)")
    parser.add_argument("--worktree", required=True)
    parser.add_argument("--diff-file", required=True)
    parser.add_argument("--gate-file", action="append", default=[])
    parser.add_argument("--test-script", action="append", default=[])
    parser.add_argument("--max-mutants", type=int, default=3)
    parser.add_argument("--per-test-secs", type=int, default=60)
    parser.add_argument("--budget-secs", type=int, default=300)
    args = parser.parse_args(argv)

    if args.max_mutants < 1 or args.per_test_secs < 1 or args.budget_secs < 1:
        _eprint("invalid numeric bounds")
        return 2

    worktree_real = os.path.realpath(args.worktree)
    if not os.path.isdir(worktree_real):
        _eprint(f"worktree missing: {args.worktree}")
        return 1

    if not os.path.isfile(args.diff_file):
        _eprint(f"diff file missing: {args.diff_file}")
        return 1
    with open(args.diff_file, "r", encoding="utf-8", errors="replace") as fh:
        diff_text = fh.read()
    if not diff_text.strip():
        _eprint("diff file is empty — fail closed")
        return 1

    gate_files: List[Tuple[str, str]] = []
    seen_gates: set[str] = set()
    for raw in args.gate_file:
        pair = _safe_rel_path(worktree_real, raw)
        if pair and pair[0] not in seen_gates:
            seen_gates.add(pair[0])
            gate_files.append(pair)
    if not gate_files:
        _eprint("no valid gate files inside worktree — fail closed")
        return 1

    test_scripts: List[str] = []
    seen_tests: set[str] = set()
    for raw in args.test_script:
        pair = _safe_rel_path(worktree_real, raw)
        if pair and TEST_SCRIPT_RE.match(pair[0]) and pair[0] not in seen_tests:
            seen_tests.add(pair[0])
            test_scripts.append(pair[0])
    if not test_scripts:
        _eprint("no valid scripts/ci/test-*.sh candidate tests — fail closed")
        return 1

    mutants = generate_mutants(worktree_real, diff_text, gate_files, args.max_mutants)
    if not mutants:
        _eprint("zero viable diff-line mutants generated — fail closed")
        return 1

    deadline = time.monotonic() + float(args.budget_secs)

    # Mandatory baseline check on clean worktree — fail closed on any red/timeout/error baseline.
    for ts in test_scripts:
        rem = deadline - time.monotonic()
        if rem <= 1.0:
            _eprint("budget expired during baseline check — fail closed")
            return 1
        outcome = run_test_script(worktree_real, ts, min(float(args.per_test_secs), rem))
        if outcome != "PASS":
            _eprint(f"baseline test failed ({outcome}): {ts} — fail closed")
            return 1

    gate_full_map = dict(gate_files)
    emitted = 0
    for mut in mutants:
        rem = deadline - time.monotonic()
        if rem <= 1.0:
            _eprint("budget expired before all mutants completed")
            break
        full_path = gate_full_map[mut.rel_path]
        with open(full_path, "rb") as fh:
            orig_bytes = fh.read()
        with open(full_path, "r", encoding="utf-8", errors="replace") as fh:
            lines = fh.readlines()
        if mut.line_idx >= len(lines):
            continue
        lines[mut.line_idx] = mut.mutated_line
        status = "SURVIVED"
        timed_out = False
        errored = False
        try:
            with open(full_path, "w", encoding="utf-8") as fh:
                fh.writelines(lines)
            for ts in test_scripts:
                rem = deadline - time.monotonic()
                if rem <= 1.0:
                    timed_out = True
                    break
                res = run_test_script(worktree_real, ts, min(float(args.per_test_secs), rem))
                if res == "FAIL":
                    status = "KILLED"
                    break
                if res == "TIMEOUT":
                    timed_out = True
                elif res == "ERROR":
                    errored = True
        finally:
            with open(full_path, "wb") as fh:
                fh.write(orig_bytes)

        if errored and status != "KILLED":
            _eprint(f"test execution error during mutant {mut.rel_path}:{mut.line_no} — fail closed")
            continue
        if status != "KILLED" and timed_out:
            status = "SURVIVED (timeout)"
        sys.stdout.write(f"{mut.rel_path}:{mut.line_no}: {mut.desc} (diff-line) {status}\n")
        sys.stdout.flush()
        emitted += 1

    if emitted == 0:
        _eprint("no mutants completed within budget — fail closed")
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
