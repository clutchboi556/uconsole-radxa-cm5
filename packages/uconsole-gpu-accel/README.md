# uconsole-gpu-accel

Restores Mali-G610 GPU acceleration on a **Radxa CM5 Lite (RK3582)**, and no-ops
cleanly on a full CM5 (RK3588S/S2). One artifact, both boards.

## Why this is needed

On the CM5 Lite the Mali silicon is **present and fully functional** — all four
shader cores, valid product ID `0xa867`. The RK3582 "no GPU" designation is an
OTP *marking*, not silicon isolation.

What actually disables it: vendor U-Boot reads that OTP fuse and **deletes the
`gpu@fb000000` node from the device tree** before handing off to the kernel. The
node is present in the compiled DTB — it comes from upstream `rk3588s.dtsi` — but
never reaches the kernel. So this cannot be fixed by patching kernel source or
the device tree; by the time the kernel runs, the node is already gone.

It has to be repaired at runtime. That is what this module does.

Every provider the GPU node references **survives** the strip with an identical
phandle (`0x0a` scmi-clk, `0x21` cru, `0x22` power-controller, `0x23`
opp-table-gpu, `0x24` vdd_gpu_s0), so the overlay can reference them literally.

## How it works

1. `gpu_inject.ko` checks for `/gpu@fb000000` in the live tree.
   - **Present** (full CM5) → logs and returns. Does nothing.
   - **Absent** (Lite) → `of_overlay_fdt_apply()` splices the node back in.
2. udev autoloads stock `panthor` against the now-visible node.
3. Mesa panfrost gives OpenGL ES 3.2 on `/dev/dri/renderD128`.

`panthor` is **unmodified upstream**. Nothing in the kernel patch series touches
it. Removal is clean and reversible via `rmmod`.

## Boot integration

`gpu-accel-guard` runs from the `gpu-accel` service and includes a
**try-once loop breaker**: it writes and syncs a marker *before* probing, and
only clears it if the probe did not hang. A marker surviving to the next boot
means the previous boot wedged during probe, so it permanently disables itself
rather than boot-looping the machine.

Install the guard and the service for your init system:

```sh
sudo install -Dm755 gpu-accel-guard /usr/local/bin/gpu-accel-guard
# dinit (Armtix)
sudo install -Dm644 gpu-accel.dinit /etc/dinit.d/gpu-accel && sudo dinitctl enable gpu-accel
# systemd (Arch Linux ARM)
sudo install -Dm644 gpu-accel.service /etc/systemd/system/gpu-accel.service && sudo systemctl enable gpu-accel
```

`gpu_inject.ko` itself ships inside the kernel deploy tarball (`uconsole-kernel-stage`
puts it in the module tree), so a kernel installed with `uconsole-kernel-deploy`
already has a matching build.

- Opt out for one boot: `gpu_inject=off` on the kernel command line
- Re-enable after a self-disable: `rm /var/lib/gpu-accel/{disabled,attempt}`

## Firmware

Panthor needs the Mali CSF firmware at
`/lib/firmware/arm/mali/arch10.8/mali_csffw.bin`.

Distributions often ship it **only** as `mali_csffw.bin.zst`. The kernel config
in this repo sets `CONFIG_FW_LOADER_COMPRESS_ZSTD=y`, so the compressed form
loads directly and no manual step is needed. Building with a config that lacks
that symbol requires decompressing the blob by hand.

## Building

```sh
make                                    # against the running kernel
make KDIR=/path/to/linux-7.2.10 \
     ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu-   # cross-build
```

> **Version lock.** This is an out-of-tree module, so its vermagic is pinned to
> the exact kernel it was built against. **It must be rebuilt whenever
> `linux-uconsole` is updated.** If it is not, the module silently fails to load
> and GPU acceleration disappears on every Lite board — with no error message
> that points at the kernel update as the cause.

## Alternative, deliberately not taken

Vendor U-Boot (`rknext-2017.09`) could be patched to skip the RK3582 fixup,
making the node native. Rejected because it requires rebuilding and reflashing
TPL/SPL/TF-A per unit, which is worse for distribution than a drop-in module.
It would also restore `cpu@600/700` unconditionally, including on a unit whose OTP
marks them bad; the kernel series restores them with a check instead (patch 0010 and
`bigcores-guard`).
