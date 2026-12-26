# uconsole-radxa-cm5

Mainline Linux for the **ClockworkPi uConsole** with a **Radxa CM5** compute module,
supporting both the **CM5** and the **CM5 Lite**, plus an on-device installer to move
the system from SD onto eMMC or NVMe.

This is a **source repository**. It holds patches, kernel config, and build scripts —
not a kernel tree and not built images. To set up a uConsole from it, see
[Getting started](#getting-started). Kernel source is fetched from kernel.org at
build time and the patch series applied on top, so a build is reproducible from this
repo alone.

## Status

| | |
|---|---|
| Kernel base | 7.4 (`CONFIG_LOCALVERSION="-ARCH-uc"` → `7.4.0-ARCH-uc`) |
| Userland | Kernel: any aarch64 distro, init-agnostic. System package: **Armtix (dinit)**, daily-driven; **Arch Linux ARM (systemd)**, new and untested |
| Working | display, WiFi, Bluetooth, battery + charge LED, ethernet, NVMe, GPU, reboot, poweroff |

## Board variants

Both are supported by the **same kernel, same DTB, same packages**.

| | CM5 | CM5 Lite |
|---|---|---|
| SoC | RK3588S / S2 | RK3582 (downbin) |
| CPU cores | 8 | 8 where the OTP passes all four A76 cores, else 6 — see [The second A76 pair](#the-second-a76-pair-on-a-cm5-lite) |
| `gpu@fb000000` | present | **deleted by vendor U-Boot at boot** |
| GPU | binds natively | restored by `uconsole-gpu-accel` |

The variant split is handled by vendor U-Boot *before* the kernel starts, so no
device-tree or kernel-source difference is needed. `uconsole-gpu-accel` detects which
board it is on at runtime and acts accordingly.

### The second A76 pair on a CM5 Lite

An RK3582 is an RK3588S with an OTP record of which blocks failed test. For the big
cores, vendor U-Boot removes a pair if either of its cores is marked bad — and if all
four are good, it removes `cpu@600/700` anyway. A Lite with four working A76 cores
therefore boots with two.

Three pieces put them back, each of which falls back to six cores by itself:

| Piece | What it does | If it does not work |
|---|---|---|
| Patch 0010 | Lays `cpu-map` out so U-Boot's removal finds nothing to remove | A U-Boot that strips some other way leaves six cores, as before |
| `maxcpus=6` | Keeps `cpu6`/`cpu7` present but offline through boot | Without it the kernel starts all eight unchecked |
| `bigcores-guard` | Reads the OTP, starts the pair, and makes each core compress and hash the same data as a known-good core | Marked bad, failed to start, or wrong answer: left offline |

The guard also carries the same try-once marker as `gpu-accel-guard`: a boot that
dies between starting the cores and finishing the self-test leaves the pair offline
on every boot after it.

- Skip for one boot: `bigcores=off` on the kernel command line
- Re-enable after a self-disable: `rm /var/lib/bigcores/{disabled,attempt}`
- Log: `/var/log/dinit/bigcores.log` (dinit), `journalctl -u uconsole-bigcores` (systemd)

The guard needs `CONFIG_NVMEM_ROCKCHIP_OTP` to read the OTP. With no OTP it leaves the
pair offline, unless told `bigcores=force`.

Four A76 cores draw more than two. On battery `uconsole-power-profile.sh` caps every
A76 policy at 1.8 GHz, but the peak is still higher than it was, on a board whose
peripheral rail is known to brown out under sustained load.

> **Booted and verified on hardware 2026-10-12**, on a CM5 Lite running `7.2.10-ARCH-uc`.
> The kernel brought up six CPUs and the guard started `cpu6`/`cpu7` 3.7 s into boot:
> `nproc` 8, both at capacity 1024 in the same cluster as `cpu4`/`cpu5`, their own
> `cpufreq-dt` policy reaching 2.4 GHz, and a pinned compress-and-hash on each matching
> `cpu0` and `cpu4` in the same time as `cpu4`. The GPU still binds, and the two
> `gic_populate_ppi_partitions` warnings are gone, since `ppi-partitions` no longer
> points at deleted nodes. Run on AC; four A76 cores on battery are not yet exercised.

eMMC is an independent order option on **both** variants — do not assume it is present.

## Getting started

The route from a new uConsole to this setup. The reference device runs **Armtix
(dinit)**. **Arch Linux ARM (systemd)** takes the same steps with the systemd package,
but nobody has done it end to end on hardware yet: treat it as a first run, and please
report what breaks.

You need a uConsole with a Radxa CM5 or CM5 Lite, a microSD card (8 GB or more), and an
x86_64 Linux machine to build on. **Do not build the kernel on the uConsole** (see
[Building](#building)). Nothing below touches the uConsole's eMMC: its BootROM tries the
SD card first, so the card simply takes over while it is inserted.

1. **Build the kernel** as in [Building](#building), then the GPU module against that
   tree (`packages/uconsole-gpu-accel`, `make KDIR=...`), and stage both:

   ```sh
   installer/uconsole-kernel-stage linux-7.4 out uconsole-gpu-accel/gpu_inject.ko
   ```

   That gives you `out/deploy-740.tar.gz`: the kernel, its device tree and its modules.

2. **Make the SD card** with `installer/uconsole-make-sd`, on the build machine. It
   erases the card and writes everything the uConsole needs to boot:
   - Radxa's bootloader (U-Boot), downloaded from Radxa's GitHub release and checked
     against a pinned sha256. It is the same build that ships on AK-Rex's ClockworkRadxa
     Debian image, so there is no need to download that image.
   - a `/boot` partition with the kernel and `extlinux/extlinux.conf`
   - a root partition unpacked from the root filesystem tarball you choose: Arch Linux
     ARM's `ArchLinuxARM-aarch64-latest.tar.gz` (from archlinuxarm.org), or an Armtix
     dinit tarball

   - with `--install`, the system package from step 4 baked in, so the card boots with
     NetworkManager and WiFi working (recommended: otherwise there is no WiFi to download
     it with). Build the package first (`makepkg` in `packages/uconsole-config`). This
     runs pacman inside the new root, so it needs network access and, on an x86_64
     machine, qemu-user with the aarch64 binfmt registered (`qemu-user-static` plus its
     binfmt package on most distros). It also installs the GPU guard from step 5.

   ```sh
   lsblk                                   # find the card, e.g. /dev/sdX
   sudo installer/uconsole-make-sd --ver 7.4.0 --kernel out/deploy-740.tar.gz \
        --rootfs ArchLinuxARM-aarch64-latest.tar.gz \
        --install packages/uconsole-config/uconsole-config-systemd-*.pkg.tar.* \
        --country US /dev/sdX
   ```

   It asks before erasing. To make an image file instead (to flash later with `dd` or a
   flashing tool), give a file name and `--size 8G` in place of `/dev/sdX`.

   > **New (2026-12-06).** Tested by building Arch Linux ARM and Armtix images and
   > checking them (bootloader bytes, filesystems, ownership, `extlinux.conf`, and a
   > later `uconsole-kernel-deploy` onto the result). A card made by it has **not been
   > booted on hardware yet**. The layout is the one the reference device boots from.

3. **Boot it.** Put the card in the uConsole and power on; `uname -r` should print
   `7.4.0-ARCH-uc`. Log in with the root filesystem's default account (Arch Linux ARM:
   `alarm`/`alarm`, root password `root`; change both).

   With `--install`, connect to WiFi with `nmtui` and skip to step 6.

   *Arch Linux ARM without `--install`:* its own kernel package, `linux-aarch64`, is in
   the tarball but is never booted. Remove it (`pacman -R linux-aarch64`), or its
   upgrades will try to put another kernel and initramfs on the small `/boot` partition.
   (`--install` removes it for you.)

4. **Install the system package**, if `--install` did not already
   (`packages/uconsole-config`): build it with `makepkg`
   (it packages on x86_64 too) and install **one** of the two packages it builds:
   `uconsole-config` on Armtix, `uconsole-config-systemd` on Arch Linux ARM. It needs
   NetworkManager and enables the services the reference device runs. Then set your WiFi
   country in `/etc/default/uconsole-wifi`.

5. **CM5 Lite: restore the GPU** (`--install` did this too). Install `gpu-accel-guard` and the service for your init
   system, as in [`packages/uconsole-gpu-accel`](packages/uconsole-gpu-accel/README.md).
   The module itself came with the kernel. Mesa's panfrost driver does the rest.

6. **Later kernels** go on with `installer/uconsole-kernel-deploy`, on the uConsole:
   build and stage the new version as in step 1, copy the tarball over, then

   ```sh
   sudo installer/uconsole-kernel-deploy 7.4.0 deploy-740.tar.gz
   ```

   There is no boot menu or boot screen on the uConsole. U-Boot reads
   `/boot/extlinux/extlinux.conf` and boots whichever kernel its `DEFAULT` line names,
   every time. The script copies the new kernel next to the old one, adds a section for
   it to that file (labelled `uconsole740`), and points `DEFAULT` at it. The old
   kernel's section stays, so going back is just changing `DEFAULT` back. If a new kernel
   does not boot, put the card in another machine and edit `DEFAULT` there.

7. **Optional: move off the SD.** `installer/uconsole-install` copies the running system
   to eMMC, or to eMMC boot + NVMe root (see [Installer](#installer)). It needs onboard
   eMMC, and the SD card stays a rescue disk.

For hardware video decode (Moonlight, mpv), install
[ffmpeg-v4l2request](https://github.com/clutchboi556/ffmpeg-v4l2request).

## Why this exists

None of the uConsole's hardware is in mainline. Upstream ships the Radxa CM5 module
(`rk3588s-radxa-cm5.dtsi`) but not the uConsole carrier board, not the CWU50 DSI panel,
and not the OCP8178 backlight. On top of that, mainline reboot and poweroff both hang on
this board, for three unrelated reasons.

## Layout

```
packages/linux-uconsole/
  patches/            10-patch series, applied in order
  config              kernel .config
packages/uconsole-gpu-accel/
  gpu_inject.c        runtime DT overlay — Lite only, no-ops on full CM5
  gpu-accel-guard     boot integration with a try-once loop breaker
  gpu-accel.dinit / gpu-accel.service   the guard's service, per init system
packages/uconsole-config/
  PKGBUILD            builds uconsole-config (dinit) and uconsole-config-systemd
  bin/                helpers: power, panel, BT, WiFi recovery
  dinit.d/ systemd/   the same services for each init system
  modprobe/ udev/     kernel-module and device policy
  sudoers/ polkit/    NOPASSWD helpers, NetworkManager control for wheel
  networkmanager/ keyd/ xorg/ boot/
installer/
  uconsole-make-sd    builds a bootable SD card (or image) from a rootfs + staged kernel
  uconsole-kernel-stage / uconsole-kernel-deploy   package a built kernel, install it
  uconsole-install    whiptail TUI: SD -> eMMC, or eMMC-boot + NVMe-root
```

## The patch series

Three patches add hardware with no upstream support:

| Patch | What |
|---|---|
| 0001 | CWU50 MIPI-DSI panel driver. Carries `prepare_prev_first`, which fixes the cold-boot DSI wedge |
| 0002 | OCP8178 single-wire backlight controller |
| 0003 | uConsole carrier device tree — panel, backlight, AXP221 PMIC, gmac1 ethernet, PCIe/NVMe |

Four fix shutdown and poweroff, which hang on stock mainline:

| Patch | What |
|---|---|
| 0004 | `drm/rockchip` — quiesce VOP2 on shutdown, else a `BUS_ERROR` IRQ storm wedges `device_shutdown()` |
| 0005 | `arm-smmu-v3` — skip disable; the clock is already gated, so the MMIO poll never returns |
| 0006 | `xhci-plat` — skip host teardown; wedges when the MT7961 USB WiFi is attached |
| 0008 | `mfd/axp20x` — register the PMIC power-off handler *above* PSCI, so poweroff cuts board power rather than only halting the SoC |

Patch 0008 depends on patch 0003, which deletes `system-power-controller` from the
RK806. Without that deletion `rk808_power_off()` runs first at `POWER_OFF_PREPARE` and
kills the SoC before the AXP221 handler can cut the rails.

| Patch | What |
|---|---|
| 0007 | `axp20x_battery` — AXP221 charge path and CHGLED, so charging works and the charge light lights |
| 0009 | `btusb` — bind the correct ACL bulk-OUT endpoint on the MT7961, without which Bluetooth transmits no data at all |
| 0011 | `pinctrl-axp209`, `axp20x_usb_power` — put back the "no device tree node" check 7.4 removed; without it the kernel panics 0.37 s into boot |

| Patch | What |
|---|---|
| 0010 | Carrier device tree — `cpu-map` laid out so vendor U-Boot's RK3582 fixup leaves all four A76 cores in place. See [The second A76 pair](#the-second-a76-pair-on-a-cm5-lite) |

Patch 0009 is not uConsole-specific. The MT7961/MT7921AU USB combo part exposes two
bulk-OUT endpoints and puts the wrong one first in descriptor order, so
`usb_find_common_endpoints()` — first-match-wins — hands btusb endpoint `0x01`, which is
MediaTek's bulk *command* endpoint and is never serviced for ACL. Links pair, authenticate
and encrypt correctly while every ACL URB hangs in flight forever; `dmesg` stays clean
because nothing ever errors. Mainline as of 2026-07 still binds `0x01` on every
5-endpoint MT7921AU part. Confirmed fixed on hardware: SDP browse, A2DP and audio
playback all work with the patch and none of them work without it.

Note that **no GPU driver is patched**. `panthor` is unmodified upstream; see
`packages/uconsole-gpu-accel/`.

## Building

Cross-compiling on an x86_64 host is the tested path.

```sh
curl -O https://cdn.kernel.org/pub/linux/kernel/v7.x/linux-7.4.tar.xz
tar -xf linux-7.4.tar.xz && cd linux-7.4
git apply ../packages/linux-uconsole/patches/*.patch
cp ../packages/linux-uconsole/config .config
export ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu-
make olddefconfig
make -j$(nproc) Image dtbs modules
```

> **Do not build on the uConsole itself.** An all-core compile on battery browns out the
> keyboard USB and wedges the AXP I2C bus, even at full charge. Only a warm reboot
> recovers it.

### Config constraints

- `CONFIG_PHY_ROCKCHIP_NANENG_COMBO_PHY=y` — **must be built in, not a module.** As a
  module the PHY is unreachable when the kernel mounts root and an NVMe-root install
  will not boot. This is not hypothetical; it is what broke the first NVMe install.
- `CONFIG_NVMEM_ROCKCHIP_OTP=m` — `bigcores-guard` reads the RK3582 bad-core mask
  through it. Without it the second A76 pair stays offline on every board.
- `CONFIG_FW_LOADER_COMPRESS_ZSTD=y` — distributions ship both the Mali CSF firmware and
  the MT7961 Bluetooth firmware as `.zst` only. Without this symbol both fail to load and
  have to be decompressed by hand.

### Rebuild `uconsole-gpu-accel` with every kernel

`gpu_inject.ko` is out-of-tree and vermagic-pinned. Shipping a new kernel without
rebuilding it means GPU acceleration silently vanishes on every Lite board.

## Installer

`installer/uconsole-install` is a whiptail TUI, run on the device, that relocates a
running SD system to full eMMC or to eMMC-boot + NVMe-root. NVMe cannot hold `/boot` —
U-Boot on this board cannot boot from NVMe.

It never writes to the SD card. The BootROM tries SD before eMMC, so the SD stays a
rescue disk and there is no path to bricking the device.

Before wiping anything for an NVMe-root install it verifies the kernel being installed
has the combo PHY built in, and offers full-eMMC instead if it does not.

> **Known gap:** both install targets currently assume onboard eMMC exists. A CM5 or CM5
> Lite ordered without eMMC has no supported path yet; SD-boot + NVMe-root is not
> implemented.

## Updating to a new stable kernel

Within a stable series the patches are expected to apply unchanged — only ~145 lines
across 13 hunks touch existing upstream files; the rest are new files. Fetch the new
tarball, apply the series, reuse the config with `make olddefconfig`.

This held for 7.1.3 → 7.1.5: the whole series applied with line offsets and no fuzz,
and `make olddefconfig` changed **zero** symbols — the config in this repo is the one
7.1.5 generated, and it differs from the 7.1.3 one only in the version comment on
line 3. The only DTB change was upstream reordering `reg`/`reg-names` on the two
`rk3588-vdec` nodes.

7.1.5 → 7.2 is the cautionary case: **all nine patches still applied clean, and the
build broke anyway.** Mainline deleted `drm_panel_init()`, so patch 0001's driver no
longer compiled even though nothing around it had moved and `patch` reported no fuzz.
The fix was `devm_drm_panel_alloc()`, now carried in the patch. Treat *patches apply*
and *APIs intact* as two separate checks across a major bump — the series applying is
not evidence the tree will build.

`make olddefconfig` on 7.2 changed 34 symbols, all upstream churn (new SoC pinctrl and
clock drivers, `CONFIG_SCHED_CACHE`, `CONFIG_AS_HAS_SME`); every uConsole-relevant
symbol carried over untouched. Diff the DTB structurally after the bump and confirm the
NVMe-root node survived before you trust the image.

### 7.2 → 7.2.2: use `git apply`, and do not let `patch` paper over drift

This is the first *stable* bump in this repo's history where a patch genuinely stopped
applying, and it is worth reading before the next one.

**Always use `git apply`, never `patch -p1`.** `git apply` tolerates line offsets but
refuses fuzz outright; `patch` silently accepts fuzz and reports it on stdout, where it
is easy to miss in a build log. Two patches diverged here and only the strict tool
distinguished them:

- **0005 hard-failed.** 7.2.1 added an `impl_ops->device_disable()` call *inside*
  `arm_smmu_device_shutdown()` — the exact function 0005 empties — so the removed block
  no longer matched. `patch` could not rescue this one either; it needed a real rebase.
  The call is Tegra241 CMDQV only and `impl_ops` is never populated on RK3588, so it is
  skipped along with the rest of the teardown and nothing changes on this SoC.
- **0009 needed fuzz 2, and had since 7.2.** Its second hunk keyed on the error path
  after `usb_find_common_endpoints()`, which upstream had changed to
  `goto err_free_data`. `patch` placed it correctly anyway, so the shipped 7.2 kernel was
  fine — dmesg on the device confirms `mediatek: ACL TX endpoint 0x01 -> 0x02` — but
  `git apply` had been failing on it the whole time, which meant the build recipe printed
  in this README could not actually reproduce the kernel the repo claimed to target.
  Both hunks have been regenerated against 7.2.2 and now apply with no offset and no fuzz.

Both patches are rebased. All nine now pass `git apply --check` against a pristine 7.2.2
tarball, the series applies atomically, and `make olddefconfig` changes no real symbols —
the only deltas are host-toolchain stamps (`CONFIG_AS_VERSION`, `CONFIG_LD_VERSION`,
`CONFIG_RUSTC_*`), which track the build machine, not the kernel.

> **Booted and verified on hardware 2026-09-02.** `7.2.2-ARCH-uc` came up on the first
> try: GPU accel live (`Mali-G610 MC4 (Panfrost)` via `eglinfo`, `gpu_inject` loaded with
> vermagic `7.2.2-ARCH-uc`), WiFi associated on 5 GHz with `country US: DFS-FCC`, battery
> charging, and patch 0009 active in dmesg (`mediatek: ACL TX endpoint 0x01 -> 0x02`).
> Before deploying, the series was checked against a pristine 7.2.2 tarball and
> **reproduced the built source byte for byte**, and the DTB was diffed structurally
> against the running 7.2.0 one — 23 `status = "okay"` nodes in both, zero node removals.
>
> **Reboot _from_ 7.2.2 was proven the same day** — 0005 being a shutdown-path patch, that
> was the check this release owed. Every later bump has come up through an ordinary reboot
> from the kernel before it.

### 7.2.2 → 7.2.6: no patch changes, but read the overlaps

All nine patches pass `git apply` against pristine 7.2.5 and 7.2.6 unchanged. 7.2.6 is a
large stable release (1816 commits), and it touches three files the series also
touches, so those were read rather than trusted to the apply check:

- `arm-smmu-v3.c` changes an endian type and converts `arm_smmu_write_reg_sync()` to an
  atomic poll. `arm_smmu_device_shutdown()`, the function 0005 empties, is unchanged.
- `btusb.c` gains only Qualcomm fixes and a `match_id` assignment above 0009's anchor;
  nothing in the MediaTek endpoint path moves.
- `drivers/video/backlight/Kconfig` changes a neighbouring driver's entry.

`make olddefconfig` drops three `is not set` lines for symbols upstream removed; the
rest is host-toolchain stamps, so the config here is unchanged. The DTB carries the same
23 `status = "okay"` nodes as 7.2.5's, the only difference being an upstream `hclk` on
the RK3588 DisplayPort node.

> **Booted and verified on hardware 2026-09-15.** `7.2.6-ARCH-uc`, `Mali-G610 MC4
> (Panfrost)` via `eglinfo` with `gpu_inject` at vermagic `7.2.6-ARCH-uc`, WiFi on 5 GHz
> (`country US: DFS-FCC`), battery charging, patch 0009 active. The series applied with
> `git apply` to the `v7.2.6` tag reproduced the built tree exactly.

### 7.2.6 → 7.2.8: 0005 rebased again, because 7.2.7 backported the 7.3 SMMU refactor

`git apply` failed hard on 0005 against 7.2.7 and 7.2.8. Upstream commit `111aa3934be7`
("iommu/arm-smmu-v3: Disable implementations during devm teardown", in 7.2.7) moved the
`impl_ops->device_disable()` call that 7.2.1 had put inside `arm_smmu_device_shutdown()`
out into `arm_smmu_disable_action()`, a devm action that runs on unbind/remove rather
than on shutdown. The shutdown function is back to its pre-7.2.1 shape, a direct call to
`arm_smmu_device_disable()`, which is still the unclocked MMIO poll that hangs this board.
0005 now removes exactly that; emptying the function stays correct and sufficient. Its
diff is now identical to the one carried against 7.3-rc.

The other series files were read rather than trusted to the apply check: `btusb.c` gains
NXP IW610 handling and runtime-PM leak fixes above 0009's anchor, and 0009's two hunks
still land right after `usb_find_common_endpoints()` and before the `BTUSB_AMP` check.
No `arch/arm64/boot/dts/rockchip` file changed between 7.2.6 and 7.2.8, so the DTB is
unchanged. `make olddefconfig` moves nothing but host-toolchain stamps.

> **Booted and verified on hardware 2026-09-27.** `7.2.8-ARCH-uc` came up on the first
> reboot from 7.2.6: `Mali-G610 MC4 (Panfrost)` via `eglinfo` with `gpu_inject` loaded,
> WiFi on 5300 MHz under `country US: DFS-FCC`, battery charging, patch 0009 active
> (`mediatek: ACL TX endpoint 0x01 -> 0x02`), NVMe root, and the DTB byte-identical to
> 7.2.6's as predicted. Only the two known `gic_populate_ppi_partitions` warnings
> (6-core RK3582 on the 8-core GIC description) in dmesg. This was also the first
> deploy done with `installer/uconsole-kernel-deploy` rather than an ad-hoc script.

### 7.2.8 → 7.2.10: no patch changes

All nine patches pass `git apply` against pristine 7.2.9 and 7.2.10 unchanged. 7.2.9
touches no file the series touches. 7.2.10 touches one, `btusb.c`, and only to add a
Qualcomm ID to the quirk table far above 0009's anchor; 0009's two hunks still land right
after `usb_find_common_endpoints()` and before the `BTUSB_AMP` check. No
`arch/arm64/boot/dts` file changed in either release, and the 7.2.10 DTB is
byte-identical to 7.2.9's.

`make olddefconfig` on 7.2.10 adds one real symbol, `CONFIG_ARM64_ERRATUM_3821522`
(a Cortex-A725 AMU counter erratum, `default y`, with the hidden
`CONFIG_ARM64_WORKAROUND_BROKEN_AMU_CONSTCNT` it selects). It does nothing on the
RK3588's A76/A55 cores. The rest is `CONFIG_CC_OPT_INLINE_MEMSET`, a compiler-probe
string, the three `is not set` lines for symbols upstream removed, and host-toolchain
stamps. The config in this repo is the one 7.2.10 generated.

7.2.9 was built on 2026-10-04 with one-off scripts and ran for a week without being
written up here. 7.2.10 went back to the recipe above from a clean clone, staged with
`installer/uconsole-kernel-stage` and installed with `installer/uconsole-kernel-deploy`.

> **Booted and verified on hardware 2026-10-11.** `7.2.10-ARCH-uc` came up on the first
> reboot from 7.2.9: `Mali-G610 MC4 (Panfrost)` via `eglinfo` with `gpu_inject` loaded,
> WiFi on 5200 MHz under `country US: DFS-FCC`, Bluetooth powered, battery charging,
> patch 0009 active (`mediatek: ACL TX endpoint 0x01 -> 0x02`), NVMe root. Only the two
> known `gic_populate_ppi_partitions` warnings in dmesg.

### 7.2.10 → 7.2.11: no patch changes, new build host

All ten patches apply with `git apply` against pristine 7.2.11 (0010 only on top of 0003,
whose DTS it edits). 7.2.11 changes no file the series touches and no `arch/arm64/boot/dts`
file, and the DTB is byte-identical to the 7.2.10 one that carries 0010. `make olddefconfig`
moves only the version comment. Two upstream changes near this board were read:
`rockchip/pm-domains.c` now fails a power domain on a clock lookup error other than
`-ENOENT` instead of stopping silently (no such error on this board), and panthor gains a
queue-count bound check.

The build host is now an x86_64 Artix workstation instead of the earlier one. Its
`aarch64-linux-gnu-gcc 16.1.0` matches the config's `CONFIG_CC_VERSION_TEXT`, so not even
the toolchain stamps moved. `CONFIG_NVMEM_ROCKCHIP_OTP=m` is built in-tree from this release
on; 7.2.10's copy was built out of tree.

> **Booted and verified on hardware 2026-10-15.** `7.2.11-ARCH-uc` on a CM5 Lite, through
> an ordinary reboot from 7.2.10: `nproc` 8 with `cpu6`/`cpu7` started by the guard (capacity
> 1024, cluster 1, shared 2.4 GHz policy), `Mali-G610 MC4 (Panfrost)` via `eglinfo` with
> `gpu_inject` and `nvmem_rockchip_otp` loaded, WiFi on 5300 MHz under `country US: DFS-FCC`,
> Bluetooth powered, battery charging, patch 0009 active, NVMe root.

### 7.2.11 → 7.3.0 → 7.3.1: the port, then zstd for zram

7.3 needed two patch changes. 0001 (CWU50 panel) did not compile: 7.3 renamed the panel
orientation helper, so the driver now includes `<drm/drm_of.h>` and uses the new name.
0003 (board DTS) was regenerated because its context in the rockchip dts `Makefile` changed. The
rest of the series applies unchanged; 0005 already carried the 7.3 SMMU form from 7.2.8.
7.3.0 was built on the workstation and booted 2026-10-19.

7.3.1 applies all ten patches with no fuzz (line offsets only), touches no
`arch/arm64/boot/dts` file, and its DTB is byte-identical to 7.3.0's. The config adds
`CONFIG_ZRAM_BACKEND_ZSTD=y`: no earlier config had it, so zram was LZO-only and the
zram-swap script's switch to zstd failed without a message. The build host moved to the
Nucbox (gcc 16.2.0), so `olddefconfig` also moved the compiler stamps.

> **Booted and verified on hardware 2026-10-31.** `7.3.1-ARCH-uc` on a CM5 Lite, through an
> ordinary reboot from 7.3.0: `nproc` 8 with `cpu6`/`cpu7` at capacity 1024 and 2.4 GHz,
> `Mali-G610 MC4 (Panfrost)` via `eglinfo` with `gpu_inject` and `nvmem_rockchip_otp`
> loaded, `/dev/zram0` swapping with `zstd`, WiFi on 5300 MHz under `country US: DFS-FCC`,
> Bluetooth powered, battery charging, NVMe root.

### 7.3.1 → 7.3.3 → 7.3.5: 0005 rebased onto `arm_smmu_disable_action()`

7.3.3 changed `arm_smmu_device_shutdown()` to call `arm_smmu_disable_action()` instead of
`arm_smmu_device_disable()` directly. That helper runs the Tegra241-only
`impl_ops->device_disable()` hook, which is never set on RK3588, and then the same
`arm_smmu_device_disable()` poll that hangs this board. 0005 still empties the function;
only its removed line and hunk offset changed. The other nine patches apply unchanged.

7.3.4 dropped `CONFIG_SATA_INIC162X` upstream (3609 modules). No release from 7.3.1 to
7.3.5 changed the DTB, and `olddefconfig` otherwise moved only the version header and a
few new symbols. 7.3.3, 7.3.4 and 7.3.5 were cross-built on the x86_64 workstation.

> **Booted and verified on hardware 2026-11-24.** `7.3.5-ARCH-uc` on a CM5 Lite, up since
> 2026-11-21: `nproc` 8 with `cpu6`/`cpu7` at capacity 1024, `Mali-G610 MC4 (Panfrost)` via
> `eglinfo` with `gpu_inject` and `nvmem_rockchip_otp` loaded, `/dev/zram0` swapping with
> `zstd`, WiFi on 5300 MHz, Bluetooth powered, battery charging, NVMe root.

### 7.3.5 → 7.3.6: `btusb.c` is now `btusb_main.c`

7.3.6 renamed `drivers/bluetooth/btusb.c` to `btusb_main.c` (the module is still
`btusb.ko`, via `btusb-y := btusb_main.o`), so 0009 is retargeted to the new path; its
hunks are unchanged and land in the same place. The file's other changes are a revert of
the Realtek 8761BU `BROKEN_EXT_SCAN` quirk and a reorder in `btusb_recv_event()`, neither
near 0009. The other nine patches apply unchanged, so **this series no longer applies to
7.3.5 or earlier**.

The only DTB change is upstream renaming the HDMI0 sound card from `hdmi0` to
`RK3588 HDMI0`. `olddefconfig` adds `CONFIG_DRM_AMD_DC_DCE=y` and moves the rustc stamps.
Same module set as 7.3.5. Built on the workstation in 10 min.

> **Booted and verified on hardware 2026-11-24.** `7.3.6-ARCH-uc` on a CM5 Lite, through an
> ordinary reboot from 7.3.5: `nproc` 8 with `cpu6`/`cpu7` at capacity 1024,
> `Mali-G610 MC4 (Panfrost)` via `eglinfo` with `gpu_inject` and `nvmem_rockchip_otp` loaded,
> `/dev/zram0` swapping with `zstd`, WiFi on 5300 MHz, Bluetooth powered with 0009 active
> (`mediatek: ACL TX endpoint 0x01 -> 0x02`), battery charging, NVMe root.

### 7.3.6 → 7.3.7 → 7.3.8: no patch changes

All ten patches apply to 7.3.7 and 7.3.8 with no fuzz (line offsets only), and neither
release changes the DTB. `olddefconfig` adds `CONFIG_ARM64_WORKAROUND_BROKEN_AMU_CORECNT=y`
and `CONFIG_ARM64_ERRATUM_2738461=y` in 7.3.7 and drops `CONFIG_PHY_GOOGLE_USB` (removed
upstream) in 7.3.8, plus the rustc stamp. 3609 modules. Both were cross-built on the
workstation in about 11 min, and 7.3.7 ran on hardware from 2026-12-02 until 7.3.8 replaced it.

> **Booted and verified on hardware 2026-12-06.** `7.3.8-ARCH-uc` on a CM5 Lite, through an
> ordinary reboot from 7.3.7: `nproc` 8 with `cpu6`/`cpu7` at capacity 1024,
> `Mali-G610 MC4 (Panfrost)` via `eglinfo` with `gpu_inject` and `nvmem_rockchip_otp` loaded,
> `/dev/zram0` swapping with `zstd`, WiFi on 5300 MHz, Bluetooth powered with 0009 active
> (`mediatek: ACL TX endpoint 0x01 -> 0x02`), battery charging, NVMe root.

### 7.3.8 → 7.3.9: no patch changes

All ten patches apply to 7.3.9 with no fuzz (line offsets only), and the DTB is
byte-identical to 7.3.8. `olddefconfig` changes only the rustc LLVM stamp. 3609 modules.
Cross-built on the workstation in 11 min.

> **Booted and verified on hardware 2026-12-18.** `7.3.9-ARCH-uc` on a CM5 Lite, through an
> ordinary reboot from 7.3.8: `nproc` 8 with `cpu6`/`cpu7` at capacity 1024,
> `Mali-G610 MC4 (Panfrost)` via `eglinfo` with `gpu_inject` and `nvmem_rockchip_otp` loaded,
> `/dev/zram0` swapping with `zstd`, WiFi on 5300 MHz, Bluetooth powered with 0009 active
> (`mediatek: ACL TX endpoint 0x01 -> 0x02`), battery charging, NVMe root.

### 7.3.9 → 7.3.10: no patch changes

All ten patches apply to 7.3.10 with no fuzz, and the DTB is byte-identical to 7.3.9.
`olddefconfig` changes only the version line. 3609 modules. Cross-built on the
workstation in 11 min.

> **Booted and verified on hardware 2026-12-23.** `7.3.10-ARCH-uc` on a CM5 Lite: `nproc` 8
> with `cpu6`/`cpu7` at capacity 1024, `Mali-G610 MC4 (Panfrost)` via `eglinfo` with
> `gpu_inject` and `nvmem_rockchip_otp` loaded, `/dev/zram0` swapping with `zstd`, WiFi on
> 5200 MHz, Bluetooth powered with 0009 active (`mediatek: ACL TX endpoint 0x01 -> 0x02`),
> battery charging, NVMe root.

### 7.3.10 → 7.4: 0009 ported, 0011 added for a boot panic

**0009.** 7.4 teaches `btusb_probe()` H:4 Bulk Serialization Mode, which can switch the
interface to alternate setting 1 before the endpoints are looked up, and adds a Qualcomm
section above it. 0009 lost its context; its helper is unchanged, but the re-selection now
runs after the mode decision and only in legacy mode. The MT7961 has no alternate setting 1
on interface 0, so it always takes the legacy path.

**0011.** The first 7.4.0 build did not boot: black screen, root never mounted, from NVMe
and from SD alike. The axp20x MFD core registers every cell of the PMIC, including cells
with no matching node in the device tree, and this DTS has no AXP221 `gpio` or
`usb-power-supply` node. Up to 7.3 those cell drivers began with
`if (!of_device_is_available(pdev->dev.of_node)) return -ENODEV;`. 7.4 removed that line
from `pinctrl-axp209`, `axp20x_usb_power`, `axp20x_ac_power` and `axp20x_battery`, so
`of_device_get_match_data()` returns NULL and is dereferenced. `PINCTRL_AXP209` is built
in, which makes it a panic in `axp20x_pctl_probe` at 0.37 s, long before the panel driver
loads. 0011 restores the check in the gpio and usb-power drivers; the battery and AC
drivers have their nodes here and stay as upstream has them.

The other nine patches apply with no fuzz. **This series no longer applies to 7.3.x.**

The DTB gains three disabled CAN controllers and their pinctrl groups. That renumbers
phandles from 204 up; `gpu_inject` hard-codes `0x0a` and `0x21`-`0x24`, which do not move.
Recheck this whenever the DTB changes. 3624 modules. The release string is `7.4.0-ARCH-uc`,
so the deploy version is `7.4.0`, not `7.4`.

7.4 removes the C binder driver. Its replacement, `CONFIG_ANDROID_BINDER_IPC_RUST`, needs
`CONFIG_RUST` (`bindgen` and `rust-src` on the build host) and is not enabled in this config,
so **Waydroid does not work on this kernel**.

`btusb 1-1.4.2:1.2: failed to enumerate endpoints` in dmesg is new in 7.4 and harmless: it
is the MT7961's interrupt-only interface, which btusb has always declined, now with a message.

> **Booted and verified on hardware 2026-12-25.** `7.4.0-ARCH-uc` on a CM5 Lite, cold boot
> from eMMC with NVMe root: `nproc` 8 with `cpu6`/`cpu7` at capacity 1024 and 2.4 GHz,
> `Mali-G610 MC4 (Panfrost)` via `eglinfo` with `gpu_inject` and `nvmem_rockchip_otp` loaded,
> `/dev/zram0` swapping with `zstd`, WiFi on 5300 MHz, Bluetooth powered with 0009 active
> (`mediatek: ACL TX endpoint 0x01 -> 0x02`), battery charging.

#### Getting a boot log with no serial console

A kernel that dies before the panel driver loads shows nothing, and UART2 means opening
the case. What found the panic above: from a running kernel, open `/dev/watchdog0`, write
to it once, and `kexec` into the kernel under test. `dw_wdt` is a module, so nothing feeds
the watchdog and the board resets after about 43 s. `ramoops` (reserved at `0x110000` in the
DTS) survives that reset with a few flipped bits, and the test kernel's whole console log is
in `/sys/fs/pstore/console-ramoops-0` after the next normal boot. Run a known-good kernel
with a bogus `root=` first as a control. The jump leaves the GIC ITS enabled, so NVMe never
comes up in the test kernel: it shows everything up to the root wait, not a full boot.

Install to a **second** `extlinux.conf` section and keep the known-good kernel's `Image`, DTB and
`/lib/modules` tree untouched. **Switch by editing `DEFAULT` in `extlinux.conf`, not
by picking at a boot menu — there is no menu.** See the comment at the top of
`packages/uconsole-config/boot/extlinux.conf.in` for why. To roll back, put `DEFAULT`
back and reboot.

Remember to rebuild `uconsole-gpu-accel` against the new kernel, or GPU acceleration
silently disappears on CM5 Lite boards.

## Deploying a built kernel to a running device

Use the two scripts in `installer/`; do not improvise a `tar` line, see below.

```sh
# on the build host, after `make Image dtbs modules` and a gpu-accel rebuild
installer/uconsole-kernel-stage ~/linux-7.2.11 ~/out packages/uconsole-gpu-accel/gpu_inject.ko
scp ~/out/deploy-7211.tar.gz* armtix@uconsole:/tmp/
# on the device
sudo installer/uconsole-kernel-deploy 7.2.11 /tmp/deploy-7211.tar.gz
```

`uconsole-kernel-stage` packages `Image.TAG`, the DTB and the module tree as
`usr/lib/modules/KVER/`. `uconsole-kernel-deploy` verifies the checksum, unpacks to a
temp directory, copies the modules under `/usr/lib/modules`, runs `depmod`, checks the
`gpu_inject.ko` vermagic, copies the boot files, clones the current entry's `APPEND`
line into a new `LABEL uconsoleTAG`, and flips `DEFAULT` to it (`--no-default` to skip
that). It never reboots, never touches the entry you booted from, and backs up
`extlinux.conf` to `/var/backups/uconsole/`. `--root DIR` runs it against a mounted or
scratch root, which is how to dry-run a change to the script and how to use it from a
rescue SD.

### Never extract an archive into `/` on this system

This is the one rule the deploy script exists to enforce. Arch and Artix use a merged
`/usr`: `/lib`, `/bin` and `/sbin` are symlinks into `/usr`. GNU tar, when it extracts a
directory member such as `lib/` over an existing symlink-to-directory, **deletes the
symlink and creates a real directory**. On 2026-09-27 a hand-written
`tar -C / -xzf deploy.tar.gz lib` did exactly that on the uConsole. The new `/lib` held
only the fresh modules, and the dynamic loader every binary is linked against,
`/lib/ld-linux-aarch64.so.1`, was gone. Every new process failed with
`cannot execute: required file not found`: no `sudo`, no `ssh`, no `yay`, no workspace
switching, and a reboot would have panicked on every kernel in `extlinux.conf` because `init` could
not start anything either. Processes already running kept running, which is the only
reason it was recoverable.

The recovery, from any shell that is still open on the device. Bash loadable builtins
are opened with `dlopen`, which does not need the loader path, so they work when
nothing else does:

```sh
enable -f /usr/lib/bash/ln ln
ln -s /usr/lib/ld-linux-aarch64.so.1 /lib/ld-linux-aarch64.so.1   # exec works again
sudo bash -c 'enable -f /usr/lib/bash/rmdir rmdir; enable -f /usr/lib/bash/ln ln; \
  enable -f /usr/lib/bash/unlink unlink; mv /lib/modules/* /usr/lib/modules/; \
  rmdir /lib/modules && unlink /lib/ld-linux-aarch64.so.1 && rmdir /lib && ln -s usr/lib /lib; \
  ls -ld /lib'
```

The `unlink` must come last, inside a chain that uses only builtins: the moment the
loader link is gone, only builtins run in that shell. `ls -ld /lib` must print
`lib -> usr/lib`. With no open shell the same fix is done from a rescue SD with the NVMe
root mounted. Rules for anyone touching deploy tooling:

1. Unpack to a temp directory and `cp -a` from there. If `tar` must ever extract over
   `/`, it gets `--keep-directory-symlink`, and the script checks `[ -L /lib ]` before
   and after.
2. Stage module trees as `usr/lib/modules/`, so the archive is safe even when mishandled.
3. Dry-run any change with `--root` on a scratch tree on the build host before it goes
   near the device. The build host has the same merged-`/usr` layout and shows the
   breakage in seconds.

## Hardware video decode

Stock Armtix `ffmpeg` cannot use the RK3588S's stateless video decoders, so Moonlight
and mpv decode on the CPU. Install
[ffmpeg-v4l2request](https://github.com/clutchboi556/ffmpeg-v4l2request), FFmpeg with
the V4L2 Request hwaccels, packaged for Armtix on the Radxa CM5. Its README has the build
steps and the rebuild rule. Nothing in the kernel series here touches the decoders.

## Credit

Panel, backlight, and PMIC work is ported from the ClockworkPi / Radxa BSP to mainline
bindings.

## License

GPL-2.0, matching the Linux kernel.
