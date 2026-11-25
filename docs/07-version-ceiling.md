# 07 — How far up the iOS ladder this hardware can actually go

Asked 2026-11-25: *"what will be the max iOS version that can be ported to this
device … I want to push to the limits."* This file is the answer, with the
reasoning separated from the guesses.

## Short answer

| question | answer | confidence |
|---|---|---|
| Is 12.5.7 a hardware limit? | **No.** It is the limit of the *device identity* we claim (iPhone 6 Plus, A8). | certain |
| Hard architectural ceiling | **iOS 16.7.x** | high |
| First version that needs a genuinely new subsystem | **iOS 13** — APFS | certain |
| Practical next target | **13.7 or 14.8** on an A9 identity | judgement |

The version is not chosen by the SoC. It is chosen by **which A-number's userland
you claim to be**, because that is what decides which iOS the rootfs can be taken
from. XNU itself is a red herring: Apple publishes the source for every release,
so a newer kernel is work, not a wall.

## The identity ladder

A port boots a *stock* rootfs, so the rootfs must come from a device that iOS
supports. The identity is baked into `VivoPlatformExpert.cpp` (currently the N56AP
strings, so iOS 12.5.7 userland matches).

| identity | device | last iOS | userland ISA |
|---|---|---|---|
| A8 | iPhone 6 / 6 Plus (N56AP) | **12.5.7** | arm64 |
| A9 | iPhone 6s / SE1 (N71AP) | **15.8.x** | arm64 |
| A10 | iPhone 7 (D10AP) | **15.8.x** | arm64 |
| A11 | iPhone 8 / X (D20AP) | **16.7.x** | arm64 |
| A12+ | XS and later | 17 / 18 | **arm64e** |

Note what that table means: **15 is not one step above 12, it is three identities
above it**, and the jump from 15 to 16 is worth exactly one minor version. There is
no cheap "13" — the cost is set by the gates below, not by the number.

## The five gates

Ordered by how much they cost, not by how soon they bite.

### 1. APFS — the real gate, and it unlocks 13 through 16 at once

From iOS 11 the root filesystem is **APFS**, and from there the boot volume is a
**snapshot**, not a plain volume. This kernel mounts HFS+ only (`bsd/dev/op2_emmc.c`
+ HFS+ reader). So *every* version above 12 needs a read-only APFS driver: container
superblock, checkpoint area, B-trees (omap, extent, fs-tree), and snapshot metadata
so a named snapshot can be mapped as the root.

That is a big piece of work — but it is *one* piece, it is fully specified by
Apple's published APFS reference, and it does not need the closed-source `apfs.kext`
(we would be reading the format, not implementing the filesystem's write path).
Read-only, unencrypted, single-volume, no Fusion: that is the small corner of APFS
we need.

**This is the only thing standing between the current tree and iOS 13/14.**

### 2. arm64e / PAC — the absolute wall

Cortex-A53 is **ARMv8.0-A**. It has no ARMv8.3 pointer-authentication instructions
(`PACIA`, `AUTIA`, …). iOS 17 supports only A12 and later, every one of which has
PAC, so its userland ships **arm64e only**.

An arm64e binary on an A53 does not run slowly — it takes an undefined-instruction
exception on the first `PAC*` it meets. Making that work means a translator or a
trap-and-emulate handler on the hottest instructions in the system, on a 1.1 GHz
in-order core. That is not a port, it is a research project with no performance
budget left over.

So: **16.7.x is the ceiling, and it is a ceiling made of silicon.** iOS 16 is fine
because iPhone 8 (A11) is supported and therefore an arm64 slice exists in its
shared cache.

### 3. RAM — 768 MiB against a 2 GB assumption

`MemTotal` is 920,996 kB; after the modem/ADSP/GPU carve-outs the kernel window is
768 MiB. iOS 12 already runs with jetsam pressure at 115 MB (`pressure = 3 × 5%`).
iOS 15/16 assume 2–3 GB, and SpringBoard plus the daemons that version keeps are
bigger. This does not make it impossible — jetsam kills, apps reload, the UI stutters
— but it turns "boots" into "boots and is unusable under load". Gate 3 is a
quality-of-life wall, not a correctness wall.

### 4. Storage — 3 GiB system partition

iOS 12.5.7's rootfs fits in 3000 MiB with 201 MiB spare. iOS 13+ rootfs images are
at or beyond 3 GiB before pruning. Two ways out: prune harder (we already stage only
9 of 93 `/System/Library` trees), or **repartition** — the 3 GiB is a GPT decision,
not silicon, and `userdata` can give up space. Risky, but this one is a choice.

### 5. SEP, trust cache, and the GPU — the unknowns that grow with version

- **No SEP.** MSM8916 has TrustZone/QSEE, not a Secure Enclave. iOS 12 tolerates the
  stubs; newer userland leans harder on keybag/activation paths. Expect a larger
  population of aborting daemons, like today's `duetexpertd` loop — a tax, not a wall.
- **No GPU driver at all.** Adreno 306 has no Metal implementation here; iOS 12's
  CoreAnimation falls back to software rendering, which is why the downscale is
  CPU-bound. Whether iOS 13+ still has that fallback, or hard-requires an
  `MTLDevice`, is **unmeasured** and is the biggest unknown above 12. If 13 requires
  Metal, the wall arrives before arm64e does.
- **dyld shared cache.** From iOS 15 the cache is dyld4 with chained fixups and
  subcaches; the arm64 slice alone is on the order of a gigabyte. Reading it is fine;
  making the port's shared-region setup match it is per-version work.

## Per-version XNU cost

Each step needs the matching kernel tree, not a newer kernel with an older rootfs:

| iOS | XNU | note |
|---|---|---|
| 12 | 4903.270.47 | current |
| 13 | 6153 | pmap and `ml_*` churn |
| 14 | 7195 | |
| 15 | 8019 | |
| 16 | 8792 | |

Our board glue is about a dozen files; the reference port is 12-era, so each jump
means re-doing the arm64 platform glue against newer XNU. Work, not risk.

## The cheapest experiment that buys the most information

**Swap identity without changing the OS.** iOS 12.5.7 also shipped for the iPhone 6s
(N71AP). Boot the *existing* rootfs with an A9 identity and no other change.

- If it boots: the identity machinery is proven, and APFS is confirmed as the only
  gate to 13/14 — so the next big piece of work is unambiguous.
- If it does not: the failure will name the assumption we got wrong about identity,
  and that is cheaper to learn now than after writing an APFS driver.

Do this **before** any APFS work. It costs one flash.

## What I would not do

- **Do not start at 16.** Every gate is at its worst there, and a failure tells you
  nothing about which gate it was.
- **Do not write APFS first.** Prove the identity swap, then write it once against a
  known-good target (13.7), because APFS is identical across 13–16 and the driver
  only has to be written once either way.
- **Do not treat a higher version as progress by itself.** This tree is missing 84 of
  93 `/System/Library` trees on iOS 12. A newer iOS with the same completeness is a
  slower device showing the same missing-asset aborts.
