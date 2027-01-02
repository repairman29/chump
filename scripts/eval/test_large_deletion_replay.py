#!/usr/bin/env python3
"""Tests for large-deletion-replay.py: the pinned verdicts hold, and the bench bites.

Run: python3 scripts/eval/test_large_deletion_replay.py
Hermetic: no network, no cargo, no writes to this checkout.
"""
import json
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[1]
BENCH = HERE / "large-deletion-replay.py"
CORPUS = HERE / "fixtures/large-deletion-replay.jsonl"
MASS = REPO / "scripts/ci/check-mass-deletion.sh"
BOT_MERGE = REPO / "scripts/coord/bot-merge.sh"


def bench(*args):
    done = subprocess.run([sys.executable, str(BENCH), "--json", *map(str, args)],
                          capture_output=True, text=True)
    return done.returncode, done.stdout, done.stderr


class ReplayTest(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="deletion-replay-test-"))
        self.addCleanup(shutil.rmtree, self.tmp)

    def fault(self, source, old, new):
        """Copy a gate with one fault injected."""
        code = source.read_text(encoding="utf-8")
        self.assertIn(old, code, f"fault no longer applies to {source.name}; update it")
        shutil.copytree(REPO / "scripts/ci/lib", self.tmp / "lib", dirs_exist_ok=True)
        path = self.tmp / source.name
        path.write_text(code.replace(old, new), encoding="utf-8")
        return path

    def assert_drift(self, row, gate, verdict, *args):
        code, out, err = bench("--only", row, *args)
        self.assertEqual(code, 1, err)
        result = json.loads(out)["results"][0]
        self.assertIn(gate, result["drift"])
        self.assertEqual(result["got"][gate], verdict)

    def corpus_with(self, edit):
        rows = [json.loads(line) for line in CORPUS.read_text(encoding="utf-8").splitlines()]
        rows = edit(rows) or rows
        path = self.tmp / "corpus.jsonl"
        path.write_text("".join(json.dumps(r) + "\n" for r in rows), encoding="utf-8")
        return path

    def assert_refused(self, message, *args):
        code, _, err = bench(*args)
        self.assertEqual(code, 2, err)
        self.assertIn(message, err)

    def test_live_gates_match_every_row(self):
        code, out, err = bench()
        drift = [(r["id"], r["got"]) for r in json.loads(out)["results"] if r["drift"]] if out else err
        self.assertEqual((code, drift), (0, []))

    def test_catches_mass_threshold_raised(self):
        gate = self.fault(MASS, "THRESHOLD=100", "THRESHOLD=101")
        self.assert_drift("edge-net-101", "mass.commits", "pass", "--mass-gate", gate)

    def test_catches_mass_threshold_lowered(self):
        gate = self.fault(MASS, "THRESHOLD=100", "THRESHOLD=99")
        self.assert_drift("edge-net-100", "mass.commits", "block", "--mass-gate", gate)

    def test_catches_mass_gate_ignoring_the_pr_text(self):
        gate = self.fault(MASS, "gh pr view --json title,body", "false")
        self.assert_drift("pr-5928", "mass.pr", "pass", "--mass-gate", gate)

    def test_skipped_mass_gate_is_not_a_pass(self):
        gate = self.fault(MASS, 'if [[ -z "$MERGE_BASE" ]]; then', "if true; then")
        self.assert_drift("pr-699", "mass.commits", "error", "--mass-gate", gate)

    def test_catches_scratch_absolute_ceiling_change(self):
        gate = self.fault(BOT_MERGE, "MAX_DELETIONS:-50000", "MAX_DELETIONS:-50001")
        self.assert_drift("edge-abs-50001", "scratch", "pass", "--bot-merge", gate)
        gate = self.fault(BOT_MERGE, "MAX_DELETIONS:-50000", "MAX_DELETIONS:-49999")
        self.assert_drift("edge-abs-50000", "scratch", "block", "--bot-merge", gate)

    def test_scratch_ratio_option_reaches_the_guard(self):
        self.assert_drift("pr-1147", "scratch", "pass", "--scratch-ratio", 1000)

    def test_catches_scratch_ratio_floor_change(self):
        gate = self.fault(BOT_MERGE, "RATIO_MIN_DELETIONS:-1000", "RATIO_MIN_DELETIONS:-0")
        self.assert_drift("pr-3219", "scratch", "block", "--bot-merge", gate)
        gate = self.fault(BOT_MERGE, "RATIO_MIN_DELETIONS:-1000", "RATIO_MIN_DELETIONS:-1001")
        self.assert_drift("edge-ratio-1001", "scratch", "pass", "--bot-merge", gate)

    def test_mention_early_in_a_long_pr_body_counts(self):
        def edit(rows):
            row = next(r for r in rows if r["id"] == "pr-699")
            row["body"] += "\nfiller line" * 40000  # far more than a pipe buffer
        code, out, err = bench("--corpus", self.corpus_with(edit), "--only", "pr-699")
        self.assertEqual(code, 0, out + err)

    def test_catches_crate_stem_normalization_regression(self):
        gate = self.fault(MASS, 'dir2_stem="${dir2_norm#chump_}"', 'dir2_stem=""')
        self.assert_drift("pr-465", "mass.pr", "block", "--mass-gate", gate)

    def test_catches_short_token_word_boundary_regression(self):
        gate = self.fault(MASS, 'if [[ "$PR_CONTEXT_WORDS" == *" $token "* ]]; then',
                          'if [[ "$PR_CONTEXT" == *"$token"* ]]; then')
        self.assert_drift("pr-4854-substring", "mass.pr", "pass", "--mass-gate", gate)

    def test_catches_aggregate_unmentioned_threshold_raised(self):
        gate = self.fault(MASS, "AGGREGATE_THRESHOLD=1000", "AGGREGATE_THRESHOLD=20000")
        self.assert_drift("pr-1147-silent", "mass.pr", "pass", "--mass-gate", gate)

    def test_catches_stray_revert_commit_exemption_regression(self):
        gate = self.fault(
            MASS,
            'elif [[ "$_commit_count_b" -gt 0 && "$_revert_count_b" -eq "$_commit_count_b" ]]; then',
            'elif [[ "$_revert_count_b" -gt 0 ]]; then',
        )
        self.assert_drift("pr-1441-revert-word", "mass.commits", "pass", "--mass-gate", gate)

    def _run_mass_in_repo(self, files_base, files_head, commit_msg, extra_env=None, gh_script=None):
        repo = Path(tempfile.mkdtemp(dir=self.tmp, prefix="mass-edge-"))
        bin_dir = repo.parent / (repo.name + "-bin")
        bin_dir.mkdir()
        env = {k: v for k, v in __import__("os").environ.items()
               if not k.startswith(("GIT_", "GITHUB_", "GH_", "PR_", "CHUMP_"))}
        env.update(
            HOME=str(repo.parent),
            GIT_CONFIG_NOSYSTEM="1",
            GIT_CONFIG_GLOBAL="/dev/null",
            GIT_AUTHOR_NAME="t", GIT_AUTHOR_EMAIL="t@t",
            GIT_COMMITTER_NAME="t", GIT_COMMITTER_EMAIL="t@t",
            CHUMP_AMBIENT_LOG=str(repo.parent / "amb.jsonl"),
        )
        if gh_script is not None:
            gh = bin_dir / "gh"
            gh.write_text(gh_script, encoding="utf-8")
            gh.chmod(0o755)
            env["PATH"] = f"{bin_dir}:{env['PATH']}"
        if extra_env:
            env.update(extra_env)

        def git(*args):
            subprocess.run(["git", *args], cwd=repo, env=env, check=True,
                           stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)

        git("init", "-q", "-b", "main")
        for rel, content in files_base.items():
            p = repo / rel
            p.parent.mkdir(parents=True, exist_ok=True)
            p.write_text(content, encoding="utf-8")
        git("add", "-A", "-f")
        git("commit", "-q", "-m", "base")
        git("update-ref", "refs/remotes/origin/main", "HEAD")
        git("checkout", "-q", "-b", "pr")
        for rel, content in files_head.items():
            p = repo / rel
            if content is None:
                p.unlink()
            else:
                p.parent.mkdir(parents=True, exist_ok=True)
                p.write_text(content, encoding="utf-8")
        git("add", "-A", "-f")
        git("commit", "-q", "-m", commit_msg)
        return subprocess.run(["bash", str(MASS), "--base", "main"], cwd=repo, env=env,
                              capture_output=True, text=True)

    def test_detached_head_ci_pr_lookup_for_mass_and_narrow_scope(self):
        # Bare `gh pr view` exits 1 (Actions detached HEAD); explicit PR number succeeds.
        gh_detached = """#!/usr/bin/env bash
if [[ "$1" == "pr" && "$2" == "view" ]]; then
  shift 2
  [[ "${1:-}" != --* && -n "${1:-}" ]] || exit 1
  case "$*" in
    *"--json title,body"*) printf '{"title":"chore: cleanup","body":"Intentional deletion of old_widget.rs"}\\n' ;;
    *"--json title"*)      printf 'chore(gaps): stale commit but labeled\\n' ;;
    *"--json labels"*)     printf 'cross-cutting-acknowledged\\n' ;;
    *) exit 1 ;;
  esac
  exit 0
fi
exit 1
"""
        big = "".join(f"line {i}\n" for i in range(180))
        # 1. Rule B body mention resolved via PR_NUMBER + GITHUB_REPOSITORY
        res = self._run_mass_in_repo(
            {"src/old_widget.rs": big},
            {"src/old_widget.rs": None},
            "chore: cleanup",
            extra_env={"PR_NUMBER": "42", "GITHUB_REPOSITORY": "repairman29/chump"},
            gh_script=gh_detached,
        )
        self.assertEqual(res.returncode, 0, res.stdout + res.stderr)

        # 2. Rule C respects PR_TITLE env over stale chore(gaps): commit subject
        res = self._run_mass_in_repo(
            {"src/a.rs": "fn a() {}\n"},
            {"src/a.rs": "fn a() { let _ = 1; }\n"},
            "chore(gaps): original stale commit",
            extra_env={"PR_TITLE": "fix(a): retitled PR", "PR_NUMBER": "42",
                       "GITHUB_REPOSITORY": "repairman29/chump"},
            gh_script=gh_detached,
        )
        self.assertEqual(res.returncode, 0, res.stdout + res.stderr)

        # 3. Rule C cross-cutting-acknowledged label resolved via PR_NUMBER + GITHUB_REPOSITORY
        res = self._run_mass_in_repo(
            {"src/a.rs": "fn a() {}\n"},
            {"src/a.rs": "fn a() { let _ = 2; }\n"},
            "chore(gaps): cross-cutting with label",
            extra_env={"PR_NUMBER": "42", "GITHUB_REPOSITORY": "repairman29/chump"},
            gh_script=gh_detached,
        )
        self.assertEqual(res.returncode, 0, res.stdout + res.stderr)

    def test_narrow_scope_allows_gap_docs_and_root_markdown(self):
        # Legit historical shapes from merged-pr-replay (pr-702, pr-1425) + root markdown docs:
        for files_base, files_head, title in [
            ({"docs/gaps.yaml": "a: 1\n"}, {"docs/gaps.yaml": "a: 2\n"}, "chore(gaps): add row"),
            ({"docs/SOAK_72H_LOG.md": "x\n"}, {"docs/SOAK_72H_LOG.md": "y\n"}, "chore(gaps): sync log"),
            ({"README.md": "hi\n"}, {"README.md": "hello\n"}, "docs: update README"),
        ]:
            res = self._run_mass_in_repo(files_base, files_head, title, extra_env={"PR_TITLE": title})
            self.assertEqual(res.returncode, 0, f"{title}: {res.stdout}{res.stderr}")

        # Out-of-scope source/script edits under narrow prefixes must STILL block.
        for files_base, files_head, title in [
            ({"src/main.rs": "fn main(){}\n"}, {"src/main.rs": "fn main(){let _=1;}\n"}, "chore(gaps): sneak src"),
            ({"scripts/helper.sh": "echo 1\n"}, {"scripts/helper.sh": "echo 2\n"}, "docs: sneak script"),
        ]:
            res = self._run_mass_in_repo(files_base, files_head, title, extra_env={"PR_TITLE": title})
            self.assertEqual(res.returncode, 1, f"{title}: expected block, got {res.stdout}{res.stderr}")

    def test_crashed_block_is_not_a_pass(self):
        gate = self.fault(BOT_MERGE, "_sg_adds_floor=$((", "false; _sg_adds_floor=$((")
        self.assert_drift("pr-699", "scratch", "error", "--bot-merge", gate)

    def test_catches_loc_hint_ceiling_change(self):
        gate = self.fault(BOT_MERGE, "LOC_THRESHOLD:-500}", "LOC_THRESHOLD:-5000}")
        self.assert_drift("pr-379", "hint", "quiet", "--bot-merge", gate)

    def test_refuses_a_renamed_block(self):
        gate = self.fault(BOT_MERGE, "INFRA-993: scratch-commit guard", "INFRA-993: guard")
        self.assert_refused("0 headings match", "--bot-merge", gate)

    def test_refuses_a_thinned_corpus(self):
        self.assert_refused("historical rows", "--corpus", self.corpus_with(lambda rows: rows[:3]))

    def test_refuses_a_fold_that_hides_a_large_file(self):
        def edit(rows):
            rows[0]["folded"] = [["D", "src", 2, 0, 400]]
        self.assert_refused("hides files", "--corpus", self.corpus_with(edit))

    def test_refuses_an_unsafe_path(self):
        def edit(rows):
            rows[0]["files"][0][1] = "../outside"
        self.assert_refused("unsafe path", "--corpus", self.corpus_with(edit))

    def test_refuses_a_path_listed_twice(self):
        def edit(rows):
            rows[0]["files"].append(rows[0]["files"][0])
        self.assert_refused("listed twice", "--corpus", self.corpus_with(edit))

    def test_refuses_a_repo_that_does_not_match_the_row(self):
        def edit(rows):
            # Git pairs an empty add with an empty delete, so two files become one.
            rows[0]["files"] += [["A", "x/new", 0, 0], ["D", "x/old", 0, 0]]
        corpus = self.corpus_with(edit)
        self.assert_refused("corpus says", "--corpus", corpus, "--only", "pr-324")


if __name__ == "__main__":
    unittest.main()
