# iwlwifi 3160 "Not associated / time event" stall (RESILIENT-2284, ASK-089)

**Status:** mitigation shipped (`scripts/node/link-watchdog.sh`); root-cause
research is **candidate-ranked but NOT yet measured** — AC2's before/after
numbers are pending the first candidate being applied via a `jeffos ask`.
Sources below were not re-fetched in this session; verify links before citing.

## Symptom (closetjunky, Intel Wireless 3160 `8086:08b3`, fw 17.bfb58538.0)
`iwlwifi ... Not associated and the time event is over already` at 2026-12-07
21:23Z, 12-08 01:24Z and 05:01Z; after the 01:08Z reboot the box sat 46 min
unassociated. Current settings: `iwlmvm power_scheme=2`, driver power_save N,
`iw power_save off`. No Ethernet on site; closetjunky is the sole hub.

## Sources to check (kernel / vendor)
- Kernel bugzilla: search `iwlwifi 3160 "time event is over already"` / "Not associated" (bugzilla.kernel.org, Product Drivers, Component Network-Wireless).
- Intel Linux wireless docs: https://wireless.docs.kernel.org/en/latest/en/users/drivers/iwlwifi.html (module parameters, firmware list: 3160 uses `iwlwifi-3160-17.ucode`, the last firmware ever shipped for this card — "a newer firmware" is almost certainly not available).
- linux-firmware git log for `iwlwifi-3160-*` (expect no newer file).
- Ubuntu Launchpad `linux` package reports for 3160 on current kernels (host runs 7.0.0-44).
- Prior art in-repo: run the `harvester` / `verify-existence` skills before any new tooling.

## Candidates, ranked (test ONE at a time; each is an L3 change Jeff applies)
Measure = `journalctl -k --since -24h | grep -ciE 'iwlwifi.*not assoc'` plus
`journalctl -t wifi-watchdog` recovery durations, ≥ 3 days per candidate.

| # | Candidate | Command (in `/etc/modprobe.d/iwlwifi.conf`, then reload/reboot) | Why |
|---|---|---|---|
| 1 | Disable BT coex | `options iwlwifi bt_coex_active=0` | 3160 shares radio with BT; coex time-event races are the usual source of this message. Cheapest, reversible. |
| 2 | Power scheme 1 (CAM) | `options iwlmvm power_scheme=1` | Removes firmware power gating; currently 2. |
| 3 | Disable 11n features | `options iwlwifi 11n_disable=8` (bit 8 = disable A-MSDU/ RX aggregation variant — confirm bit semantics in `modinfo iwlwifi`) | Aggregation/BA-session churn under load. |
| 4 | Pin AP to 2.4 GHz / 20 MHz | AP-side channel width change | Reduces retries/roam scans; costs throughput. |
| 5 | Disable power save in wpa/netplan | netplan `wifis:` + `iw dev wlp4s0 set power_save off` persisted | Already effectively off; low expected gain. |
| 6 | Newer firmware | none expected | 3160 firmware frozen at API 17. |
| — | Hardware fix | Ethernet cable or a USB/PCIe adapter with a supported chipset | Only true root fix; tracked as ASK-083 / parked ALT. |

## Measurement log (fill in)
| Window | Candidate | `Not associated` count / 24 h | Longest outage (s) |
|---|---|---|---|
| baseline (12-07..12-08, 48 h) | none | 3 events / 48 h | 2760 (46 min, pre-watchdog) |
| TBD | #1 bt_coex_active=0 | | |

The watchdog journal (`journalctl -t wifi-watchdog`) and
`link_watchdog_recovered{down_secs}` events in ambient.jsonl are the measurement.
ASK-089 closes when 7 days show recoveries ≤ 120 s or zero stalls.
