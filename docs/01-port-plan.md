# Port plan — milestones and gates

The reference port's boot chain (LK → shim → XNU → launchd → SpringBoard) is
the template. Each milestone has an exit criterion that must be observed on
hardware before the next one starts. No flashing of modem/persist/boot
partitions; use `fastboot boot` where possible.

## M0 — AArch64 entry + visible shim diagnostics ← current gate

**Question:** does stock MSM8916 LK perform the AArch32→AArch64 SMC switch
for an image with the ARM64 Linux header?

**Experiment:**
1. Build the shim in `shim/` for AArch64 (already derived from the reference).
2. Append `vivo.dtb` at the DTB offset recorded in header word `0x2c`.
3. Package a boot.img v0, page 2048, `kernel_offset = 0x80000`
   (load `0x80080000`), ramdisk at `0x82000000`, tags `0x80000100`.
4. `fastboot boot vivo-m0.img`.

**Exit criterion (binary):** the panel shows the shim's coloured bands at
`0x83000000` (480×854, stride 1920) **and** the ramoops-style buffer at
`0xbff00000` contains the `VIVO-SHIM` banner. If the screen stays black,
either LK did not switch state, the DTB was not passed in x0, or the fb base
is wrong → iterate with a minimal assembly-only paint stub.

**Fallbacks (in order):**
- `lk2nd` (packaged in boot.img) + qhypstub runtime load — verified upstream
  path for MSM8916 with secure boot.
- Replace `hyp` with signed qhypstub (only if firmware secure boot is off —
  do not assume).

## M1 — XNU payload handoff and live kernel log

- Port `tools/mkpayload.py` (payload header `VIVOXNU01`, 8 Mach-O segments,
  ADT, 384-byte `boot_args`).
- Shim locates the payload in the ramdisk via `/chosen linux,initrd-*`,
  relocates segments to `physBase = 0x90000000`, lays down ADT + boot_args,
  jumps to XNU entry.
- Set `ba->Video` to the real fb (`0x83000000`, 480×854, stride 1920, depth
  32) so XNU's serial/fb console has somewhere to write.

**Exit criterion:** kernel log lines appear in the persistent buffer / on the
panel (e.g. `Darwin Kernel Version 18.7.0`), not just the shim banner.

## M2 — MSM8916 platform bring-up in XNU

- Add `ARM64_BOARD_CONFIG_MSM8916` (copy MSM8994 config, change GIC/timer/
  memory constants) in `xnu/pexpert/pexpert/arm64/`.
- `VivoInterruptController` (GICv2) + arch timer PPI 19; validate GIC base
  (`0xf9000000` vs `0x12400000` — hardware check).
- `VivoPlatformExpert` matched to the board identity; publish `IORTC`,
  `IOPlatformUUID`, and the display resources needed by IOKitBSDInit.
- 4-CPU SMP via PSCI CPU_ON; if secondaries come up in AArch32, revisit M0.

**Exit criterion:** kernel reaches BSD init and `launchd` exec without a
platform/interrupt panic; timer tick logs at 10 ms.

## M3 — storage and root filesystem

- Adapt `bsd/dev/op2_emmc.c` → `msm8916_emmc.c`: base `0x7824900`,
  CMD18 multi-block reads, CMD12 abort, retries.
- Build a journaled HFS+ root image from the IPSW's system DMG; write it to
  the `userdata` partition (p33), mount as `/` read-write.
- Install launchd job cache (`xpcd_cache.dylib`) for the daemons, with
  `cs_enforcement_disable=1`, `launchd_unsecure_cache=1`.

**Exit criterion:** `/sbin/launchd` runs as PID 1 and core daemons exec.

## M4 — display, input, console (first frame)

- Framebuffer: adapt `OP2Framebuffer` to MDSS/NT35510S geometry and fb
  `0x83000000`; keep continuous splash alive with a software vsync.
- Digitizer: Synaptics RMI4 3202 on I²C-5 `0x20`, map 480×854 coordinates to
  HID digitizer events; buttons via qpnp_pon.
- USB serial (ChipIdea) as the primary log channel so no adb is needed;
  ramoops as backup.

**Exit criterion:** a visible iOS lock screen; touch input acknowledged.

## M5 — beyond (not in current scope)

Battery/PM8916 fuel gauge, GPU (Adreno 306 / A3xx — the reference's Mesa
stack is A4xx-specific), Wi-Fi (WCNSS), audio, cellular.

## Working rules

- One mechanism-level hypothesis per boot; record the binary readout.
- Back up `boot` before any flash; prefer `fastboot boot`.
- Keep boot args < 255 bytes; always carry the recovery cookie and deadline.
- Every new device constant goes into `shim/vivo.h` (or the board config
  header), never scattered as magic numbers.
