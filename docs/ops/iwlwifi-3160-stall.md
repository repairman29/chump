# iwlwifi 3160 "Not associated" stall — research note (RESILIENT-2284)

closetjunky (sole hub, no Ethernet on site) rides an Intel Dual Band Wireless-AC
3160 (iwlwifi, iwlmvm firmware). 2026-12-07/08 it stalled hard enough to cost a
46-minute hub outage plus two shorter drops. `scripts/node/link-watchdog.sh`
(this gap) is the mitigation that gets the link back automatically; this note
is the research track — candidate root fixes to test one at a time on real
hardware, measured against the watchdog's own journal.

## The symptom

```
iwlwifi 0000:XX:00.0: Not associated and the time event is over already...
```

(older kernels print the near-identical `No beacon heard and the time event is
over already`.) The message comes from the mvm firmware's **session
protection** time-event state machine: the driver schedules a bounded "time
event" window to complete association/scan activity, and if the firmware
reports the window ending while the device still isn't associated, the driver
logs this and tears the connection down rather than leaving it in limbo.

## Sources

- [LKML: iwlwifi: mvm: check time event is over before disconnecting](https://lkml.iu.edu/hypermail/linux/kernel/1502.3/03269.html) —
  the original patch thread. Confirms the message means the mvm firmware
  ended the association time-event before the driver saw a successful
  association, and that this was already a known pattern on the 7260 (~30% of
  that chipset's disconnects) before the 3160 generation.
- [LKML: iwlwifi: mvm: fix error print when session protection ends](https://lkml.kernel.org/lkml/20210715182638.385136025@linuxfoundation.org/) —
  later kernel fix (backported to 5.10/5.12/5.13) that specifically
  distinguishes "not associated" from the generic "no beacon heard" case —
  i.e. this is a maintained, still-evolving code path, not dead driver code.
- [`time-event.c` source (Codebrowser)](https://codebrowser.dev/linux/linux/drivers/net/wireless/intel/iwlwifi/mvm/time-event.c.html) —
  the actual state machine; useful if a future candidate needs a kernel
  version bump rather than a modprobe option.
- [Ubuntu Launchpad #1385782 "Intel wireless 3160 ac unstable/disconnection"](https://bugs.launchpad.net/bugs/1385782) —
  3160-specific: works after boot, drops after a few minutes, AP becomes
  invisible. Same shape as closetjunky's stall.
- [Ubuntu Launchpad #1450796 "15.04 Regression, Intel 3160 wireless does not connect"](https://bugs.launchpad.net/ubuntu/+source/linux/+bug/1450796) —
  firmware/driver version regression class; relevant to the "newer firmware"
  candidate below.
- [Ubuntu Launchpad #1785671 "linux-firmware 1.173.1 causes Intel Wireless 3160 ... periodically switch on and off"](https://bugs.launchpad.net/ubuntu/+source/linux-firmware/+bug/1785671) —
  a specific linux-firmware *regression* for the 3160: pin or bump firmware
  deliberately, don't just "take latest" blindly.
- [Arch Wiki / community modprobe.d recipes for iwlwifi (bt_coex_active, 11n_disable, power_save)](https://bbs.archlinux.org/viewtopic.php?id=249869) —
  the standard community mitigation set; `11n_disable=8` is documented as
  "disable 11n aggregation flags selectively" (the name is misleading — flag 8
  specifically targets Tx AMPDU aggregation, not all of 11n).
- [`til.vilkeliskis.com` — disable Wi-Fi power management](https://til.vilkeliskis.com/linux/disable-wifi-power-management) —
  concrete `iwconfig`/`iw` commands for disabling 802.11 power-save at the
  interface level, as an alternative to a modprobe-wide option.

## Candidate root fixes, ranked

`/etc/modprobe.d/iwlwifi.conf` already exists on closetjunky. Apply **one
candidate at a time**, reboot (module options require a module reload, not
just a service restart), and let `link-watchdog.sh`'s journal be the
before/after measurement — specifically the dmesg "Not associated and the
time event is over already" count over a 24h window.

1. **`bt_coex_active=0`** (highest-ranked). The 3160 is commonly paired with
   an Intel Bluetooth module sharing the same antenna; BT coexistence
   negotiation is a well-documented trigger for exactly this stall shape on
   single-antenna Intel cards. Lowest risk (no throughput cost if BT isn't in
   active use on the hub), most-cited fix in the community corpus above.
   ```
   # jeffos ask (apply, reboot, measure 24h):
   echo 'options iwlwifi bt_coex_active=0' | sudo tee -a /etc/modprobe.d/iwlwifi.conf
   sudo reboot
   ```
2. **Disable 802.11 power save on the wifi connection** (netplan/wpa side,
   not a modprobe option — doesn't require a reboot). Power-save mode makes
   the radio sleep between beacon intervals; a missed wake-up is a direct
   path to the firmware's time-event window expiring. Lower blast radius than
   a modprobe change (reversible without reboot) — candidate to try *before*
   bt_coex_active if a non-reboot test is preferred.
   ```
   # jeffos ask:
   sudo iw dev wlan0 set power_save off
   # persist via netplan: wifis.<iface>.set-name + a wpa 802-11-wireless.powersave=2 override,
   # or networkd's [Network] WakeOnLan=off + a wpa_supplicant.conf ap_scan tweak —
   # exact persistence mechanism depends on which stack wins organ_default_route_is_wireless
   # on closetjunky (networkd vs NetworkManager); confirm with `nmcli -f GENERAL.STATE,WIFI-PROPERTIES.POWERSAVE device show wlan0`
   # or `networkctl status wlan0` before picking the persistence path.
   ```
3. **`power_scheme=1` in `/etc/modprobe.d/iwlmvm.conf`** (max-performance
   power scheme, trades battery for stability — irrelevant trade-off on a
   mains-powered hub). Direct modprobe-option version of (2); use this
   instead of (2) if the netplan-level power-save toggle proves to not
   persist across netplan-wpa restarts (the watchdog's own wpa-restart rung
   would otherwise silently re-enable power-save on every escalation).
   ```
   echo 'options iwlmvm power_scheme=1' | sudo tee /etc/modprobe.d/iwlmvm.conf
   sudo reboot
   ```
4. **`11n_disable=8`** (disable Tx AMPDU aggregation only — NOT all of 802.11n
   despite the option's name). Addresses a narrower class of aggregation-
   timing interactions with the time-event window; try only if (1)-(3) don't
   fully resolve it, since it costs real throughput on an otherwise-healthy
   link.
   ```
   echo 'options iwlwifi 11n_disable=8' | sudo tee -a /etc/modprobe.d/iwlwifi.conf
   sudo reboot
   ```
5. **Newer linux-firmware** — only after confirming via `dmesg | grep
   iwlwifi` + `dpkg -l linux-firmware` that closetjunky isn't already on a
   *regressed* firmware version per Launchpad #1785671 above (that bug is a
   firmware-caused on/off flap, the inverse problem — upgrading blindly could
   trade one stall class for another). Check current firmware version and
   the latest Ubuntu 26.04 `linux-firmware` changelog for 3160-specific fixes
   before treating this as a candidate; if no regression and no fix is
   listed, skip this rung.
6. **Pin the AP to 2.4 GHz / 20 MHz width** — AP-side change (not on
   closetjunky), listed last because it's the least likely to be the root
   cause (the stall is a *driver/firmware association* failure, not a
   signal-quality symptom) but cheap to rule in/out if (1)-(4) don't move the
   count and the AP is reachable to reconfigure.

## Measurement protocol

For the first candidate applied (bt_coex_active=0, pending a jeffos ask):

```bash
# Before:
journalctl -t wifi-watchdog --since "-24h" | grep -c "restarting\|reloading"
dmesg -T | grep -c "Not associated and the time event is over already"

# Apply candidate, reboot, wait 24h, then:
journalctl -t link-watchdog --since "-24h" | grep -c "restarting\|reloading"
dmesg -T | grep -c "Not associated and the time event is over already"
```

**Before/after table** (fill in once the first candidate has a real 24h
window on closetjunky — this is the measured evidence AC2 requires):

| Candidate | Applied | dmesg "Not associated" / 24h BEFORE | dmesg "Not associated" / 24h AFTER | Verdict |
|---|---|---|---|---|
| `bt_coex_active=0` | _pending jeffos ask_ | _TBD_ | _TBD_ | _TBD_ |

Until that window closes, `scripts/node/link-watchdog.sh` is the bound on
blast radius: whatever the root cause, a stall now self-resolves in well
under the 46-minute outage that triggered this gap (worst case: 2 fail-ticks
to wpa-restart = 60s, 4 fail-ticks to driver-reload = 120s, matching ASK-089's
closure target of "recoveries <= 120s or zero stalls").
