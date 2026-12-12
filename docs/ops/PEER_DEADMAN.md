# slim → hub off-node deadman (RESILIENT-1901)

## The hole this closes
On 2026-10-29 ~14:30Z the hub (closetjunky) went dark and nobody was paged.
slim's only liveness watch (`fleet-health-sentinel.sh`) runs `--local` — it
heals and reports this node's OWN units. It has no cross-node probe, so a
hub-wide wedge has no witness on slim.

## Architecture (direct network probe, slim → hub)
```
  slim                                                       hub (closetjunky)
  chump-peer-deadman.sh  --probe-->  tailscale ping / ssh / curl :7070/healthz
   every 5m (systemd timer)
   ANY of the three succeeding == reachable
```
- **Three independent probes, OR'd together.** A single blocked port (e.g.
  tailscale ACL drift) must not read as "hub dark" when ssh or the healthz
  endpoint still answers.
- **Hysteresis.** A per-target miss-count file accumulates consecutive
  all-three-fail cycles; only `CHUMP_PEER_DEADMAN_MISS_THRESHOLD` (default 2,
  i.e. ~10 minutes at the 5-minute cadence) crosses into `node_unreachable` +
  one page. `page_once` semantics — exactly one page per outage, re-armed on
  recovery.
- **Self-reachability guard (the constraint found 2026-10-30).** slim and the
  hub have been observed unable to reach each other over the tailnet even
  when both are healthy. The probe checks `tailscale status` on slim itself
  before grading the hub; if slim's OWN link is down, it emits
  `peer_deadman_self_unreachable` (observational only, never paged) instead
  of declaring the hub dark — so a slim-side network blip can never
  masquerade as a hub outage.
- **Page path — through the quiet gate.** Reuses
  `scripts/coord/lib/notify-operator.sh` with `CHUMP_NOTIFY_SEVERITY=halt`,
  which forces a page regardless of the escalation registry content — the
  same mechanism `scripts/ops/offnode-deadman-watch.sh` (RESILIENT-1247) uses
  for the gist-based CJ watch. That script watches CJ from an always-on
  off-node box over a GitHub-gist rendezvous (built for the case where CJ and
  its watcher are mutually network-isolated); this one is a direct probe FROM
  slim, for the case where slim itself is the always-on witness and CAN at
  least sometimes reach the hub's own ports.

## Files
- `scripts/ops/chump-peer-deadman.sh` — the probe + grade + page.
- `scripts/ops/systemd/chump-peer-deadman.{service,timer}` — slim, every 5m.
- `scripts/ci/test-peer-deadman.sh` — unreachable / flapping / recovery / self-unreachable-guard, via stubbed tailscale/ssh/curl.

## Install
On **slim**:
```
cp scripts/ops/systemd/chump-peer-deadman.{service,timer} ~/.config/systemd/user/
systemctl --user daemon-reload
systemctl --user enable --now chump-peer-deadman.timer
```
Override the hub's hostname (default `closetjunky`) or healthz port (default
`7070`) via `CHUMP_PEER_DEADMAN_TARGET` / `CHUMP_PEER_DEADMAN_HEALTHZ_PORT` in
`~/.chump/providers.env` if either changes.

## Revert
```
systemctl --user disable --now chump-peer-deadman.timer
rm ~/.config/systemd/user/chump-peer-deadman.{service,timer}
systemctl --user daemon-reload
```

## Twice-daily Chief report fallback (AC3)
`scripts/dispatch/digest-beat.sh` (RESILIENT-376) names the node that produced
each digest in its header. When run on a non-hub node, it checks the
peer-deadman miss-counter for the hub target before posting: if the hub looks
reachable it skips (the hub's own digest timer is expected to post), and if
the hub looks dark it posts anyway and says so — so Jeff still gets his
twice-daily digest even with the hub down, and knows which node produced it.

## Related / prior art
- `scripts/ops/offnode-deadman-watch.sh` + `scripts/ops/cj-deadman-push.sh`
  (RESILIENT-1247) — gist-push/pull deadman between CJ and cuphead, built for
  the mutually-network-isolated case.
- `scripts/ops/apex-watchdog.sh` (RESILIENT-1098) — generic cross-node peer
  HTTP health probe + remote self-heal, driven off `docs/fleet/nodes/*.json`
  (not yet populated with real slim/hub entries); emits the same
  `node_unreachable` / `node_reachable_again` event-kind family at a different
  grain (per-registry-peer, port 8080, with remote-heal escalation). This gap
  intentionally does NOT duplicate that machinery — it is a narrower,
  purpose-built probe for the one slim↔hub pair with the specific
  self-reachability guard the tailnet constraint requires.
