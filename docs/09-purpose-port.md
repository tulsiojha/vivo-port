# 09 — A purposed GPU port for MSM8916

Written 2026-11-28, after b485 produced the first live client. This supersedes
the *sequencing* in `08-gpu-plan.md`; the hardware findings there still stand.

## The purpose, stated so it can fail

**Make CoreAnimation composite into an IOSurface, so the wallpaper renders and
SpringBoard stops dying.**

That is the whole purpose. It is deliberately narrower than "a Metal driver":

- **Not** a general Metal implementation. No compute, no indirect commands, no
  tessellation, no argument buffers, no heaps.
- **Not** AGX compatibility. Apple's driver binaries cannot drive an A3xx; they
  are a probe, not a consumer.
- **Not** a shader compiler, unless the blit path proves it needs one (it
  probably does not — see "Why no shaders" below).

A port with a purpose is allowed to be small. This one is: one textured blit
plus fills, alpha and axis-aligned scaling, into an IOSurface we own.

## The decision that shrinks everything: our ABI, not AGX's

`AGXMetalA8` and `AGXGLDriver` speak a private contract (`getDriverInfo`, 600-byte
device info, `GL/C` contexts). b485 proved we can serve it — and proved it leads
nowhere, because the client is AGX machine code that will emit AGX commands the
A306 cannot execute.

So the plugin we ship is **ours**, and it talks to **our** selectors. We own both
ends of that wire, which means:

- no reverse-engineering to define it,
- no version skew,
- no obligation to implement anything CoreAnimation does not call.

Apple's ABI stays useful for exactly one thing: telling us what CA *asks for*, so
we know which MTL entry points matter.

## The stack we build

    CoreAnimation / backboardd
        │  MTLDevice, MTLCommandQueue, MTLCommandBuffer,
        │  MTLTexture, MTLRenderCommandEncoder, MTLBlitCommandEncoder
        ▼
    OP2Metal.bundle            (userland, ours — "never return nil")
        │  selectors 0x100.. on the accelerator user client
        ▼
    OP2AGXUserClient           (kernel, ours — the KMD ABI)
        │  append + kick + fence
        ▼
    OP2GPU8916 ring / CP       (already works: fences 4/4, rectangles draw)
        │
        ├── RB (3D pipe)       for the blit
        └── MDP5 layer pipes   for scanout and, where cheaper, the blit itself

Note what is absent: Vulkan, Turnip, metal2vulkan, a shader compiler, GMU
firmware. Every one of those exists in the reference port to buy generality
across GPU generations. We have one GPU.

## Why no shaders (probably)

The wallpaper is a full-screen image drawn into a render target. That is a
**textured blit**, and this hardware does it twice over without a shader:

- the **RB** can draw a textured quad with a fixed-function-ish path, and the
  constant/vertex path is already proven (`SS_INDIRECT`, b420);
- the **MDP5 layer pipes** can scale and blend a surface into the scanout, which
  is what the framebuffer already does for the panel.

The composite CA actually needs is "one image over a background", not arbitrary
programmable shading. If a fixed blit turns out to be insufficient, ir3 (Mesa's
compiler, which targets a3xx natively) is the fallback — not AIR translation.

## The ABI (this is the part that must be exact)

All values little-endian, all structs versioned by a leading `version` word.
Selectors live at **0x100 and above** on the existing accelerator user client,
deliberately above AGX's 2/7/9/11 so a probing AGX driver cannot collide with us.

| sel | name | in | out |
|---|---|---|---|
| 0x100 | `GET_INFO` | — | `op2_kmd_info` |
| 0x101 | `ARENA` | — | `op2_kmd_arena` (offset for `clientMemoryForType`) |
| 0x102 | `ALLOC` | `op2_kmd_alloc` | `op2_kmd_bo` |
| 0x103 | `FREE` | `op2_kmd_free` | — |
| 0x104 | `SUBMIT` | `op2_kmd_submit` | `op2_kmd_fence` |
| 0x105 | `WAIT` | `op2_kmd_wait` | `op2_kmd_fence` |
| 0x106 | `SURFACE` | `op2_kmd_surface` | `op2_kmd_surface_out` |

### Why an arena and not per-BO mappings

The GPU SMMU is in **bypass** on this device (measured, b284: both context banks
`SCTLR.M = 0`). There is no IOVA translation, so every buffer the GPU touches must
be **physically contiguous** and its physical address is what goes in a packet.

Handing userland physical addresses per allocation is the obvious design and the
wrong one: it makes every buffer a kernel allocation, every map a page-table
question, and every free a lifetime hazard. Instead:

- the kernel owns **one** contiguous arena at start (default 8 MiB),
- userland maps it once via `clientMemoryForType`, gets a VA,
- userland writes commands and vertex/texture data into it at offsets it manages,
- `SUBMIT{offset,size,fence}` is the only thing that names memory.

One mapping, one lifetime, no per-BO bookkeeping in the hot path. If the arena
runs out, that is a bug in the plugin, not a kernel condition to handle.

### Completion

`SUBMIT` returns a fence id immediately; the kernel stamps it when the CP's write
pointer has passed the submitted range **and** the RB reports idle. `WAIT` blocks
on it with a timeout and returns the CP's last known RPTR on timeout, so a hang
is diagnosable rather than silent.

This reuses the drain discipline already learned the hard way: `CP_WAIT_FOR_IDLE`
is load-bearing, and a batch that drops it draws nothing (b472).

## Phases, each with a test that can fail

### P0 — the ABI exists and is callable (days)

`OP2KMD.h` + selectors 0x100/0x101 implemented for real; 0x102..0x106 present,
logged, and refused with `kIOReturnUnsupported`. A host-side tool calls them.

**Test:** a boot log line per selector, with the arena's physical and virtual
base printed. If `GET_INFO` does not answer with sane values, nothing else can
be trusted.

### P1 — the plugin loads and returns non-nil (weeks)

`OP2Metal.bundle`: `MTLDevice`, one `MTLCommandQueue`, `MTLCommandBuffer`,
`MTLTexture`, and encoders. Encoders **never return nil** — an unencodable pass
gets an encoder whose commit is refused, because the render server caches encoder
methods and a nil poisons it permanently.

**Test:** SpringBoard's wallpaper path stops hitting `CFRelease(NULL)`; the
`SIGDELIV pid=42 sig=5` loop disappears from the log. The screen may still be
wrong — that is P2's job — but the crash must stop.

### P2 — the blit composites (weeks; first visible win)

`MTLRenderCommandEncoder` with one draw: a textured quad into an IOSurface.
Command emission goes through the ring the kernel already drives.

**Test:** the wallpaper is on the glass, and `panel_nz` is a large fraction of
`43056` instead of `456`. That is the measurement that distinguishes "an image
was drawn" from "a flat fill", which the pixel *count* alone cannot do.

### P3 — general compositing (optional)

Multiple layers, alpha, transforms, per-layer clipping. Only worth starting once
P2 holds a wallpaper across a reboot.

## What we deliberately do not build

| not built | why |
|---|---|
| Vulkan / Turnip | no a3xx backend exists; we have one GPU, not a product line |
| metal2vulkan | exists to reuse Turnip across vendors; nothing to reuse here |
| AIR → SPIR-V → NIR | needed only if a fixed blit cannot composite |
| GMU / ZAP firmware | a306 has no GMU; the CP is driven directly |
| AGX compatibility | Apple's binaries cannot execute on A3xx silicon |

## Risks, named

1. **The plugin-loading ABI on iOS 12 is now decoded, but not yet proven live.**
   `docs/11-metal-plugin-contract.md` has the loader instruction by instruction
   out of this device's own Metal binary: it reads `MetalPluginName` and
   `MetalPluginClassName` off the accelerator service, builds
   `/System/Library/Extensions/<name>.bundle`, and calls
   `[[cls alloc] initWithAcceleratorPort:svc]`. What is still untested is whether
   dyld will load a third-party, ad-hoc-signed bundle from the system partition.
   The evidence says yes — the live log already shows
   `cs_invalid_page(...) allowing` for SpringBoard — but evidence is not a test.
   Note also that `NSPrincipalClass` in Apple's own bundle is `AGXPrincipalDevice`,
   and that class **refuses** (`"Attempting to load Metal bundle via
   AGXPrincipalDevice is not supported!"`, returns nil); the device class is the
   one named by `MetalPluginClassName`. Naming the principal class is not enough.
2. **Encoder semantics are cached.** The reference warns the render server caches
   encoder methods; a wrong object identity early can poison a process for its
   whole lifetime. Hence "never nil" as a rule, not a nicety.
3. **Physically contiguous memory.** The arena must be allocated early enough to
   be contiguous. If it is not, every packet address is wrong in a way that looks
   like a GPU hang.
4. **The wallpaper is downstream of all of this.** Until P2 lands, SpringBoard
   will keep dying whenever a wallpaper is configured. The b482clean rootfs (no
   wallpaper) remains the safe state for every non-P2 experiment.
