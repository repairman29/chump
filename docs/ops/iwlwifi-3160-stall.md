# Intel 3160 (iwlwifi) "Not associated / time event" stall — closetjunky (RESILIENT-2284 / ASK-089)

## Symptom
closetjunky (sole hub) on Intel Wireless 3160 `[8086:08b3]`, fw `17.bfb58538.0`, Ubuntu kernel 7.0:
`iwlwifi ... Not associated and the time event is over already...` at 2026-12-07 21:23Z,
2026-12-08 01:24Z, 05:01Z. After the 01:08Z reboot the station sat "Not associated" for 46 min until
wpa_supplicant re-associated (01:54:59Z). Current settings: iwlmvm `power_scheme=2`, power_save off.

## Mitigation (shipped)
`scripts/node/link-watchdog.sh` + `wifi-link-watchdog.{service,timer}` (installed by
`scripts/setup/install-link-watchdog.sh` from node-install, only when the default route is wireless).
Ladder: 60 s down → restart wpa (`netplan-wpa-<if>` + `networkctl reconfigure`, or
`nmcli device reconnect`); 120 s down → reload `iwlmvm`/`iwlwifi`, capped 3/hour. Events
`link_watchdog_recovered` (cockpit) / `link_watchdog_exhausted` (cockpit + page). Receipt:
`scripts/ci/test-resilient-2284-link-watchdog.sh` (with mutants).

## Measure
Baseline per 24 h: `journalctl -k --since -24h | grep -ciE 'iwlwifi.*not assoc'`.
Watchdog side: `journalctl -t link-watchdog --since -24h | grep -c recovered`.
Apply ONE candidate at a time, wait ≥24 h (≥72 h preferred), compare counts.

## Candidates, ranked (each is an L3 change Jeff applies — one `jeffos ask` per candidate)
> Sources below are from prior knowledge and NOT yet re-verified online in this change; the
> research agent must confirm each link/claim before the AC-2 measurement is accepted.

| # | Candidate | Command / file | Rationale |
|---|---|---|---|
| 1 | Disable BT coexistence | `/etc/modprobe.d/iwlwifi.conf`: `options iwlwifi bt_coex_active=0` ; reboot or reload | 3160 is a combo Wi-Fi/BT card; coex time-event contention is the commonest cause of "time event is over" |
| 2 | iwlmvm power scheme | `options iwlmvm power_scheme=1` (CAM, always-on) — currently 2 | removes firmware-driven doze as a trigger |
| 3 | Disable 802.11 power save in the supplicant/netplan | `iw dev wlp4s0 set power_save off` persisted via udev/networkd `[Network] ... ` or NM `wifi.powersave=2` | already reported off; verify it survives reassociation |
| 4 | `11n_disable=8` | `options iwlwifi 11n_disable=8` | disables TX aggregation; known workaround for firmware stalls under load; costs throughput |
| 5 | Pin AP to 2.4 GHz / 20 MHz or a fixed channel | AP side | removes band-steer / DFS reassoc races |
| 6 | Newer 3160 firmware | `linux-firmware` `iwlwifi-3160-17.ucode` is the final shipped version (3160 is EOL upstream) — check for a newer package only | low expected yield |
| 7 | Ethernet / move hub role off Wi-Fi (ASK-083) | cable | root-cause-free but definitive |

Sources to confirm: kernel bugzilla (bugzilla.kernel.org, search "iwlwifi 3160 time event"),
wireless.docs.kernel.org/en/latest/en/users/drivers/iwlwifi.html (module parameters),
Intel linux-firmware git log for `iwlwifi-3160-*`, Ubuntu Launchpad linux/iwlwifi reports.

## Status
- AC-2 measured before/after: **pending** — first candidate (#1) must be applied by Jeff via a
  `jeffos ask`; record dmesg counts here.
- AC-4 closetjunky cut-over + 7-day journal: **pending** operator install + first-mate closing ASK-089.
