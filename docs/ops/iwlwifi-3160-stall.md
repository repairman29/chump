# iwlwifi 3160 "Not associated / time event" stall (RESILIENT-2284 / ASK-089)

Status: **research pending measurement** — mitigation (link-watchdog organ) is in-repo; candidate fixes below
are L3 changes Jeff applies via `jeffos ask`. This note is the ledger; AC2's measured before/after is filled in
once the first candidate has run 24h+.

## Symptom
closetjunky (sole hub), Intel Wireless 3160 `[8086:08b3]`, fw `17.bfb58538.0`, iwlmvm `power_scheme=2`:
`Not associated and the time event is over already...` at 2026-12-07 21:23Z, 12-08 01:24Z and 05:01Z; one
reboot sat 46 min unassociated until wpa_supplicant re-associated.

## Mitigation (in repo)
`scripts/node/link-watchdog.sh` — 60 s down → restart wpa + reconfigure; 120 s → reload iwlmvm/iwlwifi
(capped 3/h); cap exhausted → `link_watchdog_exhausted` pages. Measurement source: `journalctl -t link-watchdog`.

## Sources to consult (not yet verified by this change — verify links before citing)
- Linux kernel bugzilla, product Drivers/network-wireless, search "iwlwifi 3160 time event"
- Intel linux-firmware release notes for `iwlwifi-3160-17.ucode`
- Ubuntu Launchpad `linux` iwlwifi 3160 reports; ArchWiki "Network configuration/Wireless#iwlwifi"

## Candidates, ranked (test one at a time)
1. `options iwlmvm power_scheme=1` in `/etc/modprobe.d/iwlwifi.conf` (CAM / no power saving in the firmware) — cheapest, targets time-event scheduling.
2. `options iwlwifi bt_coex_active=0` — 3160 is a combo BT card; coex time events are a known conflict.
3. `options iwlwifi 11n_disable=8` — disables RX aggregation (A-MSDU), reduces load-triggered stalls.
4. Disable 802.11 power save in wpa/netplan (`wifi power_save off` / `iw dev wlp4s0 set power_save off`).
5. Pin the AP to 2.4 GHz / 20 MHz (reduces BT coex + airtime contention).
6. Newer 3160 firmware if one exists upstream (3160 is capped at ucode 17 — likely none).

## Measurement protocol
Per candidate: `journalctl -k --since -24h | grep -ci 'iwlwifi.*not assoc'` before and after 24 h+,
plus `journalctl -t link-watchdog | grep -c recovered`. Apply one candidate at a time via `jeffos ask` with exact commands.

## Measured results
| candidate | before (24h) | after (24h) | date |
|---|---|---|---|
| (none applied yet) | | | |
