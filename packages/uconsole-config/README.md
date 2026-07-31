# uconsole-config

OS bring-up for the uConsole on Radxa CM5 / CM5 Lite: dinit services, helper
scripts, udev rules, and X11 configuration.

The kernel makes the hardware work. This package makes the *system* work — it is
what turns a booting kernel into a usable handheld. Harvested from a running,
working device.

Targets **dinit** (ARMtix), not systemd.

## Services

Enable by symlinking into `/etc/dinit.d/boot.d/`. Nine of these are boot-enabled on
the reference device; the rest are on-demand.

| Service | Purpose |
|---|---|
| `watchdog-pet` | Pets the RK3588 hardware watchdog. A hang auto-resets the SoC in ~45 s instead of needing a battery pull |
| `uconsole-power` | AC/battery power profile — governor, thermal, backlight policy |
| `bluetooth-mt7961` | Loads `btmtk`/`btusb` **after** boot settles (see below) |
| `bluetoothd` | BlueZ, depends on the above |
| `gpu-accel` | Runs the `uconsole-gpu-accel` guard — restores the GPU on a CM5 Lite |
| `kbd-backlight-follow` | Mirrors display power onto the keyboard backlight over raw HID |
| `keyd` | Key remapping — provides the Moonlight chords (hold A + letter) |
| `eth-restore` | Restores the wired-ethernet on/off state across reboots |
| `zram-swap` | zstd zram swap, half of RAM |
| `network-online` | `nm-online -q -t 45` barrier for services needing the network |
| `clock-step` | Steps the clock at boot — **this board has no RTC** |
| `panel-autorecover` | Recovers the CWU50 DSI panel if it wedges on a cold power-on |
| `root-ro` | Placeholder (`/bin/true`) |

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
| `uconsole-power-profile.sh` | AC/battery profile switching |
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

> **`backlight-idle.sh` must never be "improved" into using DPMS.** The CWU50 panel
> wedges if the DSI link is slept and woken. Turning the backlight off looks the
> same to the user and is safe; blanking the panel is not.

`kbd-backlight-follow` is the host counterpart to the firmware raw-HID handler.
Both halves are required — the firmware alone does nothing, because nothing sends
it the display-state report. The firmware side lives in a QMK tree, not here.

## Configuration files

| File | Purpose |
|---|---|
| `udev/99-uconsole-power.rules` | AC/battery switching on power-supply events |
| `modprobe/blacklist-mt7961-bt.conf` | Keeps BT out of early boot — see above |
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
