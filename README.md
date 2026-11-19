# iOS 12 on vivo Y21L (MSM8916) — clean port

Goal: boot Apple's open-source XNU (`xnu-4903.270.47`, iOS 12.5.7 generation,
from the iPhone 6 Plus IPSW in this directory) on the **vivo Y21L / PD1309F_EX**
using [Veerhooda/iOS](https://github.com/Veerhooda/iOS) as the reference
implementation. The reference runs the same iOS build on a OnePlus 2 (MSM8994);
this port re-targets it to the MSM8916.

This is a fresh tree. Only these inputs are used:

- `device-info/` — `vivo-y21l-profile.md`, `getprop.txt`, stock `boot.img`,
  `emmc_appsboot.mbn`, OEM zips
- `vivo.dtb` — device tree extracted from the device
- `iPhone_5.5_12.5.7_16H81_Restore.ipsw` — the exact IPSW the reference uses
- `shim/`, `tools/`, `xnu/` — copies of the reference trees, adapted here
  (`xnu/` is on a new `msm8916` branch; do not push it to Apple's OSS remote)

## Scope (current)

Foundation first:

1. **M0** — prove AArch64 entry from the stock 32-bit LK and get a boot shim
   printing diagnostics to a visible channel.
2. **M1** — load the XNU Mach-O, build ADT + `boot_args`, jump to XNU, get a
   live kernel log (ramoops / USB serial / framebuffer).
3. **M2** — MSM8916 board config, GICv2 + arch timer, platform expert.
4. **M3** — eMMC/SDHCI driver, HFS+ root on `userdata`, launchd.
5. Later: framebuffer console, touch/buttons, Battery, GPU (Adreno 306),
   Wi-Fi, etc.

See [`docs/01-port-plan.md`](docs/01-port-plan.md) for details and
[`docs/02-aarch64-entry.md`](docs/02-aarch64-entry.md) for the M0 gate.

## Hardware at a glance

| | Reference (OnePlus 2) | This device (vivo Y21L) |
|---|---|---|
| SoC | MSM8994, 4×A53 + 4×A57 | MSM8916, 4×A53 |
| RAM | ~4 GiB, physBase `0x10200000` | ~1 GiB @ `0x80000000`, plan physBase `0x90000000` |
| Boot | 64-bit LK, x0=DTB | **32-bit ARM LK**, SMC state switch needed |
| Boot.img | v0, kernel @ `0x00080000`, page 4096 | v0, kernel @ `0x80008000`, page **2048** |
| eMMC | SDHCI @ `0xf9824900` | SDHCI @ `0x7824900` |
| Display | MDP5 1080×1920, fb @ `0x03401000` | MDSS NT35510S 480×854, fb @ `0x83000000` |
| GPU | Adreno 430 (A4xx) | Adreno 306 (A3xx) |
| Touch | Synaptics S3320, I²C-4 `0x20` | Synaptics RMI4/3202, I²C-5 `0x20` |
| UART | PL011 (ramoops console) | msm-lsuart `0x78b0000` (no connector?) |
| USB | DWC3 | ChipIdea HSUSB @ `0x78d9000` |

Full constants: [`docs/00-device-analysis.md`](docs/00-device-analysis.md).

## Safety

- TWRP is installed; keep a recovery cookie armed and a software deadline in
  every test image.
- Prefer `fastboot boot` (temporary) over flashing. If a given LK requires
  flashing the `boot` partition, back it up first and restore from TWRP.
- Never touch modem/persist/frp partitions.

## Current status

**M0 PASSED (2026-11-19).** A/B timing on hardware proved the AArch64 shim
executes (12 s programmed → ~13 s logo; ARM32 stub 4 s → ~5 s logo). Stock LK
handles the state switch; no custom bootloader needed. The command-mode panel
never repaints, so colour-based readouts are invalid — use timing or the USB
serial console.

**M1 PASSED (2026-11-19).** A fake arm64 Mach-O payload (6 s timer → PS_HOLD)
was loaded through the full handoff: payload detection, segment relocation to
PA `0x90000000`, ADT/boot_args construction, and jump. The progress ladder
produced the predicted ~20 s logo duration on hardware.

Next: M2 — a real `xnu-4903.270.47` kernel Mach-O for
`ARM64_BOARD_CONFIG_MSM8916`.
