#!/usr/bin/env python3
"""large-deletion-replay.py - replay large-deletion PRs through the diff-size gates.

merged-pr-replay.py covers PR scope with 4-line files. This bench keeps the real
per-file line counts, so it can judge the gates that count lines:

  mass    scripts/ci/check-mass-deletion.sh (>100 net lines deleted from a file
          the change never mentions), run twice per row:
            mass.commits  no PR visible, so only commit messages count as
                          mentions; this is a pre-push run
            mass.pr       `gh pr view` answers with the title and body
  scratch the scratch-commit guard inside scripts/coord/bot-merge.sh (deletion
          ceiling: >50000 lines, or >1000 lines and >100x the additions)
  hint    the decomposition hint in the same file (>5 files and >500 LOC);
          advisory, so it is pinned but never scored

The two bot-merge.sh blocks are cut out by their headings and executed as they
are. A renamed heading is an error, not a pass. Offline: `gh` is stubbed.

Corpus (JSONL, default scripts/eval/fixtures/large-deletion-replay.jsonl):
  id, kind      unique label; "historical" (as opened) | "counterfactual"
  pr, merged_at provenance on GitHub; merged_at is null for a PR never merged
  title, body   as on GitHub
  commits       [[subject, body], ...] oldest first
  files         [[status, path, added, deleted], ...], status A | M | D | R (path
                "old<TAB>new"); added is "-" for a binary file
  folded        optional [[status, dir, count, added, deleted], ...]: many small
                files kept as one entry. Only files the per-file rule cannot flag
  truth         "legit"        declared or under the limits: nothing should block
                "undeclared"   `mass` should block; `scratch` is not scored
                "catastrophic" corrupted worktree: `mass` and `scratch` block
  expect        verdict pinned per gate, e.g. {"mass.pr": "pass", ...}
  why           reason for the truth label

`expect` is what the gates do today, `truth` is what they should do. Where they
differ the row counts as a false block or a miss. Exit status follows `expect`
only, so known gate mistakes stay visible without turning the bench red.

Exit: 0 all rows match, 1 verdict drift, 2 bad corpus, gate or missing tool.
"""
import argparse
import importlib.util
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

sys.dont_write_bytecode = True
HERE = Path(__file__).resolve().parent
REPO = HERE.parents[1]
_spec = importlib.util.spec_from_file_location("merged_pr_replay", HERE / "merged-pr-replay.py")
_replay = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(_replay)
CorpusError, clean_env = _replay.CorpusError, _replay.clean_env

GATES = ("mass.commits", "mass.pr", "scratch", "hint")
VERDICTS = {"mass.commits": ("pass", "block"), "mass.pr": ("pass", "block"),
            "scratch": ("pass", "block"), "hint": ("quiet", "hint")}
TRUTHS = ("legit", "undeclared", "catastrophic")
REQUIRED = ("id", "kind", "pr", "merged_at", "title", "body", "commits", "files",
            "truth", "expect", "why")
MIN_HISTORICAL = 20
FOLD_MAX_NET = 100  # per-file threshold in check-mass-deletion.sh
MASS_PASS = "all mass-deletion checks passed"
MASS_BLOCK = "Mass deletion from files not mentioned"
BLOCKS = {"scratch": ("# ── INFRA-993: scratch-commit guard", "_sg_dels"),
          "hint": ("# ── 4a-decomp.", "DECOMP_LOC")}
DONE = "REPLAY-BLOCK-DONE"

GH_STUB = """#!/usr/bin/env bash
# No PR data means "no PR for this branch", which is how gh answers pre-push.
[[ -f "$REPLAY_GH_DIR/pr.json" ]] || exit 1
case "$*" in
  *"--json title,body"*) cat "$REPLAY_GH_DIR/pr.json" ;;
  *"--json title"*) cat "$REPLAY_GH_DIR/title" ;;
  *"--json labels"*) ;;
  *) exit 1 ;;
esac
"""

BLOCK_SHIMS = """set -euo pipefail
red() { printf 'RED: %s\\n' "$*"; }
warn() { printf 'WARN: %s\\n' "$*"; }
yellow() { warn "$@"; }
info() { printf 'INFO: %s\\n' "$*"; }
GAP_IDS=("REPLAY-1")
"""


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
        rid = row["id"]
        if rid in seen:
            raise CorpusError(f"line {num}: duplicate id {rid}")
        seen.add(rid)
        if row["kind"] not in ("historical", "counterfactual"):
            raise CorpusError(f"{rid}: unknown kind {row['kind']!r}")
        if row["truth"] not in TRUTHS:
            raise CorpusError(f"{rid}: truth must be one of {TRUTHS}")
        if set(row["expect"]) != set(GATES) or any(
                row["expect"][g] not in VERDICTS[g] for g in GATES):
            raise CorpusError(f"{rid}: expect needs a verdict for each of {GATES}")
        if not row["commits"] or not row["files"]:
            raise CorpusError(f"{rid}: commits and files must be non-empty")
        for status, name, added, deleted in row["files"]:
            if status not in ("A", "M", "D", "R") or (status == "R") != ("\t" in name):
                raise CorpusError(f"{rid}: bad status {status!r} for {name!r}")
            for part in name.split("\t"):
                if part.startswith("/") or {"..", ".git"} & set(part.split("/")):
                    raise CorpusError(f"{rid}: unsafe path {part!r}")
        names = [part for f in row["files"] for part in f[1].split("\t")]
        if len(names) != len(set(names)):
            raise CorpusError(f"{rid}: a path is listed twice")
        for status, folder, count, added, deleted in row.get("folded", []):
            if status not in ("A", "M", "D") or count < 1 or folder.startswith("/") \
                    or {"..", ".git"} & set(folder.split("/")):
                raise CorpusError(f"{rid}: bad folded entry for {folder!r}")
            if -(-deleted // count) - added // count > FOLD_MAX_NET:
                raise CorpusError(f"{rid}: folded entry {folder!r} hides files a gate could flag")
        rows.append(row)
    # Floors keep the bench from going green because the corpus was thinned out.
    historical = sum(r["kind"] == "historical" for r in rows)
    if historical < MIN_HISTORICAL:
        raise CorpusError(f"{historical} historical rows, need {MIN_HISTORICAL}")
    for truth in TRUTHS:
        if not any(r["truth"] == truth for r in rows):
            raise CorpusError(f"no {truth} row")
    return rows


def expand(row):
    """All files of a row, with folded entries spread over synthetic paths."""
    files = [tuple(f) for f in row["files"]]
    for num, (status, folder, count, added, deleted) in enumerate(row.get("folded", [])):
        for i in range(count):
            files.append((status, f"{folder}/folded-{num}-{i}".lstrip("/"),
                          added // count + (i < added % count),
                          deleted // count + (i < deleted % count)))
    return files


def text(tag, name, count):
    # Every line is unique, so git reproduces the exact counts and never pairs
    # an added file with a deleted one as a rename.
    return "".join(f"{tag} {name} {i}\n" for i in range(count))


def put(repo, name, content):
    path = repo / name
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(content)


def build_repo(row, repo, env):
    def git(*args, **kw):
        return subprocess.run(["git", *args], cwd=repo, env=env, check=True, text=True,
                              capture_output=True, **kw).stdout

    repo.mkdir()
    git("init", "-q", "-b", "main")
    put(repo, "README.replay", b"base\n")
    head, total_add, total_del = [], 0, 0
    files = expand(row)
    for status, name, added, deleted in files:
        old, _, new = name.partition("\t")
        if added == "-":
            before, after = b"\0old " + old.encode(), b"\0new " + old.encode()
        else:
            total_add, total_del = total_add + added, total_del + deleted
            kept = 0 if status in "AD" else 20 + (4 * (added + deleted) if new else 0)
            same = text("same", old, kept)
            before = (same + text("old", old, deleted)).encode()
            after = (same + text("new", old, added)).encode()
        if status != "A":
            put(repo, old, before)
        head.append((status, old, new or old, after, before == after))
    git("add", "-A", "-f")
    git("commit", "-q", "-m", "base")
    git("update-ref", "refs/remotes/origin/main", "HEAD")
    git("checkout", "-q", "-b", "pr")
    for status, old, new, after, unchanged in head:
        if status in "DR":
            (repo / old).unlink()
        if status != "D":
            put(repo, new, after)
        if status == "M" and unchanged:
            (repo / new).chmod(0o755)  # mode-only change
    git("add", "-A", "-f")
    for subject, body in row["commits"]:
        git("commit", "-q", "--allow-empty", "--cleanup=verbatim", "-F", "-",
            input=f"{subject}\n\n{body}\n")
    # A repo that does not have the PR's size would make every verdict meaningless.
    stat = [line.split("\t") for line in git("diff", "--numstat", "origin/main..HEAD").splitlines()]
    got = (len(stat), sum(int(s[0]) for s in stat if s[0] != "-"),
           sum(int(s[1]) for s in stat if s[1] != "-"))
    if got != (len(files), total_add, total_del):
        raise CorpusError(f"{row['id']}: rebuilt {got}, corpus says "
                          f"{(len(files), total_add, total_del)} (files, added, deleted)")
    return got


def cut_block(bot_merge, gate):
    heading, marker = BLOCKS[gate]
    lines = bot_merge.read_text(encoding="utf-8").splitlines()
    starts = [i for i, line in enumerate(lines) if line.startswith(heading)]
    if len(starts) != 1:
        raise CorpusError(f"{bot_merge}: {len(starts)} headings match {heading!r}, need 1")
    end = next((i for i in range(starts[0] + 1, len(lines)) if lines[i].startswith("# ── ")),
               len(lines))
    block = "\n".join(lines[starts[0]:end])
    if marker not in block:
        raise CorpusError(f"{bot_merge}: block {heading!r} no longer uses {marker}")
    return f"{BLOCK_SHIMS}{block}\necho {DONE}\n"


def run(argv, repo, env):
    try:
        done = subprocess.run(argv, cwd=repo, env=env, capture_output=True, text=True, timeout=120)
    except subprocess.TimeoutExpired:
        return None, "timed out after 120s"
    return done.returncode, done.stdout + done.stderr


def judge(gate, code, output):
    """Verdict, or "error" when the gate neither passed nor blocked cleanly."""
    if gate.startswith("mass"):
        if code == 0 and MASS_PASS in output:
            return "pass"
        # Exit 1 for a vague title or narrow scope is another rule, not this one.
        if code == 1 and "violation(s) found" in output:
            return "block" if MASS_BLOCK in output else "pass"
    elif gate == "scratch":
        if code == 15 and "Aborting: this commit deletes" in output:
            return "block"
        if code == 0 and DONE in output:
            return "pass"
    elif code == 0 and DONE in output:
        return "hint" if "decomposition hint:" in output else "quiet"
    return "error"


def replay(row, mass_gate, blocks, limits, tmp):
    home, repo, gh_none, gh_pr, stub = (tmp / n for n in ("home", "repo", "none", "gh", "bin"))
    for path in (home, gh_none, gh_pr, stub):
        path.mkdir()
    env = clean_env(home)
    size = build_repo(row, repo, env)
    (gh_pr / "pr.json").write_text(json.dumps({"title": row["title"], "body": row["body"]}))
    (gh_pr / "title").write_text(row["title"])
    (stub / "gh").write_text(GH_STUB)
    (stub / "gh").chmod(0o755)
    env.update(limits, PATH=f"{stub}{os.pathsep}{env['PATH']}",
               CHUMP_AMBIENT_LOG=str(tmp / "ambient.jsonl"), LOCK_DIR=str(tmp),
               REPO_ROOT=str(repo), REMOTE="origin", BASE_BRANCH="main", BRANCH="pr",
               DRY_RUN="0", ALLOW_MASS_DELETE="0", GAP_ID="REPLAY-1")
    got, outputs = {}, {}
    for gate in GATES:
        if gate.startswith("mass"):
            argv = ["bash", str(mass_gate), "--base", "main"]
        else:
            argv = ["bash", "-c", blocks[gate]]
        gh_dir = gh_pr if gate == "mass.pr" else gh_none
        code, output = run(argv, repo, dict(env, REPLAY_GH_DIR=str(gh_dir)))
        got[gate], outputs[gate] = judge(gate, code, output), f"exit {code}\n{output}"
    return size, got, outputs


def score(rows, results):
    """False blocks and misses per blocking gate, measured against `truth`."""
    table = {}
    for gate in GATES[:3]:
        bad = ("catastrophic",) if gate == "scratch" else ("undeclared", "catastrophic")
        pairs = [(r, res["got"][gate]) for r, res in zip(rows, results)]
        table[gate] = {
            "false_blocks": [r["id"] for r, v in pairs if r["truth"] == "legit" and v == "block"],
            "misses": [r["id"] for r, v in pairs if r["truth"] in bad and v == "pass"],
            "legit": sum(r["truth"] == "legit" for r in rows),
            "bad": sum(r["truth"] in bad for r in rows),
        }
    return table


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--corpus", default=HERE / "fixtures/large-deletion-replay.jsonl")
    parser.add_argument("--mass-gate", default=REPO / "scripts/ci/check-mass-deletion.sh")
    parser.add_argument("--bot-merge", default=REPO / "scripts/coord/bot-merge.sh")
    parser.add_argument("--scratch-ratio", type=int, help="try another deletions/additions ceiling; read the score, drift is expected")
    parser.add_argument("--scratch-max", type=int, help="try another absolute deletion ceiling")
    parser.add_argument("--only", metavar="ID", nargs="+", help="replay just these row ids")
    parser.add_argument("--json", action="store_true", help="print a JSON report")
    args = parser.parse_args()

    for tool in ("bash", "git", "awk"):
        if not shutil.which(tool):
            print(f"ERROR: {tool} not on PATH", file=sys.stderr)
            return 2
    limits = {}
    if args.scratch_ratio is not None:
        limits["CHUMP_SCRATCH_GUARD_RATIO"] = str(args.scratch_ratio)
    if args.scratch_max is not None:
        limits["CHUMP_SCRATCH_GUARD_MAX_DELETIONS"] = str(args.scratch_max)
    mass_gate, bot_merge = Path(args.mass_gate).resolve(), Path(args.bot_merge).resolve()
    results, started = [], time.monotonic()
    try:
        for path in (mass_gate, bot_merge):
            if not path.is_file():
                raise CorpusError(f"gate not found: {path}")
        blocks = {gate: cut_block(bot_merge, gate) for gate in BLOCKS}
        rows = load_corpus(args.corpus)
        if args.only:
            unknown = set(args.only) - {r["id"] for r in rows}
            if unknown:
                raise CorpusError(f"--only names unknown rows: {sorted(unknown)}")
            rows = [r for r in rows if r["id"] in args.only]
        for row in rows:
            with tempfile.TemporaryDirectory(prefix="deletion-replay-") as tmp:
                size, got, outputs = replay(row, mass_gate, blocks, limits, Path(tmp))
            drift = [g for g in GATES if got[g] != row["expect"][g]]
            results.append({"id": row["id"], "truth": row["truth"], "files": size[0],
                            "added": size[1], "deleted": size[2], "got": got, "drift": drift})
            if not args.json:
                print(f"{'DRIFT' if drift else 'ok   '} {row['id']} ({row['truth']}, "
                      f"{size[0]} files +{size[1]}/-{size[2]}): "
                      + " ".join(f"{g}={got[g]}" for g in GATES))
                for gate in drift:
                    print(f"      {gate}: expected {row['expect'][gate]}")
                    print("".join(f"      | {x}\n" for x in outputs[gate].splitlines()[:40]), end="")
    except CorpusError as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 2
    except subprocess.CalledProcessError as exc:
        print(f"ERROR: {row['id']}: {exc}: {exc.stderr}", file=sys.stderr)
        return 2

    table = score(rows, results)
    drifted = sum(bool(r["drift"]) for r in results)
    if args.json:
        print(json.dumps({"rows": len(rows), "drift": drifted, "score": table,
                          "results": results}, indent=2))
    else:
        for gate, s in table.items():
            print(f"score {gate}: false_blocks={len(s['false_blocks'])}/{s['legit']} "
                  f"misses={len(s['misses'])}/{s['bad']}")
            for label in ("false_blocks", "misses"):
                if s[label]:
                    print(f"      {label}: {' '.join(s[label])}")
        print(f"replay: rows={len(rows)} drift={drifted} "
              f"seconds={time.monotonic() - started:.1f}")
    return 1 if drifted else 0


if __name__ == "__main__":
    sys.exit(main())
