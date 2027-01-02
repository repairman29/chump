"""Repro for holler-fp:a053222cf0d3031c.

~/Library/LaunchAgents/ai.chump.discord-gateway.plist was zero bytes, so launchd
never loaded it, and nothing reported the dead job. Run the real fleet doctor
against such a home and require a failing check that names the job.
"""

import json
import os
import plistlib
import subprocess
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

DOCTOR = Path(__file__).resolve().parents[1] / "scripts/coord/fleet-doctor-strict.sh"
LABEL = "ai.chump.discord-gateway"


def failing_checks_naming_job(home, plist_bytes, loaded):
    """Run the whole doctor; return its failing checks that mention LABEL."""
    agents = home / "Library" / "LaunchAgents"
    agents.mkdir(parents=True)
    (agents / f"{LABEL}.plist").write_bytes(plist_bytes)

    fakes = home / "bin"
    fakes.mkdir()
    row = f"-\\t0\\t{LABEL}\\n" if loaded else ""
    stubs = {
        "launchctl": f"[ \"$1\" = list ] || exit 1\nprintf 'PID\\tStatus\\tLabel\\n{row}'",
    }
    # Keep the sweep off the network and away from this host's own fleet.
    for tool in ("gh", "ssh", "curl", "chump", "systemctl", "tailscale"):
        stubs[tool] = "exit 1"
    for tool, body in stubs.items():
        path = fakes / tool
        path.write_text(f"#!/bin/sh\n{body}\n")
        path.chmod(0o755)

    env = {
        "HOME": str(home),
        "PATH": f"{fakes}:{os.environ['PATH']}",
        "CHUMP_AMBIENT_LOG": str(home / "ambient.jsonl"),
        "PEER_REACHABILITY_TIMEOUT_S": "1",
    }
    run = subprocess.run(
        ["bash", str(DOCTOR), "--json"],
        env=env, capture_output=True, text=True, timeout=170,
    )
    report = json.loads(run.stdout[run.stdout.index('{"pass"'):])
    assert len(report["checks"]) > 5, "the doctor did not complete its sweep"
    return [c for c in report["checks"] if c["status"] == "fail" and LABEL in json.dumps(c)]


def test_zero_byte_launchagent_is_reported(tmp_path):
    healthy = plistlib.dumps({"Label": LABEL, "ProgramArguments": ["/bin/sh"]})
    with ThreadPoolExecutor() as pool:
        ok = pool.submit(failing_checks_naming_job, tmp_path / "healthy", healthy, True)
        dead = pool.submit(failing_checks_naming_job, tmp_path / "dead", b"", False)

    assert not ok.result(), "a healthy, loaded job must not be reported"
    assert dead.result(), (
        f"zero-byte {LABEL}.plist is dead and the fleet doctor reported nothing about it"
    )
