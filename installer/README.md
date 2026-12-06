# uconsole-make-sd

Builds a bootable SD card, or an image file, on another Linux machine, for a uConsole
that has never run this setup: Radxa's bootloader (fetched from Radxa's GitHub release
`u-boot-rknext 2017.09-35`, sha256-pinned), an ext4 `/boot` with the kernel and
`extlinux.conf`, and an ext4 root unpacked from an Arch Linux ARM or Armtix tarball.
Layout: bootloader at sectors 64 and 16384, `/boot` at 32 MiB (512 MiB), root after it,
MBR, everything by PARTUUID. `uconsole-kernel-deploy` and `uconsole-install` both work
on the result. Run it as root; for an image file it also runs unprivileged inside
`unshare --map-auto --map-root-user`. `--help` has the details.

# uconsole-install

A terminal (whiptail) installer that copies the **running, SD-booted** uConsole
system onto internal storage — either:

1. **Full eMMC** — boot + root both on the eMMC (self-contained).
2. **eMMC boot + NVMe root** — boot stays on eMMC, root on the NVMe (fast + roomy).

## Why it's safe

The RK3588S BootROM tries the **SD card before the eMMC**, so an inserted SD
always wins. The installer **never writes to the SD**. To boot a fresh install,
power off and remove the SD; to fall back, reinsert it. There is no brick path.

## Usage

On the device (locally or over SSH with a TTY):

```sh
sudo ./uconsole-install
```

It will: detect targets → let you pick a layout + options (zram, first-boot
identity regen) → **(NVMe root only) preflight-check that the kernel can mount
NVMe without an initramfs** → show the wipe plan (defaults to *No*) → clone with
a live progress bar → offer to power off.

## How it works

- **Bootloader:** copies the idbloader/U-Boot/trust region (sectors 64 → 32 MiB)
  from the source SD to the eMMC with `dd`, deliberately **skipping sector 0** so
  the partition table written next is not clobbered.
- **Partitioning:** `sfdisk` — MBR on eMMC (boot p1 pinned at sector 65536, past
  U-Boot; root p2 fills the rest), GPT on NVMe (single root partition).
- **Clone:** `tar --one-file-system` from `/` (skips `/boot`, `/proc`, `/sys`,
  `/dev`, `/run`, `/tmp`, and the target mount automatically). Live % from `df`.
  `pipefail` is disabled around the clone pipe and only `tar` exit ≥2 is treated
  as fatal, because `tar` returns exit 1 for the benign "file changed as we read
  it" warning on a live root — otherwise that harmless warning aborts the clone.
- **Fixups:** fresh `/boot` (kernel `Image.uclamp` + `-nvme.dtb` superset),
  `extlinux.conf` with `root=PARTUUID=…` (renumber-proof, no initramfs needed),
  and `/etc/fstab` by label (`emmcroot`/`nvmeroot` + `emmcboot`).
- **NVMe-root preflight guard:** before wiping anything for an NVMe-root install,
  it `grep -a`s the kernel Image for the combphy PHY (see *Kernel requirements*)
  and, if absent, warns and offers to switch to Full eMMC instead of letting the
  install hang at boot.
- **Services:** optional zram swap (~half RAM, zstd) and first-boot identity
  regen, written for the init system the running system uses. dinit: a
  `zram-swap` service and a one-shot `firstboot` that regenerates SSH host keys +
  machine-id then self-disables. systemd: a `uconsole-zram.service` unit, and the
  clone's machine-id and host keys are simply removed (systemd and Arch's
  `sshdgenkeys.service` recreate them at first boot).

## Requirements (all on the stock image)

`whiptail sfdisk mkfs.ext4 tar blkid dd` — no `rsync`/`parted`/`sgdisk` needed.

## Kernel requirements

The installed system has **no initramfs** (extlinux has no `INITRD` line), so the
kernel must reach the root device using **built-in** drivers only.

- **Full eMMC** — works with any of our kernels; the eMMC/SDHCI controller is
  built in (`=y`).
- **NVMe root** — requires **`CONFIG_PHY_ROCKCHIP_NANENG_COMBO_PHY=y`** (the PCIe
  "combphy" PHY, built in — *not* a module). If it is a module, it lives on the
  root disk the kernel can't reach yet → the PCIe link never comes up → the
  system hangs on `rootwait`. The PCIe controller (`PCIE_ROCKCHIP_DW`), NVMe
  (`BLK_DEV_NVME`) and ext4 are already `=y`. This was fixed in the
  `7.1.3-ARCH-uc` build on 2026-07-23; any future `linux-uconsole` kernel package
  **must** ship `combo_phy=y`.
  - ⚠ The symbol is `..._NANENG_COMBO_PHY` (**COMBO_PHY**), not `COMBPHY` — an easy
    typo that makes `scripts/config --enable` silently no-op.

## Notes / limits

- NVMe on the Radxa CM5 slot is PCIe **Gen2 x1** (~400 MB/s ceiling); still well
  ahead of eMMC (~270 MB/s), especially for random I/O and endurance.
- U-Boot here cannot boot from NVMe, so `/boot` must live on eMMC (or SD) — hence
  "eMMC boot + NVMe root" rather than pure NVMe.
- Uses `root=PARTUUID`; never `/dev/mmcblkN` (eMMC/SD renumber between BSP and
  mainline DTs).

## Status (2026-07-23)

Both layouts tested on the author's unit (Radxa CM5, 116 GB eMMC + 512 GB Samsung
NVMe, 16 GB RAM):

- **eMMC boot + NVMe root** — installed and **booted successfully** (`findmnt /` →
  `/dev/nvme0n1p1`) after the `combo_phy=y` kernel fix.
- Full eMMC — path exercised; never affected by the combphy issue.

Not yet built: the fresh-image pipeline (PKGBUILDs + `mkimage.sh`) that will ship
this installer inside a clean, personalization-free image.
