#!/usr/bin/env python3
"""Tests for the Completion-Receipt Model Lock (m-ch1mlock).

Run by scripts/ci/test-worker-run-node-aware.sh. Standard library only.
"""

import json
import os
import subprocess
import sys
import unittest

REPO = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
SCRIPT = os.path.join(REPO, "scripts", "dispatch", "_resolve_model.py")
sys.path.insert(0, os.path.dirname(SCRIPT))

import _resolve_model as rm  # noqa: E402

SUB_FLOOR = [
    "haiku",
    "claude-haiku-5-5",
    "flash",
    "flash-lite",
    "gemini-2.5-flash-lite",
    "z-ai/glm-4.7-flash",
    "gemini-4-carbon-medium",
    "gemini-4-hydrogen-high",
    "local_ollama",
]
AT_FLOOR = ["claude-opus-5-6", "claude-sonnet-5-5", "gemini-4-neon-high", "openai/gpt-oss-120b"]


def receipt(**over):
    base = {
        "gap_id": "INFRA-1",
        "task_class": "coding",
        "effort": "s",
        "node": "cuphead",
        "rail": "agy",
        "model_id": "claude-opus-5-6",
    }
    base.update(over)
    return base


def accepted(**over):
    return rm.verify_receipt(receipt(**over))[0]


class VerifyReceipt(unittest.TestCase):
    def test_l2_rejected_on_every_sub_floor_model(self):
        for model in SUB_FLOOR:
            for task_class in ("coding", "architecture", "cognition", "research"):
                with self.subTest(model=model, task_class=task_class):
                    self.assertFalse(accepted(model_id=model, task_class=task_class, effort="xs"))

    def test_l2_accepted_at_floor(self):
        for model in AT_FLOOR:
            with self.subTest(model=model):
                self.assertTrue(accepted(model_id=model))
                self.assertTrue(accepted(model_id=model, task_class="architecture", effort="xl"))

    def test_local_rail_rejected_whatever_the_model_name(self):
        self.assertFalse(accepted(rail="local_ollama", model_id="qwen2.5:14b"))
        self.assertFalse(accepted(rail="local-ollama", model_id="qwen2.5:14b"))
        self.assertTrue(accepted(rail="local_ollama", model_id="gemma", task_class="triage"))

    def test_l1a_classes_allowed_only_at_xs_and_s(self):
        for task_class in rm.L1A_TASK_CLASSES:
            for effort, want in (("xs", True), ("s", True), ("m", False), ("xl", False), ("", False)):
                with self.subTest(task_class=task_class, effort=effort):
                    self.assertEqual(
                        accepted(task_class=task_class, effort=effort, model_id="haiku"), want
                    )

    def test_unknown_class_is_treated_as_l2(self):
        self.assertFalse(accepted(task_class="chores", model_id="haiku"))

    def test_missing_or_unproven_fields_rejected(self):
        for field in rm.RECEIPT_FIELDS:
            for value in ("", "unknown", "default", None):
                with self.subTest(field=field, value=value):
                    self.assertFalse(accepted(**{field: value}))
            partial = receipt()
            del partial[field]
            self.assertFalse(rm.verify_receipt(partial)[0])
        self.assertFalse(rm.verify_receipt([])[0])

    def test_model_names_match_on_words(self):
        self.assertFalse(rm.is_sub_floor("flashpoint-pro"))
        self.assertTrue(rm.is_sub_floor("cascade:flash"))


class ClassifyTask(unittest.TestCase):
    def classify(self, title, effort="xs", domain="infra", tags="", priority="P2", gap_id="INFRA-1"):
        return rm.receipt_task_class(gap_id, effort, domain, priority, tags, title)

    def test_mechanical(self):
        self.assertEqual(self.classify("DOC: Fix typo in README"), "typo")
        self.assertEqual(self.classify("[m-abc123] Triage stale issues"), "triage")
        self.assertEqual(self.classify("Weekly digest", tags="status"), "status")
        self.assertEqual(self.classify("Look at queue", domain="triage"), "triage")

    def test_coding_titles_that_mention_mechanical_words(self):
        for title in (
            "Fix status endpoint 500",
            "Scout agent loses heartbeat",
            "Lint engine crashes on empty file",
            "Implement typo-tolerant search",
            "Status page renders blank",
        ):
            with self.subTest(title=title):
                self.assertEqual(self.classify(title), "coding")

    def test_guards_override_a_mechanical_tag(self):
        self.assertEqual(self.classify("Triage", tags="triage", effort="m"), "coding")
        self.assertEqual(self.classify("Triage", tags="triage", effort="l"), "architecture")
        self.assertEqual(self.classify("Triage", tags="triage", priority="P0"), "coding")
        self.assertEqual(self.classify("Triage auth tokens", tags="triage"), "coding")
        self.assertEqual(self.classify("Triage", tags="triage", gap_id="COG-1"), "cognition")


class RouterAgreesWithLock(unittest.TestCase):
    def test_router_output_always_passes_the_lock(self):
        os.environ.pop("CHUMP_WORK_BACKEND", None)
        titles = ["Fix button colour", "Fix typo in README", "Triage stale issues", "Update docs copy"]
        cached_load = rm.load_routing_yaml
        cache = {}

        def _cached(path):
            if path not in cache:
                cache[path] = cached_load(path)
            return cache[path]

        rm.load_routing_yaml = _cached
        self.addCleanup(setattr, rm, "load_routing_yaml", cached_load)
        for backend in ("claude", "agy", "chump-local"):
            os.environ["FLEET_BACKEND"] = backend
            self.addCleanup(os.environ.pop, "FLEET_BACKEND", None)
            for gap_id in ("INFRA-1", "COG-1", "EVAL-1", "RESEARCH-1", "m-ch1mlock"):
                for title in titles:
                    for effort in ("xs", "s", "m", "l"):
                        for prio in ("P0", "P2"):
                            for fallback in ("haiku", "flash", "sonnet", "opus"):
                                for root in (REPO, "/nonexistent"):
                                    model = rm.resolve_model(
                                        gap_id, effort, "infra", root, fallback, prio, "", title
                                    )
                                    cls = rm.receipt_task_class(
                                        gap_id, effort, "infra", prio, "", title
                                    )
                                    with self.subTest(
                                        b=backend, g=gap_id, t=title, e=effort, p=prio, f=fallback
                                    ):
                                        self.assertTrue(
                                            accepted(task_class=cls, effort=effort, model_id=model)
                                        )

    def test_mechanical_work_still_uses_the_cheap_tier(self):
        os.environ["FLEET_BACKEND"] = "agy"
        self.addCleanup(os.environ.pop, "FLEET_BACKEND", None)
        model = rm.resolve_model("INFRA-1", "xs", "infra", REPO, "opus", "P2", "", "Fix typo in README")
        self.assertEqual(model, "flash")


class CommandLine(unittest.TestCase):
    def run_cli(self, args, stdin, **env):
        return subprocess.run(
            [sys.executable, SCRIPT, *args],
            input=stdin,
            capture_output=True,
            text=True,
            env={**os.environ, **env},
        )

    def stamp(self, gaps, model="gemini-4-neon-high"):
        args = ["receipt-stamp", "--node", "cuphead", "--rail", "agy", "--model-id", model]
        return self.run_cli(args, json.dumps(gaps), GAP_ID="G-1").stdout

    def test_stamp_reads_both_gap_shapes_and_is_deterministic(self):
        gap = {"id": "G-1", "effort": "xs", "title": "Fix typo"}
        out = self.stamp([gap])
        self.assertEqual(out, self.stamp({"gaps": [gap]}))
        got = json.loads(out)
        self.assertEqual(
            [got[k] for k in rm.RECEIPT_FIELDS], ["typo", "cuphead", "agy", "gemini-4-neon-high"]
        )

    def test_main_reads_both_gap_shapes(self):
        gap = {"id": "m-ch1mlock", "effort": "xs", "priority": "P2", "title": "Fix typo in README"}
        list_out = self.run_cli(
            [], json.dumps([gap]), GAP_ID="m-ch1mlock", REPO_ROOT=REPO, FLEET_BACKEND="agy"
        ).stdout.strip()
        hopper_out = self.run_cli(
            [], json.dumps({"gaps": [gap]}), GAP_ID="m-ch1mlock", REPO_ROOT=REPO, FLEET_BACKEND="agy"
        ).stdout.strip()
        self.assertEqual(list_out, "flash")
        self.assertEqual(hopper_out, list_out)

    def test_unknown_gap_defaults_to_l2(self):
        self.assertEqual(json.loads(self.stamp([]))["task_class"], "coding")

    def test_verify_exit_codes_on_json_and_pr_body(self):
        good, bad = json.dumps(receipt()), json.dumps(receipt(model_id="haiku"))
        for text, want in (
            (good, 0),
            (bad, 1),
            (f"## Changes\n\nCompletion-Receipt: {good}\n", 0),
            (f"## Changes\r\n\r\nCompletion-Receipt: {bad}\r\n", 1),
            ("no receipt here", 1),
            (f"Completion-Receipt: {good}\nCompletion-Receipt: {good}\n", 1),
            ("{}", 1),
            ("", 1),
        ):
            with self.subTest(text=text):
                proc = self.run_cli(["receipt-verify"], text)
                self.assertEqual(proc.returncode, want, proc.stdout + proc.stderr)

    def test_upsert_replaces_and_is_idempotent(self):
        old, new = json.dumps(receipt(model_id="haiku")), json.dumps(receipt())
        once = rm.upsert_receipt(f"Body\n\nCompletion-Receipt: {old}\n", new)
        self.assertEqual(once, rm.upsert_receipt(once, new))
        self.assertTrue(once.startswith("Body\n"))
        self.assertEqual(rm.parse_receipt(once)[0], receipt())


if __name__ == "__main__":
    unittest.main()
