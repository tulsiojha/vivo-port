# MSM8916 kernel changes (on top of Veer's `msm8994` branch)

All XNU work is in `xnu/` on branch `msm8916`, derived directly from
`Veerhooda/xnu` (`msm8994`). Only device-specific deltas are listed.

## Board config

- `pexpert/pexpert/arm64/MSM8916.h` — new config:
  - GICD `0xb000000`, GICC `0xb002000` (from `vivo.dtb`)
  - vtimer INTID 19, ptimer 18, 19.2 MHz
  - SDHCI `0x7824900`/`0x7824000`
  - fb `0x83000000`, 480×854, stride 1920
  - kernel window `0x90000000` + 768 MiB
  - ramoops `0xbff00000`, panic log `0xbfe00000`
  - aliases the OP2 GIC/timer globals so Veer's generic ADT mapping code works
- `pexpert/pexpert/arm64/board_config.h` — added `ARM64_BOARD_CONFIG_MSM8916`
  with 4 CPUs (4× Cortex-A53).
- `pexpert/pexpert/arm64/Makefile` — export the new header.

## Platform / interrupt controller

- `iokit/Kernel/arm/VivoInterruptController.cpp/.h` — Veer's OP2 GICv2
  controller re-targeted to the MSM8916 board guard; registers under both
  `gic` and `vivo-gic`.
- `iokit/Kernel/arm/VivoPlatformExpert.cpp` — Veer's OP2 platform expert
  re-targeted: new IOPlatformUUID namespace (`VIVO-iOS-uid-v0`), Vivo serial,
  publishes `IORTC` + UUID, creates CPU and `/arm-io` nubs. Keeps the N56AP
  identity so the iOS 12.5.7 userland matches.
- `iokit/KernelConfigTables.cpp` — added an MSM8916 block registering
  `VivoPlatformExpert`, `OP2CPU`, `AppleKeyStore`, `IOWatchdog`,
  `IOCoreSurfaceRoot`, and `AppleCLCD` for `disp0`/`vivo,display`.
- `iokit/conf/files.arm64` — added the two new sources.

## Reused Veer code (guards widened, no logic change)

- `pexpert/arm/pe_identify_machine.c` — declares the GIC globals for both
  board classes; maps IMEM/PS_HOLD/WDT to the Vivo addresses when built for
  MSM8916; matches `vivo-io`/`msm8916-io`.
- `osfmk/arm64/machine_routines.c` — Veer's panic reset enabled for MSM8916
  with PS_HOLD `0x004ab000`.
- `osfmk/prng/prng_random.c` — Veer's PRNG bootstrap enabled for MSM8916.
- `iokit/Kernel/arm/OP2CPU.cpp`, `OP2KeyStore.cpp` — guards widened so the
  CPU and key-store stubs build for MSM8916.

## Ported since this file was written

- **eMMC** — `bsd/dev/op2_emmc.c` drives SDHCI `0x7824900` (CMD18 multi-block,
  CMD12 abort, retries) and mounts the journaled HFS+ root on the `system`
  partition. See `docs/01-port-plan.md`, M3. **ADMA2 is implemented but opt-in**
  (`op2_emmc_dma=1`); with it on, multi-block PIO commands drop 15,893 → 7 and
  reads run ~2.8× faster. The self-test compares DMA against PIO byte for byte
  and falls back automatically.
- **Display** — `iokit/Kernel/arm/OP2Framebuffer.cpp` is retargeted to the
  MDSS 480×854 panel at `0x83000000` and copies a 1242×2208 client surface
  down to it. M4 depends on this and it works.
- **I²C** — `iokit/Kernel/arm/OP2I2C.cpp` is up on the QUP blocks.
- **Digitizer** — Synaptics S3202 (RMI4, I²C-5 `0x20`) delivers real touches and
  the Home Screen responds to a finger, including page swipes. The queue is
  proven drained by backboardd (`head == tail`, 0 drops). Full detail, and the
  LDO6 trap that made it look broken for a whole session, in
  `docs/03-touch-bringup.md`.

## Two traps worth remembering

- **`op2fb_hz`** defaulted to 60 while its own comment said 15. At 60 Hz the
  1242×2208 → 480×854 downscale runs every 16.6 ms and overwrites the splash;
  it also cost ~200 s of boot time. Now 15, which took handover from t≈315 s
  to t≈116 s.
- **The panel downscale point-samples** (`dst_row[x] = src_row[x*sw/fw]`), so at
  2.59× only one source pixel in ~6.7 survives and the UI looks soft. A 2×2 box
  average is available behind `op2fb_box=1`. Bilinear is deliberately excluded:
  `op2_blend_pixel()` exists but is `__unused` — "the per-frame CPU path must
  not blend".

- **USB console inside XNU** — `bsd/dev/op2_usb_ci.c`, installed from
  `PE_init_iokit()`, piggybacks on the shim's ChipIdea enumeration and streams
  `kprintf` live in boot 1. It works for tens of kilobytes and then the link
  dies for good, because nothing services EP0 after handoff. Status, the three
  faults it cost, and the options for making it permanent are in
  `docs/06-live-console.md`.

## Not yet ported

GPU (A306 vs A430) and battery/fuel gauge. Each needs hardware feedback before
it is worth writing.
