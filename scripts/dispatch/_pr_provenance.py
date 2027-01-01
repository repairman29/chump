#!/usr/bin/env python3
"""PR Provenance Attestation: a digest-bound record of what a PR contains.

One line of the PR body, canonical JSON, no clock and no network:

  PR-Provenance: {"asserted":{...},"digest":"...","recomputed":{...},"schema":"..."}

recomputed  head SHA, merge-base SHA and diff hash. The verifier rederives these
            from git, so they cannot be wrong without failing.
asserted    completion receipt (model/rail/node), test counts, test-log SHA-256.
            Git cannot confirm these; the verifier checks shape and policy only.

NOT a signature. The digest catches corruption and partial edits. It does not
prove who wrote the line: anyone can recompute it. Authorship needs a key.

A rebase or branch update changes the head, so the old line stops verifying and
must be regenerated.

Usage:
  CHUMP_COMPLETION_RECEIPT=<line> _pr_provenance.py generate --base origin/main \\
      --passed N --failed N --skipped N --test-log FILE [--upsert < body > new_body]
  _pr_provenance.py verify --base origin/main [--head SHA] [--test-log FILE] < pr_body
      exit 0 accepted, 1 rejected (reason on stdout), 2 could not run
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import _completion_receipt as cr  # noqa: E402

PREFIX = "PR-Provenance:"
SCHEMA = "chump.pr-provenance/v1"
COUNTS = ("passed", "failed", "skipped")
SHA256 = re.compile(r"[0-9a-f]{64}")
# Every option here pins something user or repo config could otherwise change.
DIFF = (
    "diff --binary --full-index --no-ext-diff --no-textconv --no-color --no-renames "
    "--no-relative --diff-algorithm=myers --no-indent-heuristic --unified=3 "
    "--inter-hunk-context=0 --src-prefix=a/ --dst-prefix=b/ --submodule=short "
    "--ignore-submodules=none -O/dev/null"
).split()


class Rejected(Exception):
    """The attestation is absent, malformed, stale or against policy."""


def canonical(value: object) -> str:
    return json.dumps(value, sort_keys=True, separators=(",", ":"), ensure_ascii=True)


def sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def git(repo: str, *args: str) -> bytes:
    env = {k: v for k, v in os.environ.items() if k != "GIT_DIFF_OPTS"}
    cmd = ["git", "--no-replace-objects", "-c", "core.quotePath=true",
           "-c", "diff.suppressBlankEmpty=false", "-C", repo, *args]
    return subprocess.run(cmd, check=True, capture_output=True, env=env).stdout


def recompute(repo: str, base: str, head: str) -> dict:
    def commit(ref: str) -> str:
        return git(repo, "rev-parse", "--verify", "--end-of-options", ref + "^{commit}").decode().strip()

    head_sha = commit(head)
    base_sha = git(repo, "merge-base", commit(base), head_sha).decode().strip()
    diff = git(repo, *DIFF, base_sha, head_sha, "--")
    if not diff:
        raise Rejected("empty diff, nothing to attest")
    return {"base_sha": base_sha, "diff_sha256": sha256(diff), "head_sha": head_sha}


def check_asserted(asserted: object) -> None:
    if not isinstance(asserted, dict) or set(asserted) != {"receipt", "test_log_sha256", "tests"}:
        raise Rejected("asserted section has missing or unknown fields")
    receipt, tests, log = asserted["receipt"], asserted["tests"], asserted["test_log_sha256"]
    if not isinstance(receipt, dict) or set(receipt) != set(cr.FIELDS) or not all(
        isinstance(v, str) for v in receipt.values()
    ):
        raise Rejected("completion receipt has missing or unknown fields")
    ok, reason = cr.verify_receipt(receipt)
    if not ok:
        raise Rejected(f"completion receipt rejected: {reason}")
    # type() rather than isinstance(): bool is an int subclass.
    if not isinstance(tests, dict) or set(tests) != set(COUNTS) or any(
        type(v) is not int or v < 0 for v in tests.values()
    ):
        raise Rejected("test counts must be non-negative integers for " + "/".join(COUNTS))
    if tests["failed"]:
        raise Rejected(f"attests {tests['failed']} failing test(s)")
    if not isinstance(log, str) or not SHA256.fullmatch(log):
        raise Rejected("test_log_sha256 is not a SHA-256")


def build(recomputed: dict, receipt: dict, tests: dict, test_log_sha256: str) -> str:
    asserted = {"receipt": receipt, "test_log_sha256": test_log_sha256, "tests": tests}
    check_asserted(asserted)
    payload = {"asserted": asserted, "recomputed": recomputed, "schema": SCHEMA}
    payload["digest"] = sha256(canonical(payload).encode())
    return f"{PREFIX} {canonical(payload)}"


def find_line(body: str) -> str:
    lines = [ln.strip() for ln in body.splitlines() if ln.strip().startswith(PREFIX)]
    if len(lines) != 1:
        raise Rejected(f"expected exactly 1 attestation, found {len(lines)}")
    return lines[0][len(PREFIX):].strip()


def verify(body: str, repo: str, base: str, head: str, test_log: bytes | None = None) -> dict:
    raw = find_line(body)
    try:
        payload = json.loads(raw)
    except (ValueError, RecursionError):
        raise Rejected("attestation is not valid JSON") from None
    if not isinstance(payload, dict) or set(payload) != {"asserted", "digest", "recomputed", "schema"}:
        raise Rejected("attestation has missing or unknown fields")
    if payload["schema"] != SCHEMA:
        raise Rejected("unsupported schema")
    # Also catches duplicate keys, which json.loads silently collapses.
    if canonical(payload) != raw:
        raise Rejected("attestation is not in canonical form")
    unsigned = {k: v for k, v in payload.items() if k != "digest"}
    if payload["digest"] != sha256(canonical(unsigned).encode()):
        raise Rejected("digest mismatch")

    actual = recompute(repo, base, head)
    if payload["recomputed"] != actual:
        claimed = payload["recomputed"] if isinstance(payload["recomputed"], dict) else {}
        wrong = [k for k in sorted(actual) if claimed.get(k) != actual[k]]
        raise Rejected("stale or wrong, git disagrees on " + ",".join(wrong or ["field set"]))

    check_asserted(payload["asserted"])
    in_body = cr.parse_receipts(body)
    if in_body and in_body != [payload["asserted"]["receipt"]]:
        raise Rejected("attested receipt differs from the body's Completion-Receipt")
    if test_log is not None and sha256(test_log) != payload["asserted"]["test_log_sha256"]:
        raise Rejected("test log does not match test_log_sha256")
    return payload


def upsert(body: str, line: str) -> str:
    kept = [ln for ln in body.splitlines() if not ln.strip().startswith(PREFIX)]
    return ("\n".join(kept).rstrip() + "\n\n" + line).lstrip("\n") + "\n"


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="PR Provenance Attestation (digest-bound, unsigned)")
    sub = parser.add_subparsers(dest="cmd", required=True)
    gen, ver = sub.add_parser("generate"), sub.add_parser("verify")
    for cmd in (gen, ver):
        cmd.add_argument("--repo", default=".")
        cmd.add_argument("--base", default="origin/main")
        cmd.add_argument("--head", default="HEAD")
        cmd.add_argument("--test-log", required=cmd is gen)
    for name in COUNTS:
        gen.add_argument(f"--{name}", type=int, required=True)
    gen.add_argument("--upsert", action="store_true", help="PR body on stdin, updated body on stdout")
    args = parser.parse_args(argv)

    try:
        log = None
        if args.test_log:
            with open(args.test_log, "rb") as fh:
                log = fh.read()
        if args.cmd == "verify":
            payload = verify(sys.stdin.read(), args.repo, args.base, args.head, log)
            print("ACCEPTED (digest-bound, unsigned)")
            print("recomputed from git: " + canonical(payload["recomputed"]))
            print("asserted, not provable from git: " + canonical(payload["asserted"]))
            return 0
        receipts = cr.parse_receipts(os.environ.get("CHUMP_COMPLETION_RECEIPT", ""))
        if len(receipts) != 1:
            raise Rejected(f"CHUMP_COMPLETION_RECEIPT must hold exactly 1 receipt, found {len(receipts)}")
        tests = {name: getattr(args, name) for name in COUNTS}
        line = build(recompute(args.repo, args.base, args.head), receipts[0], tests, sha256(log))
        sys.stdout.write(upsert(sys.stdin.read(), line) if args.upsert else line + "\n")
        return 0
    except Rejected as exc:
        print(f"REJECTED: {exc}", file=sys.stdout if args.cmd == "verify" else sys.stderr)
        return 1
    except subprocess.CalledProcessError as exc:
        print("ERROR: git: " + exc.stderr.decode(errors="replace").strip(), file=sys.stderr)
        return 2
    except OSError as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
