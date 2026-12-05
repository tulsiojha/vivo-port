# 10 — The plan for GPU acceleration in this port

Consolidates the sequencing of `08-gpu-plan.md` and `09-purpose-port.md` into one
dependency-ordered plan. Evidence lives in those files and in the daily logs; this
file is the one to work from.

Written 2026-11-28, after b485 produced the first live AGX client.

---

## 1. What "GPU acceleration" means here, in four tiers

Vague goals produce vague work. These are the definitions of done, in order, and
each one is observable on the panel or in the log:

| tier | statement | measurement |
|---|---|---|
| **D1** | SpringBoard survives a configured wallpaper | zero `SIGDELIV pid=42 sig=5` in the log |
| **D2** | the wallpaper is actually drawn | `panel_nz` is a large fraction of `43056`, not `456` |
| **D3** | CA composites multiple layers on the GPU | status bar over app over wallpaper, one composed frame |
| **D4** | a third-party app can use Metal | an `MTLDevice` that draws a triangle |

Everything below is sequenced to reach **D1 and D2**. D3/D4 are what the same
plumbing gives you afterwards, and the plan deliberately does not promise them
early — D2 is the milestone that changes what the device *is*.

---

## 2. Where we actually are (measured, not assumed)

### Hardware

| fact | value | source |
|---|---|---|
| GPU | Adreno 306, a3xx | DTB `qcom,kgsl-3d0@01c00000` |
| GPU SMMU | **bypass**, both context banks `SCTLR.M=0` | b284 |
| GMU / ZAP firmware | **none** — a3xx drives RBBM/CP directly | a3xx_hw_init |
| panel | 1242x2208, MDP5 RGB0 pipe, no scaler on that pipe | b474 |
| CPU | 4 cores declared, **2 used** (`cpus=2`), **799 MHz** of 1555 | DTB, machine_routines.c:921, log |

### Kernel: what is proven to work

| capability | state |
|---|---|
| power domain, GCC clocks, identity read | works (stage A) |
| VBIF/RBBM/CP programmed, both CP microcodes loaded and read back | works (stage B) |
| ringbuffer + first submit | works (C2) |
| indirect buffer + flush | works (C3) |
| 3D pipe reachability | works (C3/2c) |
| rectangles drawn into system memory | works (C3/2d) |
| constant path via `SS_INDIRECT` | works (b420) |
| MDP5 scanout of a client surface | works — this is why the home screen composites |

### Kernel: what does not exist

- **No userland-facing API.** `OP2GPU8916` is a self-test harness: ring, IB,
  shaders and targets are all kernel-owned. Nothing outside the kernel can submit.
- **The ring is not even started in normal boots.** `op2_gpu=1` sets only
  `FLAG_ON` (stage A+B). Everything from C2 onward is opt-in:

  ```
  1 ON   2 TUNE  4 VBIF  8 TZ  16 SEC  32 CB
  64 RING  128 IB  256 PIPE  512 STATE  1024 DRAW  2048 POINT  4096 SYSMEM
  ```

  `op2_gpu=6143` = bits 0..12 = every stage. **Any GPU work must set the bits it
  needs**; a boot at `op2_gpu=1` proves nothing about the ring.

### Userland: what is proven

- An `AGXAccelerator` service is published and **reachable**: b485 saw
  `backboardd` open a user client and call selectors 7 (`GL/C`, 16-byte input)
  and 2 (600-byte device info) before closing.
- With a wallpaper configured, SpringBoard still dies in
  `sbf_imageWithIOSurface:scale:orientation:` → `CFRelease(NULL)`, stack
  `…a28→…180→…214→…5d8→…cec→…054→…bd8→…bc4`, `x0=0`.

---

## 3. The architecture we build

```
CoreAnimation / backboardd
    │   MTLDevice · MTLCommandQueue · MTLCommandBuffer
    │   MTLTexture · MTLRenderCommandEncoder · MTLBlitCommandEncoder
    ▼
OP2Metal.bundle                    userland, ours, "never return nil"
    │   selectors 0x100.. (OP2KMD.h)
    ▼
OP2AGXUserClient                   kernel, ours — the KMD ABI
    │   append · kick · fence
    ▼
OP2GPU8916 ring / CP               exists; gated on op2_gpu bits
    ├── RB       the blit / fill
    └── MDP5     scanout, and the cheaper path for a full-screen blit
```

Absent by design: Vulkan, Turnip, metal2vulkan, AIR→SPIR-V→NIR, GMU firmware,
AGX compatibility. Each exists in the reference port to buy generality across GPU
generations; this device has exactly one GPU.

---

## 4. Workstreams and their dependencies

```
W0 iteration speed ────────────────────────────────┐  (parallel, no dependency)
                                                    │
W1 KMD ABI ──► W2 plugin ──► W3 command encoding ──┴──► W4 present ──► D2
                   │                    │
                   └──► D1              └──► W5 memory/surfaces
```

| | workstream | what it delivers | where it lives |
|---|---|---|---|
| **W0** | iteration speed | `cpus=4`, shorter boot, faster logs | cmdline, runner |
| **W1** | KMD ABI | arena, alloc, submit, wait, surface | `OP2KMD.h`, `OP2AGX.cpp`, `OP2GPU8916` |
| **W2** | Metal plugin | device, queue, cmdbuf, encoders, texture | `OP2Metal.bundle` (new) |
| **W3** | command encoding | MTL blit/fill → a3xx packets | new, kernel or plugin-side |
| **W4** | present | the composed image reaches the panel | `OP2Framebuffer`, MDP5 |
| **W5** | memory & surfaces | IOSurface ↔ GPU address, upload, target | `OP2Surface`, `OP2KMD` |

---

## 5. Milestones, each with a test that can fail

### M1 — the ABI is live and callable (W1)

Implement `GET_INFO`, `ARENA`, `ALLOC`, `FREE`, `SUBMIT`, `WAIT`, `SURFACE`.
`GET_INFO` is done. The rest need the ring exposed as a callable API rather than
a set of private methods on `OP2GPU8916` — a refactor, not a rewrite:

- `op2_gpu8916_submit(offset, bytes)` → fence id, called from the user client;
- `op2_gpu8916_wait(fence, timeout_ms)` → status + last RPTR;
- arena allocated contiguous at start, mapped via `clientMemoryForType`.

**Test:** a boot at `op2_gpu=6143` where a caller gets `GET_INFO` with
`FLAG_RING_UP`, submits a no-op range, and the fence completes. **Fails if**
`FLAG_RING_UP` is clear (ring never started), or the fence times out — which must
report RPTR, because a hang without RPTR is undiagnosable.

### M2 — the plugin loads and never returns nil (W2) → **D1**

`OP2Metal.bundle`: `MTLDevice`, one queue, command buffer, texture, encoders.
The rule is absolute: an unencodable pass gets an encoder whose **commit is
refused**, never `nil`, because the render server caches encoder methods and one
nil poisons the process for its lifetime.

**Test:** with a wallpaper configured, the log has **zero**
`SIGDELIV pid=…[SpringBoard] sig=5`. The screen may still be blank — that is M3.
**Fails if** the bundle never loads (entitlements/AMFI), which is the single
largest unknown in this plan.

### M3 — the blit composites (W3, W4, W5) → **D2**  — **CLOSED (b594/b595)**

One draw: a textured quad into an IOSurface. Texture upload from the decoded
image, RB or MDP5 as the engine, MDP5 for scanout.

**Test (corrected in b595 — the original criterion could not work):** the
original wording was "`panel_nz` is a large fraction of `43056` instead of
`456`". That number is the *sentinel*, not the band: `panel_nz` read 49/412 and
`surface_nz` 4992/43056 identically in b590, b592, b593 and b594, while the band
went from 32 px to 1242 px, because the prefill covers the band's rows whatever
colour is drawn into them. See §7.128.

The criterion that does work, and what M3 was measured against:

1. **Extent.** `written x 0..1241 y 0..255` — 317,952 px of the declared
   colour, `untouched 0`, `changed 4096/4096`, on 6/6 reps of two consecutive
   boots (b594, b595). A 1242-px quad into the surface the compositor copies.
2. **Structure, not a flat fill.** The panel shows an all-cyan band
   **480 × 99** at the top with no violet in it — 256/2208 × 854 = 99.0 rows,
   and the full 1242 px downsampling to the full 480. A clipped draw would have
   been 12 columns wide.

### M4 — general compositing (W3, W4) → **D3**

Multiple layers, alpha, axis-aligned scaling, clipping.

**Progress: 4 of 4 rungs — CLOSED at b602.** The order is not the order they are listed in. Scaling in y
went first because it is a constant (`OP2_FB_BAND_ROWS` 256 -> 512, 635,904 px, b596), layers second
because b598 named the field that decides a layer's colour (`c0.z`, the only channel `kIr3FsProbe`
writes), and clipping last because it is the only rung that **removes** pixels — and the record of this
driver answering "why is this draw narrower than I asked" (b590-b594) is three wrong attributions deep.

1. **Scaling (y) — done, b596.** The extent is the geometry's, not a coincidence of 256 landing on 99
   panel rows.
2. **Two layers — done, b599.** One frame, two colours, `ours 317952` + `other 0xffffffff 317952`,
   `untouched 0`, and the second layer is white because arm 255's constant computes to `0x3f800000`. It
   costs **two submissions**: §7.106's per-arm latch allows one texture state per arm, so N layers is N
   submissions — correct, slower. §7.133.
3. **Alpha — done, b601 (§7.135).** The alpha is `c1.x` → `r0.w`, a **different constant file** from the
   colour's `c0.z`, and the blend is gated separately by `gOP2BlendOn`. Layer B at alpha 0.5 over the
   sentinel produced `0xbfd589e6` where the arithmetic predicted `0xbfd588e6`/`0xbfd589e6` — and the
   COUNTS were unchanged from b600. The counts are the extent's witness; the value is the colour's.
4. **Clipping — done, b602 (§7.136).** `GRAS_SC_SCREEN_SCISSOR_TL/BR` (0x2074/0x2075), set to 621 of
   1242 columns on layer B only. `br 0x00ff026c` as computed, and the band partitioned exactly:
   `ours 317952` + `other 158976` + **`untouched 158976`** = 635,904. `untouched` had read 0 on every boot
   since b594 — an absence that is counted is a measurement. The same register b590 blamed for the 32-px
   band is now the lever, which is the only way to tell a field that is read from one that merely exists.

**What M4 closed, and what it did not.** Four levers, each independent and each with its own instrument:
a constant (extent), a tag (identity), a constant in a different file (value), a register (exclusion).
The value survives a change to the clip and the clip survives a change to the value, which is what
"independent" has to mean operationally.

**Not answered: the cost.** Every layer is a submission, because §7.106's per-arm latch allows one texture
state per arm — a frame of N layers is N arms. That is a performance wall, not a correctness one, and the
instrument that would move it is a descriptor block at a **second address** (b436: fetches are cached per
address), not another field.

### M5 — shaders (optional) → **D4**

Only if M3/M4 prove a fixed blit insufficient. `ir3` targets a3xx natively; AIR
translation is not on the table.

**The gate has now been met, narrowly.** M4 closed with four levers and still cannot composite an image,
for a reason that is shader-side rather than state-side: `kIr3SamTex` reads its UV from `c0.x`/`c0.y`, so
every fragment of a quad samples the same texel, and `kIr3FetchVertex` emits no varying (§7.138). What is
needed is **one interpolated value**, not a shader compiler — which keeps this milestone as small as
docs/09 insisted it should be.

### M6 — the client (docs/09's purpose) → **D3 continued**

M3 and M4 built a compositor that nothing calls: CoreAnimation has been asking for a two-layer full-screen
composite every boot, and `commit` answers with a canned fill (§7.137). The corrected order, because the
primitive comes before the plumbing:

1. **M6.1 — a varying.** One UV that changes across the quad, sampling the existing 16x16 page. The
   prediction is countable with buckets that already exist: the page is white for `x < 8` and black for
   `x >= 8`, so a correct UV splits the band at its midpoint into `other 158976` + `zero 158976`.
2. **M6.2 — the descriptor.** Address, dimensions and pitch from the 16x16 toy to a real 1242x2208 surface
   at pitch 5120. One line, once M6.1 works. Flush before sampling (§7.118).
3. **M6.3 — the client's quad.** The render pass descriptor's colour attachment becomes the target,
   `setFragmentTexture:atIndex:` is recorded, and the recorded draw is submitted instead of the canned box.

---

## 6. Decisions already made — do not re-litigate

| decision | why |
|---|---|
| **Our ABI, not AGX's** | AGX clients are AGX machine code; they cannot execute on a3xx. They are a probe, not a consumer. |
| **An arena, not per-BO mappings** | SMMU is in bypass; buffers must be physically contiguous. One mapping, one lifetime, offsets in packets. |
| **Selectors at 0x100+** | Above AGX's 2/7/9/11 so a probing driver cannot collide with us. |
| **Never return nil** | The render server caches encoder methods; nil is permanent poisoning, not a failed frame. |
| **Fixed blit before shaders** | A wallpaper is one textured quad. Shaders are the most expensive thing to get wrong first. |
| **MDP5 for scanout** | Already programmed and proven; the panel is not the problem. |

---

## 7. Risks, each with its mitigation

| risk | severity | mitigation |
|---|---|---|
| **iOS 12 plugin loading** may require entitlements we cannot mint | high — blocks M2 | Test with a minimal bundle first; AMFI is stubbed on this kernel. If it fails, fall back to intercepting the existing AGX path. |
| Encoder caching poisons a process | high | "never nil" as an invariant, checked in code review of the plugin. |
| Arena not physically contiguous | medium | Allocate early, at start, before fragmentation; verify with a fill-and-scan test. |
| Ring never starts because of flags | low, but silent | M1's test asserts `FLAG_RING_UP` explicitly rather than inferring success. |
| Boot time (~10–12 min) taxes every experiment | medium | W0: `cpus=4` is staged and free; measure before/after. |
| The wallpaper kills SpringBoard until M3 | known | b482clean rootfs (no wallpaper) is the safe state for every non-M2/M3 experiment. |

---

## 8. The next three actions

*Rewritten 2026-12-05. The previous list — flash `b486`, the M1 refactor, the M2 skeleton — was written
before any of those had happened, and by b602 all three were long done. A list of next actions that outlives
its actions is the same defect as a diagnostic that outlives its question (§7.116): the next reader cannot
tell a plan from a record.*

1. **M6.1 — the varying.** Derive four encodings from `ref/` first (the VS varying output register and its
   `SP_VS_OUT_REG`, the matching `SP_FS_IN_REG`, `STRIDE_IN_VPC` with the interpolator setup, and the ir3
   form that reads a varying in a fragment shader). Then one boot: the band, the 16x16 page, a UV that runs
   0 -> 1 across the quad. Prediction in §7.138 — split at the midpoint, `other 158976` + `zero 158976`.
2. **M6.2 — the descriptor.** Address, dimensions, pitch to a real surface. One line, after M6.1.
3. **M6.3 — the client's quad.** The pass descriptor's attachment as target, `setFragmentTexture:atIndex:`
   recorded, the recorded draw submitted instead of the canned box (§7.137).

---

## Appendix — file inventory

| file | role | state |
|---|---|---|
| `OP2GPU8916.cpp/.h` | a3xx bring-up, ring, probes | works; needs a submit/wait seam |
| `OP2AGX.cpp/.h` | accelerator user client, AGX probe + our ABI | `GET_INFO` live, rest refused |
| `OP2KMD.h` | the plugin↔kernel contract | defined |
| `OP2Framebuffer.cpp` | MDP5 scanout, accelerator publication | works |
| `OP2Surface.cpp` | IOSurface management | works |
| `OP2Metal.bundle` | the Metal plugin | **does not exist** |
| `docs/09-purpose-port.md` | purpose, ABI rationale | current |
| `docs/08-gpu-plan.md` | hardware findings, M0 evidence | current |
