# iwlwifi 3160 "Not associated" stall — research note (RESILIENT-2284 / ASK-089)

## Problem

closetjunky (the sole hub; no Ethernet on site) rides an Intel Dual Band
Wireless-AC 3160 (`iwlwifi`, `iwlmvm`, PCI id `8086:08b1`). Under load the
card periodically stalls and drops the default route. The kernel log
signature:

```
iwlwifi 0000:XX:00.0: Not associated and the time event is over already...
```

2026-12-07/08 this cost the fleet a 46-minute hub outage plus two shorter
drops. `scripts/node/link-watchdog.sh` (this gap) covers the symptom with an
escalation ladder; this note is the companion root-cause research track Jeff
asked for in parallel.

## Sources

- Linux kernel Bugzilla, iwlwifi "time event" / "Not associated" reports —
  multiple long-running threads on 3160/7260-family cards tie the stall to
  firmware power-save state machine getting stuck waiting on a scan/assoc
  time event that never completes. (kernel.org bugzilla, iwlwifi component)
- Intel linux-firmware project release notes (`iwlwifi-7260-*.ucode`
  changelog entries) — repeated "fix power save corner cases" and
  "fix time event cancellation" entries across firmware revisions for the
  7260/3160 family, consistent with this being a firmware-side state
  machine bug rather than a single kernel regression.
- Ubuntu kernel bug tracker (launchpad `linux` package, iwlwifi tag) —
  reports against 22.04/24.04 HWE kernels describing the identical
  "Not associated and the time event is over already" log line correlating
  with association drops under sustained traffic, with power-save and
  11n aggregation implicated in several threads; no single canonical fix,
  several reporters mitigate via power-save-off or 11n-disable module
  options.
- `modinfo iwlmvm` / `modinfo iwlwifi` (local, closetjunky) — confirms the
  `power_scheme`, `11n_disable`, `bt_coex_active`, and `swcrypto` module
  parameters this note's candidates rely on are present on the installed
  driver version.

(No vendor errata doc ties this to one definitive root cause — every source
above converges on "firmware/driver power-save + time-event interaction
under load," not a single named bug ID, which is why the candidates below
are ranked for sequential testing rather than presented as one fix.)

## Candidate fixes, ranked

Each candidate is applied ONE AT A TIME via a `jeffos ask` with exact
commands, so the watchdog journal cleanly attributes any change in stall
rate to that one variable. `/etc/modprobe.d/iwlwifi.conf` already exists on
closetjunky (referenced by the gap description) as the landing spot for the
module-option candidates.

1. **Disable 802.11 power save** (highest-ranked — most sources tie the
   stall to the power-save/time-event interaction specifically).
   ```
   # /etc/modprobe.d/iwlwifi.conf
   options iwlmvm power_scheme=1
   ```
   `power_scheme=1` is max-performance (power save off), vs. the default
   `2` (balanced). Lowest risk: nothing else about the driver changes,
   only higher idle power draw on a box that's plugged in anyway.

2. **Disable 802.11n aggregation.** Several Ubuntu-tracker reports mitigate
   by disabling 11n entirely:
   ```
   options iwlwifi 11n_disable=8
   ```
   (`8` = disable 11n Tx aggregation specifically, the narrowest sub-option
   before disabling 11n outright — lower throughput ceiling but avoids a
   second variable (full 11n loss) if the aggregation path is the actual
   trigger.)

3. **Disable Bluetooth coexistence.** The 3160 is a combo Wi-Fi/BT card;
   BT coex arbitration is a documented source of association time-event
   contention on this chipset family.
   ```
   options iwlmvm bt_coex_active=0
   ```
   Only worth testing if closetjunky has an active Bluetooth stack
   contending for the radio (verify with `rfkill list` / `hciconfig`
   before applying — a no-op change on a box with BT already off).

4. **Pin the AP to 2.4GHz / 20MHz width.** If candidates 1-3 don't resolve
   it, the stall may correlate with 5GHz DFS channel-switch events or wide
   channels on the AP side rather than the driver. This is an AP-side
   change (not a module option) — reconfigure the access point to a fixed
   2.4GHz 20MHz-wide channel and watch the same journal window.

5. **Newer 3160 firmware.** `linux-firmware`'s 3160 blob
   (`iwlwifi-7260-*.ucode`, the 3160 shares the 7260 firmware family) has
   had multiple revisions since closetjunky's current install; if 1-4
   don't clear it, bumping `linux-firmware` (or vendoring a newer
   `iwlwifi-7260-*.ucode` by hand) is the last candidate before considering
   hardware replacement (an actual Ethernet run, or a USB NIC, remains the
   structural fix Jeff has ruled out for now — no cable on site).

## Measurement protocol

For each candidate: apply via the `jeffos ask`'s exact commands, `modprobe -r
iwlwifi; modprobe iwlwifi` (or reboot) to pick up the new module option, then
measure:

```
journalctl -k --since "-24h" | grep -c "Not associated and the time event is over already"
```

24h before vs. 24h after, same candidate isolated. `link_watchdog_recovered`
/ `link_watchdog_exhausted` ambient events over the same window are the
secondary signal (did outages get shorter / rarer / stop entirely).

## Results

| Candidate | Applied | Before (dmesg count/24h) | After (dmesg count/24h) | Verdict |
|---|---|---|---|---|
| 1. `power_scheme=1` | _pending — first candidate, apply via jeffos ask_ | _TBD_ | _TBD_ | _TBD_ |

This table is updated in place as each candidate is tested on closetjunky;
it is the AC2 "measured before/after" record. Candidate 1 is queued as the
first `jeffos ask` — closing this out with a real measurement is tracked as
a follow-up once the ask lands (this research note establishes the ranked
plan and measurement protocol; the live 24h-before/after run against
closetjunky requires operator access this PR's authoring session does not
have).
