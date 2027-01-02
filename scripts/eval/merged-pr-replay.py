#!/usr/bin/env python3
"""merged-pr-replay.py - replay historical merged PRs through the PR scope and title gates.

For each corpus row this rebuilds the PR's *shape* (title, body, labels, commit
subjects, added/modified/deleted paths, gap linkage, age of deleted files) in a
throwaway git repo, runs the real scripts/ci/check-pr-scope.sh against it, and
compares the rules that fired with the row's `expect`. Rows that also carry
`expect_title` ("pass" | "refuse") are replayed through the real
scripts/ci/test-pr-title-gap-id.sh --check-only gate, and rows with `expect_push`
through scripts/ci/check-push-title.sh, the pre-push check on a new branch. A gate edit that starts
blocking PRs we were right to merge, or stops catching ones we were not, fails
here before it reaches a live PR. Offline: `gh` is stubbed, no network, no LLM.

Only shape is replayed. File contents are synthetic, so this says nothing about
gates that read the diff body.

Corpus (JSONL, default scripts/ci/fixtures/merged-pr-replay.jsonl), one per row:
  id              unique label; "-opened" means the PR as first pushed, with the
                  title it was opened under, not as merged
  kind            "historical" (as merged) | "counterfactual" (one edited fact)
  pr, merged_at   provenance on GitHub
  title, body, labels, commits (subjects, oldest first)
  head_ref        optional head branch name for PR-title branch-derivation check
  author          optional PR author login for bot allowlist check
  files           [[status, path], ...] with status A | M | D
  deleted_age_h   {path: hours between last touch on main and merge}; a deleted
                  path absent here was not measured and is replayed as old
  depends_on      {gap_id: [gap_id, ...]} links seeded into state.db, taken from
                  the per-gap YAML mirror; a gap absent here has no recorded link
  expect          rules that must fire, e.g. ["A"]; [] means the gate passes
  expect_title    optional "pass" | "refuse" verdict for test-pr-title-gap-id.sh
  expect_push     optional "pass" | "refuse" verdict for check-push-title.sh on the
                  row's commits and head_ref (which it then needs)
  why             reason for the expectation
  known_wrong     true when `expect` pins a verdict we think is a gate mistake;
                  fixing the gate shows up as drift, then update the row

Exit: 0 all rows match, 1 verdict drift, 2 bad corpus or missing tool.
"""
import argparse
import hashlib
import json
import os
import re
import shutil
import sqlite3
import subprocess
import sys
import tempfile
import time
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
RULES = ("A", "B", "C")
MIN_HISTORICAL = 20
OLD_HOURS = 24 * 90
FIRED_RE = re.compile(r"^\[FAIL\] (?:CREDIBLE-041 )?Rule ([A-Z]) \(", re.M)
PASS_LINE = "all PR scope checks passed"
VERDICTS = ("pass", "refuse")
REQUIRED = ("id", "kind", "pr", "merged_at", "title", "commits", "files", "expect", "why")

GH_STUB = """#!/usr/bin/env bash
# Answers only the two `gh pr view` queries the gate makes.
case "$*" in
  *"--json labels"*) cat "$REPLAY_GH_DIR/labels" ;;
  *"--json body"*) cat "$REPLAY_GH_DIR/body" ;;
  *) exit 1 ;;
esac
"""


class CorpusError(Exception):
    pass


def load_corpus(path):
    rows, seen = [], set()
    try:
        lines = Path(path).read_text(encoding="utf-8").splitlines()
    except OSError as exc:
        raise CorpusError(f"cannot read corpus: {exc}")
    for num, line in enumerate(lines, 1):
        if not line.strip():
            continue
        try:
            row = json.loads(line)
        except ValueError as exc:
            raise CorpusError(f"line {num}: invalid JSON: {exc}")
        missing = [k for k in REQUIRED if k not in row]
        if missing:
            raise CorpusError(f"line {num}: missing {missing}")
        if row["id"] in seen:
            raise CorpusError(f"line {num}: duplicate id {row['id']}")
        seen.add(row["id"])
        if row["kind"] not in ("historical", "counterfactual"):
            raise CorpusError(f"{row['id']}: unknown kind {row['kind']!r}")
        if not row["commits"] or not row["files"]:
            raise CorpusError(f"{row['id']}: commits and files must be non-empty")
        if not set(row["expect"]) <= set(RULES):
            raise CorpusError(f"{row['id']}: expect must be drawn from {RULES}")
        for key in ("expect_title", "expect_push"):
            if key in row and row[key] not in VERDICTS:
                raise CorpusError(f"{row['id']}: {key} must be in {VERDICTS}")
        if "expect_push" in row and not row.get("head_ref"):
            raise CorpusError(f"{row['id']}: expect_push needs head_ref")
        for status, name in row["files"]:
            if status not in ("A", "M", "D"):
                raise CorpusError(f"{row['id']}: unsupported status {status!r}")
            if name.startswith("/") or {"..", ".git"} & set(name.split("/")):
                raise CorpusError(f"{row['id']}: unsafe path {name!r}")
        rows.append(row)
    # Floors keep the gate from going green because the corpus was thinned out.
    historical = [r for r in rows if r["kind"] == "historical"]
    if len(historical) < MIN_HISTORICAL:
        raise CorpusError(f"{len(historical)} historical rows, need {MIN_HISTORICAL}")
    if not any(not r["expect"] for r in historical):
        raise CorpusError("no historical row expects a pass")
    for rule in RULES:
        if not any(rule in r["expect"] for r in rows):
            raise CorpusError(f"no row expects rule {rule} to fire")
    for key in ("expect_title", "expect_push"):
        seen_verdicts = {r[key] for r in rows if key in r}
        if seen_verdicts and seen_verdicts != set(VERDICTS):
            raise CorpusError(f"{key}: rows cover only {sorted(seen_verdicts)}, need both verdicts")
    return rows


def clean_env(home):
    """Host env minus anything that could steer the gate or git."""
    drop = ("GIT_", "GITHUB_", "GH_", "PR_", "CHUMP_")
    env = {k: v for k, v in os.environ.items() if not k.startswith(drop)}
    env.update(
        HOME=str(home),
        GIT_CONFIG_NOSYSTEM="1",
        GIT_CONFIG_GLOBAL=os.devnull,
        # Throwaway repos: skipping fsync keeps a full replay to a few seconds.
        GIT_CONFIG_COUNT="1",
        GIT_CONFIG_KEY_0="core.fsync",
        GIT_CONFIG_VALUE_0="none",
        GIT_AUTHOR_NAME="replay",
        GIT_AUTHOR_EMAIL="replay@example.invalid",
        GIT_COMMITTER_NAME="replay",
        GIT_COMMITTER_EMAIL="replay@example.invalid",
    )
    return env


def write_file(repo, name, salt):
    # Distinct lines per path, so git never pairs an add with a delete as a rename.
    path = repo / name
    path.parent.mkdir(parents=True, exist_ok=True)
    lines = (hashlib.sha256(f"{salt}:{name}:{i}".encode()).hexdigest() for i in range(4))
    path.write_text("\n".join(lines) + "\n")


def build_repo(row, repo, env, now):
    def git(*args, when=now):
        stamp = f"{int(when)} +0000"
        dated = dict(env, GIT_AUTHOR_DATE=stamp, GIT_COMMITTER_DATE=stamp)
        subprocess.run(["git", *args], cwd=repo, env=dated, check=True,
                       stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True)

    repo.mkdir()
    git("init", "-q", "-b", "main")
    ages = row.get("deleted_age_h", {})
    by_age = {OLD_HOURS: ["README.replay"]}
    for status, name in row["files"]:
        if status != "A":
            by_age.setdefault(ages.get(name, OLD_HOURS), []).append(name)
    for age in sorted(by_age, reverse=True):
        for name in by_age[age]:
            write_file(repo, name, "base")
        git("add", "-A", "-f")
        git("commit", "-q", "-m", "base", when=now - age * 3600)
    git("update-ref", "refs/remotes/origin/main", "HEAD")
    git("checkout", "-q", "-b", "pr")
    for status, name in row["files"]:
        if status == "D":
            (repo / name).unlink()
        else:
            write_file(repo, name, "head")
    git("add", "-A", "-f")
    for subject in row["commits"]:
        git("commit", "-q", "--allow-empty", "-m", subject)


def seed_state(row, root):
    (root / ".chump").mkdir(parents=True)
    db = sqlite3.connect(root / ".chump" / "state.db")
    db.execute("CREATE TABLE gaps (id TEXT PRIMARY KEY, depends_on TEXT)")
    db.executemany("INSERT INTO gaps VALUES (?, ?)",
                   [(g, json.dumps(d)) for g, d in row.get("depends_on", {}).items()])
    db.commit()
    db.close()


def replay(row, gate, tmp):
    """Return (rules fired, error or None, gate output)."""
    now = time.time()
    home, repo, state, gh_dir, stub = (tmp / n for n in ("home", "repo", "state", "gh", "bin"))
    for path in (home, gh_dir, stub):
        path.mkdir()
    env = clean_env(home)
    build_repo(row, repo, env, now)
    seed_state(row, state)
    (gh_dir / "labels").write_text("".join(f"{x}\n" for x in row.get("labels", [])))
    (gh_dir / "body").write_text(row.get("body", ""))
    (stub / "gh").write_text(GH_STUB)
    (stub / "gh").chmod(0o755)
    env.update(
        PATH=f"{stub}{os.pathsep}{env['PATH']}",
        REPLAY_GH_DIR=str(gh_dir),
        PR_TITLE=row["title"],
        PR_NUMBER=str(row["pr"]),
        GITHUB_REPOSITORY="repairman29/chump",
        CHUMP_REPO=str(state),
        CHUMP_AMBIENT_LOG=str(tmp / "ambient.jsonl"),
    )
    try:
        run = subprocess.run(["bash", str(gate), "--base", "main"], cwd=repo, env=env,
                             capture_output=True, text=True, timeout=30)
    except subprocess.TimeoutExpired:
        return [], "gate timed out after 30s", ""
    output = run.stdout + run.stderr
    fired = sorted(set(FIRED_RE.findall(run.stderr)))
    # A skipped or crashed gate must never read as a pass.
    if run.returncode == 0 and (fired or PASS_LINE not in run.stdout):
        return fired, "exit 0 without a completed pass", output
    if run.returncode != 0 and not fired:
        return fired, f"exit {run.returncode} with no rule named", output
    return fired, None, output


def replay_title(row, title_gate, home):
    """Run scripts/ci/test-pr-title-gap-id.sh --check-only on one row."""
    env = clean_env(home)
    env.update(
        PR_TITLE=row["title"],
        HEAD_REF=row.get("head_ref", ""),
        PR_AUTHOR=row.get("author", ""),
    )
    try:
        run = subprocess.run(["bash", str(title_gate), "--check-only"], env=env,
                             capture_output=True, text=True, timeout=15)
    except subprocess.TimeoutExpired:
        return None, "title gate timed out after 15s", ""
    output = run.stdout + run.stderr
    if run.returncode == 0:
        if "PASS:" not in run.stdout:
            return None, "title gate exit 0 without PASS line", output
        return "pass", None, output
    if run.returncode == 1 and "[FAIL]" in run.stderr:
        return "refuse", None, output
    return None, f"title gate exit {run.returncode} with unexpected output", output


def replay_push(row, push_gate, tmp):
    """Run check-push-title.sh on the repo replay() built for this row."""
    try:
        run = subprocess.run(["bash", str(push_gate), "--branch", row["head_ref"]],
                             cwd=tmp / "repo", env=clean_env(tmp / "home"),
                             capture_output=True, text=True, timeout=30)
    except subprocess.TimeoutExpired:
        return None, "push gate timed out after 30s", ""
    output = run.stdout + run.stderr
    # Each verdict needs its own words: exit 1 alone could be a crash.
    if run.returncode == 0 and "check-push-title: ok:" in run.stdout:
        return "pass", None, output
    if run.returncode == 1 and "check-push-title: REFUSED:" in run.stdout:
        return "refuse", None, output
    return None, f"push gate exit {run.returncode} without a verdict", output


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--corpus", default=REPO / "scripts/ci/fixtures/merged-pr-replay.jsonl")
    parser.add_argument("--gate", default=REPO / "scripts/ci/check-pr-scope.sh")
    parser.add_argument("--title-gate", default=REPO / "scripts/ci/test-pr-title-gap-id.sh")
    parser.add_argument("--push-gate", default=REPO / "scripts/ci/check-push-title.sh")
    parser.add_argument("--only", metavar="ID", nargs="+", help="replay just these row ids")
    parser.add_argument("--json", action="store_true", help="print a JSON report")
    args = parser.parse_args()

    # Without the sqlite3 CLI the gate quietly skips Rule C.
    for tool in ("bash", "git", "sqlite3"):
        if not shutil.which(tool):
            print(f"ERROR: {tool} not on PATH", file=sys.stderr)
            return 2
    gate = Path(args.gate).resolve()
    if not gate.is_file():
        print(f"ERROR: gate not found: {gate}", file=sys.stderr)
        return 2
    title_gate = Path(args.title_gate).resolve()
    try:
        rows = load_corpus(args.corpus)
        if args.only:
            unknown = set(args.only) - {r["id"] for r in rows}
            if unknown:
                raise CorpusError(f"--only names unknown rows: {sorted(unknown)}")
            rows = [r for r in rows if r["id"] in args.only]
    except CorpusError as exc:
        print(f"ERROR: corpus: {exc}", file=sys.stderr)
        return 2

    if any("expect_title" in r for r in rows) and not title_gate.is_file():
        print(f"ERROR: title gate not found: {title_gate}", file=sys.stderr)
        return 2

    push_gate = Path(args.push_gate).resolve()
    if any("expect_push" in r for r in rows) and not push_gate.is_file():
        print(f"ERROR: push gate not found: {push_gate}", file=sys.stderr)
        return 2

    results = []
    for row in rows:
        with tempfile.TemporaryDirectory(prefix="pr-replay-") as tmp:
            tmp_path = Path(tmp)
            try:
                fired, error, output = replay(row, gate, tmp_path)
            except subprocess.CalledProcessError as exc:
                print(f"ERROR: {row['id']}: {exc}: {exc.stderr}", file=sys.stderr)
                return 2
            title_expect = row.get("expect_title")
            title_got, title_error, title_output = (None, None, "")
            if title_expect is not None:
                title_got, title_error, title_output = replay_title(row, title_gate, tmp_path / "home")
            push_expect = row.get("expect_push")
            push_got, push_error, push_output = (None, None, "")
            if push_expect is not None:
                push_got, push_error, push_output = replay_push(row, push_gate, tmp_path)
        scope_ok = error is None and fired == sorted(row["expect"])
        title_ok = title_expect is None or (title_error is None and title_got == title_expect)
        push_ok = push_expect is None or (push_error is None and push_got == push_expect)
        ok = scope_ok and title_ok and push_ok
        rec = {"id": row["id"], "kind": row["kind"], "expect": sorted(row["expect"]),
               "fired": fired, "error": error, "ok": ok}
        if title_expect is not None:
            rec.update(title_expect=title_expect, title_got=title_got, title_error=title_error)
        if push_expect is not None:
            rec.update(push_expect=push_expect, push_got=push_got, push_error=push_error)
        results.append(rec)
        if not args.json:
            title_tag = f" title={title_got or 'err'}(want {title_expect})" if title_expect is not None else ""
            if push_expect is not None:
                title_tag += f" push={push_got or 'err'}(want {push_expect})"
            print(f"{'ok   ' if ok else 'DRIFT'} {row['id']}: "
                  f"expect={','.join(row['expect']) or 'pass'} got={','.join(fired) or 'pass'}{title_tag}")
            if not ok:
                print(f"      why expected: {row['why']}")
                if error:
                    print(f"      error: {error}")
                if not scope_ok:
                    print("".join(f"      | {line}\n" for line in output.splitlines()), end="")
                if title_error:
                    print(f"      title_error: {title_error}")
                if not title_ok:
                    print("".join(f"      | {line}\n" for line in title_output.splitlines()), end="")
                if push_error:
                    print(f"      push_error: {push_error}")
                if not push_ok:
                    print("".join(f"      | {line}\n" for line in push_output.splitlines()), end="")

    report = {
        "rows": len(results),
        "historical": sum(r["kind"] == "historical" for r in results),
        "title_checked": sum("title_expect" in r for r in results),
        "push_checked": sum("push_expect" in r for r in results),
        "drift": sum(not r["ok"] for r in results),
        "false_blocks": sum(
            bool(set(r["fired"]) - set(r["expect"]))
            or (r.get("title_expect") == "pass" and r.get("title_got") == "refuse")
            or (r.get("push_expect") == "pass" and r.get("push_got") == "refuse")
            for r in results
        ),
        "known_wrong": sum(bool(r.get("known_wrong")) for r in rows),
        "missed": sum(
            bool(set(r["expect"]) - set(r["fired"]))
            or (r.get("title_expect") == "refuse" and r.get("title_got") == "pass")
            or (r.get("push_expect") == "refuse" and r.get("push_got") == "pass")
            for r in results
        ),
    }
    if args.json:
        print(json.dumps(dict(report, results=results), indent=2))
    else:
        print("replay: " + " ".join(f"{k}={v}" for k, v in report.items()))
    return 1 if report["drift"] else 0


if __name__ == "__main__":
    sys.exit(main())
