#!/usr/bin/env python3
"""Tests for the PR Provenance Attestation (m-3aae44e0). Hermetic: throwaway git repo."""

import copy
import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SCRIPT = ROOT / "scripts" / "dispatch" / "_pr_provenance.py"
sys.path.insert(0, str(SCRIPT.parent))

import _pr_provenance as pp  # noqa: E402

RECEIPT = dict(task_class="code", effort="m", node="cuphead", rail="claude", model_id="claude-opus-5-6")
RECEIPT_LINE = pp.cr.format_receipt(RECEIPT)
TESTS = {"passed": 12, "failed": 0, "skipped": 1}
LOG = b"12 passed, 1 skipped\n"


def leaves(node, path=()):
    """Every scalar field in the payload, as a key path."""
    if isinstance(node, dict):
        for key, value in node.items():
            yield from leaves(value, path + (key,))
    else:
        yield path, node


def mutate(payload, path, value):
    out = copy.deepcopy(payload)
    node = out
    for key in path[:-1]:
        node = node[key]
    node[path[-1]] = value
    return out


def redigest(payload):
    body = {k: v for k, v in payload.items() if k != "digest"}
    return {**body, "digest": pp.sha256(pp.canonical(body).encode())}


def line_of(payload):
    return f"{pp.PREFIX} {pp.canonical(payload)}"


class ProvenanceTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.repo = Path(tmp.name) / "r"
        self.repo.mkdir()
        self.log = Path(tmp.name) / "log"
        self.log.write_bytes(LOG)
        self.git("init", "-q", "-b", "main")
        self.commit("a.txt", "one\ntwo\n")
        self.git("checkout", "-q", "-b", "work")
        self.commit("a.txt", "one\n2\n")
        self.commit("b.bin", "\x00\x01")

    def git(self, *args):
        env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
        env.update(GIT_CONFIG_GLOBAL="/dev/null", GIT_CONFIG_NOSYSTEM="1")
        ident = ["-c", "user.name=t", "-c", "user.email=t@example.invalid", "-c", "commit.gpgsign=false"]
        return subprocess.run(["git", *ident, *args], cwd=self.repo, env=env, check=True,
                              capture_output=True, text=True).stdout.strip()

    def commit(self, name, text):
        (self.repo / name).write_text(text)
        self.git("add", "-A")
        self.git("commit", "-q", "-m", name)

    def line(self, **over):
        args = dict(receipt=RECEIPT, tests=TESTS, test_log_sha256=pp.sha256(LOG))
        args.update(over)
        return pp.build(pp.recompute(str(self.repo), "main", "work"), **args)

    def payload(self):
        return json.loads(pp.find_line(self.line()))

    def verify(self, body, head="work", **kw):
        return pp.verify(body, str(self.repo), "main", head, **kw)

    def rejects(self, body, why, **kw):
        with self.assertRaisesRegex(pp.Rejected, why):
            self.verify(body, **kw)

    def test_round_trip_binds_git_facts(self):
        got = self.verify(f"## Summary\r\n\r\n{RECEIPT_LINE}\r\n{self.line()}\r\n", test_log=LOG)
        self.assertEqual(got["recomputed"]["head_sha"], self.git("rev-parse", "work"))
        self.assertEqual(got["recomputed"]["base_sha"], self.git("rev-parse", "main"))

    def test_identical_inputs_give_identical_bytes_under_any_diff_config(self):
        first = self.line()
        for key, value in (("diff.noprefix", "true"), ("diff.context", "9"), ("diff.algorithm", "patience"),
                           ("diff.renames", "copies"), ("diff.mnemonicPrefix", "true"), ("color.ui", "always")):
            self.git("config", key, value)
        self.assertEqual(self.line(), first)

    def test_mutating_any_single_field_fails(self):
        payload = self.payload()
        paths = list(leaves(payload))
        self.assertEqual(len(paths), 14)
        for path, value in paths:
            with self.subTest(field=".".join(path)):
                changed = value + 1 if isinstance(value, int) else value[:-1] + ("0" if value[-1] != "0" else "1")
                with self.assertRaises(pp.Rejected):
                    self.verify(line_of(mutate(payload, path, changed)))

    def test_forged_git_facts_fail_even_with_a_fresh_digest(self):
        payload = self.payload()
        for key in payload["recomputed"]:
            with self.subTest(field=key):
                forged = redigest(mutate(payload, ("recomputed", key), "0" * 40))
                self.rejects(line_of(forged), f"git disagrees on {key}")

    def test_known_limit_forged_assertions_pass_with_a_fresh_digest(self):
        # Pins the documented boundary: this is not a signature.
        forged = line_of(redigest(mutate(self.payload(), ("asserted", "tests", "passed"), 9999)))
        self.assertEqual(self.verify(forged)["asserted"]["tests"]["passed"], 9999)
        # What evidence is at hand still gets cross-checked.
        other = line_of(redigest(mutate(self.payload(), ("asserted", "receipt", "node"), "elsewhere")))
        self.rejects(f"{RECEIPT_LINE}\n{other}", "differs from the body")
        self.rejects(self.line(), "test log does not match", test_log=b"other")

    def test_new_commit_makes_it_stale_but_base_advancing_does_not(self):
        line = self.line()
        self.git("checkout", "-q", "main")
        self.commit("c.txt", "unrelated\n")
        self.verify(line)
        self.git("checkout", "-q", "work")
        self.git("merge", "-q", "--no-edit", "main")
        self.rejects(line, "git disagrees on base_sha,head_sha")

    def test_empty_diff_rejected(self):
        with self.assertRaisesRegex(pp.Rejected, "empty diff"):
            pp.recompute(str(self.repo), "main", "main")

    def test_missing_duplicate_or_malformed_rejected(self):
        line, payload = self.line(), self.payload()
        self.rejects("no attestation", "found 0")
        self.rejects(f"{line}\n{line}", "found 2")
        self.rejects(f"{pp.PREFIX} {{nope", "not valid JSON")
        self.rejects(f"{pp.PREFIX} []", "missing or unknown")
        self.rejects(line_of({**payload, "extra": 1}), "missing or unknown")
        self.rejects(line.replace('"asserted"', '"schema":"x","asserted"', 1), "canonical")
        self.rejects(line_of(redigest({**payload, "recomputed": None})), "git disagrees")

    def test_bad_counts_and_receipts_rejected_on_both_sides(self):
        bad = [
            (("tests", "passed"), -1), (("tests", "passed"), True), (("tests", "skipped"), None),
            (("tests", "failed"), 2), (("tests",), {"passed": 1}), (("test_log_sha256",), "abc"),
            (("receipt", "model_id"), "claude-haiku-5-5"), (("receipt", "rail"), "unresolved"),
            (("receipt",), {}),
        ]
        for path, value in bad:
            with self.subTest(path=path, value=value):
                forged = redigest(mutate(self.payload(), ("asserted",) + path, value))
                with self.assertRaises(pp.Rejected):
                    self.verify(line_of(forged))
                with self.assertRaises(pp.Rejected):
                    self.line(**forged["asserted"])

    def cli(self, *args, stdin="", **env):
        return subprocess.run([sys.executable, str(SCRIPT), *args, "--repo", str(self.repo), "--base", "main"],
                              input=stdin, text=True, capture_output=True, env={**os.environ, **env})

    def test_cli_upsert_is_idempotent_and_verifies(self):
        gen = ["generate", "--passed", "12", "--failed", "0", "--skipped", "1",
               "--test-log", str(self.log), "--upsert"]
        one = self.cli(*gen, stdin="body\n", CHUMP_COMPLETION_RECEIPT=RECEIPT_LINE)
        self.assertEqual(one.returncode, 0, one.stderr)
        two = self.cli(*gen, stdin=one.stdout, CHUMP_COMPLETION_RECEIPT=RECEIPT_LINE)
        self.assertEqual(two.stdout, one.stdout)
        ok = self.cli("verify", stdin=two.stdout)
        self.assertEqual(ok.returncode, 0, ok.stdout + ok.stderr)
        self.assertIn("unsigned", ok.stdout)
        self.assertIn("asserted, not provable", ok.stdout)
        self.assertEqual(self.cli("verify", stdin="body").returncode, 1)
        self.assertEqual(self.cli("verify", "--head", "nope", stdin=two.stdout).returncode, 2)
        self.assertEqual(self.cli(*gen, stdin="body", CHUMP_COMPLETION_RECEIPT="").returncode, 1)


if __name__ == "__main__":
    unittest.main()
