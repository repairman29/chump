#!/usr/bin/env python3
"""Tests for the Completion-Receipt Model Lock (m-ch1mlock). Hermetic: gh is a stub."""

import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "scripts" / "dispatch"))

import _completion_receipt as cr  # noqa: E402
import _resolve_model as rm  # noqa: E402

LIB = ROOT / "scripts" / "coord" / "lib" / "completion-receipt.sh"
SUB_FLOOR = [
    ("claude", "claude-haiku-5-5"),
    ("agy", "gemini-2.5-flash-lite"),
    ("agy", "gemini-2.5-flash"),
    ("agy", "gemini-4-hydrogen-high"),
    ("agy", "gemini-4-carbon-medium"),
    ("local_ollama", "qwen2.5:14b"),
    ("local-ollama", "gemma-4-e4b"),
]
MECHANICAL = "triage summarize scout format typo status brief classify lint".split()


def receipt(task_class, effort, rail, model_id, node="cj"):
    return dict(task_class=task_class, effort=effort, node=node, rail=rail, model_id=model_id)


class VerifyTest(unittest.TestCase):
    def test_l2_rejected_on_every_sub_floor_model(self):
        for rail, model in SUB_FLOOR:
            for cls in ("code", "architecture", "something_new"):
                for effort in ("xs", "s", "m", "l"):
                    with self.subTest(model=model, cls=cls, effort=effort):
                        self.assertFalse(cr.verify_receipt(receipt(cls, effort, rail, model))[0])

    def test_mechanical_permitted_only_at_xs_s(self):
        for rail, model in SUB_FLOOR:
            for cls in MECHANICAL:
                for effort, want in (("xs", True), ("s", True), ("m", False), ("", False)):
                    with self.subTest(model=model, cls=cls, effort=effort):
                        got = cr.verify_receipt(receipt(cls, effort, rail, model))[0]
                        self.assertEqual(got, want)

    def test_floor_models_accepted_for_l2(self):
        for model in ("claude-opus-5-6", "claude-sonnet-5-5", "gemini-4-neon-high"):
            self.assertTrue(cr.verify_receipt(receipt("code", "l", "claude", model))[0])

    def test_incomplete_receipt_fails_closed(self):
        for key in cr.REQUIRED:
            bad = receipt("typo", "xs", "claude", "claude-opus-5-6")
            bad[key] = "unresolved"
            self.assertFalse(cr.verify_receipt(bad)[0], key)
            del bad[key]
            self.assertFalse(cr.verify_receipt(bad)[0], key)

    def test_missing_or_duplicate_receipt_rejected(self):
        good = cr.format_receipt(receipt("code", "m", "claude", "claude-opus-5-6"))
        self.assertTrue(cr.verify_text(f"body\r\n\r\n{good}\r\n")[0])
        self.assertFalse(cr.verify_text("body only")[0])
        self.assertFalse(cr.verify_text(f"{good}\n{good}")[0])

    def test_field_values_cannot_inject_fields(self):
        line = cr.format_receipt(receipt("code", "m", "agy", "flash model_id=opus\nx"))
        self.assertEqual(len(line.splitlines()), 1)
        self.assertFalse(cr.verify_text(line)[0])


class ClassifyTest(unittest.TestCase):
    def test_classes(self):
        cases = [
            ("xs", "ZERO-WASTE: Fix typo in README", "typo"),
            ("s", "[m-abc123] Summarize the weekly digest", "summarize"),
            ("xs", "CREDIBLE: triage stale PRs", "triage"),
            ("s", "Fix lint warnings in scripts", "lint"),
            ("xs", "Fix status endpoint returning 500", "code"),
            ("s", "Triage router: implement retries", "code"),
            ("s", "Format parser drops trailing row; rewrite it", "code"),
            ("xs", "Off by one in pager", "code"),
            ("xl", "Triage everything", "architecture"),
            ("s", "Architecture brief", "architecture"),
        ]
        for effort, title, want in cases:
            with self.subTest(title=title):
                self.assertEqual(rm.receipt_task_class(effort, "INFRA", "", title), want)

    def test_tag_and_p0(self):
        self.assertEqual(rm.receipt_task_class("s", "", "task_class:scout", "Look at X"), "scout")
        self.assertEqual(rm.receipt_task_class("s", "", "", "Triage X", "P0"), "code")

    def test_resolver_never_dispatches_a_rejectable_pair(self):
        os.environ["FLEET_BACKEND"] = "agy"
        self.addCleanup(os.environ.pop, "FLEET_BACKEND", None)
        for effort in ("xs", "s", "m", "l"):
            for title in ("Off by one in pager", "Fix typo in README", "Update docs label"):
                for fallback in ("flash", "flash-lite", "claude-haiku-5-5", "local_ollama"):
                    model = rm.resolve_model("X-1", effort, "", str(ROOT), fallback, "P2", "", title)
                    cls = rm.receipt_task_class(effort, "", "", title, "P2")
                    with self.subTest(effort=effort, title=title, fallback=fallback, model=model):
                        self.assertTrue(cr.verify_receipt(receipt(cls, effort, "agy", model))[0])
        self.assertEqual(
            rm.resolve_model("X-1", "xs", "", str(ROOT), "flash", "P2", "", "Fix typo"), "flash"
        )

    def test_claude_backend_and_sonnet_inputs_clamp_to_opus_floor(self):
        os.environ["FLEET_BACKEND"] = "claude"
        self.addCleanup(os.environ.pop, "FLEET_BACKEND", None)
        for fallback in ("sonnet", "claude-sonnet-5-5", "haiku", "claude-haiku-5-5", "flash"):
            self.assertEqual(
                rm.resolve_model("X-1", "xs", "docs", str(ROOT), fallback, "P2", "", "Fix typo"),
                "opus",
            )


class UpsertTest(unittest.TestCase):
    def test_replaces_agent_receipt_and_clears_stale_hold(self):
        bad = cr.format_receipt(receipt("code", "m", "agy", "gemini-2.5-flash"))
        good = cr.format_receipt(receipt("code", "m", "claude", "claude-opus-5-6"))
        held = cr.upsert(f"## Changes\n- x\n\n{good}\n", bad)
        self.assertIn("\nAuto-merge: hold (completion receipt rejected:", held)
        self.assertNotIn("opus", held)
        fixed = cr.upsert(held, good)
        self.assertEqual(fixed, f"## Changes\n- x\n\n{good}\n")
        self.assertEqual(cr.upsert(fixed, good), fixed)


class ShellTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.tmp = Path(tmp.name)
        stub = self.tmp / "gh"
        stub.write_text(
            '#!/usr/bin/env bash\nprintf "%s\\n" "$*" >> "$T/gh.log"\n'
            'case "$*" in *PATCH*) [[ -z "${GH_FAIL:-}" ]] || exit 1; printf "%s" "${!#}" > "$T/patched" ;;'
            ' api*) printf "agent body" ;; esac\n'
        )
        stub.chmod(0o755)

    def sh(self, script, **env):
        rails = ("CHUMP_", "OPENAI_", "ANTHROPIC_", "GEMINI_", "GOOGLE_", "MISTRAL_", "CLAUDE_CODE_")
        base = {k: v for k, v in os.environ.items() if not k.startswith(rails)}
        base["HOME"] = str(self.tmp)
        base.update(PATH=f"{self.tmp}:{base['PATH']}", T=str(self.tmp), GAP_ID="INFRA-1",
                    CHUMP_NODE_ID="cj", CHUMP_AMBIENT_LOG=str(self.tmp / "amb"), **env)
        return subprocess.run(["bash", "-euc", f'source "{LIB}"; {script}'],
                              env=base, text=True, capture_output=True)

    def settle(self, rail, model, gaps, **env):
        return self.sh(
            f"completion_receipt_begin {rail} {model}; "
            "completion_receipt_settle https://github.com/acme/w/pull/7",
            gap_json=json.dumps(gaps), **env)

    GAP = {"id": "INFRA-1", "effort": "m", "title": "Pager off by one"}

    def test_accepted_receipt_is_stamped_for_both_json_shapes(self):
        for gaps in ([self.GAP], {"gaps": [self.GAP]}):
            r = self.settle("claude", "claude-opus-5-6", gaps)
            self.assertEqual(r.returncode, 0, r.stderr)
            self.assertEqual(
                (self.tmp / "patched").read_text(),
                "body=agent body\n\nCompletion-Receipt: task_class=code effort=m "
                "node=cj rail=claude model_id=claude-opus-5-6")
        self.assertNotIn("--disable-auto", (self.tmp / "gh.log").read_text())

    def test_rejected_receipt_is_disarmed_held_and_logged(self):
        r = self.settle("agy", "gemini-4-hydrogen-high", [self.GAP])
        self.assertEqual(r.returncode, 1, r.stderr)
        self.assertIn("--disable-auto", (self.tmp / "gh.log").read_text())
        self.assertIn("\nAuto-merge: hold", (self.tmp / "patched").read_text())
        event = json.loads((self.tmp / "amb").read_text())
        self.assertEqual(event["kind"], "completion_receipt_rejected")

    def test_failed_patch_is_reported(self):
        r = self.settle("claude", "claude-opus-5-6", [self.GAP], GH_FAIL="1")
        self.assertEqual(r.returncode, 2)

    def test_local_target(self):
        cases = [
            ({}, "", "local_ollama unresolved"),
            ({"OPENAI_MODEL": "qwen2.5:14b"}, "", "local_ollama qwen2.5:14b"),
            ({"OPENAI_MODEL": "x", "OPENAI_API_BASE": "https://api.groq.com/v1"}, "", "chump-local x"),
            ({"CHUMP_FREE_TIER_PROVIDERS": "devstral@https://m.ai/v1:K,b@c:D"}, "", "chump-local devstral"),
            ({"CHUMP_FREE_TIER_PROVIDERS": "a@http://127.0.0.1:11434/v1:K"}, "glm", "local_ollama glm"),
            # A configured cloud rail never falls back to Ollama, so never claim it did.
            ({"ANTHROPIC_API_KEY": "k", "OPENAI_MODEL": "claude-opus-5-6"}, "", "chump-local claude-opus-5-6"),
            ({"CLAUDE_CODE_OAUTH_TOKEN": "t", "OPENAI_MODEL": "qwen2.5:14b"}, "", "chump-local unresolved"),
            ({"CHUMP_AUTH_MODE": "oauth"}, "", "chump-local unresolved"),
            ({"CHUMP_PROVIDER_3_ENABLED": "1"}, "", "chump-local unresolved"),
            ({"CHUMP_PROVIDER_3_ENABLED": "1", "CHUMP_CASCADE_ENABLED": "0"}, "", "local_ollama unresolved"),
            ({"CHUMP_WORK_BACKEND": "ollama", "ANTHROPIC_API_KEY": "k", "OPENAI_MODEL": "qwen2.5:14b"}, "",
             "local_ollama qwen2.5:14b"),
            ({"OPENAI_API_BASE": "http://127.0.0.1:11434/v1", "ANTHROPIC_API_KEY": "k"}, "", "local_ollama unresolved"),
        ]
        for env, pin, want in cases:
            with self.subTest(env=env):
                r = self.sh(f'completion_receipt_local_target "{pin}"', **env)
                self.assertEqual(r.stdout.strip(), want, r.stderr)

    def test_bot_merge_refuses_rejected_receipt_before_any_gh_call(self):
        bad = cr.format_receipt(receipt("code", "m", "agy", "gemini-2.5-flash"))
        # Create AUTONOMY_LEVEL file to bypass fleet kill switch so the completion-receipt gate runs
        autonomy_dir = self.tmp / "home" / ".chump"
        autonomy_dir.mkdir(parents=True, exist_ok=True)
        (autonomy_dir / "AUTONOMY_LEVEL").write_text("5\n")
        r = self.sh(f'cd "{ROOT}"; bash scripts/coord/bot-merge.sh --gap INFRA-1 --dry-run',
                    CHUMP_COMPLETION_RECEIPT=bad, CHUMP_AUTO_INSTALL_HOOKS="0",
                    HOME=str(self.tmp / "home"))
        self.assertEqual(r.returncode, 23, r.stdout + r.stderr)
        self.assertIn("L2 work on sub-floor", r.stdout + r.stderr)
        log = self.tmp / "gh.log"
        self.assertNotIn("pr create", log.read_text() if log.exists() else "")


if __name__ == "__main__":
    unittest.main()
