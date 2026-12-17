# uconsole-config

OS bring-up for the uConsole on Radxa CM5 / CM5 Lite: services, helper scripts,
udev rules, and X11 configuration.

The kernel makes the hardware work. This package makes the *system* work — it is
what turns a booting kernel into a usable handheld. Harvested from a running,
working device.

One recipe builds two packages. They hold the same scripts and configuration and
differ only in how services are defined and enabled:

| Package | For | Services |
|---|---|---|
| `uconsole-config` | **Armtix** (dinit) — the reference device | `/etc/dinit.d/*`, boot-enabled through `boot.d` |
| `uconsole-config-systemd` | **Arch Linux ARM** (systemd) | `uconsole-*.service` units in `/usr/lib/systemd/system` |

They conflict with each other. Install the one that matches your init system.

> **The systemd package is new and has not run on hardware yet** (2026-12-06). The units
> map one-to-one onto the dinit services, which have been in daily use since 2026-09,
> but nobody has booted Arch Linux ARM on a uConsole with them. Reports welcome.

## Building and installing

This directory is a pacman package. Nothing is compiled, but `bin/xssidle` is a
prebuilt aarch64 binary, so it is `arch=('aarch64')`. It still packages fine on
an x86 host:

```sh
makepkg --config <(sed 's/^CARCH=.*/CARCH="aarch64"/' /etc/makepkg.conf)

# on the uConsole, ONE of:
sudo pacman -U uconsole-config-2*.pkg.tar.*            # Armtix (dinit)
sudo pacman -U uconsole-config-systemd-*.pkg.tar.*     # Arch Linux ARM (systemd)
```

Where things land: programs in `/usr/bin`, sudoers rules and `/etc/default`
settings in `/etc` (listed in `backup=`, so local edits survive upgrades),
modprobe, udev, NetworkManager, polkit and X11 snippets in their `/usr/lib` or
`/usr/share` package locations. dinit services go in `/etc/dinit.d` (also in
`backup=`); systemd units in `/usr/lib/systemd/system`, so override them with
`systemctl edit`.

A first install enables the services the reference device runs, skipping any
whose program is not installed: dinit through `boot.d` links
(`uconsole-config.install`), systemd by applying `80-uconsole.preset`
(`uconsole-config-systemd.install`). Upgrades never change what is enabled.
Removal deletes the dinit boot links along with the service files, because a
dangling `boot.d` link stops dinit loading its boot service; the systemd
package disables its units before they go.

**Set your WiFi country** in `/etc/default/uconsole-wifi` (`COUNTRY=US` by
default). It decides which channels and transmit powers are legal, and 5 GHz
does not work without it.

**Moving a hand-installed box onto the package:** the old copies in
`/usr/local/bin` and `/etc` must go, and every caller that runs a helper
through `sudo` by full path must move to `/usr/bin` — sudo matches NOPASSWD
rules by path, so an old path just asks for a password.

## Services

A dinit service is enabled by a symlink in `/etc/dinit.d/boot.d/`. Thirteen of these
are boot-enabled on the reference device, and the package's first install enables
the same thirteen. `gpu-accel` is also enabled there, but its guard ships with
`uconsole-gpu-accel`. The rest are on-demand.

| Service | Purpose |
|---|---|
| `watchdog-pet` | Pets the RK3588 hardware watchdog. A hang auto-resets the SoC in ~45 s instead of needing a battery pull |
| `uconsole-power` | Applies the CPU power profile at boot and follows power-profile changes (`uconsole-power-follow`) |
| `bluetooth-mt7961` | Loads `btmtk`/`btusb` **after** boot settles (see below) |
| `bluetoothd` | BlueZ, depends on the above |
| `gpu-accel` | Runs the `uconsole-gpu-accel` guard — restores the GPU on a CM5 Lite |
| `bigcores` | Runs `bigcores-guard` — starts the second A76 pair on a CM5 Lite if the OTP and a self-test pass it. Needs `maxcpus=6` and kernel patch 0010 |
| `kbd-backlight-follow` | Mirrors display power onto the keyboard backlight over raw HID |
| `keyd` | Key remapping — provides the Moonlight chords (hold A + letter) |
| `eth-restore` | Restores the wired-ethernet on/off state across reboots |
| `zram-swap` | zstd zram swap, half of RAM. Does nothing when omarchy-artix is installed: its `omarchy-zram` service owns zram there |
| `network-online` | `nm-online -q -t 45` barrier for services needing the network |
| `clock-step` | Steps the clock at boot — **this board has no RTC** |
| `panel-autorecover` | Recovers the CWU50 DSI panel if it wedges on a cold power-on |
| `root-ro` | Placeholder (`/bin/true`) |
| `wifi-regdom` | Sets the regulatory domain (`COUNTRY` in `/etc/default/uconsole-wifi`, US by default) before NetworkManager starts |
| `wifi-blackbox` | Passive WiFi recorder → `/var/log/wifi-blackbox.log` |
| `wifi-watchdog` | Resets the MT7961 when it goes mute (see below) |
| `uc-repeater-restore` | Puts the repeater back to its saved on/off state at boot (see below). Enabled only if `hostapd` and `dnsmasq` are installed |
| `NetworkManager` | **Replaces** `networkmanager-dinit`'s file to add a log file — see below |

#### The same services under systemd

Logs go to the journal (`journalctl -u <unit>`) instead of `/var/log/dinit/`.

| dinit service | systemd unit | Enabled at install |
|---|---|---|
| `uconsole-power` | `uconsole-power.service` | yes |
| `bluetooth-mt7961` | `uconsole-bt-mt7961.service`, plus a `bluetooth.service` drop-in ordering bluez after it | yes |
| `bluetoothd` | bluez's own `bluetooth.service` | yes |
| `bigcores` | `uconsole-bigcores.service` | yes |
| `kbd-backlight-follow` | `uconsole-kbd-backlight.service` | yes |
| `keyd` | keyd's own `keyd.service` | yes, if keyd is installed |
| `eth-restore` | `uconsole-eth-restore.service` | yes |
| `zram-swap` | `uconsole-zram.service` (disable it if you use zram-generator) | yes |
| `wifi-regdom` | `uconsole-wifi-regdom.service` | yes |
| `wifi-blackbox` | `uconsole-wifi-blackbox.service` | yes |
| `wifi-watchdog` | `uconsole-wifi-watchdog.service` | yes |
| `uc-repeater-restore` | `uconsole-repeater-restore.service` (skipped without hostapd and dnsmasq) | yes |
| `panel-autorecover` | `uconsole-panel-autorecover.service` | no, on demand |
| `NetworkManager` | NetworkManager's own unit; the journal already keeps its log | yes |
| `gpu-accel` | `gpu-accel.service`, shipped with `uconsole-gpu-accel` | see that README |
| `network-online` | `NetworkManager-wait-online.service` | — |
| `clock-step` | `systemd-timesyncd` | — |
| `watchdog-pet` | `RuntimeWatchdogSec=` in `system.conf` (retired on dinit too) | — |
| `root-ro` | not needed | — |

### Two services encode hard-won failure modes

**`bluetooth-mt7961` is deliberately deferred, and the modprobe blacklist in
`modprobe/blacklist-mt7961-bt.conf` is deliberately kept.** The MT7961 is a
combo WiFi+BT part. When the BT firmware fails to load, `btmtk` triggers a USB
reset that takes **WiFi down with it**. Loading BT late, with the blacklist still
in place, means a BT failure can never cost you the network or make the box
unbootable. Undo with `dinitctl disable bluetooth-mt7961`.

**`clock-step` retries a one-shot `ntpd -gq` up to ten times** rather than running
`ntpd -g` as a daemon. There is no RTC, so the system boots to 1970 — and `ntpd -g`
can SIGSEGV if it starts before DNS is up. A wrong clock breaks pacman's TLS, so
this failing means no package management.

## Scripts

| Script | Purpose |
|---|---|
| `set-backlight` | Sets panel brightness. Invoked via NOPASSWD sudo |
| `backlight-idle.sh` | Backlight-off idle saver. **Touches brightness only, never DPMS** |
| `panel-autorecover` | Detects and recovers a wedged DSI panel |
| `uconsole-power-profile.sh` | CPU caps from the selected power profile (Power saver caps all cores at 1.4 GHz on any supply) plus AC/battery switching |
| `uconsole-power-follow` | Re-runs the profile script when power-profiles-daemon’s profile changes |
| `uconsole-cpu-tune.sh` | teo idle governor, uclamp-capped background cgroup |
| `uconsole-powermeter.sh` | Measures real power draw per tuning lever |
| `bgclamp` | Moves a PID into the uclamp-capped background cgroup |
| `uconsole-zram` | zram swap start/stop |
| `watchdog-pet` | Watchdog keepalive loop |
| `bt-load` | Deferred `btmtk`/`btusb` modprobe |
| `clock-step.sh` | Retrying NTP clock step |
| `eth-toggle` | Powers the wired NIC fully off/on by unbinding the GMAC driver (≈200 mW) |
| `kbd-backlight-follow` | Host half of the raw-HID backlight protocol |
| `hardpoweroff` / `hardreboot` | Forced power-off / reset paths |
| `xssidle` | X screensaver idle-time query |
| `wifi-regdom` | `iw reg reload` then `iw reg set US`, once a wiphy exists |
| `wifi-reset` | Re-initialises the MT7961 without a reboot. Invoked via NOPASSWD sudo |
| `wifi-watchdog.sh` | Detects a mute radio and calls `wifi-reset` |
| `wifi-powercycle` | Cuts and restores VBUS to the dongle (hub 1-1.4) for a wedge `wifi-reset` can't clear. First step of `wifi-reset`; proven 2026-10-04 |
| `wifi-blackbox.sh` | Logs NM state, `iw` events and the autoconnect trap state |
| `uc-repeater` | Single-radio WiFi repeater (`up`/`down`/`toggle`/`status`). Invoked via NOPASSWD sudo |

> **`backlight-idle.sh` must never be "improved" into using DPMS.** The CWU50 panel
> wedges if the DSI link is slept and woken. Turning the backlight off looks the
> same to the user and is safe; blanking the panel is not.

`kbd-backlight-follow` is the host counterpart to the firmware raw-HID handler.
Both halves are required — the firmware alone does nothing, because nothing sends
it the display-state report. The firmware side lives in a QMK tree, not here.

## WiFi (MT7961 over USB)

The WiFi is a MediaTek MT7961 USB dongle (`0e8d:7961`, driver `mt7921u`) on the
internal hub. The CM5 has no WiFi of its own. The dongle has failed in three
different ways, and each piece here exists because of one of them.

**No regulatory database → 5 GHz roaming dropped the SSID.** Without
`wireless-regdb` cfg80211 sits at country `00`, which marks every 5 GHz channel
no-initiate. Each roam onto a 5 GHz BSS failed, and wpa_supplicant's per-BSSID
ignore timer escalated until every BSS was ignored at once. Install
`wireless-regdb`; `modprobe/cfg80211-regdom.conf` and the `wifi-regdom` service
then pin the domain. **`iw reg reload` must come before `iw reg set`**: cfg80211
caches a failed boot-time database load, and after that a plain `set` is silently
ignored. The country is hard-coded to `US` in both files.

**The chip can wedge with NetworkManager still trying.** Seen 2026-09-20: mac80211
dropped the AP for inactivity, then for 15 minutes NetworkManager ran about ten
activations while the radio produced no scan, authenticate or associate event at
all. The dongle stayed enumerated and dmesg showed no driver error. The WiFi
on/off switch cannot fix this: `nmcli radio wifi off/on` only takes the
interface down and up, and never resets the chip or reloads its firmware.
Only a reboot did.

- `wifi-reset` power-cycles the dongle first via `wifi-powercycle` (bounces
  Bluetooth too). Only if the power can't be cut does it fall back to rebinding
  the `mt7921u` interface. On a wedged chip that unbind hangs in the kernel
  (2026-09-30, 2026-10-16), and a hung unbind keeps the USB device locked, so a
  power cut afterwards can't bring it back either. Exit 3 = reboot needed.
  `wifi-reset --check` shows the device without touching anything.
- `wifi-watchdog` runs it automatically when **all** of these hold: not connected,
  WiFi enabled, not rfkilled, device autoconnect on, repeater down, no radio event
  for 180 s (30 s right after WiFi is switched on), **and** a scan it triggers
  itself gets no answer within 20 s. That last probe is what separates a wedged
  chip from a healthy one that is simply out of range. It also treats the chip as
  stuck when the probe answers but NM keeps trying and not one auth/assoc frame
  goes out for 180 s, whatever the signal: wpa_supplicant restart first, chip
  reset if auth stays silent (2026-10-16). At most 3 resets an hour, then a
  notification to reboot.
- The omarchy-artix network panel shows a reset button when `wifi-reset` is
  installed (omarchy-artix patch 0024).

**Nothing recorded why.** No journal, no syslog. `wifi-blackbox` is a strictly
passive recorder — `nmcli monitor` and `iw event` are netlink listeners, and its
sampler uses `--rescan no` — so it never asks the radio to do anything. Every
line carries monotonic uptime next to the wall clock, because this board boots
to 1970. It also size-caps NetworkManager's log, since there is no logrotate.

⚠ **`dinit.d/NetworkManager` replaces a file owned by `networkmanager-dinit`.**
The package runs `NetworkManager -n` with no log file. NetworkManager's
logging backend is syslog, so with no syslog daemon every message was
discarded. This version adds `logfile =`, and `--debug`, which is what actually
sends messages to stderr. That file used to belong to `networkmanager-dinit`,
whose upgrades silently put the original back. So this package
`provides`/`conflicts`/`replaces` `networkmanager-dinit` and owns the file itself,
in `backup=`. `networkmanager-dinit` contains nothing else.
`networkmanager/98-logging.conf` narrows the log domains so the file stays readable.

### The repeater (`uc-repeater`)

`uc-repeater up` adds an AP interface next to `wlan0` on the same MT7961 and
NATs its clients (`hostapd` + `dnsmasq` + `nftables`, all optdepends). The
mt7921 allows STA + AP on **one channel only**, and it cannot run an AP on a
DFS channel, so while the repeater is up the uplink is pinned to one channel
through a second, temporary profile, `<normal>-pinned`. The normal profile
(`CON_NORMAL`) defaults to the WiFi profile `wlan0` is on, and the AP's MAC to
`wlan0`'s with the locally-administered bit set. The AP's SSID, PSK and pin, and
any of those names, go in `/etc/uc-repeater.conf` (root, 0600, not shipped).

- **The channel is chosen at `up` (`PIN_CHAN=auto`, the default).** `up` scans
  and pins to the strongest BSS of the normal profile's SSID on a channel the
  AP can share (1-11, 36-48, 149-165), so the AP may well end up on 5 GHz. If
  nothing usable is in range it falls back to `PIN_FALLBACK` (ch 11). A number
  in `PIN_CHAN` still forces that channel. It used to be a fixed ch 11, which
  on a multi-AP network meant a -79 dBm AP while the same SSID was at 99% on
  ch 40 a room away (2026-09-30). `PIN_BAND` is no longer read; the band follows
  the channel. `up` refuses to start while
the PSK is still the built-in placeholder. Everything, including hostapd and
dnsmasq output, is logged to `/var/log/uc-repeater.log`.

- **The pinned profile exists only while the repeater is up.** `up` clones it
  from the normal profile as an in-memory (`--temporary`) connection, and
  `down` and the boot-time `restore` delete it. It used to be a permanent saved
  profile. Because it has the same SSID, the omarchy network panel showed the
  two as one entry and clicking it activated the *pinned* one: a 2.4 GHz AP at
  -79 dBm instead of the 5 GHz one a foot away (2026-09-29). Its
  `autoconnect=no` did not help, because clicking it is a manual activation.
- `down` confirms the normal uplink has actually reconnected. If it has not,
  `down` exits 4, logs `THE UPLINK IS STILL DOWN` and shows a desktop
  notification.
- `arm_client` clears the device-level autoconnect block that
  `nmcli dev disconnect` leaves behind. Neither the WiFi switch nor an rfkill
  toggle clears it.
- `toggle` ignores a request that arrives within `TOGGLE_DEBOUNCE` (5 s) of the
  last toggle finishing, and exits 3, the same as when it is busy. Bring-up
  scans first and shows nothing for ~5 s, so a second press on a button that
  seemed dead used to land just as it finished and turn it straight back off.
  Explicit `up`/`down` are not debounced.
- A `flock` stops a second button press from starting a competing bring-up.
  `hostapd` is started with that fd closed, or it would hold the lock for as
  long as the repeater runs.
- `up --deadman SECS` turns the repeater back off after SECS unless
  `uc-repeater confirm` runs first.

⚠ `wifi-blackbox.sh` and `wifi-watchdog.sh` clear their trap before `kill 0`. The
old `trap 'kill 0' EXIT INT TERM` makes bash 5.3 re-enter its own handler, and
it segfaulted on every stop on this board.

## Tailscale subnet routes

The home LAN is reachable over Tailscale through a subnet router, which only
works away from home if `tailscale set --accept-routes` is on. **On Linux that
setting must be off while you are on the LAN itself.** Otherwise the LAN's
routes point into the tunnel: outbound connections still work (through the
subnet router, SNATed), so it looks fine, but nothing on the LAN can reach
the uConsole — pings and ssh to it die, because its replies leave through
`tailscale0`. Seen 2026-09-29.

`networkmanager/dispatcher.d/90-tailscale-accept-routes` switches it on every
NetworkManager up/down/DHCP/connectivity event: **off** while any interface's
default gateway is `LAN_GW` answering with `LAN_GW_MAC`, **on** everywhere
else. Matching the gateway's MAC means every SSID and wired port on the LAN
counts as home without listing them, and a foreign network that reuses
`192.168.50.x` does not. Both values live in `/etc/default/tailscale-accept-routes`;
without that file, or without `tailscale`, the script does nothing. At boot it
retries for about a minute while `tailscaled` starts.

- `90-tailscale-accept-routes --check` (as root) prints the decision, changes nothing.
- Each switch is logged to `/var/log/tailscale-accept-routes.log`.
- `nm-dispatcher` is D-Bus activated, so this works without systemd.

## Configuration files

| File | Purpose |
|---|---|
| `udev/99-uconsole-power.rules` | AC/battery switching on power-supply events |
| `modprobe/blacklist-mt7961-bt.conf` | Keeps BT out of early boot — see above |
| `modprobe/cfg80211-regdom.conf` | `ieee80211_regdom=US`, the module's boot default; copy to `/etc/modprobe.d/` to change it |
| `networkmanager/98-logging.conf` | → `/usr/lib/NetworkManager/conf.d/`; narrows log domains |
| `networkmanager/dispatcher.d/90-tailscale-accept-routes` | → `/usr/lib/NetworkManager/dispatcher.d/`; Tailscale accept-routes on/off by network — see above |
| `default/tailscale-accept-routes` | → `/etc/default/`, in `backup=`; the home LAN's gateway IP and MAC for the script above (ships empty) |
| `default/uconsole-wifi` | → `/etc/default/`, in `backup=`; `COUNTRY`, the WiFi regulatory domain read by `wifi-regdom` |
| `systemd/` | `uconsole-config-systemd` only: units, the `bluetooth.service` drop-in, and `80-uconsole.preset` |
| `polkit/49-nm-wheel.rules` | → `/usr/share/polkit-1/rules.d/`; wheel gets NetworkManager control with no password prompt, so the network menu still works when the session has lost its elogind registration. Trade-off: that includes a plain ssh login |
| `sudoers/*` | → `/etc/sudoers.d/`, mode 0440; NOPASSWD rules for the `wheel` group on `set-backlight`, `bgclamp`, `eth-toggle`, `wifi-reset`, `uc-repeater`. `package()` runs `visudo -cf` on each and refuses to build a broken one |
| `keyd/default.conf` | Moonlight shortcut chords (hold A + letter) |
| `xorg/10-noblank.conf` | Prevents X blanking the panel |
| `xorg/20-rotate.conf` | Panel is physically mounted rotated |
| `xorg/30-trackball.conf` | Trackball tuning |
| `boot/extlinux.conf.in` | Boot template — `@@ROOT_PARTUUID@@` is substituted at install |

The X11 files apply to the XFCE/i3 session. A Wayland/sway session does not use them.

## Install-time substitution

`boot/extlinux.conf.in` contains `@@ROOT_PARTUUID@@`, filled in by the installer
from `blkid`. **Always identify root by PARTUUID, never `/dev/mmcblkN`** — mmc
device numbering is not stable across boots and has silently broken this before.
