# M0 research: AArch32 LK → AArch64 EL1 on MSM8916

## The problem

- `emmc_appsboot.mbn` is ELF32 ARM (32-bit Little Kernel / aboot).
- The stock `boot.img` loads an ARM32 zImage at `0x80008000`.
- XNU 12.5.7 (`n56ap`) is arm64-only and expects to enter in AArch64 EL1 with
  `x0 = boot_args`.
- Execution state can only change when changing exception level. From
  AArch32 EL1 there is no register write that flips to AArch64.

## How stock MSM8916 firmware already solves it

Qualcomm's boot flow for this SoC (documented by the `msm8916-mainline`
community, notably `qhypstub` and `lk2nd`):

```
PBL → SBL (aarch32) → TZ (aarch64, EL3) → hyp (EL2) → LK (aarch32, EL1)
                                                        │
LK loads a 64-bit kernel image (ARM64 header)          │
        └─ SMC to TZ: "switch EL1 to aarch64" ─────────┘
                     → jump to kernel in AArch64 EL1, x0 = DTB
```

So **the SMC exists in the stock TZ**; LK calls it when the kernel it loaded
looks like an AArch64 Linux image. The image header (Linux arm64 `Image`) is:

| offset | field | our shim |
|---|---|---|
| `0x00` | branch to `_start` | present |
| `0x08` | `text_offset` | `0x80000` |
| `0x10` | `image_size` | 0 |
| `0x18` | flags | 0 |
| `0x2c` | DTB offset from image start | `0x1000` (set by `shim/build.py`) |
| `0x38` | magic `ARM\x64` | present |

The reference shim was built precisely to look like this to LK. Therefore
**M0 does not require replacing the bootloader**: build a boot.img with an
ARM64 shim, `kernel_offset = 0x80000`, and the DTB appended at `0x1000`.

Evidence from the shipped LK (`strings emmc_appsboot.mbn`):

- `DTB offset is incorrect, kernel image does not have appended DTB`
- `Using default #addr_cell_size`, `Could not update chosen node [linux,initrd-start]`
- `qcom,msm-id`, `qcom,board-id`, `qcom,pmic-id` DTB matching

The upstream LK `dev_tree_appended()` has a special case: **a single appended
raw DTB is accepted even when it is not a skales-generated DTB table**, and
is copied to the tags address with `/chosen linux,initrd-*` patched. Our
`vivo.dtb` has matching `qcom,msm-id` (`0xce`, …) and `qcom,board-id`
(`<8 13>`), so the append should work (this is also how the reference does
it). We therefore append the raw DTB, not a QCDT table.

**Remaining uncertainty:** the 0x644d5241 (`ARM\x64`) byte pattern was *not*
found in the LK binary, so we cannot prove from the dump alone that this LK
recognises AArch64 Images and issues the TZ state-switch SMC. M0 measures it.
If the panel stays dark, the fallbacks below apply.

### Known caveat

The stock TZ PSCI implementation has a bug: secondary cores can be brought
up in AArch32 unless the initial state-switch SMC was invoked. Since our
boot path invokes it, SMP should work; verify at M2. `qhypstub` works around
this by forcing TZ to see the state switch (via a stage-2 fault trick) when
booting directly into EL2 — only needed if we abandon the stock path.

## Fallback paths (only if M0 fails)

1. **lk2nd** — a fork of LK packaged *inside a boot.img* (so it works even
   with firmware secure boot). It can abuse missing checks in TZ SCM calls to
   load **qhypstub** at runtime. Then LK+qhypstub can boot aarch64 reliably.
   - Requires a `fastboot flash qhypstub` into lk2nd's virtual partition
     (boot-image only; no real partition flashed).
2. **qhypstub in `hyp`** — drop-in replacement, needs firmware secure boot
   disabled and a signed image. Higher risk: `hyp` runs before fastboot;
   recovery requires EDL. **Do not use unless explicitly approved.**

## What we are explicitly NOT doing

- Not patching/reflashing the phone's `boot`, `hyp`, `tz`, or `aboot`
  partitions for M0 (temporary `fastboot boot` only).
- Not assuming the profile's "AArch64 entry after QSEE elexec" note is
  correct — it is a hypothesis; M0 measures it.

## M0 RESULT — PASSED (2026-11-19)

Timing A/B on hardware proved execution despite the command-mode panel never
repainting:

| image | programmed delay | observed vivo-logo duration |
|---|---|---|
| AArch64 shim (`M0_POWEROFF_SEC=12`) | 12 s | ~13 s |
| ARM32 stub (`poweroff32.S`, 4 s timer) | 4 s | ~5 s |

The logo time tracks our code's timer, so both the AArch32 stage0 and more
importantly the **AArch64 shim execute**. Stock LK does perform the TZ state
switch; no custom bootloader/lk2nd/qhypstub is needed.

Caveats:
- `PS_HOLD = 0` produces a reset into fastboot, not a clean power-off
  (likely a stale IMEM recovery cookie from earlier experiments). The timing
  is still a valid execution proof.
- Framebuffer writes never repaint the command-mode panel, so visual colour
  tests are not a valid readout on this device. Use timing or the USB
  console instead.

## M1 RESULT — PASSED (2026-11-19)

The full payload handoff was proven with a minimal arm64 Mach-O stand-in
(`stage0/fake_kernel.S` + `tools/mkfakekernel.py`) that waits 6 s and then
deasserts PS_HOLD.

Progress-ladder build (2 s console + 3 s FDT + 4 s payload + 5 s loader entry
+ 6 s fake-kernel timer) produced a **~20 s vivo-logo duration** on hardware,
matching the ladder exactly. This confirms, in order:

1. payload detection (embedded in the kernel blob at `0x80080000+0x40000`),
2. Mach-O segment relocation to PA `0x90000000`,
3. ADT placement and `boot_args` construction,
4. jump into the payload and execution of the fake kernel.

Bugs found and fixed on the way:

- `mkpayload.py` wrote a 9-byte `"VIVOXNU01"` into an 8-byte field, so the
  shim never matched the magic. Now `"VIVOXNU1"`.
- LK does not leave the boot.img ramdisk at the header address on this device,
  so the payload now travels inside the kernel blob (which LK demonstrably
  loads) instead of relying on the ramdisk.
- `mkfakekernel.py` mapped the Mach-O segment from file offset 0 but did not
  include the header/load commands, so the loader copied the Mach-O header to
  the entry point. `__TEXT` now maps the whole file and the entry points at
  the code (`VMADDR + 0x184`).

Next gate: M2 — a real `xnu-4903.270.47` kernel Mach-O for
`ARM64_BOARD_CONFIG_MSM8916`.

## M0 experiment checklist

- [ ] Build AArch64 shim from `shim/` with `aarch64-linux-gnu-gcc` or Xcode
      clang `--target=aarch64-linux-gnu` (`-nostdlib -ffreestanding`).
- [ ] Verify header words at `0x08` (`0x80000`) and `0x2c` (DTB offset),
      magic at `0x38` (`ARM\x64`).
- [ ] Append `vivo.dtb` at the declared offset, pad to 4 KiB.
- [ ] Package boot.img v0: page 2048, kernel addr `0x80080000`, ramdisk
      `0x82000000`, tags `0x80000100`, board name optional.
- [ ] `fastboot boot` the image (device in fastboot via Power+VolDown).
- [ ] Observe: panel bands at `0x83000000` (480×854, 1920 stride) and/or
      banner in the persistent buffer at `0xbff00000`.
- [ ] If black screen: first test a *minimal* assembly stub that only paints
      the fb, to separate "no state switch" from "loader/DTB bug".

## Sources

- `https://github.com/msm8916-mainline/qhypstub` (README + commit log),
  especially the SMC state-switch discussion and the PSCI caveat.
- `https://github.com/msm8916-mainline/lk2nd` (boot.img-packaged LK with
  qhypstub runtime loading).
- Reference port `docs/HOW-IT-BOOTS.md` for the shim → XNU handoff contract.
