# Device analysis — vivo Y21L / PD1309F_EX (MSM8916)

Everything below is extracted from the files in `device-info/`, `vivo.dtb`,
and the shipped `boot.img`. Values marked ⚠ need hardware confirmation.

## 1. Boot chain (the critical difference from the reference)

`device-info/vivo-stock/boot.img` (Android boot header v0):

| field | value |
|---|---|
| magic | `ANDROID!` |
| kernel size / load addr | `0x7c8280` / **`0x80008000`** (base `0x80000000` + `0x8000`) |
| ramdisk size / load addr | `0x382159` / `0x82000000` |
| tags addr | `0x80000100` |
| page size | **2048** |
| cmdline | `console=ttyHSL0,115200,n8 androidboot.console=null androidboot.hardware=qcom ...` |

The kernel payload at offset 2048 is an **ARM32 zImage**
(`0x016f2818` magic at +0x18, ARM instructions from offset 0). The kernel
load offset `0x8000` is the AArch32 convention.

`device-info/vivo-stock/emmc_appsboot.mbn` is an **ELF 32-bit ARM** executable
(LK / aboot); strings show `target/msm8916/*`. So the bootloader hands off in
**AArch32**, while XNU 12.5.7 for `n56ap` is **arm64-only**.

**Resolution:** MSM8916's stock TZ firmware implements an SMC that switches
EL1 from AArch32 to AArch64. Qualcomm LK invokes it when the boot image's
kernel starts with the ARM64 Linux header (`ARM\x64` magic at offset `0x38`,
DTB offset at `0x2c`). Therefore the port's boot image must:

- use an AArch64 kernel image (our shim already has this header),
- set `kernel_offset = 0x80000` (AArch64 `text_offset`), i.e. load address
  `0x80080000`, not `0x80008000`,
- append the DTB at the offset written into header word `0x2c`,
- keep page size 2048 and ramdisk at `0x82000000`.

This is the M0 hypothesis. See `docs/02-aarch64-entry.md` and the upstream
`msm8916-mainline/qhypstub` documentation. If stock TZ's SMC path is
unavailable/broken, fallback options are qhypstub (needs `hyp` replacement or
lk2nd runtime load) or lk2nd.

## 2. Memory map

| region | address | size | notes |
|---|---|---|---|
| DRAM | `0x80000000` – `0xbfffffff` | ~1 GiB (MemTotal ≈ 920996 kB) | |
| cont_splash (framebuffer) | `0x83000000` – `0x84400000` | 20 MiB | LK splash; fb base `0x83000000` |
| ramdisk (boot.img) | `0x82000000` | ≤ ~4 MiB | LK patches `/chosen` initrd |
| external_image_mem | `0x86000000` – `0x86800000` | 8 MiB | reserved |
| modem_adsp_mem | `0x86800000` – `0x8bd00000` | 85 MiB | reserved |
| peripheral_mem | `0x8bd00000` – `0x8c300000` | 6 MiB | reserved |
| **planned XNU physBase** | **`0x90000000`** | `0x30000000` (768 MiB) | above all carveouts, ends at 0xc0000000 |

`vivo.dtb` has an empty `/memory` node (`reg = <0 0 0 0>`) — LK fills it.
The shim must get the real memory size from LK's DTB `/chosen` or use the
safe fixed window above.

`vivo.dtb` `/chosen` bootargs: `sched_enable_hmp=1`.

## 3. Peripherals (DTB addresses)

| block | base / size | notes |
|---|---|---|
| GICv2 (qcom,msm-qgic2) | distributor **`0xb000000`**, CPU iface **`0xb002000`** | from `vivo.dtb`: `interrupt-controller@b000000`; the profile's `0x12400000` is wrong |
| ARM arch timer | `0xb020000` (mem timer), clock `0x124f800` = 19.2 MHz | PPI: phys 18, virt 19 |
| eMMC SDHCI | HC `0x7824900` (0x11c), core `0x7824000` (0x800) | 8-bit, HS200 1.8 V, up to 177.6 MHz; IRQ SPI 0x7b/0x8a |
| USB | ChipIdea HSUSB `0x78d9000` (0x400) | IRQ SPI 0x86/0x8c; phy init seq 74/80, 68/81, 38/82, 33/83 |
| Serial | `0x78b0000` (ttyHSL0, msm-lsuart) | GPIO4 TX / GPIO5 RX, func 2 |
| MDSS MDP | `0x1a00000` (0x90000), VBIF `0x1ac8000` | |
| DSI ctrl | `0x1a98000`, PHY `0x1a98500`, mmss_misc `0x193e000` | command-mode panel |
| I²C-5 (touch) | `0x78b9000`, BAM `0x7884000` | Synaptics 3202 @ `0x20`, IRQ GPIO 0x48/13, reset 0x48/12 |
| I²C-4 (charger) | `0x78b8000` | SMB358 @ `0x57` |
| SPMI | `0x200f000` | PM8916 |
| IMEM restart reason | **`0x0860065c`** | `vivo.dtb`: `qcom,msm-imem@8600000` + `restart_reason@65c` |
| PS_HOLD | **`0x004ab000`** | `vivo.dtb`: `restart@4ab000` (`qcom,pshold`) |

## 4. Display

- Active panel: `qcom,mdss_dsi_nt35510s_fwvga_cmd_tm` —
  "tmnt35510s fwvga command mode dsi panel", project `pd1309f_ex`.
- 480×854 (`0x1e0`×`0x356`), 60 Hz, DSI command mode.
- fb0: `mdssfb_90000`, 32 bpp, stride **1920 bytes**, virtual height 1708
  (double buffer), physical base `0x83000000`.
- Android density 240 dpi.
- DSI on-command sequence for the active panel is present in the DTB
  (`qcom,mdss-dsi-on-command`) — needed if LK does not leave the panel on.

## 5. Storage / filesystem

- eMMC `mmcblk0` ≈ 14.6 GiB; 33 partitions + rpmb.
- `system` = p23 (3 GiB), `userdata` = p33 (~11 GiB), `cache` = p24,
  `persist`, `modem` (vfat), `oem`.
- XNU root plan: journaled HFS+ image written into the **`userdata`**
  partition (p33), mounted read-write. Reference uses `emmcroot=userdata`
  and a GPT; this device's partition table layout must be confirmed from
  the DTB/LK (likely GPT on eMMC).
- `ro.frp.pst = /dev/block/bootdevice/by-name/config`.

## 6. CPU / SMP

- 4× Cortex-A53 (MIDR part 0xd03), ARMv8-A, but Android userland is
  armeabi-v7a only — we supply our own arm64 userland from the IPSW.
- XNU secondary startup: PSCI `CPU_ON` (SMC `0xC4000003`). On MSM8916 the
  stock TZ PSCI implementation is known to have a bug: secondary cores can
  come up in AArch32 unless the initial AArch32→AArch64 SMC state switch was
  performed. Our boot path performs it, so this should be OK; verify at M2.
- Clock freq 19.2 MHz.
- `ro.core_ctl_min_cpu=2`, `max_cpu=4`.

## 7. Reference deltas checklist

| reference file | change needed for this device |
|---|---|
| `shim/start.S` | keep ARM64 header/DTB offset; change framebuffer paint address/size; verify PS_HOLD/IMEM |
| `shim/main.c` | new banner, ramoops address, watchdog base ⚠, SDHCI probe base |
| `shim/sdhci.c` | base `0x7824900`/`0x7824000`; partition scan for userdata |
| `shim/loader.c` | payload magic, physBase `0x90000000`, memSize, `ba->Video` = real fb |
| `pexpert/arm64/MSM8994.h` | new `MSM8916.h` board config |
| `iokit/Kernel/arm/OP2InterruptController.cpp` | GICv2 addresses for MSM8916 |
| `iokit/Kernel/arm/OP2PlatformExpert.cpp` | match this board's identity, publish resources |
| `bsd/dev/op2_emmc.c` | SDHCI base, partition entry for p33 |
| `iokit/Kernel/arm/OP2Framebuffer.cpp` | rewrite for NT35510S / 480×854 / fb @0x83000000 |
| `iokit/Kernel/arm/OP2Digitizer.cpp` | Synaptics RMI4 on I²C-5 |
| `userland/*` | iOS 12.5.7 n56ap binaries from the IPSW (same as reference) |

⚠ = must be validated on hardware before trusting.
