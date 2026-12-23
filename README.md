# Native iOS 12.5.7 on the vivo Y21L — Qualcomm MSM8916 / Adreno 306

A from-scratch port of Apple's open-source **XNU** kernel to the **vivo Y21L
(PD1309F_EX)**, a Qualcomm **MSM8916** handset with an **Adreno 306** GPU, running
a real **iOS 12.5.7 (16H81)** userspace.

**The port boots to the iOS home screen.** That was achieved with CPU
compositing, before any GPU rendering. GPU acceleration is a *separate*
milestone — it is the path to the wallpaper and to animations, not the path to a
first frame. Read §7 and §12 before reading any GPU claim in this file.

> **Naming.** Source files in `xnu/` are prefixed `OP2` (OnePlus 2). That is a
> historical naming convention inherited from the reference port
> ([Veerhooda/iOS](https://github.com/Veerhooda/iOS)), which targets an MSM8994 /
> Adreno 430 device. The prefix does **not** indicate which silicon a file drives.
> `OP2GPU.cpp` is the legacy MSM8994 / Adreno 430 driver and is preserved
> untouched. `OP2GPU8916.cpp` is this device. See §17.

---

## 1. Project overview

This repository is the host-side half of the port: build scripts, the ARM64
shim that bridges the stock 32-bit bootloader to an arm64 Mach-O, the rootfs
image builder, the diagnostic runners, and the engineering documentation. The
kernel itself lives in a **nested git repository** at `xnu/` on branch
`msm8916`.

The work is documented as a forensic log rather than a tutorial, because almost
every conclusion here was reached by falsifying a plausible alternative first.
Where a claim was retracted, the retraction is kept — see `docs/11` §7, which is
the primary evidence record.

## 2. Project objectives

1. Boot an unmodified-generation XNU on non-Apple ARM64 silicon.
2. Reach a real iOS userspace: `launchd` as PID 1, SpringBoard, backboardd.
3. Drive the panel and get the home screen on screen.
4. Bring up the Adreno 306 enough to render a **wallpaper** and **animations**
   on the GPU instead of the CPU.
5. Approach Metal compatibility incrementally, with each stage verified
   independently on hardware.

Objectives 1–3 are met. Objective 4 is in progress. Objective 5 is not started
beyond the contract analysis in `docs/11`.

## 3. Target hardware specifications

| | |
|---|---|
| Device | vivo Y21L, model **PD1309F_EX** |
| SoC | Qualcomm **MSM8916** (Snapdragon 410 class) |
| CPU | 4 × **Cortex-A53**, arm64 (AArch64), booted with `cpus=2` |
| RAM | ~1 GiB at physical base `0x80000000`; port maps from `0x90000000` |
| GPU | **Adreno 306** (a3xx family, `kgsl-3d0@01c00000`) |
| Display panel | **480 × 854** physical, NT35510S, MDSS DSI command mode |
| SpringBoard surface | **1242 × 2208**, BGRA, bytes-per-row 5120 |
| Storage | eMMC via Qualcomm SDHCI, root filesystem HFS+ |
| Touch | Synaptics RMI4 / 3202 on BLSP I²C-5, address `0x20` |
| USB | ChipIdea HSUSB @ `0x78d9000` (the shim's console) |
| Bootloader | **32-bit ARM LK**, hands off to an AArch64 payload |

Full register constants: [`docs/00-device-analysis.md`](docs/00-device-analysis.md).

## 4. Software and kernel versions

| Component | Version |
|---|---|
| XNU | `xnu-4903.270.47` (Apple OSS, iOS 12 generation) |
| iOS userspace | **12.5.7**, build **16H81** (`iPhone_5.5_12.5.7_16H81_Restore.ipsw`) |
| Root filesystem | HFS+ on the eMMC `system` partition |
| Kernel config | `DEVELOPMENT`, `ARM64`, machine `MSM8916` |
| Board config | `ARM64_BOARD_CONFIG_MSM8916` |
| Host toolchain | Apple clang from the 10.14 SDK, plus `aarch64-linux-gnu-ld` for the shim |

The IPSW is used as a **source of userspace binaries and the dyld shared
cache**, not as a bootable image. Nothing Apple-signed is modified.

## 5. Architecture overview

```
 stock 32-bit LK / XBL
        │  (SMC state switch, x0 = DTB)
        ▼
 shim/  ── AArch64 entry, USB console, ramoops replay, ADT + boot_args
        │
        ▼
 xnu/   ── Mach + BSD, platform expert, GICv2, arch timer
        │
        ├── bsd/dev/op2_emmc.c        eMMC block device
        ├── bsd/op2_hfs/              HFS+ root
        ├── iokit/.../OP2Framebuffer  MDSS scanout + compositor copy
        ├── iokit/.../OP2Surface      client surface tracking
        ├── iokit/.../OP2Digitizer    touch + consumer HID
        └── iokit/.../OP2GPU8916      Adreno 306 (see §9–§11)
        │
        ▼
 iOS 12.5.7 userspace: launchd → SpringBoard → backboardd
```

The GPU driver is an **in-kernel KMD**. There is no Vulkan, no Turnip and no
DRM user client in the MSM8916 path — see §11.

## 6. Boot process

1. **LK** validates and loads the boot image. This device's bootloader is 32-bit
   ARM and refuses `fastboot boot` while locked, so images go through the **boot
   partition** and are triggered with `fastboot reboot`.
2. **shim** runs as AArch64, brings up the ChipIdea core (the PHY is already
   configured by XBL — see `docs/06-live-console.md`), optionally exposes a
   CDC-ACM console, replays the previous boot's ramoops ring, then builds the
   ADT and `boot_args` and jumps.
3. **XNU** initialises MMU (4 KB granule), GICv2, the arch virtual timer, the
   platform expert, and secondary cores through the SCM boot-address call (PSCI
   is not usable on this firmware).
4. **BSD init** mounts HFS+ from eMMC and execs `/sbin/launchd` as PID 1.
5. **SpringBoard** starts, allocates a 1242 × 2208 surface, and presents.

Every test image carries a **software deadline** (`op2_deadline` / `op2_maxboot`
in the boot arguments). It is the only reliable watchdog on this device.

## 7. Current boot and userspace status

**The port reaches the iOS home screen.** Evidence: a capture long enough to see
it (`swap=120 begin=120 end_ok=120`, `presents=143`, `shown=5`, a full-width
1242 × 2208 surface), confirmed visually on the panel.

**The home screen has no wallpaper** — it is icons on black. That is expected:
SpringBoard's wallpaper layer is a GPU-composited layer, and the GPU is not yet
producing per-fragment output. It is not a regression and not a display bug.

Two status distinctions that this project had to learn the hard way:

- A **content bounding box** cannot distinguish "the boot logo" from "a home
  screen whose icons sit on black". Black counts as zero. An earlier version of
  this README claimed userland "draws only the boot logo and then stops"; that
  was a measurement artefact, and the correction is kept in `docs/08-gpu-plan.md`.
- The `booted to homescreen: N` counter in older captures is **an instrument
  that has never produced a value**, not a measurement of zero (`docs/11` §7.26).

## 8. Display implementation

The current display path is **CPU compositing plus a framebuffer copy**, and it
needs no GPU rendering:

- SpringBoard allocates a **1242 × 2208** BGRA surface (bytes-per-row 5120) at a
  physical address the driver learns from the surface's own geometry.
- On every present the driver copies that surface over the **480 × 854** scanout
  buffer (`fSurface`, pitch 1920, BGRA) with CPU downsampling.
- The scanout buffer is what the panel shows; `direct=` flips are a different,
  unimplemented path.

During **GPU** boots the panel instead shows this port's own diagnostic output,
because those draws own the scanout. That is expected behaviour, not a
regression, and it is why a GPU capture and a UI capture look different.

## 9. Adreno 306 GPU architecture

The A306 is an **a3xx-generation** core, and several things that are true of
newer Adreno parts are simply absent:

| | Adreno 740 (reference stack) | Adreno 306 (this device) |
|---|---|---|
| Power management | GMU firmware, signed | **no GMU at all** — RBBM/CP driven directly |
| CP firmware | `a740_sqe.fw`, `gmu_gen70200.bin` | **`a300_pm4.fw` + `a300_pfp.fw`** |
| IOMMU | Arm SMMU-v2, per-instance page tables | **Qualcomm IOMMU**, `gfx_iommu`, secure id 18 |
| Command stream | a6xx/a7xx PM4 | **a3xx PM4** |
| Vulkan | Turnip has an a6xx+ backend | **Turnip has no a3xx backend** |

Consequence, and it is load-bearing for the whole GPU plan: **an A306
implementation cannot adopt the A740 Metal→Vulkan→Turnip architecture**, because
the Vulkan backend does not exist for this generation. The A306 path is a direct
NIR → IR3 implementation against a native KMD.

Register and bitfield truth comes from this device's own sources — `vivo.dtb`,
the MSM8916 GCC clock driver, and Mesa/freedreno's `a3xx.xml` — not from an
A330, A430, A640 or A740 driver. See `docs/08-gpu-plan.md`.

## 10. GPU driver implementation

`xnu/iokit/Kernel/arm/OP2GPU8916.cpp` is the native KMD. Its stages:

- **Power and clocks** — GDSC power domain (`gdsc@185901c`), GCC oxili branch
  clocks and `gfx3d_clk_src` parents. On MSM8916 the clock tree is **GCC**, and
  there is no RPM GPU clock vote; none of the MSM8994 addresses transfer.
- **Identification** — reads the chip-id and revision registers from
  `kgsl-3d0@01c00000`.
- **CP bring-up** — ME held halted, VBIF/RBBM/CP programmed from mainline
  `a3xx_hw_init()`'s a306 branches, both microcodes loaded and **verified by
  reading the micro-engine's RAM back**.
- **Ring and submission** — a circular command ring, `CP_MEM_WRITE` fences, and
  a "control draw" harness that submits a bounded draw and then reads the
  destination back on the CPU.
- **Programs** — a small table of hand-encoded IR3 fragment programs
  (`kOp2FsProgs[]`), each 10 dwords (`A306_INSTRLEN` = 5), written into a page
  the bind names.
- **Texture** — a synthetic 64 × 4 RGBA8 page whose texel `(x,y)` encodes itself
  as `0xff80yyxx`, plus a sampler and descriptor.

The soft reset that `a3xx_recover()` performs is **not** done: silicon showed it
kills the boot at that instruction, and it was never needed because the ME
already reads halted.

## 11. Metal integration approach

Metal is **not** claimed. The approach is to establish the driver contract from
this device's own binaries before writing any of it — `docs/11` decodes the
`Metal.framework` → `IOAcceleratorES` binding, the `AGXMetalA8` bundle, and the
QuartzCore/SpringBoardFoundation surface contract out of the dyld shared cache.

The intended stack, once the hardware stages below it are real:

```
 Metal.framework
      ↓  (driver ABI, decoded from the cache)
 custom Metal driver implementation
      ↓
 NIR → IR3 shader compilation
      ↓
 native XNU Adreno 306 KMD   (OP2GPU8916.cpp)
      ↓
 Adreno 306
```

There is no Vulkan layer and no Turnip, for the reason in §9. **No Metal
application has been run against this driver**, and nothing in this repository
should be read as claiming Metal compatibility.

## 12. Verified GPU milestones

Read the **verification** column, not the source column. A driver function
existing proves nothing; only a measured dword from a retiring draw does.

| # | milestone | experiment | verification (measured) | state |
|---|---|---|---|---|
| G1 | GPU power domain + clocks on | early bring-up | identification registers readable, clocks stable | **verified** |
| G2 | Hardware identification | early bring-up | chip-id / revision read from `kgsl-3d0` | **verified** |
| G3 | `a300_pm4` + `a300_pfp` loaded | Stage B | micro-engine RAM read back, word-for-word | **verified** |
| G4 | Ring + CP submission | ring bring-up | `fences 4/4`, tail packets returned | **verified** |
| G5 | Controlled 64 × 64 draw | **b670** | `ok 1 fences 4/4 changed 4096/4096` | **verified** |
| G6 | Fragment program selectable per draw | **b671** | client quad ran the program in the page its bind **named** (`0x40404040`), not the one written elsewhere | **verified** |
| G7 | Synthetic texture fetch, constant UV | **b672** | `0xff800009` and `0xff800223` observed exactly, `4096/4096` uniform, `fences 4/4` ×132 | **verified** |
| G8 | Per-fragment coordinate delivery | **b673 / b674** | `0x40800000`, `1 distinct in 4096` — one register reads ≈ 0.5 and two read 0 | **negative result, name withdrawn (b678)** |
| G8a | SRC1's regid selects the GPR | **b678** | `0xa0400000`: `B = 0x00`, `R = 0x40`, both read r1 — they differ, so the field is ignored | **negative result** |
| G8b | cat1's source field selects the GPR | **b679** | fo12 = fo11's fields through `mov.f32f32`, booted twice. Form field 53:54 **works** (`A=0xb0` in 4096/4096 from the immediate mov); the GPR sub-field is **not measurable** by a bit copy -- every dword pairs `B==R` at the 0x00 rail, and no scale helps a register holding zero | **`invalid_cat1_zero_rail`** -- instrument, not answer |
| G8c | Is the second value in the box PLACED? | **b680** | b678's cycle restored entry for entry; histogram prints the **bounding box** per slot. 10 joined band boxes, every one `1 distinct in 4096`, every bbox `r0-63/c0-63` — the b679 second value was the cycle/arm change, not the fragment; §7.226 stands | **`pass_box_flat`** |
| G8d | Does the IJ interpolator deliver the coordinate? | **b681** | `IJ_PERSP_CENTER` + `IJPERSPCENTERREGID=r1.x` written on the band; witness on every draw `clip 0x01bb1000 hlsq3 0x3f3f3f04`. All 10 boxes still `1 distinct in 4096`, but the dword **moved**: R 0x40 → 0x00 (fo6 `0x40000000` … fo11 `0xa0000000`) — fields honoured, value still per-draw constant | **`pass_ij_flat_moved`** — next lever: VS-side position export |
| G8e | Which of b681's two fields moved the slot? | **b682** | `IJ_PERSP_CENTER` kept, `HLSQ_CONTROL_3` regid reverted to `0x3f3f3f3f`; witness `clip 0x01bb1000 hlsq3 0x3f3f3f3f` on every draw. All 10 boxes still `1 distinct in 4096` at b681's dwords (R = 0x00) — the enable bit alone is the actor, the regid is not | **`pass_clip_only_moved`** |
| G8f | Does the viewport transform feed the interpolator? | **b683** | `gOP2B676` back on (real viewport, NDC vertices) + b681's IJ pair; witness `clip 0x018b1000 hlsq3 0x3f3f3f04`. 8 joined boxes still `1 distinct in 4096`, R = 0x00 — the transform does not change the flat zero | **`pass_ij_flat_moved`** |
| G8g | Is the FRAGCOORD destination the lever? | **b684** | `HLSQ_CONTROL_1` `0x02000100` → `0x02040100` (XY regid 0 → 4 = r1.x), clip `0x018b1000` → `0x018b0000`, hlsq3 `0x3f3f3f04` → `0x3f3f3f3f`; witness `b684 FRAGCOORD band WxH hlsq1 0x02040100 ... clip 0x018b0000 hlsq3 0x3f3f3f3f` on every draw. 8 joined boxes `1 distinct in 4096`, dword **`0x40404040 / 0x60404040 / 0x70404040 / 0xa0404040`** (B = G = R = 0x40, A = marker) — the value MOVED from the baseline but is still flat: the destination is honoured, a per-fragment coordinate still does not arrive | **`pass_fragcoord_flat_moved`** |
| G8h | Does the IJ pair deliver the interpolated position once the FRAGCOORD destination is r1.x? | **b685** | b681's IJ pair on top of b684: clip `0x018b0000` → `0x018b1000` (bit 12 `IJ_PERSP_CENTER`), hlsq3 `0x3f3f3f3f` → `0x3f3f3f04` (`IJPERSPCENTERREGID` = r1.x), hlsq1 `0x02040100` unchanged; witness `b685 FRAGCOORD R1X+IJ band WxH hlsq1 0x02040100 ... clip 0x018b1000 hlsq3 0x3f3f3f04` on every draw. Flashed 2026-12-19: capture 985,497 B, 10 joined boxes all `1 distinct in 4096` — pre-handoff 8 boxes `0x40004040 / 0x60004040 / 0x70004040 / 0xa0004040` (R 0x00, G=B 0x40), post-handoff 2 boxes `0x40000000 / 0x60000000` (all zero); §7.245 | **`pass_fragcoord_flat_moved`** — the IJ pair zeroes the R slot (0x40 → 0x00) and leaves G/B at 0x40; no ramp, no per-fragment coordinate |
| G8i | Does the band's sampler return the CLIENT'S SURFACE at a scanned non-zero texel? (wallpaper path) | **b686** | `A306_BAND_SUBJECT_SURF` 0 → **1** (the client's surface as `mip[0]`; `d[1] = (W<<14)\|H`, `d[2] = (Pitch<<12)\|INDX(1)`, `mb[0] = gOP2TexSurfPhys`), band program **fo1** (`kIr3SamTex`, UV = `c0.xy`, words `0x00000000 0x20244004`), probes scanned below row 512 for the first non-zero dword → UV = texel centre, histogram gate `+ gOP2BandTex != 0U`; witness `b686 SURFSAMPLE band WxH prog … op 0x00000000 0x20244004 surf 0x… probe N texel TX,TY uv 0x… 0x… pred 0x… scan S`. Flashed 2026-12-19: capture 1,000,413 B, 10 witnesses all `fo1 op 0x00000000 0x20244004`; **8 boxes on `0x978f1000` `0x40404040` x4096** (= the CPU-read texel at the scanned `(0,512)/(0,1077)/(0,1642)`), 2 on `0x978f2000` `0x00000000` (scan 0, degenerate); the two surfaces differ in content and the boxes differ with them. Three scanned texels hold the same dword, so the UV is not discriminated. One `b587` line console-corrupted → verdict of record now refuses `invalid_pairing` (fixtures 25/19 `RESULT: PASS`); reading taken directly from the lines; §7.247 | **`surf_sampled`** — the band's fo1 fetches the CLIENT'S SURFACE (descriptor subject + texel return proven; per-texel UV selection not) |
| G8j | Do distinct probe texels discriminate the UV? | **b687** | probes 1/2 prefer a texel whose dword differs from probe 0's (b686 fallback kept), witness gains `distinct N`, identity `b687 UVDISTINCT`. 27 fixtures / 21 distinct / PASS; images `8975a1f2…` / `ea7b9415…`. Attempt 1: boot 2 flash failed `e00002ed` (wedged LK fastboot); attempt 2: `gpu_band_refused` (pipe hung at first band draw); attempt 3: 311,750 B, 8 witnesses all `fo1`, `scan 1 distinct 0`, 8 boxes `0x40404040 x4096` — the client surface below row 512 is a uniform field; §7.248 | **`uv_not_discriminated`** — the surface is uniform, so the UV still cannot be told from a fixed texel |
| G8k | Can driver-written marker texels discriminate the UV on the client's surface? | **b688** | driver writes `0x5a5a5a5a` at `(300, y0+400)` in probe 2's third and `0xa5a5a5a5` at `(300, y0+400)` in probe 3's third (rows ≥ 512, cleaned with `op2_flush_dcache`), probe 1 keeps `0x40404040`; witness/identity `b688 UVDMARK`; 29 fixtures / 22 distinct / PASS; images `2850d82d…` / `711e6551…`. Flashed 2026-12-19: 260,789 B, 0 refused, 40 `fences 4/4`, 8 band draws `landed 4 changed 4096/4096`, 8 witnesses all `fo1` with `surf == tgt 0x95a7a000`: probe 1 `(0,512)` pred `0x40404040` → 3 boxes `0x40404040`; probe 2 `(300,1477)` pred `0x5a5a5a5a` → 2 boxes `0x5a5a5a5a`; probe 3 `(300,2042)` pred `0xa5a5a5a5` → 3 boxes `0xa5a5a5a5`; §7.249 | **`uv_honoured`** — three UVs returned three different surface texels (two of them driver-only markers): the UV selects the texel |
| G8l | Can a scissored constant-UV draw place its texel in its own columns? (strip ramp) | **b689** | strip `k = drawN % 4`; screen scissor `scx = 16*k`, `scw = 16`; UV table = texel centres of `(0,512)`, `(300,1477)`, `(300,2042)`, `(600,512)` with predictions `0x40404040` / `0x5a5a5a5a` / `0xa5a5a5a5` / `0xc3c3c3c3` (b689 writes MARK3 at `(600,512)`, same row as strip 0, different column); witness `b689 STRIPRAMP band … strip %u scx %u scw %u texel %u,%u uv … pred …`; 30 fixtures / 23 distinct / PASS; images `5ef494ad…` / `6f838d70…`. Flashed 2026-12-19: 983,453 B, 0 refused, 10 band draws `changed 1024/4096`, bbox exactly `c=16k..16k+15`: strip 0 `(0,512)` → `0x00000000` (the surface's own dword in this boot — `was 0x00000000` at the markers), strip 1 `(300,1477)` → `0x5a5a5a5a` ✓, strip 2 `(300,2042)` → `0x5a5a5a5a` ✗, strip 3 `(600,512)` → `0x5a5a5a5a` ✗ (both passes); controls all `0x5a5a5a5a` on `0x95a66000`, `0xff800000` / `0x00000000` on `0x95a79000`; §7.250 | **`strip_wrong`** — scissor placement works and strips 0–1 honour their UV, but strips 2–3 repeat strip 1's texel; ramp not built |
| G8m | Does b689's strip failure follow the strip position or the texel? (permutation test) | **b690** | same strips, scissor (`scx = 16*k`, `scw = 16`) and fo1; strip→texel table PERMUTED: strip 0 `(300,2042)` `0xa5a5a5a5`, strip 1 `(600,512)` `0xc3c3c3c3`, strip 2 `(0,512)` `0xd8d8d8d8`, strip 3 `(300,1477)` `0x5a5a5a5a`; adds MARK0 `0xd8d8d8d8` at `(0,512)` so probe 1's scan stops there and every prediction is a driver-written marker; witness `b690 PERMUTE band …`; 31 fixtures / 24 distinct / PASS; images `40f87fb6…` / `a6011b6e…`; §7.251 | **built, not yet flashed** — prediction: `strip_ramp`, or `strip_permute_positional` (H1: strips 0–1 right, 2–3 repeat `0xc3c3c3c3`), or `strip_permute_texel` (H2: strips 2–3 right, 0–1 fail) |
| G8n | Is the stale read in the constant block the FS read? (echo) | **b691** | fo13 `kIr3CopyConst` (`mov r0 <- c0`) as the band program, strips/scissor/UV table unchanged from b690; 37 fixtures / 25 distinct / PASS; 10 draws over boot 1 ramoops + boot 2 live; draws 3–4 of a pass echo strip 1's block `0xff803b7b`; §7.254 | **`echo_stale_positional`** — the stale read is in the CONSTANT BLOCK the FS read |
| G8o | Was the CPU constant page stale when the FS read the wrong block? | **b692** | the page readback is fresh while the FS's read is stale — the write lands, the block's **delivery** is stale; §7.256 | **`page_fresh_echo_stale`** |
| G8p | Is the stale block address-keyed? (address rotation) | **b693** | per-strip slots at rotated block addresses deliver fresh; run 2 refused `invalid_page_line` (slot base collided with the texture descriptor table); §7.259 | **`rot_own`** — the stale block was ADDRESS-KEYED |
| G8q | Does the rotated-block sampler read each strip's own texel? | **b694** | sampler fo1 + block rotation, each strip its own texel, `changed 1024/4096` per draw, 4/4 fences, four correct samples + scissor placement; §7.261 | **`strip_ramp`** — four-strip IOSurface composition **verified** (permanent regression) |
| G8r | The register footprint: fd3 derives it from the program, this driver wrote 1 | **b695** | `FULLREGFOOTPRINT` 4 breaks the flat box into a 3-valued box (modal `0x40`, rails `0x00`/`0xff` ×112/144); §7.263 | **`partial_fragcoord_unplaced`** |
| G8s | Read-order probe (fo14) and the per-row histogram of the minority | **b696** | the rail follows the **B output channel** (r0.x), not the slot; the minority map is fixed by BAND HEIGHT (512 → 112/144, 256 → 119/153), 4-periodic rows, rail union = 64/68 quads equal parity; §7.265 | **`pass_order_channel_shape_uniform`** — class `uniform`, not a scatter |
| G8t | Fragment-output isolation: constant-B probe (fo15) and colour-swap probe (fo16) | **b697** | boot read the FRAGCOORD input in its `0x80` state; probes' boxes well-formed, absolute reference criterion refused the boot; §7.267 | **`partial_reference_changed`** |
| G8u | Constant-B probe with an unimpeachable constant (fo17, 0.75 → `0xbf`) | **b698** | references read `0xbf` (fo17's own immediate); a garbled console line makes the verdict of record `invalid_no_rowhist`; §7.269 | **`invalid_no_rowhist`** — harness refusal |
| G8v | Constant-B probe, third constant (fo18, 0.6 → `0x99`) | **b699** | references follow the band's constant-B immediate (`0x99`), fo18 flat `0x50404099`; §7.271 | **`pass_constb_flat_ref_follows_swap_xrail_map_same`** |
| G8w | Which state is the slot read from? Constant reset (fo19, B,G,R ← c0.x = 1/1242 → `0x00`) | **b700** | fo19 flat `0x78000000` ×4096; references read `0x40000000`/`0x60000000` (R/G `0x00`) — slot-0 byte = fo19's B **output**, not fo18's immediate; fo18 `0x50000099` (B own immediate, G/R = fo7's G/R output); 0xff rail maps byte-identical to b699; 57 fixtures / 36 distinct / PASS; §7.273 | **`partial_reference_changed`** — measurement answers the question: **mechanism A** (the slot read is the previous draw's RGB output); the pre-registered R/G `0x40` was the only wrong assumption |
| G8x | Is the slot read per-channel, or do G/R follow the previous B? Distinct-channel probe (fo20: B ← c0.x `0x00`, G ← 0.5 `0x80`, R ← 0.75 `0xbf`) | **b701** | fo20 flat `0x58bf8000` ×4096; references `0x40bf8000` / `0x60bf8000` — G/R follow the previous draw's G/R, not its B; fo18 `0x50bf8099`; rail maps byte-identical to b699/b700; 52 fixtures / 31 distinct / PASS; §7.275 | **`pass_distinct_flat_ref_same_map_na`** — the slot read is **per-channel** (pre-registered prediction, first try) |
| G8y | Is the slot read the previous draw anywhere (pipe state), or the previous draw on the same target? fo20 band draw redirected to surface 1 (scanout) | **b702** | fo20 `0x58bf8000` ×4096 on surface 1 (`tgt 0x83200000`); fo6/fo7 on surface 2 read `0x40bf8000`/`0x60bf8000` (B = fo20's `0x00`), not fo18's `0x99`; fo18 `0x50bf8099`; 52 fixtures / 31 distinct / PASS; §7.277 | **`pass_s1_flat_ref_pipe_map_na`** — the slot read is the previous draw **anywhere** (pipe state), not target-bound |
| G8z | Does a fragment program switch clear the persistent slot read? Slot 0 fo6 → fo21 (fo6's r1,r2,r3 reads, marker `0x69`); fo20 still redirected to surface 1 | **b703a** | booted: ring run fo21 `0x69bf8000` (×3952 + `0x69bf80ff` ×144), fo7 `0x60bf8000` (×3943 + `0x60bf80ff` ×153), fo18 `0x50bf8099`, fo20 `0x58bf8000` on surface 1; live sweep arm (fo21 `0x69800000`, fo7 `0x60800000`) excluded as an incomplete second boot; verdict groups draws into runs by seq continuity; 53 fixtures / 35 distinct / PASS; §7.278–§7.279 | **`STATE_PERSISTED [switch_persist_map_na]`** |
| G8za | Does emitting the band's in-stream FS declaration a second time clear the persistent slot read? b703a's stream with the declaration (SP_FS_OBJ_START + FS SHADER + FS CONSTANTS, 34 dwords) emitted twice per band submission | **b703b** | booted: 20 `b703b DECL2 prog` witnesses all `dw 34 34` (16 at boot 1's band page `0xb875d000`, 4 at boot 2's `0xb7a4f000`); ring run (2 complete cycles) fo21 `0x69bf8000` (×3952 + `0x69bf80ff` ×144), fo7 `0x60bf8000` (×3943 + `0x60bf80ff` ×153), fo18 `0x50bf8099`, fo20 `0x58bf8000` on surface 1; live boot-2 arm (fo21 `0x69800000`, fo7 `0x60800000`, incomplete) excluded; first verdict refused `invalid_decl2_addr` because the address check was capture-wide — fixed by attaching each DECL2 witness to its band draw and checking within the judged run; 60 fixtures / 38 distinct / PASS; §7.280–§7.281 | **`STATE_PERSISTED [decl2_persist_map_na]`** |
| G8zb | Does an extra in-stream HLSQ control-state reload clear the persistent slot read? b703a's stream plus HLSQ_CONTROL_0..3 (stream values) + HLSQ_VS_CONTROL/HLSQ_FS_CONTROL (bind values) + HLSQ_FLUSH, 10 dwords, after the stream's own HLSQ_CONTROL_0..3 write; b703b's second declaration OFF | **b703c** | booted: 20 `b703c HLSQ prog` witnesses all `dw 10 h0 0x20000250 h1 0x02040100 h2 0x7c0000fc h3 0x3f3f3f3f vs 0x05000004 fs 0x05080004`; ring run (2 complete cycles) fo21 `0x69bf8000` (×3952 + `0x69bf80ff` ×144), fo7 `0x60bf8000` (×3943 + `0x60bf80ff` ×153), fo18 `0x50bf8099`, fo20 `0x58bf8000` on surface 1; live boot-2 arm (fo21 `0x69800000`, fo7 `0x60800000`, incomplete) excluded; 60 fixtures / 37 distinct / PASS; §7.282–§7.283 | **`STATE_PERSISTED [hlsq_persist_map_na]`** |
| G8zc | Does declaring the VERTEX stage in the band's own draw stream clear the persistent slot read? b703a's stream plus the bind's own three VS writes (SP_VS_OBJ_START <- gOP2ShaderPhys + CP_LOAD_STATE VS SHADER + VS CONSTANTS, 34 dwords) immediately before the FS declaration; b703c's HLSQ reload and b703b's second declaration OFF | **b703d** | booted: 20 `b703d VS prog` witnesses all `dw 34 fs 34` (16 judged at addr `0x91b45000` page `0xb869c000`, 4 boot-2 at `0x91b47000`/`0xb693d000`); ring run (2 complete cycles seq 276-292) fo21 `0x69bf8000` (×3952 + `0x69bf80ff` ×144), fo7 `0x60bf8000` (×3943 + `0x60bf80ff` ×153), fo18 `0x50bf8099`, fo20 `0x58bf8000` on surface 1; live boot-2 arm (fo21 `0x69800000`, fo7 `0x60800000`, incomplete) excluded; 63 fixtures / 37 distinct / PASS; §7.284-§7.285 | **`STATE_PERSISTED [vs_persist_map_na]`** |
| G8zd | Does CP_INVALIDATE_STATE 0x7fff at the top of the band's own draw stream clear the persistent slot read? b703a's stream plus the 2-dword packet {hdr 0xc0003b00, pay 0x00007fff} immediately after the 2-dword primer, before every state group (fd3's position); b703d's VS declaration OFF | **b703e** | booted: 20 `b703e INV prog` witnesses all `dw 2 at 2 hdr 0xc0003b00 pay 0x00007fff`; ring run (2 complete cycles seq 276-292) fo21 `0x69bf8000` (×3952 + `0x69bf80ff` ×144), fo7 `0x60bf8000` (×3943 + `0x60bf80ff` ×153), fo18 `0x50bf8099`, fo20 `0x58bf8000` on surface 1; live boot-2 arm (fo21 `0x69800000`, fo7 `0x60800000`, incomplete) excluded; 64 fixtures / 37 distinct / PASS; §7.286-§7.287 | **`STATE_PERSISTED [inv_persist_map_na]`** |
| G8ze | Does writing SP_FS_CTRL_REG1 with fd3's per-draw word clear the persistent slot read? b703a's stream plus the 2-dword write SP_FS_CTRL_REG1 (0x22e1) ← `0x3f001805` (CONSTLENGTH 5, CONSTFOOTPRINT 6, INITIALOUTSTANDING 0, HALFPRECVAROFFSET 63) immediately before the band's FS declaration, where the driver's bind had written `0x3f001404` (constlen 4 / footprint 5); b703e's invalidate OFF | **b703f** | booted: 19 clean `b703f FP prog` witnesses all `dw 2 reg 0x22e1 val 0x3f001805 cl 5 fp 6 io 0 hp 63 bind 0x3f001404` (15 in boot 1's ramoops + 4 in boot 2; the 16th boot-1 line interleaved mid-line with a logd `USER_FATAL_ABORT`); ring run (2 complete cycles seq 276-292) fo21 `0x69bf8000` (×3952 + `0x69bf80ff` ×144), fo7 `0x60bf8000` (×3943 + `0x60bf80ff` ×153), fo18 `0x50bf8099`, fo20 `0x58bf8000` on surface 1; live boot-2 arm (fo21 `0x69800000`, fo7 `0x60800000`, incomplete) excluded; 66 fixtures / 37 distinct / PASS; §7.288-§7.289 | **`STATE_PERSISTED [fp_persist_map_na]`** |
| G8zf | Does a VS-only (no-FS) draw — fd3's binning-branch FS state (`SP_FS_LENGTH` 0, `FS_CTRL_REG0` 0x2, `FS_CTRL_REG1` 0, `OBJ_OFFSET` 128<<16, `SP_SP_CTRL` BINNING), `GRAS_SC_CONTROL` `RB_TILING_PASS`, `RB_RENDER_CONTROL` `DISABLE_COLOR_PIPE`, a VS-only `CP_DRAW_INDX` with the band's vertices, `CP_WAIT_FOR_IDLE`, then the band's own FS/SP/GRAS/RB state restored (46 dw) — inside the band's own submission immediately before the band's draw clear the persistent slot read? | **b703d2** | booted `GPU_FAILURE [gpu_band_refused]`: the §7.290 gate did not exclude the 64×64 control draw, so the block landed in the control stream (10 `b703d2 VSO prog` + 10 `b703d2 RST prog` witnesses, rc `0x0003c020` = w 64; `b637 RBRCOTHER … w 64` printed, `b637 RBRC … w 1242` never) and the control's draw hung the pipe (f0/f1/f2 landed, tail `CP_WAIT_FOR_IDLE` parked, RBBM `0xe0684003` busy, RPTR frozen at 16 / 10608; 10 of 10 band attempts refused, no band surface draw submitted, nothing measured); capture 989,597 B, cycle exit 0; 77 fixtures / 37 distinct / PASS at pre-reg; §7.290–§7.291 | **`GPU_FAILURE [gpu_band_refused]` — question unanswered; attempt 2 (gate `gOP2C3Geom == &gOP2DrawGeom`, images `a6710e9a…`/`07bd2e11…`) booted `GPU_FAILURE [gpu_no_retire]` (§7.292–§7.293): 0 VSO/RST witnesses + 0 `b637 RBRCOTHER w 64` confirm the control-stream fix, but boot 1's ramoops tail starts already wedged (`RPTR=10800 WPTR=13320`, RBBM `0xe0684003`, 8 control `fences 0/4`, 8 refused) and boot 2's clean init wedged on the first plain `b532 fill` (`fences 3/4`, RPTR frozen 6656 across 40 fills); the block never ran, 504,797 B capture, still unanswered; attempt 3 (after operator power cycle, same images `a6710e9a…`/`07bd2e11…`) ran the block in the band's own stream — `b637 RBRC 0x0003c260 … w 1242`, `b703d2 VSO prog … rc 0x0003d260`, `b703d2 RST prog … rc 0x0003c260`, stream `w=254` (189 + 65) — and the control retired 4/4, but the band's own draw after the VS-only sequence hung the pipe (`surface: fences 3/4`, `b587 M3 … landed 3 changed 0/4096 first 0xffab12cd`, RBBM `0xe0684003`, parked at `CP_WAIT_FOR_IDLE`), 9 of 10 band attempts refused, 998,301 B capture — `GPU_FAILURE [gpu_band_refused]`, still unanswered; §7.294** |
| G8zg | Does a VS-only (no-FS) draw in a **submission of its own** clear the persistent slot read, and does the band's draw retire after it? b703g's "vso" `drawInto` (same 65-dw block: 13-dw binning-branch VSO state + 4-dw VS-only `CP_DRAW_INDX` + 2-dw `CP_WAIT_FOR_IDLE` + 46-dw restore) before the band's `drawInto`, with the band's `CP_DRAW_INDX` skipped in that stream (`gOP2B703GSep`), its own fences and tail; the band's draw stays b703a's stream byte for byte | **b703g** | booted `GPU_FAILURE [gpu_vso_no_retire]`: boot 1 already parked at `RPTR=10800` (0 VSO/RST witnesses, 8 refused); boot 2 clean (62 fills 4/4, 130 control 4/4), control seq 258 retired 4/4, then the "vso" stream `start=10470 w=250` (189 − 4 + 65): `b637 RBRC 0x0003c260 w 1242`, `VSO prog … rc 0x0003d260`, `RST prog … rc 0x0003c260`, `vso: fences 3/4` — F0/F1/F2 `0x50000524..0x50000526` landed, F3 `0x50000527` never — `RPTR=WPTR=10720`, RBBM `0xe0004003` busy `HI,CP_ME,CP_NRT,HLSQ,GPU_NOHC,GPU`, tail `wait=0 zpass=0 flush=0 parked at CP_WAIT_FOR_IDLE`; since F2 follows the restore, the block's own wait passed and **the restore's 46 dwords leave the pipe unable to go idle with no draw after them**; the band's draw was still submitted (`start=10720 w=189`, `surface: fences 0/4 RPTR=10800 WPTR=10909`, `b587 M3 … landed 0 changed 0/4096 first 0xffab12cd`) and refused, fo7/fo18/fo20 died in their control draws; 1,002,909 B capture, cycle exit 0; fixtures 80 / 39 distinct / 45 deliberate duplicates PASS; §7.295–§7.296 | **`GPU_FAILURE [gpu_vso_no_retire]` — pre-registered branch (prediction was `gpu_band_refused`); the band's draw is not the cause of the wedge, the restore is; question of §7.290 still unanswered** |
| G8zh | Does the VS-only (no-FS) draw in a submission of its own clear the persistent slot read once the restore is removed? b703g's "vso" submission with the 46-dw restore compiled out (`A306_B703H_NORST` 1; 13-dw VSO state + 4-dw VS-only `CP_DRAW_INDX` + 2-dw `CP_WAIT_FOR_IDLE` + F2 + tail, w = 204; no RST witness); the band's draw stays b703a's stream byte for byte | **b703h** | booted `INVALID_TEST [invalid_no_rowhist]`: **the "vso" submission retires 4/4 in 9 of 9 witnesses** (`b703h VSO sub fences 4/4 changed 0/4096 tail 111`, RBBM `0x80004001` busy `HI,CP_NRT,GPU`, tail `wait=1 zpass=1 flush=1`) — the restore's 46 dw was the b703g wedge; boot 1 (ramoops, two complete cycles, seq 284..308) and boot 2 (live, fo21 seq 258..261 + fo7 seq 261..264) both landed every band draw 4/4 `changed 4096/4096`, but the slot read is a **new 3-class parity pattern**: fo21 `0x69bf8000` ×2080 + `0x6900ff00` ×1260 + `0x69000000` ×756 (par `0x69000000` ee 252 eo 252 oe 0 oo 252), fo7 `0x60bf8000` ×2080 + `0x6000ff00` ×1260 + `0x60000000` ×756, fo18 `0x50bf8000` ×2080 + `0x5000ff00` ×1260 + `0x50000000` ×728 + `0x50000098` ×20, fo20 flat `0x58bf8000` ×4096; the band's stream does not write SP_SP_CTRL (`0x22c0`) or SP_FS_LENGTH (`0x22ff`), so that draw ran with the VSO block's `0x00180000`/0 instead of `0x00100000`/5; verdict refused on one truncated cols record (seq 286 slot `0x69000000`, 36 of 64 pairs; script path with the map repaired → `INCONCLUSIVE [vso_unexpected]`); 999,833 B capture, cycle exit 0; fixtures 72 / 40 distinct / 36 deliberate duplicates PASS; §7.297–§7.298 | **`INVALID_TEST [invalid_no_rowhist]` — none of the pre-registered branches fired: the "vso" submission retires without the restore, and the band's read is neither STATE_PERSISTED nor RESET; question of §7.290 still unanswered, confounded with the leftover VSO SP state** |
| G8zi | Does the band's slot read return to the b703a..f pattern when only the two SP registers the band's stream does not write are restored after the VS-only block? b703h's "vso" submission + SP_SP_CTRL ← `0x00100000` and SP_FS_LENGTH ← 5 (4 dw; w = 208; new witness `b703i RST2 prog <name> dw 4 spc 0x00100000 len 5`); the band's draw stays b703a's stream byte for byte | **b703i** | pre-registered §7.299; built (10,560,304 B, 0 errors, Mach-O complete, strings `b703i` present / `b703i RST` absent) and packaged (`3c62d748…`/`20eb5106…`), fixtures 77 / 42 distinct / 41 deliberate duplicates PASS; not yet flashed | **prediction: `STATE_PERSISTED [vso_rst2_persist_map_na]` (the 3-class read was the leftover SP state; the VS-only draw does not clear the slot read); 3-class persists → `INCONCLUSIVE [vso_unexpected]** |
| G9 | Per-fragment UV / varying | — | hangs the SP in every configuration tried | **not achieved** |
| G10 | Client IOSurface sampling | **b688 / b694** | three UVs returned three different surface texels (b688 `uv_honoured`); four strips each read their own texel (b694 `strip_ramp`) | **verified** |
| G11 | Wallpaper rendered on GPU | — | — | **not implemented** |
| G12 | CoreAnimation GPU composition | — | — | **not implemented** |
| G13 | General Metal app compatibility | — | — | **not established** |

**What G8's negative actually says — and what b678 took back.** b673/b674 read
three registers and found one live constant and two zeros, and that was recorded
as "the coordinate is in no probed GPR". **b678 withdraws the name, not the
reading.** A same-draw discriminator (`fo11`: read `r1`, `r3`, `r1`) returned
`B = 0x00` and `R = 0x40` where an honoured register id forces `B == R`, so
SRC1's regid **does not select the register**: the fragment stage reads its
inputs in slot order and the scans of fo5-fo10 described registers they do not
name. The readings stand; the register names attached to them do not.
`COORD_MASK` is 15 on the band's own stream and `HLSQ_CONTROL_1` reports its
register ids landed, so the fault is not the *field* — it is that the field is
not consulted. See `docs/11` §7.230-231.

## 13. Known limitations

- **No wallpaper and no animations.** The UI is composited on the CPU.
- **No per-fragment shading.** Any shader that reads a varying (`ldlv`) wedges
  the SP; this has been reproducible since b605/b608.
- **No second GPU context.** Not required for the wallpaper, but not available.
- **No usable TWRP.** Do not plan a recovery flow around it. EDL exists and is a
  last resort requiring explicit approval.
- **Console is unreliable on long boots.** It goes silent with no panic while the
  display counter keeps running, so the kernel is alive; a serial capture can
  therefore end early for reasons unrelated to the code under test.
- **`lsd` / `logd` / `mstreamd` crash with SIGSEGV at a rising rate**, which
  shortens some boots. A short capture is not automatically a regression — re-run
  before concluding. b674a vs b674b is the worked example.
- **`setFragmentTexture:atIndex:` is unimplemented** (zero stub), so client
  textures arrive by a different route.
- **Legacy MSM8994 code is present and unmaintained** in `OP2GPU.cpp`,
  `OP2Framebuffer.cpp`'s MDP5 path, and `pexpert/.../MSM8994.h`.

## 14. Development roadmap

Immediate work, in order, with no step skipped:

1. **Fragment-coordinate generation** (b675). `COORD_MASK` is set and nothing
   arrives; the lever is the rasteriser's coordinate path, not another register
   probe.
2. Synthetic texture with **varying** UVs — a horizontal then vertical gradient.
3. **Client IOSurface** import as the texture's `mip[0]`.
4. IOSurface sampling with a varying UV.
5. Alpha blending.
6. Multiple texture composition.
7. **CoreAnimation surface composition.**
8. Wallpaper rendering.
9. Broader Metal application support.

Each step needs its own four-fence, reproducible, non-uniform measurement before
the next begins. A constant-colour result is not success.

## 15. Build instructions

```bash
# 1. the kernel (nested repo)
tools/build-xnu-msm8916.sh

# 2. the two boot images (boot 1 = fast handoff, boot 2 = ramoops replay)
BASE_CMDLINE="$(sed 's/ op2_deadline=[0-9]* op2_maxboot=[0-9]*//' out/cmdline-good.txt)" \
MAXBOOT1=300 DEADLINE1=280 MAXBOOT2=60 DEADLINE2=50 \
tools/mkimages.sh

# 3. the two-boot cycle (needs the device in fastboot)
tools/cycle.sh 90 out/<tag>-cycle.log
```

Output: `xnu/BUILD/obj/DEVELOPMENT_ARM64_MSM8916/kernel.development.msm8916`,
and `out/vivo-xnu-b1.img` / `out/vivo-xnu-b2.img`.

Two build traps worth knowing before they cost a cycle:

- `out/cmdline-good.txt` is authoritative and carries **`op2gt=1`**, which arms
  the GPU band. Without it no band draw runs and every string check still passes.
- `mkimages.sh`'s own default `BASE_CMDLINE` is **stale**; always pass it
  explicitly, and strip the `op2_deadline`/`op2_maxboot` pair first because
  `mkimages` appends its own and refuses the line past 288 bytes.

Flashing needs the vendor fastboot binary: `/opt/homebrew/bin/fastboot` cannot
write this partition. Use `~/Downloads/vivo_fastboot/fastboot`.

## 16. Testing and diagnostic procedures

The project's testing discipline is the most transferable thing in it.

**The two-boot cycle.** Boot 1 runs XNU and self-resets; boot 2 replays the
previous boot's ramoops ring over USB. `=== captured <bytes>` is written to the
**runner's stdout only**, never into the ring — a harness that checks only the
ring file will refuse a perfectly good capture.

**Verdict harnesses.** Every experiment gets `tools/b<NNN>-verdict.sh`, written
**before** the flash and emitting exactly one `VERDICT:` line. Rules that were
each paid for:

- `ok 1` is not "retired" — **the fences are**. Require `fences 4/4`.
- A capture must **identify its own image** with a marker line, or a change is
  indistinguishable from the previous build.
- A diagnostic that answered its question must **stop running by default**.
- A verdict must **refuse** when its own precondition failed, rather than report
  the failure as a result.
- Validate the harness against a **synthetic coverage set** before trusting it.
  That is what caught four defects in b673/b674's own harnesses — including a
  criterion that fired on the normal path.

**Reading a log.** `docs/11` §7 is the evidence index. `tools/verdict-exclusive.sh`
checks that a harness emits one verdict per log.

## 17. Repository structure

```
README.md                  this file
docs/
  00-device-analysis.md    hardware constants, registers, memory map
  01-port-plan.md          milestone plan and history
  02-aarch64-entry.md      M0 gate: ARM64 entry from the 32-bit LK
  03-touch-bringup.md      Synaptics RMI4
  04-kernel-changes.md     the diff against stock XNU
  05-rootfs.md             HFS+ root image construction
  06-live-console.md       USB CDC-ACM console
  07-version-ceiling.md    why iOS 12.5.7
  08-gpu-plan.md           GPU roadmap and current status   ← start here
  09-purpose-port.md       scope and intent
  10-gpu-acceleration-plan.md  earlier acceleration plan
  11-metal-plugin-contract.md  forensic log (§7 = the evidence index)
  12-wifi-plan.md          Wi-Fi (not started)
shim/                      AArch64 entry, USB console, ramoops replay
tools/                     build, image, runner and verdict scripts
device-info/               device tree, profile, stock images
xnu/                       NESTED GIT REPO, branch msm8916
  iokit/Kernel/arm/
    OP2GPU8916.cpp/.h      Adreno 306 KMD  ← this device
    OP2GPU8916Ucode.h      a300_pm4 / a300_pfp microcode
    OP2Framebuffer.cpp     MDSS scanout and compositor copy
    OP2Surface.cpp         client surface tracking
    OP2AGX.cpp             AGX/Metal compatibility shim
    OP2GPU.cpp/.h          LEGACY MSM8994 / Adreno 430 — not this device
    OP2CPU.cpp, OP2Digitizer.cpp, OP2Battery.cpp, OP2I2C.cpp
  pexpert/pexpert/arm64/
    MSM8916.h              this device's register maps
    MSM8994.h              LEGACY, not this device
```

`xnu/` is a **separate repository**. The outer `git status` says nothing about
driver edits; verify those with `git -C xnu status`.

## 18. References and acknowledgements

- [Veerhooda/iOS](https://github.com/Veerhooda/iOS) — the OnePlus 2 / MSM8994
  reference port this tree was seeded from. The shim, the HFS+ work and much of
  the boot plumbing originate there.
- Apple's open-source **XNU** (`xnu-4903.270.47`).
- **Mesa / freedreno** — `a3xx.xml`, `fd3_emit.c`, `fd3_gmem.c`, `ir3` compiler.
  The A306 register behaviour in this port is read out of those sources, with
  a3xx-specific care rather than a6xx assumptions.
- **Linux `msm` / `adreno`** — `a3xx_hw_init()` and the GCC MSM8916 clock driver.
- The **UniXNU porting notes**, which document a Metal-on-Adreno stack on an
  Adreno 740 and are the reason §11 has a shape at all — and the reason §9
  explains why that shape does not transfer directly.

## 19. Safety precautions

**This device currently has a working native iOS boot environment. Preserve it.**

- **There is no usable TWRP on this device.** Do not plan a recovery around it.
- **The host must never reboot the phone.** When it stalls, ask the operator to
  unplug and power-cycle. `/dev/cu.usbmodem*` present with `fastboot devices`
  empty means the phone is running XNU, not that it is broken.
- **Prefer temporary testing.** `fastboot boot` is unavailable while the
  bootloader is locked, so images go through the boot partition — back the
  partition up before writing it.
- **Never touch modem / persist / frp partitions.**
- **Do not overwrite stock recovery.**
- **Every test image carries a software deadline** (`op2_deadline` /
  `op2_maxboot`). It is the only watchdog that works here.
- **Never flash merely to check a preflight.** Build, inspect, then flash once.
- EDL is a last resort and requires explicit approval.
- Preserve previous working kernels and images; keep a rollback path.

## 20. License information

The XNU source in `xnu/` is covered by the **Apple Public Source License (APSL
2.0)**; see `xnu/LICENSE`. The port's own additions — shim, tools, docs — are
provided as-is for interoperability and research. Apple's iOS binaries are not
redistributed here; the IPSW must be obtained separately and is used only as a
source of userspace components on a device the owner controls.
