#!/usr/bin/env python3
"""merged-pr-replay.py - replay historical merged PRs through the PR scope gate.

For each corpus row this rebuilds the PR's *shape* (title, body, labels, commit
subjects, added/modified/deleted paths, gap linkage, age of deleted files) in a
throwaway git repo, runs the real scripts/ci/check-pr-scope.sh against it, and
compares the rules that fired with the row's `expect`. A gate edit that starts
blocking PRs we were right to merge, or stops catching ones we were not, fails
here before it reaches a live PR. Offline: `gh` is stubbed, no network, no LLM.

Only shape is replayed. File contents are synthetic, so this says nothing about
gates that read the diff body.

Corpus (JSONL, default scripts/ci/fixtures/merged-pr-replay.jsonl), one per row:
  id              unique label
  kind            "historical" (as merged) | "counterfactual" (one edited fact)
  pr, merged_at   provenance on GitHub
  title, body, labels, commits (subjects, oldest first)
  files           [[status, path], ...] with status A | M | D
  deleted_age_h   {path: hours between last touch on main and merge}; a deleted
                  path absent here was not measured and is replayed as old
  depends_on      {gap_id: [gap_id, ...]} links seeded into state.db, taken from
                  the per-gap YAML mirror; a gap absent here has no recorded link
  expect          rules that must fire, e.g. ["A"]; [] means the gate passes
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


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--corpus", default=REPO / "scripts/ci/fixtures/merged-pr-replay.jsonl")
    parser.add_argument("--gate", default=REPO / "scripts/ci/check-pr-scope.sh")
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

    results = []
    for row in rows:
        with tempfile.TemporaryDirectory(prefix="pr-replay-") as tmp:
            try:
                fired, error, output = replay(row, gate, Path(tmp))
            except subprocess.CalledProcessError as exc:
                print(f"ERROR: {row['id']}: {exc}: {exc.stderr}", file=sys.stderr)
                return 2
        ok = error is None and fired == sorted(row["expect"])
        results.append({"id": row["id"], "kind": row["kind"], "expect": sorted(row["expect"]),
                        "fired": fired, "error": error, "ok": ok})
        if not args.json:
            print(f"{'ok   ' if ok else 'DRIFT'} {row['id']}: "
                  f"expect={','.join(row['expect']) or 'pass'} got={','.join(fired) or 'pass'}")
            if not ok:
                print(f"      why expected: {row['why']}")
                if error:
                    print(f"      error: {error}")
                print("".join(f"      | {line}\n" for line in output.splitlines()), end="")

    report = {
        "rows": len(results),
        "historical": sum(r["kind"] == "historical" for r in results),
        "drift": sum(not r["ok"] for r in results),
        "false_blocks": sum(bool(set(r["fired"]) - set(r["expect"])) for r in results),
        "known_wrong": sum(bool(r.get("known_wrong")) for r in rows),
        "missed": sum(bool(set(r["expect"]) - set(r["fired"])) for r in results),
    }
    if args.json:
        print(json.dumps(dict(report, results=results), indent=2))
    else:
        print("replay: " + " ".join(f"{k}={v}" for k, v in report.items()))
    return 1 if report["drift"] else 0


if __name__ == "__main__":
    sys.exit(main())
