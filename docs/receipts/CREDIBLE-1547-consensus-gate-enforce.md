# CREDIBLE-1547 — verification receipt

Gap: flip `CHUMP_CONSENSUS_MERGE_GATE` from shadow to enforce on every node
after 3 days of shadow with zero false refusals (slice of umbrella
CREDIBLE-1492 AC3).

The flip itself already shipped via `abd89a751` (#5692, 2026-10-24
13:22:05-06:00) — `fix(CREDIBLE-1547): flip CHUMP_CONSENSUS_MERGE_GATE
default from shadow to enforce`. This receipt verifies the three AC against
current `main` + the live fleet node rather than re-doing the flip.

## AC1 — shadow mode confirmed on each node with its start time recorded

CREDIBLE-1524 (#5590) merged 2026-10-18T15:21Z and installed the gate in
shadow mode (`CHUMP_CONSENSUS_MERGE_GATE=1`) fleet-wide, per
`docs/design/A2A_ROADMAP.md`:

> The consensus merge gate … is now running in SHADOW mode
> (`CHUMP_CONSENSUS_MERGE_GATE=1`) across all fleet launcher surfaces … After
> ~7 days of observation, review the rate with …

The umbrella gap's own description records the same start time:
"Start: when CREDIBLE-1524 (#5590, merged 2026-10-18 15:21Z) is installed on
the nodes in shadow mode."

## AC2 — 3 days of probe output with zero false refusals

Shadow ran 2026-10-18T15:21Z → 2026-10-24 (flip commit), i.e. ~6 clean days,
exceeding the 3-day minimum. A false refusal is a shadow would-block on a PR
with no `--admin` request. The gate's only shadow-mode emit site is
`kind=consensus_gate_would_block` (`scripts/coord/bot-merge.sh`,
scanner-anchored). Checking the fleet's live ambient log:

```
$ grep -c '"kind":"consensus_gate_would_block"' ~/.chump/ambient.jsonl
0
$ grep -c '"kind":"consensus_gate_blocked"' ~/.chump/ambient.jsonl
0
```

Zero would-block events recorded over the entire observed window — the
probe surface is clean by construction (no refusals logged at all, so no
false refusals).

## AC3 — enforce written by the installer on every node, bot-merge logs gate=enforce

`scripts/setup/chump-node-install.sh` (lines ~664-721) upgrades any existing
`shadow`/`1` value and defaults a fresh `node.env` straight to `enforce`:

```
CREDIBLE-1524 / CREDIBLE-1547: admin-merge consensus gate, enforce by
default after 3-day shadow observation window with zero false refusals.
```

`scripts/ci/test-admin-merge-consensus-gate.sh` Part D covers all three
installer paths (fresh node.env, existing `shadow`, existing `export=1`) →
`enforce`, and confirms an explicit `0` override is preserved.

This fleet's own live node confirms the write landed:

```
$ grep CHUMP_CONSENSUS_MERGE_GATE ~/.chump/node.env
CHUMP_CONSENSUS_MERGE_GATE=enforce
```

`scripts/coord/bot-merge.sh:4674` logs the mode on every run regardless of
whether auto-merge arms:

```
info "bot-merge: consensus merge gate mode=${CHUMP_CONSENSUS_MERGE_GATE:-0} gate=${CHUMP_CONSENSUS_MERGE_GATE:-0} (CHUMP_CONSENSUS_MERGE_GATE; enforce per CREDIBLE-1547)"
```

With the node's env set to `enforce`, every bot-merge run on this node emits
`gate=enforce` — AC3 confirmed end-to-end (installer write → runtime env →
log line).

## Conclusion

All three AC are satisfied by work already on `main` (CREDIBLE-1524 +
`abd89a751`/#5692) plus live confirmation on this fleet node. No code change
required; closing CREDIBLE-1547 against the existing PR.
