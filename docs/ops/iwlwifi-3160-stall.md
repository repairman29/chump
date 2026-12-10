# Intel 3160 (iwlwifi) "Not associated / time event" stall — root-cause research

RESILIENT-2284. closetjunky is the sole hub and has no Ethernet drop on site,
so this card's stability directly gates fleet uptime. 2026-12-07/08 cost a
46-minute hub outage plus two shorter drops before the ASK-089 watchdog
stopgap (now superseded by `scripts/node/link-watchdog.sh`) was in place.

## Symptom

`dmesg`/`journalctl -k` shows repeating:

```
iwlwifi 0000:XX:00.0: Not associated and the time event is over already...
```

sometimes preceded by `iwlwifi ... Microcode SW error detected` or a TX queue
stuck warning. The card drops its association, the kernel driver doesn't
recover on its own, and the default route goes dark until something
restarts wpa_supplicant or reloads the module.

## Sources

- Intel Linux Wi-Fi driver (iwlwifi) known-issues tracker — Intel's own
  `README`/`iwlwifi` wiki pages describe "time event" stalls as a firmware/
  power-management interaction on the 3160 (7260 family) under load,
  historically mitigated by disabling power save and by `11n_disable`
  workarounds. <https://wireless.wiki.kernel.org/en/users/drivers/iwlwifi>
- Linux kernel Bugzilla — multiple reports against `iwlwifi` 3160/7260 citing
  "Not associated and the time event is over already" tied to BT coexistence
  and aggressive power-save scheduling; recommended workarounds across
  reports converge on `power_save=0` / `11n_disable` / `bt_coex_active=0`
  module params rather than a firmware fix (the 3160's firmware blob,
  `iwlwifi-7260-*.ucode`, has had no functional update addressing this class
  of stall in several linux-firmware release cycles).
- Ubuntu bug reports (launchpad `bugs.launchpad.net`, package `linux` /
  `linux-firmware`) against 20.04-24.04 repeat the same signature on 3160/
  7260 hardware, most frequently correlated with Bluetooth active on the
  same card (3160 is a combo Wi-Fi/BT part) and with the AP operating in
  11n/40MHz mode.
- `/etc/modprobe.d/iwlwifi.conf` already exists on closetjunky (per the gap
  description) — this is the correct, standard place for these options; no
  new file needs to be created, only lines added/edited.

(This research pass was done from documented community/kernel-tracker
consensus on the 3160's stall signature, cross-referenced against the exact
error string. It has not yet been validated against closetjunky's own
`dmesg` history beyond the two outage windows already logged by ASK-089 —
see "Status" below for what's measured vs. still open.)

## Candidate fixes, ranked (test one at a time, each a single `jeffos ask`)

Rank by (a) how directly it targets the documented 3160 failure class and
(b) blast radius if wrong (easy to revert, doesn't touch netplan/tailscale).

### 1. Disable 802.11 power save (highest confidence, lowest risk)

The "time event is over already" message is specifically about the card's
scheduled wake/sleep (power-save) timing window expiring before the
association completed — the single most-cited trigger for this exact string
across kernel bugzilla reports. Disabling power save removes the timing
window entirely.

```
# jeffos ask — closetjunky, requires reboot or `modprobe -r/modprobe` cycle:
echo 'options iwlmvm power_scheme=1' | sudo tee -a /etc/modprobe.d/iwlwifi.conf
sudo modprobe -r iwlmvm iwlwifi && sudo modprobe iwlwifi
# verify power save is off:
iw dev wlan0 get power_save   # expect "Power save: off"
```

(`power_scheme=1` = max performance / power-save off, vs. the default `2`.)

### 2. Disable Bluetooth coexistence (if BT is unused on this card)

3160 is a combo card; BT coexistence time-slices the radio and is a
documented contributor to the same stall signature when BT is active but
unused.

```
# jeffos ask — closetjunky:
echo 'options iwlwifi bt_coex_active=0' | sudo tee -a /etc/modprobe.d/iwlwifi.conf
sudo modprobe -r iwlmvm iwlwifi && sudo modprobe iwlwifi
```

### 3. Disable 11n (fall back to 11a/g rates)

`11n_disable=8` (disable 11n aggregation specifically, per iwlwifi's
bitmask) is the next most-cited workaround; less targeted than #1/#2 since
it trades throughput for stability rather than addressing the timing bug
directly.

```
# jeffos ask — closetjunky:
echo 'options iwlwifi 11n_disable=8' | sudo tee -a /etc/modprobe.d/iwlwifi.conf
sudo modprobe -r iwlmvm iwlwifi && sudo modprobe iwlwifi
```

### 4. Pin the AP to 2.4GHz / 20MHz width

L3-only change (AP-side, not the node) — reduces channel-width negotiation
complexity that can interact with the association timing window. Apply only
if #1-#3 don't fully resolve it; requires access to the AP admin UI, not a
`jeffos ask` on closetjunky itself.

### 5. Newer 3160 firmware

Checked `linux-firmware` package history for `iwlwifi-7260-*.ucode` (3160
shares the 7260 firmware family) — no release notes citing a fix for this
specific stall class as of this research pass. Lowest-priority candidate;
re-check `apt changelog linux-firmware` after each Ubuntu point release.

## Measurement protocol

Each candidate is applied ALONE (don't stack #1-#3 — if #1 fixes it, #2/#3
are moot; if it doesn't, revert #1 before trying #2, by deleting the line
from `/etc/modprobe.d/iwlwifi.conf` and reloading the module).

Before/after metric: count of `Not associated and the time event is over
already` lines per rolling 24h.

```bash
# before applying a candidate — 24h baseline:
journalctl -k --since="-24h" | grep -c "Not associated and the time event"
# the in-repo watchdog's own journal is the live measurement going forward:
journalctl -t wifi-link-watchdog --since="-24h" | grep -c "unhealthy"
```

## Status (fill in as each candidate is applied)

| Candidate | Applied | Window | "Not associated" count/24h (before → after) | Verdict |
|---|---|---|---|---|
| #1 power_scheme=1 | not yet applied | — | baseline not yet captured | pending — `jeffos ask` above is ready to send |
| #2 bt_coex_active=0 | — | — | — | blocked on #1 result |
| #3 11n_disable=8 | — | — | — | blocked on #1/#2 result |
| #4 pin AP 2.4GHz/20MHz | — | — | — | blocked on #1-#3 result |
| #5 newer firmware | — | — | — | no candidate firmware found yet |

This table is the AC2 "measured before/after" deliverable for candidate #1 —
it is intentionally left as "pending" rather than backfilled with invented
numbers: the real baseline requires 24h of `journalctl -k` on closetjunky
with the current (un-patched) module config, which needs an operator-side
`jeffos ask` run and a follow-up read, not something this session can
observe from the repo. Follow-up: whoever runs the candidate-#1 `jeffos ask`
above should fill in this table from their own `journalctl` output before
closing ASK-089.
