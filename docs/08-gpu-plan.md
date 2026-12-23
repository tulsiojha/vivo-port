# 08 — GPU and Metal: the road, not a dead end

Started 2026-11-25. Direction: *"we will work on metal/gpu next … if we make our
own driver/translator for metal it will work."*

**Correction to my first draft of this file.** I wrote that Metal-on-Adreno "is not
a port, it is a new graphics stack" and implied it should not be started. That was
wrong in tone and, as it turns out, wrong in fact: the UniXNU porting notes
(`unixnu.com/porting/gpu`) document exactly that stack, working, on an Adreno 740.
The three locks I listed are real — they are the work, not a prohibition. What
follows is the plan that takes them in order.

## Current status — consolidated, through b703h result and b703i pre-registration (2026-12-23)

**This section is the roadmap. `docs/11` §7 is the evidence.** Everything below
this section is the historical record and is kept deliberately, including the
approaches that failed.

| # | stage | state | experiment | how it was verified |
|---|---|---|---|---|
| 1 | Hardware init (GDSC, GCC clocks, identification) | **verified** | early bring-up | id/revision registers readable |
| 2 | `a300_pm4` + `a300_pfp` firmware | **verified** | Stage B | micro-engine RAM read back word-for-word |
| 3 | Ring + CP submission + fences | **verified** | ring bring-up | `fences 4/4`, tail packets returned |
| 4 | Controlled 64 × 64 draw | **verified** | b670 | `ok 1 fences 4/4 changed 4096/4096` |
| 5 | Fragment program selectable per draw | **verified** | b671 | client quad ran the program in the page its **bind named** |
| 6 | Synthetic texture, constant UV | **verified** | b672 | `0xff800009` / `0xff800223` exact, `4096/4096` uniform |
| 7 | Per-fragment coordinate delivery | **NEGATIVE** | b673 / b674 | `0x40800000`, `1 distinct in 4096`; `r3.x` ≈ 623 constant, `r1.x = r2.x = 0` |
| 7a | `COORD_MASK` as the enable | **NEGATIVE** | b675 | mask SET and CLEARED in one boot: fo6's dword identical (×2 each), `mask_inert` |
| 7b | *Where* the coordinate goes | **NEGATIVE (source analysis, no boot)** | §7.226 | register DB has no 4th control; the delivered value is the **target centre** `w/2` |
| 7c | The viewport transform as the cause | **NEGATIVE** | b676 (run 2) | transform ON + NDC vertices: still `0x40800000`, 1 distinct in 4096, geometry full (`sent 0` on all 40 rows) |
| 7d | Unprobed GPRs r4-r12 | **INCONCLUSIVE — harness refused** | b677 (run 2) | all four programs ran and retired; `partial_measurement` (2 of 4 histogrammed). Full-surface scans show uniform dwords with no ramp; live per-draw value changed `0x40` → `0x80` between cycles. Regid discriminator mis-specified — question still open |
| 8 | Per-fragment varying / UV | **not achieved** | b605–b631, b673–b685 | `ldlv` wedges the SP in every configuration tried; every FRAGCOORD/IJ destination tried (r1.x, r2.x, r3.x, HLSQ_CONTROL_1/3) stays `1 distinct in 4096` — no per-fragment ramp |
| 9 | Client IOSurface as texture | **verified** | b688, b694 | three UVs → three different surface texels (`uv_honoured`); four strips each read their own texel (`strip_ramp`) |
| 9a | Stale constant block in the echo | **verified (negative)** | b691–b693 | the stale read is the constant block the FS read (`echo_stale_positional`); the page is fresh, delivery is stale; the block is ADDRESS-KEYED and address rotation delivers fresh (`rot_own`) |
| 9b | Four-strip IOSurface composition | **verified** | b694 | `strip_ramp` — four correct texels in four adjacent regions, scissor placement, 4/4 fences, per-draw constants; permanent regression |
| 9c | Fragment-output B-channel anomaly | **mechanism A complete (pipe state)** | b695–b702 | class `uniform` (not a scatter); the minority follows the B output channel and is fixed by band height; the slot read returns the previous draw's output per channel **regardless of target** (b702, fo20 redirected to surface 1); see docs/11 §7.263–§7.277 |
| 9d | What clears the persistent slot read | **not a program switch, a second program declaration, an extra HLSQ control-state reload, a VS stage declaration, CP_INVALIDATE_STATE at the top of the stream, SP_FS_CTRL_REG1 constlen 5 / footprint 6 before the FS declaration; a VS-only no-FS draw before the band's draw is unanswered — attempt 1 booted `GPU_FAILURE [gpu_band_refused]` (block landed in the control draw, which hung the pipe), attempt 2 fixed the gate but booted `GPU_FAILURE [gpu_no_retire]` (pipe wedged in baseline boot traffic in both boots before the block could run), attempt 3 ran the block in the band's own stream (`b637 RBRC … w 1242`, rc `0x3d260`/`0x3c260`) but the band's own draw after the VS-only sequence hung the pipe (`surface: fences 3/4`, `landed 3 changed 0/4096`) — `GPU_FAILURE [gpu_band_refused]`** | b703a, b703b, b703c, b703d, b703e, b703f, b703d2 | b703a: slot 0 fo6 → fo21, `STATE_PERSISTED [switch_persist_map_na]` (two-boot capture fixed by run grouping; 53 fixtures PASS; §7.278–§7.279). b703b: in-stream FS declaration (34 dwords) emitted twice per band submission, 20 witnesses `dw 34 34`, `STATE_PERSISTED [decl2_persist_map_na]`; address check scoped to the judged run (60 fixtures PASS); §7.280–§7.281. b703c: extra HLSQ_CONTROL_0..3 + VS/FS_CONTROL + HLSQ_FLUSH reload (10 dwords), 20 witnesses `dw 10`, `STATE_PERSISTED [hlsq_persist_map_na]`; §7.282–§7.283. b703d: the bind's own VS stage declaration (34 dwords) before the FS declaration, 20 witnesses `dw 34 fs 34`, `STATE_PERSISTED [vs_persist_map_na]`; 63 fixtures PASS; §7.284–§7.285. b703e: CP_INVALIDATE_STATE 0x7fff (2 dwords, hdr 0xc0003b00, pay 0x00007fff) after the primer at the top of the band's draw stream, 20 witnesses `dw 2 at 2`, `STATE_PERSISTED [inv_persist_map_na]`; 64 fixtures PASS; §7.286–§7.287. b703f: SP_FS_CTRL_REG1 (0x22e1) ← 0x3f001805 (CONSTLENGTH 5, CONSTFOOTPRINT 6, HALFPRECVAROFFSET 63) written in the band's own draw stream immediately before its FS declaration (the bind wrote 0x3f001404), 19 clean witnesses `dw 2 reg 0x22e1 val 0x3f001805 cl 5 fp 6`, `STATE_PERSISTED [fp_persist_map_na]`; 66 fixtures PASS; §7.288–§7.289 b703d2: a VS-only (no-FS) draw — fd3's binning-branch FS state (`SP_FS_LENGTH` 0, `FS_CTRL_REG0` 0x2, `FS_CTRL_REG1` 0, `OBJ_OFFSET` 128<<16, `SP_SP_CTRL` BINNING), `GRAS_SC_CONTROL` RB_TILING_PASS, `RB_RENDER_CONTROL` DISABLE_COLOR_PIPE, a VS-only `CP_DRAW_INDX` with the band's vertices, `CP_WAIT_FOR_IDLE`, then the band's own FS/SP/GRAS/RB state restored (46 dw) — booted `GPU_FAILURE [gpu_band_refused]`: the §7.290 gate did not exclude the 64×64 control draw, so the block landed in the control stream (10 VSO + 10 RST witnesses, rc 0x0003c020 = w 64; b637 RBRCOTHER w 64, never RBRC w 1242) and the control's draw hung the pipe (f0/f1/f2 landed, tail CP_WAIT_FOR_IDLE parked, RBBM 0xe0684003 busy, RPTR frozen 16/10608; 10 of 10 band attempts refused, no surface draw submitted); 989,597 B capture, cycle exit 0; 77 fixtures / 37 distinct / PASS at pre-reg; §7.290–§7.291. Attempt 2 (`gOP2C3Geom == &gOP2DrawGeom` gate, images `a6710e9a…`/`07bd2e11…`) booted `GPU_FAILURE [gpu_no_retire]`: 0 VSO/RST witnesses and 0 `b637 RBRCOTHER … w 64` confirm the control-stream fix, but boot 1's ramoops tail starts already wedged (`RPTR=10800 WPTR=13320`, stale `have 0x50000524…`, RBBM `0xe0684003`, 8 control `fences 0/4`, 8 refused, wrap did not recover the pipe) and boot 2's clean init wedged on the first plain `b532 fill` (`fences 3/4`, RPTR frozen 6656 across 40 fills); 504,797 B capture, cycle exit 0; §7.292–§7.293. Attempt 3 (after operator power cycle, same images): boot 1 wedged in baseline traffic at the same RPTR=10800; boot 2 clean init (62 fills 4/4), band's own stream for fo21 built with the block (b637 RBRC 0x3c260 w 1242; VSO prog rc 0x3d260, RST prog rc 0x3c260; w=254), control 4/4, then the band's own draw hung (`surface: fences 3/4`, f0/f1/f2 landed, f3 never, `b587 M3 … landed 3 changed 0/4096 first 0xffab12cd`, RBBM 0xe0684003), 9 of 10 band attempts refused — `GPU_FAILURE [gpu_band_refused]`, no band histogram, question unanswered; 998,301 B capture; §7.294. b703g: the same 65-dw block in a submission of its own (`vso` drawInto before the band draw; no band `CP_DRAW_INDX` in that stream, `gOP2B703GSep`), boot 1 already parked at `RPTR=10800` (0 VSO/RST witnesses, 8 refused); boot 2 clean (62 fills 4/4, 130 control 4/4), control seq 258 4/4, then the "vso" stream `start=10470 w=250` (189 − 4 + 65): `b637 RBRC 0x0003c260 w 1242`, `VSO prog … rc 0x0003d260`, `RST prog … rc 0x0003c260`, `vso: fences 3/4` (F0/F1/F2 `0x50000524..0x50000526` landed, F3 `0x50000527` never), `RPTR=WPTR=10720`, RBBM `0xe0004003` busy `HI,CP_ME,CP_NRT,HLSQ,GPU_NOHC,GPU`, tail `wait=0 zpass=0 flush=0 parked at CP_WAIT_FOR_IDLE`; F2 follows the restore, so the block's own wait passed and the **restore's 46 dwords leave the pipe unable to go idle with no draw after them**; the band's draw was still submitted (`start=10720 w=189`, `surface: fences 0/4 RPTR=10800 WPTR=10909`, `b587 M3 … landed 0 changed 0/4096`), refused; fo7/fo18/fo20 died in their control draws — `GPU_FAILURE [gpu_vso_no_retire]` (pre-registered branch; prediction was `gpu_band_refused`), no band histogram, question of §7.290 still unanswered; 1,002,909 B capture, cycle exit 0; §7.295–§7.296  **b703h (§7.298) removed the restore:** the "vso" submission retires 4/4 in 9 of 9 witnesses (`b703h VSO sub fences 4/4 changed 0/4096 tail 111`, RBBM `0x80004001` busy `HI,CP_NRT,GPU`) — the restore's 46 dw was the b703g wedge — and the band's draw after it retires 4/4 `changed 4096/4096`, but the slot read is a new 3-class parity pattern (fo21 `0x69bf8000` ×2080 + `0x6900ff00` ×1260 + `0x69000000` ×756; fo7 `0x60bf8000` ×2080 + `0x6000ff00` ×1260 + `0x60000000` ×756; fo18 `0x50bf8000` ×2080 + `0x5000ff00` ×1260 + `0x50000000` ×728 + `0x50000098` ×20; fo20 flat `0x58bf8000` ×4096), because the band's stream does not write SP_SP_CTRL/SP_FS_LENGTH and ran with the VSO block's `0x00180000`/0; verdict refused `INVALID_TEST [invalid_no_rowhist]` on one truncated cols record (script path with the map repaired: `INCONCLUSIVE [vso_unexpected]`). **b703i (§7.299, pre-registered, built, not flashed):** restore only those two registers (SP_SP_CTRL ← `0x00100000`, SP_FS_LENGTH ← 5; 4 dw, w = 208) — prediction `STATE_PERSISTED [vso_rst2_persist_map_na]`, or `INCONCLUSIVE [vso_unexpected]` if the 3-class read is the VS-only draw's own doing |
| 10 | Wallpaper on the GPU | **not implemented** | — | — |
| 11 | CoreAnimation GPU composition | **not implemented** | — | — |
| 12 | General Metal app compatibility | **not established** | — | — |

**The one thing to carry forward from b674 and b675.** The fragment coordinate
is in **no probed GPR**: `r0 ≈ 1.0` (b639, from two independent UV scales), and
`r1`, `r2`, `r3` measured directly (b674). And b675 showed that toggling
`COORD_MASK` on the band's own stream changes **nothing observable** — the same
dword, twice in each group. `HLSQ_CONTROL_1` reports `XY 0->r0.x ZW 2->r0.z
LANDED` (b640), so the two configuration levers this driver knows about are both
set and neither produces a coordinate.

That is a real narrowing, and it retires an assumption rather than a mechanism:
**"`COORD_MASK` is the enable" has never been evidence of anything**, because
every boot that ever ran had it on.

**§7.226 (source analysis, no boot) then closed the other two branches and
found what the coordinate actually is.** `a3xx.xml` contains exactly four
`coord` fields and **no fourth control** for fragment x/y; `HLSQ_FS_CONTROL` has
no fragcoord bit; and `ZCOORD`/`WCOORD` are annotated as gating **z and w** only
— so b654 could never have produced an x. More importantly, the band's FS scale
is `1/w` with `w = gOP2M3BandW = 1242`, so `R = 0x80` means `r3.x = 621 = w/2`:
the **centre of the band's render target**, constant across all 4096 fragments.
The value handed to the fragment stage is a **per-primitive position**, not a
per-fragment one. There was never a ramp to find.

The remaining hypothesis was that the bypass in the band's own clip value —
`0x01bb0000`, which carries `VP_XFORM_DISABLE | PERSP_DIVISION_DISABLE`, logged
in every capture — leaves the rasteriser with no per-fragment window position to
report. fd3 never disables that transform. **b676 tested exactly that, and
nothing else**: a real viewport, NDC vertices, bits 20/21 cleared.

**b676 run 2 came back NEGATIVE, and it is a clean negative.** All four
preconditions held — the marker, `b676 NDCVERTS` proving the vertices took the
NDC branch, full geometry (40 scans, every one `sent 0`, no surviving sentinel),
and fo6's own dword measured twice. The output was `0x40800000`, **1 distinct in
4096** — byte-identical to b674, which ran with the bypass in place. So the
bypass is **exonerated**: it is not what deprives the fragment stage of a
per-fragment position.

Run 1 is recorded too (§7.227), because it was **invalid**: the band draw is
built by the client-quad branch, which returns unconditionally, so only the
transform half of the change applied and window coordinates were read as NDC —
the quad covered the right half of every row. Its verdict was `centre_survives`
as well, produced by reading **fo3's** dword because no histogram carried
fo6's. A right answer from an invalid boot is worse than a wrong one.

**Where that leaves stage 7.** Two readings remain and they are the only ones:
the coordinate is not generated for this primitive (the a306-vs-a3xx
divergence), or it is delivered somewhere this instrument has not looked —
`r4`–`r15` had **never been probed** (`r0` closed by b639, `r1`–`r3` by b674).

**b677 read r4-r12 for the first time (§7.229), and the harness refused.** All
four programs ran, retired and filled the box, but only two were histogrammed,
so the verdict is `partial_measurement` — not a finding. The capture's
full-surface scans show each program's dword uniform across 317,952 pixels with
**no ramp**, while the third `mul`'s source changed between cycles (`R=0x40` →
`0x80`), i.e. a live **per-draw** value rather than a per-fragment one. The
regid discriminator was mis-specified (wrong register comments, wrong expected
dwords, and a reference taken from earlier draws), so whether SRC1 selects a
register is still open. Next instrument needs a simultaneous in-draw reference
and full-surface attribution, fixture-validated before another boot.

**Distinctions this document has had to enforce repeatedly**, because each was
worth several boots:

- Constant-UV texture sampling working says nothing about per-fragment
  coordinates. Stage 6 and stage 7 are independent.
- A program being *present in a page* is not a program *executing*. b671 settled
  that the page a draw's **bind names** is what runs.
- `ok 1` is the call's return value; **the fences are the pipe's answer**. A
  verdict must require `fences 4/4`.
- A uniform `1 distinct` reading is not a failure and not a success — it is a
  statement that nothing varied, and it needs a positive control in the same
  boot to be readable at all.
- A boot whose output matches the previous boot's measures nothing about what
  changed.

## The reference architecture

Their runtime path, verbatim:

    Metal -> AdrenoMetal -> metal2vulkan -> Turnip -> Darwin KMD -> Adreno740

and the shader path, from their `AirNir` component:

    AIR -> SPIR-V -> NIR -> IR3

Read that carefully, because it answers the question I got wrong: **the Metal
driver is replaced, not the framework.** `AdrenoMetal` is a driver-side bundle
(`NativeAdrenoMetal`, `NativeOfflineAccelerator`, `OfflineMetalWire`) that
implements the driver ABI Metal.framework expects and lowers it to Vulkan; Turnip
does Vulkan; the KMD does the hardware. `AGXCompilerCore`-equivalent shader work is
done offline by `AirNir`, because **AIR is LLVM bitcode** — that is the whole trick,
and it is why a shader compiler for a foreign GPU is a project rather than a
miracle.

## What does not transfer to this device

Everything below must be redone for MSM8916, and each one is a different kind of
work:

| their A740 | our A306 | consequence |
|---|---|---|
| GMU firmware (`a740_zap.mbn` signed, `a740_sqe.fw`, `gmu_gen70200.bin`) | **no GMU at all** — a3xx drives RBBM/CP directly with `a300_pm4.fw` / `a300_pfp.fw` | simpler power model, different bring-up, different firmware to source |
| Arm-SMMU-v2 + per-instance page tables | **qcom IOMMU** (a3xx/a4xx generation) | different mapping code; bypass is available for bring-up |
| a6xx/a7xx PM4 command stream | a3xx PM4 | their packet encoders are not reusable |
| Turnip (Vulkan, a6xx+) | **Turnip has no a3xx backend** | see below |
| `RenderBox` (iOS 17) | `backboardd` + CoreAnimation (iOS 12) | different render server, different compositor contract |

The Turnip gap is the one that changes the shape of the plan. Turnip targets a6xx
and later; a3xx is served by freedreno's **Gallium** driver. Adding an a3xx Vulkan
backend means implementing the entire Vulkan object model for a GPU generation that
never had one — and we only have *one* GPU to support.

So for this device the chain should be shortened:

    Metal -> [our driver bundle] -> NIR -> ir3 -> [our KMD] -> A306

Skipping Vulkan removes the largest layer, and it is only possible because we are
not trying to be general. `metal2vulkan` exists in their stack because it lets them
reuse Turnip across GPUs; we do not need that generality.

## The ABI we have to implement — enumerated from our own cache

Extracted from `dyld_shared_cache_arm64` in the 12.5.7 image (the driver binary is
in the cache, not on disk — see the inventory below). These are the real names:

| symbol | meaning |
|---|---|
| `AGXPrincipalDevice` | the principal class Metal.framework instantiates (`NSPrincipalClass`) |
| `AGXA8CommandBuffer` | command buffer, A8 variant — the object every Metal call ends in |
| `AGXA8FragmentRenderContext` | render pass state |
| `AGXA8ComputePipeline` | compute pipeline |
| `AGXCompilerCore`, `AGXInliner` | **the shader compiler, LLVM-based, inside the driver** |
| `AGXHalZLSConfigGen1` | tiling / zero-bandwidth-clear configuration |
| `AGXAccelerator` | **the kernel service it matches** (no `IOGPU*` anywhere — iOS 12 predates IOGPU) |

That is a finite, enumerable surface — which is the first genuinely good news in
this workstream. And it tells us the kernel contract precisely:
`AGXAccelerator` + `IOAcceleratorFamily2` + `IOSurface`, none of which we stage
today.

### M0 result — the ABI counted, not estimated

`tools/dsc-peek.py` reads an image out of the cache in place (segments, ObjC class
and method names, C strings, local symbols) without reconstructing a Mach-O.
Against `AGXMetalA8`:

| | count |
|---|---|
| classes defined | **33** |
| protocols implemented | **34** |
| selectors | **931** |
| `__TEXT` | 728 KB |
| `__objc_const` | 50 KB |

The classes are the Metal object model itself, not a private layer:

```
AGXPrincipalDevice
AGXA8Device  AGXA8CommandQueue  AGXA8CommandBuffer
AGXA8Buffer  AGXA8Texture  AGXA8Heap  AGXA8Sampler
AGXA8RenderPipeline  AGXA8ComputePipeline  AGXA8DepthStencilState
AGXA8RenderContext  AGXA8FragmentRenderContext  AGXA8SampledRenderContext
AGXA8ComputeContext  AGXA8SampledComputeContext  AGXA8BlitContext
AGXA8VertexProgram  AGXA8FragmentProgram  AGXA8ComputeProgram  AGXA8WarpFunction
AGXA8IndirectCommandBuffer  AGXA8IndirectRenderCommand  AGXA8IndirectArgumentEncoder
AGXA8ThreadedRenderPass  AGXA8DebugContext  AGXA8TextureLayout  …
```

and `__objc_classname` also carries the protocol names it conforms to —
`MTLDevice`, `MTLCommandBuffer`, `MTLBlitCommandEncoder`, `MTLBuffer`,
`MTLTexture`, `MTLComputeCommandEncoder`, … **The driver's objects *are* the Metal
objects**: Metal.framework does not wrap a private device interface, it calls these
classes directly. So "implement the driver" means "implement 34 MTL protocols", with
no framework internals to reverse-engineer.

### The kernel contract is tiny, and it self-reports

The C strings in the image name the whole KMD interface:

```
acceleratorPort                                  <- IOKit connection to the service
IOConnectCallStructMethod method:%u for:%s       <- struct methods on a user client
getDriverInfo                                    <- the first call it makes
*** Could not query driver information from the KMD
__IOSurface / iosurface / iosurfacePlane / iosurfaceTextureAlignmentBytes
/BuildRoot/.../AppleEmbeddedGPUDrivers-133.6/Shared/Utility/agxs_driver_connection.cpp
```

So the driver opens `acceleratorPort`, calls struct method **`getDriverInfo`**, and
gives up with that exact message if it fails. Everything after that is discoverable
the same way: **the driver names the method and selector that failed**, so a stub
KMD that logs every struct method and returns success is a discovery loop, not a
reverse-engineering project.

That reframes M1: before any hardware, publish an `AGXAccelerator` service whose
user client answers `getDriverInfo` with plausible data, and read what the driver
asks for next. No A306 bring-up needed to start — the two run in parallel.

## Milestones, each with a decisive test

### M0 — interception (days, host-side only, no flash)

Extract `AGXMetalA8` from the dyld cache, dump its symbols and ObjC metadata,
then install a stub dylib under the same image path and log the first call.

**Decisive test:** one line printed from our code while SpringBoard starts. If we
cannot be loaded and called, nothing downstream matters and we have lost only a
few days.

Two ways to install: patch the image in the cache, or remove the image from the
cache so dyld falls back to the on-disk bundle (we control the image and the trust
cache; AMFI is stubbed).

### M1 — a device and one encoder (weeks)

Return a real `MTLDevice`, a command queue, and a render encoder. No drawing yet.

**Decisive test:** CoreAnimation stops failing at device creation, and the render
server stops refusing to composite. Note the reference's warning: **never return a
nil encoder** — the render server caches encoder methods, so a nil return poisons it
permanently rather than failing one frame.

### M2 — a backend that composites (weeks, and the first visible win)

CA's compositor needs blits, fills, alpha and simple transforms — not shaders.
Service that subset with **MDP5 layer pipes**, which we already program for the
panel and which have per-pipe scaling and blending.

**Decisive test:** a composed frame — status bar over an app over a wallpaper —
instead of the current "show the fullest client surface" heuristic.

This is the milestone that changes what the device *is*. It needs no shader
compiler, and it makes backboardd a real compositor.

### M3 — shaders (months)

`AIR -> SPIR-V -> NIR -> ir3`, following `AirNir`'s approach, plus the A306 KMD to
execute it. This is where the project becomes long, and it is only worth starting
once M2 proves the plumbing.

## Prerequisite running in parallel: the A306 KMD

Nothing above can execute without a kernel driver, and we have none for MSM8916
(`OP2GPU.cpp` is Adreno 430 / MSM8994 only, and is compiled out for us by its own
board guard — it is a donor, not a driver we have).

**Where the reference got to, and what that means for us.** The OnePlus 2 port did
not write a Metal driver against the AGX ABI at all. It linked **Mesa's freedreno**
and wrote a KMD that speaks the **msm DRM ABI**:

    op2mtl (C API)  ->  freedreno fd4 (Gallium)  ->  drmOpenWithType("msm")
                                                   ->  OP2GPUUserClient

with `hakios-drm`, a libdrm stand-in, translating `DRM_IOCTL_MSM_*` into
`IOConnectCallStructMethod` on that user client. Measured on their hardware: a
pixel-exact sysmem draw from an iOS 12 QuartzCore shader (`clear_frag`), one submit,
no hang. So the KMD contract is the ~13 msm selectors, not the 34 `MTL*` protocols —
those are the *userland* driver's problem, and Mesa already implements them.

For us the same shape works, and better than Turnip would: freedreno has an **a3xx
Gallium backend**, which is the generation we actually own.

### Settled A306 facts (each from a source, not from memory)

The device tree (`vivo.dtb`) and two public sources between them fix every constant:

```
qcom,kgsl-3d0@01c00000                       vivo.dtb
  reg        = <0x1c00000 0x10000>   reg_memory   <- MMIO, 64 KiB
               <0x1c10000 0x10000>   shader_memory
               <0x5c00c 0x8>         efuse (speed bin)
  chipid     = <0x3000600>           Adreno 306
  interrupts = <0 0x21 0>            SPI 33
  clocks     = GCC phandle 0x42: core_clk iface_clk mem_clk
               mem_iface_clk alt_mem_iface_clk gtcu_iface_clk
  vdd-supply = phandle 0x57          gdsc_oxili_gx
  iommu      = phandle 0x58          qcom,iommu@1f00000, secure-id 0x12 (18)
  pwrlevels  = 400 / 310 / 200 / 19.2 MHz

qcom,gdsc@185901c                    vivo.dtb  ->  GCC 0x1800000 + 0x5901c
```

and `drivers/clk/qcom/gcc-msm8916.c` gives the rest of the GCC page:

| register | byte offset | note |
|---|---|---|
| `oxili_gdsc` `.gdscr` | **0x5901c** | bit 0 SW_COLLAPSE, bit 31 PWR_ON |
| `gcc_oxili_gfx3d_clk` | **0x59020** | enable bit 0, halt bit 31 |
| `gcc_oxili_gmem_clk` | **0x59024** | GMEM; unused (sysmem only) |
| `gcc_oxili_ahb_clk` | **0x59028** | register-interface clock |
| `gfx3d_clk_src` `.cmd_rcgr` | **0x59000** | M/N/D at +4/+8/+0xc, CFG at +0x10 |

**The trap in that table.** `gfx3d_clk_src`'s parent map is *not* in the order the
parent list is written:

    { P_XO 0, P_GPLL0_AUX 3, P_GPLL1 1, P_GPLL2_AUX 2 }

so 400 MHz is `src_sel = 3, div = 2` (`CFG_RCGR = 0x103`), not `src_sel = 1`. Writing
1 there selects GPLL1, which is not the GPU's parent at all. This is exactly the
class of error the "settle it from source" rule exists for, and it is why the stage A
driver **reads** the rate and does not write it.

Note also that MSM8916 has **no RPM clock vote** for the GPU — the A430 needed one
(`op2_rpm_power_on_gfx`) or the core clock stayed off and VBIF writes hung the bus.
Here the clock is a GCC branch and the rate an RCG, both local.

### a3xx register file, from Mesa's `a3xx.xml` (dword offsets)

| register | dword | a4xx equivalent | |
|---|---|---|---|
| `RBBM_HW_VERSION` | 0x0000 | — | identification |
| `RBBM_HW_RELEASE` | 0x0001 | — | |
| `RBBM_SW_RESET_CMD` | 0x0018 | 0x022 | |
| `RBBM_STATUS` | 0x0030 | 0x191 | idle/busy bits |
| `RBBM_INT_0_MASK` | 0x0063 | 0x037 | |
| `RBBM_GPU_BUSY_MASKED` | 0x0088 | 0x17a | |
| `RBBM_PERFCTR_CTL` | 0x0080 | 0x170 | |
| `RBBM_AHB_ERROR_STATUS` | 0x0027 | 0x18f | |
| `CP_RB_BASE` | 0x01c0 | 0x200 | ring |
| `CP_RB_CNTL` | 0x01c1 | 0x201 | |
| `CP_RB_RPTR_ADDR` | 0x01c3 | 0x203 | |
| `CP_RB_RPTR` / `WPTR` | 0x01c4 / 0x01c5 | 0x204 / 0x205 | |
| `CP_PFP_UCODE_ADDR/DATA` | 0x01c9 / 0x01ca | 0x223 / 0x224 | |
| `CP_ME_CNTL` | 0x01f6 | 0x22d | halt bits |
| `CP_ME_RAM_WADDR/DATA` | 0x01f8 / 0x01fa | 0x225 / 0x227 | |
| `CP_DEBUG` | 0x01fc | 0x22c | |
| `RB_GMEM_BASE_ADDR` | 0x0cc0 | 0xcc0 | same |

Two things this table settles that the A430 notes got wrong for us: the CP block is
at **0x01c0–0x01fc**, not 0x200–0x22d, and `RBBM_STATUS` is at 0x0030, not 0x191.
`RBBM_POWER_CNTL_IP` / `RBBM_POWER_STATUS` (the a4xx "SP/TP power" dance) **do not
exist** on a3xx; neither does `UCHE_CACHE_WAYS_VFD`.

Everything stage B writes, with the same dword convention (verified against
`a3xx.xml` and `adreno_common.xml` from the Mesa 25.0.7 tarball, not from memory):

| register | dword | value written | |
|---|---|---|---|
| `VBIF_ROUND_ROBIN_QOS_ARB` | 0x3049 | `0x3` | **a306 needs three VBIF regs, not the a330 block** |
| `VBIF_OUT_RD_LIM_CONF0` | 0x3034 | `0xa` | |
| `VBIF_OUT_WR_LIM_CONF0` | 0x3035 | `0xa` | |
| `RBBM_CLOCK_CTL` | 0x0010 | `0xaaaaaaaa` | a306/a305b/a306a value; a330 is `0xbffcffff` |
| `RBBM_SP_HYST_CNT` | 0x0012 | `0x10` | |
| `RBBM_WAIT_IDLE_CLOCKS_CTL` | 0x0033 | `0x10` | |
| `RBBM_AHB_CTL0` / `CTL1` | 0x0020 / 0x0021 | `0x1` / `0xa6ffffff` | error reporting |
| `RBBM_RBBM_CTL` | 0x0100 | `0x00030000` | power counters |
| `RBBM_INTERFACE_HANG_INT_CTL` | 0x0050 | `0x00010fff` | |
| `UCHE_CACHE_MODE_CONTROL_REG` | 0x0e82 | `0x1` | 64-byte cacheline |
| `CP_PROTECT_CTRL` | 0x045e | `0x7` | before the windows |
| `CP_PROTECT(0..12)` | 0x0460+i | 13 values | see below |
| `CP_QUEUE_THRESHOLDS` | 0x01d5 | `0x000e0602` | IB1=2, IB2=6, ST=14 |

The 13 `CP_PROTECT` values are themselves register addresses in dword units with
permission bits on top, which is a free cross-check on the offsets above:
`0x610007d8>>2 = 0x1f6` = `CP_ME_CNTL`, `0x61001178>>2 = 0x45e` = `CP_PROTECT_CTRL`,
`0x64001180>>2 = 0x460` = `CP_PROTECT(0)`. Three independent agreements.

### Firmware

`a300_pm4.fw` (9,220 B = 2,305 words) and `a300_pfp.fw` (1,156 B = 289 words), from
`linux-firmware` under `qcom/` — not the repo root, which 404s. The reference's
`a420_*` blobs are the wrong generation and 4× the size on the PFP side.

They are **not** pasted into the source. `tools/mk-ucode.py` reads the two blobs and
emits `xnu/iokit/Kernel/arm/OP2GPU8916Ucode.h`, recording each file's sha256 in the
header. 2,594 words typed by hand would be a GPU that loads "fine" and faults on the
first packet, with no way to tell the two apart from a log. Cross-check that the
header is byte-exact: `gOP2A300Pfp - gOP2A300Pm4` must equal 9,220.

Word 0 of each blob is 0 and is skipped by the loader (mainline's loop is
`for (i = 1; i < len; i++)`), so the arrays hold the files verbatim and the version
words stay at index 1 (PM4) and index 5 (PFP). **The read-back must apply the same
shift**: `CP_ME_RAM_WADDR = 0` then pushing words 1..n-1 means RAM address *k* holds
file word *k+1*. Comparing them unshifted reports every word as mismatched, which
looks exactly like a dead CP.

### Stage A: what exists now

`xnu/iokit/Kernel/arm/OP2GPU8916.{h,cpp}` — gated behind `op2_gpu=1`, publishes a
service named `OP2GPU` (the name the ported libdrm shim looks up) with
`ChipID = 0x03000600`. It:

1. maps GCC 0x01859000 and the GPU 0x01c00000,
2. reads GDSCR, clears SW_COLLAPSE if needed, **polls PWR_ON** — and if PWR_ON never
   comes, stops there rather than reading a core-clocked block with its clock off
   (on MSM8994 that class of access cost a SoC reset),
3. enables `oxili_ahb` then `oxili_gfx3d`, each verified by its own halt bit,
4. reads and logs the RCG's src/div **without writing it**,
5. reads `HW_VERSION`, `HW_RELEASE`, `HW_CONFIG`, `RBBM_STATUS`, `AHB_ERROR_STATUS`.

**Decisive test:** one boot with `op2_gpu=1` shows a plausible `HW_VERSION` and
`RBBM_STATUS` with `idle=1`. That is the first time this kernel has ever touched the
GPU, and everything after it — ring, microcode, fences, then Mesa — depends on it.

**Result on silicon (b271):** `GDSCR=0x00222001` (domain collapsed by aboot — our
sequence brought it up), both branch clocks out of halt, `HW_VERSION=0x00060000`,
`HW_RELEASE=0x79f00000`, `RBBM_STATUS=0xc0008001 idle=1`, `ahb_error=0`.

**A decode bug that mattered.** Stage A logged `gfx3d_clk_src cmd=0x0 cfg=0x0` and I
concluded the core clock root was off. It was reading the wrong register: `clk-rcg2.c`
puts `CFG_REG` at `cmd_rcgr + 0x4`, and `+0x10` is `D_REG`, which is legitimately 0
for an even divider. `CFG_REG 0x4` was then confirmed against the driver source. So
the "clock is off" premise was an artifact, and stage B does **not** write a rate —
writing one on a bad premise is how you get a GPU at the wrong speed for no benefit.

### Stage B: program the block, load the microcode

Order is mainline `a3xx_hw_init()` with its a306 branches taken. One thing that came
out of reading it rather than assuming: a306's VBIF setup is **three** registers, not
the fifteen-register a330 block — writing those would be another chip's tuning.

1. read `CP_ME_CNTL` / `CP_ME_STATUS` (pre-state),
2. **soft reset** (`RBBM_SW_RESET_CMD` 1 → read → 0) and poll `RBBM_STATUS` idle.
   Not ceremony: aboot ran this GPU for the boot splash, so the ME may still be
   executing aboot's microcode against aboot's ring. Writing `CP_ME_RAM_*` while it
   runs is undefined, and `CP_PROTECT` would fault packets mid-flight. The reset is
   what makes "the ME is halted" true rather than assumed.
3. VBIF (3), RBBM tuning, `RBBM_CLOCK_CTL`, `CP_PROTECT_CTRL` + 13 windows,
4. `CP_DEBUG` = `DYNAMIC_CLK_DISABLE | MIU_128BIT_WRITE_ENABLE`, then PM4 ucode, then
   PFP ucode, then `CP_QUEUE_THRESHOLDS`,
5. read back: all 13 `CP_PROTECT`, `CP_QUEUE_THRESHOLDS`, `CP_DEBUG`, the whole PM4
   RAM (2,304 words, shifted), `CP_ME_CNTL`, `CP_HW_FAULT`, `CP_PROTECT_STATUS`.

**Deliberately not done, with reasons:**

- `CP_RB_CNTL` / `CP_RB_BASE` / `CP_ME_CNTL = 0` / `CP_ME_INIT`. The CP fetches from
  `CP_RB_BASE`, which here is an IOVA behind `gfx_iommu`. With no IOMMU programmed and
  no ring, unhalting the ME makes it fetch from address 0 → garbage opcodes →
  `CP_AHB_ERROR_HALT`, which wedges register access to the whole GPU block. So the
  microcode is loaded and verified **with the ME left halted**. That is stage C, and
  it needs the IOMMU first.
- `RBBM_INT_0_MASK` is written **0**, where mainline writes `A3XX_INT0_MASK`. Nothing
  in this kernel services GPU SPI 33, so unmasking only leaves the line asserted with
  no owner. Error *reporting* (`RBBM_AHB_CTL0/1`) stays on — that lands in
  `RBBM_AHB_ERROR_STATUS`, which we can read.

**Decisive test:** `CP_PROTECT 13/13` read back, `QTHRESH=0x000e0602`,
`CP_DEBUG=0x0a000000`, CP RAM read-back matches all 2,304 words, `CP_ME_CNTL` halted,
`CP_HW_FAULT=0`, `ahb_error=0`. That proves the CP subsystem is functional and the
firmware is correct — everything except execution.

**Result on silicon — stage B passes.**

```
before:     CP_ME_CNTL=0x50000000 halted=1 ME_STATUS=0x86a6b4a9
proceeding: CP_ME_CNTL=0x50000001 halted=1
bimc_gfx running after 10 us / bimc_gpu running after 0 us
B: vbif 1/3 -> 2/3 -> vbif done
PM4 ucode 2304 words loaded (ver 0x003ff041), PFP 288 words (ver 0x003ff016)
CP RAM read-back matches all 2304 words
CP_PROTECT 13/13 read back, QTHRESH=0x000e0602 (want 0x000e0602) CP_DEBUG=0x0a000000
CP_ME_CNTL=0x50000001 halted=1 ME_STATUS=0xb8193250 HW_FAULT=0x00000000 PROTECT_STATUS=0x00000000
post-program RBBM_STATUS=0x80004001 idle=1 ahb_error=0x00000000
stage B complete
```

The a300 microcode is in the Adreno 306's command processor and reads back
byte-exact. The boot also reaches `DISPLAY HAND-OFF TO USERLAND`.

### What actually killed the boot, and the clock that fixed it

The first three attempts died at t≈5 s. The **live console is not authoritative**
here: its TX buffer loses whatever is queued when the device resets, so the visible
end of the log is not the death point. The ramoops ring is what pins it.

Isolation, one flag at a time through `op2_gpu` as a bitmask (bit 0 probe, bit 1
tuning, bit 2 VBIF) — using the existing argument because the cmdline is at 248 of
255 bytes and `mkimages.sh` refuses to build over 255:

| `op2_gpu` | VBIF | tuning | result |
|---|---|---|---|
| 1 | off | off | stage B complete, ucode 2304/2304 |
| 3 | off | **on** | stage B complete, `CP_PROTECT 13/13`, `ahb_error=0x9c` |
| 5 | **on** | off | **died on the first VBIF write**, no `vbif 1/3` |
| 7 | on | on | stage B complete |

**Cause: a missing clock, not a bad write.** The device tree lists **six** clocks for
`kgsl-3d0` — `core_clk, iface_clk, mem_clk, mem_iface_clk, alt_mem_iface_clk,
gtcu_iface_clk` — and stage A only ungated two of them. `mem_iface_clk` is
`gcc_bimc_gfx_clk` (`enable_reg = halt_reg = 0x31024`, i.e. GCC **0x1831024**, a
*different* GCC page from the oxili page at 0x1859000), and VBIF is clocked from it.
Writing VBIF with the AXI side gated hangs the bus. Ungating it first makes all three
VBIF writes land.

Two lessons worth keeping:
- **The DTB's clock list is a checklist.** "Two clocks came out of halt" was true and
  still incomplete; the hang was the four we never asked about.
- `ahb_error=0x9c` appears only once `RBBM_AHB_CTL0/1` error reporting is on. With
  tuning off that register reads 0 because nothing is recording, not because nothing
  happened — the absence of an error counter is not the absence of an error.



### Stage C1: the GPU SMMU is TrustZone-owned

`vivo.dtb` gives `qcom,iommu@1f00000` `qcom,iommu-secure-id = <0x12>` (18) — the
same secure id the reference port found on MSM8994. So its page tables cannot be
built from the non-secure side; TZ must be asked through SCM.

**Do not read the SMMU global register space.** The reference measured that doing so
resets the SoC. That kills the obvious recon step ("peek at the IOMMU to see if aboot
left it configured") — it is the one thing not to try.

**SCM works on this device, and TZ answers.** b281, read-only queries only:

```
OP2 GPU8916: TZ GET_FEAT_VERSION available=1 rc=0
OP2 GPU8916: TZ MP version=0x00401000 (1.1.0) rc=0 need>=1.1.1
OP2 GPU8916: TZ PTBL_SIZE=94208 status=0 rc=0
```

The version is **1.1.0, not the reference's 1.1.1**, and that selects a different
sequence rather than blocking one: the reference only issues `SET_CP_POOL_SIZE` when
TZ MP >= 1.1.1, so on 1.1.0 that call is not required and `PTBL_INIT` follows
`PTBL_SIZE` directly. Pool request is 92 KiB here (148 KiB on MSM8994).

So C1 decomposes into: `PTBL_SIZE` (done) → allocate 92 KiB contiguous, hand the
**physical** address to TZ → `PTBL_INIT` → `restore_sec_cfg(18, ctx 0)` and
`(18, ctx 1)`. Afterwards the reference found the context banks readable with
`SCTLR = 0`, i.e. **bypass with physical addresses** — which means C2's ringbuffer may
need no page tables at all.

#### C1 result — closed on silicon (b284)

All of it ran, in order, and the SoC stayed up:

```
TZ MP version=0x00401000 (1.1.0) rc=0
TZ PTBL_SIZE=94208 status=0 rc=0
SMC PTBL_INIT(phys 0x91b40000, 94208) rc=0 ret=0
SMC restore_sec_cfg(18, ctx 0) rc=0 ret=0
SMC restore_sec_cfg(18, ctx 1) rc=0 ret=0
CB0 gfx3d_user SCTLR=0x30000000 M=0 TTBR0=0x00000000 FSR=0x00000000 FAR=0x00000000
CB1 gfx3d_priv SCTLR=0x30000000 M=0 TTBR0=0x00000000 FSR=0x00000000 FAR=0x00000000
both GPU contexts are in BYPASS - the GPU uses physical addresses, no page tables needed from us
```

`SCTLR.M = 0` on both banks, `TTBR0 = 0`, no fault recorded. The guess in the
paragraph above is now a measurement: **C2 does not need an IOMMU page table, an
iova allocator, or an SMMU driver.** The GPU's addresses are physical.

That is a large deletion from the plan, and it is also the reason the rest of C2 is
small: a 32 KiB ring at a physical address the CP reads directly, plus cache
maintenance on the CPU side.

#### The clock that had to be ungated, again

b283 read the context banks *without* ungating the SMMU's own clocks and **reset the
SoC** — the ring ended mid-line at `OP2 GPU8916: SMMU secur`, which is the same
signature as the VBIF hang earlier (`mem_iface_clk`). `vivo.dtb` names the pair on
`qcom,iommu@1f00000` as `iface_clk` and `core_clk`; mainline `msm8916.dtsi` calls
them `GCC_SMMU_CFG_CLK` and `GCC_GFX_TCU_CLK`. In `gcc-msm8916.c` both are
`clk_branch2` and — the trap — **share one enable register**:

```
gcc_gfx_tcu_clk   .enable_reg = 0x4500c  mask BIT(2)   .halt_reg = 0x12020
gcc_smmu_cfg_clk  .enable_reg = 0x4500c  mask BIT(12)  .halt_reg = 0x12038
```

So the write is a read-modify-write of one bit, and the proof of success is the
separate halt register clearing (`clk_branch2_ops` halts on bit 31):

```
smmu_cfg running after 0 us (halt=0x20008000, en=0x00001000)
gfx_tcu  running after 0 us (halt=0x00004ff0, en=0x00001004)
```

Writing the whole register would have clobbered the other branch — and, given what
`0x4500c` gates, probably the display. This is the third block on this SoC that
resets the device when touched with its clock gated; the rule that now holds is
**read the DTB's clock list before the first register access, not after it hangs.**


SCM plumbing is not new work: `xnu/iokit/Kernel/arm/OP2GPU.cpp` already carries a
working `op2_gpu_scm()` (SMCCC 32-bit SIP, `SCM_INTERRUPTED` retried, bounded) plus
the whole TZ MP sequence from the a4xx port. It was ported into `OP2GPU8916.cpp` for
the query.

### Stage C2: the ringbuffer path works end to end (closed, b292)

**Result on silicon.** The ME executes, and a packet it runs writes memory:

```
scratch=0xc0ffee01 exec=1 | mem cached=0xbeef5678 uncached=0xbeef5678
                            want=0xbeef5678 fill=0xdeadbeef  RPTR=5 WPTR=5
RBBM=0x00000001 HW_FAULT=0x00000000 AHB_ERR=0x00000000 INT0=0x00000000
scratch AND memory both landed - the ringbuffer path works end to end
```

`RB_CNTL = 0x0800000c` (`BUFSZ(12) | NO_UPDATE`) and `RB_BASE` read back as written;
`RPTR` advances by exactly the packet size. `BUFSZ = log2(bytes/8)` (12 → 4096
quadwords = 32 KiB), taken from our own a4xx driver.

**The thing that actually blocked it: the GPU's memory-interface clock.**

`gcc_bimc_gfx_clk` / `gcc_bimc_gpu_clk` were enabled *inside the VBIF-tuning flag*
(`op2_gpu` bit 2), on the old reasoning that "VBIF buys nothing yet". That is wrong:
`vivo.dtb` lists six clocks for `kgsl-3d0` and `mem_iface_clk` is one of them — it is
the GPU's memory interface, not a tuning knob. With it gated the ME did not execute
**at all**; b289 measured `scratch=0x00000000 exec=0`. Enabling it unconditionally in
`programBlock()` produced `exec=1` immediately (b290). It also cleaned `RBBM_STATUS`
from `0xc000c001` to `0x00000001`.

**How that was proved, and why it took so long.** `RPTR` advancing looks exactly like
execution and is not: it is the PFP. The discriminator is a **type-0 PM4 register write
to `CP_SCRATCH_REG0`** (dword `0x0578`), which the CPU reads back — borrowed from the
reference's G0 "write probe". It is GPU-internal, so it tests execution with no
dependence on VBIF, the SMMU or DRAM. That is what turned "the write path is broken"
into "the ME never ran", and it retired four boots of wrong hypotheses.

**Two more traps, both silent:**

1. **`CP_MEM_WRITE` on a3xx takes a 32-BIT address** — header, address, value. The
   64-bit form (`addr_lo, addr_hi, value`) writes **zero**, not nothing: with only two
   payload dwords the CP takes them as `ADDR_LO`/`ADDR_HI` and finds no data words.
   b292 sent both forms into a page pre-filled with `0xdeadbeef` and the difference was
   unmissable. A zero-filled page could never have shown it — which is why the status
   page is now pre-filled with a pattern.
2. **Reading a block whose clock is gated resets the SoC.** b289 read `VBIF_CLKON`,
   `ARB_CTL` and `GATE_OFF_WRREQ` while `gcc_bimc_gfx_clk` was still off: every register
   read `0x00000000` and the boot died. Third instance of this law (b283's context
   banks, the original VBIF hang). The zeros were a symptom of an unclocked block, not
   a value — and the reads themselves were the fault.

**A retraction.** An earlier reading of `CP_MEQ_ADDR` treated `MEQ=0` as "the queue is
empty, so the ME drained it". `CP_MEQ_ADDR` is a read-*index* register that defaults to
0, so that inference was never valid. It sent one boot down a false path.

**Also invalid, in hindsight:** every memory-write test from b285 to b289 happened while
the ME was not executing, so none of them was evidence about the write path at all.

### Stage C3: the 3D pipe (in progress)

C2 left a working submit path: allocate → program `CP_RB_*` → write packets → unhalt →
poll a fence. C3 has to turn that into a draw.

#### First, a correction to the plan above

The earlier version of this section said C3 needs "`RBBM_POWER_CNTL`-class block power".
**a3xx has no `RBBM_POWER_CNTL` at all** — it is an a4xx register (the reference's
`RBBM_POWER_CNTL_IP`, `OP2GPU.cpp:406`, which powers SP/TP *inside* the core). On a306 the
3D blocks are powered by the oxili GDSC and clocked by `oxili_gfx3d`, both already on since
stage A. So there is no in-core power gate to poke, and the a4xx recipe must not be copied
here — looking for that register would have wasted a boot on a write to an undefined offset.

#### The a3xx register map, recovered

Worth recording because the source is no longer obvious:

- **mesa 23.0 and later ship a stripped `a3xx.xml`** (84 KB, 376 registers, RBBM and CP
  only) — fd3 was dropped, so `UCHE`/`SP`/`TPL1`/`GRAS` definitions are simply gone.
  Extracting it from mesa 25.0.7 or 23.1.9 and concluding "a3xx has no UCHE registers" is
  wrong; the file is incomplete, not the hardware.
- **mesa 22.3.6 still has the full file.** `archive.mesa3d.org` only keeps 23.x, but
  Debian's pool has `mesa_22.3.6.orig.tar.gz`. That is where the map below came from.
  Cheaper than a tarball, and reproducible: the GitLab API serves single files at a tag, so
  the 2d work needed no download at all —
  `https://gitlab.freedesktop.org/api/v4/projects/176/repository/files/<urlencoded path>/raw?ref=mesa-22.3.6`,
  with `src/freedreno/registers/adreno/a3xx.xml` (note the `adreno/` component in 22.3.6) and
  `src/gallium/drivers/freedreno/a3xx/fd3_*.c`. `gen_header.py` in the same directory is what
  turns `shr=` into a shift, so a packing rule can be read off the generator instead of guessed.
  The generator itself (`gen_header.py`) and the driver are the two halves: the XML says what a
  field means, the driver says what value it is given.
- **Offsets are in DWORDS, not bytes.** Byte address = offset × 4. Three independent
  cross-checks: `CP_ME_CNTL` 0x1f6 → 0x7d8 matches `a3xx_hw_init()`'s protect window
  `0x610007d8 >> 2`; `RBBM_INT_0_STATUS` 0x64 → 0x190; `VBIF_CLKON` 0x3001 → 0xc004.

Two register windows, which is why the same block name appears twice:

| window | dwords | bytes | holds |
| --- | --- | --- | --- |
| control | 0x0000–0x0f09 | 0x0000–0x3c24 | RBBM, CP, VSC, PC, GRAS, RB, SQ, HLSQ, SP, VFD, VPC, UCHE, TP |
| pipe | 0x2040–0x2343 | 0x8100–0x8d0c | GRAS, RB, VGT, PC, HLSQ, VFD, VPC, SP, PA, TPL1 |
| — | 0x3001–0x307c | 0xc004–0xc1f0 | VBIF |

#### Step 1 (b294): an indirect buffer, and the first packet a 3D block must answer

Deliberately **not** a draw. A draw is hundreds of register writes — HLSQ state uploads,
two shaders, VSC/GRAS/RB/PC setup, a render target — and a hang anywhere in it says nothing
about *which* write hung the pipe. So step 1 adds exactly two new things:

1. **`CP_INDIRECT_BUFFER`** (op `0x3f`, payload = 32-bit physical address + size **in
   dwords**). Proven by memory writes that exist only inside the IB, plus a `CP_MEM_WRITE`
   *after* the IB in the ring, which is the only evidence that the CP came back.
2. **`CP_EVENT_WRITE(CACHE_FLUSH_TS)`** (op `0x46`, event `4`). The CP must issue a flush,
   wait for UCHE to acknowledge, and only then write the value — so a landing value means
   the CP completed a handshake with a 3D block. This is the real C3 threshold.

`CP_WAIT_FOR_IDLE` is left out on purpose: it retires only when the engine reports idle, and
we do not yet know that it ever will. A wait that never retires would block the ring and
destroy the evidence from (1) and (2) in the same boot.

Ordering is by destructiveness, not by convenience. The reference measured that once
`CACHE_FLUSH_TS` was issued before the 3D blocks were up, **no later memory write ever
landed** — the pipe wedged. So the flush goes last, a write follows it, and every result is
logged the moment it is known. One boot then separates three outcomes:

| `pre` | `flush` | `post` | reading |
| --- | --- | --- | --- |
| ✓ | ✓ | ✓ | CP↔UCHE handshake works; the 3D front end answers |
| ✓ | ✗ | ✓ | the event was dropped, not fatal |
| ✓ | ✗ | ✗ | the CP stopped at the flush — same wedge as a4xx |

Two smaller instruments come free in the same boot:

- **`RBBM_STATUS` decoded per block.** Bit 0 is "always on" (idle); bits 1–31 are per-block
  busy flags (ME, PFP, VBIF, TSE, RAS, RB, VFD, VPC, **UCHE**, **SP**, **TPL1**, MARB, VSC,
  ARB, HLSQ). This is the cheapest way to see how far into the pipe a packet got, and it
  costs one register read.
- **A CPU-side UCHE invalidate** (`UCHE_CACHE_INVALIDATE0/1`, dwords 0x0ea0/0x0ea1 → bytes
  0x3a80/0x3a84; `INVALIDATE1 = (1<<28) | (1<<31)` for a whole-cache invalidate). Weaker
  evidence than the flush — it proves the block answers register writes, not that the CP
  can talk to it — but it is independent, and it is the mechanism a3xx actually uses for
  cache maintenance: `fd3_emit_cache_flush()` writes these two registers rather than
  sending a PM4 event.

#### Step 1 result — closed on silicon (b294)

```
C3: IB 0x91b0f000 15 dw, status 0x91b19000; submit at ring[5] -> WPTR 11
C3: scratch=0xc3ffee03 pre=0xc3000001 flush=0xc300000f post=0xc3000002
    alive=0xc3000003 ringtail=0xc3000004 (fill=0xc3c3c3c3)
C3: RPTR=11 WPTR=11 HW_FAULT=0x00000000 INT0=0x00000000 AHB_ERR=0x0000009c
C3: RBBM_STATUS=0x80004001 [NRT,BUSY]
C3: the CP follows an indirect buffer and returns from it - IB addressing and
    dword sizing are right
C3: CACHE_FLUSH_TS retired - the CP completed a flush handshake with UCHE,
    so the 3D front end answers
```

Every one of the six words landed, and `RPTR == WPTR == 11` — the CP consumed the whole
submission including the return from the IB. So:

- **`CP_INDIRECT_BUFFER` works**, with a 32-bit physical address and a size in dwords.
  Confirmed empirically, which is what the two-source reasoning above was for.
- **The CP can complete a `CACHE_FLUSH_TS` handshake with UCHE.** This is the first time in
  the port that a 3D block has been required to answer, and it did. It is *not* the same as
  "the 3D pipe is initialised": the flush is a UCHE operation, and says nothing about
  VSC/GRAS/RB/SP. But the front end is not dead, which was the open question.
- **The a4xx wedge did not reproduce.** On the reference, `CACHE_FLUSH_TS` before 3D init
  stopped every later memory write. Here `post` and `alive` both landed after it. Most
  likely because a3xx has no in-core SP/TP power gate to be closed — see the correction
  above.

One instrument behaved as a command register rather than a register: `UCHE_CACHE_INVALIDATE0/1`
read `0` both before and after writing `0x90000000`. `UCHE_CACHE_MODE_CTL` read back `1`
(the value stage B wrote), so UCHE reads do work — the invalidate pair simply self-clears.
Do not read that as "the write failed".

`AHB_ERR=0x9c` is non-zero and **pre-existing**: it is already `0x9c` at the end of stage B,
before any of this code runs, and is unchanged by the ring or the IB. Not a symptom of C3.

#### Step 2a: which blocks answer, and one that bites (b295–b297)

Before pushing a draw through blocks the port has never touched, it is worth knowing which of
them are reachable at all. A draw that hangs says nothing about *where*, and there is no hang
recovery yet (that is C4). So the probe is a write followed by a read back on one register per
block — `PERFCOUNTER0_SELECT` where the block has one (writable, readable, and it only chooses
what a counter counts, so writing it cannot affect rendering), and a real config register for
VSC, which does not.

**b295 got the method wrong, in an instructive way.** It wrote `0x5a5a0000|i` and required the
read back to equal it. Eleven of twelve blocks "failed" — yet each one had echoed the *low
half* of the write:

```
UCHE dw 0x0e84 wrote=0x5a5a0001 read=0x00000001
VSC  dw 0x0c01 wrote=0x5a5a0002 read=0x00000002     ... all eleven alike
TPL1 dw 0x2340 wrote=0x5a5a000b read=0x5a5a000b     the only full echo
```

A dead block cannot echo anything. That is **unimplemented-bit masking**: a
`PERFCOUNTER0_SELECT` implements only its low bits, so the `0x5a5a` half reads back zero. The
"11 dead" verdict was an artefact of an equality test against a full 32-bit write — and the
control "failed" for the same reason, because its low half was `0x0000`.

> **Rule.** A register write/read probe must be *width-agnostic*: write three different small
> values and require the read back to take more than one of them. That works for a 1-bit field
> and a full 32-bit register alike, and a register that ignores writes cannot pass it. And take
> the positive control from a register known to be full-width (`CP_SCRATCH_REG0`), not from the
> same class as the thing under test — otherwise a systematic property of the register class
> looks exactly like a dead block.

**b296/b297, with that fixed, give a clean answer for the control window:**

```
C4: control CP_SCRATCH_REG0 read back a full 32-bit value
C4: VSC  dw 0x0c01 ... w5->0x5 w2->0x2 w0->0x0 REACHABLE
    PC 0x0c48, GRAS 0x0c88, RB 0x0cc6, HLSQ 0x0e00, SP 0x0ec4,
    VFD 0x0e44, VPC 0x0e64, UCHE 0x0e84, TP 0x0f04        all REACHABLE
```

**Ten of ten 3D blocks in the control window (dwords 0x0c00–0x0f09) answer reads and writes
from the CPU.** That is the aperture a draw's state can be programmed through.

**The pipe window (dwords ≥ 0x2000, bytes ≥ 0x8000) is a different story and is left alone.**
b295 read `TPL1_TP_VS_TEX_OFFSET` (dw 0x2340) and survived a full boot. b296 and b297 both
reset the SoC at that same entry once the probe wrote a different sequence (5, 2, 0 rather than
one value). So the hazard there is value- or sequence-dependent, and it is not understood.
It is not worth more boots to find out: **the draw programs those registers through the CP as
type-0 packets**, which is how freedreno does it, so the CPU never needs that aperture. The
sweep table now stops at TP and says so.

One methodological note that cost a boot to learn: b296's console died *mid-line*, which cannot
distinguish "the last line was truncated" from "the next access killed it". b297 added a line
printed *before* each pipe-window touch, which is what made the culprit nameable. Any probe
whose failure mode is a bus hang needs the announcement before the touch, not after.

#### Step 2: the first draw

Now the real work. The pipe has never executed a draw, and a draw is where a hang has no
localisation — so it goes in sub-steps, each closed by its own `CP_MEM_WRITE` fence. The last
fence that lands names the step that failed:

| sub-step | what it adds | fence proves | state |
| --- | --- | --- | --- |
| 2a | block reachability sweep (CPU side, no fence) | — ten of ten control-window blocks answer | **closed, b296/b297** |
| 2b | VS+FS uploaded to HLSQ (`CP_LOAD_STATE`) | the state path accepts programs | **closed, b305/b306** (head skip fixed in b308) |
| 2c | VSC/GRAS/PC/RB/VFD minimal state | the 3D registers accept a draw config | **closed, b314** |
| 2d | `CP_DRAW_INDX` into a bypassed target | the pipe rendered a pixel into memory | **folded into 2e as its step 0** (never run on its own) |
| 2e | the same draw as a ladder, read back after each | which register group the pixel actually needed | **closed (b319–b337) — the answer is not a register, and the hang was never the pipe.** Every sourced state group retires with `changed 0`, and from b329 to b336 the draw appeared to wedge the CP. b337 showed why: the wedge was a `CP_EVENT_WRITE` timestamp in the same submission as a real draw. Remove it and a one-vertex draw **retires, `fences 4/4`, `me=0`**, on the identical state — the state has been right since b333. What is left is the original 2c question, now measurable: **the draw retires and no fragment reaches the RB** |

2a moved ahead of the state upload on purpose: it costs one boot and answers "does this
aperture work at all" before any of the state encoding is written. A draw that hangs inside
a block nobody has ever touched is indistinguishable from a wrong packet.

The recipe source is `/tmp/mesa-src/src/gallium/drivers/freedreno/a3xx/` — `fd3_emit.c`
(state), `fd3_draw.c` (the draw packet, 170 lines), `fd3_gmem.c` (binning and resolve),
`fd3_program.c` (shader upload). That tree is from an older mesa, before fd3 was removed;
it is the only complete a3xx draw implementation available anywhere.

#### 2b: the upload has to follow the configuration (b298)

The first attempt sent four `CP_LOAD_STATE` packets — vertex program, vertex constants,
fragment program, fragment constants — each closed by its own fence. **All four fences failed
while the CP consumed every dword** (`RPTR` 5 → 81), and `AHB_ERR` moved off its pre-existing
`0x9c` to `0x36110004`. C2's fence in the same boot landed, so the ring was fine.

The cause is an ordering dependency I had backwards. `CP_LOAD_STATE`'s destination is derived
from `SP_VS_LENGTH_REG` and `SP_VS_OBJ_OFFSET_REG`, which are zero at reset — so HLSQ was told
to store a program into a zero-length buffer. freedreno's order is the opposite of mine:
`emit_shader()` sits at `fd3_program.c:420`, after `HLSQ_CONTROL_0..3`, `HLSQ_VS/FS_CONTROL`,
`SP_SP_CTRL`, `SP_VS_LENGTH`, `SP_VS_CTRL_REG0..2`, `SP_*_OBJ_OFFSET` and `SP_FS_OUTPUT`.

That also **collapses two milestones into one**. Those configuration registers live in the pipe
window (dwords `0x2200`–`0x22ff`), the aperture that reset the SoC on CPU access, so the upload
cannot be tested without CP type-0 writes reaching that window first. The step that was going
to isolate "does HLSQ accept an upload" turns out to require both mechanisms at once.

The IR3 encodings used are now **ground-truthed rather than derived**. Mesa's own test vectors
(`src/freedreno/ir3/tests/disasm.c`) give:

```
"end"                   -> 03000000_00000000
"mov.f32f32 r0.x, c8.x" -> 20244000_00000020
```

which is exactly the pair the probe emits (`mov r0.{xyzw} <- c0.{xyzw}` then `end`). Bit
layouts come from `src/freedreno/isa/ir3-*.xml` — the same XML-not-prose method as the
register files. An instruction is **8 bytes**, and one `CP_LOAD_STATE` `NUM_UNIT` is 2 dwords,
so `NUM_UNIT` is simply the instruction count.

#### 2b result: both mechanisms work (b305/b306)

Six of eight fences land, and the six include every one that matters:

```
C3S: fences 6/8 alive=0xdeadbeef hlsqctl=0xdeadbeef
     vsfs=0xc3b20003 spcfg=0xc3b20004
     vssh=0xc3b20005 vsc=0xc3b20006 fssh=0xc3b20007 fsc=0xc3b20008
C3S: RPTR=115 WPTR=115 RBBM=0xe0004001 HW_FAULT=0 INT0=0 AHB_ERR=0x9c
```

In-order execution means fence 2 landing proves the two groups before it ran, so:

- **CP type-0 writes reach the pipe window.** `HLSQ_CONTROL_0..3`, `HLSQ_VS/FS_CONTROL`,
  `SP_SP_CTRL`, `SP_VS_CTRL_REG0..2`, `SP_*_OBJ_OFFSET`, `SP_VS/FS_LENGTH`, `SP_FS_OUTPUT` —
  all programmed from the CP, none from the CPU, and the SoC stayed up.
- **HLSQ accepts `CP_LOAD_STATE` for both shader and constant blocks**, in both stages. Fences
  4–7 are exactly the four uploads.

Getting there took five boots and one structural discovery: **this CP runs only the submission
that follows an arming.** Appending to an already-armed ring executes nothing (b301–b304) —
`RPTR` reaches `WPTR`, `ME_CNTL` reads BUSY, and even a control fence at the address C2 writes
successfully in the same boot does not land. Re-arming (halt, reset both pointers, fill from
index 0, publish, unhalt) is what made the submission run at all. That is fine for a draw, which
needs one command stream, but a real driver needs repeated submissions, so it stays open.

Ruled out along the way, each by its own boot: fence addressing (`CP_MEM_WRITE` takes bytes, not
dwords — my bug), cache coherency (`dc civac` already invalidates), the C4 sweep (dropped via
`op2_gpu=767`, no change), and `0xaa` ring filler, which the CP decodes as a **type-2 packet with
a 10,922-dword skip** — now a legal `CP_NOP` pair.

**Open:** the first ~11 dwords of a re-armed stream do not execute (fences 0 and 1, both before
the first group that does). A 16-dword `CP_NOP` pad made it worse (b307: 0/8, PFP stopped at dword
48), so the pad is not the fix. The standing suspect is **`CP_ME_INIT`**, which we have never
sent — op `0x48`, a 17-dword packet the reference sends during bootstrap.

#### B308 — the head skip was a no-op rewind (built, not yet booted)

The register file answers this, and the answer was one offset away from the code. From
`adreno_common.xml` (imported by `a3xx.xml`):

| reg32 | dword | byte | |
| --- | --- | --- | --- |
| `CP_RB_RPTR` | 0x1c4 | 0x710 | plain `type="uint"` — **a status register** |
| `CP_RB_RPTR_WR` | 0x1c7 | 0x71c | the **writable** read pointer |
| `CP_RB_CNTL.RPTR_WR_EN` | — | bit 31 | gate for writing 0x1c7 |

`ringStart()` and `stateProbe()` both "reset both pointers" by writing 0 to `CP_RB_RPTR`. That is
the CP's own pointer: writing it is a no-op. So no submission was ever rewound, and the stream
executed from wherever the CP already was.

That one sentence accounts for every observation, with nothing left over:

- **The 11 dwords.** C3 step 1's stream ended with `WPTR = 11`. The CP's RPTR was therefore 11
  when b305 published a stream built from dword 0, so execution began at dword 11 — exactly where
  fence 2 sits. "The first 11 dwords are skipped" was really "the CP started at 11".
- **b306 moving the two lost fences to status dwords 16/17 changed nothing**, because the *status*
  offsets moved and the *ring* positions did not. That result was read as evidence against the
  status page; it was evidence for this.
- **b307's 16-dword pad made it worse** because it shifted the stream under a CP that starts at a
  fixed position: execution began *inside* the pad, decoded garbage, and stopped at dword 48. A pad
  could never have worked.
- **b301–b304 appending to an armed ring executed nothing**: the PFP had already prefetched the
  filler past WPTR, so the appended packets were never fetched — `RPTR` reached `WPTR` without
  executing anything.

The protocol is the one radeon uses on identically named registers (`r600.c`: set
`CP_RB_CNTL.RB_RPTR_WR_ENA`, write `CP_RB_RPTR_WR = 0`, restore `CP_RB_CNTL`), and the Adreno CP is
the same design. `op2_gpu_rewind()` does exactly that, as a read-modify-write so `BUFSZ` and
`NO_UPDATE` survive, and returns the RPTR it found so the log measures the old shift instead of
asserting it.

**What b308 must show, and what each outcome means:**

| `rewind a -> b` | `fence0` | reading |
| --- | --- | --- |
| 11 → 0 | landed | diagnosis confirmed; 8/8 expected and the ring is reusable |
| 11 → 0 | lost | the rewind took and the CP still drops the head ⇒ **then** `CP_ME_INIT` is the suspect |
| 11 → 11 | lost | `CP_RB_RPTR_WR` is gated differently here; do not touch `CP_ME_INIT` yet |

The third row is the one worth having: it separates "our write was ignored" from "the CP drops
packets", which b305–b307 could not distinguish. It is also why `rptrBefore` is logged rather than
just the result.

**b308 result: `11 -> 16`, 5/8 fences, and fence 2 is the proof.** The rewind took. If the pointer
had stayed at 11, fence 2 — which sits at ring dwords 13–15 — would have landed, as it did in
b305/b306. It did not; everything inside dwords 0–15 was lost and `CP_RB_RPTR` read 16. Sixteen
dwords is one 64-byte ring line, so the sequence is: the pointer goes to 0, the **PFP prefetches
line 0 while the ME is halted**, and the ME starts at the next line boundary. The prefetch consumes
the line without executing it.

**b309 result: a one-line `CP_NOP` pad does not absorb it — it wedges the CP.** 0/8 fences,
`RPTR` stuck at 48, ME busy, and the boot never returned to fastboot. That is the *same* signature
b307 produced with its 16-dword pad, which settles what b307 meant: the pad is the fault, not its
position or its size. A multi-dword `CP_NOP` at the head of a stream stops this CP dead. It must not
be reintroduced in any size.

So the fix is not a pad but a start offset: **write the stream at the pointer the CP reports after
the rewind.** `rptrAfterRewind` is measured in the same boot (16), dwords below it keep the ring's
`CP_NOP` filler, and nothing is written before the start — so nothing can be skipped. b310 is that
change, built and imaged, waiting on a device that b309 left needing a power cycle.

**b310 result: 0/8, `RPTR` 48 — the same wedge as b309, and it says why.** Writing the stream at 16
left dwords 0–15 holding the *stale* C2 stream and C3 indirect buffer. The CP re-executed them,
which means a second `CACHE_FLUSH_TS` — the packet the reference measured as wedging the pipe
before 3D init. So the rule is not "start at the pointer", it is **always write from dword 0**, and
b309/b310 share a second property worth noticing: in both, dword 0 held ring filler rather than a
real packet, and in both the CP stopped at `RPTR` 48.

**b311 result: 0/8, `RPTR` 48.** The head's contents are not the variable either.

**b312 result: 5/8, `RPTR` = `WPTR` = 131, ME idle.** b308's head with 16 harmless dwords appended
to the *end*. Length is not the variable either.

**b313 result: 8/8, `RPTR` = `WPTR` = 134.** The rule, and it fits all five boots:

> **The first packet the CP executes after a rewind must be a type-0 register write.**

It starts at dword 16, and that one packet decides everything:

| boot | packet at dword 16 | result |
| --- | --- | --- |
| b308, b312 | type-0 write (`SP_SP_CTRL`) | executed |
| b309 | `CP_NOP` pad | wedge, `RPTR` 48 |
| b310, b311 | `CP_MEM_WRITE` fence | wedge, `RPTR` 48 |

A type-0 write goes straight to the ME; a type-3 packet has to pass through the PFP's queue, which
is not usable yet. That also explains the `RPTR` 48 signature — three lines fetched, then the first
executable packet kills it — and why `CP_ME_INIT` was never going to help.

**The stream template, now the driver's contract:**

```
dwords  0..15   sacrificial line — the rewind's prefetch consumes it
dword  16       type-0 primer (CP_SCRATCH_REG0 = 0), no VBIF, no DRAM
dword  19+      real work, every group closed by a CP_MEM_WRITE fence
```

`stateProbe()` emits exactly that, and b313 landed all eight fences with the whole chain retiring.
Two consequences. Multi-submit is possible again — a real driver needs it, and it was never a
`CP_ME_INIT` problem. And step 2c can be written as several submissions, each closed by its own
fence, instead of one long stream where the first failure hides the rest.

#### 2c, prepared offline: draw with GMEM bypassed

`fd3_gmem.c` is the largest piece of the a3xx draw path — binning pass, bin data, GMEM allocation,
then a resolve pass to memory. None of that is needed for the first pixel, because a3xx can render
straight into system memory: `RB_MRT[0].BUF_BASE` is documented as *"offset into GMEM (or system
memory address in bypass mode)"*, and `RB_RENDER_CONTROL.ENABLE_GMEM` (bit 13) is the switch
(fd3_gmem.c:104-114 writes the same `BUF_INFO`+`BUF_BASE` pair from either branch). Clearing it
removes VSC, bin data and every `RB_RESOLVE_*` register from the first draw — and makes 2e's
readback the same buffer the GPU wrote.

Offsets below were resolved from `a3xx.xml` by name, not computed, and every one is in the **pipe
window** (dw ≥ 0x2000), so each is a CP type-0 write, never a CPU access:

| register | dw | for a point, no depth, one target |
| --- | --- | --- |
| `GRAS_CL_CLIP_CNTL` | 0x2040 | 0 — no user clip planes |
| `GRAS_CL_VPORT_XOFFSET` | 0x2048 | 6 dwords: scale/offset mapping clip to the target |
| `GRAS_SU_POINT_MINMAX` | 0x2068 | point size range (2 dwords) |
| `GRAS_SU_MODE_CONTROL` | 0x2070 | 0 |
| `GRAS_SC_CONTROL` | 0x2072 | 0 |
| `GRAS_SC_WINDOW_SCISSOR_TL` | 0x2079 | 2 dwords: 0, (w-1,h-1) |
| `RB_RENDER_CONTROL` | 0x20c1 | `ENABLE_GMEM` **clear**, `ALPHA_TEST_FUNC(NEVER)` |
| `RB_MSAA_CONTROL` | 0x20c2 | 0 — one sample |
| `RB_MRT[0].CONTROL` | 0x20c4 | `COMPONENT_ENABLE=0xf`, `ROP_CODE=0` (copy) |
| `RB_MRT[0].BUF_INFO` | 0x20c5 | `COLOR_FORMAT`, `COLOR_TILE_MODE=LINEAR`, pitch |
| `RB_MRT[0].BUF_BASE` | 0x20c6 | target address — settled in 2d below |
| `RB_MRT[0].BLEND_CONTROL` | 0x20c7 | 0 |
| `RB_BLEND_RED` | 0x20e4 | 4 dwords, 0 |
| `RB_DEPTH_CONTROL` / `RB_STENCIL_CONTROL` | 0x2100 / 0x2104 | 0 — both tests off |
| `RB_WINDOW_OFFSET` | 0x210e | 0 |
| `RB_Z_CLAMP_MIN` | 0x2114 | 0, 1.0f |
| `PC_VERTEX_REUSE_BLOCK_CNTL` | 0x21ea | 0xb (fd3_draw.c) |
| `PC_PRIM_VTX_CNTL` | 0x21ec | `PRIMTYPE=POINTLIST` |
| `PC_RESTART_INDEX` | 0x21ed | 0xffffffff |
| `HLSQ_CONST_VSPRESV_RANGE_REG` | 0x2206 | constant-space reservation |
| `VFD_CONTROL_0` | 0x2240 | 0 — no fetches; the shader reads constants |
| `VFD_VS_THREADING_THRESHOLD` | 0x227e | fd3's default |
| `VPC_VARY_CYLWRAP_ENABLE_0` | 0x228a | 0 |
| `SP_VS/FS_PVT_MEM_PARAM_REG` | 0x22d6 / 0x22e4 | 0 |

`BUF_BASE` is the one field not settled: the XML gives `low=4 high=31 shr=5`, and fd3 writes it
through `A3XX_RB_MRT_BUF_BASE_COLOR_BUF_BASE(base)`, so the shift must be taken from mesa's
generated header rather than guessed. A wrong shift here writes a plausible address and renders
into nothing, which is exactly the failure mode the pattern-filled target exists to catch — the
target page is pre-filled with a pattern, so "wrote 0" and "wrote nothing" stay distinguishable.
**2d answers this by measurement rather than by reading**: the generator's rule and freedreno's
two write paths disagree (see "2d, prepared offline"), so the target is allocated four times
larger than it needs to be and the pixel is searched for.

Then `CP_DRAW_INDX` (op `0x22`, 3 payload dwords): `VGT_DRAW_INITIATOR` with
`DI_PT_POINTLIST`(9) and `DI_SRC_SEL_AUTO_INDEX`(2), the vertex count, and 0. One point, no
buffers, colour from the constant block already uploaded in 2b.

#### 2c result — closed on silicon (b314)

```
C3D: submitting 93 dwords (2c state, 4 groups)
C3D: groups 4/4 gras=0xc3d20001 rb=0xc3d20002 pc=0xc3d20003 vpc=0xc3d20004
C3D: RPTR=93 WPTR=93 ME_CNTL=0x00000000 HW_FAULT=0 AHB_ERR=0x9c
C3D: the 3D register file accepts a draw configuration
```

Every group's fence landed and the CP went idle, with `HW_FAULT` clear. Two things are worth more
than the 4/4 itself:

- **This is the second submission of the boot** — 2b's chain ran first, then 2c rewound the ring and
  ran 93 dwords. Multi-submit works now, and it never needed `CP_ME_INIT`; it needed the writable
  read pointer and the type-0 primer.
- **The values are deliberately conservative** (`ENABLE_GMEM` clear, tests off, blend off, one
  sample, no fetches), because 2c asks whether the register file accepts a configuration, not
  whether the configuration is right. The encodings a pixel actually cares about — `BUF_INFO`'s
  format, `BUF_BASE`'s shift, `PRIMTYPE` — are settled in 2d/2e where they are observable.

#### 2d, prepared offline: one point, into system memory

A fence reports the CP, not the pipe: `CP_MEM_WRITE` landing says the packet was executed, and
nothing about whether the 3D pipe did anything with it. So 2d stops asking the CP and looks in
memory instead. Four decisions carry the whole step:

**Bypass.** `RB_MODE_CONTROL` (0x20c0) has a field the 2c table never wrote — `GMEM_BYPASS` at
bit 7 — and with it set, `BUF_BASE` is a system address, so binning, bin data, VSC and the whole
resolve pass drop out of the first draw. `RB_RENDER_CONTROL.ENABLE_GMEM` stays clear. What the
pipe writes is then the buffer we read: no resolve to get wrong.

**A target bigger than the target.** `BUF_BASE` is the one encoding still unsettled, and it is
unsettled *in the sources*, not just in our reading. The XML bitfield is `low=4 high=31 shr=5`,
and `gen_header.py:230` turns `shr` into `assert(!(val & 0x1f)); return ((val >> 5) << 4)` — i.e.
the register holds **addr/2**. But the same register is written by freedreno's linear path with a
plain relocation, `OUT_RELOC(ring, rsc->bo, offset, 0, -1)` (fd3_gmem.c:131), which is the raw
address; only the binning branch uses the packing helper, on a GMEM offset. Both write a plausible
address, and the failure mode of the wrong one is silence.

So: allocate 64 KiB, pre-fill all of it with `0xa5a5a5a5`, and scan all of it afterwards. Wherever
the pixel lands *is* the answer — at offset 0 the address was raw, at offset N the register was
halved — and the pattern keeps "wrote 0" and "wrote nothing" distinguishable, which is the same
rule the DMA probes follow.

**A colour that cannot be a coincidence.** The fragment shader writes `(1,0,0,1)`; with
`R8G8B8A8_UNORM` and `COLOR_SWAP = WZYX` (what `fd3_pipe2swap` returns for that format) the dword
is `0xff0000ff`. Against `0xa5a5a5a5` that is unmistakable.

**Two fences around the draw.** The one before it proves the state writes retired; the one after
separates "the draw wedged the pipe" from "the draw ran and produced nothing" — different bugs,
different fixes.

The registers, resolved by name from `a3xx.xml` (offsets are dwords, all in the pipe window, so
all CP type-0):

| register | dw | value | why |
| --- | --- | --- | --- |
| `RB_MODE_CONTROL` | 0x20c0 | `GMEM_BYPASS`(7) \| `RENDERING_PASS`(8..10)=0 \| `MRT`(12..13)=0 \| `MARB_CACHE_SPLIT_MODE`(15) | bypass, one target |
| `RB_RENDER_CONTROL` | 0x20c1 | 0 | `ENABLE_GMEM` clear, alpha test `NEVER` |
| `RB_MSAA_CONTROL` | 0x20c2 | 0 | one sample |
| `RB_ALPHA_REF` | 0x20c3 | 0 | unused with the test off |
| `RB_MRT[0].CONTROL` | 0x20c4 | `ROP_CODE`=0, `COMPONENT_ENABLE`=0xf | copy, write RGBA |
| `RB_MRT[0].BUF_INFO` | 0x20c5 | `COLOR_FORMAT`=8, `TILE_MODE`=LINEAR, `SWAP`=WZYX, `PITCH`=256>>5 at bit 17 | RGBA8 linear |
| `RB_MRT[0].BUF_BASE` | 0x20c6 | the target's physical address | see above |
| `RB_MRT[0].BLEND_CONTROL` | 0x20c7 | 0 | no blend |
| `SP_FS_OUTPUT_REG` | 0x22ec | `DEPTH_REGID`=63, `MRT`=0 | one target, no depth |
| `SP_FS_MRT[0..3]` | 0x22f0 | 0,0,0,0 | **COLOR0 is r0** — 2b never set this |
| `GRAS_SU_POINT_MINMAX` | 0x2068 | 1.0..1.0 (0x00100010) | a point of zero size is no pixels |
| `GRAS_SU_POINT_SIZE` | 0x2069 | 1.0 (0x10, fixed 4) | ditto |

`0x20c0..0x20c7` are eight consecutive registers, so the whole target is one type-0 packet.

The draw is the packet freedreno emits for a3xx: `CP_DRAW_INDX` (op `0x22`) with **three** payload
dwords — viz-query info, `VGT_DRAW_INITIATOR`, vertex count (`freedreno_draw.h:92`; the 5-dword
form in `adreno_pm4.xml` is the longer variant a3xx does not use). The initiator word comes from
`DRAW()` in `freedreno_util.h:239`, and that function is worth reading rather than deriving from
the bitset, because it sets **bit 14 (`PRE_DRAW_INITIATOR_ENABLE`) unconditionally** — a bit the
XML bitset does not mention. One point is therefore `9 | 2<<6 | 1<<14` = **0x4089**, not the
0x0089 the register description implies. Instances are 0, index size is none, visibility is
ignored.

Predicted outcomes, in the order they would be read:

- **4/4 fences and red at dw 2080** (row 32, col 32) — the pipe rendered, the address was raw.
  2d closes, and 2e's "pixel-exact readback" is already done.
- **4/4 and red at some other dw** — the pipe rendered and `BUF_BASE` is not a raw address; the
  offset names the encoding and the fix is one shift.
- **4/4 and nothing changed** — the draw retired and produced nothing. The CP is exonerated; the
  suspects in order are the target (`BUF_INFO`/`ENABLE_GMEM`), the fragment stage (which had no
  `SP_FS_MRT[0]` until this boot), the shader upload, and — last, because it is the one that costs
  a wedge to test — the absence of freedreno's `CACHE_FLUSH`/`HLSQ_FLUSH` event before the draw.
  That event is deliberately *not* in 2d: it is the one packet the reference measured as wedging
  this pipe before 3D init (`CACHE_FLUSH_TS`), and adding it here would make a null result
  ambiguous between "the draw is wrong" and "the flush is wrong".
- **pre-draw fence landed, post-draw fence not** — `CP_DRAW_INDX` itself stopped the pipe, and the
  state groups are proven innocent by the fence before it.

#### 2e, prepared offline: the same question asked as a ladder (b316)

2d can only answer *yes* or *something is missing*, and "something" is six registers wide. So 2e keeps
the measurement and removes the ambiguity: **seven draws in one boot, one register group apart, each
read back before the next is built.** The first draw that leaves a pixel names the group.

Three things were settled by reading mesa instead of by guessing, and each of them changed the design.

**mesa has this exact path.** `fd3_emit_sysmem_prep()` (fd3_gmem.c:750) is freedreno's *"for rendering
directly to system memory"* setup — the same bypassed target 2d was reconstructing by hand. It writes
four registers that 2c and 2d never did:

| register | dw | why its absence is silent |
| --- | --- | --- |
| `RB_FRAME_BUFFER_DIMENSION` | 0x0ce0 | the RB derives its tile walk from the target size; zero is a zero-sized framebuffer |
| `GRAS_SC_SCREEN_SCISSOR_TL/BR` | 0x2074 | a *different* scissor from the window one 2c wrote; reset is a 1x1 box at the origin |
| `RB_RENDER_CONTROL.BIN_WIDTH` | bit 4 (shr 5) | the pitch, packed — `patch_rbrc()` sets it in the sysmem path only |
| `SP_FS_IMAGE_OUTPUT` | 0x22f4 | the format the fragment shader's output is in |

The screen scissor is the sharpest of the four. 2c wrote `GRAS_SC_WINDOW_SCISSOR` and left the
*screen* scissor at reset; which of the two is applied where is not documented, so a point at (31,31)
can be discarded by a register nobody wrote — and the failure looks exactly like "the draw retired
and produced nothing".

**2c wrote a primtype into a field that is not one.** `PC_PRIM_VTX_CNTL` (0x21ec) has no PRIMTYPE
field in a3xx.xml at all: its low five bits are `STRIDE_IN_VPC`. 2c's G3 wrote 9 there, meaning
POINTLIST, which the block reads as "the varyings are 9 dwords apart" when there are none. The
primitive type belongs in `VGT_DRAW_INITIATOR`, inside the draw packet, where 2d already puts it.

**The half-pixel trap, which would have been read as an address bug.** fd3 emits
`XOFFSET(translate - 0.5)` (fd3_emit.c:707). That is not cosmetic: with translate 32 and a point at
NDC 0 the vertex lands at exactly **32.0**, a pixel *corner*, so which of four pixels it covers
depends on a rounding rule nobody has read. 2d's "red at dw 2080" was therefore a coin flip between
2015, 2016, 2079 and 2080 — and a hit at 2079 would have been reported as a surprising offset and
blamed on `BUF_BASE`'s encoding. At 31.5 the point is on the centre of pixel 31 and the prediction is
exact. **The ladder fixes this before it adds any register.**

**`BUF_BASE` is settled, and not by argument.** fd3_gmem.c:128-132 writes the register through
`OUT_RELOC` — the raw address — whenever the target is a real surface, and uses the
`(addr>>5)<<4` packing only for a GMEM offset or a dummy target. The sysmem path is the raw branch.
So 2d's 64 KiB scan stops being a search for the encoding and becomes a check on a prediction:
**row 31, column 31, dw 2015**.

The ladder, cumulative, cheapest first — every step is one hypothesis:

| step | adds | the hypothesis it tests |
| --- | --- | --- |
| 0 | 2d's state as it was meant to run | the control; if this works, 2d was already right |
| 1 | viewport at the pixel centre | the corner-rounding trap above |
| 2 | `RB_FRAME_BUFFER_DIMENSION` 64×64 | the RB's tile walk |
| 3 | `SCREEN_SCISSOR` + `BIN_WIDTH` | the other scissor, and the pitch |
| 4 | `PC_PRIM_VTX_CNTL.STRIDE_IN_VPC = 0` | 2c's primtype in the wrong field |
| 5 | `VPC_ATTR`/`VPC_PACK` + `FS IMAGE_OUTPUT` | VPC with zero threads per vertex |
| 6 | `CP_EVENT_WRITE(HLSQ_FLUSH)` | state not visible to the SP — last, because it is the only step that can wedge |

A step that lands a pixel stops the ladder, and then **one more draw repeats that step's state into a
fresh target at a different address**, predicting dw 2015. A prediction that comes true is the
difference between "we saw a number" and "the register means what we think it means" — and it closes
2d and 2e in the same boot.

Two properties are worth more than the pixel:

- **The ladder is wedge-tolerant.** Each step is read back and logged before the next is built, so a
  step that stops the CP costs only the steps above it. Given that b309/b310 each cost a 20-minute
  power cycle, an experiment that survives its own failure is worth more than a shorter one.
- **Every step is a real driver decision, not a probe.** The winner is the minimal state a sysmem
  draw needs, which is what the KMD will have to emit anyway.

b316 is built and imaged (`op2_gpu=6143`: everything through 2c plus this step, minus 2d, whose
stream is step 0). The four outcomes and their readings are in `tools/b316-run.sh`.

#### The rewind was a wrap — b316/b317/b318 (three boots, zero pixels, and the pipe was innocent)

All three boots failed identically and none of them was about the 3D pipe. b318's capture is the
whole proof in two lines:

```
C3D: RPTR=93 WPTR=93 ME_CNTL=0x00000000 ... HW_FAULT=0x00000000 INT0=0x00000000 AHB_ERR=0x0000009c
C3Y: rewind A: 93 | WPTR=0 -> 112 | RPTR_WR=0 -> 112 | restore -> 112 (CNTL=0x0800000c)
```

**On a ring that has already been used, writing `CP_RB_WPTR = 0` is not a rewind.** The CP compares
WPTR against RPTR, sees `0 < 93`, and reads the difference as a wrap of nearly the whole ring: it
walks `ring[93..4095]` and then `ring[0..93]`. The `112` is that walk caught in progress — RPTR had
advanced 19 dwords during the 200 µs before the read. So the ladder's stream, written at `112`, was
*behind* a fetcher that had already passed it, and `fences 0/3` is exactly what that looks like.
b316 (`RPTR=128`), b317 (`wptr=51`) and b318 (`start=112`) are the same event with the sampling
moment in different places.

Why 2b and 2c survived the identical write: they run on a ring whose tail beyond the stream is
zero-filled, and a zero dword is a harmless one-dword no-op (type 0, count 0). The wrap was always
happening. It only became visible once something had to *read back* the result.

**`CNTL=0x0800000c` is the second finding, and it is a safety rule.** Bit 27 is `NO_UPDATE` — the bit
that says the read pointer lives in the register, not in memory. b318's "rewind B" cleared it, which
moves the hardware's read-pointer writeback to `CP_RB_RPTR_ADDR`. The driver has never programmed
that register, so it is 0: the experiment asked the CP to **write its read pointer into physical
address 0**. It must never be repeated, and the constant is gone from the source.

The third: `0x0c` is `RB_BUFSZ = 12`, so the CP addresses `2^12 = 4096` dwords of the 32 KiB ring.
The old bound check used 8192 and was twice too generous — appending past 4096 would wrap inside the
CP while the CPU still believed it was writing forward.

**b319's protocol, which is the whole fix:**

1. **WPTR never goes backwards.** Append at `CP_RB_WPTR` — our own last write, read back, so it needs
   no driver state and is correct across functions — advance by the stream length, write it back.
2. **Append exactly, with no alignment rounding.** The previous stream ended on a packet boundary, so
   WPTR *is* a packet boundary; padding to a 16-dword line would leave stale dwords in the gap for
   the fetcher to execute, which is b307's "started mid-packet" again.
3. **No rewind means no prefetched dead line**, so the head is the type-0 primer itself — which is
   what b313 was actually asking for. A dead line here would be worse than useless: it would put a
   type-3 fence first, the exact shape b309/b310/b311 wedged on.

Two instruments were added because "0 fences" stayed ambiguous for three boots:

| instrument | the question it answers that fences cannot |
| --- | --- |
| `rptr a->b` on the step line | `b == a + w` ⇒ the CP fetched the whole stream, so the *fence write* failed; `b` short ⇒ it never got there |
| `fault`/`int0`/`ahb`/`rbbm`/`me` after every step | a wedge names itself instead of being inferred. `AHB_ERR=0x9c` is pre-existing — 2b and 2c print it too — and is not a result |

And a **canary** runs before the ladder: primer + one fence, appended exactly the way every step
appends, nothing else. Five dwords, and it is the difference between "the ladder says nothing" and
"the ring says nothing" — the distinction that cost three boots. `fence=LANDED` also proves two
appends in a row work, which is the repeatability b318 could not test. On `MISSING` the ladder does
not run at all, because it would be measuring the ring rather than the 3D pipe.

`A306_RB_CP_DWORDS` (not `A306_RB_DWORDS`) is what the append bounds-check against, for the reason
above.

#### 2e result, part one (b319): the ring is closed, and the draw is queued, not rendered

The canary landed on the first try, in both boots, byte for byte:

```
C3Y: canary (primer + 1 fence at 93): idle=1 rptr 93->98 wptr=98 fence=LANDED (0xc3d40064 vs 0xc3d40064)
```

So appending at `CP_RB_WPTR` works, and two appends in a row work. **The ring question is closed**;
b316/b317/b318 were the ring and never the pipe.

The ladder then ran five rungs and produced two findings.

**1. A fence after `CP_DRAW_INDX` proves acceptance, not completion.** Steps 0–3 each retired their
three fences with `rptr` reaching `wptr` exactly — the CP consumed every dword — and each left
`changed 0` in its target. That reads as "the draw produced nothing" until you look at `RBBM_STATUS`:
every one of them left the RB busy (`0xc0084001`, then `0xc0184001` from step 2 on). Four draws were
*queued* into a pipe that never drained, and the target was read while they were still pending. The
ladder was measuring a stuck pipe four times and calling it four results.

**2. `PC_PRIM_VTX_CNTL` (0x21ec) is load-bearing, and 2c's 9 was right.** Steps 0–3 leave 2c's 9 in
place and the draw retires; step 4 wrote 0 to it and the pipe hung outright —

```
C3Y: step 4/7 + PC_PRIM_VTX_CNTL.STRIDE_IN_VPC=0: ... w=48 fences 2/3 changed 0
C3Y: step 4: fault=0x00000000 int0=0x00000000 ahb=0x0000009c rbbm=0xc0184001 me=0x20000000
```

`me=0x20000000` is `CP_ME_CNTL` bit 29 BUSY: the CP is waiting for a draw the pipe will not finish.
The step differs from step 3 by exactly one two-dword type-0 packet. So the field is not inert, and
the "2c wrote a primtype into `STRIDE_IN_VPC`" correction above is at best incomplete — whatever the
field is called, 9 retires a draw and 0 does not. **The write is removed from the driver.**

`fault=0`, `int0=0` and `ahb=0x9c` (pre-existing, 2b/2c print it too) throughout: nothing faulted.
The pipe simply does not finish.

Both boots agree exactly, which is worth having: the ladder is deterministic, so one boot is a
measurement rather than a sample.

**b320 follows from those two.** `HLSQ_FLUSH` moves to step 0 — fd3 emits it before every draw, and
without it the SP never sees the shader 2b loaded, which is exactly a pipe that waits forever — the
0x21ec write is gone, and every step now waits for the **pipe** (`RBBM_STATUS` bit 18) instead of the
CP before reading its target. b319's steps 0–3 are the control for the flush: already measured, four
queued draws.

#### 2e result, part two (b320): the flush changed nothing, and the probe was wrong

`HLSQ_FLUSH` at step 0 made no observable difference — steps 0–3 came back `fences 3/3 changed 0`
exactly as b319's no-flush control did. Step 4, the new `VPC_ATTR`/`VPC_PACK` + `FS_IMAGE_OUTPUT`
group, hung the draw the way 0x21ec=0 had (`fences 2/3`, `me=0x20000000`). Two groups now hang the
pipe and none of the five produces a pixel.

**But b320's real result is that its own new instrument was broken, and so was the fence.** Decoding
the `RBBM_STATUS` values both boots actually printed:

| value | bits set | where it came from |
| --- | --- | --- |
| `0x00000001` | 0 | idle, after the C4 CPU-side sweep |
| `0xe0004001` | 0, 14, 29, 30, 31 | **2b, healthy, fences 8/8** |
| `0x80004001` | 0, 14, 31 | 2c, healthy, groups 4/4 |
| `0xc0084001` | 0, 14, 19, 30, 31 | b319/b320 after a draw |
| `0xc0184001` | 0, 14, 19, 20, 30, 31 | b319/b320 from step 2 on |

Bit 18 — the "RB" bit the probe waited on — is **never set**. `drained=1` was a constant, so it
measured nothing and must be discarded, not quoted. And the bits that do appear cannot separate
healthy from stuck either: 2b is healthy and already carries 14/30/31. **`RBBM_STATUS` cannot answer
"did the draw retire" on this part.**

Neither could the fence, and that is the deeper problem. A fence is `CP_MEM_WRITE` — a *CP-side*
write the CP may execute as soon as it has **accepted** `CP_DRAW_INDX`. So b319/b320's "fences 3/3"
meant *queued*, and `changed 0` was read off targets whose draws might still have been in flight.
The b319 write-up above says the draws were "queued into a pipe that never drained" — that is a
plausible reading, not a measured one, and it should be treated as such.

**b321 fixes the instrument rather than adding a rung.** `CP_EVENT_WRITE(CACHE_FLUSH)` — event 6,
one dword, the same packet shape as the `HLSQ_FLUSH` that already works — goes immediately before
F2. It is a pipeline barrier: the CP stalls until prior rendering drains, so F2 finally reports the
pipe, and a hung draw makes F2 never land. The timestamped variants were rejected for a concrete
reason: `CP_EVENT_WRITE`'s domain in adreno_pm4.xml declares four dwords (`EVENT`, `ADDR_0_LO`,
`ADDR_0_HI`, and one undocumented), so `CACHE_FLUSH_TS`=4 and `RB_DONE_TS`=22 carry a packet-length
risk that `CACHE_FLUSH` does not.

The lesson is worth more than the rung: **a probe whose control value never changes is not a
measurement.** The bit was chosen from a names table rather than from a value seen set, and two
boots were spent reading a constant.

#### 2e result, part three (b321): the draw retires, and nothing is written

With the barrier in place, the question finally has an answer:

```
C3Y: canary (primer + 1 fence at 93): ... fence=LANDED
C3Y: step 0/5 HLSQ_FLUSH before the draw: ... fences 3/3 changed 0 red -1
C3Y: step 1/5 + viewport at the pixel centre: ... fences 3/3 changed 0 red -1
C3Y: step 2/5 + RB_FRAME_BUFFER_DIMENSION: ... fences 3/3 changed 0 red -1
C3Y: step 3/5 + SCREEN_SCISSOR + BIN_WIDTH: ... fences 3/3 changed 0 red -1
C3Y: step 4/5 + VPC_ATTR/VPC_PACK + FS IMAGE_OUTPUT: ... fences 2/3 changed 0 red -1
```

Three things are now settled rather than inferred:

1. **The draw retires.** `fences 3/3` with F2 behind a `CACHE_FLUSH` barrier means the CP waited for
   the pipe and the pipe finished. The whole pipeline runs.
2. **It writes nothing** to a 64 KiB pattern-filled target, four times, with four different state
   sets.
3. **`HLSQ_FLUSH` is not the missing piece** — steps 0–3 match b319's no-flush control exactly.
4. `VPC_ATTR` + `FS_IMAGE_OUTPUT` together hang the draw (2/3). Alone, neither does — see b322.

The shaders are exonerated at source level: the VS is `mov r0.N, c0.N; end` with c0 = (0,0,0,1), a
valid point at clip origin, and the FS is the same program with c0 = (1,0,0,1).

#### b322: `SP_FS_OUTPUT_REG`, falsified — and the hang split

Reading `fd3_program.c` for what it writes that we do not turned up a real bug: fd3 emits
`SP_FS_OUTPUT_REG` as `MRT(MAX2(1, nr) - 1)`, which is **0** for one render target, while this driver
has written `63 << 8` since 2c. 63 is not a render target count, and a fragment output mapped to
nowhere is exactly a draw that retires with no colour. It survived because a fence cannot see it, and
2c closed on fences.

It is a good hypothesis, and it is **wrong**. (One boot, not two: the images were rebuilt while the
previous run's boot 2 was still pending, so this ladder executed on that boot. The three lines below
are one measurement, and b322 should be re-run cleanly when the device is next available.)

```
C3Y: step 0/3 full 2d state, SP_FS_OUTPUT_REG=0: ... fences 3/3 changed 0 red -1
C3Y: step 1/3 + SP_FS_IMAGE_OUTPUT (FS colour format): ... fences 3/3 changed 0 red -1
C3Y: step 2/3 + VPC_ATTR/VPC_PACK: ... fences 3/3 changed 0 red -1
```

So: `SP_FS_OUTPUT_REG = 0` does not produce a pixel, and — the useful part — **neither
`SP_FS_IMAGE_OUTPUT` nor `VPC_ATTR`/`VPC_PACK` hangs the draw on its own.** The b321 hang needs both
together, which is a strange result and is now a standing question of its own.

**Where that leaves 2e.** Every register group that can be tested from the CP side has been: the pipe
accepts the state, retires the draw, and writes nothing. Two candidates remain, and they are
distinguishable only by a measurement that does not depend on the target address:

- **the RB writes somewhere else** — `BUF_BASE`'s encoding (`raw` vs the XML's `(addr>>5)<<4`) puts
  the write outside the 64 KiB window, where no scan of ours can see it; or
- **no fragments reach the RB** — the vertex is discarded before rasterisation.

#### 2e result, part four (b323/b324): the point size, the page, and the answer

Reading fd3's restore block for state this driver never re-checked turned up a real bug, and it is a
constant:

| register | fd3 (`fd3_emit.c:928`) | this driver (since 2d) |
| --- | --- | --- |
| `GRAS_SU_POINT_MINMAX` | `0xffc00010` | `0x00100010` |
| `GRAS_SU_POINT_SIZE` | `0x00000008` | `0x00000010` |

`MINMAX` carries the **minimum** point size in the low half and the **maximum** in the high half.
fd3's maximum is `0xffc0` — enormous. Ours was `0x0010`, the same tiny number as the minimum, so
every point was clamped to a sub-pixel size. A point clamped below one pixel covers nothing and that
is **not an error condition**: no fault, no hang, the draw retires, the pipe goes idle, the target is
untouched. The `0x10` in the low half reads as "16" and looks harmless; the number that mattered was
the high half.

It was fixed to fd3's values. **It did not produce a pixel on its own** — the ladder still came back
`3/3 changed 0` — so it was a real bug that was not *the* bug, and it is fixed regardless.

**The page draw.** The remaining question is "where does the RB write", and the status page answers
it where a 64 KiB scan cannot: it is 4 KiB, pattern-filled, and the one region this driver has
*proved* the GPU writes — every fence lands there, exactly where asked. With the vertex moved to NDC
−31/32 the point lands on pixel (0,0), i.e. dword 0 of the target, so a base at `statusPhys + 1024`
puts it at page dword 256.

b323's first attempt reported `changed 768 first 256=0xdeadbeef`, which is **the probe lying**: 768 is
the entire scanned window and `0xdeadbeef` is `A306_FILL`. The page is filled with `A306_FILL` and
the render targets with `A306_TGT_PATTERN`, and the page was scanned with the target's sentinel — so
every untouched dword counted as a change. A sentinel that does not match what the region was filled
with turns "nothing happened" into "everything happened", and both read as a result in a log line.
b324 adds `op2_c3_page_scan()`, which compares against `A306_FILL`.

With the sentinel right, the answer is unambiguous:

```
C3Y: page draw into 0x91b25400 (status page): ... fences 3/3 changed 0 first ~0=0x00000000 red -1, predicted dw 0
C3Y: the page draw changed nothing either. Four 64 KiB targets and now the status page are all
     untouched, so the RB is not writing anywhere we can see: the fragment never reaches it.
```

**So the geometry, not the backend, is the problem.** The CP accepts every packet, the pipe retires
every draw, no fault is raised anywhere, and neither five 64 KiB targets nor the one 4 KiB region the
GPU is known to reach receives a single byte. A draw that retires without producing a fragment is a
draw whose vertex never became one.

The next hypothesis was therefore about the vertex path, and the first candidate was **the shader is
uploaded but not bound to the SP as a program**: `fd3_program.c:232` writes `SP_VS_CTRL_REG0/1`
(THREADMODE, INSTRBUFFERMODE, **LENGTH**, CONSTLEN) and the FS equivalent. With `LENGTH = 0` the VS
executes a zero-instruction program, writes no position, produces no primitive, raises no fault — and
the draw retires.

#### b325: that hypothesis dies on the call graph, and the gap was 2c's own zero

The "never written" half of it is false, and the driver says so: one writer each for `0x22c4`, `0x22df`,
`0x22e0`, `0x22ff`, all four in 2b (lines 2172–2209), and no later stream touches them. `drawState()`
refuses unless 2b landed **8/8**; `drawSysmem()` refuses unless 2c landed **4/4**. So a boot that
reaches the ladder is a boot in which 2b ran, `SP_VS_CTRL_REG0.LENGTH` was set to 5, and nothing since
has cleared it — `op2_gpu_rewind()` writes only `CP_RB_CNTL`/`CP_RB_RPTR_WR`/`CP_RB_WPTR`, and a CP halt
does not reset the pipe. `LENGTH` is 5 at draw time. Writing it again would have been a no-op that cost
a boot and then read like a falsification.

**The registers were never the gap. The fetch block was.** `drawState()` writes dword `0x2240` as `0`
and `0x2242..0x2245` as four zeros, which against `a3xx.xml` is:

| dword | register | 2c's value | what that means |
|---|---|---|---|
| 0x2240 | `VFD_CONTROL_0` | **0** | TOTALATTRTOVS 0, PACKETSIZE 0, STRMDECINSTRCNT 0, STRMFETCHINSTRCNT 0 |
| 0x2241 | `VFD_CONTROL_1` | never written | MAXSTORAGE 0 |
| 0x2242 | `VFD_INDEX_MIN` | 0 | |
| 0x2243 | `VFD_INDEX_MAX` | 0 | |
| 0x2246 | `VFD_FETCH(0)` | never written | no fetch instruction |
| 0x2266 | `VFD_DECODE(0)` | never written | no decode instruction |
| 0x227e | `VFD_VS_THREADING_THRESHOLD` | never written | |

`STRMDECINSTRCNT` and `STRMFETCHINSTRCNT` are the fields the XML documents as "# of VFD_DECODE_INSTR
registers valid" and "# of VFD_FETCH_INSTR registers valid". Zero of each is a vertex-fetch block with
nothing to hand the vertex shader, and `PACKETSIZE 0` says the same about the packet it would assemble.
That is a vertex shader never given a vertex — and a draw that produces no primitive is not an error,
so it retires silently, which is every boot since 2c.

fd3 never leaves it that way, and says why (`fd3_emit.c:462`):

> hw doesn't like to be configured for zero vbo's, it seems:

— then emits a const-fill fetch anyway: `FETCHSIZE 0`, `TOTALATTRTOVS 1`, `PACKETSIZE 2`, one decode
(`CONSTFILL | WRITEMASK 1 | VFMT_8_UNORM | SHIFTCNT 1 | LASTCOMPVALID`), and
`VFD_VS_THREADING_THRESHOLD`. The one configuration freedreno documents the hardware as disliking is
the one this driver has been drawing with since 2c.

**b325 emits that group** in `op2_c3_sysmem_stream()`, before F1, so a group that wedges the pipe costs
the *state* fence and is named as state rather than as another draw that produced nothing:

```
VFD_CONTROL_0 = 0x08480001   VFD_CONTROL_1 = 0x00000001
VFD_FETCH(0)  = 0x01000000 + statusPhys   (FETCHSIZE 0 still needs *something* valid)
VFD_DECODE(0) = 0x21000b11   VS_THREADING  = 0x0000000f
```

Composed from the XML bitfields by script, not by hand. `SWAP` is 0 rather than fd3's `XYZW` because
`a3xx_color_swap` is not in `a3xx.xml` and the field is provably inert here: `FETCHSIZE 0` reads no
bytes, and `kIr3CopyConst`'s first instruction overwrites `r0.xyzw` from `c0` before anything reads it.

What the boot decides: `changed > 0` at step 0 means the fetch block was the gap; `changed 0` with
`fences 3/3` means it was necessary but not sufficient; `fences 2/3` means the group itself stopped the
pipe, and the sub-packet is then named by dropping CONTROL/FETCH/DECODE one at a time.

#### b325 result: accepted, and not the gap

```
C3Y: VFD group in every step: ctl 0x08480001/0x00000001 fetch 0x01000000@0x91b28000 decode 0x21000b11 thresh 0x0000000f
C3Y: step 0/3 ...: idle=1 at=98 rptr 98->151 wptr=151 w=53 fences 3/3 changed 0 red -1
C3Y: step 1/3 ...: idle=1 at=151 rptr 151->213 wptr=213 w=62 fences 3/3 changed 0 red -1
C3Y: step 2/3 ...: idle=1 at=213 rptr 213->280 wptr=280 w=67 fences 3/3 changed 0 red -1
C3Y: page draw into 0x91b28400 (status page): ... fences 3/3 changed 0
```

Identical on boot 2. `w` rose from 52 to 53/62/67 as the group went in, every fence landed, and not one
byte of six targets changed. So the fetch block was accepted by the pipe, did not wedge it, and was not
the reason no fragment arrives. It stays in the stream — it is what fd3 emits and 2c's zero was wrong —
but it is base state now, not a rung.

#### b326: the draw packet, falsified twice

While writing b325 up, two things in the draw path turned out to be *provably* wrong rather than merely
untested, so b326 spent one boot on them, one variable per rung, against a control that was b325's step 2
in substance:

| rung | change from control | result |
|---|---|---|
| 0 | none — initiator `PRIM_TYPE` 9, `PC_PRIM_VTX_CNTL` 9 | `fences 3/3 changed 0` |
| 1 | initiator `PRIM_TYPE` **1** | `fences 3/3 changed 0` |
| 2 | `PC_PRIM_VTX_CNTL` = `1 << 25` (fd3's `PROVOKING_VTX_LAST`, `STRIDE_IN_VPC` 0) | `fences 3/3 changed 0` |

**`PC_PRIM_VTX_CNTL` (0x21ec) has no PRIMTYPE field.** a3xx.xml: `STRIDE_IN_VPC` 0:4, `POLYMODE_FRONT_PTYPE`
5:7, `POLYMODE_BACK_PTYPE` 8:10, `POLYMODE_ENABLE` 12, `PRIMITIVE_RESTART` 20, `PROVOKING_VTX_LAST` **25**,
`PSIZE` 26. 2c writes 9, which is `STRIDE_IN_VPC = 9` and nothing else — and 2c's comment ("PRIMTYPE uses
the same enum as the PM4 VGT_DRAW_INITIATOR, so 9 is POINTLIST") describes a field that does not exist.
Rung 2 replaced it with fd3's value. No change.

**The initiator's 9 is not the blocker either.** fd3's `primtypes[]` maps `PIPE_PRIM_POINTS` to
`DI_PT_POINTLIST` and sends 9 only as `DI_PT_POINTLIST_PSIZE` (`fd3_draw.c:85`), the variant that takes
the point size from the vertex — and with `SP_VS_PARAM_REG = 0`, `PSIZEREGID` is r0, whose x is
−0.96875, which clamps sub-pixel. That was a good story and it is wrong: rung 1 sent `PRIM_TYPE` 1 and
the target stayed empty.

So the draw packet is clean: three payload dwords, `NumIndices` 1, auto-index, `PRE_DRAW_INITIATOR_ENABLE`,
both plausible primtypes, and the PC register at fd3's value. Every state group and every packet variant
this project can source now retires with `fences 3/3` and writes nothing.

**That is the end of "add another register".** The next measurement has to come *from* the pipe rather
than be another guess about its state, and the tool for that is the one packet shape this part has
already retired: `CP_EVENT_WRITE, 3` with `CACHE_FLUSH_TS` (C3 proved it, "the CP completed a flush
handshake with UCHE"). The same shape with `VS_DONE_TS` (2) and `PS_DONE_TS` (3) writes into the status
page when the vertex and fragment stages drain — with `CACHE_FLUSH_TS` in the same stream as the control,
so a dword that does not change cannot be confused with a packet the hardware ignored. That splits the
remaining space in one boot: VS ran ⇒ the gap is rasterisation/VPC/RB; VS never ran ⇒ the draw does not
reach the SP, and the question moves to what the PC accepts as a draw at all.

#### b327: the probe failed its own control, which is a fact about the packet

```
step 0 ts ctrl=0xdeadbeef vs=0xdeadbeef ps=0xdeadbeef        fences 3/3
step 1 ts ... same stream, initiator PRIM_TYPE 1:            fences 2/3  rbbm=0xc0084003
```

`0xdeadbeef` is `A306_FILL`. Nothing was written to any of the three dwords — **while the barrier fence
after them landed**. So on this part `CP_EVENT_WRITE, 3` is event / **addr_lo** / **addr_hi**, not
event / addr / value: the third dword was a sentinel like `0xc3d5b001`, which makes the target address
`0xc3d5b001_91b25000` — far outside RAM, where a write simply does not happen and no fault is raised.

That retracts something C3 has been credited with for a long time. C3 logs *"CACHE_FLUSH_TS retired — the
CP completed a flush handshake with UCHE"* and emitted this same three-dword packet with a sentinel in the
third slot. What that line proves is that the **CP continued past the flush**; it never proved a timestamp
was written anywhere. The packet was malformed then too, and nothing read the target dword to notice.

Step 1 is the same lesson from the other side: it went **2/3** with the events in the stream, while b326's
identical rung (initiator `PRIM_TYPE` 1, no events) went **3/3**. The only new thing is the malformed
event packet, so the stall is the packet's, not `PRIM_TYPE 1`'s — and a probe that wedges the pipe it is
measuring is not a probe.

b328 is the same three events with `addr_hi = 0`, the sentinel left in the page as the comparison
(`A306_FILL`), and all three rungs identical — three samples of one measurement per boot, because the two
variables they used to differ in are falsified.

#### b328 result: the address was not the fault, and the rungs disagree with themselves

```
step 0 ts ctrl=0xdeadbeef vs=0xdeadbeef ps=0xdeadbeef   fences 3/3
step 1 ts ctrl=0xdeadbeef vs=0xdeadbeef ps=0xdeadbeef   fences 2/3  rbbm=0xc0084003
```

Two conclusions, and the second one costs b327 its explanation.

**The address was never the problem.** With `addr_hi = 0` the control still wrote nothing, while F2 landed
behind it. b327's account — a sentinel high half aiming the write outside RAM — was consistent with the
observation but is not what happened.

**Identical streams cannot differ, and these did.** b328's three rungs are the same control draw: `(void)step`
is in the source and nothing branches on it. Step 0 went 3/3, step 1 went 2/3. So b327's step-1 stall was
never caused by its malformed event packet, and "the packet wedged the pipe" was a story told about a
coincidence. What actually differs between step 0 and step 1 is that step 1 is the **second submission in the
boot**. The stall is positional. That is a property of the ring/CP arm-and-submit path, not of the draw, and
it is worth its own investigation later — every ladder this project has run has had at most one trustworthy
rung per boot.

#### b329: the packet has never matched its own specification

`adreno_pm4.xml` declares the `CP_EVENT_WRITE` domain as **four** dwords:

| dword | field |
|---|---|
| 0 | `EVENT` 0:7, **`TIMESTAMP` bit 30**, `IRQ` bit 31 |
| 1 | `ADDR_0_LO` |
| 2 | `ADDR_0_HI` |
| 3 | *(undocumented)* |

with the annotation on bit 30: *"when set, write back timestamp instead of value from packet"*. b327 and b328
both sent **three** dwords with bit 30 clear. Neither ever matched the description of the packet it was
sending, so neither was a test of whether this part can write a timestamp — they were tests of a packet
nobody had specified.

freedreno offers no counter-example to check against. `fd_event_write()` (`freedreno_batch.h`) is *always*
one dword with no address, and fd3 uses it that way for `CACHE_FLUSH`, `HLSQ_FLUSH` and `ZPASS_DONE` — the
last of which is a query event that a naive reading would expect to carry an address. The address-carrying
form has **no reference implementation on a3xx at all**, so the XML is the only authority, and we were not
following it.

b329 follows it: four dwords, `TIMESTAMP` set, and the control emitted on both sides of the draw.

| dword | event | where |
|---|---|---|
| 80 | `CACHE_FLUSH_TS` (4) | control, **before** the draw |
| 82 | `VS_DONE_TS` (2) | after the draw |
| 84 | `PS_DONE_TS` (3) | after the draw |
| 86 | `CACHE_FLUSH_TS` (4) | control, after the draw |

The pre-draw control is the substantive change. In b327 and b328 the control sat after the draw, so a silent
control could not be separated from a draw that wedged the CP before the events were reached — and b328
proved the CP does sometimes stall there. Now the form is tested with nothing else in flight.

Two sourced facts fell out of this while reading the reference, and both close questions this project had
been carrying:

- **`DI_PT_POINTLIST` is 9; `DI_PT_POINTLIST_PSIZE` is 1.** The numeric `pc_di_primtype` enum had been
  recorded as unreadable. It is in `adreno_pm4.xml`, and it says the opposite of what b326 assumed: 2e's
  shipped `9` was the correct plain point list all along, and b326's rung 1 sent 1, the PSIZE variant, which
  takes the point size from `r0.x` — where our shader puts −0.96875, clamping to sub-pixel. That rung was
  silent for a reason that has nothing to do with the pipe.
- **`IGNORE_VISIBILITY` is correct for us.** `fd3_emit_sysmem_prep()` ends with
  `patch_draws(batch, IGNORE_VISIBILITY)`: freedreno *forces* the vis bit to 0 in system-memory mode. Our
  draw word has bit 9 clear, so it already matched the reference for the mode we actually render in, and the
  "we are missing USE_VISIBILITY" hypothesis is dead without a boot.

#### b329 result: the mechanism works, and that is the first real gain in ten boots

```
step 0 ts ctrl=0x00000000 vs=0xdeadbeef ps=0x00000000 ctrl2=0xdeadbeef   fences 3/3
step 1 ts ctrl=0x00000000 vs=0xdeadbeef ps=0x00000000 ctrl2=0xdeadbeef   fences 3/3
step 2 ts ctrl=0x00000000 vs=0xdeadbeef ps=0x00000000 ctrl2=0xdeadbeef   fences 3/3
```

`ctrl=0x00000000` is not `A306_FILL`: **the pre-draw control wrote**. Three boots of trying to make this part
write a timestamp from the pipe, and the answer is that it does — four dwords, `TIMESTAMP` bit set, nothing
else. `0` is the timestamp value itself, which is what a counter reads at the start of a boot. That single
line converts the pipe from "cannot be interrogated" to "can be", and it is worth more than the rest of the
ladder.

Two other things changed with it: the `2/3` stall from b328 did not recur (all three rungs `3/3`), which
supports reading that as a property of the submit path rather than of the draw; and the timestamps are
identical across rungs, so the rungs are still not independent samples of anything.

**But the line does not hang together, and it would be dishonest to read it as a verdict.** Stream order is
`ctrl → draw → VS → PS → ctrl2`. `PS` fired while `VS`, which the CP must reach first, did not — and `ctrl2`,
which comes after both, did not fire either. A CP that walks the ring in order cannot produce that pattern.
So something about *position* is confounded with *event number*, and "the draw does not reach the SP" is not
yet supported.

#### b330: separate position from event number

Two identical controls before the draw, one after it:

| dword | event | where |
|---|---|---|
| 80 | `CACHE_FLUSH_TS` (4) | control **A**, pre-draw |
| 82 | `CACHE_FLUSH_TS` (4) | control **B**, pre-draw, immediately after A |
| 84 | `VS_DONE_TS` (2) | post-draw |
| 86 | `PS_DONE_TS` (3) | post-draw |
| 88 | `CACHE_FLUSH_TS` (4) | control **C**, post-draw |

- **A and B disagree** — the form is not repeatable and nothing in the step is readable.
- **A and B fire, C silent** — the CP stops at `CP_DRAW_INDX`. Everything after the draw is unreachable,
  b329's `dw 84` was noise, and *the draw's effect on the CP* becomes the finding rather than its effect on
  the framebuffer.
- **A, B and C all fire** — the form is position-independent, so `VS_DONE_TS` really does not fire and the
  draw is accepted by the CP and never reaches the SP. The question then moves from "what state is missing"
  to "what does the PC dispatch on".

#### b330 result: the duplicate flush deadlocks the CP, and b329's reading survives

Identical in both boots, which is itself an improvement over b329:

```
step 0 ts A=0x00000000 B=0xdeadbeef vs=0xdeadbeef ps=0xdeadbeef C=0xdeadbeef
fences 2/3  me=0x20000000   (ME_CNTL bit 29 BUSY: the CP never finished the stream)
```

`A` wrote and `B` — the same packet, same event, adjacent, different target — did not. And the stream did not
finish: `fences 2/3` with the ME still busy, which is why every post-draw dword is silent. The step's own
verdict line is right that it "measures nothing", but the reason is not the one I built it to test.

**The extra flush is what stalls the CP, not the draw.** b329 emitted one flush before the draw and one after,
with the draw between them, and finished cleanly (`fences 3/3`, `me=0`). b330 emits two *adjacent* flushes and
deadlocks. So `CACHE_FLUSH_TS` cannot be issued back to back: the second one waits for a flush that the first
has already satisfied, and the CP waits with it. That also retro-explains b329's silent post-draw control
without needing a pipe theory at all.

**What b329 measured therefore stands.** In the one configuration where the CP demonstrably ran to completion
— three rungs, `fences 3/3`, `me=0` — the pre-draw control wrote `0x00000000`, `PS_DONE_TS` wrote, and
`VS_DONE_TS` did not. A vertex stage must complete before a fragment stage can, so a firing `PS_DONE` next to
a silent `VS_DONE` is not "the VS is slow": it is **the vertex stage never being dispatched at all**. That is
the branch this whole line of probes was built to reach:

> the draw is accepted by the CP and never reaches the SP.

Two rules for using this probe from here on: exactly **one** `CACHE_FLUSH_TS` per submission (it is
single-shot and a duplicate deadlocks the CP), and never put anything after a `CP_DRAW_INDX` that the step
depends on unless the fences came back `3/3` with `me=0`.

The next question is no longer "which register group is missing" — every sourced group retires with
`fences 3/3 changed 0`. It is **what the PC dispatches on**: the draw is parsed, the state is programmed, and
no vertex thread is launched.

#### b331: `VFD_INDEX_MAX` is the first register that changes the pipe's behaviour

fd3 sets `VFD_INDEX_MAX` from `info->max_index` when the bounds are valid and only falls back to `~0` when
they are unknown (`fd3_draw.c:88`). Our draw is one auto-indexed vertex, so its true bounds are `(0, 0)`.
b331 changed that one value:

| `VFD_INDEX_MAX` | pipe's terminal state |
|---|---|
| `~0` (fd3's unknown-bounds fallback) | draw retires, nothing drawn — b329, `fences 3/3`, `me=0` |
| `0` (true bounds) | pipe takes the work and **never finishes** — b331, `fences 2/3`, `me=0x20000000` BUSY |

In b331 the hang is total: the page draw that follows could not even be submitted (`idle=0`, `fences 0/3`).
Both boots identical.

**This is the first causal link in this whole line of work.** Ten boots of changing registers produced
"retires, nothing drawn" every time; this one produces a different terminal state. The PC does consume
`VFD_INDEX_MAX` and does act on the draw — **the draw is not being ignored, it is getting stuck.** That
relocates the question from the draw packet to the vertex path.

One correction to the record while it is in front of us: 2c's G3 group already wrote `VFD_INDEX_MAX = 0`
(`VFD_INDEX_MIN` block, `bounds[4] = {0,0,0,0}`), and **b325's VFD group overwrote it with `~0`**. So `~0` is
a b325-onward property, not a 2d one, and b316–b324 effectively ran with the true bounds.

#### b332: the other half of what we tell the VPC about this shader

If the vertex path is where it sticks, the most specific lie we tell it is
`PC_PRIM_VTX_CNTL.STRIDE_IN_VPC` (0x21ec bits 0:4). 2c sends **9**, with a comment claiming that field is
`PRIMTYPE`. There is no `PRIMTYPE` field in that register — so 9 means *"this vertex shader hands the VPC nine
vec4s of varyings"* for a shader whose only output is `r0`.

`fd3_emit.c:653` derives the field from the **fragment** shader's inputs — `align(fp->total_in, 4) / 4`,
which is 0 for a shader pair with no varyings — and `fd3_rasterizer.c:78` adds
`POLYMODE_FRONT_PTYPE`/`POLYMODE_BACK_PTYPE(PC_DRAW_TRIANGLES)`. `PC_DRAW_TRIANGLES` is **2** in
`adreno_common.xml`, at bits 5:7 and 8:10. So the reference value is

```
(2 << 5) | (2 << 8)  =  0x240
```

b332 sends `0x21ec = 0x240`, keeps `VFD_INDEX_MAX = 0` so the pipe stays engaged, and keeps one flush event.
The three outcomes it separates: the VPC was waiting for nine varyings that never arrive (state bug, 2e
closes); the pipe finishes but the VS is still silent (stride was not the hang, next suspect the VFD
fetch/decode pair); or the pipe is still wedged (the hang is upstream of the VPC).

#### b332 result: negative, and that is informative

```
step 0 VFD_INDEX_MAX=0x00000000 PC_PRIM_VTX_CNTL=0x00000240
step 0 ts ctrl=0x00000000 vs=0xdeadbeef ps=0xdeadbeef   fences 2/3  me=0x20000000
page draw: idle=0, fences 0/3
```

Both boots identical. The pipe is still wedged, so the `STRIDE_IN_VPC` lie — nine vec4s of varyings from a
shader that writes none — is **not** what the vertex stage is waiting for. The hang is upstream of the VPC,
in the vertex fetch or in the SP's own dispatch.

The register is still wrong and still worth correcting (2c's comment describes a field that does not exist),
but it is not the blocker, and that is the useful part: it removes the whole VPC/varyings direction from the
search and narrows what is left to three things, in the order they now deserve attention:

1. **The SP never reaches `end`.** A vertex shader that loops forever produces exactly this signature: the
   pipe takes the draw, never retires, and the CP blocks behind the barrier. The encoding matches the
   documented IR3 values (`end` = `0x00000000_03000000`, `mov.f32f32 r0.x,c0.x` = `0x20244000_00000000`),
   but the *length* the SP is told (`SP_VS_LENGTH.SHADERLENGTH = 5`) and where the upload actually landed
   have never been verified against a disassembly — only against fences, which prove delivery and not
   consumption.
2. **The VFD fetch/decode pair.** We send fd3's const-fill descriptor (`fetch 0x01000000`, `decode
   0x21000b11`) pointed at the status page. If the fetch is engaged for a real vertex and the descriptor
   disagrees with the decode, the fetch can wait forever.
3. **The draw's vertex count reaching the PC.** `NumIndices = 1` with auto-index and bounds `(0,0)` is
   consistent, but the `VFD_VS_THREADING_THRESHOLD` (`0xf`) and `VFD_CONTROL_0`'s instruction counts are the
   only other places the vertex count is expressed.

The cheapest next measurement is (1), and it does not need a boot: disassemble the uploaded IR3 with the
reference disassembler and check that the five instructions decode as five, that the fifth is `end`, and that
nothing in the stream can be read as a jump.

#### No boot needed: the shader is encoded correctly, and the VFD group was not

The IR3 ISA is described per category in `src/freedreno/isa/ir3-cat0.xml` and `ir3-cat1.xml`, and decoding
our ten dwords against it settles suspect (1) outright:

| field | bits | our value | means |
|---|---|---|---|
| `DST` | 32:39 | 0 | `r0` |
| `REPEAT` | 40:41 | 0 | `rpt1` |
| `DST_TYPE` | 46:48 | 1 | `f32` |
| `DST_REL` | 49 | 0 | not relative |
| `SRC_TYPE` | 50:52 | 1 | `f32` |
| mov form | 53:54 | `01` | `mov-const` |
| `SRC` | 0:10 | 0 | `c0.x` |
| `OPC` (5th instr) | 55:58 | `0110` = 6 | `OPC_END` |
| `OPC_HI` (5th instr) | 49:51 | `000` | — |

So the program is `mov.f32f32 r0.<c>, c0.<c>` ×4 then `end` — five instructions, matching both
`SP_VS_LENGTH.SHADERLENGTH = 5` and `HLSQ_VS_CONTROL.INSTRLENGTH = 5`. **"The SP never reaches `end` because
the encoding is wrong" is dead**, and it cost nothing.

Decoding the VFD group the same way — against `a3xx.xml` bitfields and `fd3_emit.c:458-500` — found the
actual field-level difference, and it is one kind of mistake in three places:

```
regid(num, comp) = (num << 2) | (comp & 3)        instr-a3xx.h:489
regid(63, 0)     = 0xFC                          INVALID_REG
```

| field | bits | fd3 | ours |
|---|---|---|---|
| `VFD_CONTROL_1.REGID4VTX` | 16:23 | `0xFC` | `0x00` |
| `VFD_CONTROL_1.REGID4INST` | 24:31 | `0xFC` | `0x00` |
| `VFD_VS_THREADING.REGID_VTXCNT` | 8:15 | `0xFC` | `0x00` |

`regid(0,0)` is `r0.x` — **the register this vertex shader writes as its clip position**, and the only thing
it writes. So the group was telling the VFD to deliver the vertex id, the instance id and the vertex count
into `r0`: three writers on the shader's own output, for a shader that declares no inputs.

The contrast is what makes this credible rather than another guess: `VFD_DECODE(0).REGID` *is* 0 in fd3, and
correctly so — the const-fill attribute is deliberately delivered to `r0`. The sentinel belongs to the
sysvals, and only the sysvals. Everything else in our group already matched fd3 field for field
(`CONTROL_0` = 1/2/1/1, `FETCH` = `STEPRATE 1`, `DECODE` = `VFMT_8_UNORM` 0x2C + `SHIFTCNT 1` +
`LASTCOMPVALID`, `REGID_THRESHOLD 15`).

b333 sets `VFD_CONTROL_1 = 0xFC000001` and `VFD_VS_THREADING = 0x0000FC0F`, changing nothing else.

#### b333 result: negative, and it lands on a boundary worth naming

```
step 0 ts ctrl=0x00000000 vs=0xdeadbeef ps=0xdeadbeef   fences 2/3  me=0x20000000
```

Still wedged. So the three `regid` fields were wrong but were not the blocker. What matters more is *where
this leaves the search*, because for the first time it is a bounded statement:

| group | status |
|---|---|
| draw packet (`CP_DRAW_INDX`, `DRAW()` word) | matches fd3, `primtype` 9 confirmed from `adreno_pm4.xml` |
| `PC_PRIM_VTX_CNTL` | `0x240`, fd3's value |
| VFD group (5 registers) | field-for-field identical to `fd3_emit.c:458-500` after b333 |
| `RB_*` group | `MODE_CONTROL` = bypass/render/0/MARB, `BIN_WIDTH` = `(64>>5)<<4` = fd3's pitch form |
| SP group | `LENGTH` 5 = `instrlen`, footprints 1/1, `THREADSIZE` TWO_QUADS, `SUPERTHREADON` |
| shader | decoded against the ISA: `mov.f32f32 r0.<c>, c0.<c>` ×4 + `end` |

**The state is now indistinguishable from the reference in every field that can be compared, and the draw
still hangs.** That is the boundary: the remaining difference is not a value, it is *sequencing or structure*.

And that reframes a conclusion this document has been leaning on. Every "neutral" result from b319–b326 was
measured in the `VFD_INDEX_MAX = ~0` regime, where b331 has since shown the draw **retires without doing
anything**. A register that appears not to matter in a regime where nothing runs has not been tested. So the
b325/b326 "falsified" list is not falsified — it is unmeasured, and those groups have to be re-read in the
`MAX = 0` regime before any of them can be called settled.

The structural candidates, now that values are exhausted:

1. **`CP_WAIT_FOR_IDLE` (0x26).** The driver never emits it, and the recorded reason for leaving it out
   ("we do not yet know that the engine ever reports idle") expired at b329, which showed `me=0` with the
   barrier completing. fd3 emits `fd_wfi()` around state changes on the critical path.
2. **State written while the pipe is mid-flight.** We write every group back-to-back with no drain point
   between them; fd3 brackets its state with waits.
3. **Something the PC needs that is not in the register file at all** — the draw's dispatch condition.

#### b334: the drain point, and what the fences actually said

The driver has never emitted `CP_WAIT_FOR_IDLE`. The comment explaining why was written for the C3 probe —
*"it retires only when the engine reports idle, and we do not yet know that it ever will; a wait packet that
never retires would block the ring"* — and that reason expired at b329, which showed `me=0` with the barrier
completing. The engine does report idle.

freedreno brackets its state with it: `OUT_WFI()` is `CP_WAIT_FOR_IDLE` with one dword (`fr_rb.h:392`), and
`a3xx_gpu.c:68` runs `HLSQ_FLUSH` → `CP_WAIT_FOR_IDLE` → the timestamp. We had the flush and the timestamp
with no wait between them. b334 inserted it once, after every state group and after F1 had already proved the
state retired, so the pipe was known idle there.

Result: still wedged. But the line carries a fact that matters more than the negative:

```
step 0 ts ctrl=0x00000000 vs=0xdeadbeef ps=0xdeadbeef   fences 2/3  me=0x20000000
```

**The control fired and `PS_DONE_TS` fired.** The control is *before* the draw and `PS_DONE` is *after* it, so
the CP is not stuck at `CP_DRAW_INDX` — it walks past the draw, past both timestamp events, and dies at the
`CACHE_FLUSH` barrier behind them. It is waiting for the pipe to go idle, and **the pipe has work that never
completes**. Every earlier reading of "the draw never retires" has to be re-read with that in mind: the CP
gets through, and it is the flush that hangs.

That reframes the question from *what does the PC accept as a draw* to *what work does the draw leave
outstanding*, which is a much narrower thing to look for.

#### b335: the control for the hang itself

A draw that asks for no vertex separates the two possible owners of that outstanding work:

- **`NumIndices = 0` retires cleanly** — the work is vertex production. The VFD is being asked for a vertex
  it cannot produce, and the fetch descriptor is the thing to fix.
- **`NumIndices = 0` also wedges** — vertex production is not the owner. The draw path itself leaves work
  outstanding, and the next suspect is the fetch the zero-vertex draw still issues rather than the vertex.

#### b335 result: the second branch, on both boots

```
step 0/3 b335: NumIndices 0, control draw: idle=1 at=98 rptr 98->187 wptr=187 w=89 fences 2/3 changed 0 red -1
step 0 ts ctrl=0x00000000 vs=0xdeadbeef ps=0x00000000 (fences 2/3)
page draw into 0x91b25400 (status page): idle=0 at=187 rptr 187->224 fences 0/3 changed 0
```

Byte-identical in both boots. **A draw that asks for no vertex wedges the pipe exactly as a one-vertex draw
does**, down to `fences 2/3`, `me=0x20000000`, and a following submission that cannot even be made
(`idle=0`, `0/3`).

So vertex production is **not** the owner of the outstanding work. The draw path leaves it outstanding by
itself. That kills the "the VFD is being asked for a vertex it cannot produce" reading, and with it the
notion that the fetch descriptor is the next thing to fix.

#### The flaw this exposed: b334 was resting on an event nobody implements

b334's conclusion — *"the CP walks past the draw and dies at the barrier"* — was inferred from
`PS_DONE_TS` firing. Before building on it further, check whether the reference emits that event at all:

```
$ grep -n "VS_DONE_TS\|PS_DONE_TS\|RB_DONE_TS" fd3_gmem.c fd3_draw.c a3xx_gpu.c
(no hits)
```

fd3 emits `CACHE_FLUSH`, `HLSQ_FLUSH` and `ZPASS_DONE`. Nothing else. **No a3xx driver emits the stage-done
events**, so nothing in the reference establishes that this silicon implements them, and:

- a silent `VS_DONE_TS` was never evidence that the vertex stage did not run;
- `PS_DONE_TS` writing `0` may be a real dispatch, or the CP completing the packet regardless.

The b329 verdict — "the draw is accepted by the CP and never reaches the SP" — inherits the same weakness,
because its second half rests on `VS_DONE_TS` staying silent. The fence half of it stands; the stage half
does not.

That is the same class of mistake this document has already paid for twice: trusting a probe whose failure
mode is indistinguishable from its success mode. The fix is to ask the question in a vocabulary the driver
has proved — `CP_MEM_WRITE`, which lands F0 and F1 on every boot — rather than in one whose silence is
ambiguous.

#### b336: fence the draw, not the stage

Two fences instead of one, and the pair separates what b334 could not:

| reading | meaning |
|---|---|
| F2 missing | the CP never got past `CP_DRAW_INDX` — the draw blocks the command processor |
| F2 landed, F3 missing | the CP walked past the draw and died at the barrier — the pipe holds work that never completes |
| 4/4 | the draw retired |

Step 0 is a structural control, because b330 is still live: `CP_EVENT_WRITE` is not freely repeatable, and
this stream now carries **four** event packets. Step 0 is the identical stream with the three-dword draw
packet left out. If it does not reach 4/4, the deadlock is in the packet structure, and every reading since
b334 is a reading of that rather than of the pipe.

| step | draw |
|---|---|
| 0 | none — the structure control |
| 1 | `NumIndices = 1` — the real draw |
| 2 | `NumIndices = 0` — b335's repeat |

Fence dwords: steps 48–59 (four each), confirmation 60–63, canary 72, page draw 73–76, timestamps 80/82/84.

#### b336 result: the probe measured its own packet order

Step 0 emits **no `CP_DRAW_INDX` at all**. It still failed, and it failed at the one fence that had just
been moved:

```
step 0/3 b336: NO DRAW, structural control: idle=1 at=98 rptr 98->186 wptr=186 w=88 fences 2/4 changed 0
step 0 ts ctrl=0x00000000 vs=0xdeadbeef ps=0xdeadbeef (fences 2/4)
step 0: F2 did not land
```

Both boots, byte-identical. Read it carefully, because the stream is the argument: F0 and F1 landed, the
control fired, **F2 did not**, and there was no draw between the control and F2 to blame.

So the CP stopped between the `CACHE_FLUSH_TS` control and a `CP_MEM_WRITE` placed directly behind it. That
is b330's hazard in a new dress — b330 found that two *adjacent* event packets deadlock the CP; this says a
fence placed immediately behind an event packet does the same. Either way the conclusion is the same and it
is about the probe:

> **b336 measured its own packet order.** It says nothing about the pipe, and the step-0 verdict line
> ("the CP is stuck *at* the draw") is simply false — there was no draw.

Note also `rbbm=0x80004001` on the no-draw step against `0xc0084001` with the draw. Bit 30 tracks whether a
draw was ever issued, which is a useful free signal: it confirms the no-draw step really emitted no draw
rather than failing to reach one.

#### b337: fences only, one event packet per submission

The fix is to stop mixing the two mechanisms. Every timestamp goes — the stage-done events were never
authoritative, and the control's only job was to prove the event mechanism works, which F0/F1 already prove
for what remains:

```
primer, F0, state, F1, [CP_DRAW_INDX], F2, CACHE_FLUSH, F3
```

One event packet per submission, four `CP_MEM_WRITE` fences, and the fences are the entire argument:

| landed | meaning |
|---|---|
| 4/4 | the draw retired |
| 3/4 | F2 landed, F3 did not — the CP walked past the draw and died at the barrier |
| 2/4 | F2 did not land — the CP never got past `CP_DRAW_INDX` |

Step 0 stays, because it is now the cheapest possible structural control: the same stream with the draw
removed, differing from step 1 by exactly one packet. If step 0 does not reach 4/4, the structure is still
wrong and step 1 measures nothing.

#### b337 result: the draw retires. The timestamps were the hang.

```
step 0/3 b337: NO DRAW, structural control: idle=1 at=98 rptr 98->171 fences 4/4
step 0: 4/4 -- the submission structure is sound with no draw in it
step 1/3 b337: NumIndices 1, the real draw: idle=1 at=171 rptr 171->248 w=77 fences 4/4 changed 0 red -1
step 1: fault=0x00000000 int0=0x00000000 ahb=0x0000009c rbbm=0xc0084001 me=0x00000000
step 1: 4/4 -- the draw retired
```

**Both boots.** `me=0x00000000`. Four fences, the whole stream consumed, and the barrier behind the draw
completed.

This is the first time a real one-vertex draw has retired since b330, and it did it with the *identical
state* that had been wedging the CP since b331 — `VFD_INDEX_MAX = 0`, `PC_PRIM_VTX_CNTL = 0x240`, the
corrected `regid`s. The only change was removing the `CP_EVENT_WRITE` timestamp packets.

> **The hang was never the draw and never the pipe.** It was a timestamp event in the same submission as a
> real draw. `CACHE_FLUSH_TS` waits for the pipe to drain; with `VFD_INDEX_MAX = ~0` there was nothing to
> drain and it completed (b329, 3/3); with a real draw in flight it never did.

Which means the entire search since b329 was reading a wedge produced by the instrument:

| boot | what it concluded | what it actually measured |
|---|---|---|
| b329 | "the draw is accepted and never reaches the SP" | a `CACHE_FLUSH_TS` behind a real draw |
| b334 | "the CP walks past the draw and dies at the barrier" | the same, with `PS_DONE_TS` as corroboration |
| b335 | "vertex production is not the owner" | a desynchronised stream (below) |
| b336 | "the CP is stuck at the draw" | its own fence placement |

The state itself was never the problem, and the twelve boots of register work from b319 to b333 were spent
on a pipe that was never stuck.

b335 needs a separate retraction. Its zero-vertex draw gives `2/4` with **`me=0` and `rptr == wptr`** — the
CP consumed all 77 dwords and skipped two fences. A `CP_DRAW_INDX` with `NumIndices = 0` desynchronises the
stream. So "vertex production is not the owner" was read off a desynchronised stream and is not established
either way; it is simply not measurable this way.

#### What is left: the draw retires and writes nothing

`changed 0` in a 64 KiB pattern-filled window. That is the original 2c signature, and it is now a clean
question instead of a symptom of a hang.

The first concrete difference found, by reading the *per-draw* rasterizer state rather than the restore
block:

```
GRAS_SU_POINT_SIZE is `fixed radix=4` (a3xx.xml:2069)
  fd3 per-draw:  A3XX_GRAS_SU_POINT_SIZE(cso->point_size)   -> 1.0 px = 0x10   (fd3_rasterizer.c:51)
  fd3 restore:   0x00000008                                                  (fd3_emit.c:928)
  ours:          0x00000008  -- the restore value, i.e. 0.5 px
```

The 0.5 px came from fd3's *init* sequence, which runs before any rasterizer state exists. It is not the
value fd3 draws with. b338 makes it a rung: step 1 gets `0x10`, step 2 keeps `0x08`, and both draws retire
now, so one boot separates "the point was too small to cover a pixel" from everything else.

#### b338 result: the point size is dead, and the ladder has a third-submission wall

```
step 0/3 b338: NO DRAW, structural control:        fences 4/4 changed 0
step 1/3 b338: 1 vertex, POINT_SIZE 0x10 (1.0 px): fences 4/4 changed 0
step 2/3 b338: 1 vertex, POINT_SIZE 0x08 (0.5 px): fences 2/4 changed 0
```

Both boots, identical. So **the point size is not the answer**: 1.0 px retires 4/4 and still writes nothing.
`0x10` stays in the driver because it is the correct per-draw value, not because it fixed anything.

The useful part is step 2, and it is not about the point size at all. Compare it with b337's step 2:

| boot | step 2 was | result |
|---|---|---|
| b337 | `NumIndices 0` | `2/4`, `me=0`, `rptr == wptr` |
| b338 | `NumIndices 1`, point size `0x08` | `2/4`, `me=0`, `rptr == wptr` |

Two different packets, the same failure, and the only thing they share is being the **third submission in
the boot**. So the rule is not "`NumIndices 0` desynchronises the stream" — that was b337's reading and it is
withdrawn — the rule is a count, and it is the constraint b328 recorded ("one trustworthy rung per boot")
pinned to a number:

> **The third submission in a boot never completes**, whatever it contains. The CP consumes the whole
> stream (`rptr == wptr`) and the fences behind the draw never land.

That has a consequence far beyond the ladder. **The page draw has never been a real measurement.** It is
always the fourth submission, and by then the CP takes nothing — `fences 0/4` with `rptr` unchanged, which
the log has been reporting since b323. Every "the page draw changed nothing either" was reading a submission
the CP never fetched. The one experiment designed to answer *where does the RB write* has been silently
measuring nothing for sixteen boots.

b339 therefore drops the ladder to a single rung and lets the page draw be submission two.

#### b339/b340: the page draw was never running, and now it has

b339 made the page draw submission two. It came back `2/4` with `rptr 175->252` — the CP consumed the whole
stream and the fences behind the draw never landed. That is the same shape as the third-submission failures,
so the "third submission" rule was wrong too; the failures do not line up by position at all:

| boot | sub 1 | sub 2 | sub 3 |
|---|---|---|---|
| b337 | no draw `4/4` | draw `4/4` | `NumIndices 0` → `2/4` |
| b338 | no draw `4/4` | draw `4/4` | `NumIndices 1` → `2/4` |
| b339 | draw `4/4` | page draw → `2/4` | — |

Rather than model that, b340 removes the ordering question: `A306_D4_RUN_LADDER 0` compiles the ladder out
entirely (`kOP2D4What` does not even survive into the image, which is a convenient way to confirm the gate
works) and the page draw becomes the first and only submission.

```
page draw into 0x91b25400 (status page): idle=1 at=98 rptr 98->175 fences 4/4 changed 0 red -1
```

**`fences 4/4` and `changed 0`.** The draw retires and writes nothing — into the status page, the one region
this driver has proved the GPU writes, because every fence is a write there and lands exactly where asked.

So the earlier conclusion needs one more correction. "The page draw changed nothing either" has been in the
log since b323 and was read as evidence about the RB. Every one of those was a submission the CP never
fetched (`fences 0/4`, `rptr` unchanged). **The one experiment designed to answer "where does the RB write"
had never actually run.**

Now it has, and the answer is unambiguous: the RB does not write, not even in memory it demonstrably can
reach. Combined with b337 — the draw retires, `me=0`, state field-for-field identical to fd3 — the
conclusion is that **no fragment reaches the RB**, and the gap is upstream: the vertex shader, the fragment
shader, or the PC's dispatch of them.

The vertex is not the problem on paper. `kVsConst` is `(-0.96875, -0.96875, 0.0, 1.0)`, the shader is four
`mov.f32f32 r0.<c>, c0.<c>` plus `end`, and with the viewport at XOFFSET 31.5 / XSCALE 32 that is NDC
`(-0.969, -0.969, 0)`, i.e. pixel `(0, 62)` — inside a 64×64 target with the screen scissor at `0,0..63,63`
and culling disabled. `SP_FS_MRT_REG(0)` is `REGID(color_regid[0])` = 0, which is what we send; it is a
register id, not a write mask, so that is not a silent discard either.

#### b341: `PSIZEREGID` was 0, and it is not that either

`SP_VS_PARAM_REG` (0x22c6) is the register that tells the SP where the vertex shader put its outputs, and it
had the b333 mistake in it — a `regid` field left at `0` where the reference puts the invalid sentinel:

| field | bits | fd3 | ours |
|---|---|---|---|
| `POSREGID` | 0:7 | `regid(0,0)` = 0 | 0 — correct, the shader writes r0 |
| `PSIZEREGID` | 8:15 | `regid(63,0)` = **`0xFC`** | **0** |

fd3 sets it to `ir3_find_output_regid(vp, VARYING_SLOT_PSIZ)` (`fd3_program.c:149`), which returns the
sentinel when the vertex shader does not write `gl_PointSize`. Ours does not. So the hardware was being told
the point size lives in `r0.x` — and `r0.x` is the clip position's x, `-0.96875`. A negative point size
covers nothing, the draw retires, no fault is raised, and the target is untouched: every symptom, from 2c
onward.

It is a good hypothesis and it is **wrong**:

```
page draw into 0x91b24400 (status page): idle=1 at=98 rptr 98->175 fences 4/4 changed 0
```

`0xFC` stays in the driver because it is what fd3 does, not because it fixed anything. But the negative is
worth having: the point size is not what is discarding the primitive, from either end of it
(`GRAS_SU_POINT_SIZE` in b338, `PSIZEREGID` here).

So the fault is upstream of the rasterizer's size rule. The next thing to establish is whether the **vertex
shader executes at all** — not whether its output is right, but whether the SP dispatches a thread. Everything
in the register file now matches fd3 in every field that has been compared, and the draw retires, so the
remaining possibilities are the SP's dispatch itself and the VS→VPC routing of the position.

#### b342: `SAMPLE_MASK` — the field that was never written, and is not it either

Dumping every register in the RB group that no state group had ever touched found one real omission:

| field | bits | fd3 | ours (since 2c) |
|---|---|---|---|
| `RB_MSAA_CONTROL.DISABLE` | 10 | 1 | **0** |
| `.SAMPLES` | 12:15 | 0 (one) | 0 |
| `.SAMPLE_MASK` | **16:31** | `0xffff` | **0** |

A zero sample mask covers no sample, so the RB discards every fragment with no fault: the draw retires, the
pipe is idle, and the target is untouched. fd3 never writes 0 — `fd3_emit.c:871` (restore, once per batch) and
`fd3_gmem.c:220` both send `DISABLE | SAMPLES(MSAA_ONE) | SAMPLE_MASK(0xffff)` = `0xffff0400`.

Sent `0xffff0400`, with the ladder back on so the measurement is the 64 KiB window rather than the page:

```
step 0/1 b342: 1 vertex, SAMPLE_MASK 0xffff, YSCALE +32 -> pixel (0,0):
  idle=1 at=98 rptr 98->175 fences 4/4 changed 0 red -1
```

**4/4 and changed 0.** The mask is correct to have fixed and is not the fault. It stays.

b342 also fixed a measurement error worth recording, because it invalidated a verdict rather than a
hypothesis. The point sits at NDC `(-31/32, -31/32)` and the viewport is translate 31.5, scale ±32:

```
YSCALE -32   y_win = 62.5  -> row 62 -> byte 15872
YSCALE +32   y_win =  0.5  -> row  0 -> byte 0
```

The page draw's window is **1024 bytes** — four rows at a 256-byte pitch — so its predicted pixel was 15 KiB
outside anything it scans. "`changed 0`" there was arithmetically guaranteed, and b340/b341's reading of it
as "no fragment reaches the RB" rests only on the ladder's 64 KiB windows (which do cover row 62 and also
said 0). With `YSCALE +32` both land on dword 0 and the prediction is finally true.

#### b343: the SP was told to execute a program at physical address 0

The comment on `SP_VS_CTRL_REG0` said `INSTRBUFFERMODE = BUFFER`; the code wrote `(0U << 1)`, which is
**CACHE**. `adreno_common.xml:345` is explicit:

| mode | value | meaning |
|---|---|---|
| `BUFFER` | 1 | execute out of state memory |
| `CACHE` | 0 | use available state memory as local cache (**and set `CACHEINVALID`**) |

fd3 executes out of state memory: `vpbuffer = BUFFER` (`fd3_program.c:98`) and
`OUT_RELOC(ring, vp->bo, 0, 0, 0)` into `SP_VS_OBJ_START_REG` (`fd3_program.c:274`), likewise the FS at
`:313`. This file had fd3's BUFFER-mode *offsets* — `SHADEROBJOFFSET` 0 for the VS and `128 - 5` for the FS,
which is exactly fd3's `fsoff` — but the CACHE mode bit, and **both `OBJ_START` registers were left at 0**.

So the SP was pointed at physical address 0 for a 40-byte program. Nothing faults, the draw retires, no
vertex is produced, no fragment reaches the RB. b343 copies the five instructions into a page the GPU can
reach (at both offsets the SP can be told to use, 0 and 984 — free, because both stages run the same
program), sets `BUFFER` in both ctrl registers, and writes both `OBJ_START` registers.

Result, both boots: `fences 4/4`, `me=0x00000000`, `changed 0`, `red -1`. The SP now has a program, an
object address and the right buffer mode, and still produces nothing.

#### b344: the program, in the same submission as the draw

Every draw this project has issued ran in a submission that did **not** contain the shader: 2b uploads the
program and constants in one submission, 2c and 2e/D4 draw in others. That was never a decision — 2b exists
to answer "does HLSQ accept `CP_LOAD_STATE`", and the draw path inherited its leftovers. fd3 never works
that way: `fd3_program_emit(ring, …)` and the draw go into one ring, one batch. So every draw so far has
relied on HLSQ and SP state *persisting* across a submission boundary, which is an assumption this project
has never measured.

b344 removes the assumption: `op2_c3_shader_bind()` emits, inside the drawing submission and immediately
before the HLSQ flush, the VS ctrl/param/length registers, the FS ctrl/obj-offset/length registers,
`HLSQ_VS_CONTROL`/`HLSQ_FS_CONTROL`, four `CP_LOAD_STATE` uploads (VS and FS shader + constants) and both
`OBJ_START` registers.

The bind is now known to be **the same shape fd3 emits**, which was worth confirming rather than assuming:

| packet | fd3 | ours |
|---|---|---|
| shader upload | `CP_LOAD_STATE`, `ST_SHADER`, `DST_OFF(0)`, `NUM_UNIT(instrlen)`, DIRECT dwords (`fd3_program.c:59-70`) | identical |
| constants | `CP_LOAD_STATE`, `ST_CONSTANTS`, `DST_OFF(regid/2)`, `NUM_UNIT(dwords/2)` (`fd3_emit.c:48-58`) | identical (regid 0 → `DST_OFF` 0) |
| `SP_*_CTRL_REG0` | `THREADMODE(MULTI)`\|`BUFFER`\|footprints\|`THREADSIZE`\|`SUPERTHREADMODE`\|`LENGTH` | identical, and `THREADSIZE` is `TWO_QUADS`=0 for the VS and `FOUR_QUADS`=1 for the FS, as fd3 |
| `SP_FS_CTRL_REG1` | `CONSTLENGTH`\|`CONSTFOOTPRINT`\|`INITIALOUTSTANDING`\|`HALFPRECVAROFFSET(63)` | identical |
| `SP_VS_PARAM_REG` | `POSREGID`\|`PSIZEREGID`\|`TOTALVSOUTVAR` | identical |

Result, boot 1: **`fences 2/4`** — F0 and F1 landed, F2 (the fence immediately behind `CP_DRAW_INDX`) did
not, with `rptr 98 → 259 == wptr`, `me=0x00000000`, `rbbm=0xe0004003`, `changed 0`.

That is a *change* from b343 with one variable moved, but the reading is ambiguous and the log line that
called it "the CP is stuck at the draw" overstates it: between F1 and F2 there are four things — the bind,
`CP_EVENT_WRITE(HLSQ_FLUSH)`, `CP_WAIT_FOR_IDLE`, and `CP_DRAW_INDX` — and a stall at any of them loses F2
identically. b345 moves the bind to *before* F1, the one fence that has landed on every boot since b337, so
one boot separates "the bind blocks the CP" from "the bind is harmless and the draw stalls with a program
that is genuinely in place".

#### The registers fd3 writes that this driver has never written

Chasing the above meant reading `fd3_emit_restore()` end to end for the first time, and the conclusion this
project has been repeating — *state is field-for-field identical to fd3* — turns out to be true only of the
register groups it had thought to compare. `fd3_emit_restore()` (`fd3_emit.c:900-1010`) writes nine things
that appear nowhere in `OP2GPU8916.cpp`. Four of them are zero or equivalent to the reset value and are
excluded immediately; **five carry non-zero values this driver has never written**:

| register | offset | fd3 value | ours |
|---|---|---|---|
| `GRAS_TSE_DEBUG_ECO` | 0x0c81 | **1** | never written |
| `UNKNOWN_0EE0` | 0x0ee0 | **3** | never written |
| `UNKNOWN_0E43` | 0x0e43 | **1** | never written |
| `UNKNOWN_0F03` | 0x0f03 | **1** | never written |
| `UNKNOWN_0C3D` | 0x0c3d | **1** | never written |
| `SP_VS_PVT_MEM` dword 0 | 0x22d6 | **0x08000001** | 0 |
| `SP_FS_PVT_MEM` dword 0 | 0x22e4 | **0x08000001** | 0 |
| `CP_INVALIDATE_STATE` | pkt 0x33 | **0x7fff**, after a WFI | never emitted |

Excluded because fd3's value *is* the reset value: `GRAS_SC_CONTROL` (0x2072) = `RENDER_MODE(RB_RENDERING_PASS=0)`
| `MSAA_SAMPLES(MSAA_ONE=0)` | `RASTER_MODE(0)` = **0**; `GRAS_CL_GB_CLIP_ADJ` (0x2044) = `HORZ(0)`|`VERT(0)` = **0**;
`HLSQ_CONST_VS/FS PRESV_RANGE` (0x2206/0x2207) = `STARTENTRY(0)`|`ENDENTRY(0)` = **0**.

`GRAS_TSE_DEBUG_ECO` is the interesting one by name: TSE is the triangle setup engine, the value is a
workaround (`0x00000001`), and nothing in the a3xx XML documents it. `UNKNOWN_0EE0 = 3` sits in the same
0x0c00–0x0f00 block as the RB/GRAS/PC registers and is the kind of undocumented enable that decides whether
a pipe does anything at all. None of these have ever been written on this board, and every "the draw retires
and nothing happens" result since 2c was taken without them.

That is a cleaner next experiment than any further field-hunting inside the groups already compared: it is
one packet group, sourced line by line from the reference, and it tests a class of fault this project has
not yet touched.


#### b345 result: the restore set is excluded, and two facts came out of it

Both boots, identical: `fences 4/4 changed 0 red -1`. The five undocumented enables, the two PVT words and
`CP_INVALIDATE_STATE` are **not** the fault. That is the outcome the experiment was built to detect, and it
retires a class rather than a field.

Two things were settled while the boot ran, both worth more than the result.

**1. The draw packet is now bit-identical to fd3, and one earlier claim was wrong.**

`DRAW()` in `freedreno_util.h:239` is a function, not a macro, and it reads:

```c
return (prim_type << 0) | (source_select << 6) | ((index_size & 1) << 11) |
       ((index_size >> 1) << 13) | (vis_cull_mode << 9) | (1 << 14) |
       (instances << 24);
```

So `DRAW(9, 2, INDEX_SIZE_IGN, 0, 0)` = **0x4089**, and `A306_DI_ONE_POINT` is 0x4089. Identical, bit for bit.
The draw packet is closed as a suspect.

The earlier note said bit 14 was "a bit the XML bitset does not mention". That is false: `adreno_pm4.xml:851`
declares `PRE_DRAW_INITIATOR_ENABLE` at pos 14. The bit is documented; what was wrong was the claim that it
wasn't. It is set on every fd3 draw and fd3 renders, so it is an *enable*, not an identity — a hypothesis
that read it as "this packet is a pre-draw and produces nothing" was tested against `DRAW()` and dropped
before it cost a boot.

**2. `RB_RENDER_CONTROL.BIN_WIDTH` is the one field in the target block we leave wrong.**

fd3's sysmem path ends with

```c
patch_rbrc(batch, A3XX_RB_RENDER_CONTROL_BIN_WIDTH(pitch));   /* fd3_gmem.c:771 */
```

and `pitch` there is `fd_resource_pitch(rsc, level) / rsc->layout.cpp` (`fd3_gmem.c:739`) — **bytes divided by
bytes-per-pixel, i.e. pixels**. The bitfield is `low=4 high=11 shr=5` (`a3xx.xml:862`), so a 64-pixel-wide
target wants `(64 >> 5) << 4` = **0x20**.

The point path wrote **0**; the page path already wrote **0x20** (`A306_D4_BIN_WIDTH`). So this cannot be the
whole fault — the page draw sent the right value and still wrote nothing — but the two paths disagreeing is a
defect either way, and 0 means the RB has no row stride for a linear target.

The units are worth recording because the two adjacent fields differ: `RB_MRT[0].BUF_INFO.COLOR_BUF_PITCH`
takes the **byte** pitch (256), `RB_RENDER_CONTROL.BIN_WIDTH` takes the **pixel** width (64). Both pack `>>5`.

#### b346: stop asking the CP whether the pipe ran

Every conclusion since b331 has rested on a CP-level fact: the ring was fetched, the fences landed, the ME is
idle, `rptr == wptr`. **None of them says the pipe executed.** The instrument that would have answered it —
`CP_EVENT_WRITE` timestamps — is banned because it wedges the CP when a draw is in flight (b329–b336), which
is how six boots were spent measuring the instrument.

b346 adds no packet. It samples `RBBM_STATUS` from the **CPU** in a tight loop while the fence is outstanding:

| bit | field |
|---|---|
| 15 | `VBIF_BUSY` |
| 16 | `TSE_BUSY` |
| 17 | `RAS_BUSY` |
| 18 | `RB_BUSY` |
| 0 / 1 / 2 / 14 | `HI_BUSY` / `CP_ME_BUSY` / `CP_PFP_BUSY` / `CP_NRT_BUSY` |

400 samples per millisecond, OR-ed. It cannot change the stream, so it cannot cause the failure it measures.

The point count goes to **65,536** for the same reason: one point retires in microseconds and the OR would be
0 whether the pipe ran or not — a probe whose failure mode matches its success mode, which this project has
already paid for twice (b327, b336). All 65,536 vertices are the same point, so the predicted pixel does not
move.

Read it as:

| `pipe_busy_or` | `cp_busy_or` | meaning |
|---|---|---|
| non-zero | — | the front end and rasteriser ran; the fault is downstream, in the RB's write configuration |
| 0 | non-zero | the CP executed the stream and the pipe never asserted; the draw is discarded before rasterisation, and the question is PC/VFD/VSC |
| 0 | 0 | the instrument is blind; raise the count before concluding anything |


#### b346 result: the CP ran, the pipe never asserted once in 120,000 samples

```
step 0 (65,536 points):  400 samples     pipe_busy_or=0x00000  cp_busy_or=0x04001
page draw:           120,000 samples     pipe_busy_or=0x00000  cp_busy_or=0x04003
```

Neither `VBIF_BUSY` (15), `TSE_BUSY` (16), `RAS_BUSY` (17) nor `RB_BUSY` (18) asserted at any point during
either submission. The CP did: `cp_busy_or` carries bit 0 (`HI_BUSY`) and bit 14 (`CP_NRT_BUSY`).

**That last fact is the instrument's control, and it is only a partial one.** The sampler demonstrably reads
`RBBM_STATUS` fast enough to catch *transient* busy states — it caught the CP's — so the read path and the
timing are sound. It does **not** prove the four pipe bits would assert if the pipe ran. `RBBM_STATUS` bit 18
has never been observed to set on this board, and there is no positive control available: the one time this
GPU's 3D pipe provably ran was aboot's boot splash, before this kernel resets it. So the honest statement is
that the pipe **very probably never executes**, not that it is proved.

`changed 0` and `fences 4/4` are unchanged, so the `BIN_WIDTH` fix (0 → 0x20) was sent and was not sufficient.
That is consistent with the page draw having already sent 0x20.

Two more candidates were closed in the same pass, both from `freedreno_draw.h:169-171`:

```c
fd_draw(batch, ring, primtype, vismode, src_sel, draw->count,
        info->instance_count - 1, idx_type, idx_size, idx_offset, idx_buffer);
```

`fd_draw_emit` passes **`instance_count - 1`**, which is **0** for a non-instanced draw — so `DRAW(...)`'s
`instances` field is 0 in fd3 too, and `0x4089` is fd3's exact word for a 1-vertex, auto-index, visibility-
ignored point draw. And `CP_ME_INIT` appears **nowhere** in fd3 (`grep -rn 'ME_INIT' a3xx/` is empty), so the
"stage B deliberately did not emit CP_ME_INIT" decision is not a difference from the reference.

#### What the next boot has to be: an instrument that can fail

`pipe_busy_or == 0` has two explanations — the pipe never ran, or the bits are inert — and b346 cannot
separate them. Adding another state group on top of an uncalibrated instrument is how b327 and b336 were
lost. So the next submission is a **calibration**, not a draw: a CP-only stream of many `CP_MEM_WRITE`s, with
the same sampler attached.

| `VBIF_BUSY` during CP-only writes | meaning |
|---|---|
| asserts | the bit works; its silence during a draw is evidence, and "no primitive is produced" becomes the working conclusion |
| stays 0 | the four pipe bits are inert on a306; the instrument is withdrawn and the question has to be asked another way |


#### b347: the calibration measured its own bug, and is withdrawn

b347 emitted 1,024 back-to-back `CP_MEM_WRITE` packets with the sampler attached. Both boots:

```
b347 calibration: 3084 dwords of CP_MEM_WRITE, no draw, no state (idle=1 at=93)
b346 pipe witness: 120000 samples, pipe_busy_or=0x00000 cp_busy_or=0x04001
b347 calibration: fences 0/4 rptr 93->128
canary: idle=0 rptr 128->128 wptr=3182 fence=MISSING   me=0x20000000
```

`fences 0/4`, `rptr` advancing 35 dwords of 3,084, and an ME left **busy** with `fault=0`, `int0=0`, no
protection status. The tempting reading — "the CP cannot take more than ~11 consecutive memory writes" — is
wrong, and the arithmetic says so before the hardware does:

- the status page is `IOMallocContiguous(PAGE_SIZE, ...)` (`OP2GPU8916.cpp:1492`) = 4,096 B = **1,024 dwords**;
- the payload was written at `calibDw + i` with `calibDw = 1000` and `chunk = 1024`, i.e. dwords
  **1000..2023**;
- **1,000 of the 1,024 writes were past the end of the allocation.**

So the stall is a write to memory this driver does not own. It is a bug in the experiment, not a fact about
the CP, and it is recorded here as withdrawn rather than as a finding — both boots agreeing only means the bug
was deterministic, which is exactly the trap b329 and b336 taught. It also cost the rest of that boot: the
canary after it missed its fence and nothing else ran.

#### b348: the same question, in bounds

The payload moves into the **ladder buffer** — 64 KiB, and unused because the ladder is compiled out
(`A306_D4_RUN_LADDER 0`), so dwords 1000..2023 of it belong to nobody else. Fences stay on the status page at
80..83. b348 also counts how many of the 1,024 dwords hold their value afterwards, which separates "the stream
ran" from "the stream stalled" without inferring either from `rptr`:

| result | meaning |
|---|---|
| `wrote 1024`, `VBIF_BUSY` asserts | the bit works and the CP writes; b346's silence during a draw becomes evidence |
| `wrote 1024`, `VBIF_BUSY` silent | 4 KiB of writes and the bit never moved — the four pipe bits are inert on a306, b346 is withdrawn, and fence **latency** is the next instrument |
| `wrote 0`, `fences 0/4` | the stall is real; consecutive `CP_MEM_WRITE`s are the cause, which would also explain the missing fences in b328 and b339 |


#### b348 result: the stall is real, and it is not the address

```
b348 calibration: 3084 dwords of CP_MEM_WRITE, no draw, no state (idle=1 at=93)
b346 pipe witness: 120000 samples, pipe_busy_or=0x00000 cp_busy_or=0x04001
b348 calibration: fences 0/4 rptr 93->128 wrote 0/1024 first gap 0
canary: idle=0 rptr 128->128 wptr=3182 fence=MISSING   me=0x20000000
```

Identical to b347, on both boots, with the payload now entirely inside a 64 KiB buffer this driver owns. So
b347's out-of-bounds address was **not** the cause: the stream stalls either way, and `wrote 0/1024 first gap
0` says **not one** of the 1,024 writes landed, while `rptr` advanced 35 dwords.

That combination is the informative part. `rptr 93 -> 128` is 35 dwords: eleven complete 3-dword packets plus
the header of the twelfth. The CP **fetched** eleven packets and **executed none** — the first payload dword is
still the `0xa5a5a5a5` pattern — and then stopped with `fault=0`, `int0=0`, no protection status, and
`CP_ME_CNTL` reading `0x20000000` (BUSY, bit 29).

So this is a fetch-side stall, not a write-queue one, and it is a hard constraint on every probe in this
project rather than a fact about the pipe:

- **a stream of ~3,000 dwords of nothing but `CP_MEM_WRITE` wedges the ME** — reproducibly, in two boots, with
  the payload in two different buffers;
- the 97-dword mixed stream of b345 (state, flush, wait, draw, fences) runs to `fences 4/4` on the same boot;
- so the limit is not "how many packets" but what the stream is made of, and the practical rule is the one this
  project already learned the hard way — **keep probes short and mixed, and never emit a long run of memory
  writes to make an instrument visible**.

That last point is what b347/b348 were trying to do, and it is now excluded as an approach: the instrument
cannot be made "louder" by adding writes, because the writes are what stops the CP. The pipe-bit question
therefore stays **open**, and b348's own branch table applies — `wrote 0` means nothing about `VBIF_BUSY` can be
concluded either way.

The next instrument has to cost nothing on the stream: **fence latency**. Time the fence for a 1-vertex draw
against a 65,536-vertex draw. If the pipe processes vertices, the second is measurably slower; if it is not, the
two are identical. That needs no packet, no counter and no bit that might be inert — the difference is its own
control.

#### b349: the instrument, and the branch table it has to fail through

The four fences in the stream already say where the CP got to. They have never been *timed*, and the timing is
free — no packet, no register write, no calibration that can wedge the ME. `op2_c3_timed_run()` publishes the
same stream through the same handshake and records, per fence, the tick at which the CPU first saw it land
(`mach_absolute_time()`, 19,200 ticks/ms on this SoC — 52.1 ns per tick):

| fence | what its landing time means |
|---|---|
| F0 | the ME executed the primer — the stream started |
| F1 | the state group retired |
| F2 | the CP **accepted** `CP_DRAW_INDX` |
| F3 | `CP_EVENT_CACHE_FLUSH` behind the draw **completed** |

`CP_EVENT_CACHE_FLUSH` waits for the pipe to drain. So `t(F3) − t(F2)` is the time the barrier spent waiting for
the pipe, and it is the only quantity in this driver that can grow with the vertex count without the CP doing
more work — the draw packet is three dwords at 1 vertex and at 65,536.

Three submissions, same stream, same state, same target, one argument different: `NumIndices` = 1, then 65,536,
then 1. The third is the control for drift; the pair that decides the question is the first two, so the drift
control is the one that can be lost. Fence bands 64..67, 68..71, 84..87.

65,536 vertices is memory-safe, and that is not an assumption: the VFD descriptor in the state group is fd3's
no-VBO const-fill form — `FETCHSIZE 0` (one dword), `BUFSTRIDE 0` (`fd3_emit.c:449-454`) — so every vertex
fetches the *same* dword at the status-page base. No address advances, nothing is read out of bounds, and the big
draw cannot fail for a reason that is not the pipe.

The b348 calibration comes out of the boot path for this (`A306_D4_RUN_CALIB 0`). It is not merely useless here:
it sits in front of the canary, so on the b348 boots it wedged the CP and the canary then reported

```
canary: idle=0 rptr 128->128 wptr=3182 fence=MISSING me=0x20000000
```

which looks like a broken ring and is not one. Any measurement of the pipe has to start on a CP that still works.

Branch table, written before the boot:

- **`t(F3)−t(F2)` is large for 65,536 and ~0 for 1.** The pipe drains the vertices, so it is executing them.
  b346's zero across 120,000 samples is a blind instrument, not a dead pipe; the fault is downstream, in the
  RB's write configuration, and the vertex path is exonerated.
- **`t(F3)−t(F2)` is the same for both.** The barrier does not wait for the pipe: the draw is either never seen
  or discarded in zero time. b346 is confirmed by a second method that shares none of its failure modes, and the
  search narrows to PC/VFD/VSC — the vertex path, not the RB.
- **run 1 is not `4/4`.** The big draw is a *different* failure rather than a slower one. Its fence count is read
  before its timing, and no conclusion about latency is drawn from it.
- **run 2 differs from run 0.** That is drift across submissions, not vertices, and it is exactly what the third
  run exists to expose.

The instrument's weakness, stated up front: both branches are *silent* if the barrier never lands at all, and a
`-1` in the timing line is the only trace. That is why the fence count is logged beside every timing — `4/4` is
the precondition for reading the number, and `-1` in `f3-f2` cannot be mistaken for a fast pipe.

#### b349 result: the vertex count was never the variable — the *second draw* is

Both boots, identical to the tick:

```
b349 run 0: 1 vertices      fences 4/4  rptr 98->195  w=97  me=0x00000000
b349 run 0: t(F0)=54 t(F1)=445 t(F2)=621 t(F3)=652 ticks (f2-f1=176 f3-f2=31)
b349 run 1: 65536 vertices  fences 2/4  rptr 195->292 w=97  me=0x00000000
b349 run 1: t(F0)=60 t(F1)=434 t(F2)=-1 t(F3)=-1 ticks (f2-f1=-1 f3-f2=-1)
b349 run 1: not 4/4 - fault=0x00000000 int0=0x00000000 ahb=0x0000009c rbbm=0xc0084003
b349 run 2: 1 vertices      fences 0/4  rptr 292->292 w=97  me=0x00000000
```

(boot 2 differs only in the last digits: `t(F1)=450 t(F3)=655`, `f2-f1=171 f3-f2=34`, and run 1's `t(F1)=436`.)

The timing half of the instrument is a **null result** and it is worth saying so plainly. `f3-f2` is 31 and 34
ticks — 1.6 and 1.8 µs — for a draw the CP definitely accepted. That is the cost of a `CP_MEM_WRITE`, not the
cost of draining a pipe, and fd3 emits `CACHE_FLUSH` **followed by** `fd_wfi` (`fd3_emit.c:938`) rather than
relying on the flush alone. So `CP_EVENT_CACHE_FLUSH` does **not** wait for the pipe, and the "does the barrier
wait for vertices" question is closed as unanswerable by that route — not as "the pipe is idle". The branch table
above was written on the assumption that it did wait; that assumption is now falsified by the boot's own numbers
plus the reference source, and the timing columns stay in the log only as a CP-cost baseline (`f2-f1` = 9 µs for
the state-to-draw handshake, stable across both boots).

The fence-count half is not null at all, and it is the most important result in this document.

**The first draw retires `4/4`. The second draw stops at the draw packet: `F2` never lands, while `F0` and `F1`
land at exactly the times they land on a healthy submission (445/434 ticks, against 445/450 for run 0's).**
So the state group executes identically and it is the *draw* that blocks. `rptr 195 -> 292` is the whole 97-dword
stream, so the CP fetched everything and executed nothing past `CP_DRAW_INDX`. `RBBM_STATUS` reads
`0xc0084003` — bits 0 and 1, `HI_BUSY` and `CP_ME_BUSY` — where a healthy post-draw read is `0xc0084001`
(bit 14, `CP_NRT`). The ME is busy *at* the draw. The third draw never even gets fetched (`rptr 292 -> 292`,
`0/4`): once this happens the CP is gone for the rest of the boot.

The vertex count is not the variable, and two boots prove it by swapping it:

| boot | draw 1 | result | draw 2 | result |
|---|---|---|---|---|
| b346 (ladder on) | 65,536 | `4/4` | 1 | `2/4` |
| b349 (ladder off) | 1 | `4/4` | 65,536 | `2/4` |

Same outcome with the counts exchanged. **The second draw blocks regardless of how many vertices either draw
has.** Which means the first draw never leaves the pipe: it is accepted, its fences land, and it is still in
there when the next submission arrives. `fences 4/4` has never meant "the draw finished" — the project knew that
— but this is the first measurement that says what it *does* mean: **accepted and never retired**.

Three consequences, in order of how much they cost if ignored:

1. **Every `changed 0` in this project is downstream of a hung pipe.** The first draw hangs, so no fragment can
   reach the RB, so the target stays as the CPU filled it. The `changed 0` results are consistent with a hung
   pipe and therefore say nothing about the RB, the target format, or the address. They were never evidence
   about those, and the ladder's steps 1..N never executed at all — a second draw cannot run.
2. **b346's conclusion is withdrawn.** The page draw's witness in b346 sampled `RBBM_STATUS` 120,000 times
   during a `2/4` submission — a state in which the pipe is provably holding the previous draw, because that is
   what makes the next one block — and `pipe_busy_or` was `0x00000` throughout, while the CP's own bits read
   `0x04003`. So the four pipe bits are silent in a state where the pipe is definitely not idle. They are
   **inert on a306**, and b346's "the pipe very probably never executes" is not supported. The bits are
   withdrawn as an instrument; the CP bits remain valid.
3. **The project finally has a signal that can say yes.** A second draw is a pipe-drain probe: if its `F2`
   lands, the previous draw drained; if it blocks, the previous draw is still in the pipe. That is a binary,
   per-boot, one-variable test for "did the draw retire", which is exactly what has been missing since 2c —
   and unlike a pixel, it does not depend on the RB, the target or the format being right.

#### b350: a defect found by comparing the two registers that must agree

The pipe hangs on the first draw. The first thing to do with a new instrument is point it at the most likely
cause, and that turned out to be findable without a boot.

`SP_VS_CTRL_REG1.INITIALOUTSTANDING` (bits 24:30) was **0**. fd3 sets it to `vp->total_in`
(`fd3_program.c:226`), and `total_in` is the number of input *components* the vertex shader reads —
`total_in += util_bitcount(vp->inputs[i].compmask)` (`fd3_emit.c:434`). The same count is what
`VFD_CONTROL_0.TOTALATTRTOVS` is set from (`fd3_emit.c:472`), and this driver's `VFD_CONTROL_0` has said **1**
(`0x08480001`) since 2c.

So two registers that describe the same handshake disagreed: the vertex fetch had one input component to
deliver, and the shader processor was told zero were outstanding. That is the shape of a pipe that never
finishes — a producer with something to hand over, a consumer with no slot to receive it in, and no progress
possible on either side. It is also exactly what a 1-vertex draw has looked like since 2c: accepted by the CP,
`fences 4/4`, no fragment, and (b349) still in the pipe when the next submission arrives.

Two sites wrote it — the 2b upload (`OP2GPU8916.cpp`, the `v[3]` at `SP_VS_CTRL_REG0`) and
`op2_c3_shader_bind()` — and both are fixed with `A306_VS_TOTAL_IN = 1`, the component count the VFD decode
already advertises (`WRITEMASK 1`, r0.x). Nothing else changes.

The boot is the drain probe: two submissions, both 1 vertex, both with identical state; run 0 is the draw, run 1
is the probe.

- **run 1 lands `4/4`.** The pipe drained draw 0. The input handshake was the hang, the vertex path is alive, and
  the remaining question is why no fragment reaches the RB — a much smaller question, and the first one this
  project has been able to ask with a pipe that completes.
- **run 1 stops at `F2`.** The handshake was not it, and the probe reproduces b349's `2/4` exactly. The witness
  sample then reports whether anything besides the CP's own bits moved.

The witness is taken in the *blocked* state (2,000 CPU reads of `RBBM_STATUS`, no packets, no delays) rather than
during a healthy draw, because b349 established that this is a state where the pipe provably holds work. Its
`pipe_busy_or` is expected to be `0x00000`, and it is logged beside the fence count rather than remembered from
b346.

One correction to the record while it is fresh: the previous draft of this section proposed testing
`A306_D4_BIND_IN_DRAW` with the probe. That was wrong and would have cost a boot to learn nothing — **b344
already ran that configuration and got `fences 2/4`, with `F2` missing on the *first* draw**. A bind inside the
drawing submission blocks before the draw, so it cannot answer a question about whether a draw drains.

#### b350 result: negative on both boots, and the witness closed a second question

```
b350 run 0 (draw):  1 vertices fences 4/4 rptr 98->195  w=97 me=0x00000000
b350 run 1 (probe): 1 vertices fences 2/4 rptr 195->292 w=97 me=0x00000000
b350 run 1: witness 2000 samples, pipe_busy_or=0x00000 cp_busy_or=0x04003
```

The two boots agree line for line. `INITIALOUTSTANDING` was a real defect — the two registers that describe the
input handshake genuinely disagreed — and fixing it changed nothing about the drain. It stays fixed, and the
record now says plainly that it was not the hang.

The witness is the second result, and it is the one that retires b346. b346 sampled `RBBM_STATUS` 120,000 times
while a draw was in flight, got `pipe_busy_or = 0x00000`, and concluded the pipe never ran. b350 sampled it 2,000
times in a state where the pipe **provably** holds work — a blocked submission, the state b349 identified — and
got the same zero, while the CP's own bits read `0x04003`. So the four pipe-busy bits (15 VBIF, 16 TSE, 17 RAS,
18 RB) are inert on a306; they are not a window into the pipe and never were. **b346's conclusion is withdrawn**,
not because its numbers were misread but because its instrument cannot report the thing it was asked about.

That leaves static comparison against fd3 exhausted: 3D state, shader bytes, `OBJ_START`/`OBJ_OFFSET`,
`CP_LOAD_STATE` encoding, RB mode, the VFD/VPC/SP/HLSQ fields, `SP_SP_CTRL_REG` (`SLEEPMODE` 1),
`HLSQ_CONTROL_0` (`CONSTMODE` 0) all match field for field. The next experiment therefore stops comparing 3D
state and reads the whole of the init sequence instead.

#### b352: the packet every a3xx gets and this port never sent

`a3xx_hw_init()` ends with two statements, and only the first of them was ever copied into this driver:

```c
gpu_write(gpu, REG_AXXX_CP_ME_CNTL, 0);      /* clear ME_HALT */
return a3xx_me_init(gpu) ? 0 : -EINVAL;
```

`a3xx_me_init()` (`a3xx_gpu.c:87`) appends one `CP_ME_INIT` packet — opcode `0x48`
(`adreno_pm4.xml`, *"initialize CP's micro-engine"*), 17 payload dwords — flushes `CP_RB_WPTR`, and waits for
`a3xx_idle()`. **Every a3xx the Linux kernel drives gets this packet on every hardware init.** This port has
`CP_ME_INIT` in its own header comment as *"stage C's problem"* (line 6, and again at line 49) and never came
back for it: the ME is loaded, verified, unhalted and submitted to, and the init packet is simply absent. It is
the only packet in mainline's init sequence that this driver omits.

Why this is the right question to ask now. b349 established the shape of the failure: the first draw is
*accepted* (`F2` lands, `4/4`) and never leaves the pipe; a second draw cannot even be accepted (`2/4`, blocked
at `CP_DRAW_INDX`); the vertex count is not the variable, because exchanging the counts between the two boots
changed nothing. Accepted-and-never-dispatched, followed by cannot-be-accepted, is what a **ring-out queue that
never drains** looks like from the ring. The ME owns that queue, and `CP_ME_INIT` is the packet that initialises
the ME. A ME that was never initialised would still run `CP_MEM_WRITE` and `CP_EVENT_WRITE` — ME-local memory
traffic, which is all this driver has ever proven works — and could stall the first packet that has to be
forwarded to the 3D front end. That is the observed asymmetry exactly: the CP is demonstrably alive and only the
draw stalls.

The payload is mainline's, verbatim (`a3xx_gpu.c:87-112`), because the experiment is *"does the packet a working
driver sends change the outcome"*, not *"can this port guess the payload"*. The values are copied without
interpretation; the field comments in `op2_cp_me_init()` are prefixed `a2xx:` and name the field a2xx documents at
that position, and nothing else is claimed.

Placement follows mainline: the packet goes in at `ring[0]`, after the ring is armed and the ME unhalted, and it
is published **on its own** before the C2 probe, so the boot yields one unambiguous fact first. The C2 packets
shift up 18 dwords; the b350 drain probe runs afterwards **unchanged**, so any change in the draw is
attributable to this packet and nothing else.

| `b352 me_init:` | reading |
|---|---|
| `RETIRED` | the ME consumed its own init. The boot then answers the real question — b350 run 1 lands `4/4` (the pipe drained) or stops at `F2` as before (the init was not it). |
| `DID NOT RETIRE` | the ME will not take its own initialisation. That *is* the answer: the draw question is downstream of a ME that cannot be initialised at all, and `ME_STATUS`/`CP_ME_CNTL` on the same line say why. |
| line absent | `hwInit`/`ringStart` never reached it. Read the preceding C2 lines before anything else. |

One ambiguity is designed in and must be read around: `RPTR` is this boot's `a3xx_idle()` criterion, not a
property of the packet. If `CP_ME_INIT` re-initialises the ME's read pointer, `RPTR` returns to 0 and the line says
`DID NOT RETIRE` while the packet actually ran. The C2 magic on the next lines settles it — **magic lands +
`DID NOT RETIRE` means the packet retired and `RPTR` was reset**, and the packet is to be read as retired.

#### b352 result: the packet retires — and the boot is confounded, so it answers nothing else

```
C2: b352 me_init: 18 dwords at ring[0], rptr=18 (want 18) after 0 ms, wptr=18
    me=0x00000001 me_status=0x84aeb4b0 -> RETIRED
C2: ME unhalt 0x00000001 -> 0x00000000 (halted=0) ME_STATUS 0xb0193250 -> 0x84aeb4b0
C2: scratch=0xc0ffee01 exec=1 | mem cached=0xbeef5678 ... | RPTR=23 WPTR=23
C3: IB 0x91b18000 15 dw ... submit at ring[23] -> WPTR 29
C3: CACHE_FLUSH_TS retired - the CP completed a flush handshake with UCHE
C3S: rewind: RPTR 29 -> 32 (RB_CNTL=0x0800000c), primer at 19
C3S: fences 0/8 alive=0xdeadbeef ... RPTR=136 WPTR=136
C3S: stopped after 0 fences - the first missing one names the group
C3D: 2b landed 0/8 fences - not programming draw state
C3Y: 2c landed 0/4 groups - not drawing
```

Both boots identical. Three facts, one of which is the answer to a different question:

1. **`CP_ME_INIT` retires.** `RPTR` reached 18 within the first millisecond, `ME_STATUS` moved
   (`0xb0193250` → `0x84aeb4b0`), and C2 and C3 both still ran afterwards — the CP follows an indirect buffer,
   `CACHE_FLUSH_TS` retires. So the packet is legal on this silicon, the ME accepts it, and it does not wedge
   anything. It is a fair instrument, which is all b352 had to establish.
2. **The experiment was confounded and the draw was never asked.** Putting 18 dwords at `ring[0]` moved
   everything after it: C2's tail went 5 → 23 and the C3 indirect buffer's end 11 → 29.
3. **The 2b stage's sacrificial head is sized to the rewind, not fixed by nature.** The rewind does not go to 0;
   it rounds `RPTR` **up to the next 16-dword boundary** — b350: `11 → 16`, b352: `29 → 32`. 2b's stream carries
   a fixed 16-dword head, correct for a resume at 16 and 16 dwords short for a resume at 32, so the CP began
   mid-packet and not one fence landed.

That third fact is worth keeping independent of the ME question: **any change to the ring's end pointer changes
what 2b must pad.** It is the reason b353 does not just re-run b352 with the packet inline.

#### b353: the same packet, priced at three dwords instead of eighteen

`CP_ME_INIT` moves into an indirect buffer of its own; the ring gets a three-dword `CP_INDIRECT_BUFFER` pointing
at it. The three is chosen, not incidental:

| | C2 packets | WPTR after C2 | C3 IB | WPTR after C3 |
|---|---|---|---|---|
| b350 | `ring[0..4]` | 5 | `ring[5..7]` | **11** |
| b353 | `ring[3..7]` | 8 | `ring[8..10]` | **11** |

`WPTR` is 11 either way, so 2b's rewind still rounds `11 → 16` and its fixed 16-dword head is still exactly
right. Every stage downstream of C2 is byte-for-byte the b350 configuration, which is what makes the ladder
readable again.

The indirect buffer also replaces the weaker witness. `RPTR >= 3` would only prove the CP fetched the
`CP_INDIRECT_BUFFER` header — which the ME does not have to execute. So the buffer ends with a `CP_MEM_WRITE` of
`0x1e17c0de` to status dword 120, **after** `CP_ME_INIT`: the word landing is proof the ME executed the init and
kept going, and it is a fact about the packet rather than about the ring pointer.

| `b353 me_init:` | reading |
|---|---|
| `EXECUTED` | the packet ran. The ladder then answers the real question: b350 run 1 lands `4/4` (the pipe drained) or stops at `F2` as before (the init was not it). |
| `DID NOT EXECUTE`, C2 magic lands | the ring ran and the buffer was skipped — an IB-at-arm problem. The next experiment is where the IB sits, not the ME. |
| `DID NOT EXECUTE`, C2 magic missing | the ring did not run at all. |

#### b353 result: the packet executes, and the 2b stage wedges where b350's did not

```
C2: b353 me_init: 21 dwords in IB 0x91b26000, ring[0..2] = IB, witness 120
    (want 0x1e17c0de got 0x1e17c0de) after 0 ms, rptr=3 wptr=3
    me=0x00000001 me_status=0x86a634a9 -> EXECUTED
C2: ME unhalt 0x00000001 -> 0x00000000 (halted=0) ME_STATUS 0xb2193250 -> 0x86a634a9
C2: scratch=0xc0ffee01 exec=1 | mem cached=0xbeef5678 ... | RPTR=8 WPTR=8
C3: IB 0x91b27000 15 dw ... submit at ring[8] -> WPTR 14
C3S: rewind: RPTR 14 -> 16 (RB_CNTL=0x0800000c), primer at 19
C3S: ME_CNTL 0x18000000 -> 0x20000000 ME_STATUS 0x86a634a9
     RPTR=136 WPTR=136 RBBM=0x80004001 AHB_ERR=0x10100084
C3S: rewind 14 -> 16, fence0=lost
C3S: stopped after 0 fences - the first missing one names the group
C3D: 2b landed 0/8 fences - not programming draw state
C3Y: 2c landed 0/4 groups - not drawing
```

Both boots agree. **The indirect buffer executes**: the witness word at status dword 120 landed within the first
millisecond, `RPTR` reached 3, and C2 and C3 both ran afterwards. So `CP_ME_INIT` can be delivered this way, and
an indirect buffer at arm time is safe — neither was known before this boot.

**The 2b stage then fails, and it is the same stage, the same stream and the same code as b350's 8/8.** The
differences, side by side:

| | b350 (8/8) | b353 (0/8) |
|---|---|---|
| `RPTR` before the 2b rewind | 11 | 14 |
| rewind reports | `11 -> 16` | `14 -> 16` |
| `ME_CNTL` after 2b's unhalt | `0x00000000` | `0x20000000` (BUSY) |
| `RBBM_STATUS` | `0xe0004001` | `0x80004001` |
| `AHB_ERR` | `0x0000009c` | `0x10100084` |
| fences | 8/8 | 0/8 |

`AHB_ERR` moving off its long-standing `0x9c` is the sharpest of these: something in 2b performed a memory
access that the bus rejected, and the ME stayed busy afterwards. Two candidate causes, and b353 cannot separate
them:

- **(a) `CP_ME_INIT` ran**, so the ME's state is different. The packet executed; something then goes wrong
  inside 2b that never goes wrong without it.
- **(b) the ring's end pointer is 14, not 11**, because the indirect buffer costs three dwords. Both round up to
  16 — which is what the rewind reports and what 2b's 16-dword head is sized for — but 11 is the only value
  known to work, and "both round to 16" is an inference about the hardware, not a measurement.

#### b354: the control — same layout, same buffer, packet removed

`A306_ME_INIT_PACKET = 0`. The indirect buffer still sits at `ring[0..2]`, still holds its witness write, C2
still ends at `WPTR 8`, the C3 indirect buffer still ends at `WPTR 14`, and the 2b rewind still reports
`14 -> 16`. The only thing removed is the 18-dword packet.

| outcome | reading |
|---|---|
| witness lands, 2b `8/8` | `CP_ME_INIT` is what breaks 2b. A finding in its own right: the packet mainline sends on every init wedges this port's state upload, and the next question is which of its 17 dwords does it. |
| witness lands, 2b `0/8` | `CP_ME_INIT` is not the cause; the 3-dword shift is, and the ring's end pointer has to be back at 11 exactly before the ME question can be asked again. |
| witness missing | the indirect buffer does not execute at arm time — then b353's `EXECUTED` came from the packet, not the buffer, and the IB-at-arm question comes first. |

#### b354 result: `CP_ME_INIT` is exonerated, and the 2b head is on a lucky alignment

```
C2: b354 me_init: packet=0, 3 dwords in IB 0x91b18000, ring[0..2] = IB,
    witness 120 (want 0x1e17c0de got 0x1e17c0de) after 0 ms, rptr=3 wptr=3
    me=0x00000001 me_status=0x86e6b4b9 -> EXECUTED
C3S: rewind: RPTR 14 -> 16 (RB_CNTL=0x0800000c), primer at 19
C3S: rewind 14 -> 16, fence0=lost
C3D: 2b landed 0/8 fences - not programming draw state
C3Y: 2c landed 0/4 groups - not drawing
```

Both boots agree, and the answer is **(b)**: with the 18-dword packet removed and every pointer value unchanged, the
2b stage still lands `0/8`. So `CP_ME_INIT` does not break 2b, and the candidate list from b353 collapses to one
item — **the ring's end pointer, 14 instead of 11**.

That is a harder result than it looks, because the rewind reports `14 -> 16` in this boot and `11 -> 16` in b350.
If the read-back were the resume point, the two boots would resume at the same dword and behave identically. They
do not. Therefore:

> **`CP_RB_RPTR` read back after a rewind is not the CP's resume pointer.** It is a prefetch-rounded report —
> `11 -> 16`, `14 -> 16`, `29 -> 32` are all "round up to the next 16-dword line". The 2b stage's fixed 16-dword
> head was sized for the *report*, not for the *resume point*, and it has been correct only because b350 is the
> one configuration where the two coincide (11 is the header of the first real packet in the stream).

This also re-reads a piece of old evidence. b308-b312 concluded "the first 64-byte line is a dead zone after a
rewind" and built the head around it. That conclusion is not withdrawn — 5/8 in b308 is still 5/8 — but the
mechanism it implies is now in question, and the head is not the robust construction it was believed to be.

**The consequence for the plan is structural, not incremental.** The 2b stage is the platform the ladder stands
on, and its correctness depends on a ring pointer that any new packet changes. So the me_init experiment cannot
be run by *adding* a packet anywhere in the ring: adding three dwords anywhere before 2b breaks the stage, and
adding eighteen breaks it worse. The packet has to cost the ring **zero dwords**.

#### b355: `CP_ME_INIT` inside the C3 indirect buffer — zero ring cost

Stage C3 already submits an indirect buffer, and its dword count is a field in a three-dword ring packet. Growing
that buffer costs the ring nothing:

| | C2 | WPTR | C3 ring packet | WPTR |
|---|---|---|---|---|
| b350 | `ring[0..4]` | 5 | `ring[5..7]` → IB of 15 dw | **11** |
| b355 | `ring[0..4]` | 5 | `ring[5..7]` → IB of 36 dw | **11** |

The ring is byte-for-byte b350's — same C2 position, same C3 position, same end pointer 11 — and `CP_ME_INIT`
executes as the first packet *inside* the indirect buffer, before the 3D reachability sweep and before 2b's state
upload. The 2b rewind therefore sees 11 exactly as it did in the boot that worked.

The buffer gains a dedicated witness between the packet and C3's existing words: `CP_ME_INIT`, then a
`CP_MEM_WRITE` of `0x1e17c0de` to status dword 120, then C3's own scratch write. So the boot distinguishes
"`CP_ME_INIT` executed and the ME continued" (witness and `pre` both land) from "`CP_ME_INIT` wedged the ME"
(neither lands) — and C3's `pre`/`flush`/`post`/`alive`/`ringtail` words carry the rest as they always have.

If 2b lands `8/8` and the ladder runs, the drain probe finally answers the question b349 posed with the ME
initialised. If 2b lands `0/8` again, the 2b head has to be rebuilt against the real resume point before any
further draw experiment is worth a boot.

#### b355 result: `CP_ME_INIT` unblocks the pipe — the second draw no longer stalls

```
C3: IB 0x91b15000 36 dw, status 0x91b16000; submit at ring[5] -> WPTR 11
C3: b355 me_init witness 120 = 0x1e17c0de (want 0x1e17c0de) -> CP_ME_INIT EXECUTED
C3S: rewind: RPTR 11 -> 16 (RB_CNTL=0x0800000c), primer at 19
C3S: fences 8/8 alive=0xc3b20001 ... ME_CNTL 0x18000000 -> 0x00000000 AHB_ERR=0x0000009c
C3S: rewind 11 -> 16, fence0=landed
C3S: the whole chain retired - CP type-0 reaches the pipe window AND HLSQ accepts CP_LOAD_STATE
C3D: groups 4/4 gras=0xc3d20001 rb=0xc3d20002 pc=0xc3d20003 vpc=0xc3d20004
C3Y: canary (primer + 1 fence at 93): idle=1 rptr 93->98 fence=LANDED
C3Y: b350 run 0 (draw):  1 vertices fences 4/4 rptr  98->195 w=97 me=0x00000000
C3Y: b350 run 0: t(F0)=60 t(F1)=450 t(F2)=629 t(F3)=660 (f2-f1=179 f3-f2=31) idle=1
C3Y: b350 run 1 (probe): 1 vertices fences 4/4 rptr 195->292 w=97 me=0x00000000
C3Y: b350 run 1: t(F0)=59 t(F1)=433 t(F2)=617 t(F3)=647 (f2-f1=184 f3-f2=30) idle=1
C3Y: b350 target after two draws: changed 0
C3Y: page draw into 0x91b25400: idle=1 at=292 rptr 292->389 fences 4/4 changed 0
```

Both boots agree line for line. **Run 1 — the drain probe — lands `4/4` for the first time in this project.**
Every boot from b319 to b354 reported `2/4` here. Read through b349's instrument, whose whole purpose was to be
agnostic about *why*:

> **the pipe no longer holds the first draw.** The submission that follows a draw is accepted, executed and
> retired, so whatever `CP_DRAW_INDX` does now, it does not leave the ring-out queue permanently full.

Four things follow, and the order matters:

1. **`CP_ME_INIT` was the missing initialisation.** Not a state field, not a packet encoding, not a clock — the
   command processor was never initialised. b352-b354 spent three boots proving the packet itself is legal and
   that it is not what breaks 2b; b355 shows what it *fixes*. The mechanism is consistent with the shape b349
   found: the ME owns the ring-out queue that forwards draws to the 3D front end, and an uninitialised ME
   accepts `CP_MEM_WRITE`/`CP_EVENT_WRITE` (ME-local) while the first forwarded draw never drains.
2. **The whole ladder now runs, every stage green**: 2b `8/8`, 2c `4/4` groups, the canary `LANDED`, both draws
   `4/4`, the page draw `4/4`. That is the first boot in which every gate the project built is open at once.
3. **And the draw still writes nothing.** `changed 0` on the two 64 KiB targets *and* on the status page used as
   a target. So the fragment never reaches the RB — but this time that is a *statement about the fragment path*,
   not an artefact of a wedged CP. **Every `changed 0` before this boot was downstream of a hung pipe and is
   unmeasured, not falsified.** That includes all the RB/target-format/address work from b319 to b354.
4. **b346's witness is now readable, and it still says the pipe bits are inert** (`pipe_busy_or=0x00000`,
   `cp_busy_or=0x04001`, 400 samples, taken while the fence was out). With the drain no longer blocking, this
   boot is the cleanest sample that instrument will ever get, and it still reports nothing. b346's withdrawal
   stands on better evidence than before.

The next question is therefore the one b350's branch table wrote down for this exact outcome, and it is a much
smaller question than "why does the pipe hang": **does `CP_DRAW_INDX` reach the pipe at all, or is it discarded
between the CP and the front end?** The RBBM busy bits cannot answer it (point 4), so the instrument has to be
cost.

#### b356: draw cost as a work probe

b349 established that the CP-side cost of an accepted draw is ~30 ticks (`f3-f2`) and that this number is
stable across boots. A draw that is *rasterised* cannot cost the same as a draw that is *dropped*: 65,536
vertices is 65,536 primitive-assembly and rasterisation steps, even when they all fetch the same vertex
(`FETCHSIZE 0`, `BUFSTRIDE 0`, the memory-safety argument from b349). So the same submission, run at three
vertex counts, separates the two:

| `f3-f2` at 1 / 1,024 / 65,536 vertices | reading |
|---|---|
| flat, ~30 ticks at all three | the draw is discarded before the pipe. The front end never sees it, and the question is `PC`/`VFD`/`VSC` dispatch — not the RB. |
| grows with the vertex count | the pipe rasterises. The vertex path is alive and the fault is downstream: `RB_MRT`/`RB_RENDER_CONTROL`/target format, i.e. exactly the `changed 0` work, which becomes readable again for the first time. |

Three submissions, all draws, identical state, only `NumIndices` differing — the same structure b349 used, with
the probe question replaced by a cost question because the probe is no longer blocked.

#### b356 result: null — the instrument does not wait for the pipe, again

```
C3Y: b356 run 0 (1 vertices):     fences 4/4 ... f2-f1=185 f3-f2=27 idle=1
C3Y: b356 run 1 (1024 vertices):  fences 4/4 ... f2-f1=179 f3-f2=30 idle=1
C3Y: b356 run 2 (65536 vertices): fences 4/4 ... f2-f1=175 f3-f2=29 idle=1
C3Y: b356 target after three draws: changed 0
```

Both boots agree, and the numbers are flat: 27 / 30 / 29 ticks for 1 / 1,024 / 65,536 vertices. **The result is a
null, not a measurement of the pipe**, and the reason is one line of fd3 that this project has now failed to read
twice:

```c
/* fd3_emit.h:94 */
static inline void fd3_emit_cache_flush(...)
{
   fd_wfi(batch, ring);          /* <- the pipe barrier */
   OUT_PKT0(ring, REG_A3XX_UCHE_CACHE_INVALIDATE0_REG, 2);
   ...
}
```

`fd_wfi` is the drain. `CACHE_FLUSH` is the cache barrier and does not wait for the pipe. b349 recorded exactly
this from the other side ("`CP_EVENT_CACHE_FLUSH` does not wait for the pipe") and then b356 built a timing whose
only barrier was the flush. **Any measurement in this driver whose only barrier is `CACHE_FLUSH` measures the CP.**

What b356 does establish, and it is not nothing: three draws at wildly different vertex counts all retire `4/4`
with an identical CP-side cost, the `me` field stays 0, and the target stays untouched. The submission is healthy
and the CP cost is genuinely flat. It says nothing about the pipe.

#### b357: `CP_WAIT_FOR_IDLE` between the draw and the flush

The same three submissions, with the one packet that makes the number mean something. `CP_WAIT_FOR_IDLE`
(opcode `0x26`, one payload dword, measured in b315) goes between `CP_DRAW_INDX` and the flush, so `t(F3)-t(F2)`
cannot land until the pipe reports idle.

| `f3-f2` at 1 / 1,024 / 65,536 | reading |
|---|---|
| grows with the count | the pipe executes the vertices. The vertex path is alive, the fault is downstream in the RB, and every `changed 0` since b319 becomes readable again. |
| flat at ~30 ticks | the pipe does no work that scales with the count. The front end never executes the vertices; the question is `PC`/`VFD`/`VSC` dispatch. |
| run 0 lands `2/4` or `3/4` | `CP_WAIT_FOR_IDLE` itself did not retire — the pipe never goes idle after a draw. Louder than any tick count, and it names the pipe rather than the CP. |

#### b357 result: the pipe executes every vertex — the fragment is lost in the RB

```
b357 run 0 (1 vertices):     fences 4/4 ... f2-f1=183 f3-f2=229    idle=1
b357 run 1 (1024 vertices):  fences 4/4 ... f2-f1=179 f3-f2=2204   idle=1
b357 run 2 (65536 vertices): fences 4/4 ... f2-f1=178 f3-f2=131229 idle=1
b357 target after three draws: changed 0
```

Boot 1: `229 / 2204 / 131229`. Boot 2: `235 / 2206 / 131231`. The two agree to within 6 ticks on a
131,000-tick measurement, and the shape is unmistakable:

| vertices | `f3-f2` | ticks/vertex |
|---|---|---|
| 1 | 229 | — (fixed overhead ≈ 200) |
| 1,024 | 2,204 | 2.15 |
| 65,536 | 131,229 | 2.00 |

**65,536 vertices cost 570× what one costs.** The pipe executes the vertex stream. This is the first measurement
in the project that says so, and it is the one b346's inert busy bits could never make.

Three consequences, in order of how much they change:

1. **The vertex path — VFD, SP, VPC, and the whole state block — is correct.** Every value compared against fd3
   field by field, every shader byte, `OBJ_START`, `CP_LOAD_STATE`, the input handshake: they work. The
   suspicion that the draw was being discarded before rasterisation is dead, and it died with a number rather
   than an argument.
2. **The fragment is lost downstream of the vertex stage**, i.e. in point rasterisation or in the RB write. That
   is the only place left, and it is a much smaller place than "the pipe never runs".
3. **Every `changed 0` since b319 becomes readable again** — with the important qualification that it is readable
   *now*, against a pipe that executes, and was not readable then. The RB configuration is no longer a guess
   among guesses; it is the remaining subject.

The instrument itself is worth keeping in the record, because it is the third attempt at this question and the
first that works:

> **`CACHE_FLUSH` does not wait for the pipe. `CP_WAIT_FOR_IDLE` does.** fd3 emits `fd_wfi` *before*
> `fd3_emit_cache_flush`'s cache packet (fd3_emit.h:94). Any timing in this driver whose only barrier is the
> flush measures the CP — b349's timing half and b356 in full are both nulls for that reason and no other.

#### b358: `RB_MRT[0].CONTROL.ROP_CODE` — 0 is CLEAR, not COPY

With the vertex path proven, the RB is the only remaining subject, so it gets read field by field against
`adreno_common.xml` rather than compared as a block. The first field that is wrong is the write path itself:

```
<value name="ROP_CLEAR"         value="0"/>
<value name="ROP_COPY_INVERTED" value="3"/>
<value name="ROP_COPY"          value="12"/>
<value name="ROP_SET"           value="15"/>
```

`RB_MRT[0].CONTROL.ROP_CODE` is bits 8..11 and this driver has written **0** since 2c, under a comment that read
*"ROP_CODE 0 = copy"*. It is `ROP_CLEAR`: the RB is told to ignore the fragment's colour and write zero. fd3 uses
`ROP_COPY` for a rendering pass (`fd3_gmem.c:579`, `fd3_emit.c:761`) and `ROP_CLEAR` only for its clear pass
(`fd3_gmem.c:864`).

ROP_CLEAR still writes, so this cannot by itself explain `changed 0` — a target receiving fragments would have
shown zeros, and `changed` counts dwords that differ from the fill pattern. But it must be right before any
target result can be read, and it is the first wrong field in the block that is now the only suspect.

| outcome | reading |
|---|---|
| the target changes | fragments reach the RB. The write path is open, and the question becomes what colour arrives — the scan reports the first changed dword and its value. |
| the target stays 0 | the fragment dies before the RB even with a correct ROP. Next suspects, in order: `GRAS_CL_VPORT`/scissor/point size, then the FS output mapping. |


#### b358 result: three clean boots out of four, and `changed 0` again

`MRT0_CONTROL` now reads `0x0f000c00` (`ROP_CODE` 12, `COMPONENT_ENABLE` 0xf) and the target is still
`changed 0 red -1`. The vertex cost reproduces b357 to within 2 ticks, so the boot is measuring the same pipe:

```
b358  boot 2:  237 / 2214 / 131231   ticks for 1 / 1,024 / 65,536 vertices
b358b boot 1:  237 / 2209 / 131227
```

**Boot 1 of the first run disagreed with everything and is recorded as unexplained, not as a result.** It reported
`fences 2/4` on run 0 and `0/4` on runs 1-2, `rptr 197->197`, `CP_ME_CNTL 0x00000000`, `RBBM_STATUS 0xe0004003`,
`ahb=0x0000009c`, and a 988-line log. Rather than draw a conclusion from a boot that failed differently from its
own sibling, the identical image was re-run as `b358b`, which produced two clean boots. So b358 is **3 clean boots
out of 4**, and the fourth is a submit-path failure with the shape of b328/b337/b339: the CP did not consume the
stream, and nothing about the draw can be read from it.

#### b359: `RB_MRT[0].BUF_BASE` — the one field chosen by reading mesa instead of measuring hardware

Every other register in this driver was settled by measurement or by a field table. One was not:

```xml
<reg32 offset="0x2" name="BUF_BASE">
    <doc>offset into GMEM (or system memory address in bypass mode)</doc>
    <bitfield name="COLOR_BUF_BASE" low="4" high="31" shr="5" type="hex"/>
</reg32>
```

`low=4 high=31 shr=5` reads as `reg = (addr >> 5) << 4`, which for a 32-byte-aligned target is `addr / 2`. The
driver has written the **raw** address since b340, and the ledger says why: fd3's sysmem path uses
`OUT_RELOC(ring, rsc->bo, offset, 0, -1)` (`fd3_gmem.c:118`) rather than the packing macro its binning path uses
(`fd3_gmem.c:114`). docs/08 recorded that as *"settled, and not by argument"* — and that phrase is the problem.
It was settled by reading which macro fd3 uses, not by observing what the hardware does with the register.

If the field is packed, a raw write is decoded as `(reg >> 4) << 5` = **`addr * 2`**. The RB then writes four
bytes per pixel into memory nobody scans, at a 32-bit-truncated address that is still inside RAM (for
`tgtPhys = 0x91b2xxxx` the doubled address is `0x2365xxxx`, about 593 MB), with no fault, no bus error, and four
landed fences. **That is precisely what `changed 0` has looked like for forty boots**, and it is the only failure
mode left that explains all of it at once: the draw retires, 65,536 vertices cost 570x one vertex (b357), and the
state matches fd3 field for field (b352-b358).

Three submissions, one point each, same state, one field different, and **each run re-fills the window and scans
it itself** so that two runs cannot be read as one shared silence:

| run | `BUF_BASE` | everything else |
|---|---|---|
| 0 | packed, `(addr >> 5) << 4` | as b358 |
| 1 | raw, `addr` | the b340-b358 control, in the same boot |
| 2 | raw | + the fd3-completeness bundle |

Run 2's bundle is three things at once and is deliberately **not** an attribution: `GRAS_SC_WINDOW_SCISSOR_TL/BR`
(`0x2079`/`0x207a`, written by fd3 on every draw at `fd3_emit.c:671-675` and never by this driver) plus
`RB_WINDOW_OFFSET` (`0x210e`), the two regid sentinels (`SP_FS_OUTPUT_REG.DEPTH_REGID` and `SP_FS_MRT[1..3]` set
to `0xFC` = `regid(63,0)` = INVALID_REG instead of 0 = r0 — the third and fourth instance of the b333/b341
mistake), and a 4092 px point so that "no fragment exists" and "the point was too small to cover a pixel" stop
being the same reading.

| outcome | reading |
|---|---|
| run 0 red at dw 0 | the field is packed and the RB has been writing at twice the target address since b340. Every `changed 0` in this project is explained, and the next boot is cleanup. |
| run 1 red at dw 0 | the field is raw and b340 was right. The address is not the fault; the question returns to geometry, which run 2 bounds. |
| neither, run 2 red | the fault is in the bundle — window scissor, the sentinels, or the point size. One more boot splits it. |
| nothing red | all of the above are eliminated and the fragment dies before the RB sees it, in PA/SU primitive setup — the only block this file has not re-read. |

The page draw is left at `step 1` (raw, 1.0 px, no bundle) on purpose: it is the cross-boot control, and if the
address is the fault it should keep reporting `changed 0` while run 0 turns red.

#### b359 result: all three runs silent, on both boots — four hypotheses gone in one boot

```
boot 1                                    boot 2 (ring replay)
run 0  packed   4/4  f3-f2=233  changed 0  4/4  f3-f2=235  changed 0
run 1  raw      4/4  f3-f2=132  changed 0  4/4  f3-f2=135  changed 0
run 2  bundle   4/4  f3-f2=136  changed 0  4/4  f3-f2=133  changed 0
page draw       4/4             changed 0  4/4             changed 0
```

Two boots, agreeing to 2 ticks. Read the runs in order:

- **The address is not the fault.** If the field were packed, run 0 would have been the first write to a target in
  the project's history. It was silent, so the packed encoding is not the right one — `b340`'s raw write stands,
  and `OUT_RELOC(…, -1)` does emit what the field wants. That also means the RB has been writing to the address it
  was given all along, which removes the one explanation that covered every observation at once.
- **The window scissor is not what clips the fragment.** `0x2079`/`0x207a` written as `0,0..63,63` changed nothing.
- **The regid sentinels are not what discards it.** `DEPTH_REGID` and `SP_FS_MRT[1..3]` at `0xFC` changed nothing.
- **Coverage is not what it lacked.** A **4092 px** point at the centre of pixel 0 covers all 4,096 pixels of a
  64×64 target. Nothing. A fragment that exists cannot miss that target; so either no fragment exists, or the RB
  discards every one it is handed.

Those last two are the whole remaining space, and they are not the same bug.

#### b360: the clear-pass geometry — disable the transform and the divide

fd3's clear pass is the one draw in fd3 that **cannot depend on a vertex shader**: it is a `RECTLIST` with
immediate vertices, so its coordinates come from the packet. To make that work it configures the front end to
stop transforming anything (`fd3_gmem.c:264-281`):

```
GRAS_CL_VPORT_XOFFSET 0.0f   XSCALE 1.0f   (likewise Y, Z)
GRAS_CL_CLIP_CNTL = CLIP_DISABLE | ZFAR_CLIP_DISABLE | VP_CLIP_CODE_IGNORE
                  | VP_XFORM_DISABLE | PERSP_DIVISION_DISABLE      = 0x003b0000
```

`GRAS_CL_CLIP_CNTL` (0x2040) had **never been written by this driver at all** — not by the C3 stream, not at
init. Every draw this project has ever submitted ran with the hardware's reset value of it. The rest of that
group is in the same position: `RB_DEPTH_CONTROL` (0x2100), `RB_STENCIL_CONTROL` (0x2104),
`RB_STENCILREFMASK` (0x2108) and `RB_Z_CLAMP` (0x2114) are all written by fd3 on every batch and none of them
has ever been written by the C3 stream. They are all 0 for a draw with no depth or stencil test, and this file
has *assumed* they reset to 0 since b313. A reset value with `Z_TEST_ENABLE` set and `ZFUNC NEVER`, or a stencil
`FUNC` of `NEVER`, kills every fragment at the RB while the draw still retires and the pipe still executes the
vertices — from outside, indistinguishable from "no fragment ever arrived".

b360 writes all five, and runs two geometries in one boot:

| run | viewport | clip | point | vertex shader's c0 |
|---|---|---|---|---|
| 0 | 1:1, no transform | `0x003b0000`, divide off | 4092 px | `(0.5, 0.5, 0, 1)` |
| 1 | 31.5 / 32, as since b325 | 0, transform on | 1.0 px | `(0.5, 0.5, 0, 1)` |

c0 moves from `(-0.96875, -0.96875)` to `(0.5, 0.5)`, and that is not a second variable: `0.5` is the centre of
pixel 0 with a 1:1 viewport, which is the same pixel `-0.96875` produced through the 31.5/32 transform. Through
the *old* viewport the same `0.5` lands on pixel 47, still inside the target — so neither run depends on the
other's arithmetic.

Why this is the right question: `HPOS = (0,0,0,0)` is not a position, it is a discard, and it is exactly what the
vertex shader produces if `c0` never reached the constant file. Every draw so far has depended on the clipper and
the perspective divide turning a clip coordinate into a window coordinate. With `VP_XFORM_DISABLE` and
`PERSP_DIVISION_DISABLE` the position is used directly, so `w` stops being able to kill the primitive.

| outcome | reading |
|---|---|
| run 0 fills the target | the rasteriser and the RB accept fragments. The fault was upstream in the transform or the divide, i.e. in `c0`/the constant file or in the viewport path — and run 1's silence then localises it to the transform. |
| run 0 silent, run 1 silent | a fragment with a window coordinate of `(0.5, 0.5)`, a 4092 px point, clipping off, depth and stencil explicitly off and a valid target still writes nothing. The RB is not receiving fragments at all, and the next subject is the primitive path — PA/SU — not the shader. |
| run 1 red | the control is not a control: `(0.5, 0.5)` through 31.5/32 reaches the target, which would mean the *old* geometry worked and every earlier silent boot was silent for a different reason. |


#### b360 result: the clear pass is silent too — the RB is not discarding, it is not being handed anything

```
run 0  clear pass: 1:1 vp, clip off, 4092 px   fences 4/4  f3-f2=242  changed 0
run 1  control: 31.5/32 vp, clip on, 1.0 px    fences 4/4  f3-f2=136  changed 0
page   status page, clear pass                 fences 4/4             changed 0
```

A fragment at window `(0.5, 0.5)`, with `CLIP_DISABLE` and `PERSP_DIVISION_DISABLE` so `w` cannot kill it, a
4092 px point covering all 4,096 pixels of the target, `RB_DEPTH_CONTROL`/`RB_STENCIL_CONTROL`/`RB_STENCILREFMASK`
explicitly zero, `RB_Z_CLAMP` written, and a target the GPU demonstrably writes — and nothing.

That splits b359's last ambiguity. The RB is not dropping fragments it is handed; **it is not being handed any**.
So the subject moves one block upstream, to GRAS and PA/SU, and the register that decides where GRAS sends a
fragment had never been written.

#### b361: `GRAS_SC_CONTROL` — the register that decides where GRAS sends the fragment

```xml
<reg32 offset="0x2072" name="GRAS_SC_CONTROL">
    <bitfield name="RENDER_MODE"  low="4" high="7"  type="a3xx_render_mode"/>
    <bitfield name="MSAA_SAMPLES" low="8" high="11" type="a3xx_msaa_samples"/>
    <bitfield name="RASTER_MODE"  low="12" high="15"/>
</reg32>
```

with `RB_RENDERING_PASS = 0`, `RB_TILING_PASS = 1`, `RB_RESOLVE_PASS = 2` (`adreno_common.xml:327-329`).

fd3 writes it on every batch — `RENDER_MODE(RB_RENDERING_PASS) | MSAA_SAMPLES(MSAA_ONE) | RASTER_MODE(0)` in
`fd3_emit_restore` (`fd3_emit.c:850`) and again on either side of its binning pass (`fd3_gmem.c:645`, `:893`).
**The C3 stream has never written it**, so every draw this project has submitted ran on the hardware's reset value
of `RENDER_MODE`. If that value is `RB_TILING_PASS`, GRAS hands fragments to a binning path that was never set up:
no bin data exists, no resolve ever runs, and the render target is never written — while the draw retires, the
pipe executes every vertex, and every fence lands. That is a complete explanation of b319–b360 at a cost of three
dwords.

`RASTER_MODE` is *not* the suspect: fd3's value is 0 in both its render and its binning path, so 0 is right and
the reset value is right. `RENDER_MODE` is the only field in the register that can move a fragment.

| run | adds |
|---|---|
| 0 | `GRAS_SC_CONTROL = 0` — one register, three dwords |
| 1 | the rest of `fd3_emit_restore`'s set this stream has never written: `GRAS_CL_GB_CLIP_ADJ`, `GRAS_SU_MODE_CONTROL`, `GRAS_SU_POLY_OFFSET_SCALE/OFFSET`, `PC_VERTEX_REUSE_BLOCK_CNTL` (`0x0b`), `PC_RESTART_INDEX` (`~0`), `PC_VSTREAM_CONTROL`, `RB_BLEND_RED..ALPHA`, `HLSQ_CONST_VS/FS_PRESV_RANGE`, `VPC_VARY_CYLWRAP_0/1` |

Both runs keep the clear-pass geometry from b360, which is now the most permissive configuration this driver has:
if a fragment can be produced at all, it is produced there. Run 1 is a *bound*, not an attribution — none of its
nine registers is individually likely (`GRAS_SU_MODE_CONTROL`'s cull bits do not apply to a point,
`RB_BLEND_RED` is only read when blending is on, the rest are 0), and it only matters if run 0 is silent.

| outcome | reading |
|---|---|
| run 0 red | `GRAS_SC_CONTROL.RENDER_MODE` was it, and every `changed 0` since b319 is explained. Next boot is cleanup: fold the geometry back to the b325 viewport and re-verify. |
| run 1 red | one of the nine. Small enough to split in one more boot. |
| both silent | the fragment dies before GRAS — PA/SU primitive setup, the one block this file has never re-read. |


#### b361 result: both runs silent on boot 1 — and boot 2 never produced a line

Boot 1, complete and self-consistent:

```
OP2 GPU8916 C3Y: b361: clear-pass geometry in both runs (1:1 vp, clip_cntl=0x003b0000, 4092 px). run 0 adds GRAS_SC_CONTROL=0 (RENDER_MODE RB_RENDERING_PASS), run 1 adds the rest of fd3_emit_restore's unwritten set. tgtPhys=0x91b78000 me_init=1
OP2 GPU8916 C3Y: b361 run 0 (GRAS_SC_CONTROL=0): fences 4/4 rptr 98->216 w=118 me=0x00000000
OP2 GPU8916 C3Y: b361 run 0: t(F0)=52 t(F1)=559 t(F2)=738 t(F3)=981 ticks (f2-f1=179 f3-f2=243) idle=1
OP2 GPU8916 C3Y: b361 run 0 target: changed 0 red -10=0x00000000
OP2 GPU8916 C3Y: b361 run 1 (GRAS_SC_CONTROL + the rest): fences 4/4 rptr 216->358 w=142 me=0x00000000
OP2 GPU8916 C3Y: b361 run 1: t(F0)=60 t(F1)=686 t(F2)=865 t(F3)=1014 ticks (f2-f1=179 f3-f2=149) idle=1
OP2 GPU8916 C3Y: b361 run 1 target: changed 0 red -10=0x00000000
OP2 GPU8916 C3Y: page draw into 0x91b25400 (status page): idle=1 at=358 rptr 358->476 fences 4/4 changed 0 first 4294967295=0x00000000 red -1, predicted dw 0
```

Everything that makes a run trustworthy is present: `fences 4/4` twice, `me=0x00000000`, `rptr` advancing by
exactly `w` each time (`98→216` = 118, `216→358` = 142), `idle=1`, and the page draw retiring after both. Both
runs then report `changed 0` on their own window. So `GRAS_SC_CONTROL.RENDER_MODE` is **not** the cause, and the
nine-register group in run 1 is **not** the cause.

Boot 2, captured after the device recovered on its own:

```
OP2 GPU8916 C3Y: b361 run 0 (GRAS_SC_CONTROL=0): fences 4/4 rptr 98->216 w=118 me=0x00000000
OP2 GPU8916 C3Y: b361 run 0: t(F0)=57 t(F1)=566 t(F2)=746 t(F3)=989 ticks (f2-f1=180 f3-f2=243) idle=1
OP2 GPU8916 C3Y: b361 run 0 target: changed 0 red -10=0x00000000
OP2 GPU8916 C3Y: b361 run 1 (GRAS_SC_CONTROL + the rest): fences 4/4 rptr 216->358 w=142 me=0x00000000
OP2 GPU8916 C3Y: b361 run 1: t(F0)=55 t(F1)=701 t(F2)=878 t(F3)=1022 ticks (f2-f1=177 f3-f2=144) idle=1
OP2 GPU8916 C3Y: b361 run 1 target: changed 0 red -10=0x00000000
OP2 GPU8916 C3Y: page draw into 0x91b28400 (status page): idle=1 at=358 rptr 358->476 fences 4/4 changed 0 first 4294967295=0x00000000 red -1, predicted dw 0
```

`f2-f1` 180/177 and `f3-f2` 243/144 against boot 1's 179/179 and 243/149 — the same to a few ticks, with
`rptr` advancing by exactly `w` and `me=0` in both. **b361 is a confirmed negative on two agreeing boots.**

The first attempt at boot 2 is worth keeping as a recorded failure mode, because it is the second time this
image has done it and the log is short enough to recognise. `/tmp/b361-ring.log` is 280 bytes:

```
##### SESSION 1 /dev/cu.usbmodemV001M1 @ 13:35:07 #####
[USB] core-only console initialized
[USB] bus reset
[USB] bus reset
##### SESSION 2 /dev/cu.usbmodemV001M1 @ 13:35:08 #####
[USB] bus reset  (×6)
```

The flash succeeded and `fastboot reboot` was issued, but the kernel never reached the ring replay — no `b361`
line at all. The device then dropped off both `fastboot devices` and `/dev/cu.usbmodem*` entirely (bounded probe:
nothing in 60 s, then nothing in 400 s). This is the same failure mode as b358's fourth boot, now with a clean
recording of what it looks like: **`[USB] core-only console initialized` followed by bus resets and no further
console output is an early-boot stall, not a silent negative.** It is not a measurement and must not be counted
as one.

So the **"both silent"** branch of the pre-registration is the one that fired: *the fragment dies before GRAS.*
`RENDER_MODE` was the last field in `GRAS_SC_CONTROL` that could route a fragment away, and the nine-register
group is a bound that is now closed.

#### What that does and does not mean, stated as an inference rather than a hope

The reading is stronger than "another register was not it", because the timing numbers already say where the
work stops. b357 measured `1/1,024/65,536` vertices at `229/2,204/131,229` ticks — **~2.0 ticks per vertex**.
At 52.1 ns/tick that is 104 ns per vertex. Now count what those vertices were: each one is a point whose
`GRAS_SU_POINT_SIZE` is 4092 px, so each covers all 4,096 pixels of the 64×64 target. 65,536 of them is
268 million fragments. At any plausible a306 fill rate (4 px/clock, ~200 MHz) that is 6.7 M ticks — **51×
the entire measured cost of the submission.** The rasterizer is not producing fragments and then losing them
at the RB; it is producing none at all.

So the pipe runs the vertex shader once per vertex and nothing downstream of it ever fires. That is exactly
the "PA/SU primitive setup" branch, and it also explains why the *fragment*-side registers (RB depth, stencil,
Z clamp, MSAA, ROP code, BUF_BASE, RENDER_MODE) all measured neutral: none of them is ever consulted.

A mechanical check backs the same conclusion from the other side. Every register `REG_A3XX_*` written anywhere
in `a3xx/*.c` was mapped to an offset through `a3xx-22.xml` and diffed against every offset `op2_c3_type0`
writes in the driver (93 expanded writes). The only registers fd3 writes and this driver never does are
`RB_COPY_CONTROL` / `RB_DEPTH_INFO` / `RB_STENCIL_INFO` / `RB_LRZ_VSC_CONTROL` (all `update_vsc_pipe`, the
binning pass), `RB_SAMPLE_COUNT_CONTROL`/`_ADDR` (`fd3_query.c`, occlusion queries only) and the four TPL1
texture offsets plus `SP_FS_FLAT_SHAD_MODE_REG_0` (textures and flat shading). **Not one of them applies to a
sysmem point draw with no depth, no stencil, no texture and no varying.** The register *set* is complete; what
is left is a value or a mechanism.

The VFD group was re-read field by field for the same reason, since that is the block nearest the vertex:
`VFD_CONTROL_0 = 0x08480001` is `TOTALATTRTOVS(1) | PACKETSIZE(2) | STRMDECINSTRCNT(1) | STRMFETCHINSTRCNT(1)`,
which is what `fd3_emit_vertex_bufs`'s zero-VBO branch emits (`fd3_emit.c:465-468`); `VFD_CONTROL_1 =
0xfc000001` is `MAXSTORAGE(1) | REGID4VTX(0xfc) | REGID4INST(0xfc)` against fd3's `MAXSTORAGE(1)` + the two
INVALID_REG ids; `VFD_VS_THREADING_THRESHOLD = 0x0000fc0f` is `REGID_THRESHOLD(15) | REGID_VTXCNT(0xfc)`,
fd3's exact value. Those are right.

#### b362: fd3's immediate-mode rectlist — take the vertex shader out of the experiment

Everything so far has used the vertex shader to place the vertex, so "the position the VS produces is never
handed on" and "this pipe cannot produce a fragment at all" predict the *same* `changed 0` and no boot could
separate them. fd3 has a draw that needs **no vertex shader, no constant file, no VFD fetch and no index
buffer**: the clear it uses to write memory (`fd3_gmem.c:283-291`).

```c
OUT_PKT3(ring, CP_DRAW_INDX_2, 5);
OUT_RING(ring, 0x00000000);                        /* viz query info */
OUT_RING(ring, DRAW(DI_PT_RECTLIST, DI_SRC_SEL_IMMEDIATE, INDEX_SIZE_32_BIT,
                    IGNORE_VISIBILITY, 0));
OUT_RING(ring, 2);                                 /* NumIndices */
OUT_RING(ring, 2);
OUT_RING(ring, 1);
```

`CP_DRAW_INDX_2` is opcode **`0x36`**, and `adreno_pm4.xml:769` defines its payload as
`[VIZ_QUERY, vgt_draw_initiator, NUM_INDICES]` *"followed by NUM_INDICES indices"* — so the two trailing dwords
are the vertices themselves, which is why the draw carries its geometry in the ring. The initiator, from
`adreno_pm4.xml:718`: `PRIM_TYPE` 8 = `DI_PT_RECTLIST`, `SOURCE_SELECT` 1 = `DI_SRC_SEL_IMMEDIATE` at 6..7,
`INDEX_SIZE` 1 = `INDEX_SIZE_32_BIT` at 11, `VIS_CULL` 0 = `IGNORE_VISIBILITY`, and bit 14
`PRE_DRAW_INITIATOR_ENABLE` which `DRAW()` sets on every draw it builds (b345 measured that on the point:
`9|2<<6|1<<14 = 0x4089`). So the constant is `8|1<<6|1<<11|1<<14` = **`0x4848`**.

One thing the rectlist genuinely needs that a point does not: **`VFD_INDEX_MAX` must admit its indices.** fd3
writes `VFD_INDEX_MIN 0 / VFD_INDEX_MAX 2` for exactly this draw (`fd3_gmem.c:238-241`), and the two indices it
sends are `2` and `1`. A one-vertex auto-indexed point uses index 0, which is why 0 has been right so far.

Both runs carry **identical state** — the full b361 set including `GRAS_SC_CONTROL` and the nine — and differ
only in the rectangle. The draw is selected by a new `numIdx` sentinel (`A306_D4_RECT_FD3` / `_FULL`) rather
than by `step`, because the page draw picks its own `step` from `gOP2C3Y.firstPixel` and overloading it would
silently turn the page draw into a rectlist.

| run | rectangle | index bound | window scissor | predicts |
|---|---|---|---|---|
| 0 | fd3's exact clear: indices `(2,1)` | 2 | TL(0,1) BR(0,1) | dword **64** (row 1, col 0, pitch 64 dwords) |
| 1 | scaled to the target: indices `(64,64)` | 64 | full | dwords 0..4095 |

Run 0 first because it is a verbatim copy of the reference, so it is the one that cannot fail for a reason of
my own invention; run 1 is there so a silent run 0 cannot be blamed on my reading of the immediate rectangle's
units.

| outcome | reading |
|---|---|
| run 0 red | the fragment path from GRAS to memory is sound and the fault is the **VS/VPC position handoff** — a far smaller question than the one this file has been asking since b319. |
| run 1 red only | the same conclusion, reached without depending on the units of the immediate rectangle. |
| **both silent** | nothing this driver can submit produces a fragment, and the target/state is wrong in a way no register comparison found. The next instrument is then the RB's own copy engine (`RB_COPY_CONTROL`, `0x20ec`), which writes memory with no GRAS involvement at all. |

Two boots must agree before any of those is written down.

#### b362 result: the vertex shader is not needed to reproduce the failure — two agreeing boots

```
OP2 GPU8916 C3Y: b362 run 0 (fd3 clear rect (2,1)): fences 4/4 rptr 98->242 w=144 me=0x00000000
OP2 GPU8916 C3Y: b362 run 0: t(F0)=54 t(F1)=680 t(F2)=867 t(F3)=1119 ticks (f2-f1=187 f3-f2=252) idle=1
OP2 GPU8916 C3Y: b362 run 0 target: changed 0 red -10=0x00000000 predicted dw 64
OP2 GPU8916 C3Y: b362 run 1 (full-target rect (64,64)): fences 4/4 rptr 242->386 w=144 me=0x00000000
OP2 GPU8916 C3Y: b362 run 1: t(F0)=59 t(F1)=681 t(F2)=864 t(F3)=1015 ticks (f2-f1=183 f3-f2=151) idle=1
OP2 GPU8916 C3Y: b362 run 1 target: changed 0 red -10=0x00000000 predicted dw 0
```
Boot 2, `f2-f1`/`f3-f2` = `194/249` and `184/154`, `changed 0` both runs, `4/4`, `me=0`. **Confirmed negative.**

The rectlist carries its geometry in the ring and needs no vertex shader, no constant file, no VFD fetch and no
index buffer — so the failure is reproducible **with the entire vertex pipeline removed**. That closes the
VS/VPC hypothesis space outright: the fragment dies at primitive setup or after it.

Two things were then eliminated without a boot, both mechanically:

- **The register set is complete.** With parameterised macros (`REG_A3XX_MRT(0)`, `VFD_FETCH(0)`, …) and
  multi-register packet counts (`OUT_PKT0(ring, REG_A3XX_GRAS_CL_VPORT_XOFFSET, 6)`) resolved, fd3 writes 108
  registers in `0x2000..0x2400` and this driver writes 93. The only fd3-only ones are `RB_COPY_*`,
  `RB_DEPTH_INFO/PITCH`, `RB_STENCIL_INFO/PITCH`, `RB_LRZ_VSC_CONTROL` (binning and copy),
  `RB_SAMPLE_COUNT_*` (occlusion queries), `SP_FS_FLAT_SHAD_MODE_*` and the four TPL1 texture offsets. The
  only driver-only ones are second halves of `RB_MRT(0)`, `VFD_FETCH(0)`, `VFD_DECODE(0)` and `SP_FS_MRT(0)`
  — i.e. registers fd3 writes too. **There is no register this driver writes that fd3 does not**, which matters
  because a register fd3 never writes is at its reset value for fd3 as well and therefore cannot be the fault.
- **The values checked out too**: `adreno_reg_xy` is X in 0..14 / Y in 16..30, so `0x003f003f` really is
  (63,63) and fd3's `(0,1)` really is `0x00010000`; `RB_MRT[0].BUF_INFO.COLOR_FORMAT` 8 =
  `RB_R8G8B8A8_UNORM` and `ROP_CODE` 12 = `ROP_COPY`; `emit_mrt` confirms the sysmem `BUF_BASE` is written
  **raw** (`OUT_RELOC`, `fd3_gmem.c:118`), as b340/b359 left it.

#### The GDSCR item, closed

`GDSCR=0x00222001 (pwr_on=0 sw_collapse=1)` is the **pre-power** read — the domain had not been requested yet.
The boot's own summary line settles it:

```
OP2 GPU8916 alive: powered=1 gdscr=0xa0222000 clk=0/1 hwv=0x00060000 rel=0x79f00000 cfg=0x000e1181 status=0x80004001 idle=1 ahb_err=0x0000009c
```

`0xa0222000`: bit 31 `PWR_ON` set, bit 0 `SW_COLLAPSE` clear, `powered=1`. The oxili domain is up. That item
is no longer open and power is not the fault.

#### b363: is the target buffer reachable by the GPU at all?

Every fence this project has ever used writes into the **status page**. Not one has ever written into the
render target. So "the GPU can write memory" is proved for exactly one 4 KiB buffer, and `changed 0` on the
target has always been read as "the rasteriser produced nothing" — which *assumes* the target's physical
address is reachable and that the scan reads what the GPU wrote. Neither has ever been measured, and after
b362 that assumption carries the entire conclusion.

| run | does |
|---|---|
| 0 | three `CP_MEM_WRITE`s **inside the target** — dwords 0, 64 and 4095, values `0xdeadbe01/02/03` — then four fences on the status page as the completion signal |
| 1 | fd3's rectlist into the same target, same boot, to confirm this boot reproduces b362 |

`CP_MEM_WRITE` is the one mechanism already proved on every boot, so this asks the question in the only
vocabulary known to work. Distinct values at three offsets mean a write that lands in the wrong place shows up
as a value in the wrong place, not as a hit.

| outcome | reading |
|---|---|
| **run 0 misses** | **the target is not reachable.** Every `changed 0` since b319 is downstream of the *buffer*, not the pipe, and the next move is to re-allocate the target — not to touch another register. |
| run 0 hits | the buffer and the scan are honest, and the RB specifically writes nothing. The fault is inside the RB's write path; the next instrument is `RB_COPY` (`0x20ec`). |

Two boots must agree.

#### b363 result: invalid — the probe wedged the CP, and it is a failure this file already documented

```
OP2 GPU8916 C3Y: b363 run 0 (CP_MEM_WRITE into the target): fences 0/4 rptr 98->119 w=21 me=0x20000000
OP2 GPU8916 C3Y: b363 run 0 target: changed 0 ... dw0=0xa5a5a5a5 dw64=0xa5a5a5a5 dw16383=0xa5a5a5a5
OP2 GPU8916 C3Y: b363 run 1 (fd3 rectlist into the target): fences 0/4 rptr 119->144 w=144 me=0x20000000
OP2 GPU8916 C3Y: b363 run 1 target: changed 0 ...
OP2 GPU8916 C3Y: page draw ... idle=0 at=263 rptr 144->144 fences 0/4
```

`rptr 98→119` is exactly `w=21`, so the CP consumed the whole stream and then wedged: `me=0x20000000`
(BUSY), `fences 0/4` — **not even the status-page fences landed**, and the page draw behind it could not be
submitted (`rptr 144->144`, `idle=0`). Both boots identical.

That is not a result about the target. It is `b347/b348`'s recorded failure reproduced: *a long run of nothing
but `CP_MEM_WRITE` wedges the ME after about eleven packets.* b363's run 0 was **seven consecutive
`CP_MEM_WRITE` packets** — three into the target, four fences — built by ignoring this file's own rule
("keep probes short and mixed", §*Never make a probe louder*). Run 1 and the page draw are downstream of a dead
CP, so this boot measured nothing at all and must not be read as "the target is unreachable". The tell is
unmistakable and worth remembering: **`fences 0/4` with `rptr` advanced by exactly `w`** means the CP walked
the stream and then stopped, and every line after it in that boot is worthless.

#### b364: the same question, asked in the one shape that is known to run

The probe becomes **one** `CP_MEM_WRITE`, emitted by `op2_c3_sysmem_stream` itself between F1 and the flush —
inside the same 144-dword mixed submission that b362 ran `4/4` twice on two boots. It costs three dwords and
cannot become a burst. The target dword is a parameter (`gOP2C3TargetProbeDw`), `~0` meaning "no probe", so no
existing call site changes.

| run | probe | also draws |
|---|---|---|
| 0 | dword 0 of the target | fd3's rectlist |
| 1 | dword 16383, the last dword of the 64 KiB window | fd3's rectlist |

Both runs are therefore a complete b362 run plus one dword, so if the probe lands and the draw still does not,
both facts come from the *same* submission. Two offsets rather than one, so a write that lands at the wrong
*end* of the buffer is distinguishable from one that lands nowhere.

| outcome | reading |
|---|---|
| probe misses on both runs | **the target is not reachable.** Every `changed 0` since b319 is downstream of the buffer, not the pipe; re-allocate the target rather than touch another register. |
| probe lands, draw still silent | the buffer and the scan are honest and the RB specifically writes nothing. The fault is in the RB's write path; next instrument is `RB_COPY` (`0x20ec`). |

Two boots must agree.

#### b364 result: the target IS reachable — and that is the first time anything has ever written it

```
OP2 GPU8916 C3Y: b364 run 0 (probe dw 0): fences 4/4 rptr 98->245 w=147 me=0x00000000
OP2 GPU8916 C3Y: b364 run 0 target: changed 1 first 0=0xdeadbe01 | probe[0]=0xdeadbe01 (want 0xdeadbe01)
OP2 GPU8916 C3Y: b364 run 1 (probe dw 16383): fences 4/4 rptr 245->392 w=147 me=0x00000000
OP2 GPU8916 C3Y: b364 run 1 target: changed 1 first 16383=0xdeadbe01 | probe[16383]=0xdeadbe01 (want 0xdeadbe01)
OP2 GPU8916 C3Y: page draw into 0x91b25400 (status page): idle=1 at=392 rptr 392->510 fences 4/4 changed 0 ... red -1, predicted dw 0
```

Boot 2 is identical (`tgtPhys` differs only by allocation: `0x91b78000` vs `0x91b68000`). **Two boots agree.**

`changed 1` — exactly one dword, at exactly the probed offset, holding exactly the value written, at **both ends**
of the 64 KiB window. So, for the first time in this project:

- the target's physical address is reachable by the GPU;
- the pre-fill / dcache-flush / scan loop is honest, in both directions;
- `changed 0` really does mean "nothing was written", not "we were looking somewhere else".

And the same submissions still draw fd3's rectlist with `changed 0` beyond the probe — so "the probe landed" and
"the draw wrote nothing" are facts about the **same submission**, `rptr` advancing by exactly `w=147` in both.

This retires the entire "the buffer or the scan is lying" family, which had been silently carrying every
conclusion since b319. The RB specifically writes nothing; the CP writes the same buffer perfectly.

#### Correction: fd3's "clear pass" writes GMEM, not system memory

`fd3_emit_tile_mem2gmem` — the function b362 copied — is named for the **memory→GMEM** direction, and the draw
inside it runs under `RB_COPY_CONTROL` with a *source* in system memory. So that clear targets GMEM. With
`RB_MODE_CONTROL.GMEM_BYPASS` set, its destination is ambiguous, which is a better explanation of b362's silence
than "the rectlist mechanism does not work". **b362's conclusion is unaffected** — the point draw with a vertex
shader was equally silent, so "the VS is not required to reproduce the failure" stands — but the rectlist run
should not be read as "we replicated fd3's sysmem clear and it failed". The sysmem clear is `emit_gmem2mem_surf`
(`MODE(RB_COPY_RESOLVE)`), and note it too **ends with a draw** (`fd_draw(... DI_PT_RECTLIST ...)`), so `RB_COPY`
is triggered by a primitive and cannot isolate the RB from GRAS either.

#### b365: do our writes to the 3D registers stick at all?

Everything above assumes the GRAS/RB block is *taking* the configuration. That has never been checked: this
project has read back `CP_SCRATCH_REG*`, `CP_RB_RPTR`, `CP_ME_CNTL`, `RBBM_STATUS`, `GDSCR` and the VBIF trio,
but not one GRAS or RB register. If a block is not accepting writes, every register comparison in this file is
comparing *our intent* with *fd3's intent* and neither with what the hardware holds.

The probe follows this file's own rule for register probes — width-agnostic, three small values, more than one
read back required, and a control — **and one more constraint that decides its shape: a CPU write to the pipe
window (dword offset ≥ `0x2000`) resets the SoC.** Every one of these registers is in that window, so the writes
must be emitted as CP type-0 packets from the ring, exactly as the stream already writes them. Only the readback
is a CPU read, and that is the one part of this probe with no precedent — `RBBM_STATUS`, `CP_RB_RPTR`,
`CP_ME_CNTL`, `GDSCR` and the VBIF trio are all outside `0x2000..0x2400`.

| register | probe A | probe B | why |
|---|---|---|---|
| `RB_MRT[0].BUF_BASE` 0x20c6 | `0x12340000` | `0x00001234` | the field under suspicion; two values with disjoint bits |
| `GRAS_SC_CONTROL` 0x2072 | `0x00000005` | `0x0000000a` | a block that must be live for anything to rasterise |
| `RB_MODE_CONTROL` 0x20c0 | `0x00008080` | `0x00000000` | `GMEM_BYPASS`; if this does not stick, sysmem was never selected |
| `PC_PRIM_VTX_CNTL` 0x21ec | `0x00000240` | `0x00000000` | primitive control |
| `CP_SCRATCH_REG0` control | `0xa5a50001` | `0xa5a50002` | the one register already proved to hold a value |

Each write is a one-register type-0 packet; each readback follows a `CP_WAIT_FOR_IDLE` and a fence, so the
value read is the value the CP committed and not one still in flight. The original contents are restored after
each pair. `RB_MODE_CONTROL` is restored to `0x8080` and `PC_PRIM_VTX_CNTL` to `0x240` whatever happens, so a
probe cannot leave the stream's state changed for the next boot.

| outcome | reading |
|---|---|
| every 3D register reads back both values | the block is live and taking configuration; the fault is that no primitive is produced, and the search moves to what feeds GRAS. |
| the control sticks and a 3D register does not | **that block is not accepting writes**, every register comparison in this file is void, and the finding is the answer. |
| nothing sticks, control included | the probe itself is wrong (address, or a write that needs a WFI first) — not a hardware result. |

Two boots must agree.

#### b365 result: the readback is real, the block takes writes — and two of my probe values were worthless

Both boots identical:

```
b365 pass 0 (probe A): fences 4/4 rptr 98  w=24 me=0x00000000
b365 A CP_SCRATCH_REG0  (0x0578) = 0x00000000 wrote 0xa5a50001 NO
b365 A RB_MODE_CONTROL  (0x20c0) = 0x00008080 wrote 0x00008080 OK
b365 A GRAS_SC_CONTROL  (0x2072) = 0x00000000 wrote 0x00000005 NO
b365 A PC_PRIM_VTX_CNTL (0x21ec) = 0x00000240 wrote 0x00000240 OK
b365 A RB_MRT0.BUF_BASE (0x20c6) = 0x12340000 wrote 0x12340000 OK
b365 pass 1 (probe B): fences 4/4 rptr 122 w=24 me=0x00000000
b365 B CP_SCRATCH_REG0  (0x0578) = 0x00000000 wrote 0xa5a50002 NO
b365 B RB_MODE_CONTROL  (0x20c0) = 0x00000000 wrote 0x00000000 OK
b365 B GRAS_SC_CONTROL  (0x2072) = 0x00000000 wrote 0x0000000a NO
b365 B PC_PRIM_VTX_CNTL (0x21ec) = 0x00000000 wrote 0x00000000 OK
b365 B RB_MRT0.BUF_BASE (0x20c6) = 0x00001230 wrote 0x00001234 NO
b365 pass 2 (restore): fences 4/4 rptr 146 w=24 me=0x00000000
```

**First: the readback path is real, and the proof is the one "NO".** `0x00001234` reads back as
`0x00001230` — the low nibble dropped. That is `RB_MRT[0].BUF_BASE.COLOR_BUF_BASE` being `low=4` as the XML
says, and it is a *genuine field mask*: a stub, a stuck register or a broken read cannot turn 0x1234 into
0x1230. So a CPU read of a pipe-window register is safe (no reset), it returns what the hardware holds, and
**every register comparison in this file stands**.

**Second: the block is accepting writes.** `RB_MODE_CONTROL` reads back `0x8080` and `0x0000`,
`PC_PRIM_VTX_CNTL` reads back `0x240` and `0x0000`, `RB_MRT0.BUF_BASE` reads back `0x12340000` exactly — each
value in its own pass, so a stuck register could not pass both. The GRAS/RB block is live and configured. The
"nothing is being accepted" branch of the pre-registration did **not** fire.

**Third, and this is a defect of mine, not a finding: `GRAS_SC_CONTROL`'s probe values were worthless.**
`GRAS_SC_CONTROL`'s defined fields begin at **bit 4** — `RENDER_MODE` 4..7, `MSAA_SAMPLES` 8..11,
`RASTER_MODE` 12..15. The values I chose, `5` (`0b0101`) and `0xa` (`0b1010`), set only bits 0..3, so **every
defined field is zero in both**. Reading back `0x00000000` is therefore *correct*, and says nothing about
whether the register takes writes. The probe has to put bits in 4..15 to test anything.

**Fourth: the control failed and that is not yet explained.** `CP_SCRATCH_REG0` reads `0` after both writes,
even though the driver already relies on a type-0 write to that register inside an indirect buffer. The 3D
results above do not depend on it — the nibble mask is stronger evidence of a real read than the control is of
a fake one — but an unexplained control is a loose end and gets closed in b366.

**Fifth, a new hardware fact worth keeping:** `RB_MRT[0].BUF_BASE` masks bits 0..3. That is consistent with
`low=4 high=31 shr=5`, but it does **not** settle raw versus packed, because a 32-byte-aligned address already
has bits 0..4 clear — both encodings survive the mask untouched and differ only above it. b359's packed/raw
pair is still the only test of that, and it is still unreadable until a fragment exists.

#### b366: give `GRAS_SC_CONTROL` a probe that can actually fail

b361's run 0 wrote `GRAS_SC_CONTROL = 0`. That is a valid test *only if the write lands*, and b365 could not
confirm the write lands because both of its values were zero in every defined field. So the register that was
supposed to be the last word on "where do fragments go" is still untested.

| register | probe A | probe B | what it tests |
|---|---|---|---|
| `GRAS_SC_CONTROL` 0x2072 | `0x00000010` (`RENDER_MODE` = 1 = `RB_TILING_PASS`) | `0x00000100` (`RASTER_MODE` = 1) | does the register accept writes at all, and does `RENDER_MODE` hold a non-zero value |
| `CP_SCRATCH_REG0` 0x0578 | `0xa5a50001` | `0xa5a50002` | close the control, written from an **indirect buffer** this time, the way the driver already proves it works |
| `RB_MODE_CONTROL` 0x20c0 | `0x00008080` | `0x00008081` | positive control: two values differing in one bit, so a masked read cannot pass both |

| outcome | reading |
|---|---|
| `GRAS_SC_CONTROL` reads back `0x10` and `0x100` | the register takes writes, b361's write landed, and `RENDER_MODE` is genuinely not the fault. The search moves to what feeds GRAS. |
| `GRAS_SC_CONTROL` reads back `0` for both | the register does not accept writes, **b361 was a no-op**, and `RENDER_MODE` returns to the suspect list with the write itself as the thing to fix. |

Two boots must agree.

The b351 recon dump is switched off in the same commit (`A306_RUN_RECON 0`). Its first range begins at `0x0c00`
and the read at **`0x0c07` resets the SoC** — so it can never reach the `0x2000` range it was written for, and a
boot that dies in `hwInit` cannot report whether the ME retires `CP_ME_INIT`. The range resumes above `0x0c07`,
or at `0x2000` alone, in a boot of its own.

#### b366 result: the block takes writes — b361's write landed, and one of my probe pairs was still ill-formed

Two boots, byte-identical output. Passes 0 and 1 each landed `4/4` with `me=0x00000000`, `rptr 98→122→146`,
`w=24` — so the CP walked every dword of each stream and the readbacks were taken behind a committed fence.

```
b366 A CP_SCRATCH_REG0   (0x0578) = 0x00000000 wrote 0xa5a50001 NO
b366 A RB_MODE_CONTROL   (0x20c0) = 0x00008080 wrote 0x00008080 OK
b366 A GRAS_SC_CONTROL   (0x2072) = 0x00000010 wrote 0x00000010 OK
b366 A PC_PRIM_VTX_CNTL  (0x21ec) = 0x00000240 wrote 0x00000240 OK
b366 A RB_MRT0.BUF_BASE  (0x20c6) = 0x12340000 wrote 0x12340000 OK
b366 B CP_SCRATCH_REG0   (0x0578) = 0x00000000 wrote 0xa5a50002 NO
b366 B RB_MODE_CONTROL   (0x20c0) = 0x00008080 wrote 0x00008081 NO
b366 B GRAS_SC_CONTROL   (0x2072) = 0x00000100 wrote 0x00000100 OK
b366 B PC_PRIM_VTX_CNTL  (0x21ec) = 0x00000000 wrote 0x00000000 OK
b366 B RB_MRT0.BUF_BASE  (0x20c6) = 0x00001230 wrote 0x00001234 NO
```

**The pre-registered branch that fired:** `GRAS_SC_CONTROL` reads back `0x10` and `0x100` — two values in two
different defined fields, each returned exactly. The register takes writes, **b361's write of `0` landed, and
`RENDER_MODE` is genuinely not the fault.** That branch also predicted where the search goes next, and it is
right: the question is no longer "is the RB configured correctly" but "what feeds GRAS".

**This is the first time this project has ever read back a 3D register.** Every register comparison in this
file up to now compared our *intent* with fd3's *intent* — two source files, no silicon. For the block that
matters, that gap is now closed, and the closed loop is the reason the b366 conclusion is quotable:

| evidence | why a stale or stuck read cannot fake it |
|---|---|
| `GRAS_SC_CONTROL` `0x10` **and** `0x100` | two values in disjoint fields, both exact. A read that echoed one value, or a masked read, cannot return both. |
| `PC_PRIM_VTX_CNTL` `0x240` **and** `0x0000` | same shape: `0x240` is bits 6 and 9, inside `POLYMODE_FRONT_PTYPE`/`POLYMODE_BACK_PTYPE` (5..7, 8..10) |
| `RB_MRT0.BUF_BASE` `0x12340000` exact, then `0x00001234` → **`0x00001230`** | the `low=4` mask. A register cannot drop exactly the low nibble of a value it never received. This is the strongest single line in the block. |
| `RB_MODE_CONTROL` `0x8080` and `0x0000` (b365) | `GMEM_BYPASS` bit 7 set and clear, both exact |

**Anomaly 1, and it is my error again: `RB_MODE_CONTROL` bit 0 does not exist.** `a3xx.xml` gives that register
`GMEM_BYPASS` at 7, `RENDER_MODE` 8..10, `MRT` 12..13, `MARB_CACHE_SPLIT_MODE` 15, `PACKER_TIMER_ENABLE` 16 —
**nothing below bit 7**. So `0x8081` sets an undefined bit and reads back `0x8080`, which is the hardware being
correct and my "positive control" being worthless. It is the same mistake as b365's `GRAS_SC_CONTROL` values:
a probe value that lands outside every defined field tests nothing. b366 needed no new positive control —
b365's `0x8080`/`0x0000` pair already was one, and it passed.

**Anomaly 2, and it is not closed: `CP_SCRATCH_REG0` reads `0` after both writes, from a ring.** This is the
one probe in the batch that was supposed to be the control, and it is the only one that failed. It is not the
register and it is not the readback:

- `C4` writes it **from the CPU** with `0xa5a5c3c3` and reads that back — `control CP_SCRATCH_REG0 read back a
  full 32-bit value`.
- `C2` writes it **from the ring**, at dword 0 of a freshly armed ring, with `0xc0ffee01` — `scratch=0xc0ffee01`.
- `C3` writes it **from an indirect buffer** with `0xc3ffee03` — `scratch=0xc3ffee03`.

So the address, the packet encoding and the CPU read are all proven. What is new in b366 is *position*: the write
sits at **dword 98 of a ring that is already running**, after a `CP_ME_CNTL.HALT`, and it is the **first packet
of the submission**. Every packet after it in the same stream executed. This file already has the precedent, in
its own words (`op2_gpu_ring_append`, the b313 note): *"the first packet the CP executes after a rewind must be
a type-0 register write, and that was bought with a 16-dword dead line, because a rewind made the fetcher
prefetch a line that was then consumed without executing."* b366 is the first experiment that ever asked whether
that first packet actually runs — and the answer is that it does not. Nothing was harmed because every stream
here is built **primer-first** and the primer writes `0` to a register nobody reads.

That is a hypothesis with a clean test, and it also matters on its own: **if the first packet of a mid-ring
submission is silently dropped, then a stream whose first packet carries meaning loses it.** b367 asks it
directly with two scratch writes back to back — the readback names which one ran.

**What b366 changes for everything after it.** Three consequences, in order of importance:

1. The 3D block accepts configuration writes and the CPU can see what it holds. **Every register conclusion from
   here on can be checked against silicon instead of against fd3's source**, and any future "we set X" is a
   claim that now costs one probe.
2. `RENDER_MODE` is off the suspect list for good, and with it the whole "which pass are we in" family.
3. The remaining question is upstream of the RB. b346's witness said `pipe_busy_or=0x00000` over 120,000 samples
   — but that OR is over **bits 15..18 only** (`VBIF`, `TSE`, `RAS`, `RB`), i.e. the *back* of the pipe. The
   instrument was blind exactly where the fault is. `RBBM_STATUS` also carries `PC_DCALL_BUSY`(19),
   `PC_VSD_BUSY`(20), `VFD_BUSY`(21), `VPC_BUSY`(22), `SP_BUSY`(24), `HLSQ_BUSY`(29) and `GPU_BUSY`(31), and
   none of them has ever been sampled.

#### b367: the full-width witness, and the packet that ran

b366 left two things open. The control failed (`CP_SCRATCH_REG0` read `0` from the ring), and the
witness that says "the pipe never ran" is an OR over `RBBM_STATUS` bits **15..18** only — `VBIF`, `TSE`,
`RAS`, `RB`, the *back* of the pipe. A primitive that is never assembled never reaches them, so that OR
cannot separate "the RB is misconfigured" from "the primitive died at PC or VFD". `a3xx.xml` (`RBBM_STATUS`,
offset `0x0030`) also carries `PC_DCALL_BUSY`(19), `PC_VSD_BUSY`(20), `VFD_BUSY`(21), `VPC_BUSY`(22),
`UCHE_BUSY`(23), `SP_BUSY`(24), `TPL1_BUSY`(25), `MARB_BUSY`(26), `VSC_BUSY`(27), `ARB_BUSY`(28),
`HLSQ_BUSY`(29), `GPU_BUSY_NOHC`(30) and `GPU_BUSY`(31). Not one had ever been sampled.

| question | shape | what answers it |
|---|---|---|
| did the primitive get built? | OR the whole register across every sample inside a draw | `GPU_BUSY`(31) is the instrument's own control: a draw is by definition busy |
| which packet ran? | write `SCRATCH_REG1` then `SCRATCH_REG0`, read both; two passes with the positions exchanged | one write per register, so each readback names exactly one packet |

#### b367 result: the first-packet story is false, and the probe cost the boot

Four driver inits, all byte-identical:

```
b367: pre: REG0=0x00000000 REG1=0x00000000
b367 pass 0: fences 4/4 rptr 98  w=18 me=0x00000000
b367 pass 0: pkt0 -> REG0x0579 = 0xdead0001   pkt1 -> REG0x0578 = 0xa5a50002
b367 pass 0: read REG0 = 0xa5a50002  REG1 = 0xdead0001  -> pkt0 ran and pkt1 ran
b367 pass 1: fences 4/4 rptr 116 w=18 me=0x00000000
b367 pass 1: pkt0 -> REG0x0578 = 0xbeef0001   pkt1 -> REG0x0579 = 0xcafe0002
b367 pass 1: read REG0 = 0xa5a50002  REG1 = 0xcafe0002  -> PKT0 DID NOT RUN, pkt1 did
```

**Pass 0 executed its first packet. Pass 1 did not.** The hypothesis b366 suggested — that the first packet
of a mid-ring submission is consumed without executing, the b313 note — predicts the same behaviour in both
passes and is therefore **false as stated**. The two passes differ in the register written first and in the
ring offset (`98` versus `116`), and nothing here separates those. So the probe is not a control, it explains
nothing about b366, and it is switched off.

**It also broke the boot, and that is the more important result.** The page draw — unchanged code, unchanged
stream, one point — went from `fences 4/4` in b366 to:

```
b367 page draw: idle=1 at=134 rptr 134->176 fences 0/4 changed 0
```

`rptr` advanced by **42 dwords** out of the stream's 118 and then stopped, `me=0x00000000`, `fences 0/4` —
not even `F0`, the primer fence two packets in, landed. That is b285's signature exactly: **the PFP fetches
and the ME executes nothing.** The 42 is therefore not a packet boundary; it is how far the fetcher ran ahead
before stalling. The kernel then reset four times in 30 s (four `before: CP_ME_CNTL=0x50000000` lines), and
the device left USB. Two extra submissions before the draw were enough to do it.

That is the third independent confirmation of the rule this file already carries — **one trustworthy
submission per boot** — and it now has a cost attached: b367 spent a boot and produced one falsified
hypothesis. The lesson is not "probe less", it is that **a probe which adds submissions is competing with
the measurement for the one submission that can be trusted.** Every probe from here belongs *inside* the
draw stream, the way b364's target write did, or it belongs in a boot of its own.

**What the witness read, and why it cannot be used as the answer.** 120,000 samples, the full outer loop
with no early exit — i.e. the fence never landed:

```
b367 witness: 120000 samples, all_or=0x80004001 pipe15_18=0x0 front19_29=0x0 cp=0x4001 gpu_busy31=1
b367 witness blocks: VBIF=0 TSE=0 RAS=0 RB=0 PCdc=0 PCvsd=0 VFD=0 VPC=0 UCHE=0 SP=0 TPL1=0 MARB=0 VSC=0 ARB=0 HLSQ=0
```

`GPU_BUSY`(31) and `CP_NRT_BUSY`(14) both assert, so the instrument is alive and the GPU knows it is busy.
But **this is a hung submission, not a draw**: the ME stopped executing partway through, so silence from
`VFD`/`RAS`/`RB` says nothing about whether a *completed* draw would have used them. This is precisely the
ambiguity b350/b358 identified — "a blocked submission is a state in which the pipe is provably holding
work, so silence here is not 'the pipe is idle'" — and it cuts the other way too: if the ME never dispatched
the draw, the pipe genuinely was idle and silence is correct. b367 cannot tell which.

**One thing it does settle.** The four bits b346 used are not inert: the very first `RBBM_STATUS` read of
every boot is `0xc0008001`, which has `VBIF_BUSY`(15) set. So `pipe_busy_or == 0` during a draw is a
meaningful zero, not a dead field. That was b347's question, and it was answered by accident in a line this
file has printed for sixty boots.

#### b368: the witness on a draw that lasts long enough to see

The witness has never been taken across a draw big enough for its window. The page draw is **one point** —
microseconds — so even a healthy run gives 400 samples of nothing. The ladder's step draws
`A306_D4_MANY_POINTS` = **65,536 points**, which b357 measured as real work, and `op2_c3_sysmem_run` takes
the witness on exactly that fence.

| outcome | reading |
|---|---|
| `VFD`/`VPC`/`PC`/`HLSQ`/`SP` assert, `RB`/`TSE`/`RAS` do not | the front end runs and the primitive dies between VPC and GRAS — the fault is `GRAS_SC`/`GRAS_SU` setup, and the vertex path is exonerated |
| everything asserts, `RB` included | the whole pipe runs, so `changed 0` is the RB's *write* path, not a missing primitive |
| only CP bits (0,1,2,14,31) | the CP accepts the draw and nothing behind it starts — the CP-to-VFD handover, which no experiment has touched |
| `GPU_BUSY`(31) never set | the instrument is blind on this part and every reading is withdrawn |

b367 is off and the ladder is on, so the boot is the canary, the step, and the page draw — the page draw
back at submission three, where b342 put it. Two boots must agree, and the step's own scan is reported in
the same boot so "the pipe ran" and "the target changed" stay separable.


#### b368 result: the pipe runs — every block, at once, and never drains

Four boots, identical. The ladder's step, 65,536 points:

```
step 0/1: idle=1 at=98 rptr 98->216 wptr=216 w=118 fences 3/4 changed 0 red -1
step 0: fault=0x00000000 int0=0x00000000 ahb=0x0000009c rbbm=0xe5ef4003 me=0x00000000
step 0: F2 landed and F3 did not - the CP walked past the draw and died at the barrier,
        so the pipe is holding work that never completes
b367 witness dw48 120000 samples, all_or=0xfdefc003 pipe15_18=0xf front19_29=0x42d cp=0x4003 gpu_busy31=1
b367 witness dw48 blocks: VBIF=1 TSE=1 RAS=1 RB=1 PCdc=1 PCvsd=0 VFD=1 VPC=1 UCHE=1 SP=1 TPL1=0 MARB=1 VSC=1 ARB=1 HLSQ=1
```

**This is the answer to the question that has been open since b346.** Decoded, `0xfdefc003` has every block asserted — `VBIF`, `TSE`, `RAS`, `RB`, `PC_DCALL`, `VFD`, `VPC`, `UCHE`, `SP`, `MARB`, `VSC`, `ARB`, `HLSQ`, `GPU_BUSY`, `GPU_BUSY_NOHC`, plus `CP_ME_BUSY` and `CP_NRT_BUSY` — over the whole window. Only `PC_VSD`(20) and `TPL1`(25) stayed clear, and neither is surprising: the program fetches no texture, and the vertex shader is not dispatched through `PC_VSD`.

So the pre-registered "everything asserts, RB included" branch fired, and it says something the project has never been able to say: **the draw reaches the pipe, the vertex path runs, the rasteriser runs, and the RB runs.** `changed 0` is not "no primitive is produced". It is the RB's write path.

**The second half is new and it reframes the fault.** `F2` landed — the CP accepted `CP_DRAW_INDX` and wrote the fence behind it — and `F3`, behind `CP_EVENT_WRITE(CACHE_FLUSH)`, never did, over a window of 300 ms. `rptr` reached `216`, i.e. the CP fetched all 118 dwords. So the CP is blocked *at the barrier*, waiting for the pipe to drain, and **the pipe never drains**. This is the same wall that b329/b334/b335/b336 hit with `CACHE_FLUSH_TS`: the timestamp instrument did not create that hang, it was the first thing to stand in front of it. That is why every timestamp experiment hung and why removing the timestamps "fixed" it — a one-vertex draw drains, so there was nothing to wait for.

And it explains the page draw in the same boot: `fences 0/4`, `rptr 216->304`. The pipe is still full of the step's work when the page draw is submitted, so the CP stops executing. **The page draw's failure in b367 was not caused by b367's two extra submissions** — b367's ladder was off, so that boot is still unexplained, but this boot's page-draw failure is a consequence of the hang and nothing else.

**And now the control problem, which is mine.** b366's page draw took the witness over **400** samples and retired `4/4`. b367's and b368's took it over **120,000** and the submission hung. Two independent cases, exact correlation, and the causal arrow is ambiguous: the loop runs long *because* the fence did not land, but 120,000 register reads in 300 ms is one AHB read every 2.5 µs, and `ahb_error=0x9c` is already non-zero. **A witness that reads a register 120,000 times while a pipe is trying to make progress is an instrument that can cause the stall it measures** — this file's own rule, written for `CACHE_FLUSH_TS`, and I walked into it with a different instrument.

So b368's *blocks* reading is trustworthy — while the witness ran, those bits were set, and that is a fact about the silicon — but "the pipe never drains" is not yet safe to state, because the drain may have been prevented by the sampling.

#### b369: the same witness, sparse enough that it cannot starve the pipe

One read per millisecond for 300 ms instead of 400 reads back to back. Coverage goes *up* (the whole window, not the first 400 µs) and traffic goes *down* 400×. The loop also records two things the OR cannot show: the iteration when any pipe bit first asserted, and the iteration when the register last changed at all.

| outcome | reading |
|---|---|
| `F3` lands, blocks still all set | the pipe runs and drains, and **b368's hang was the instrument**. "The pipe executes" stands; "never drains" is withdrawn. |
| `F3` missing, blocks all set, `lastChange` early | the pipe genuinely deadlocks with every block engaged, confirmed by a witness that cannot starve it. The fault is a dependency the pipe waits on and never gets. |
| `F3` missing, `lastChange` late / blocks arriving in sequence | the pipe is making progress, just far slower than b357's 131,229 ticks. Then the question is throughput, not deadlock. |
| `F3` missing, blocks all clear | contradicts b368; the sampling is the suspect, not the pipe. |

`lastChange` is the discriminator between *stuck* and *crawling*, and it costs one comparison per sample.

Two boots must agree.

#### b370 / b371: built, never run

Both were packaged and saved (`out/b371-b1.img`, `out/b371-b2.img`) and neither was flashed. b370 was the witness-off control for b369's control problem; b371 was the b366 base with the ladder on at 1,024 points, to test whether the wedge scales with vertex count. They are superseded by b372, which is b371's question plus the guard that makes the answer safe to obtain.

#### b372: the threshold, and the guard that stops a wedge taking the boot

Two changes, and only one of them is an experiment.

**The guard (the fix).** A ladder step that cannot reach `4/4` has left the pipe holding work that will never complete: `F2` landed, so the CP accepted `CP_DRAW_INDX`, and `F3` behind the `CACHE_FLUSH` barrier did not, so the pipe never went idle. The CP is parked. Before this build the page draw was submitted anyway — a second submission onto a CP that will never fetch it. That is not a measurement, it is load, and it is the difference between "the experiment failed" and "the image loops". `drawSysmem()` now sets a `wedged` flag at the point it breaks out of the ladder, and returns before the page draw and the confirmation. Its return value is discarded at the call site, so the early return changes nothing except how many submissions are made.

The rule it encodes is the one b328/b337/b339/b367 kept charging for: **there is one trustworthy submission per boot, and appending to a parked CP is not free.**

**The experiment (the count).** `A306_D4_MANY_POINTS` 65,536 → 1,024. b368 fixed both ends of the range with the same code on the same boot: one point retires `4/4`, 65,536 never drains. The vertex count is therefore the cheapest remaining measurement, and it is the only thing separating "the pipe runs" from "the pipe never finishes".

| outcome at 1,024 | reading |
|---|---|
| `fences 4/4`, `changed 0` | the pipe drains small batches and not large ones. The fault is a **limit** — depth, a counter, or the point-size expansion overflowing something — not an ordering deadlock. Next experiment is the count that first fails, bisected. |
| `fences 3/4`, guard fires | the pipe cannot complete *any* multi-primitive batch. That is a **drain/ordering** fault and the vertex count is irrelevant; the next experiment is the barrier itself. |
| `fences 2/4` | the CP stops *at* the draw rather than past it, which contradicts b368 and makes the count a red herring. |
| `changed != 0` | first pixel. Nothing else matters. |

The guard fires on rows two and three, so in the worst case this boot is an experiment that reports its own failure and returns — not a loop. Two boots must agree.

#### b372 result: the pipe drains at 1,024 — and "never drains" was a window, not a deadlock

Row one fired, on seven GPU runs across four boots and a 90 s ring replay, byte-identical every time:

```
step 0/1 b348: calibration into the ladder buffer: idle=1 at=98 rptr 98->216 wptr=216 w=118 fences 4/4 changed 0 red -1
step 0: fault=0x00000000 int0=0x00000000 ahb=0x0000009c rbbm=0x80004001 me=0x00000000
step 0: 4/4 -- the draw retired
page draw into 0x91ce9400 (status page): idle=1 at=216 rptr 216->334 fences 4/4 changed 0 first 4294967295=0x00000000 red -1, predicted dw 0
```

`fences 4/4`, `fault=0`, `int0=0`, `me=0`. **1,024 points retires.** The guard never fired, because nothing wedged — so this boot also measures the page draw, and it retires `4/4` too. And boot 1 reaches `Waiting on <dict …Apple`, the root-media wait, which is the whole point of the build: **the image boots.**

The witness is what makes it more than a pass:

```
b367 witness: dw48 52 samples, firstPipe=0 lastChange=51 all_or=0xf5efc003
              pipe15_18=0xf front19_29=0x42d cp=0x4003 gpu_busy31=1
```

52 samples at one read per millisecond is **52 ms of draw**, and `lastChange=51` — the register was still changing at the last sample before the fence landed — means the pipe was **crawling, not stuck**. Every block asserted, exactly as b368 saw, and then it finished.

That re-reads b368, and the arithmetic is the whole argument:

| points | pipe time | source |
|---|---|---|
| 1 | retires, `4/4` | b366/b372 page draw |
| 1,024 | **~52 ms** | b372, `iter=52`, `lastChange=51` |
| 65,536 | **~3.3 s** at the same 51 µs/point | extrapolation, *not measured* |

b368's witness waited **300 ms**. At 51 µs per point that is 11% of the way through a 65,536-point draw, so `F3` could not have landed whatever the pipe did. **"The pipe never drains" is withdrawn** — it was never a deadlock, it was a timeout shorter than the work. The supporting evidence is that b368's page draw, submitted behind the still-busy 65k draw, went `0/4` with `rptr 216->304`: that is a CP that has not finished the previous batch, not a CP that is parked.

The pre-registered reading of row one stands and is now the working hypothesis: **the fault is a limit or a throughput figure, not an ordering dependency.**

This also explains, without any new mechanism, why every timestamp experiment hung and why removing the timestamps "fixed" it: `CACHE_FLUSH_TS` waits for a drain, a 65k draw needs seconds, and a one-vertex draw needs microseconds.

**What it does not explain is the original bug, and now the question is sharp.** At 1,024 points the pipe rasterises 4,092 px per point — 4.19 M fragments in 52 ms — and the 64 KiB pattern-filled target records `changed 0`, and the status page records `changed 0`. Four million fragments and not one dword. So the RB is definitively not writing at `BUF_BASE`, and the next experiment is the RB's write path: `RB_RENDER_CONTROL.ENABLE_GMEM` (bit 13, set by fd3 at `fd3_gmem.c:420,902,966` and **never by this driver**), the MRT format, and `RB_MRT[0].BUF_INFO`.

#### b372 addendum: the RB state is *correct*, and that closes the whole branch

Before spending a boot on the RB, the driver's sysmem setup was diffed against the reference function that does the same job — `fd3_emit_sysmem_prep` (`fd3_gmem.c:719`), whose comment is literally *"for rendering directly to system memory"*. Field for field:

| what | fd3_emit_sysmem_prep | this driver |
|---|---|---|
| `RB_FRAME_BUFFER_DIMENSION` | `WIDTH(pfb->width) \| HEIGHT(pfb->height)` | `64 \| (64<<14)` ✓ |
| `RB_MRT[i].BUF_INFO` | `FORMAT \| TILE_MODE \| PITCH(stride) \| SWAP` with `tile_mode = LINEAR` when `bin_w == 0` | `8 \| 0<<6 \| (256>>5)<<17`, tile 0 = LINEAR ✓ |
| `RB_MRT[i].BUF_BASE` | `OUT_RELOCW` — the **raw** address | raw ✓ (b366 read it back exact) |
| `RB_WINDOW_OFFSET` | `X(0) \| Y(0)` | `0` at `0x210e` ✓ |
| `GRAS_SC_SCREEN_SCISSOR` | `TL(0,0)`, `BR(w-1, h-1)` | `0,0..63,63` ✓ |
| `RB_MODE_CONTROL` | `RENDER_MODE(RB_RENDERING_PASS) \| GMEM_BYPASS \| MARB_CACHE_SPLIT_MODE \| MRT(n-1)` | `0x8080` ✓ |
| `RB_RENDER_CONTROL` | `patch_rbrc(BIN_WIDTH(pitch))` — no `ENABLE_GMEM` | `BIN_WIDTH` only ✓ |
| `GRAS_SC_CONTROL` | `RENDERING_PASS \| MSAA_ONE \| RASTER_MODE(0)` | `0` ✓ (`MSAA_ONE = 0`, `adreno_common.xml:311`) |

Two of these were worth checking properly rather than assuming. **`GMEM_BYPASS` looked like a candidate** — fd3 sets it in exactly one place, `fd3_emit_sysmem_prep:755`, and it is *not* an accident: sysmem rendering is a real, supported path and this driver matches it. And **`ENABLE_GMEM`** is set by fd3 only on the GMEM path (`:410`, `:889`, `:953`); the sysmem path reaches `patch_rbrc` with a base value of `zsa->rb_render_control | blend->rb_render_control` (`fd3_emit.c:503`) which is 0 for ZSA-off/no-blend, so the final value has no `ENABLE_GMEM`. Leaving it clear is correct. Both hypotheses are dead, and they died from the reference rather than from a boot.

Also closed on the way: `RB_MRT[0].CONTROL` is already `ROP_COPY(12) | COMPONENT_ENABLE(0xf)`; `RB_DEPTH_CONTROL = 0` really is "test off" (`Z_TEST_ENABLE` is bit 1, active high, `a3xx.xml:975`); `RB_MSAA_CONTROL` = `DISABLE | SAMPLE_MASK(0xffff)`; `SP_FS_IMAGE_OUTPUT_REG` (0x22f4) and `SP_FS_MRT[0]` (0x22f0) are both written.

**So the RB is not misconfigured.** Every documented field in the fragment's path to memory matches the reference, and the target is valid, pattern-filled memory inside its own allocation (`A306_D4_PAGE_BYTES` is 1024, so the page draw's target at dword 256 and its 768-dword scan both sit inside the single status page). The fault is either upstream of the RB write stage or in state the XML does not document.

#### b373: the point size becomes a clock

The 4,092-pixel point was chosen by b361 to rule out coverage, and it did. But b361 had no clock, so `changed 0` read identically for two very different worlds: the pipe rasterised 4.19 M fragments and dropped them, or it never expanded a point into a pixel. **b372 supplied the clock** — the witness breaks on the fence and reports its sample index at one sample per millisecond, so the draw's duration is now measurable.

`GRAS_SU_POINT_SIZE` 4092 px → **1.0 px** (`0x10`, `fixed radix=4`). Same 1,024 points, same state, same target; the points cover 1,024 pixels instead of 4,194,304.

| witness `iter` | reading |
|---|---|
| ~52 again | the cost is per **point**, not per pixel. 51 µs is spent on each point without producing a fragment, so the point is never expanded and the fault is in **GRAS**, upstream of the RB. Every RB experiment was asking the wrong block. |
| ~1 | the cost was the fragments, so fragments **are** produced. The RB receives them, is configured exactly as the reference configures it, and writes none — which moves the question to the FS output path. |
| a pixel appears | first pixel in the project's history, and the 4092 px point was itself the fault. |

One variable, and all three branches are actionable. The sample count is printed before `changed` is scanned, so the timing branch is read first. Two boots must agree.

#### b373 result: fragments ARE produced — and VBIF says the RB is writing somewhere

Six boots (one live, five from the ring replay), zero panics, byte-identical every time:

```
b367 witness: dw48 2 samples, firstPipe=0 lastChange=1 all_or=0xe5ef4003 pipe15_18=0xe front19_29=0x42d cp=0x4003 gpu_busy31=1
step 0/1 b348: ... fences 4/4 changed 0 red -1
page draw into 0x91ce9400 (status page): ... fences 4/4 changed 0
```

**`iter` went 52 → 2** for a 4,092× reduction in pixels, and 2 is the measurement floor (one sample per millisecond, so a sub-millisecond draw reads as 2). So the draw's cost scales with **pixel area, not with point count**: 4.19 M fragments cost ~50 ms, 1,024 fragments cost nothing. **The pipe rasterises fragments.** Row two of the table fired. Every remaining question is about what happens to a fragment after the rasteriser.

The witness also moved a bit that the `changed` scan cannot see: `pipe15_18` went from `0xf` to **`0xe`**, i.e. `VBIF_BUSY` (bit 15) is now **clear**. VBIF is the memory interface. At 4,092 px it was busy for the whole 52 ms; at 1.0 px it never asserts.

That is hard to read any other way than **the RB was pushing 4.19 M fragment writes at the memory system** — 16.8 MB, against 4 KB for the 1 px draw. And not one dword of it landed in the target. So the RB is writing, and it is writing somewhere we are not looking. The address question is open again, and b359 did not close it: it tested two encodings against **one 64 KiB window**, and any other transform puts the write outside that window where silence is indistinguishable from nothing.

The arithmetic that makes this concrete: `BUF_BASE` is `low=4 high=31 shr=5`, so the register field holds `addr >> 5` at bit 4 and the hardware reconstructs `field << 5`. Writing the address **raw** — which is what this driver does, and what the readback in b366 showed the register holding — is decoded as `addr << 5`, i.e. **32× the address**. At 32× a 64 KiB scan sees nothing, and the write still lands in RAM with no fault and no bus error. b366's readback proves what the *register holds*, not what the *RB does with it* — and those are different questions.

#### b374: a 4 MiB scan, so the write cannot hide

One variable, and it is designed so that **every** plausible encoding lands inside the scanned region. Allocate 4 MiB, fill it with the target pattern, put `BUF_BASE` at **offset 64 KiB**, and scan all 4 MiB.

| encoding | write lands at | inside the scan? |
|---|---|---|
| raw (`reg & ~0xf`) | +64 KiB | yes |
| packed (`(addr>>5)<<4` decoded back) | +32 KiB | yes |
| `addr << 5` (32×) | +2 MiB | yes |

The draw goes back to 4,092 px, because maximum fragment count is what produced the VBIF traffic in b372 and this boot wants the write pressure that went with it. 1,024 points, one submission, and the first changed dword's offset *names* the encoding.

| outcome | reading |
|---|---|
| change near +64 KiB | raw is right and the RB does write — the earlier targets were being missed, not unwritten |
| change near +32 KiB | the field is packed after all, and b359's step 0 failed for a different reason |
| change near +2 MiB | `addr << 5` — the driver has been writing an address the RB multiplies by 32 |
| `changed 0` over 4 MiB | the RB writes nowhere in 4 MiB, and VBIF's activity is read traffic, not writes |

Two boots must agree. The guard stays, so a wedged rung still cannot cascade.

#### b374 result (first attempt): no verdict line, and the instrument could not say why

The wide buffer allocated and filled (`wide target 0x91d4e000, 4096 KiB, base at +65536, filled 0xa5a5a5a5`), the ladder step retired `4/4` with the witness at **51 samples** — consistent with b372's 52, so the 4092 px point was really back — and then **no `WIDE draw into` line**, in the live capture or the ring replay.

That is not a result. The verdict line sat *after* a 1M-dword scan, so two very different things produce it identically: the second submission wedged, or the scan outlasted the boot window. **One failure mode wearing two meanings is this file's oldest mistake, and this time it was my instrument's.**

`b374b` fixes both halves: the wide draw goes back to **1 index** — a single 4092 px point already writes 16 KiB, 4,096× more than a 64 KiB scan needs, so 1,024 indices bought nothing and risked the submission that has failed every time since b367 — and it logs `wide draw: submitting` **before** the submission and `wide draw: fences N/4` **immediately after** it, so the next boot separates wedge from slow scan directly.

#### b374b result: the RB writes nothing in 4 MiB — with one caveat that is mine

The bracketing worked, and it is the first time a wide draw has been readable end to end:

```
wide draw: submitting 1 point at 0x91d7d000 (base+65536), scan 4096 KiB
wide draw: fences 4/4 rptr 216->334 w=118 me=0x00000000
WIDE draw into 0x91d7d000 (4096 KiB scan, base at +65536): idle=1 at=216 rptr 216->334 fences 4/4 changed 0 first +4294967295=0x00000000 red -1
the RB wrote NOTHING in 4 MiB around a base set at +65536, with 1024 points of 4092 px retired 4/4 and VBIF busy for the whole draw. The writes are not going to system memory at all.
```

Two replays agree: `changed 0`, `red -1`. So with the target at `alloc + 64 KiB` and the base written **raw**, the RB writes nothing anywhere in a 4 MiB pattern-filled window, while the same boot's ladder rung rasterises 4.19 M fragments (witness 39–51 samples) and lights VBIF. **Raw addressing is excluded over a 4 MiB window, not a 64 KiB one.**

**The caveat, and it is a design error of mine.** The pre-registration's table claimed `addr << 5` would land at +2 MiB. That is wrong: the table multiplied the 64 KiB *offset*, but the hardware would multiply the **absolute address**, and `0x91d7d000 << 5` wraps out of the window entirely. So b374b covers **raw** only. The other two are covered elsewhere, and one of them not at all:

| encoding | covered by | result |
|---|---|---|
| raw — write the address | b374b, 4 MiB | **nothing** |
| packed — write `(addr>>5)<<4` | b359 step 0 | nothing, but on a 64 KiB window |
| `addr << 5` | **nothing** | untested |

The third is not idle speculation: `BUF_BASE` is `low=4 high=31 shr=5`, so the field is *documented* to hold `addr >> 5` and the hardware to reconstruct `<< 5`. fd3 writes it raw through `OUT_RELOCW`, which is why this driver does too — but "fd3 does it" and "the hardware decodes it as written" are exactly the two things this project has repeatedly found to be different. The clean test is one dword: write `addr >> 5` and scan the same 4 MiB. If a change appears at the target, the field is packed and every raw write this driver has ever made landed 32× away.

**And the boot is now degraded, which is my instrument's doing.** Neither log reaches the root-media wait (`boots=0`), two cycles die at `vfsinit`, and there is no panic. The difference from b372/b373 is a 4 MiB `IOMallocContiguous` taken during the platform-expert stage, which is the most likely cause — a large contiguous block claimed early and never returned, in a 768 MB system. The GPU measurement itself is unaffected (it completes and prints before that point), but the next build should free the buffer after the scan, and the *next* wide experiment should allocate only what it scans.




## Why this matters beyond speed
Our own driver says it:

> *GPU-less policy: the render server cannot composite without a GPU, so its target
> stays blank or half-black (status bar only). Clients still rasterize into their
> own full-screen surfaces on CPU; show the fullest one instead of a black or
> half-black frame.*

The image on the glass today is **one client's surface**, chosen by a nonzero-pixel
heuristic. No status bar over an app, no wallpaper under one. Every UI symptom that
looks like "the app closed" is downstream of that.

## The lever that is not GPU work, and is still 6.7×

CoreAnimation rasterizes the client surface at 1242×2208 = **2.74 M px**, and we
throw 6.7× of it away downscaling to 480×854 = 0.41 M. Claiming the iPhone 6
(N61AP, also iOS 12.5.7) makes that surface 750×1334 = 1.0 M px: 2.7× less
rasterisation, and a sharper image because the downscale becomes 1.56× instead of
2.59×. One identity change, one flash, no driver.

## Inventory: where the pieces live

| piece | location | size |
|---|---|---|
| `AGXMetalA8.bundle` | `/System/Library/Extensions/` | 312 KB — **no executable on disk** |
| `metal_rt.bc`, `ds.A8` | inside that bundle | 564 KB + 8.6 KB |
| `AGXMetalA8` (the driver) | `dyld_shared_cache_arm64` | inside a 1.28 GB cache |
| `IOAcceleratorFamily2`, `IOSurface`, `AGXAccelerator` | prelinked into `kernelcache.release.iphone7` (14 MB, in the IPSW) — **we load no kexts** | — |
| `/System/Library/Extensions` on the volume | 14 entries total | — |

---

## MILESTONE — b386: the RB writes colour to system memory

**Result.** The Adreno 306 render backend stores fragments to a system-memory render target.
`changed 4097` dwords into a 64×64 RGBA8 target (4,096 pixels + the CP control dword), first
`+0 = 0x00ff0000`, `outside 0`, fences 4/4, `me=0`, `fault=0`, SMMU clean, no panic.

```
b386 point draw, first submission: DEST 0x91b7e000 (reg 0x48dbf000), 1024 auto-indexed
    points via the VS, ladder OFF, scan 128 KiB, control 0xdeadbe01 at +49152
SAMPLE counters: written 8/16 first +0=0x0010c000
WIDE draw into 0x91b7e000: fences 4/4 window changed 4097 first +0=0x00ff0000 outside 0
THE RB WROTE -- 4097 dwords in the window (first +0=0x00ff0000) and 0 outside it
```

**What was wrong, and it was never the store.** Two things, both required:

| | |
|---|---|
| **The immediate rectlist makes no fragments.** | `DI_PT_RECTLIST` + `DI_SRC_SEL_IMMEDIATE`, the draw this driver called "the one that needs no vertex shader", wrote the sample counter and every written dword was **zero** (b385). b362, b383 and b384 all used it and all reported `changed 0` — those were empty draws, not failed stores. |
| **A 1024-point ladder ahead of the page draw broke it.** | b380 and b382 used the *same point draw* as the page draw and were silent; the only material difference from b386 is that they ran it as submission two, behind the ladder. |

**Rules that follow.**

- **A 4/4 fence says the CP walked past the draw packet. It says nothing about pixels.** Never read a
  fence as evidence about rasterisation.
- **The page draw must use the point draw** — `CP_DRAW_INDX`, auto-indexed, vertex placed by the shader
  from constants. The rectlist is not usable as an instrument until its silence is explained.
- **`A306_D4_RUN_LADDER` stays 0.** One trustworthy submission per boot, and it must be the one being
  measured.
- **`BUF_BASE` packed is confirmed:** `(addr>>5)<<4`. `0x91b7e000` → `0x48dbf000`, write landed at `+0`.
- **Sysmem via `GMEM_BYPASS=1` is the correct configuration.** No GMEM allocation, no resolve pass.
  The GMEM + `RB_COPY_RESOLVE` hypothesis is dead; `A306_D4_RESOLVE_PASS` has no purpose.

**Open.** The stored value is `0x00ff0000` where `A306_TGT_RED` is `0xff0000ff` — the write is complete
and correctly placed, but the channel order does not match the constant. That is `COLOR_SWAP` in
`RB_MRT[0].BUF_INFO` (bits 10..11, currently 0 = WZYX), not a store question.

### Correction — b387: the store works, but the stored dword is not the fragment colour

`kFsConst` changed from `(1,0,0,1)` to `(0.25,0.5,0.75,1.0)` and the stored dword was
**byte-identical**: `0x00ff0000`. So the fragment shader's output is discarded between the SP and
the MRT, and the milestone above is narrower than it first read:

| established (b386, still true) | falsified (b387) |
|---|---|
| the RB stores to `BUF_BASE` — 4,096 dwords, nothing outside the window | that the stored value is the FS colour |
| `BUF_BASE` packed `(addr>>5)<<4` confirmed by measurement | that `A306_TGT_RED` needed a channel swap |
| `GMEM_BYPASS`, SMMU bypass, tile mode, pitch all correct | that `ENABLE_GMEM` was ever the missing piece |

Read as RGBA8 the values are `(0,0,1,0)` = `0x00ff0000` and `(0,0,0,1)` = `0xff000000` — basis
vectors, not a colour. Only dwords 4..7 of row 0 differ; every other sampled row is uniform.

The FS program **and** its constants are uploaded in the same submission as the draw
(`op2_c3_shader_bind`: `CP_STATE_BLOCK_FS` / `CP_STATE_TYPE_SHADER` = `kIr3CopyConst`,
`CP_STATE_TYPE_CONSTANTS` = `kFsConst`), so this is not a "program not loaded" fault. The suspect is
now the SP→MRT output path — `SP_FS_IMAGE_OUTPUT`, the FS output register index, or the VPC/SP
output handoff — not the RB and not addressing.

### Correction — b388/b389/b390: the period, the control, and a premise that was wrong

**b388** dumped a full 64-dword row. The content is an exact 32-byte period — four dwords of
`0x00ff0000`, four of `0x00000000` — repeated eight times per 256-byte row and identical in every
row. Two values out of a constant shader input is impossible through any per-pixel operation, so the
author is address-derived, not the shader.

**b389** removed `CP_DRAW_INDX` and changed nothing else: `window changed 1` (the CP control dword at
`+49152`), sample counter 0. The draw authors the write; nothing else in the stream does.

**b390** ran the same stream with **one index** instead of 1,024. Result:

```
SAMPLE counters: written 8/16 first +0=0x00000000 sum=0
WIDE draw into 0x91b88000 (128 KiB scan, base at +65536): fences 4/4
    window changed 1 first +49152=0xdeadbe01 outside 0
b391 row0: all 64 dwords 0xa5a5a5a5 (untouched fill)
```

None of its three pre-registered branches fired. `changed 1` is the CP control, not a data dword, so
**zero data dwords changed and zero fragments reached the RB**: a 1-index draw is degenerate.

**And b390's premise was wrong — in b390's own comment.** It read "`GRAS_SU_POINT_SIZE` is 1.0 px
(`0x10`, b373)". The driver writes `0xffc0` = **4092 px** (`ptSize`, `OP2GPU8916.cpp:5205`,
unconditional; `GRAS_SU_POINT_MINMAX = 0xffc00010` agrees). 1.0 px was a b373 rung that b374
deliberately reverted, and the revert is recorded in the comment block immediately above the value —
the pre-registration summary line did not carry it.

Two things follow, and both have to be taken back:

1. A single 4092-px point covers the whole 64×64 target, so 4,096 changed dwords is **exactly what
   one point should write**. It needs no per-point explanation.
2. "1,024 × 4 dwords = 16 bytes per point" is a **numerical coincidence**: 64×64 = 4,096 and
   1,024 × 16 B = 16,384 B = the target size. Both the per-point and the per-pixel model predict
   4,096 at 1,024 points, so b386 could never have discriminated them, and the coincidence was read
   as evidence.

| established (b386–b389) | withdrawn |
|---|---|
| the RB writes all 4,096 dwords, in place, `outside 0` | "the write is 16 bytes per point" |
| the draw authors it, the FS does not | "the RB is not storing fragments" |
| the value is position-dependent, 32-byte period | "a 1-px point covers 1 pixel" |
| the resolve pass is not in the stream (`numIdx` gate) | — |

### b391 — 512 points, the only cheap discriminator

Halving the count makes the two models diverge for the first time:

| prediction | reading |
|---|---|
| 2,048 dwords, rows 0..31 changed, 32..63 still fill | 16 bytes **per point**; the RB is not storing fragments |
| 4,096 dwords, whole target, same period | **per pixel**; coverage is right and only the value is wrong |
| counter 0 / `changed 1` | 512 is below the threshold too, and the threshold becomes the measurement |
| fences < 4/4 | discard; compare against b386 first |

One variable: `A306_D4_POINTS_HALF` = 512. The row dump reads row 0 **and** row 40, so a
half-covered target appears as a boundary in the log rather than being inferred from a total.
Built and packaged (`out/b391-b1.img`, kernel contains the `b391` strings); not flashed.

### b391 — per pixel, by measurement, and the sample counter retired

512 points instead of 1,024, nothing else changed:

```
SAMPLE counters: written 8/16 first +0=0x0008a000 sum=1130496
SAMPLE raw:  0008a000 00000000 0008a000 00000000 00000000 00000000 00000000 00000000
WIDE draw into 0x91b88000 (128 KiB scan, base at +65536): fences 4/4
    window changed 4097 first +0=0x00ff0000 outside 0
b391 row 0[0..15]: 00ff0000 x4, 00000000 x4, 00ff0000 x4, 00000000 x4
b391 row40[0..15]: 00ff0000 x4, 00000000 x4, 00ff0000 x4, 00000000 x4
```

**`changed 4097` again — the whole target.** Halving the point count changed nothing, so the write is
**per pixel**, not 16 bytes per point, and the 4,096-dword count is the surface rather than the
geometry. The b386 coincidence is now closed by measurement. Row 40 is identical to row 0, so the
32-byte period is not a row artifact.

**`RB_SAMPLE_COUNT` is not a fragment counter, and that is now measured:**

| points | counter | per point |
|---|---|---|
| 1,024 | `0x0010c000` = 1,097,728 | 1,072 |
| 512 | `0x0008a000` = 565,248 | 1,104 |

A constant ~1.1k per point, while pixel coverage varies 1,024-fold between b373's 1.0-px run and
these 4092-px runs. It tracks **points**, not fragments. Every use of it as a fragment instrument
must be re-read, including b386's "FRAGMENTS REACHED THE RB" verdict line. Two dwords are nonzero
(`+0` and `+2`), not one — the layout is per-MRT pairs.

Boot 2 (ring replay) reached `C3S` and no further, so this is a single-boot measurement. It is
admissible on its own controls — fences 4/4, the CP control dword at +49152, `outside 0` — but it is
not a two-boot confirmation.

### b392 — is the RB reading the fragment shader's output register?

The value is invariant under two very different constants, so the constant path is dead. The
untested half is whether the store is connected to the output register at all.

`SP_FS_MRT[0]` (`0x22f0`) is `REGID low=0 high=7, type=a3xx_regid`; the driver writes `0` =
regid(0,0) = r0, which is what the shader writes. b392 writes **`4` = regid(1,0) = r1**, which
nothing writes.

| prediction | reading |
|---|---|
| still `00ff0000 ×4, 0 ×4`, `changed 4097` | the RB is **not** reading the field; the value is made inside the RB |
| value changes, or the target goes uniform | the RB **is** reading it, so r0 is what it stores and r0 ≠ c0 — the fault is the FS constant file |

Built and packaged (`out/b392-b1.img`, preflight checks `op2_gpu=6143`, `op2_maxboot=300`, `b392`).

### b392 result — the RB does read SP_FS_MRT[0], and r0 is not c0

Boot 1, 4m10s, exit 0. `fences 4/4`, `me=0`, `fault=0`, `ahb=0x9c` (unchanged from b386-b391).

```
b392 SP_FS_MRT[0].REGID=4 (0x04 = regid(1,0) = r1.0), point size 0x0000ffc0, 512 points,
    DEST 0x91b88000 (reg 0x48dc4000)
wide draw: fences 4/4 rptr 98->230 w=132 me=0x00000000 fault=0x00000000 ahb=0x0000009c
WIDE draw into 0x91b88000 (128 KiB scan, base at +65536): idle=1 at=98 rptr 98->230
    fences 4/4 window changed 4097 first +0=0x0000ff00 outside 0 first +65536=0x0000ff00
b392 row 0[ 0..15]: 0000ff00 000000ff 0000ff00 00000000 00000000 0000ff00 00000000 000000ff
                    00000000 000000ff 000000ff 000000ff 0000ffff 000000ff 0000ffff 0000ff00
b392 row 0[16..31]: 000000ff 00000000 0000ff00 000000ff 00000000 000000ff 00000000 00000000
                    0000ffff 000000ff 00000007 00000000 0000ff00 00000000 0000ff00 0000ffff
b392 row40[ 0..15]: 0000ff00 00000000 00000000 0000ff00 00000000 00000000 00000094 0000ff00
                    0000ffff 0000ff00 00000000 0000ff00 00000000 00000000 000000ff 00000000
b392 row40[16..31]: 00000000 0000ff00 00000000 000000ff 00000000 0000ffa2 0000ff00 00000000
                    0000ff00 0000ffff 00000000 00000000 00000000 00000000 00000000 00000000
THE RB WROTE -- 4097 dwords in the window (first +0=0x0000ff00) and 0 outside it,
    base PACKED as 0x48dc4000 for 0x91b88000.
```

**Second branch, taken by measurement: the RB IS reading `SP_FS_MRT[0]`.** Changing one field,
`REGID` 0→4, moved the stored value from two fixed patterns to a per-pixel spread that includes
values never seen in this project (`0000ffff`, `00000094`, `0000ffa2`, `00000007`). `changed 4097`
and `outside 0` are unchanged, so the surface, the address and the pitch are still right — only the
value moved.

**Structure of the r1 run.** The dword at `0..31` repeats exactly at `32..63`, so the period is
**32 dwords = 128 bytes**, and row 40 differs from row 0 — the value is position-dependent. Bytes 2
and 3 of every stored dword are zero; bytes 0 and 1 are `00`/`ff` almost always. That is not what a
converted float4 looks like (all four bytes would vary), so r1 is not a colour: it is whatever the
SP left in a register the program never writes.

**What this establishes.**
1. `SP_FS_MRT[0].REGID` is live and names the register the RB stores. `MRTFORMAT` in
   `SP_FS_IMAGE_OUTPUT` is not the selector.
2. The store path — coverage, address, pitch, tile mode, format, swap — is correct for the fifth
   boot running. Every one of those is now excluded by measurement, not by argument.
3. The value is the fault, and it is *not* c0.

**Two readings survive, and no constant change can separate them.**

| | reading | consequence |
|---|---|---|
| **a** | the FS executes `mov r0, c0` and **c0 does not arrive** | the fault is the constant file |
| **b** | the FS **does not execute the program** in the shader page, so r0 and r1 are stale register-file content | the fault is program launch, upstream of every constant |

(b) is the reading that explains the shape of the data: a stale register is stable per pixel (r0 =
`00ff0000`) and a second stale register is per-pixel varying (r1), and neither moves when c0 moves —
which is exactly b387's null result.

**Checked offline before spending a boot, and every field is right against fd3:**

| field | fd3 | this driver |
|---|---|---|
| `CP_LOAD_STATE` block / type | `SB_FRAG_SHADER`=6 / `ST_CONSTANTS`=1 | 6 / 1 ✓ |
| `DST_OFF` | `regid/2`, and `ir3_const.h` asserts `regid + sizedwords <= constlen*4` — **stage-relative** | 0 ✓ |
| `NUM_UNIT` / payload | `sizedwords/2` = 8 / 16 dwords | 8 / 16 ✓ |
| `HLSQ_FS_CONTROL.CONSTSTARTOFFSET` | 128 vec4 | 128 ✓ |
| `SP_FS_OBJ_OFFSET.CONSTOBJECTOFFSET` | 128 vec4 (`MAX2(128, constlen)`) | 128 ✓ |
| `SP_FS_OBJ_OFFSET.SHADEROBJOFFSET` | `128 - fpbuffersz` | 123 ✓ |
| `SP_FS_CTRL_REG0` INSTRBUFFERMODE | BUFFER = **1** (CACHE = 0) | 1 ✓ |
| `SP_FS_CTRL_REG0` FULLREGFOOTPRINT | `max_reg+1` = 1 | 1 ✓ |
| `HLSQ_CONTROL_0.SPCONSTFULLUPDATE` | set | set (bit 29) ✓ |
| `SP_SP_CTRL_REG.CONSTMODE` | `(vs+fs constlen) > 256` → 0 | 0 ✓ |

So the constant upload is **not** the leading suspect any more; it is a field-by-field match. That
is why b393 stops asking about constants and asks whether the FS runs at all.

**Instruction encoding verified against the ISA XML, not against memory.** `kIr3CopyConst`'s
`0x00000000 0x20244000` decodes as `mov.f32f32 r0.x, c0.x`: `ir3-cat1.xml` puts cat1 at bits 61:63 =
`001`, DST at 32:39, DST_TYPE at 46:48, SRC_TYPE at 50:52, and the source variant at bits 53:54
(`00` gpr, `01` const, `10` immed). `0x03000000 0x00000000` decodes as `end` (OPC at 55:58 = `0110`).
Both are correct — the program is not the fault, its *launch* might be.

### b393 — does the fragment shader execute the program at all?

One change: the fragment program becomes four **immediate** moves of `1.0` into r0 plus `end`, the
same ten dwords. No constant, no memory, no varying. `SP_FS_MRT[0].REGID` returns to 0 (b392
answered it). Everything else — point size, point count, target, scan, control dword — is b392's.

```c
static const uint32_t kIr3MovOne[10] = {
    0x3f800000U, 0x20444000U,   /* mov.f32f32 r0.x, 1.0 */
    0x3f800000U, 0x20444001U,   /* mov.f32f32 r0.y, 1.0 */
    0x3f800000U, 0x20444002U,   /* mov.f32f32 r0.z, 1.0 */
    0x3f800000U, 0x20444003U,   /* mov.f32f32 r0.w, 1.0 */
    0x00000000U, 0x03000000U,   /* end                  */
};
```

The encoding is derived from `ir3-cat1.xml`'s `mov-immed` (SRC 0:31 = the f32, bits 53:54 = `10`),
so the only delta from `kIr3CopyConst` is `0x00200000 → 0x00400000` in the high dword.

`(1,1,1,1)` as RGBA8 is `0xffffffff` under **every** channel order, swap and clamp, and the target is
pre-filled with `0xa5a5a5a5`, so a written dword still counts as `changed`. The prediction is a value,
and the log counts it over all 4,096 target dwords rather than inferring it from a total.

| prediction | reading |
|---|---|
| all 4,096 dwords `0xffffffff`, `changed 4097`, `outside 0` | **the FS runs** and r0 is its output. The store is sound. The fault is the constant file after all, and it is now a small question: the FS does not read c0 from where it is written |
| anything else, `0x00ff0000` in particular | **the FS is not executing the program** at `fShaderPhys+984`. r0/r1 are stale register-file content. The fault is program launch — `SHADEROBJOFFSET`, `OBJ_START`, `LENGTH`, or no dispatch — and it is upstream of every constant and every RB field tested so far |

The second branch is the more valuable one: it would invalidate the premise of the whole constant
thread (b386-bb392) at once, and it is the reading that fits b387's null result and b392's r1 spread.

### Correction — b471's `batch: 51 us` is not a measurement, it is a stale fence

Found by arithmetic on b471's own log before spending b472, and it changes what b471 is allowed to
claim.

    7,920 fragments at the fill ladder's 52 us per 1,000       412 us
    plus one submission                                       143 us
                                                             ------
    the floor for a six-rectangle batch                       555 us
    b471 printed                                                51 us

51 us is 8x faster than the fill model allows. The fence was already set when the poll started.

**Why it can be.** `op2_c3_panel_rects` gave each frame a base of `FRAME_FENCE_V + 304 + frame*8`,
and inside a frame stream `i` writes its four fences at `fenceDw0..+3` with values
`base + i*4 .. base + i*4 + 3`. A batch of six rectangles therefore consumes **24** values, while
the next frame's base advances by **8**. Consecutive frames overlap, and the overlap is reachable
whenever `nRects` shrinks:

    frame 0, six rectangles   poll target  base + 0  + 4*5 + 3 = base + 23
    frame 1, four rectangles  poll target  base + 8  + 4*3 + 3 = base + 23   <- same value

The second poll finds the first frame's value still in the dword and returns immediately. `nRects`
is not constant: pass one adds an erase only `if (oldX != newX)`, so a block that lands exactly on
its old position contributes a draw but no erase.

**The same defect explains `18 of 48 frames did not total 7920 fragments`.** The sample counter is
read after `sysmem_run` returns; when that returns on a stale fence the counter has not been written
yet. b471 blamed "one drained batch is not enough" and reported it separately from the frame verdict
— that was the right call for the frame verdict, but the cause is the fence, not the counter.

**What survives.** The frame times are unaffected: `op2_c3_wait_idle` at the top of
`op2_c3_panel_rects` absorbs whatever the previous frame left in the pipe, so work is conserved and
the *average* frame time is right even when individual frames race ahead. `raw 1,503` and
`sustain 614 fps` agree with each other for that reason. So b471's 234 us saving is real, and the
inference "the 144 was mostly the drain" still stands on the ladder (1 vs 4 submissions), not on the
batch line.

### b472 — the drain goes, and the fence becomes a cursor

Three changes, one of them a bug fix:

1. **`op2_c3_sysmem_stream_d(..., drain)`** — when `drain == 0` the stream ends at F2: no
   `CP_WAIT_FOR_IDLE`, no `ZPASS_DONE`, no `CACHE_FLUSH`, no F3. `op2_c3_panel_rects` asks for the
   drain on the last stream only. The twelve existing call sites go through a wrapper that always
   passes 1, so the single-draw path is byte-identical to b471.

   Dropping the flush with the wait is correctness, not just cost: a `CACHE_FLUSH` that does not
   follow a drained pipe flushes a cache the draw has not reached yet, which is worse than no flush.
   The one flush at the end follows `CP_WAIT_FOR_IDLE`, and the pipe is in-order, so it covers every
   write the batch made. `ZPASS_DONE` moves for the same reason — the sample counter is cumulative,
   so the last stream's reports the whole batch and an intermediate one would report a partial count
   before the pipe was idle.

2. **The fence base is a monotonic cursor** starting at `FRAME_FENCE_V + 2000`, advancing by
   `4n + 8` per batch. It starts above every other fence value in the boot because it only grows:
   the highest value any other block uses is the ladder's `900 + 3*16 + 10 = 958`, and 48 batches of
   six rectangles walk `+2000..+3536`. A cursor starting at b471's `+304` would have walked straight
   through the ladder's range.

3. **The reservation drops from 768 to 256 dwords a rectangle.** A stream measures 138, so b471
   reserved 5.6x what it wrote; `ensure_room` was asked for `n*768 + 256` and wrapped as soon as
   `wptr` passed ~11,500 instead of ~15,600, which is where the 4,792-dword pad and the 1,567 us
   wrap came from. The overflow check still refuses to submit a stream that outgrows its window.

**Pre-registered.**

| | prediction | reading |
|---|---|---|
| `frag` | `0 of 48` did not total 7,920 | if it was the fence this is the whole proof; if not 0, the counter is unreliable even behind a correct drain |
| `batch` | ≥ ~555 us, and the `drain:` line says "the fence is live" | b471 printed 51. The drain line's answer does not depend on the drain |
| `raw` throughput-bound | 1,450–1,560 us | 52 us/1000 is an RB limit, six draws cost 415 us however batched, and the drain was never the cost |
| `raw` latency-bound | 1,250–1,400 us | five pipe drains removed are worth 100–250 us |
| `room` | first wrap ~14,500, pad ~1,700, last took ~500 us | b471: 11,592 / 4,792 / 1,567 |
| pixels | unchanged — 0 trails, 138 overlapping, 6 teleport of 144, compose 3960/3960 | any change means the drain was load-bearing for correctness |
| earlier | ALL TWELVE, TWO DRAWS, MOTION, CLIPPED, WRAPPED, fills unchanged | the single-draw path still drains |

The two `raw` branches are the point of the boot: they decide whether "the 144 was the drain" is a
mechanism or a coincidence of the ladder's geometry.

### A working-tree defect found while building this

The file did not compile: `A306_TEX_UV_WHITE_X` and `A306_TEX_UV_BLACK_X` were used by `kFsConst`
at line 2992 and defined at line 3229. A macro must be defined before use, so `build-xnu-msm8916.sh`
failed with four errors and `mkimages.sh` would have repackaged a stale kernel — which is exactly the
failure mode the preflight greps exist to catch, one layer earlier than they look. Both defines and
their explanatory comment moved above `kFsConst`; the values are unchanged.

### b472 result — the drain is load-bearing, and the batch draws nothing without it

Boot 1, exit 0, 3m11s. `background: fences 4/4 frag 409920 in 21567 us` (b471: 21,606) — the
single-draw path is unchanged, which is the control: it goes through the wrapper and never moved.

```
room:    2 wraps, first at 14687 pad 1697 rptr 32, last took 26917 us, pad hdr 00000000
rate:    48 frames, avg 215713 us, min 1091, max 360541; 17 of 48 clean, 0 trails, 2 wraps
raw:     41 of 48 frames uncounted, avg 219784 us, min 1091, max 360541, 4 fps
sustain: 48 frames in 10354250 us, 4 fps held, 48 submissions, 289 quads, 2 wraps
compose: blocks 0 of 3960, first slots 0, band 3960 of 3960, above 0, below 0
batch:   48 batches in 48 frames, 10301 us a batch, fence base 0xc3d41008 target 0xc3d4101f,
         36 of 48 frames did not total 7920 fragments
ladder 0: 1 submissions,    0 fragments,  306367 us
ladder 1: 2 submissions,    0 fragments,  612644 us
ladder 2: 4 submissions,    0 fragments, 1225325 us
ladder 3: 11 submissions,   0 fragments, 3369826 us
```

**Nothing was drawn, and the pipe stopped completing anything afterwards.**

1. `blocks 0 of 3960` and every counted frame's `white 0 of 1320`: no block pixel exists anywhere.
2. `band 3960 of 3960` — the band the background fill painted is intact, so the panel and the
   verification are fine. Only the batch's output is missing.
3. **Every submission after the batch times out at 306 ms with 0 fragments** — including the
   ladder's single draws, which go through the wrapper and are byte-identical to b471's. 306 ms is
   the 250 ms poll cap plus the build. The pipe never reaches idle again.
4. `rptr 32` at the first wrap, where b471 read `rptr 0`, and `last took 26917 us` for a pad that
   should cost ~550: the CP was already behind before the first wrap.

**The reservation change is confirmed independently.** Predicted first wrap ~14,500 with a pad of
~1,700; measured 14,687 and 1,697. b471's 11,592 / 4,792 is gone, exactly as the arithmetic said.

**The fence fix is UNPROVEN.** `fragBad` went 18 → 36, which tests nothing: the batch never
completed, so the counter could not have been right. The stale-fence defect is still established by
arithmetic, but b472 is not the boot that demonstrates the fix.

**Two mechanisms remain, and this log cannot separate them**, because every pixel check counts WHITE
only:

| | reading | what it predicts | next test |
|---|---|---|---|
| **a** | stream *i+1*'s state applies to stream *i*'s in-flight draw — each stream re-uploads the whole state, and without a drain there is nothing ordering them | blocks painted with the WRONG colour, or dropped; a draw whose state is inconsistent can hold the pipe open, which is the 306 ms | count BLACK as well as white in the block: black blocks mean the draws ran |
| **b** | the CP desyncs on the batch's WPTR and everything after is dead | the first failure is a fence that never lands, then every later submission times out | the walker would name it — it printed nothing, so this is the weaker reading |

(a) is the reading the reference supports from the other side: `submitIndirectBuffer` emits one
`CP_WAIT_FOR_IDLE` per IB, but the draws inside that IB **share one state group**. This batch uploads
state six times, once per rectangle, because each rectangle has its own vertex base and constant
offset. The reference's shape and this batch's shape are not the same experiment, and b472 assumed
they were.

**So the live question changes.** It is no longer "is the drain the cost". It is: *a batch that
uploads state once and varies only the per-draw inputs — is that allowed to skip the drain?* That is
the only version of the batching idea the hardware can accept, and it is a different, larger change
than one flag.

### b473 — put the drain back, keep the two wins, and finally measure the batch

One change from b472: `op2_c3_panel_rects` passes `1U` to every stream. The `drain` parameter stays,
so a later boot can retry it against a one-state batch. The fence cursor and the 256-dword
reservation stay — one is a bug fix, the other is confirmed.

| | prediction | why |
|---|---|---|
| `frag` | **0 of 48** did not total 7,920 | this is the first boot where the fence fix is actually testable; 18 (b471) → 0 is the whole claim |
| `batch` | 850–1,100 us | six drains plus one submission. b470's six submissions cost 6 × 144 = 864 with six round trips; this has one round trip and six drains, so it should land near the same place — and now the number means something |
| `raw` | ~1,500–1,560 us, ~640–665 fps | b471's frame, restored. If it comes in *below* 1,450 with the drains back, the frame timer is absorbing work it should not |
| `room` | first wrap ~14,500, pad ~1,700 | already confirmed in b472; must not move |
| pixels | back to 48 of 48 clean, 0 trails, 138 overlapping, 6 teleport, compose 3960/3960 | the regression must be fully gone, not partly |

---

## b474 — the display, measured: nothing is submitted, and three layers were never there

b473 closed the compositor question well enough (`raw 1,444 us, 692 fps` — eleven times what 60 Hz
needs), and the instruction that followed was **"fix display first"**. So b474 wrote no register. It
read the MDP5 blocks, printed every layer the swap record names, and named the hardware scaler's
refusal. One flash, one boot.

### What the boot line already said, and nobody had read

```
OP2 FB: msm8916 pipe RGB0 src0=0x83200000 size=0x035601e0 stride=1440
OP2 FB: msm8916 pipe VIG0 src0=0x00000000 size=0x00000000 stride=0
OP2 FB: msm8916 pipe DMA0 src0=0x00000000 size=0x00000000 stride=0
OP2 FB: fPixels=0xfffffff0035b3000 fPhys=0x83200000 480x854 stride=1920
```

**RGB0 is the active pipe, and RGB0 is the one pipe of the three with no phase-step scaler.** VIG0,
which has it, is idle with `SRC0 = 0` — LK never started it. So `op2_fb_try_hwscale()` could never
have succeeded however it was configured: it refuses on `fPipeHasScaler` before it looks at anything
else. The zero-copy downscale was not "off by default", it was **unreachable**, and every boot spent
looking at the wrong pipe.

**And 0x83200000 is plain DRAM.** `fPixels = 0xfffffff0035b3000` is `physmap(0x80000000 + 0x3200000)`
— DRAM base plus 50 MB. RGB0 fetches it every frame this device has drawn, so the comment guarding
the scaler ("MDP5 can ONLY access memory within the LK carveout, 0x03400000–0x05600000, or the pipe
underflows and wedges DSI") is an MSM8994 lesson that this board's own operation contradicts. It is
now marked as unproven in the code rather than stated as fact.

### The result, and the one that matters

```
OP2 FB: b474 pipes rgb0=1 vig0=1 dma0=1 active=RGB0 scaler=0 flush=0x8
OP2 FB: b474 swap 1 layers mask 0x80000007 id44=2 id48=0 id4c=0 id54=0 id58=1242 id5c=2208
OP2 FB: b474 L0 en=1 id 2 1242x2208 bpr 5120 nz~456 bbox x 528..712 y 936..1160
OP2 FB: b474 swap 2 layers mask 0x1 ...
OP2 FB SW: swap=2 begin=2 end_ok=2 bad=0 desc=0 wait=2 wait_to=1 nsent=1830 nskip=2402
OP2 FB TL min1: presents=2 kicks=104 shown=2 panel_nz=4 surface_nz=456
```

Three corrections, in order of how much they cost the project:

**1. Nothing is submitted.** `begin=2` — userland asked for two frames in a whole boot, and got both.
In the same boot SpringBoard starts, Settings launches, `tcc.preflight` runs, and 1,830 vsync
notifications reach clients that never ask for a third frame. **b439, the oldest full log still on
disk, reads the same two.** This is not a regression; it is what the port has always done.

`present()` runs only when a swap arrives, so the GPU-less policy of *"show the fullest client
surface"* — the one thing in this driver that can put a UI on this panel without a GPU — **has never
executed once.** The `nz~456` logo in the L0 line above is what the panel has been showing: the
ProgressUI boot splash, frozen, from second two. Every earlier reading of "the UI" was a reading of
the boot logo.

**2. `mask 0x80000007` is not three layers.** `0x54/0x58/0x5c` read `0, 1242, 2208` — the layer-0
source rect `(sx, sy, w, h)`, exactly as the comment at the top of the file says it is. So
`present()`'s `get32(rec, 0x54 + 4*l)` fallback reads a **width** and a **height** as surface ids for
layers 1 and 2; it does not fire only because layer 0 resolves first and `break`s. There was never a
second surface to compose. **M2's "composed frame" test has nothing to compose**, and the earlier
conclusion that three layers arrive was an artefact of the fallback.

**3. The hardware downscale is irrelevant while nothing is submitted.** 1242×2208 → 480×854 in the
CPU is 6.7× wasted rasterisation, and it is still the right thing to fix — but it is a cost per
frame, and there are two frames.

### The boot also ends in a kernel data abort, past where earlier captures stopped

```
OP2 PORT: dst wq=0x0 implausible port 0x0
OP2 SEND[5]: ... dstowner=[<gone>]
OP2 PANIC: Kernel data abort. (saved state: 0xfffffff002b2a820)
```

b473's capture stopped 70 s earlier, mid-line, with no panic — so whether this is new is unknown. It
is inside the send-ring debug printer, in a path this boot does not touch. It is recorded as open.

### What b474 says to do next

The display driver is not refusing to show a UI; **there is no UI being handed to it.** So the next
boot changes one thing: `present()` gets called when nothing is swapping. Every 10 s, if no swap has
arrived for 5 s, the client-surface scan runs and presents what it finds (`presentClientScan`,
`fForceScan` to skip the "re-show the last surface" fallback). Either a surface with thousands of
pixels appears — the UI was in memory all along and the driver never showed it — or the scan keeps
returning the 456-pixel logo, which says the renderer is the blocker and no display work reaches it.

### Correction — b474-b476 measured a five-minute boot, and the Home Screen takes ten

Every run from b474 on forced `MAXBOOT1=300`/`DEADLINE1=280` on the `mkimages.sh` command
line. That is a **five-minute** boot cap, and with a 30 s live window plus a 140 s ring window
the capture never extended past ~170 s. `mkimages.sh` already defaults to `MAXBOOT1=900
DEADLINE1=880`; the short values were mine, carried forward from the GPU ladder work where a
boot ended after its submissions.

**The Home Screen on this device takes 10-12 minutes** (the user's own measurement, from a
boot that reached it). So everything b474-b476 concluded about "userland presents twice and
never again" describes the first two minutes of a fifteen-minute boot and says nothing about
whether a UI ever arrives. `b439` reads the same two swaps for the same reason.

What survives the correction, because it does not depend on timing:

- `mask 0x80000007` is not three layers. `0x54/0x58/0x5c` read `0, 1242, 2208` — the layer-0
  source rect — and `present()`'s fallback reads a width and a height as surface ids.
- RGB0 is the only active pipe and carries no scaler; VIG0 is idle with `SRC0 = 0`.
- MDP5 fetches general DRAM at 0x83200000 every frame, so the carveout guard is unproven.

And what does not survive is the headline: **the panel has not been shown to be stuck.** It
showed the boot logo for the two minutes we looked at, which is what a boot that is still
starting should show.

b476 therefore restores the default 900/880 caps, keeps the widened census (whole id space,
no geometry filter) and the synthetic present, and captures 760 s. The digitizer is left on
its default mode 1 — the configuration the successful boot used — rather than the mode 4
used in b476's first, short attempt.

## b477 — the wallpaper was never on the device: `/Library` is not in the staged rootfs

b476 was the first capture long enough to see the UI. It reached the home screen
(`swap=120 begin=120 end_ok=120`, `presents=143`, `shown=5`, a full-width 1242x2208
surface) and the user reported the result directly: **the home screen renders, without a
wallpaper.**

### First, two nz readings had been misread — in opposite directions

`op2_fb_sample_nz` walks every 8th pixel and stops the moment `nz > cap`. Both call sites
used a cap that bound:

- `nz~5001` on a 1242x2208 surface was **the cap plus one**, not a count. The surface
  visits 43,056 samples, so 5001 means "at least 11.6%" and every full-screen frame
  printed the same number. The instrument could not separate "icons on black" from "a
  wallpaper covering the screen" and was never going to.
- `panel_nz=410` looked like 20% of a 2,000-sample cap. The timeline loop steps by 997
  across 480x854 = 409,920 pixels, so it exhausts the buffer after **412** samples and the
  cap never binds. 410 of 412 is **99.5%**.

The second error matters more than the first, because it kills the obvious explanation. A
home screen with no wallpaper is icons on pure black, and pure black counts as zero — it
would read a few percent, not 99.5%. Something covers the whole screen with a non-black
colour. b477 prints every nz with its denominator and passes no cap.

### The asset is not there, and it was never there

Measured by mounting `out/ios12-root.hfs` — the exact image that is flashed to the `system`
partition — and the original 12.5.7 rootfs, with no boot spent:

| path | state |
|---|---|
| `/Library` | **does not exist** on the staged rootfs |
| `/Library/Wallpaper/iPhone` | 39 files, 39 MB — the built-in stills; `default-414w-736h@3x.jpg` -> `500.WWDC2018-414w-736h@3x~iphone.jpg` |
| `~/Library/SpringBoard` | exists, **empty** — no `HomeBackground.jpg`, no `HomeWallpaperOptions.plist` |
| `~/Library/Preferences` | only `.GlobalPreferences.plist` and `com.apple.purplebuddy.plist` (`SetupDone`, `SetupVersion 12`) |

The dyld shared cache hardcodes the paths, so there is no ambiguity about which directory
SpringBoard reads: `/Library/Wallpaper`, `/Library/Wallpaper/iPhone`, `/Library/Wallpaper/iPad`,
`/Library/Wallpaper/Motion`, and the resource `DefaultWallpapers`. It also contains the
filename format **`default-%@`** — the default still is `default-<W>w-<H>h@<S>x.jpg`. The
port reports `iPhone7,1` (414x736@3x = **1242x2208**, the panel's exact geometry), and
`DefaultWallpapers.plist` lists only `iPhone11,*` and iPods, so the per-model dictionary
misses and the size-based default is what should be used.

`tools/mkop2root.py` already contains `tweak_wallpaper()`, which copies that still into
`~/Library/SpringBoard` and builds the `.cpbitmap` caches. **It never ran.**
`if os.path.exists(wp_src)` has no `else`, and `wp_src` lives under the `/Library` that was
never staged, so the step reported success having copied nothing and left the directory it
creates — which is exactly the empty directory found on the device. A path reachable only
from an event that never fires has never run.

### What b477 does

Restores `/Library/Wallpaper` into `out/ios12-root.hfs` (39 MB, checksums verified,
0755/0644, 161 MB still free) and flashes the `system` partition with vivo fastboot, plus
the three read-only instruments:

- `op2_fb_census()`, once a minute for the whole boot, whole id space, ranked by fraction.
- `op2_fb_ascii_panel("min")` every other minute — 48x40 cells as darkness, with frame
  min/mean/max, the only instrument that separates a flat fill from structure.
- `op2_wallpaper_probe()` at t=120 and t=600, from the probe thread: lists
  `~/Library/SpringBoard` and stats the three known filenames.

It deliberately does **not** seed `~/Library/SpringBoard`. That is the other mechanism
(`SBFWallpaperConfigurationManager`, the one a user "sets" a wallpaper through), its
cpbitmap builder has never executed, and doing both at once would answer neither. If the
default-configuration path works alone, the wallpaper appears and we learn which mechanism
is live; if the panel stays flat, the seed is the next step.

### Pre-registered for b477: the mean, not the count

`op2_fb_ascii_panel` prints `frame min=%u mean=%u max=%u`. That line is the discriminator, and
it is the only one that is:

| case | expected mean (/255) | source |
|---|---|---|
| home screen on black (no wallpaper) | **8** | B200, quoted in the driver's own comment: `nz=5001 mean=8 identically across six Home attempts` while the user was photographing a live home screen |
| the WWDC2018 still on the panel | **109** | measured: `magick 500.WWDC2018-…jpg -resize 480x854! -colorspace gray` -> mean 108.6, min 0, max 229, 99.96% nonzero |

`panel_nz` cannot separate them: the wallpaper is 99.96% nonzero and the b476 panel already
reads 410 of 412 = 99.5%. A count saturates on both cases, which is why the b476 reading
looked like "a flat non-black fill" — it was a home screen on near-black, mean ~8, where
every pixel is a few counts above zero.

So: mean ~8 means the wallpaper did not arrive and the next lever is
`~/Library/SpringBoard` (tools/rootfs_wallpaper.py, written and dry-run tested, not applied).
Mean ~109 means it did, and the display driver was never involved. Anything in between —
20 to 70 — is a partial or mis-scaled draw, which is its own finding and would point at the
crop rect rather than at the asset.

## b477, first boot — the rootfs change landed, and the boot regressed before the UI

The system flash went in (40 chunk OKAYs, `Finished`) and the wallpaper tree is on the
device. The boot did **not** reach the UI, and the regression is the flash, not the wallpaper.

**What the flash demonstrably did.** `op2_wallpaper_probe` lists
`~/Library/SpringBoard` twice, and the directory changed between the samples:

```
OP2 WP: t=120s
OP2 LS: /var/mobile/Library/SpringBoard -> 0, 56 bytes, 3 entries
         .  ..  SBLastRestoreIdentifier
OP2 WP: t=600s
OP2 LS: /var/mobile/Library/SpringBoard -> 0, 124 bytes, 5 entries
         .  ..  LockBackground.cpbitmap  LockBackgroundThumbnail.jpg  SBLastRestoreIdentifier
```

**SpringBoard rendered a wallpaper.** It had nothing to render before this boot — the
directory was empty when the image was mounted — and it created a cpbitmap and a thumbnail
during the boot. That is the wallpaper pipeline running, and it is the first time it has
run on this device. `sb_w=6` too (b476 read `sb_w=0 sb_s=4`): SpringBoard wrote to stdout
six times where it had never written at all.

**But the display never advanced past the logo.** All fourteen minutes:

| reading | b476 (warm /var, no wallpaper) | b477 cold (reflashed /var) |
|---|---|---|
| `swap` | 120 | **2** |
| `shown` | 5 | **2** |
| `panel_nz` | 80 -> 410/412 (99.5%) | **4/412 = 1.0%**, flat |
| photo mean | (not instrumented) | **2** |
| census | 1 surface, logo at min1-4 | **1 surface, logo at min1-13** |

So the panel held the boot logo for the whole boot and the home screen never arrived. The
census is the clean statement of it: one surface, 456/43056 = 1.0%, every minute.

**Why: the flash reset `/private/var`.** The image's `/var` is the state as of Nov 25; the
b476 boot ran on `/var` as of Nov 28, four days of boots later, and that accumulated state
— FrontBoard's `applicationState.db`, icon state, SpringBoard's caches — is what a 3 GB
`system` write discards. SpringBoard was alive and working (`n=8` threads by the third
dump, `sent=1704 recv=658` at t=200) but by t=440 it was flat at `recv=116..130` with
`deadend=1` on every sample, which is the pre-b476 stall: it sends to a port nobody
services and waits. `presents` climbed only because the synthetic present kept running.

**Not yet excluded:** that the wallpaper work contributes to the stall. SpringBoard did
spend part of the boot decoding a 1242x2208 JPEG and writing a cpbitmap on a CPU-only
renderer with 768 MB, and it is the one thing that is new. The discriminating test is a
second boot with the same image and no rootfs flash, so `/var` carries forward the state
this boot wrote: if the UI arrives, the cold `/var` was the cause and the wallpaper is
innocent; if it stalls again, the wallpaper is implicated and the next step is to remove
`/Library/Wallpaper` again and confirm the stall disappears.

The b478 probe (built, not flashed) widens the stat list to the seven names the listing can
produce, including `LockBackground.cpbitmap` and both thumbnails — b477 stat'ed three names
and reported three ENOENTs for the one directory that had just gained two files. The
cpbitmap's *size* is the tell: a real one is 2592x2592 BGRA plus a 28-byte trailer, 26.9 MB.

### The port census has been mislabelled for the whole project

`op2_port_census(46, "SpringBoard", ...)` censuses **pid 46, which is backboardd**.
SpringBoard is pid 42. Every `OP2 CENSUS: ... SpringBoard recv=` line ever printed has
described the window server.

That is not cosmetic, because the two boots that bracket the current problem differ exactly
there:

```
b476, reached the Home Screen
  OP2 CENSUS: t=440s SpringBoard recv=133 kl=55 wt=0 backlog=0 deadend=0
b477 cold /var, never left the boot logo
  OP2 CENSUS: t=500s SpringBoard recv=126 kl=51 wt=0 backlog=1 deadend=1
```

`backlog=1` is a port of backboardd's holding a queued message, and `deadend=1` is the
census's own definition — a message queued, no blocked sender, no waiting thread, and not
in a port set. backboardd is the process that has to present; a port of its that nobody
will ever receive is a plausible reason nothing does. b478 censuses both pids under their
own names so the old line cannot be compared with the new one by accident.

Adding the third census also found a latent bug: `op2_trend` was `[2][16]` and the callers
used slots 0 and 1, so a third census would have written past the end of the array. The
dimension is now `OP2_CENSUS_SLOTS 3` with the callers, because a bound and its callers
have to move together.

Also from the cold boot: the busiest processes were `installd`, `containermanagerd`, `lsd`
and `logd` — none of which appear in b476's list, which had `backboardd` and `mstreamd`
instead. Those four are first-boot container migration and indexing. The reflashed `/var`
put the system back through it.

## b477 boot 2 — warm `/var` changed nothing, and that exonerates the wallpaper

Second boot, same image, no rootfs flash, so `/var` carried forward everything boot 1
wrote (including the cpbitmap). Identical result: `shown=2`, `panel_nz` flat at 1.0%,
photo mean 2, one surface, ten minutes.

But the two boots differ from each other in a way that settles the question:

| boot | SpringBoard threads over the boot | outcome |
|---|---|---|
| b476 (before the flash) | 1 -> 7 -> 10 -> 11 -> 10 | presented 120 times, Home Screen |
| b477 boot 1 (cold /var) | 1 -> 2 -> 8 | never presented; rendered a wallpaper |
| b477 boot 2 (warm /var) | **1, for the whole boot** | never presented |

An asset cannot make a process spawn fewer threads, and the boot that did the wallpaper
work got *further* than the one that had none left to do. So the wallpaper is not what
decides whether the UI arrives. This port's SpringBoard bring-up is flaky — b476 was one
draw from that distribution, and the `/var` reset moved the distribution rather than
breaking anything specific.

The blocking evidence, in both stalled boots: backboardd's port census reads
`backlog=1 deadend=1` where b476 read `backlog=0 deadend=0` — a port of the window server
holding a message no thread will receive. And SpringBoard's last dump shows a single thread
parked in BSD syscall `x16=2` (`fork`) with `pc` inside libdyld, which is the shape the
project recorded as "SpringBoard never got going".

The send-ring dump that names the blocking peer (`OP2 SBREQ ... dstowner=[cfprefsd]` in
b476) only fires when a SpringBoard thread is parked in `x16 == -31`, so it printed nothing
in either stalled boot — the wrong dump for this stall, not a missing instrument.

**Therefore: boot until the UI lands.** `tools/b478-hunt.sh` runs up to N boots and stops on
a measurement — the last timeline line's `panel_nz` fraction above 5% (logo 4/412 = 1.0%,
the b476 home screen 410/412 = 99.5%), or `shown >= 5`. b478 carries the corrected census
labels, the widened wallpaper stat list, and its own relabelled IOLog tags.
