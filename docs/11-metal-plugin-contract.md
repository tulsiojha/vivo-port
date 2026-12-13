# The Metal plugin contract, decoded from this device's own binaries

> ## Latest status (through b674, 2026-12-13)
>
> **This file is the forensic record. It is not the roadmap.** For the current
> roadmap and the consolidated stage table, read
> [`08-gpu-plan.md`](08-gpu-plan.md) first.
>
> Nothing here is deleted when it is superseded. A retracted conclusion is kept
> with its retraction attached, because the reason a plausible reading was wrong
> is usually more useful than the reading that replaced it.
>
> **Where the GPU work stands:**
>
> | stage | state | evidence |
> |---|---|---|
> | hardware init, firmware load, ring, fences | verified | early bring-up, Stage B |
> | controlled 64 × 64 draw | verified | §7.219, b670 |
> | fragment program selectable per draw | verified | §7.221, b671 |
> | synthetic texture, constant UV | verified | §7.222, b672 |
> | per-fragment coordinate | **negative** | §7.223–§7.224, b673 / b674 |
> | per-fragment varying (`ldlv`) | not achieved | §7.166–§7.175 |
> | wallpaper, CoreAnimation, Metal apps | not implemented | — |
>
> **The live conclusion:** the fragment coordinate is in **no probed GPR**.
> `r0 ≈ 1.0` (b639), and `r1`, `r2`, `r3` read zero / constant (b674). With
> `COORD_MASK` = 15 on the band's own stream and `HLSQ_CONTROL_1` reporting its
> register ids landed, the fault is the coordinate's **generation**, not the
> register id. b675 attacks that.
>
> **Two section numbers are cited by the rest of the repository:** §7 is the
> evidence index (one numbered entry per experiment), and §7.220–§7.224 are the
> b671–b674 results. Section numbers are stable — do not renumber to tidy up.

Everything below was read out of `out/ios12-root/System/Library/Caches/com.apple.dyld/dyld_shared_cache_arm64`
with `tools/dsc_dis.py` and the class walker in this note. No part of it is
inferred from Apple documentation, from another device, or from a macOS build.

Image bases in that cache:

| image | base |
|---|---|
| `/System/Library/Frameworks/Metal.framework/Metal` | `0x182fa6000` |
| `/System/Library/Frameworks/QuartzCore.framework/QuartzCore` | `0x1852c7000` |
| `/System/Library/PrivateFrameworks/SpringBoardFoundation.framework/SpringBoardFoundation` | `0x193295000` |
| `/System/Library/Extensions/AGXMetalA8.bundle/AGXMetalA8` | `0x1a1687000` |

`LC_*` note: the cache's `__DATA` pointers are chained-fixup encoded. The
target is the low 36 bits (`v & 0xFFFFFFFFF`); the high bits are chain
metadata. Reading them raw gives plausible-looking garbage.

---

## 1. How Metal finds and instantiates a driver

`+[MTLIOAccelDevice registerDevices]` at `0x182fd8684`:

```
IOMasterPort(...)                                   // logs "IOMasterPort failed %x"
IOServiceMatching("IOAcceleratorES")                // NOT "AGXAccelerator"
IOServiceGetMatchingServices(...)                   // logs "... failed %x"
while (svc = IOIteratorNext(iter))
        [self registerService:svc]
```

`+[MTLIOAccelDevice registerService:]` at `0x182fd84d4` — the whole contract,
in order:

```
name  = IORegistryEntryCreateCFProperty(svc, CFSTR("MetalPluginName"), 0, 0)
if (!name) return
if (CFGetTypeID(name) != CFStringGetTypeID()) return
path  = [@"/System/Library/Extensions" stringByAppendingPathComponent:name]
path  = [path stringByAppendingString:@".bundle"]
bundle = [NSBundle bundleWithPath:path]
if (!bundle) return
cn    = IORegistryEntryCreateCFProperty(svc, CFSTR("MetalPluginClassName"), 0, 0)
cls   = cn ? [bundle classNamed:cn] : nil
if (!cls) cls = [bundle principalClass]          // THIS is the one that loads
if (![cls isSubclassOfClass:[MTLIOAccelDevice class]]) return   // 0x182fd8628
dev   = [[cls alloc] initWithAcceleratorPort:svc]   // svc is an io_service_t
if (dev) MTLAddDevice(dev)
[dev release]
```

### The guard is `MTLIOAccelDevice`, not `NSObject`

This note previously recorded that guard as `isSubclassOfClass:[NSObject class]`,
and that one wrong word cost a boot. The instructions at `0x182fd8600`–`0x182fd8628`
are:

```
182fd8600  adrp x8, 0x1b858c000
182fd8604  ldr  x0, [x8, #0xf48]     ; the class to compare against, from a GOT slot
182fd8608  adrp x8, 0x1addd4000
182fd860c  add  x1, x8, #0xba        ; "class"
182fd8610  bl   0x1800b7520          ; [<that class> class]
182fd8614  mov  x2, x0
182fd8618  adrp x8, 0x1ade13000
182fd861c  add  x1, x8, #0x3b8       ; "isSubclassOfClass:"
182fd8620  mov  x0, x22              ; x22 = the class taken from the bundle
182fd8624  bl   0x1800b7520
182fd8628  cbz  w0, 0x182fd866c      ; NO -> return. No alloc, no init.
```

The GOT slot `0x1b858c000+0xf48` holds `0x201ba7cf198`; masked with
`& 0xFFFFFFFFF` that is `0x1ba7cf198`, a class object whose `class_ro_t` name is
`MTLIOAccelDevice` and whose superclass chain is
`MTLIOAccelDevice -> _MTLDevice -> NSObject`. So the guard is:

```c
if (![cls isSubclassOfClass:[MTLIOAccelDevice class]]) return;
```

`NSObject` is the *ancestor* the chain happens to end at, which is presumably
how the wrong reading got written down. A plain `NSObject` subclass satisfies
"is some kind of object" and fails this test, and that is precisely b486: bundle
loaded, `+load` completed, both protocols found, `-initWithAcceleratorPort:`
never called. See §7.2.

`MTLIOAccelDevice` has 38 methods (`method_list_t` at `0x1b138ff08`), including
`-initWithAcceleratorPort:` (`@20@0:8I16`, IMP `0x182fd8a0c`) and `-registryID`
(`0x182fd8eac`). Its initialiser is worth reading because it defines what a
plugin gets for free:

```
[super init]
svc = 0x182f9b1ac(port, @"Metal")        ; IOServiceOpen(port, task, type=1, &conn)
                                         ;   then IOConnectCallMethod(conn, 7, {name[16]})
                                         ;   then IOConnectCallMethod(conn, 2, ..., 600 B out)
alloc/init two resource lists            ; initWithResourceListCapacity: 0x400 and 0x100
```

That is the same ABI `AGXGLDriver` already drives on this port (`sel 7 in=16`,
`sel 2 out=600`), which is why inheriting `MTLIOAccelDevice` is a real option
and not a hopeful one.

The four CFString constants it uses are `__cfstring` structs at
`0x1b137c850`, `0x1b137c870`, `0x1b137c890`, `0x1b137c8b0`; their `cstr`
fields (at +0x10) point at `0x1830382bd` = `MetalPluginName`,
`0x1830382cd` = `/System/Library/Extensions`, `0x1830382e8` = `.bundle`,
`0x1830382f0` = `MetalPluginClassName`. Lengths 15 / 26 / 7 / 20 match.

Three consequences that are easy to get wrong:

1. **The initialiser is `-initWithAcceleratorPort:` and the argument is the
   accelerator SERVICE, not an `io_connect_t`.** The plugin opens its own user
   client. `-new` and `-init` are never called.
2. **`NSPrincipalClass` is what actually gets used.** `-[NSBundle classNamed:]`
   does not load a bundle; `-principalClass` does. Set both.
3. **`IOAcceleratorES`, not `AGXAccelerator`.** `registerDevices` matches on the
   base class name; our nub happens to be an `IOAcceleratorES` subclass, which
   is why b485's client open happened at all.

## 2. What `MTLAddDevice` requires

`0x182fd9fc4`:

```
if (![newDevice conformsToProtocol:@protocol(MTLDevice)])     __assert_rtn("MTLAddDevice", 582)
if (![newDevice conformsToProtocol:@protocol(MTLDeviceSPI)])  __assert_rtn("MTLAddDevice", 583)
[newDevice initLimits]
... lock, append to _deviceArray ...
```

Both asserts end in `brk #0x1`. `MTLDeviceSPI` is a private protocol with no
public header; add it by name at load time with
`objc_getProtocol("MTLDeviceSPI")` + `class_addProtocol`. A device that cannot
satisfy both must return nil from its initialiser rather than let the assert
fire — a refusal is a log line, an assert is a dead render server.

## 3. What Apple's own driver looks like

`AGXMetalA8`'s `__objc_classlist` (`0x1b60cb2c0`, 33 classes):

```
AGXPrincipalDevice      size 8        NSObject
AGXA8Device             size 54505    MTLIOAccelDevice -> _MTLDevice -> NSObject
AGXA8CommandQueue                     MTLIOAccelCommandQueue -> _MTLCommandQueue
AGXA8CommandBuffer                    MTLIOAccelCommandBuffer -> _MTLCommandBuffer
AGXA8RenderContext                    MTLIOAccelRenderCommandEncoder -> ...
AGXA8Texture                          AGXTexture -> MTLIOAccelTexture -> MTLIOAccelResource
AGXA8Buffer                           AGXBuffer -> MTLIOAccelBuffer -> MTLIOAccelResource
```

So the principal class is a **factory of size 8** and the real device is a
subclass of `MTLIOAccelDevice`, which already implements most of `MTLDevice`
over an IOAccelerator connection. That is the natural base for our device —
but it also means inheriting AGX's ioctl ABI, which is the thing this port
deliberately does not implement. See §5 for why that trade may be worth taking
later.

### `AGXPrincipalDevice` is not a factory — it refuses

`AGXPrincipalDevice` has **one** instance method and **no ivars**. Its IMP at
`0x1a16ecf34` logs

```
"Attempting to load Metal bundle via AGXPrincipalDevice is not supported!\n"
```

and returns `nil` (`mov x0, #0x0` at `0x1a16ecf70`). The real initialiser is
`AGXA8Device`'s, at `0x1a16ecf80`, which opens with `objc_msgSendSuper2` on
`initWithAcceleratorPort:` and then reads `deviceRef` / `sharedRef`.

Two consequences:

- **b485 named the refusing class.** It published
  `MetalPluginClassName = AGXPrincipalDevice`, so Metal's loader found that
  class, called the one method it has, and got nil. That is the fourth
  deliberate refusal in this story and it explains the last loose end in
  b485's log: `AGXMetalA8` was loaded and registered as a bootstrap service
  (`com.apple.AGXMetalA8`, a new pid per SpringBoard restart) but never opened
  a user client.
- **`NSPrincipalClass` in the bundle's Info.plist is not the device class.**
  It is whatever the vendor chose to put there; for AGX it is a class that
  exists only to say no. The device class is named by the accelerator's
  `MetalPluginClassName` property. Ours sets both to `OP2MetalDevice`, so
  either route reaches a class that actually works.

If the AGX probe path is ever revisited, `MetalPluginClassName` must be
`AGXA8Device`.


## 4. The wallpaper path is Metal, and it names its requirements

`sbf_imageWithIOSurface:scale:orientation:` — SpringBoardFoundation
`0x1932f8828` onwards:

```
desc  = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:w:h:mipmapped:]
[desc setUsage:4]                                  // MTLTextureUsageShaderRead
tex   = [device newTextureWithDescriptor:desc iosurface:surface plane:0]
opts  = @{ ... : ... }                             // one key
r     = [CARenderer rendererWithMTLTexture:tex options:opts]
[r setLayer:layer]
[r setBounds:CGRectZero]
[CATransaction flush]
[r beginFrameAtTime:0 timeStamp:0]
[r render]
[r endFrame]
```

There is no GL fallback in this function. `newTextureWithDescriptor:iosurface:plane:`
is the single call that must succeed for the wallpaper to exist, and the
`CFRelease(NULL)` crash happens downstream of it returning nil.

## 5. What QuartzCore's Metal backend demands

Source path baked into the binary:
`/BuildRoot/.../QuartzCore-701.14/LayerKit/ogl/ogl-metal.mm`.

Failure strings, in the order a render hits them:

| string | address | meaning |
|---|---|---|
| `Failed to create MTLCommandQueue` | `0x1854e8869` | `newCommandQueue` returned nil |
| `Unable to create MTLTexture for destination IOSurface` | `0x1854e87dc` | the surface texture failed |
| `quartzcore_bundle != nil` | `0x1854e8927` | bundle lookup |
| `metallib_path != nil` | `0x1854e8940` | resource lookup in QuartzCore.framework |
| `Failed to load Metal library: %@` | `0x1854e8955` | `newLibraryWithFile:` failed |
| `Metal render pipeline failed to compile: %s` | `0x1854e6abc` | `newRenderPipelineStateWithDescriptor:error:` |
| `pipe_state && "cannot have null pipeline state"` | `0x1854e69fa` | **hard assert** |
| `s->vertex && "no vertex shader!"` / `s->fragment && ...` | `0x1854e697a` / `0x1854e69b2` | **hard asserts** |

The library is `QuartzCore.framework/default.metallib` (684,519 bytes, present
in the rootfs). Its 62 entry points:

```
clear_vert  std_vert0..3  yuv_vert1..3  lines_vert  points_vert
upsample_vert  downsample_blur_vert  asg_vert
path_cubic_vert  path_rect_vert  path_stroke_line_vert  path_stroke_curve_vert
path_stroke_miter_join_vert  path_stroke_round_join_vert  path_blit_vert
clear_frag  upsample_frag  downsample_4_frag  downsample_6_frag
asg_frag  asg_75_frag  asg_50_frag  downsample_blur_2_frag  downsample_blur_4_frag
narrow_blur_7..27_frag  linear_blur_frag
axial_shading_frag  radial_shading_frag  radial_complex_shading_frag  conic_shading_frag
p3_clamp  home_affordance_base  edr_scale  harmony
display_overdrive_lut_gen  display_overdrive_linearize  display_overdrive_srgb_sampler
path_cubic_frag  path_rect_frag  path_stroke_line_frag  path_stroke_curve_frag
path_stroke_miter_join_frag  path_stroke_round_join_frag  path_clear_frag
path_blit_frag  path_blit_frag_eo
ca_uber_vertex_lp0  ca_uber_vertex_lp1
ca_uber_fragment_lp0_cp0_fo0  ca_uber_fragment_lp0_cp1_fo0
ca_uber_fragment_lp0_cp0_fo1  ca_uber_fragment_lp0_cp1_fo1
```

**The consequence worth stating plainly:** the AIR inside that `.metallib` is
never executed by us. Our device receives `newLibraryWithFile:` and decides
what a library is; it receives `newRenderPipelineStateWithDescriptor:` and
decides what a pipeline is. The *names* above are the whole interface we need
to honour, and `ca_uber_*` + `std_vert*` cover the composite path. Compiling
AIR is one possible implementation; recognising the function name and
substituting our own ir3 shader is another, and is the one that does not
require an LLVM-to-ir3 backend.

Two rules follow from the asserts:

- **Return non-nil for every `new*` and `*WithDescriptor:` method.** CA asserts
  on nil pipeline states, nil vertex functions and nil fragment functions.
- **A stub that returns nil is therefore not safe** past the first boot. The
  instrumented build is for finding out what is asked; the functional build
  has to answer.

## 6. Delivering a plugin without a 3 GB flash per iteration

The path is absolute and there is no hook to redirect it, so the bundle must
exist at `/System/Library/Extensions/OP2Metal.bundle` in the root filesystem:

```
tools/op2metal/build.sh           -> out/op2metal/OP2Metal.bundle  (arm64 MH_BUNDLE, ad-hoc signed)
tools/op2metal/install-rootfs.sh  -> mounts out/ios12-root.hfs, copies it in, unmounts
tools/flash-system-robust.sh      -> 3.0 GB, ~185 s, with stall detection
tools/b488-run.sh                 -> flashes boot + system, captures, greps
```

There is no in-band path: the loader's path is absolute, so the bundle has to be
in the root filesystem, and every plugin change costs a system flash. Two
consequences:

- **`install-rootfs.sh` leaves the volume mounted**, and every runner refuses to
  start while `out/ios12-root.hfs` is mounted (fastboot reads raw bytes, so a
  mounted volume's writes may still be in flight). `diskutil unmount
  /Volumes/root` first, or the run exits before flashing anything.
- **A flash with stdout on a file is blind.** fastboot's stdio is
  block-buffered, so the log sits at **zero bytes** for the entire transfer and
  a stall looks exactly like a slow link. b488 lost 23 minutes to this before
  the alarm fired. A good flash of this image takes 184 s and prints an OKAY
  every ~5 s, so the reference is measurable. `flash-system-robust.sh` runs
  fastboot under `script(1)` to get a pty (which makes the progress lines flush
  as written), watches the log's *size*, and treats 120 s without growth as a
  stall, then retries with the sparse chunk halved (150M → 8M).

Build notes that cost a cycle each:

- `-bundle`, not `-dynamiclib`. A dylib is shared-cache eligible by default and
  the linker refuses `-undefined dynamic_lookup` for those.
- No framework is linked. Every symbol resolves from the host, so the bundle
  cannot fail on a stub the 2018 runtime does not export.
- `kIOMasterPortDefault` and `IOMasterPort` are both marked unavailable in a
  current SDK; pass `MACH_PORT_NULL` instead.
- `codesign -s -` is enough: the live log already shows
  `cs_invalid_page(...) ... allowing` for SpringBoard, so AMFI is permitting
  pages that fail validation.

## 7. How to read the log

The plugin's only channel is `OP2_KMD_LOG` (selector `0x107`), printed by the
kernel as `OP2 METAL: ...`. `NSLog` goes to the unified log, which a serial
console cannot see.

| log line | what it proves |
|---|---|
| `OP2 METAL: plugin loaded (pid N name)` | the bundle was found AND dlopen'd |
| `OP2 METAL: protocol MTLDevice -> found` | Metal's protocol table was reachable |
| `OP2 METAL: -initWithAcceleratorPort:0x…` | the loader accepted our class |
| `OP2 METAL:   device ready, MTLDevice=1 MTLDeviceSPI=1` | MTLAddDevice's asserts will pass |
| `OP2 METAL:   REFUSING device` | conformance missing; we chose nil over `brk` |
| `OP2 METAL: CALL   OP2MetalDevice <sel>` | what CoreAnimation actually asks for |

Absent `plugin loaded` means one of: bundle not on the device, plist not
parsed, `NSPrincipalClass` wrong, or dyld refused the image — four different
defects that need four different fixes, which is why the line exists.

## 7.1 What b486 actually produced

```
OP2 FB: metal=2: published AGXAccelerator naming OP2Metal/OP2MetalDevice
OP2 METAL: plugin loaded (pid 46 backboardd)
OP2 METAL: protocol MTLDevice -> found
OP2 METAL: protocol MTLDeviceSPI -> found
OP2 METAL: conforms MTLDevice=1 MTLDeviceSPI=1
OP2 METAL: MTLIOAccelDevice -> found
OP2 METAL: +load done
OP2 METAL: CALL   OP2MetalDevice bundleForClass
```

That is the whole of it — seven lines, one selector, and **no
`-initWithAcceleratorPort:`**. So the plugin mechanism works (a third-party,
ad-hoc-signed bundle loads out of `/System/Library/Extensions` and its `+load`
runs), and the failure is one step later.

**Correction to the first reading of this log.** This note originally concluded
that the loader had found no class at all, on the grounds that `[[cls alloc]
initWithAcceleratorPort:svc]` at `0x182fd862c` is only reached when `cls` is
non-nil. That inference was sound but the premise underneath it was not: `cls`
can be perfectly non-nil and still never reach `alloc`, because the guard at
`0x182fd8628` sits between them. `b486`'s `OP2MetalDevice` was an `NSObject`
subclass, the guard wants an `MTLIOAccelDevice` subclass, and the function
returned one instruction before the alloc. See §1 and §7.2.

The one selector b486 sent is `bundleForClass` — **no colon**, a different
string from `bundleForClass:` (Foundation `0x181a89731` vs `0x181a89721`). It is
a hook Foundation consults while working out which bundle a class belongs to,
and the instrumentation stub answered it with nil. That is worth fixing on its
own merits, but it was not what stopped the boot.

Two things b486 did *not* show, and they matter as much as what it did:

- No crash and no backboardd exit. The system carried on: backboardd created a
  1242x2208 BGRA IOSurface and swapped. A plugin that fails to produce a device
  is invisible to the rest of the system, which is why the log has to say so.
- `SIGDELIV` is still 49. The wallpaper kills SpringBoard exactly as before, so
  nothing about the crash has been explained away.


## 7.2 What b488 changes, and why the plugin no longer declares its own class

The device class cannot be written as `@interface OP2MetalDevice : NSObject`
and it cannot be written as `: MTLIOAccelDevice` either, because no SDK ships a
header for `MTLIOAccelDevice`. So it is created at runtime, in `+load`, before
anything asks for it:

```objc
Class base = NSClassFromString(@"MTLIOAccelDevice");
Class dev  = objc_allocateClassPair(base, "OP2MetalDevice", 0);
class_addMethod(dev, sel_registerName("initWithAcceleratorPort:"),
                (IMP)op2_device_init, "@@:I");
objc_registerClassPair(dev);
```

Three consequences worth stating, because each one is a way to get this wrong:

1. **The static class must not exist.** If the image still defined
   `OP2MetalDevice` as an `NSObject` subclass, `NSClassFromString` would return
   that one, `objc_allocateClassPair` would be skipped, and the boot would
   repeat b486. `build.sh` now asserts the *absence* of
   `_OBJC_CLASS_$_OP2MetalDevice` for exactly this reason.
2. **`+load` has to run before the lookup**, and the evidence says it does:
   b486's log shows `+load` completing and the class lookup happening after it.
   The bundle is dlopen'd by the loader, not by us.
3. **metal=2 is the right boot arg.** With no `MetalPluginClassName` published,
   the loader skips `-[NSBundle classNamed:]` — which confirms a class belongs
   to a bundle by comparing its image, and a runtime-created class has no image
   — and goes to `-[NSBundle principalClass]`, which is a plain
   `NSClassFromString` after CFBundle has loaded the executable.

`-initWithAcceleratorPort:` is installed as an IMP that calls through to
`MTLIOAccelDevice`'s implementation and reports what came back, because "super
returned nil" and "super was never called" are the two outcomes the boot exists
to tell apart. It is marked `ns_returns_retained` to match `init`'s +1
convention: the loader releases the result at `0x182fd8664`.

If the base class returns nil, the plugin returns nil and says so. It does not
substitute a half-built object: `MTLAddDevice` would then assert about
protocols on something with no accelerator connection behind it, and the crash
would blame the plugin for a failure that belongs to the ioctl ABI.


## 7.3 What b488 produced: the guard passes, the base class declines

b488 flashed both images and booted with `metal=2`. The whole chain ran:

```
OP2 FB: metal=2: published AGXAccelerator naming OP2Metal/(principalClass)
OP2 METAL: plugin loaded (pid 46 backboardd)
OP2 METAL: base class MTLIOAccelDevice -> found
OP2 METAL: protocol MTLDevice -> found
OP2 METAL: protocol MTLDeviceSPI -> found
OP2 METAL: created OP2MetalDevice (MTLIOAccelDevice subclass), MTLDevice=1 MTLDeviceSPI=1
OP2 METAL: guard isSubclassOfClass:MTLIOAccelDevice -> 1
OP2 METAL: +load done, device class ready
OP2 METAL: -initWithAcceleratorPort:0x7503
OP2 METAL:   super = MTLIOAccelDevice
OP2 METAL:   [super initWithAcceleratorPort:] -> NIL
OP2 METAL:   REFUSING device: base class returned nil
OP2 METAL: probe: bundle found
OP2 METAL: probe: infoDictionary 15 key(s)
OP2 METAL: probe: NSPrincipalClass = OP2MetalDevice
OP2 METAL: probe: classNamed: -> nil
OP2 METAL: probe: principalClass -> OP2MetalDevice
OP2 METAL: probe: done
```

Four things this settles, each of which was previously an assumption:

1. **The guard passes (`-> 1`).** A runtime `MTLIOAccelDevice` subclass is
   accepted. The §1 correction is confirmed against the running system, not
   just the disassembly.
2. **`-initWithAcceleratorPort:` is called**, with the accelerator service
   (`0x7503`). b486's blocker is gone; the loader now reaches `alloc`/`init`.
3. **`principalClass -> OP2MetalDevice` and `classNamed: -> nil`.** Both were
   predicted in §7.2 and both are exactly right: `classNamed:` filters by image
   and a runtime class has none, while `principalClass` is a plain
   `NSClassFromString`. **`metal=2` is not a workaround, it is the only path
   that can work for a runtime-created class.**
4. **The base class declines.** `MTLIOAccelDevice`'s initialiser returns nil, so
   the plugin refuses rather than hand `MTLAddDevice` an object with no
   accelerator behind it. That refusal is why there is no crash and no
   `MTLAddDevice` assert.

The ABI did run — the kernel log names it:

```
OP2 AGX: user client opened (type=1)
OP2 AGX: user client opened (type=1)
OP2 AGX: backboardd sel 7 in=16 out=0
OP2 AGX:  in len=16 6174654d 0000006c ...      <- "Metal"
OP2 AGX: backboardd sel 2 in=0 out=600
OP2 AGX: user client closed
```

`0x6174654d` is `Meta` little-endian and `0x6c` is `l`, so the owner name went
across correctly. `sel 2`'s 600-byte reply was delivered.

**Where it stops.** `MTLIOAccelDevice`'s initialiser makes two opens: type=1
(helper `0x182f9b1ac`, which is the one that ran) and then **type=2** (helper
`0x182f9bb54`, `IOServiceOpen(port, task, 2, &conn)`). The log contains **no
`type=2` open**, and the kernel prints the real type, so helper 2 was never
reached — helper 1 returned NULL first. Its NULL return is at `0x182f9b298`,
taken only when `IOConnectCallStructMethod(conn, 2, …)` returns non-zero
(`cbz w0` at `0x182f9b28c`), even though the kernel answered that call with
`kIOReturnSuccess`.

That gap — kernel says success, driver treats it as failure — is the open
question, and the first-occurrence-only selector log cannot resolve it: it
records each selector once, so a second call to the same selector with
different arguments is invisible, and the return code was never logged. b489
adds an ordered trace of the first 96 calls with their `rc`, plus a line for
every `newUserClient` request with its type, and rebuilds only the boot image.

Also worth noting: `SIGDELIV` fell from 49 (b486) to **4**, and
`OP2 FB: now showing surface 2` means the UI came up. A plugin that refuses
cleanly is invisible to the rest of the system, which is the intended
behaviour — but it also means the wallpaper crash has not yet been touched.

## 7.4 b489: the 600-byte reply carries a SYMBOL NAME, and that is the wall

b489 added an ordered trace of the first 96 accelerator calls with their return
codes, plus a line for every `newUserClient` request with its type. It settles
the b488 contradiction, and the answer is not what the disassembly of
`-initWithAcceleratorPort:` alone suggested.

Every traced call, across 116 calls and many processes:

```
OP2 AGX: T1 backboardd sel=7 in=16 out=0    rc=0x0
OP2 AGX: T2 backboardd sel=2 in=0 out=600   rc=0x0
OP2 AGX: T3 backboardd sel=7 in=16 out=0    rc=0x0
OP2 AGX: T4 backboardd sel=2 in=0 out=600   rc=0x0
```

and every `newUserClient` request is `type=1` — **no `type=2` open exists at
all**, so helper `0x182f9bb54` is never reached. Both ioctls return
`kIOReturnSuccess`. So helper 1 was failing *after* them, in code the earlier
reading had not walked.

That code is at `0x182f9b398`:

```
182f9b39c  add  x1, x8, #0x18                   ; x1 = reply + 0x18
182f9b3a0  orr  x0, xzr, #0xfffffffffffffffd    ; -3 = RTLD_SELF
182f9b3a4  bl   0x180919a08                     ; _dlsym  (verified by symbol)
182f9b3ac  cbz  x0, 0x182f9b290                 ; NULL -> release(dev), return NULL
```

`0x180919a08` resolves to **`_dlsym`** at image base `0x180915000` (walked
`LC_SYMTAB`, 919 symbols, nearest `n_value`). So the initialiser does:

```c
p = dlsym(RTLD_SELF, (const char *)(reply + 0x18));
if (p == NULL) { release(dev); return nil; }
```

**The 600-byte reply is not a struct of numbers — it contains a symbol name at
offset 0x18, and the driver resolves it in its own image at runtime.** Our reply
is all zeros, so the name is `""`, `dlsym` returns NULL, and the initialiser
returns nil before ever issuing `sel 0` (output 0x30) or `sel 5` (output 0x18),
which sit immediately after at `0x182f9b3d0` and `0x182f9b3f8`.

This changes the assessment of the inherit-`MTLIOAccelDevice` plan. To make
`[super initWithAcceleratorPort:]` succeed we would have to answer selector 2
with a reply that names a symbol present in Metal.framework, and then satisfy
`sel 0` and `sel 5` — that is Apple's AGX kext ABI, which we do not have and
cannot read from a device that never shipped it. It is not a field or two.

The other route stays open and is much cheaper: **do not call super's
initialiser at all.** The class is still an `MTLIOAccelDevice` subclass, so the
guard at `0x182fd8628` passes; the object simply has no accelerator connection
behind it, and the methods that need one are stubbed. That is rung F1 of §8,
and it needs no AGX ABI at all.

Measured side effects, for the record: SpringBoard still exits 27 times and
`SIGDELIV` is 28 in b489. A refused device is invisible to the rest of the
system, so the wallpaper crash is exactly where it was.

## 7.5 b490: the stub route, and the two inherited methods it stands on

b489's conclusion is that `[super initWithAcceleratorPort:]` cannot succeed
without Apple's AGX kext ABI, so b490 stops calling it. The class is still an
`MTLIOAccelDevice` subclass — the guard at `0x182fd8628` only asks about the
class, not about what the instance can do — and `-initWithAcceleratorPort:` is
replaced by an IMP that sends `init` instead.

Two questions had to be answered before that was safe, and both were answered
by reading the code rather than by trying it:

**1. Is `[super init]` safe with no accelerator connection?** `init` resolves
up from `MTLIOAccelDevice` (which does not implement it) to `_MTLDevice -init`
at `0x182fc76c0`. Read end to end, it does:

```
0x182fc76c4  objc_msgSendSuper(&super, "init")
0x182fc76d8  dispatch_queue_create("Device serial queue")
0x182fc7704  [<libraryBuilder class> initialize]      (a fresh object)
0x182fc7820  getenv("MTL_DUMP_LIBRARIES_TO_DIRECTORY")
0x182fc7874  [self startCollectingPipelineDescriptors]
```

No accelerator state, no `deviceRef`, no connection. It is safe. Note it sends
`[self startCollectingPipelineDescriptors]`, so a subclass that stubs `self`
aggressively could still break inside `init`.

**2. Is `_MTLDevice -initLimits` safe?** `MTLAddDevice` sends it immediately
after the two protocol asserts, so a crash there is a dead render server with
no explanation. At `0x182fc8b5c` it is a long chain of `csel`/`fcsel` — a pure
switch on `[self featureProfile]`. `-featureProfile` is **not** implemented by
either base class; it is the vendor's job (`AGXA8Device` `0x1a16ee5b8`), so on
our class it reaches `+resolveInstanceMethod:` and returns 0. The
`cmp x0, #0` branch of `initLimits` sets a complete, non-zero limit set
(`0x1f`, `0x3c`, `0xfff8`, `0x60`, …), so 0 is a valid answer rather than a
degenerate one.

### Which methods must be overridden, and which fall through

This distinction decides the whole design, and it is easy to get wrong in the
optimistic direction: **a method a base class already implements never reaches
`+resolveInstanceMethod:`**, so those need hand-written overrides.

Implemented by the base classes (need the connection → must be overridden):

| selector | implemented by |
|---|---|
| `newCommandQueueWithDescriptor:` | `MTLIOAccelDevice` `0x182fd9708` |
| `newEvent`, `newFence` | `MTLIOAccelDevice` |
| `newIndirectCommandBufferWithDescriptor:maxCommandCount:options:` | `MTLIOAccelDevice` |
| `maxBufferLength` | `MTLIOAccelDevice` `0x182fd9d5c` |

Not implemented anywhere in Metal.framework — these are the vendor's:

| selector | `AGXA8Device` |
|---|---|
| `newBufferWithLength:options:` | `0x1a16ef12c` |
| `newTextureWithDescriptor:` | `0x1a16ef470` |
| `newSamplerStateWithDescriptor:` | `0x1a16ef8dc` |
| `newDepthStencilStateWithDescriptor:` | `0x1a16ee5d4` |
| `newRenderPipelineStateWithDescriptor:error:` | `0x1a16eff7c` |
| `featureProfile` | `0x1a16ee5b8` |

The second table is the useful one: **it is the list of methods a Metal driver
for this part must eventually implement**, and it was obtained by asking what
the vendor class has that the generic layer does not.

`_MTLDevice -newCommandQueue` (`0x182fc9994`) is a tail call to
`newCommandQueueWithDescriptor:` with a default descriptor, and
`newCommandQueueWithMaxCommandBufferCount:` builds one too, so overriding the
descriptor variant covers all three spellings.

### The stub answers with a type encoding, not a guess

Each unanswered selector is installed with the **real encoding from the
`MTLDeviceSPI`/`MTLDevice` protocols** (`protocol_getMethodDescription`), which
are already on the class because `MTLAddDevice` asserts conformance to both.
The log line therefore carries the signature:

```
OP2 METAL: MISS O newTextureWithDescriptor: types=@@:@@ -> dummy
OP2 METAL: MISS V setLabel: types=v@:@ -> 0
```

That makes the b490 log usable as the contract for F2 and F4 directly, rather
than as a list of names to look up afterwards.

Object-returning stubs return a dummy **at +1**. Under ARC a plain
`return [[X alloc] init]` from an `id`-returning function is autoreleased, and
handing a +0 object to a `new*` caller that releases it is an over-release — a
crash inside the render server, which would be indistinguishable from the stub
being wrong.

### Where the trace will stop, read off §5's table

§5 lists QuartzCore's failure strings in the order a render hits them. Matching
them against the stub set predicts the b490 log before it exists, and — more
usefully — says which line means "the stub is working" and which means "the
stub is the problem":

| §5 string | what answers it now | expected |
|---|---|---|
| `Failed to create MTLCommandQueue` | our `newCommandQueueWithDescriptor:` override | must **not** appear |
| `Unable to create MTLTexture for destination IOSurface` | `newTextureWithDescriptor:iosurface:plane:` → vendor method → dummy | must **not** appear |
| `Failed to load Metal library: %@` | `_MTLDevice -newLibraryWithFile:error:` — **implemented by the base, not stubbed** | may appear |
| `Metal render pipeline failed to compile: %s` | `newRenderPipelineStateWithDescriptor:error:` → dummy | may appear, harmlessly |
| `cannot have null pipeline state` | — | must **not** appear |

The library row is the one to watch. `newLibraryWithFile:error:` is on
`_MTLDevice` (`0x182fc7aac`), so it is *not* covered by the resolver and runs
for real; if it returns nil without an accelerator behind it, QuartzCore logs
`Failed to load Metal library` and gives up before the pipeline stage. That
would still be a useful log — it names the next single override — but it would
not be the full sequence F1 is asking for.

### What b490 produced: the device is accepted, and the system dies

The mechanism works, and that is the result worth having:

```
guard isSubclassOfClass:MTLIOAccelDevice -> 1
-initWithAcceleratorPort:0x9a07 (stub route, super init only)
  super = MTLIOAccelDevice
  [super init] -> non-nil
  device ready, MTLDevice=1 MTLDeviceSPI=1
CALL   dev featureProfile
CALL   dev maxBufferLength
CALL   dev newCommandQueueWithDescriptor:
MISS O setLabel: types=@@: -> dummy
CALL   dummy setLabel:
MISS O device types=@@: -> dummy
CALL   dummy device
USER_FATAL_ABORT: pid=46[backboardd] pc=0x1aca0be6c far=0x0 esr=0x92000005
```

`MTLAddDevice` accepts a device that has no accelerator connection behind it.
71 backboardd starts produced 71 devices and 71 identical crashes, so this is
deterministic, not a race.

**But the display never comes up**: `now showing surface` is 0, against 1 in
b489, and there is no `booted to homescreen`. That is the important finding,
and it is not a bug in the stub:

> **A registered device is worse than a refused one.** CoreAnimation abandons
> the path that works the moment it has a device to use, so a half-built
> driver does not degrade gracefully — it takes the display down with it.

### Where it dies, and why the location was not guessed

`pc = 0x1aca0be6c`, and the image base is not in the log. It was recovered by
searching the shared cache for the faulting instruction bytes
(`60 16 41 f9 | 08 00 40 f9 | 08 31 40 f9`, i.e. `ldr x0,[x19,#0x228]` /
`ldr x8,[x0]` / `ldr x8,[x8,#0x…]`): two hits, the first at `0x18530be68`, and
`0x1aca0be6c - 0x18530be6c` gives a slide of `0x27700000`. That lands in
**QuartzCore.framework** at `+0x44e6c`. Symbols there are `<redacted>`, so the
offset is the identifier.

The code, with the one name that could be resolved:

```
18530bde8  bl   0x182fd9e28        ; _MTLCreateSystemDefaultDevice
18530bdf0  cbz  x0, <bail>         ; NULL-checked -- and it was NON-NIL
18530bdf4  w21=1 ; x3=1 ; x2=0 ; x1=0 ; x4=0
18530be08  bl   0x1853c5818        ; f(device, nil, 0, 1, nil) -> NULL
18530be0c  str  x0, [x19, #0x228]  ; stored WITHOUT a check
18530be68  ldr  x0, [x19, #0x228]
18530be6c  ldr  x8, [x0]           ; x0 == NULL -> data abort, far=0
```

`esr = 0x92000005` is a translation fault at level 1 and `far = 0`. So QuartzCore
obtains the device, calls exactly one device-based factory, and dereferences the
result without checking it. **The only device factories still running for real
at that point were the six library ones**, which is what b491 stubs.

Note the shape of the trap for the next reader: `0x1853c5818` is *not* a stub
in our plugin, so no `MISS` line appears — the trace stops one call before the
crash and the missing call is invisible from the plugin's side.

### b491: stubbing the library factories changed nothing, and that named the bug

The first hypothesis was that the NULL came from a library factory, because
those were the only device factories still running for real. b491 stubbed all
six (`newDefaultLibrary`, `newLibraryWithFile:error:`, `newLibraryWithURL:error:`,
`newLibraryWithData:error:`, `newLibraryWithSource:options:error:`,
`newDefaultLibraryWithBundle:error:`) and the trace was **byte-for-byte
identical** — same five calls, same crash, 71 more times. So the NULL is not a
library.

The function that returns NULL is QuartzCore `+0xFE818`, and disassembling it
identifies it immediately: it contains `newCommandQueue`, `setLabel:` and
`device`, which is exactly the trace we had been reading.

```
1853c592c  "newCommandQueue"   x0 = x23 (the device)
1853c5934  bl objc_msgSend                 ; queue = [device newCommandQueue]
1853c593c  str x0, [x8, #0x28]             ; keep the queue
1853c5944  "setLabel:"
1853c5960  "device"                        ; x0 = [queue device]
1853c5964  bl objc_msgSend
1853c5968  cmp x0, x23                     ; *** compare with the device ***
1853c5974  cbz w0, <error path>            ; mismatch -> return NULL
```

**QuartzCore asks the queue for its device and compares the pointer with the
device it created the queue from.** A stub that answers `-device` with a fresh
dummy fails that comparison, the function returns NULL, and the caller
dereferences it unchecked.

So `-device` is the one selector where "answer with a dummy" is the wrong
answer — it has to answer with the object that was asked for. `MTLCommandQueue`,
`MTLCommandBuffer` and `MTLResource` all declare it, so a single
`-[OP2MetalDummy device]` returning the published device covers every dummy
that will ever be handed out. b492 does exactly that.

The general lesson is worth keeping: a stub is not "anything non-nil", it is
"the same object for every question about identity". Anywhere the framework
does `a == b` or `[a device] == b`, a fresh dummy is a wrong answer that looks
like a correct one.

### b492: the sequence, and the second class of wrong answer

With `-device` fixed the trace runs past the queue and reaches the real render
path. It is stable across processes, so this is CoreAnimation's bring-up
sequence for the compositor, in order:

| # | call | answered by |
|---|---|---|
| 1 | `[device featureProfile]` | override → 0 |
| 2 | `[device maxBufferLength]` | override → 256 MB |
| 3 | `[device newCommandQueueWithDescriptor:]` | override → dummy |
| 4 | `[queue setLabel:]` | resolver |
| 5 | `[queue device]` | **dummy → the device** (the b490 fix) |
| 6 | `[device newLibraryWithFile:error:]` | override → dummy |
| 7 | `[queue setGPUPriority:]` | resolver |
| 8 | `[library newFunctionWithName:constantValues:error:]` | resolver |
| 9 | `[device newTextureWithDescriptor:iosurface:plane:]` | override → dummy |
| 10 | `[texture pixelFormat]` | **must be a number** |
| 11 | `[texture width]` | **must be a number** |
| 12 | `[texture height]` | **must be a number** |

Note call 9: `types=@40@0:8@16^{__IOSurface=}24Q32`. That is the IOSurface CA
wants composited into, handed over at the first point in the sequence where it
is visible — the address rung F3 has to turn into a physical page.

Then backboardd died again, but for a completely different reason:

```
validateMTLPixelFormat:174: failed assertion
  `pixelFormat (4301506624) is not a valid MTLPixelFormat.'
```

`4301506624` is `0x100604000` — a pointer. `-pixelFormat` had fallen through to
the `"@@:"` default and returned a dummy **object** where an enum was expected.

**That is the second class of wrong answer, and it is systematic.** The type
encoding was being looked up only in `MTLDevice`/`MTLDeviceSPI`, so every
selector declared on `MTLTexture`, `MTLLibrary`, `MTLCommandQueue` and the rest
was treated as object-returning. A stub that answers a getter with a pointer
does not fail at the call site; it fails much later, in a validation routine
that reports the pointer as if it were a bad enum value.

Two fixes, both in b493: search every relevant Metal protocol for the encoding,
and give the dummy the numbers it is asked for — `pixelFormat`, `width`,
`height`, `length` — with legal defaults (`80` = `MTLPixelFormatBGRA8Unorm`,
not `0`, which is `MTLPixelFormatInvalid`), filled from the descriptor the
texture was created with.

### b493: the trace reaches the draw, and stops at the one answer that is memory

Both fixes landed, and the pixelFormat assert is gone: the failure moved from
`sig=6` (an assertion, in a validation routine) to `sig=11` (a fault), which
is the signature of the stub now being wrong in a *different* way rather than
being wrong about the same thing.

The sequence is stable and much longer than b492's — this is CoreAnimation's
compositor bring-up, in order, with the receiver named where the log can tell
it apart:

| # | call | answered by |
|---|---|---|
| 1 | `[device featureProfile]` | override → 0 |
| 2 | `[device maxBufferLength]` | override → 256 MB |
| 3 | `[device newCommandQueueWithDescriptor:]` | override → dummy |
| 4 | `[queue setLabel:]` | resolver, **`v24@0:8@16`** (b492 saw `@@:`) |
| 5 | `[queue device]` | dummy → **the device** |
| 6 | `[device newLibraryWithFile:error:]` | override → dummy |
| 7 | `[library setGPUPriority:]` | resolver |
| 8 | `[device newTextureWithDescriptor:iosurface:plane:]` | override → dummy |
| 9 | `[device newTextureWithDescriptor:]` | override → dummy |
| 10 | `[texture storageMode]` | resolver, `Q16@0:8` → 0 |
| 11 | `[library newFunctionWithName:constantValues:error:]` | resolver → dummy |
| 12 | `newRenderPipelineStateWithDescriptor:error:` | resolver → dummy |
| 13 | `[queue commandBuffer]` | resolver → dummy |
| 14 | `[cb enqueue]` | resolver |
| 15 | `[cb fragmentRenderCommandEncoderWithDescriptor:]` | resolver → dummy |
| 16 | `[cb addCompletedHandler:]` | resolver, `v24@0:8@?16` |
| 17 | `[cb renderCommandEncoderWithDescriptor:]` | resolver → dummy |
| 18 | `setVertexBuffer:offset:atIndex:` | resolver, `v40@0:8@16Q24Q32` |
| 19 | `setFragmentBuffer:offset:atIndex:` | resolver, same |
| 20 | `setVertexBufferOffset:atIndex:` | resolver, `v32@0:8Q16Q24` |
| 21 | `setFragmentBufferOffset:atIndex:` | resolver, same |
| 22 | `drawIndexedPrimitives:indexCount:indexType:indexBuffer:indexBufferOffset:` | resolver, `v56@0:8Q16Q24Q32@40Q48` |
| 23 | `setViewport:` | resolver, `v64@0:8{?=dddddd}16` |
| 24 | `[device newBufferWithLength:options:]` | resolver → dummy |
| 25 | `[buffer contents]` | resolver, `^v16@0:8` → **0** |

Then, immediately:

```
USER_FATAL_ABORT: pid=46[backboardd] pc=0x1d3a5ae04 far=0x0 esr=0x92000045
REGS: x0=0x0 x1=0x104000f40 x2=0x20 x3=0x20 ...
```

`esr = 0x92000045` is a **write**, level 1, and `x2 = 0x20`: the caller wrote 32
bytes to the NULL that `-contents` returned. Note `-contents` is typed `^v`, so
the resolver classified it as a scalar and answered 0 — the *opposite* mistake
to b492's, where an enum was answered with a pointer. Both come from the same
error: **treating every selector as a question about identity.**

`-contents` is not an identity question. It is memory the framework writes
*through*, and no value short of real writable memory is correct.

The log also explains a call that is missing rather than present: there is no
`MISS` line for `newBufferWithBytes:length:options:` because `_MTLDevice`
implements it as `newBufferWithLength:` followed by a `memcpy` into
`-contents` — which is exactly calls 24 and 25. So overriding `contents` fixes
both spellings, and the missing MISS line is not a missing call.

Two more facts worth keeping from this trace:

- **The draw is indexed.** `drawIndexedPrimitives:` arrives with an index
  buffer, so the display list needs the index bytes, not just a vertex count.
- **`setRenderPipelineState:` never appears**, and neither does
  `presentDrawable:`. The encoder is a dummy, so nothing associates the
  pipeline with the draw — the trace gives the shape of the work, not a
  validated render.

### b494: the display list, and the first boot where a registered device keeps the display

Rung F2 landed with the `contents` fix, and the result is the first boot in
which a registered Metal device does **not** take the display down:

```
plugin loaded:  56      device ready: 56     refused: 0    null-assert: 0
backboardd USER_FATAL_ABORT: 0            <-- b490/b492/b493 all had one per start
SpringBoard USER_BREAKPOINT: 31           <-- CoreFoundation +0x2e04
now showing:    1                          <-- b490/b492/b493 all had 0
booted to homescreen: 0
```

> **Read `booted to homescreen: 0` as an instrument that has never produced a value,
> not as a measurement of zero.** It has never fired in any of the 723 logs in `out/`,
> and the string is not in the kernel source. The home screen *was* reached — seen on
> the panel — before the GPU work, and during GPU boots the panel is showing this
> port's own test output. Full check and both directions it rules out: **§7.26**.

The 25-call bring-up sequence now completes instead of dying at `contents`, and
CoreAnimation renders its content into the dummy device. `backboardd` no longer
crashes at all; the only trap left is SpringBoard's, at the same
`_CFRelease(NULL)` site as the pre-existing wallpaper defect (`_CFRelease`'s
`brk #1` is at CoreFoundation `+0x2e04`, and it is reached immediately after
`commitAndWaitUntilSubmitted` returns).

**The wallpaper trap is not caused by the plugin.** It is the same defect the
`b482clean` revert works around, it happens with no Metal device at all, and no
Metal call appears between `commitAndWaitUntilSubmitted` and the trap — so the
NULL is built inside QuartzCore/SpringBoardFoundation, not handed back by a
stub. What the plugin changes is only that the rest of the system survives it.

`logd` also dies (7–21 times per boot, `pc` in a NULL deref, `far=0`) in every
one of b492/b493/b494, including the boot with no backboardd crash. It is
pre-existing and unrelated to the plugin; it is worth one line here only so
that a later reader does not mistake it for a regression.

#### The display list itself (F2's deliverable)

What CoreAnimation asked for, with the arguments the trace now carries:

| what | value |
|---|---|
| shaders | `ca_uber_vertex_lp0`, `ca_uber_fragment_lp0_cp0_fo0`, `ca_uber_fragment_lp0_cp0_fo1`, `downsample_4_frag` |
| vertex buffer | one 262144-byte buffer, offsets 0…1024; the first quad reads `0.00 162.00 0.00 1.00 / 0.00 162.00 0.00 1.00` |
| draws | `drawIndexedPrimitives` type=3 (triangle), count=6, itype=0 (UInt16), off=384/640/1024 |
| indices | `0 1 2 2 3 0` and `0 1 3 3 2 0` — two triangles per quad |
| viewport | `0,0 1242x2208 z 0..1` for the composite, `0,0 162x162` for the tile |
| scissor | `{?=QQQQ}`, set per encoder |
| textures | `newTextureWithDescriptor:iosurface:plane:` 1242x2208 **surface=0x100a33370**, plus two 162x162 scratch textures with no surface |
| samplers | `newSamplerStateWithDescriptor:` |
| commit | `commitAndWaitUntilSubmitted` (SPI), not `commit` |

Two of those are new information and both matter for F4:

- **The composite target is the IOSurface CA was handed** (`surface=0x100a33370`,
  `pf=80` BGRA8, 1242x2208), which is the surface the kernel logs as
  `create id 2 1242x2208 fmt 0x42475241 bpe 4 bpr 5120 size 11304960`. Naming
  that surface is what rung F3 needs, and the two logs already agree on it.
- **The vertex data is real geometry, in floats, in one buffer.** A quad is 6
  indices and 4 vertices of 16 bytes; the tile pass reads its vertices from the
  same buffer at a different offset. That is small enough to hand to the CP
  directly (F4) rather than to emulate.

### b495: the surface has a name and a physical address (F3)

The composite surface is now identified on both sides of the boundary, which
is the whole of rung F3:

```
OP2 METAL:   texture pf=80 1242x2208 surface=0x100f37540 id=2 plane=0
OP2 SURF: backboardd phys id 2 0x959ff000 +0xac8000 bpr 5120 contig 1 below4g 1 scanout 0
```

Read as a set of independent checks, all of which pass:

- `+0xac8000` is `11304960` = `1280 * 4 * 2208`, i.e. the whole allocation is
  one contiguous run, and `bpr 5120` matches the `create` line's own stride.
- `below4g 1`: the GPU's addresses are 32-bit, so a surface above 4 GB would be
  unreachable however contiguous it is.
- `id=2` on the plugin side is `IOSurfaceGetID` of the pointer CA handed over.
  The lookup is dynamic (`dlsym(RTLD_DEFAULT, "IOSurfaceGetID")`) and the
  `NOT FOUND` line never appeared, so IOSurface.framework is there and the
  pointer→id bridge works. **That bridge is what F4 needs**: userspace holds a
  pointer, the kernel holds an allocation, and the id is the only name both can
  say.

**One correction to F3's test, and it matters for F4.** The test in §8 was
written as "the logged phys matches the address the framebuffer is scanning
out". It does not, and cannot: **no surface reports `scanout 1` in 880 s of
capture.** Every surface CA creates is offscreen — the wallpaper's 1242x2208
composite, and a stream of 256x1 / 162x162 / 194x237 scratch surfaces. So the
`scanout` field is answering a narrower question than its name suggests, and
F4's target is the composite surface (id 2).

**b497 then showed that the conclusion drawn from that — "the panel is fed by
the CPU path, so nothing we render can be seen" — was wrong.** The line

```
OP2 FB: now showing surface 2 (swap target 2)
```

was present in b495 and b496 all along. Surface 2 **is** what the display
presents; `scanout 0` only says its physical address is not the one
`op2_fb_last_direct_phys` recorded, i.e. it is not the direct-scanout buffer.
The two fields answer different questions, and the decisive evidence is not a
flag at all: **a fill written into surface 2 by the GPU appeared on the panel as
a blue horizontal line.** `scanout` has only ever held one value in this project,
which is exactly the state the measurement rules warn about — a field with one
observed value is unexercised, and reading a meaning into it is a guess. The
`scanout` field stays in the line because the day a surface reports 1, that is
the surface a real compositor has to render into.

Nothing regressed: 57 devices, 0 refused, 0 null-assert, `now showing 1`,
25 SpringBoard traps at CoreFoundation +0x2e04 — the same state as b494.

### b496: `ring=1` in the log, and no ring

b496 was F4a's first attempt: fill 64 KB of opaque red into surface id 2 from
`-commit`, with `op2_gpu=65` (probe + the C2 ring). The plugin reached the
kernel — the selector was right, the surface id was right, the phys lookup
worked in b495 — and the answer was:

```
OP2 KMD: fill id 2 off 0 words 0/2048 pat 0xff0000ff -> ok 0 fences 0/4 wrong 0 first 0x00000000 phys 0x0 0 us
OP2 METAL: F4: fill 0 -> kr 0xe00002bc
```

while the boot line itself said

```
OP2 GPU8916: op2_gpu=0x41 (probe=1 tune=0 vbif=0 tz=0 sec=0 cb=0 ring=1 ...)
OP2 GPU8916: stage B complete
```

and **there was no `OP2 GPU8916 C2:` line at all** — not the ring's, not a
refusal. Three defects, all on the kernel side, none in the fill:

**1. The guard had no `else`.** `ringStart()` was called from inside
`if (fFlags & OP2_GPU_FLAG_TZ)`, so a boot that asked for RING without TZ never
called it, and nothing printed a reason. The log's `ring=1` described a request,
not a fact. This is the same shape as the §-level rule "a guard with no `else`
cannot tell you it did not fire" — here it cost the whole boot, because the one
line that would have said "not asked" was the line that was missing.

**2. The precondition was unobtainable.** `ringStart()` refused unless
`gOP2TZ.cbRan`, and only `op2_gpu8916_read_cb()` sets that, and that only runs
under TZ + SEC + CB. So even called, it would have refused: satisfying the ring
required three flags that have nothing to do with wanting a ring. **A
precondition that is a measurement must be obtainable by whoever needs it.**
`ensureBypass()` now performs the measurement on demand — `probe_tz()`,
`sec_setup()` (which needs `gOP2TZ.ran` first), the SMMU's own clocks, then
`read_cb()` — and both callers use it. The clocks are not optional: without them
the context-bank read resets the SoC (b283 stopped mid-line exactly there).
The verdict itself is not new: b455/b456 measured
`both GPU contexts are in BYPASS` on this device.

**3. `gOP2C2.ran` was set before the ring existed.** It was `ringStart()`'s
first statement, ahead of the precondition and ahead of `IOMallocContiguous`. So
`getInfo()->ringUp` and `fillSurface()`'s gate both read true for a ring that did
not exist, and the next submit would have dereferenced a NULL `fRingVirt` — a
latent kernel NULL write, not merely a misleading number. `ran` is now set at the
one point where it is true: after `CP_RB_BASE`, `CP_RB_CNTL` and `CP_RB_WPTR`
name the ring. **"Programmed" and "proved" are different questions**: `ran`
answers the first, the four fences answer the second, and conflating them is how
a refused ring reports itself as up.

Two smaller corrections came with it. `fillSurface()` returned `false` at six
places with no log line, which is why the plugin's `kr 0xe00002bc` was the only
symptom; every early return now names its cause and its numbers. And the fill
started lazily from the submit rather than from the boot flag, since a submit is
the moment the ring is actually needed — with `ran` as the single authority, so a
ring that failed its own proof still gets a fill reported on its own terms
instead of inheriting a verdict about two other packets.

### b497: the ring starts from `op2_gpu=65` alone, and the GPU's pixels reach the panel

Two things were wrong with b496 and both are now measured, not argued. First the
ring:

```
OP2 GPU8916: op2_gpu=0x41 (probe=1 tune=0 vbif=0 tz=0 sec=0 cb=0 ring=1 ...)
OP2 GPU8916 C2: measuring the context banks on demand (the TZ flags did not ask for it)
OP2 GPU8916: SMMU secure config restored for both GPU contexts
OP2 GPU8916: CB0 gfx3d_user SCTLR=0x30000000 M=0 TTBR0=0x00000000
OP2 GPU8916: CB1 gfx3d_priv SCTLR=0x30000000 M=0 TTBR0=0x00000000
OP2 GPU8916 C2: ring PROGRAMMED (0x91b50000 65536 B) - a submit is safe from here
OP2 GPU8916 C2: ME unhalt 0x50000002 -> 0x00000000 (halted=0)
OP2 GPU8916 C2: scratch=0xc0ffee01 exec=1 | mem cached=0xbeef5678 uncached=0xbeef5678
OP2 GPU8916 C2: scratch AND memory both landed - the ringbuffer path works end to end
```

The ring now stands on the one flag that asks for it. `ensureBypass()` ran the
measurement nobody else had asked for, found both banks at `SCTLR.M = 0`, and
the ME executed a scratch write **and** a memory write — the discriminator that
separates "the CP fetches" from "the CP runs".

Then the fill, and this is the part that closes F4a's sentence:

```
OP2 SURF: backboardd phys id 2 0x978a2000 +0xac8000 bpr 5120 contig 1 below4g 1 scanout 0
OP2 KMD: fill id 2 off 0 words 2048/2048 pat 0xff0000ff -> ok 1 fences 1/4 wrong 0 first 0xff0000ff phys 0x978a2000 500051 us
OP2 KMD: fill id 2 off 8192 words 2048/2048 pat 0xff0000ff -> ok 1 fences 0/4 wrong 2048 first 0x00000000
OP2 KMD: fill id 2 off 16384 words 0/2048 ... -> ok 0
OP2 FB: now showing surface 2 (swap target 2)
```

**`wrong 0 first 0xff0000ff` is the claim**: the CP wrote 8192 bytes into the
composite surface at `0x978a2000`, and the kernel read every one of them back
through its own mapping and found the pattern. And the panel agreed — a blue
horizontal line appeared at the top of the screen, which is the first pixel this
port has ever produced with the GPU.

The colour is worth recording because it corrects a comment rather than a
measurement. `0xFF0000FF` is a 32-bit word, so little-endian memory holds
`FF 00 00 FF` — **B=0xFF, G=0, R=0, A=0xFF, i.e. blue.** The source comment said
"BGRA: B=00 G=00 R=FF" and predicted red, which reads the word in the wrong byte
order. The surface format is `0x42475241` = `'BGRA'`, so the byte order is not in
doubt; the comment was.

**What the numbers also expose, and it took two more boots to name.** Only one
chunk of eight landed in b497, and the first reading — "2048 single-word writes
cost 500 ms, so the waits are too short" — was wrong. b498 fixed the waits and
came back **worse**: 30 plugin loads, 113 traps, `RPTR=27008 WPTR=37061` on a
16384-dword ring. The pointers had left the ring, and the cause was in
`fillSurface`:

```c
w = op2_c3_fence(ring, start + w, ...)      /* w was RELATIVE */
```

`op2_c3_fence(ring, w, …)` takes an **index** into `ring` and returns the next
index, so after the first call `w` held an absolute index and the second call
added `start` again. With `start == 0` that is correct by accident — which is
exactly why chunk 0 landed and nothing else, and why the failure looked like a
timeout. With `start == 6156` the third fence was written at `6156 + 18459 =
24615`, i.e. 32 KB past the end of a 64 KB ring, and the published WPTR became
30777. Every later append was then refused as ring-full, and SpringBoard
crash-looped.

**The rate was never measured.** 500 ms per chunk was measured *through* that
bug: the WPTR was bogus, so the CP was chasing a pointer far outside the ring
and the wait timed out. b499, with one absolute cursor from the first packet to
the WPTR publish, measured **256 words in 0.3–13 ms** — three orders of
magnitude cheaper. A measurement taken through a defect reports the defect, and
this one was reported as a hardware limit.

The waits are still worth fixing on their own terms — a constant poll for a
variable amount of work is wrong whatever the rate — so `op2_fill_drain()`
(wait for `RPTR == WPTR`, bounded by the outstanding dwords) and a fence wait
proportional to `words` both stay. But the fix that mattered was the cursor,
plus two guards that make the next occurrence self-announcing: `if (at !=
start + need)` refuses to submit and prints the mismatch, and `fences < 4` now
prints the four dwords actually read against the prefill value, so "never
written" and "written with the wrong value" can no longer be confused.

b499 then produced the clean line:

```
8 x  fill id 2 off <n> words 256/256 pat 0xff0000ff -> ok 1 fences 4/4 wrong 0 first 0xff0000ff
OP2 METAL: F4: 8/8 fills, 32 fences, 0 wrong of 2048 dwords
```

with **1** plugin load, 4 traps, 0 ring-full, 0 drain timeouts, 0 cursor
mismatches — every chunk that did not start at ring offset 0 included.

A third failure in the same boot is worth noting because it was mine, not the
driver's: the system partition was flashed with `SKIP_ROOTFS=1` on the reasoning
that the plugin bundle was unchanged, after an earlier aborted sparse flash had
written only 1 of 21 chunks. `cat_idlookup returned (2)` ×70, `cannot mount
root`, no SpringBoard — a wasted boot. **An aborted sparse system flash corrupts
the partition, not just the USB endpoint**, so `SKIP_ROOTFS=1` is only safe when
the previous full flash completed.

## 7.8 b500: the draw wedges the CP, and two instruments were lying

F4a was a fill. A fill has no geometry, no pitch and no target size, so it would
work identically with the render backend dead. F4b-1 therefore pointed the draw
stream that has run since b420 at surface 2: same stream, same state, two inputs
moved — `tgtPhys` became the surface's physical address, and `gOP2C3Geom` became
a 64×64 box **at the surface's `bytesPerRow`** (5120 B = 1280 px a row).

It ran, and it wedged the GPU:

```
OP2 GPU8916 F4b: draw id 2 phys 0xb1261000 1242x2208 pitch 5120 box 64
    -> ok 0 fences 3/4 changed 0/4096 box r0-0 c0-0 outside 0 (nz 1920/1920) first 0xff0000ff 485129 us
OP2 GPU8916 F4: CP did not catch up within 128 ms (RPTR=6464 WPTR=7163)   x29
OP2 KMD: fill id 3 ... -> ok 1 fences 0/4 wrong 256                        (every later submit)
9 plugin loads, 0 "booted to homescreen"
```

> Same instrument as above, same caveat: **§7.26**. Zero here is not a statement about
> the device. The GPU boots displace the home screen because they own the scanout.

`RPTR=6464` does not move across twenty-nine consecutive drains while `WPTR`
advances: the CP is parked, not slow. F0/F1/F2 landed and F3 — the fence behind
`CP_WAIT_FOR_IDLE` — never did, which is the stream's own signature for "the
pipe is holding work that never completes".

The likely cause is the target description disagreeing with itself. `FBDIM` said
the buffer is 64 px wide; `BUF_INFO` said each row is 1280 px from the next. Those
two answer "where does row 1 begin" differently, and the RB's bin walk is built
on both. b501 removes the disagreement rather than arguing about it: `kGeom64`
unchanged (pitch 256 B = 64 px, the description the pipe has drawn with since
b420) with only the address moved to the surface. The RB then writes the
surface's first 16 KB contiguously.

Two instrument defects in the same boot, both of the class this project keeps
re-learning:

- **One word, two meanings, adjacent lines.** The kernel printed `-> ok 0` for
  `landed == 4` and `OP2 KMD` printed `-> ok 1` for the function's return value,
  on the same submission. A reader could not tell which was which. The kernel
  line now says `fences` only.
- **`fences 3/4` was reported as a verdict on a CONSTANT 300 ms wait.** b424 had
  already paid for exactly this — the panel draw needed 2.6 s and was called dead
  at 300 ms. The wait now scales with `box*box/8` ms, and when the count is short
  the line prints the four dwords, `RPTR`/`WPTR`, `CP_HW_FAULT`,
  `RBBM_INT_0_STATUS` and `CP_ME_CNTL`. `RPTR` is what separates "still running"
  from "stopped for ever", and in b500 that distinction was visible only in the
  *next process's* log — after the crash.

A third defect was in the runner and it cost nothing because it fired before the
flash: the preflight checked the **kernel** image for a **plugin** string
(`the 3D pipe wrote %u/%u dwords`) and reported MISSING. Preflight greps the
binary; a string that lives in the other binary is a false negative by
construction, which is the same mistake as a FORMAT string in a `SHOW` filter.

## 7.9 b501/b502: the draw hangs, and b500/b501 never tested the surface

b501 repeated b500 with a coherent target description — `kGeom64`, pitch 256 B,
only the address moved to the surface — and produced the same `fences 3/4`. Its
own diagnostic is what made the failure readable, and it is the line b500 should
have had:

```
OP2 GPU8916 F4b: fences 3/4, want 0x50000020..0x50000023,
    have 0x50000020 0x50000021 0x50000022 0xdeadbeef (prefill 0xdeadbeef)
    RPTR=6383 WPTR=6383 start=6245 w=138 fault=0x00000000 int0=0x00000000 me=0x00000000
```

F0/F1/F2 landed; F3, the fence behind `CP_WAIT_FOR_IDLE`, never did; no fault;
the CP unhalted. The CP executed the draw and then blocked waiting for a pipe
that never went idle. The stream is **138 dwords**, not the 768 that b476
budgeted, and `w` had never been printed before.

**RPTR is a fetch pointer, not a retirement pointer.** At the draw's own wait
RPTR equalled WPTR while F3 was missing, and 135 drain timeouts later it read
6464 — further on, with the CP still stopped. So RPTR says how far the CP has
*read*, which is why the four fence dwords are the verdict and RPTR is only
corroboration. b500 read the reverse and spent a boot on a throughput theory.

### The control, and why it was the only way to attribute anything

`changed 0` is produced by two different faults: the draw is wrong, or the
memory hangs the RB. b500 and b501 could not tell them apart, so neither could
say anything about surface 2.

b502 therefore draws **the same stream into a 16 KB page the driver allocates**
and prefills with `0xcdcdcdcd` — memory the 3D pipe has written into since b382
— *before* touching the surface, and skips the surface draw unless the control
retires:

```
OP2 GPU8916 F4b: control into the driver's own page 0xaf10a000: fences 3/4
    changed 0/4096 outside 0 first 0xcdcdcdcd (prefill 0xcdcdcdcd)
OP2 GPU8916 F4b: NO SURFACE VERDICT -- the control draw did not retire (3/4
    fences) into memory this driver owns and the pipe has written before, so
    the draw itself is what hangs and surface 2 was never tested
```

**The draw is what hangs.** Same fences, same `start=6245 w=138`, at an address
the driver owns. So b500's and b501's `changed 0` is not evidence about surface
2 at all, and F4b-1's original hypothesis — that the surface's address or pitch
was the problem — is falsified. The control cost one 64×64 draw and turned two
uninterpretable boots into one attributable result.

The rule, and it is the same one as b496's: **a measurement that two different
faults produce identically needs a control that differs in exactly the variable
under test.** Here that variable was the memory, so the control had to own its
memory — drawing into the surface twice would have varied nothing.

b502's other numbers: 8/8 F4a fills still land (32/32 fences, 0 wrong) — the
fill path is unaffected by any of this — 40 control draws ran, 0 retired, and
SpringBoard crash-looped 41 times because a wedged pipe takes the display with
it. That cost is expected until the draw works, and it is why the draw runs last.

### What b503 bisects

With the fault located in the draw, the next split is the vertex data. With
`A306_D4_VS_FETCH` on, the SP takes x and y from the buffer through
`VFD_DECODE`; a misconfigured decode yields positions that are not the floats
that were written, and a rasteriser handed NaN or an out-of-range position is
the classic way to hang a pipe without faulting it. With it off the position
comes from `c0`, a constant written since b325, and the VFD is out of the
question. Every dependent field moves with the switch (`A306_VS_TOTAL_IN`, the
program, the fetch address, `VFD_CTL0`, the decode), so it is a whole coherent
configuration and not one register poked in isolation.

## 7.10 b504/b505: a truncated stream is not a bisection

b503 exonerated the vertex fetch (`A306_D4_VS_FETCH` 0, byte-identical stream and
byte-identical result: `start=6245 w=138`, `fences 3/4`). The remaining candidates
were the two packets between F2 and F3 — `CP_WAIT_FOR_IDLE` and
`CP_EVENT_WRITE(ZPASS_DONE)` — and b504 tried to separate them by passing
`drain=0` to the stream builder.

**b504 measured nothing, and its own log says so.**

```
op2_c3_sysmem_stream_d(...)
{
    ...
    w = op2_c3_fence(ring, w, statusPhys, f2Dw, f2Val);

    if (drain == 0U) {
        return w;                      /* <- F2, and that is the end */
    }

    ring[w++] = cp_type3_packet(CP_WAIT_FOR_IDLE_OP, 1);   /* 2 dwords */
    ...
    ring[w++] = A306_CP_EVENT_ZPASS_DONE;                  /* 2 dwords */
    ... type-0 separator ...                               /* 2 dwords */
    ring[w++] = CP_EVENT_CACHE_FLUSH;                      /* 2 dwords */
    w = op2_c3_fence(ring, w, statusPhys, f3Dw, f3Val);    /* 3 dwords */
    return w;
}
```

`drain=0` returns at F2, so it deleted the wait, the event, the flush **and the
fence that was supposed to report on them**. The log recorded the cost:

| boot | `w` | fences |
|---|---|---|
| b503 | 138 | 3/4 |
| b504 | 127 | 3/4 |

138 − 127 = 11 dwords, which is the whole tail: 2 + 2 + 2 + 2 + 3. And the fourth
fence dword was still the prefill, printed next to the count on the same line:

```
have 0x50000020 0x50000021 0x50000022 0xdeadbeef (prefill 0xdeadbeef)
```

**`fences 3/4` there counted a fence that was never emitted.** Nothing hung. The
CP was never asked to drain. b504's pre-registered reading — "3/4 still means the
CP is blocked at ZPASS_DONE" — was wrong in the one way the instrument could not
show: the ladder it read is only meaningful if the last rung is written.

Three rules come out of it, and the first is the one that was missed:

1. **A probe that removes a packet must not also remove the fence behind it.**
   The fence is the measurement; deleting work is only a bisection if the
   measurement of that work survives. `drain` was written for batching, where
   dropping the tail is correct because the *next* stream carries it — reusing it
   as a probe removed the tail with nothing behind it.
2. **A stream length is a claim to check, not a number to note.** I read `w=127`
   and attributed the whole 11-dword difference to `CP_WAIT_FOR_IDLE`, a
   2-dword packet. Printing the packet sizes beside `w` would have caught it in
   the same line that reported it.
3. **"Never written" and "written wrong" are different faults, and the prefill is
   what tells them apart** — the log printed `prefill 0xdeadbeef` and I read past
   it. A fence dword equal to the prefill is not a failed fence; it is an absent
   one.

### RBBM_STATUS, decoded

b504 also printed `rbbm 0xc0080001` and I read it as "the pipe reports itself
busy". It does not. With this driver's own masks (`ALWAYS_ON` bit 0,
`BLOCK_MASK` bits 1..15, `AHB_MASK` bits 16..21):

| field | value |
|---|---|
| `idle` (`ALWAYS_ON`) | 1 |
| `blockbusy` | `0x0000` |
| `ahb` | `0x08` |
| bits 30/31 | `0b11`, not decoded by this driver |

So the register says nothing is block-busy, and the two bits that differ from the
usual `0x00000001` are ones the driver never reads. The line prints fields now —
**a register decoded by hand is a register read wrong**, and this is the second
time in the F4b series that a raw dword was mistaken for a field (`0xFF0000FF`
being "red" was the first).

### b505: move the fences, delete nothing

The tail is three waiting packets in a fixed order, so their position is
recoverable by placing a fence after each one instead of removing any:

```
  ... CP_DRAW_INDX
      F2                        the CP accepted the draw
      CP_WAIT_FOR_IDLE
      Fa   <- probe             did the PIPE go idle?
      CP_EVENT_WRITE(ZPASS_DONE)
        type-0 separator
      Fb   <- probe             did the Z pass counter arrive?
      CP_EVENT_WRITE(CACHE_FLUSH)
      F3                        did the flush retire?
```

`Fa`/`Fb` live at `fenceDw0 + 4` and `+ 5` so the four-dword group that
`op2_c3_sysmem_run` counts keeps its exact old meaning (`landed == 4` still means
"F3, the fence behind the flush"), and every caller passing `probe=0` gets a
stream byte-identical to b503. The stream is 138 + 6 = 144 dwords; **`w=144` is
the check that the probe took**, and `w=138` in the log means the image is b503
again.

One boot then names the packet:

| ladder | reading |
|---|---|
| `tail wait=0` | parked at `CP_WAIT_FOR_IDLE` — the pipe never went idle, the draw holds it |
| `tail wait=1 zpass=0` | the pipe went idle and the Z pass counter never arrived |
| `tail wait=1 zpass=1 flush=0` | both retired, so the blocker is `CACHE_FLUSH` |
| `flush=1` | the draw retired |

The drain is back on: b504's change is **withdrawn**, not built upon, because the
ladder needs the tail to exist.

## 7.11 b505: the ladder named the packet, first boot, 41 of 41

The tail ladder answered on the first submission and did not waver for 41 of them:

```
OP2 GPU8916 F4b: control: fences 3/4, want ...  have 0x50000020 0x50000021 0x50000022 0xdeadbeef
    RPTR=6389 WPTR=6389 start=6245 w=144
OP2 GPU8916 F4b: control: tail wait=0 zpass=0 flush=0
    have 0xdeadbeef 0xdeadbeef 0xdeadbeef want 0x50000024 0x50000025 0x50000023
    -- parked at CP_WAIT_FOR_IDLE: the PIPE never went idle, so the draw is holding it
```

| count | value |
|---|---|
| `w=144` (probe in) | 41 / 41 |
| `w=138` (b503) | 0 |
| `parked at WAIT` | 41 |
| `parked at ZPASS` | 0 |
| `parked at FLUSH` | 0 |
| `tail retired` | 0 |
| `stream overrun` | 0 |

So: the CP consumes `CP_DRAW_INDX` (F2 lands), walks to `CP_WAIT_FOR_IDLE`, and
never leaves it. All three tail fences still read the prefill, which means none
of `CP_WAIT_FOR_IDLE`, `ZPASS_DONE` or `CACHE_FLUSH` retired. **`ZPASS_DONE` and
`CACHE_FLUSH` are downstream of the wait and were never the problem** — b504's
premise is dead a second time, and this time by measurement rather than by
arithmetic.

### The RBBM value, and a decode that was wrong

```
rbbm 0xc0084003 busy HI,CP_ME,CP_NRT,PC_DCALL,GPU_NOHC,GPU
```

That line is new, and it exists because the previous one was mislabelled. This
driver carried three masks claiming `bit 0 = ALWAYS_ON (idle)`, `bits 1..15 =
block-busy`, `bits 16..21 = the AHB side`. mesa 25.0.7's `a3xx.xml` says
otherwise, bit for bit:

| bit | name | bit | name |
|---|---|---|---|
| 0 | `HI_BUSY` | 19 | `PC_DCALL_BUSY` |
| 1 | `CP_ME_BUSY` | 20 | `PC_VSD_BUSY` |
| 2 | `CP_PFP_BUSY` | 21 | `VFD_BUSY` |
| 14 | `CP_NRT_BUSY` | 22 | `VPC_BUSY` |
| 15 | `VBIF_BUSY` | 24 | `SP_BUSY` |
| 16 | `TSE_BUSY` | 27 | `VSC_BUSY` |
| 17 | `RAS_BUSY` | 29 | `HLSQ_BUSY` |
| 18 | `RB_BUSY` | 31 | `GPU_BUSY` |

Bit 0 is **not** "idle" and bit 19 is **not** "AHB" — so the old line printed
`idle=1 ... ahb=0x08` for a GPU that was busy in its draw-call front end. The
driver now names the set from one table (`op2_rbbm_busy_names()`), and the two
`idle=%u` prints elsewhere were relabelled `hi_busy=%u` without changing their
behaviour (`softReset()` waits on bit 0 exactly as before — making a
load-bearing boot path stricter without evidence is b496's mistake).

Decoded, the signature is:

```
set:   HI, CP_ME, CP_NRT, PC_DCALL, GPU_NOHC, GPU
clear: RB, SP, VSC, HLSQ, TSE, VFD, VPC, TPL1, UCHE
```

**A draw call that never retired, with nothing downstream even started.** PC is
stuck *before* it dispatches primitives, not part-way through rasterising them.
That is a different fault from "the rasteriser hangs", and it is the first
statement about the pipe's internal state this port has had.

### What is left: context, not stream

Every draw that hangs runs from inside the plugin, after `MTLIOAccelDevice` is
registered. Every draw that was ever measured **producing fragments** — b380's
ladder, 1,097,728 samples for 1,024 points — ran from `stateProbe()` at boot with
no plugin in the process. Both go through the same builder
(`op2_c3_sysmem_stream_d`), so the state group is identical in both cases. What
differs is *when and where* it runs.

b506 runs the identical draw into the identical control page at boot, before the
plugin exists, and prints the ladder. One boot then compares the two contexts:

| result | reading |
|---|---|
| boot `flush=1`, plugin `flush=0` | the plugin's registration changed the GPU's state — re-establish it before drawing |
| both `flush=0` | the plugin is innocent; the next suspect is what else `stateProbe()` used to leave programmed |

The cost is real and is the point: if the boot draw wedges, everything after it
in that boot is dead. The ladder prints first, so the answer survives.

### b506: the plugin is innocent

`drawBootProbe()` ran the identical draw into the identical control page at boot,
before `MTLIOAccelDevice` existed in the process. It hung identically:

```
OP2 GPU8916 F4b BOOT: BEFORE THE PLUGIN fences 3/4 tail wait=0 zpass=0
    flush=0 changed 0/4096 first 0xcdcdcdcd
OP2 GPU8916 F4b: boot: fences 3/4 rbbm 0xc0084003 busy HI,CP_ME,CP_NRT,PC_DCALL,GPU_NOHC,GPU
```

| count | |
|---|---|
| boot probe ran | 1 |
| boot `wait=0` | 1 |
| boot `flush=1` | 0 |
| plugin draws submitted | 56 |
| plugin draws parked at `WAIT` | 58 ladder lines, 0 retired |
| **fills that landed** | **0 of 283** |

So b506's own hypothesis is falsified: the plugin's registration does not change
the GPU's state in a way that matters. What it did produce is a clean measure of
the cost — the boot draw wedged the pipe so completely that **not one of the 283
F4a fills afterwards landed** (227 drain timeouts), where b505 managed 8 because
its first draw ran late. That is the strongest evidence yet that the wedge is
total rather than partial, and it is why the draw must stay last.

### The context that is missing

`stateProbe()` — the only code path that has ever produced fragments on this
silicon — is unreachable from a `metal=2` boot. It lives inside
`if (fFlags & OP2_GPU_FLAG_TZ)` and behind `OP2_GPU_FLAG_STATE`, and the ladder
inside it needs `OP2_GPU_FLAG_SYSMEM` as well. Every F4b boot so far ran
`op2_gpu=0x41`: `tz=0 sec=0 cb=0 state=0 draw=0`. There are two contexts in this
driver's history and this build has only ever exercised the hanging one.

b507 runs the same kernel with `op2_gpu=4617` (RING|TZ|STATE|SYSMEM) — b380's
configuration, with the plugin still loaded and the display still up. The boot
probe stands aside when TZ is set, so the ladder runs unimpeded:

| result | reading |
|---|---|
| ladder retires 4/4, samples > 0 | the draw **can** retire in this build; bisect TZ/STATE/SYSMEM next |
| ladder also hangs | the b380 result does not reproduce; the difference is then-vs-now, a larger question |

## 7.12 b507: a hand-summed bitmask is a claim, not a measurement

**b507 answered nothing, and its own log says why in one line.**

```
OP2 GPU8916: op2_gpu=0x1209 (probe=1 tune=0 vbif=0 tz=1 sec=0 cb=0
    ring=0 state=1 draw=0 point=0)
```

4617 was assembled by hand as "RING(1) + TZ(8) + STATE(512) + SYSMEM(4096)".
`OP2_GPU_FLAG_RING` is `(1U << 6)`, and the comment beside it literally reads
`/* +64: C2 ringbuffer + first submit */`. So the boot asked for the state
ladder with **no ring**, and both entry points refuse without one:

```
C3S: C2 did not complete (exec=0 mem=0) - not uploading state
C3Y: 2c landed 0/4 groups - not drawing
```

`stateProbe()` and `drawSysmem()` both bailed at stage A. The
`step 0 VFD_INDEX_MAX` line that appears later is the **plugin's** F4b draw —
`drawInto()` goes through `op2_c3_sysmem_stream_d()`, which is the same builder
that prints that line. So b507 re-measured the F4b hang (`3/4`, `w=144`,
`RBBM 0xc0084003`, 20 submissions) and said nothing at all about b380.

Two more things were wrong with the flag set, and both are visible in the call
sites rather than the comments:

- **`drawSysmem()` needs `DRAW`.** It refuses unless `gOP2C3D.landed ==
  A306_D2_FENCES`, and that is `drawState()`'s (2c's) result, behind
  `OP2_GPU_FLAG_DRAW`. SYSMEM alone can never reach a draw.
- **The decode did not print `sysmem`.** A flag the log cannot name is a flag no
  runner can check, which is exactly how `ring=0` stayed invisible. The line now
  prints `sysmem`, `ib` and `pipe`.

The chain, read off the call sites:

```
RING   (bit 6)   ringStart() -> C2 lands; everything below appends to it
TZ     (bit 3)   the block containing STATE / DRAW / SYSMEM
STATE  (bit 9)   stateProbe()  2b, the HLSQ upload
DRAW   (bit 10)  drawState()   2c, prerequisite of drawSysmem()
SYSMEM (bit 12)  drawSysmem()  2e, which contains the b424 panel probe
```

`op2_gpu = 1 + 8 + 64 + 512 + 1024 + 4096 = 5705 = 0x1649` — b508.

**The rule.** A bitmask is derived from the `#define`s, never summed from a
comment, and the runner asserts each bit **by name** so a wrong one says which.
The preflight also asserts that the kernel's decode prints every flag the boot
depends on: an unprintable flag is an uncheckable one.

`A306_D4_VS_FETCH` is also restored to 1. b503's bisection left it at 0, and it
was 1 in b380 — a bisection flag left flipped is precisely the unrecorded
difference that makes a reproduction attempt fail for reasons unrelated to the
hypothesis.

## 7.13 b508: b380 does not reproduce, and the stream is not the reason

**b508 ran b380's draw configuration and the draw still hung.**

```
C3Y: b476 panel draw: idle=1 at=98 tgt=0x83200000 480x854 pitch=1920
C3Y: b476 extended wait 8000 ms -> fences 3/4
C3Y: b476 fences 3/4 rptr 98->236 w=138 me=0x00000000 fault=0x00000000
C3Y: b476 samples written 0/16 first +-1=0x00000000 sum=0
C3Y: b476 probes: slot0 0 of 400, slot11 0 of 400
C3Y: b476 NO VERDICT -- 3 of 4 fences landed
```

The whole chain below it was healthy, which is what makes the result worth
something:

```
C2: scratch AND memory both landed
C3S: fences 8/8 ... the whole chain retired
C3D: groups 4/4 ... the 3D register file accepts a draw configuration
C3Y: b476 ALL TWELVE -- 72 verts, 12 of 12 slots solid
```

Two numbers in the failure carry more than the verdict:

- **`rptr 98 -> 236`** — the CP fetched *exactly* the 138-dword stream. The ring,
  the stream and the fetch pointer are all correct; the CP walked to
  `CP_WAIT_FOR_IDLE` and stopped.
- **`extended wait 8000 ms`** — 3/4 did not change across eight seconds, 26× the
  old bound. This is a hang, not a slow pipe.

The cost was total: **0 fills submitted, 0 plugin loads, 0 homescreen**. The
panel draw submits at stage A, so a wedge there takes the whole boot.

### The stream is not the difference

Diffing `op2_c3_sysmem_stream_d` against the last commit (`b433` — the boot that
wrote 15,840 dwords and read 400/400 on both probes) leaves four functional
changes, and three are inert for the ladder:

| change | value during the ladder | effect |
|---|---|---|
| `drain`/`probe` args (b504/b505) | `drain=1`, `probe=0` | none — 138 dwords, as b503 |
| scissor override (b4xx) | `gOP2C3ScissorW/H == 0` | none — geometry used |
| FS constant offset | `gOP2C3FsConstOff == 0` | none — same address |

So the draw the CP executed in b508 is **byte-for-byte** the draw that worked in
b433. What differs is the state the boot established *before* it.

### The flags, read out of the old images

```
out/b380-b1.img   op2_gpu=6143
out/b430-b1.img   op2_gpu=6143
out/b433-b1.img   op2_gpu=6143
b508              op2_gpu=5705

6143 = 0x17ff = ON TUNE VBIF TZ SEC CB RING IB PIPE STATE DRAW SYSMEM
5705 = 0x1649 = ON      TZ      RING     STATE DRAW SYSMEM
```

b508 was missing six: **TUNE, VBIF, SEC, CB, IB, PIPE**. Two have a mechanism
that points straight at the packet the CP parks on:

- **TUNE** writes `RBBM_WAIT_IDLE_CTL=0x10`, `RBBM_SP_HYST_CNT=0x10`,
  `RBBM_CLOCK_CTL=0xaaaaaaaa` and `RBBM_HANG_INT_CTL`. `CP_WAIT_FOR_IDLE` is
  exactly the packet the CP parks at, and the idle-detection hysteresis is
  exactly what that wait consults. A boot that never programmed it is asking a
  wait to succeed on a condition nothing set.
- **VBIF** forces `VBIF_CLKON` bit 0 on. The driver's own comment records that
  the clock reads back `0x00000000` when left alone — dynamically gated — and
  b507's C2 line confirms it: `VBIF_CLKON=0x00000000`.

**b509 is the one-bit-level reproduction**: same kernel, same 138-dword stream,
`op2_gpu=6143`, plugin loaded, display up. Draw retires → the fault is one of the
six and the next boots bisect them (TUNE and VBIF first). Still 3/4 → the flags
are not it either, and the remaining suspects are the code that changed around
them (`ensureBypass`/`ringStart`, `drawPrepare`, the C2 rewind) or the
bootloader's state.

## 7.14 b509: the draw retires — the pre-state was the whole difference

**`op2_gpu=6143` and the panel draw retires on the first submission.** Every
number is b433's, to the dword:

```
C3D: groups 4/4
C3Y: b476 panel draw: idle=1 at=98 tgt=0x83200000 480x854 pitch=1920
C3Y: b476 fences 4/4 rptr 98->236 w=138 me=0x00000000 fault=0x00000000
C3Y: b476 samples written 8/16 first +0=0x00003de0 sum=31680
C3Y: b476 after: 19960 dwords 0xffffffff, box r360-643 c27-452
C3Y: b476 probes: slot0 400 of 400, slot11 400 of 400
C3Y: b476 ALL TWELVE SOLID -- 15840 dwords, probes 400/400
C3Y: b476 sub2 fences 4/4 rptr 236->374 ...
C3Y: b476 probes bar1 400/400 bar2 400/400 bar2last 400/400;
     deltas 15840 then 15904
```

`19960 - 4120 = 15840` (the predicted dword count), the box is the predicted
`r360-643 c27-452`, `sum=31680` is the predicted sample count, and the **second**
submission retires too. b509 *is* b433.

Same kernel, same 138-dword stream, same 72 vertices:

| boot | flags | fences | result |
|---|---|---|---|
| b508 | 5705 `0x1649` | 3/4 after 8000 ms | hung, 0 samples, 0 probes |
| b509 | 6143 `0x17ff` | 4/4 | 15,840 dwords, 400/400 |

**So the draw is correct and the pre-state is the entire difference.** The six
flags b508 lacked — TUNE, VBIF, SEC, CB, IB, PIPE — are the variable, and TUNE's
`RBBM_WAIT_IDLE_CTL=0x10` / `RBBM_SP_HYST_CNT=0x10` (what `CP_WAIT_FOR_IDLE`
consults) remains the leading mechanism. `SEC` also does something b508 never
did: `SMC PTBL_INIT(phys 0x91b60000, 94208) rc=0 ret=0`.

### And b509 still dies at 4.5 s

```
C3Y: b476 submit: 141 us per submission ...
stage A complete, service published as OP2GPU
... BSTRAP pid=33 ... (t=4500 ms)
<serial stops mid-line>
```

No panic, no fills, no plugin load, no homescreen. **Every boot that sets
`SYSMEM` has now died there (b508, b509); every boot without it survived to
41–56 plugin loads (b505/b506/b507).** The 2e ladder submits 11 more times and
writes ~36 KB into the scanout, so it is the suspect — and it is not needed for
F4b-1, because the plugin builds its own stream.

### b510: keep the pre-state, drop the ladder

`op2_gpu=2047 = 0x7ff` = ON TUNE VBIF TZ SEC CB RING IB PIPE STATE DRAW
(SYSMEM and POINT clear). The plugin gets exactly the state that made the draw
retire, the ladder cannot kill the boot, and F4a's fills get to land first.

| result | reading |
|---|---|
| control 4/4, draws landed, `outside 0`, pixels in surface 2 | **F4b-1 done** — the remaining work is F4b-2, not the pipe |
| control still 3/4 | the pre-state is not sufficient alone; the difference is then the call path (stateProbe/drawSysmem vs a user client), not the draw |

## 7.15 b510/b511: F4b-1 is done

### b510 — the hang is gone, and nothing was written

`op2_gpu=2047` (b433's pre-state, SYSMEM clear so the ladder cannot kill the
boot) retired every submission:

```
C3D: groups 4/4
F4b: control: fences 4/4 ... -- retired -- all three tail packets returned
F4b: surface: fences 4/4 ... -- retired -- all three tail packets returned
F4b: control into the driver's own page 0x91b89000: fences 4/4
     changed 0/4096 outside 0 first 0xcdcdcdcd (prefill 0xcdcdcdcd)
F4b: draw id 2 ... geom 64x64/256 fences 4/4 changed 0/4096 box r0-0 c0-0
```

`tail wait=1 zpass=1 flush=1` — the first time in this rung. 20 fills landed, 5
plugin loads, the boot survived. **The hang that cost b500–b509 was entirely the
pre-state.**

And every target was untouched, *including the control page the driver owns*.
The draw was not at fault: the vertex page holds the **bar at (27,600)** in panel
pixels, from when the target was the panel, while the geometry is 64×64 — every
fragment clipped before rasterisation. `changed 0` was the correct reading for
that stream.

### b511 — a quad that covers the target

`op2_c3_vb_quad()` fills (0,0)–(64,64) and `drawSurface()` uses it for both
submissions; the surface draw also gets `gOP2DrawGeom = {64, 64, bytesPerRow}`
so the pitch is the surface's own. Two exact predictions, both met:

```
control into the driver's own page 0x91b98000: fences 4/4
    changed 4096/4096 outside 0 first 0xffffffff        predicted 4096
draw id 2 phys 0x97907000 1242x2208 pitch 5120 box 64
    geom 64x64/5120 fences 4/4 changed 256/4096 box r0-60 c0-63
    outside 1 first 0xffffffff                          predicted 256
```

**256 is the proof.** The measurement window is 4096 dwords; with a 1280-dword
surface row, quad rows 0–3 land at dwords 0, 1280, 2560, 3840 — which the
box-coordinate readout reports as rows 0, 20, 40, 60, exactly `1280/64 = 20`
apart. That is the surface's own stride, observed. `outside 1` is the tail-sum
flag saying rows 4–63 also changed, as they must at this pitch.

**F4b-1 is done: the 3D pipe renders into surface 2's memory at surface 2's row
stride.** The remaining work is F4b-2 (per-name ir3 for `ca_uber_*`), and the
display-side stride defect below, which will make any correct render look like
dashes until it is fixed.

## 7.16 b512: the panel is the only instrument that reads the scanout path

### The measurements all agreed, and all answered the wrong question

b511 closed F4b-1 with every number in the display stack consistent:

```
OP2 FB: msm8916 scanout ON 480x854 stride=1920 at 0x83200000 flush=0x8
OP2 FB: copy 1242x2208 -> 480x854 stride 1920 dst_nz=1/412
OP2 FB TL min1: ... panel_nz=1/412 ... active=0x83200000
OP2 FB SASCII live: surf 2 1242x2208 bpr=5120 nz=212   bbox y 0..56
```

and the person holding the phone reported a **blue line with random white dashes
or dots**. Both are true. `panel_nz`, `dst_nz`, `bbox` and the ASCII dumps all
read the buffer the driver **wrote**; none of them reads the buffer the pipe
**read**. The blue line is real — the F4a fill is 64 KB at the top of a
2208-row, 5120-byte-pitch surface, i.e. ~12 rows, and `copy` carries it to the
top of the panel buffer. The dashes are not in any of those measurements,
because the dashes are what happens *after* the buffer.

**A set of measurements that all read the same side of a pipeline cannot
disagree, and their agreement is not evidence.** Eleven boots of agreement was
worth one look at the screen.

### The flush table refutes itself

`op2_fb_kick_panel` wrote `CTL_FLUSH = 0x00020040 | flushBit` with

| pipe | bit | |
|---|---|---|
| VIG0 | `1u << 0` | |
| RGB0 | `1u << 3` | |
| DMA0 | `1u << 6` | **= LM0's bit** |

`0x00020040` is LM0 (bit 6) | CTL (bit 17). So the table maps **DMA0 and LM0 to
the same bit**, which cannot be right. If the layout runs VIG0, VIG1, RGB0,
RGB1, DMA0, DMA1 then RGB0 is bit 2, and `1u << 3` has been flushing **RGB1** —
the `SRC0` / `SRC0_STRIDE` / `FORMAT` writes never latch, the pipe keeps scanning
LK's frame forever, and the panel shows a sheared version of a buffer nobody is
looking at. That is precisely the "stride-mismatched smear" the file's own
comment predicted for a wrong flush bit.

The error survived because **VIG0 is the only pipe the MSM8994 path ever ran, and
bit 0 is VIG0 under any ordering.** A field that has only ever held one value is
unexercised.

b512 does not index the table at all: `CTL_FLUSH = 0x0003FFFF`. MSM8916's
hardware catalog declares `.flush_hw_mask = 0xffffffff`, so every flush bit is
real and a flush bit for a block outside this CTL's pipeline is a no-op.

### LM0 was read from a hole

`lm0` was mapped at `0x1a44000`. The mdp5 catalog for this block family gives

```
ctl      { 0x1000, 0x1200, 0x1400 }   -> 0x1a02000   matches this driver
pipe_rgb { 0x14000, 0x16000 }         -> 0x1a15000   matches
pipe_dma { 0x24000 }                  -> 0x1a25000   matches
pp       { 0x70000 }                  -> 0x1a71000   matches
lm       { 0x44000, 0x45000 }         -> 0x1a45000   does NOT match
```

Four of five already match, which is what makes the fifth authoritative rather
than a guess. So LM0 is `0x1a45000`, and every `b476 lm0` dump in this project is
all zeros because it was reading a page of nothing. **The mixer has never been
observed.** b512 maps both and dumps both, so the diff between them is the proof.

### The readout: `op2fb_bands=1`

The driver paints three full-width horizontal bands into the scanout buffer
*after* the copy, so the copy cannot erase them — red rows 0–53, green rows
400–453, blue rows 800–853, on black. Then:

- **pipe latched** (32bpp, 1920-byte rows) → three **horizontal** bands;
- **pipe not latched** (LK's 24bpp, 1440) → three **diagonal** stripes, sheared
  480 bytes = 120 px per row, wrapping every 410 KB;
- **no bands at all** → the copy never ran after arming, or the bands landed
  outside the pipe's window.

Horizontal and diagonal cannot be confused and neither shape can be produced by
the other hypothesis. All three colours keep their hue under a 24bpp misread
(`00 FF 00 00` green, `FF 00 00 00` blue, `00 00 FF 00` red under both BGRA and
BGR), so a channel-order error cannot masquerade as a stride error.

### The result: horizontal, so the pipe latched

b512's boot, read off the panel rather than the log:

> red green and bllue bars top middle and bottom

Three **horizontal** bars. The readout's other outcome was three *diagonal*
stripes. It is horizontal, so **`CTL_FLUSH` was the entire display defect**:
RGB0's `SRC0` / `SRC0_STRIDE` / `FORMAT` writes now latch, the pipe scans our
1920-byte-row 32bpp buffer, and what the driver writes is what the panel shows —
for the first time in this project.

Two consequences worth stating plainly:

- **The "display-side stride defect" never existed.** `1440` was LK's 24bpp
  stride, read before the driver overwrote it with 1920. Nothing about the
  render path needed changing.
- **F4a's blue fill and F4b's renders were already correct in memory** and were
  being displayed sheared. The render was never the thing that was wrong.

### b513: both rungs visible on the panel at once

b513 is b512's kernel with the test bands removed, so the copy's own output
reaches the panel. Read off the screen:

> thin blue line at top and a square white box at top left

Both objects are known, and both sizes are predicted:

| what | in surface 2 | on the 480x854 panel |
|---|---|---|
| F4a CP fill, `pat 0xff0000ff` × 8 chunks | 2048 words at offsets 0..7168, i.e. the top few rows, full width | a thin **blue** line across the top |
| F4b-1 draw, `changed 256/4096 first 0xffffffff`, 64×64 at (0,0) | a 64×64 white quad over the fill's corner | a **white** square, 64·480/1242 ≈ 25 px wide by 64·854/2208 ≈ 25 px tall |

The draw lands *after* the fills, so it overwrites the fill's corner — which is
why the square is white and the rest of the band is blue, and why the square sits
at the top **left**.

**This is the same content that used to be diagonal white dashes.** In b511 the
identical draw produced `changed 256/4096 ... first 0xffffffff` and the panel
showed dashes; in b513 it shows a correctly proportioned square in the right
place. Nothing about the draw changed — only the flush mask. So the shearing was
entirely the display path, and **the first GPU-drawn pixels are now visible on
the panel.**

### b512's own first failure, and what it cost

The first packaging boot-looped every ~6 s for twelve sessions, no panic, the
serial log cut mid-word:

```
OP2CPU(3): ACC release + SEV complete
APG1 .. APG5
arm_cpu_init(): cpu 3 online        <- then dead
```

To make 15 bytes of room for `op2fb_bands=1` under the 255-byte cmdline limit,
`cpus=2` had been dropped. Without it the kernel brings up CPUs 2 and 3, and
CPU 3's online path resets the SoC: `arm_cpu_init(): cpu 3 online` appears **0**
times in b511 and **6** times in b512, once per boot.

**`cpus=2` is load-bearing, not a budget line.** The 8 bytes came out of
`keepsyms=1` instead, and the runner now asserts `cpus=2` in its preflight.

**A boot argument is an experiment surface, not a byte budget.** Trading a known
necessary argument for a new one changes the experiment, and it is invisible in
the diff that matters — the source. And a hard reset with no panic and a log cut
mid-word is a watchdog, not a fault: read the *tail* of the session, not the head.



### The three rules this rung earns

1. **A measurement of the writer is not a measurement of the reader.** If every
   instrument reads the buffer you wrote, they will agree with each other and
   tell you nothing about the panel. Find the instrument on the other side of the
   boundary, even when it is a person.
2. **A lookup table that maps two different things to the same bit is refuted by
   its own contents.** `DMA0 → bit 6` and `LM0 → bit 6` in the same table is a
   proof of error, not a style question — and it was visible by reading the
   table, not by running it.
3. **A block that reads all zeros is either idle or misaddressed, and the
   neighbouring page decides which.** A live layer mixer cannot have every
   register zero; the dump was evidence of a wrong base for as long as it
   existed, and was read as "the mixer is unconfigured".



## 7.17 b514: F4b-2a — the fragment name selects the program

F4b-1 left one half of its own criterion untouched. Every draw up to b513 ran
**one** hand-written fragment program, placed at a **fixed** offset, and nothing
in the submission could change which program ran. The ladder's F4b test says
"per-name ir3 … driven by that list", so the question that remained was not
"does a fragment program run" (b511 answered that) but:

> **are the programs the display list NAMES the ones that RUN?**

QuartzCore asks that question with a string. b494's display list records
`ca_uber_vertex_lp0`, `ca_uber_fragment_lp0_cp0_fo0`, `fo1`, `downsample_4_frag`.
A real driver compiles the named function. This one has no compiler, so the
honest substitute is a table — and the substitute is only honest if a name
outside the table is **refused**, not quietly mapped to entry 0.

### The mechanism: "per-name" is which ten dwords go at 984

No compiler is needed for this rung, because of where the programs already live.
`drawPrepare()` copies the vertex program to offset 0 of the shader page and the
fragment program to offset 984 = `(128 - 5) * 8`, from a compile-time array, **on
every call**. So selecting a program per name is not a code-generation problem;
it is *which ten dwords get copied to 984*:

```c
memcpy((void *)((uintptr_t)fShaderVirt + (128U - A306_INSTRLEN) * 8U),
    kOp2FsProgs[gOP2FsProg].prog, A306_INSTRLEN * 8U);
```

The table:

| name | program | `expect` |
|---|---|---|
| `ca_uber_fragment_lp0_cp0_fo0` | `kIr3MovOne` | `0xffffffff` |
| `ca_uber_fragment_lp0_cp0_fo1` | `kIr3MovHalf` | `0x80808080` |

`kIr3MovHalf` is `kIr3MovOne` with **exactly one dword changed per instruction**:
the f32 immediate `0x3f800000` (1.0) becomes `0x3f000000` (0.5). Same length,
same opcodes, same swizzles, same registers — no constants, no memory, no fetch.
So a difference between the two cannot be a length, an offset, a register or a
constant file. And RGBA8 of (0.5, 0.5, 0.5, 0.5) is `0x80808080` under **every**
channel order, exactly as 1.0 is `0xffffffff`, so the prediction does not depend
on anything still unknown about this pipe.

### The third submission, and why it is the rung

`op2_shaded_once()` submits three times into the **same** 64×64 box at (0,0), so
each read-back is a statement about that submission alone and cannot be
inherited from the one before it:

```
fo0  expect 0xffffffff   white
fo1  expect 0x80808080   mid grey
fo9  UNKNOWN             -> a REFUSAL is the pass
```

Without `fo9`, "the lookup matched nothing and fell through to entry 0" would
produce `0xffffffff` — **identical** to "fo0 selected entry 0". The two failures
are indistinguishable in every read-back the kernel can print. `fo9` separates
them by making a refusal the pass condition, and the refusal is made in the
kernel *by name* before any state is touched.

### The defect this rung found in its own guard, before it was ever run

The guard was written as:

```c
kr = IOConnectCallStructMethod(...);
if (kr != KERN_SUCCESS) { log; continue; }   /* <-- swallows the verdict */
if (i == 2) { ...REFUSED BY NAME (correct)... }
```

The kernel ends with `return ok ? kIOReturnSuccess : kIOReturnError`, and the
refusal path `goto done` **without setting `ok`**. So a refusal arrives as
`kr = kIOReturnError`, takes the `continue`, and the label
`REFUSED BY NAME (correct)` **can never print**. The one case that exists to
prove the table does not default would have reported nothing at all — and
"no line" is exactly what a working refusal looks like. This is the same shape
as the rule `ring=1` taught: **a guard that cannot tell you it did not fire is
not a guard.** The fix is to judge the refusal case *before* the transport:

```c
if (i == 2) {
    bool refused = (out.ok == 0 && out.status == (uint32_t)kIOReturnNotFound);
    ...
}
if (kr != KERN_SUCCESS) { ... }
```

The structure output is still valid on that path — the kernel `memcpy`s it before
returning, and IOKit copies it out unconditionally. The test is **fail-closed**: a
call that never reached the method leaves `out` all zero, which does not equal
the refusal signature, so it reports `ACCEPTED (WRONG)` rather than passing
quietly.

### Two constants one byte apart, and a hand hex that would have been wrong

The refusal returns `kIOReturnError` (`0xe00002bc`) as the **method result** and
sets `kIOReturnNotFound` in **`out.status`**. Those differ by one byte:

```
kIOReturnError     iokit_common_err(0x2bc)   0xe00002bc
kIOReturnNotFound  iokit_common_err(0x2f0)   0xe00002f0
```

The first draft of the plugin spelled the constant out as `0xe00002bc` — which
is `kIOReturnError`, so **every correct refusal would have been reported as a
failure**. It was caught by grepping `IOReturn.h` instead of trusting the value.
The plugin now includes `<IOKit/IOReturn.h>` and compares against
`kIOReturnNotFound` by name; the header is #defines only, so it links nothing.

**A constant copied by hand is a constant that can be off by one byte, and this
project has no exception for byte offsets.** `RBBM_STATUS` already cost a boot
for the same reason.

### What b514 changes, in one line each

- **ABI** (`OP2KMD.h` + the plugin's hand copy): `OP2_KMD_SUB_SHADED 3u`, and
  `char fsName[32]; char vsName[32];` **appended**, so every earlier offset is
  unchanged and a FILL is unaffected.
- **Kernel** (`OP2GPU8916.cpp`): `kIr3MovHalf`, `kOp2FsProgs[]`, and
  `op2_c3_fs_select / _expect / _name`. The compare is a local full-equality
  loop, not `strcmp` and not a prefix match.
- **Dispatch** (`OP2AGX.cpp`): SHADED merged into the DRAW branch; an unknown
  name is refused with `kIOReturnNotFound` **before** any state is touched, and
  the verdict line is a **comparison** (`d.first == op2_c3_fs_expect()`), not a
  colour report.
- **Plugin** (`OP2Metal.m`): `op2_shaded_once()` as above, guarded by
  `gShadedTried` and called at the end of `op2_fill_once`.

`vsName` is carried and logged but selects nothing yet — that is F4b-2b, and
carrying it now means the ABI does not change twice.

### The panel prediction

The box is 64×64 at (0,0), i.e. ≈ 25×25 px at the top left. b513 showed it
**white**. After b514 the last submission into it is `fo1`, so the square should
be **mid-grey** — visibly dimmer than b513's, with the blue line unchanged. A
grey square and two `MATCH` lines close F4b-2a; a white square with
`fo1 MISMATCH` says the name resolves but the placed program does not execute;
a white square with **both** `MATCH` says 0.5 is being clamped somewhere in the
output path, because the read-back and the panel would then disagree.



## 7.18 b514: F4b-2a did not close, and the read-back is the reason

b514 ran clean — one session, no panics, the refusal-by-name worked 35 times — and
**the rung still did not pass.** The counts the runner printed looked like a
disaster (1 MATCH, 69 MISMATCH) and the single sequence that matters explains both
numbers. In backboardd, in log order:

```
1479  draw  changed 256/4096  box r0-60 c0-63  first 0xffffffff   <- F4b-1 quad
1494  draw  changed 0/4096    box r0-0  c0-0   first 0xffffffff   <- SHADED fo0
1497  F4b-2a fo0 prog 0 expect 0xffffffff -> first 0xffffffff MATCH
1510  draw  changed 0/4096    box r0-0  c0-0   first 0xffffffff   <- SHADED fo1
1513  F4b-2a fo1 prog 1 expect 0x80808080 -> first 0xffffffff MISMATCH
```

### The MATCH was inherited

The F4b-1 quad at 1479 wrote `0xffffffff` into that box. fo0 then wrote the same
value over it, and damage is `old \ new`, so `changed 0` and `first` was **the
quad's** value. The verdict tested `first` alone, so a submission that wrote
nothing passed.

That is the same defect as a count without its denominator, arriving from a new
direction: **a test that can be satisfied without the thing it tests happening is
not a test.** The read-back was right and the label was wrong, and the label is
what the runner counts.

### The control is what answered the question

In the fo1 submission — `0.5` sitting at page offset 984, exactly where fd3's
`fsoff` says the FS lives (`SP_FS_OBJ_OFFSET = 123` in 8-byte units) — the
full-surface control draw in the **same submission** reported:

```
control fences 4/4 changed 4096/4096 first 0xffffffff
```

A 4096/4096 write, with the page holding 0.5, producing 1.0. So:

> **The SP does not execute the bytes at page offset 984.**

This contradicts what §7's b409 comment asserts (that b408 "settled that the
uploaded copy is never executed"). Both copies have held the same bytes since
b343, so **no boot before this one could tell them apart** — and the comment was
recording an inference, not a measurement. The driver ships two copies of the
fragment program: the page copy from `drawPrepare()`, and a block-6
`CP_LOAD_STATE` upload from the stream builder.

### The second instrument defect: a status that could not travel

```
OP2 METAL: F4b-2a: fo9 -> kr 0xe00002bc ok 0 status 0x0 ACCEPTED (WRONG ...)
```

`status 0x0`, not `0xe00002f0`. The kernel set `kIOReturnNotFound` and logged
`REFUSING, not defaulting` 35 times — **the refusal works**. But the method
returned `kIOReturnError`, and IOKit does not copy the structure output back when
the method returns an error, so `out` arrived all zeros. §7.17 asserted the
opposite ("IOKit copies it out unconditionally"), which was an assumption and
produced a false alarm on 35 correct refusals.

**A status that travels in a struct needs a successful call to travel in.** A
refused *request* is a successful *call*: the kernel now returns
`kIOReturnSuccess` for a refusal it made deliberately and puts the reason in
`out.status`. That is also why the guard must be judged on the status and not on
the transport — the two are no longer the same question.

### What b515 asks instead

Not "does the name select the program" (wired, and the refusal proves the table
is consulted) but **which copy of the program the SP executes**. Three arms, each
placing 0.5 in exactly one copy and 1.0 in the other, all with the same name:

| arm | page @984 | block-6 upload | reading means |
|---|---|---|---|
| 0 | 0.5 | 1.0 | `0x80808080` → the **page** runs |
| 1 | 1.0 | 0.5 | `0x80808080` → the **upload** runs |
| 2 | 0.5 | 0.5 | the **control** |

Arm 2 is what makes a null result readable: if it also reads `0xffffffff`, then
0.5 never reaches the output at all and the location was never the question.
Without it, arms 0 and 1 both failing would be ambiguous between "wrong copy" and
"0.5 does not survive this pipe" — the same shape as b504's withdrawn `drain=0`,
where a removal made two causes look identical.

Two instrument changes ride with it:

- **A sentinel before every arm.** The kernel writes `0xa5a5a5a5` into the
  measured window (the first `box*box` dwords, **linearly** — exactly `region` in
  `drawInto`, not the pitched rectangle) so `changed` counts dwords *this*
  submission wrote.
- **`MATCH` now requires `changed > 0`** as well as the value, and the case that
  fooled b514 gets its own label, `MATCH-WITHOUT-A-WRITE`, rather than being
  folded into either answer.

### b515: neither copy is executed

Three arms, each with 0.5 in one copy and 1.0 in the other, all with the same
name, each with a `0xa5a5a5a5` sentinel in the measured window:

```
arm 0  page@984=0.5 upload=1.0   -> first 0xffffffff changed 256/4096 MISMATCH
arm 1  upload=0.5   page@984=1.0 -> first 0xffffffff changed 256/4096 MISMATCH
arm 2  both=0.5                  -> first 0xffffffff changed 256/4096 MISMATCH
control, every submission        -> changed 4096/4096 first 0xffffffff
```

**The control is the answer.** With 0.5 in *both* copies — the page at 984 *and*
the block-6 upload — a full-surface draw still wrote 1.0. So the FS executes
**neither** copy the driver writes, and the question stops being "which copy" and
becomes "where does the FS read its program at all".

Both instrument fixes are confirmed on hardware:

```
changed 256/4096   where b514 read changed 0 for the same submission
fo9 -> kr 0x0 ok 0 status 0xe00002f0 REFUSED BY NAME (correct)
```

`kr 0x0` — a refused request is a successful call, and the status travels. Two
refusals, zero false alarms (b514: zero correct, thirty-five false alarms).

### The tell was already in the file

`drawPrepare()`'s own comment has said it since b343: the program is copied to
"BOTH offsets the SP can be told to use — 0 (the VS's) and 984 (the FS's) — which
is free **because both stages run the same program**." That comment is the tell.
**The FS has never run a program different from the VS**, so every boot that
"changed the fragment program" changed a copy nobody reads. Two candidates remain:

- the FS executes offset 0 of the shared page, so `SP_FS_OBJ_OFFSET` is not doing
  what the driver thinks — and it was decoded by hand, which §7's own rule forbids;
- the colour does not come from the FS program at all but from the constant page
  or a varying (`kFsConst` is 1.0 = `0xffffffff`).

The discriminator is two arms: give the FS a **separate page** with the program at
offset 0 (removing `OBJ_OFFSET` from the question, and the likely real fix), and
write the selected program at **offset 0** of the shared page (if the FS reads
there the box turns grey; the geometry moves with it, which is acceptable because
"grey" and "nothing drawn" are different answers).

### b516: the arms were never sent

Five arms: the three from b515, plus the FS on its **own page** at offset 0
(`OBJ_OFFSET` 0), plus the selected program at **offset 0** of the shared page.
All five read `first 0xffffffff changed 256/4096`.

**Arm 4 is the giveaway.** Overwriting offset 0 — the VS's own slot — with
`mov r0, 0.5` changed neither the colour **nor the geometry**: same 256/4096, same
`box r0-60 c0-63`. If the VS read offset 0, the quad would have moved. So the VS
does not read offset 0 either, and the draw is not reading the page as written.

Then the reason, in one line of the source:

```c
#define A306_D4_BIND_IN_DRAW    0
```

The draw stream never emits `op2_c3_shader_bind`. So the `fsc[]` `OBJ_OFFSET`
write and the FS `OBJ_START` write in the draw stream are **dead code** — arm 3's
"own page" was never pointed at, and tested nothing. The SP keeps the
`OBJ_START`/`OBJ_OFFSET` it was given at init.

And b438's own note (line 3454) supplies the rest:

> **b436 measured this GPU's fetches to be cached per address** — the same address
> with new contents returns the old data.

That is why the constants had to move *offset* rather than be rewritten, and it
applies to instruction fetches too.

### The coherent story, and it fits all three boots

**The SP executes the page bytes it fetched at the init-time bind, and nothing
re-fetches during a draw.**

| boot | arm | why it was white |
|---|---|---|
| b514 | 0.5 at 984 | the cached 1.0 executes |
| b515 | 0.5 in the upload | the SP executes the page, not the upload (b408's finding) |
| b516 | 3, own page | the bind that would point at it was never emitted |
| b516 | 4, offset 0 | offset 0's fetch was cached at init, so still the VS program |

So the "per-name" question was being asked of an address the SP had already
cached, and the mechanism to change the address is disabled because, emitted in
full, it wedges the draw — docs/08 records b344 running that configuration and
getting `fences 2/4`, "a bind inside the drawing submission blocks before the
draw".

### b517: the minimal re-bind

b344 says the **full** bind wedges the draw. It does not say which of its writes
does. So emit **only the FS address pair** in the draw — `SP_FS_OBJ_OFFSET` with
`OBJ_OFFSET` 0, and `SP_FS_OBJ_START` = a fresh page — as two type-0 packets, and
ask two questions of one boot: does the submission still retire 4/4, and does the
box turn grey. A fresh page is an address the SP has never fetched from, so the
per-address fetch cache cannot answer for it.

### b517: the two registers are safe, and still not enough

Arm 5 emitted only `SP_FS_OBJ_OFFSET` (`0x00800000` = constant offset 128, shader
offset 0) and `SP_FS_OBJ_START` = a fresh page, and the driver logged the emission
so a white result could not be confused with "the packets were never sent":

```
OP2 GPU8916 F4b-2a: b517 minimal FS re-bind objoff 0x00800000
    objstart 0xb2acc000 (page 0xb2acc000, bind_in_draw 0)
OP2 METAL: F4b-2a: arm 5 [OWN PAGE + 2-REG REBIND]
    -> ok 1 fences 4/4 changed 256/4096 first 0xffffffff MISMATCH
```

Two findings, one durable and one negative:

1. **The two registers do not wedge.** `fences 4/4`, the draw retired and wrote
   256 dwords. So b344's hang was **not** these two writes — it is something else
   in `op2_c3_shader_bind`: the HLSQ control with the restart bits, the PVT
   memory, the length registers, or the two shader uploads. A hang that has stood
   since b344 is now narrowed to a smaller set, and an address change is
   established as safe to do inside a drawing submission.
2. **And it still does not change the program.** The FS was pointed at a page the
   SP had never fetched from, with `OBJ_OFFSET` 0, and the box still read
   `0xffffffff`. The program is latched **before** the draw, and an address change
   does not reload it.

### b518: is the 1.0 the FS's output at all?

The FS writes 1.0 whatever is placed anywhere reachable. Exactly **two** programs in
this file can produce `0xffffffff`, and they live on different pages:

- **`kIr3MovOne`** — an immediate 1.0, sitting at offset 984 of the *shared* page
  (`fShaderVirt`), which is where `drawPrepare()` has always put it. It reads
  nothing, so no constant can change it.
- **`kIr3FsProbe`** — `mov r1.xy, c0.xy; sam r0, r1.xy`, sitting at offset 0 of the
  FS's **own** page (`fShaderFsVirt`). It samples the texture at `c0.xy`, and
  `kFsConst`'s `c0.xy` is 0.28125 — the centre of texel 4, in the texture's **white**
  half. So it also produces `0xffffffff`.

`kIr3CopyConst` is **not** a third candidate, and it is worth writing down why: it
copies c0 to the output, and `kFsConst`'s c0 is `(0.28125, 0.28125, 1.0, 1.0)`, which
as RGBA8 is `0xffff4848`. A const-copying FS would have been *pale blue*, not white.
That rules out the whole "the FS is running the VS program" family on arithmetic
alone, without a boot.

So the two candidates differ in **what they read**, and one constant block separates
them: move the FS constant block from offset 0 (`kFsConst`, texel 4, white) to offset
128 (`kFsConstZero`, texel 12, black).

- `kIr3FsProbe` → **black**
- `kIr3MovOne` → **still white**

b438 already built the knob: `gOP2C3FsConstOff`, 0 = `kFsConst`, 128 =
`kFsConstZero`, loaded per submission by `SS_INDIRECT` from
`gOP2ConstPhys + off`. So arm 6 is one submission with the block moved to 128. Its
pass condition is **"the value changed"**, not a colour — `kFsConstZero` holds a
coordinate, so naming an expected dword would be naming one chosen after the fact.

Two properties make this arm worth a boot on its own:

- **it moves no instruction**, so the instruction latch that defeated b514–b517
  cannot answer for it;
- **it moves an ADDRESS** (page+0 → page+128), so b436's per-address fetch cache
  cannot answer for it either.

That is the first instrument in five boots that is immune to both of the things
that have been eating the answers.

Arm 7 then asks the other question, and it is one packet wide: b517's arm 5 plus
`CP_LOAD_STATE` with `CP_STATE_TYPE_SHADER`. `a3xx.xml` says BUFFER mode means
"execute out of state memory", i.e. fetch from `OBJ_START` — so by the book b517's
fresh address should have worked. The packet b408 measured is the one thing that can
tell the SP a program changed: b408 uploaded `kIr3MovOne` while the page held
`kIr3FsProbe` and the **page** program ran, which reads as "the payload is not the
program", not as "the packet does nothing". Arm 7 is last in the list because it is
the only arm that adds a packet b344 saw wedge the pipe, and a wedge there must not
cost the arms before it.

## 7.21 b518: the FS is alive, and it is running `kIr3FsProbe`

Flashed 185.4 s (40 OKAY), booted, eight arms plus the guard. Every arm retired
`fences 4/4` and wrote `changed 256/4096`. Arms 0–5 and 7 read `0xffffffff`, as
they had for four boots. **Arm 6 read `0x0000ffff`.**

```
OP2 METAL: F4b-2a: arm 6 [CONST@128    predict BLACK]
    -> ok 1 fences 4/4 changed 256/4096 first 0x0000ffff CHANGED
OP2 METAL: F4b-2a: arm 7 [ARM 5 + FS SHADER LOAD]
    -> ok 1 fences 4/4 changed 256/4096 first 0xffffffff expect 0x80808080 MISMATCH
OP2 GPU8916 F4b-2a: b518 arm 7 FS shader load 5 inst 10 dwords
    (objstart 0xb0fa7000, page 0xb0fa7000, prog 1)
```

### `0x0000ffff` was predicted to the byte

`kIr3FsProbe` is four `mov`s and an `end`:

```
mov.f32f32 r0.x, 1.0
mov.f32f32 r0.y, 1.0
mov.f32f32 r0.z, c0.z
mov.f32f32 r0.w, c1.x
end
```

With `kFsConst`, `c0.z` and `c1.x` are both 1.0, so the output is `(1,1,1,1)` =
`0xffffffff` — **white, which is exactly what every boot since b511 has measured.**
With `kFsConstZero`, both are 0, so the output is `(1,1,0,0)` = `0x0000ffff`. That
is the dword arm 6 read, to the byte.

So the white was never a mystery and never a latch: it is two immediate 1.0s in
`.x` and `.y`, and the `.z`/`.w` channels were the constant file all along. Four
things follow, and none of them needed a new boot:

1. **The fragment stage executes.** Not a fixed function, not a resolve pass, not a
   fill. The output changed with a constant, so a program is running and it reads
   the constant file.
2. **The program is `kIr3FsProbe`**, and `kIr3FsProbe` exists at exactly one address:
   offset 0 of `fShaderFsVirt`, the FS's **own** page. It is written there in one
   place in the whole driver, line 4898, always with those same ten dwords.
3. **The FS is not reading offset 984 of the shared page.** `kIr3MovOne` lives there,
   it is an immediate, and arm 6 proves the running program reads `c0` — so every arm
   of b514–b517 was rewriting a slot nothing reads. `drawPrepare()`'s own note has
   said so since b400: "The FS is deliberately NOT switched: it keeps `kIr3FsProbe`
   on its own page."
4. **`CP_LOAD_STATE` from a drawing submission reaches the SP.** Arm 6's constant
   block was loaded by `op2_c3_load_state_indirect` inside `sysmem_stream_d`, and the
   colour followed it. This is the fact that makes arm 7's failure a *narrow* one
   rather than a general "nothing in the draw stream works".

### Arm 7 failed, and the failure is informative

Arm 7 emitted both packets — the log proves it, twice, once for the control draw and
once for the surface draw — and the submission retired 4/4, and the box stayed
white. So a `CP_LOAD_STATE type SHADER` in a drawing submission does **not** replace
the program.

The reason is the same one that has been sitting in this file since b420, in a
comment about constants:

```
    the constant load   SS_INDIRECT   works   (arm 6, and b419/b420)
    the shader load     SS_DIRECT     inert   (arm 7, and b408)
```

`op2_c3_load_state` is `CP_STATE_SRC_DIRECT`. `op2_c3_load_state_indirect` is the
form b420 established for the submission that draws, which is why the constant load
in this stream has been indirect since b420. **The shader load has only ever been
tried direct** — including in b408, the boot that concluded "the payload is not the
program". b408 did not test the shader load. It tested the inert form of it.

That is b519's single variable: the same bytes, the same page, one packet whose
`STATE_SRC` differs.

### A measurement that reports a number, not a story

Arm 6's verdict line prints `CHANGED`, not `MATCH`, and it does so through a table
(`kChangedOnly[]`) rather than a hand-written branch. `kFsConstZero` holds a texture
coordinate, so there is no expected colour to compare against, and naming one after
the fact is the b514 mistake in a new costume. `CHANGED` requires
`ok && landed == 4 && changed > 0`, which is exactly what all six earlier arms
failed.

The guard was refused by name 1× and accepted-wrong 0×, `MATCH-WITHOUT-A-WRITE` 0,
panics 0.

## 7.22 b519: the transport was not the answer either

Ten arms, all `fences 4/4`, all `changed 256/4096`. Arm 6 still read
`0x0000ffff`; arms 8 and 9 read `0xffffffff`.

The loads were emitted — this is the rendered log, not the format string:

```
OP2 GPU8916 F4b-2a: b519 arm 8 FS shader load INDIRECT 5 inst from 0xb1983000 (prog 1)
OP2 GPU8916 F4b-2a: b519 arm 9 FS shader load INDIRECT 5 inst from 0xb1983000 (prog 2)
```

So the same page, two different programs (`prog 1` = 0.5, `prog 2` = 0.25 — the
name table reached `drawPrepare()` and filled the page correctly), delivered by the
transport b420 established, and the box did not move. **`CP_LOAD_STATE` with
`CP_STATE_TYPE_SHADER` does not load a program on this part, in either transport.**

### The asymmetry is the answer

Arm 6 and arms 8/9 were in the same submission, through the same builder:

| what | how | result |
|---|---|---|
| the fragment **constant file** | `CP_LOAD_STATE`, `SS_INDIRECT`, address page+128 | **changes the colour** |
| the fragment **program** | `CP_LOAD_STATE`, `SS_DIRECT`, ten dwords | no change (b518) |
| the fragment **program** | `CP_LOAD_STATE`, `SS_INDIRECT`, address page+0 | no change (b519) |
| the fragment **program** | `SP_FS_OBJ_START` + `OBJ_OFFSET`, fresh page | no change (b517) |

That is not a defect, it is the shape of the hardware: **constants are data and are
read when a fragment needs them; the program is loaded into the SP's instruction
store at bind time.** A drawing submission has never contained a bind
(`A306_D4_BIND_IN_DRAW` is 0), so the program it runs is the one the init-time
`stateProbe()` bind left — `kIr3FsProbe`.

So the question is no longer *which packet*. It is **what a bind declares that the
drawing submission never declares**, and the list is finite and short:
`HLSQ_VS/FS_CONTROL` (CONSTLENGTH, CONSTSTARTOFFSET, INSTRLENGTH),
`SP_FS_CTRL_REG0` dwords 0–1 (mode, footprints, SHADERLENGTH, CONSTLEN),
`SP_FS_LENGTH_REG`, `SP_FS_PVT_MEM`. b520 bisects them, one group at a time, on top
of the address pair b517 proved safe.

### A verdict that greps the log must grep rendered text

The first b519 verdict printed `indirect loads: 0` for five real emissions, because
it grepped `'b519 arm %u FS shader load INDIRECT'` — a **format** string — against
the log. This is the mirror of the preflight rule: the preflight greps the binary,
where `%u` is present because the format is a literal; a verdict greps the log,
where the arguments have already been substituted and `%u` can never appear. Fixed
in the runner; the count now comes from `'FS shader load INDIRECT'`.

### Every arm count is doubled, and that is a feature

Both b518 and b519 produced twice the expected arm lines (16 for 8 arms, 20 for 10),
two guard refusals, and two full passes. The plugin's `-commit` runs once per
**process** that loads it, and two do (SpringBoard and backboardd). Both passes
agreed on every arm in both boots, so each boot is an internal replication rather
than a single sample — but a verdict that expects 8 when it sees 16 reads as a
defect. The runners now state the doubled numbers and say why.

## 7.23 b520, before it boots: three things the sources say that this driver does differently

b520 is staged and waiting on a key press. Before it runs, the oracle was re-read
rather than remembered, and three of the assumptions underneath it moved.

**The oracle is now one tree, not two.** `/tmp/mx` holds `mesa-25.0.7` only;
`mesa-22.3.6` is gone. The a3xx driver sources are the same in both, so no
conclusion here depends on which tree it came from — but a future reading should
not assume the 22.3.6 copy is still on disk, and register names should be taken
from `src/freedreno/registers/adreno/` in whatever tree is present.

### The two buffer modes were inverted in this driver's own table

`OP2GPU8916.cpp` carried, since b405, the line

```
threadmode  MULTI = 0      instrbuffermode  BUFFER = 0, CACHE = 1
```

`adreno_common.xml` says the opposite:

```xml
<enum name="a3xx_instrbuffermode">
  <value value="0" name="CACHE"/>
  <value value="1" name="BUFFER"/>
```

with a doc block that is worth more than the numbers:

```
BUFFER => execute out of state memory
CACHE  => use available state memory as local cache
NOTE that when CACHE mode, also set CACHEINVALID flag!
```

No value this driver ever wrote depended on the table — `1U << 1` is BUFFER either
way, and the comments beside the writes always said BUFFER. b405 is the one arm
that read the table: it set bit 1 clear "to get CACHE", and by the enum that *is*
CACHE, so its arm was the mode it meant to test. Its null result therefore stands
on the ground it was already given — the upload and the page held the same bytes —
not on having tested the wrong mode. The table is corrected in place.

**What it changes is the model, not the code.** BUFFER is documented as *execute
out of state memory*, i.e. read the program from `OBJ_START`, which is not the same
claim as "the program is copied into an instruction store once and never again".
`SP_FS_OBJ_START_REG` is described in `a3xx.xml` as *"contains pointer to fragment
shader program"*, and fd3 fills it with `OUT_RELOC(ring, fp->bo, 0, 0, 0)` — a
memory address, relocated. So the address is the whole description, and something
must be deciding when the SP re-reads it.

**`CACHEINVALID` has never been written.** It is bit 2 of `SP_FS_CTRL_REG0`, and
fd3 sets it on every bind *in CACHE mode only*:

```c
COND(fpbuffer == CACHE, A3XX_SP_FS_CTRL_REG0_CACHEINVALID)
```

In BUFFER mode fd3 sets nothing, which means the reload in BUFFER mode is expected
to happen because of something else in the bind. CACHE mode — the mode whose whole
purpose is to fetch from `OBJ_START` — has been tried exactly once (b405) and with
identical bytes on both sides, so it has never been tested at all.

### The bind's order is inverted, and every arm since b517 inherits it

fd3 emits the fragment stage in this order (`fd3_program.c`, `fd3_program_emit`):

| # | write |
|---|---|
| 1 | `HLSQ_FS_CONTROL` (CONSTLENGTH, CONSTSTARTOFFSET, **INSTRLENGTH**) |
| 2 | `SP_FS_LENGTH_REG` |
| 3 | `SP_FS_CTRL_REG0`, `SP_FS_CTRL_REG1` |
| 4 | `SP_FS_OBJ_OFFSET` |
| 5 | `SP_FS_OBJ_START` — **the last write of the pair** |

Steps 4 and 5 are one packet, `OUT_PKT0(ring, REG_A3XX_SP_FS_OBJ_OFFSET_REG, 2)`:
offset first, start second, start last. This driver's `op2_c3_shader_bind()` writes
them in a different order:

```
SP_FS_CTRL_REG0, CTRL_REG1, OBJ_OFFSET   -> one 3-dword packet
SP_FS_OBJ_START                          -> alone
SP_FS_LENGTH_REG                         -> AFTER the start
HLSQ_VS_CONTROL, HLSQ_FS_CONTROL         -> after all of it
```

The same inversion exists on the VS side. If `OBJ_START` is the latching write —
which is what writing it last implies, and what a two-register packet with the
pointer second is for — then **every bind this driver has ever issued committed a
program descriptor whose length and stage control arrived afterwards.** On the
first bind the length register still held its reset value at the moment of the
latch.

That matters for b520 specifically: its four arms copy their values *and their
sequence* from the init stream, so they re-declare the stage in the inverted order
too. A white result from arms 10–12 would therefore be ambiguous — "the
declarations are not the trigger" and "the latch committed before the length
arrived" produce the same colour.

### What survives the re-reading

**b517's arm 5 could never have answered, and b519's arm 9 is the arm that did.**
Arm 5 pointed `OBJ_START` at a page holding `kIr3MovOne`, while the SP executed
`kIr3FsProbe` against constants of 1.0. Both programs produce `0xffffffff`:

```
kIr3MovOne        mov r0, 1.0                       -> ff ff ff ff
kIr3FsProbe       mov r0.x,1; r0.y,1; r0.z,c0.z; r0.w,c1.x   with c0.z=c1.x=1.0  -> ff ff ff ff
```

So arm 5's `0xffffffff` cannot separate "the pointer was ignored" from "the pointer
worked". Arm 9 can: the page held `kIr3MovQuarter` (0.25, expected `0x40404040`)
and the box still read `0xffffffff`. That is the boot that makes the pointer
result readable, and it says the pointer is inert inside a drawing submission.

**b520's arms are genuinely new writes.** The ring stream never emits
`SP_FS_CTRL_REG0` or `HLSQ_VS/FS_CONTROL` — those exist only in
`op2_c3_shader_bind()`, which `A306_D4_BIND_IN_DRAW == 0` excludes. It does emit
`SP_FS_PVT_MEM` (`0x22e4`, three dwords) on every draw, so `SP_FS_PVT_MEM` is *not*
a candidate and b520 correctly leaves it out.

### What that does to the plan

b520 is still worth its boot: four arms, already built, and if any of 10–12 moves
the colour the order was never the problem. But it should be read as a test of
*declaration* only, and a white result should not be read as "no declaration
matters".

**b521 is therefore one variable: the same bind, in fd3's order.** Move
`SP_FS_LENGTH_REG` and `HLSQ_FS_CONTROL` ahead of `SP_FS_OBJ_START`, change nothing
else — not the values, not the addresses, not the arms. If the colour moves, the
bug was the sequence and b517's minimal pair starts working. If it does not, the
next boot is `CACHE` + `CACHEINVALID` + a page holding a *different* program, which
is the one configuration the register documentation says fetches from memory and
which has never been run.

## 7.24 The two explanations left for "a draw cannot load a program", and how to tell them apart

After b517–b519 the evidence is: a bind in its **own** submission loads a program
(the init path has done it since stage 2b — `kIr3FsProbe` executes), and every
attempt to change the program from **inside** a drawing submission has been inert
or wedged. Two explanations survive, and they predict different next boots.

**H1 — the descriptor is latched, and our bind latches it too early (§7.23).**
fd3 writes `HLSQ_FS_CONTROL`, then `SP_FS_LENGTH_REG`, then `CTRL_REG0/1`, then
`OBJ_OFFSET`, then `OBJ_START` last. We write `OBJ_START` before the length. Under
H1 the init bind still *runs* a program because the SP reads the length at draw
time from a live register, but a re-declaration inside a draw commits a descriptor
whose length and stage control arrive after the latch — so nothing re-decodes.

**H2 — the bind must not share a submission with the draw.** This is the pattern
this port has always had: stage 2b uploads and fences in one submission, 2c and
2e/D4 draw in others. It is also what b344 tried to stop doing, and b344 is the
boot that wedged (`fences 2/4`).

**The oracle refutes H2 as a general rule, which is the useful part.** fd3 emits
program, constants, state and draw into **one** ring in one batch
(`fd3_program_emit` then `fd3_draw`) and works on the same silicon. So "a
submission cannot contain both a bind and a draw" is not a property of the
hardware — if H2 turns out to be what this driver needs, the cause is something
narrower than the submission boundary, most likely a race between the state writes
and a pipe that is already busy.

That makes **H1 the better-supported hypothesis and the cheaper boot**: it is a
reorder inside one function, no restructuring, and the oracle demonstrates the
same-submission model working *with that order*.

### The order of the next three boots

| boot | change | what a colour would mean |
|---|---|---|
| **b520** (staged) | arms 10–13, declarations in the current order | a declaration alone triggers a reload; the order never mattered |
| **b521** | the same bind, fd3's order, one variable | H1 — the latch committed before its data |
| **b522** | the bind as its own fenced submission, then the draw | H2 — and the cause is a race, not the boundary, because fd3 disproves the boundary |

**b523**, only if all three are white: `CACHE` + `CACHEINVALID` + a page holding a
different program. It is last because it changes the *mode* of the pipe rather than
the sequence, so it cannot share a boot with the others and its result would
explain nothing about them.

## 7.25 Another port: `square3ang/m0xnu`, and the three things that transfer

`https://github.com/square3ang/m0xnu` — XNU (iOS 9.3.5, `iPhone4,1` kernelcache,
patched at build time) running bare-metal on a **Galaxy S3 / Exynos 4412**, with
**Mali-400 MP4** driven by a Mesa Lima userspace bundle. Different SoC, different
GPU, different API (GLES, not Metal), and a different method: they patch a stock
kernelcache and hook by hardcoded kernel address, where this port rebuilds XNU from
source. So the ISA layer, the job format and the driver bundle transfer nothing.

Three things do.

### 1. What actually satisfies the display stack, stated as a condition

Their display note (`notes/display-driver.md`) works the layer map out from the
kernelcache and ends the IOMobileFramebuffer layer with one sentence:

> IOMobileFramebuffer userland: needs no changes, as long as `AppleMobileCLCD`
> reports 720x1280 and accepts swaps.

That is a checkable condition, and it is a cross-check for this port's `homescreen 0`.
`OP2Framebuffer.cpp` already implements exactly that surface — selectors 4 `SwapBegin`,
5 `SwapEnd` (struct `0x46c`, swap id at `+0x50`, IOSurface id per layer at `+0x54`),
6 `SwapWait`, 7 `GetID`, 8 `GetDisplaySize` — and already counts
`op2_fb_begin_count` / `op2_fb_end_ok` / `op2_fb_end_bad`. So the question "is the
pipe the reason nothing presents" is answered by data this driver already prints: if
`SwapBegin` keeps arriving and `SwapEnd` is accepted, the pipe is fine and the defect
is upstream of it — which is where the wallpaper `_CFRelease(NULL)` sits (§00).

### 2. The zero-tear shadow-latch rule

`tools/xnushim/disp.c` carries a rule this port has not written down, and it is the
same class of mistake as b512's `CTL_FLUSH`:

> NEVER release the previous scanout buffer until FIMD0 has genuinely latched
> `swap_target_pa` onto `SHD_VIDW00ADD0B0` (or `INTFRMPEND`). Skipping this check
> when `swap_begin` finishes past VSYNC causes backboardd to overwrite the live
> scanout buffer mid-frame (flickering/tearing).

The mechanism they use is the part worth copying: after programming the new address,
**read the shadow register back** (or poll the frame-pending bit), bounded by a
deadline, and if it has not latched, **defer the completion** (`can_complete = 0`)
rather than reporting the swap done. A swap that completes before the hardware has
taken the buffer is a lie the compositor then acts on — it reuses the old surface.

This port's vsync timer presents frames into panel memory from `SwapEnd`; whether it
waits for a latch is a question worth asking before the first per-frame render,
because the failure it produces (tearing, flicker) looks exactly like a timing bug
and would be chased as one.

**It does not wait.** `op2_fb_kick_panel()` guards with *time*, not with the
hardware: if less than 280,000 ticks have passed since the last kick it `IODelay`s
the difference (capped at 15 ms), then writes the flush. There is no read-back of a
shadow register and no deferral — the swap is reported complete on the assumption
that 14.6 ms is long enough. For the one-shot handoff this was written for, that is
adequate; for a per-frame composite it is the primitive m0xnu's comment warns
against, and it would fail as tearing rather than as an error. Worth fixing before
F5, not during it.

### 3. The split that answers F4b-2a's endgame

They build the GPU command stream **in userspace** (Mesa Lima writes the job
descriptor) and the kernel driver only submits it. That is not an accident of Mali;
it is what makes per-draw state changes cheap — the userspace side owns the whole
stream, so a program change is just more stream.

This port does the opposite: the ring is built in the kernel by
`op2_c3_sysmem_stream_d()`, and `A306_D4_BIND_IN_DRAW` decides whether a bind may
appear in it. If b521/b522 conclude that the SP can only be rebound in a submission
of its own, the consequence is architectural and this is the shape it takes: **one
bind submission per pipeline change, then the draw submission** — a split the plugin
already has the information to request, because it sees the pipeline being created.

### What to ignore

- The hardcoded kernel addresses (`0x80332405` for `IOService::start`, etc.) — they
  are offsets into one specific kernelcache and mean nothing in a source build.
- `gpu/mali400/*` — Mali's job descriptor has no instruction store, no `OBJ_START`,
  no buffer mode; nothing there speaks to §7.23/§7.24.
- `notes/display-driver.md`'s own header: **"Nothing here is tested on hardware."**
  It is static analysis of the kernelcache. Treat it as a design hypothesis, which
  is why only its *conditions* are used above and none of its numbers.

## 7.26 The `homescreen` counter has never fired — checked, not assumed

Several sections here report `booted to homescreen: 0` as if it measured the device.
It does not, and the check is cheap enough that it should have been done first:

- **Of the 723 boot and build logs in `out/`, not one contains the string
  `homescreen`** — not `booted to homescreen`, not any variant. `grep -il homescreen
  out/*.log` returns nothing.
- The line is not in the kernel source either; the only occurrences of the word there
  are comments citing `docs/milestone-19-lockscreen-homescreen-verified.md`.
- **That document is not in the tree.** `docs/` holds `00`–`12`; there is no
  `milestone-19*` anywhere under the repo. So the verification it names survives only
  as a citation in those comments.

What that does and does not support:

- **It does not support "the port has never drawn a home screen."** The home screen was
  observed on the panel before the GPU work began. A counter that never fires cannot
  contradict an observation.
- **It does not support "nothing is wrong either."** During the GPU boots the panel
  shows the test output — the F4a fill and the F4b-1 quad — because this port's own
  display path drives the scanout while those boots run. The home screen genuinely is
  not visible *during them*, and that is the GPU path owning the panel, not a failure
  to boot.

So the correct reading of `homescreen: 0` is: **this instrument has never produced a
value.** A line that can never print is not evidence of absence, and a line that never
fires is not evidence of presence either — neither direction is available from it, and
the only instrument that has ever answered this question is the panel.

## 7.27 b520: the declarations are not the trigger, and the whole bind wedges the CP

b520 asked one question four ways, on top of the address pair b517 proved safe: which
part of a *bind* makes the SP reload its instruction store, given that a drawing
submission can change the constants but not the program (§7.22)?

**Answer: none of them. And the bind itself deadlocks the pipe.**

The measurement, from `/tmp/b520-live.log` (1,005,823 B). The runner was killed at
12 m 59 s during its verdict phase, so these numbers are reconstructed from the capture
by hand — the log is the measurement, and it is complete.

| arm | what it adds | fences | first pixel |
|---|---|---|---|
| 0–5 | the b518/b519 baseline | 4/4 | `0xffffffff` |
| 6 | const block moved to page+128 | 4/4 | **`0x0000ffff` CHANGED** |
| 7–9 | shader load, direct and indirect | 4/4 | `0xffffffff` |
| 10 | `HLSQ_VS/FS_CONTROL` stage control | 4/4 | `0xffffffff` |
| 11 | `SP_FS_CTRL_REG0/1` | 4/4 | `0xffffffff` |
| 12 | both together | 4/4 | `0xffffffff` |
| 13 | the whole bind, then the safe pair again | **0/4** | `0x00000000` |

Arm 6 is the boot's own control and it still works — `0x0000ffff`, the FS probe's own
arithmetic, predicted to the byte. So the instrument was live for the whole sweep and
the constant path was never in question. Arms 10, 11 and 12 each produce **exactly the
arm-9 baseline**, with the pipe retiring every fence. A stage being *declared* is not
what makes the SP re-read the program.

**The second finding is the more useful one.** Arm 13 does not merely fail: it takes the
CP down and the pipe never comes back. Every one of the 39 draws logged after it reads
`fences 0/4 changed 0/0`, to the end of the boot. This is b344's hang, reproduced inside
a context where every other part is individually known safe.

**And it silently deletes the replication.** The plugin's arm sweep runs **ten** times
per boot (five per process, two processes), not twice — 140 arm lines, 10 per arm. Only
**pass 1** is live; every later pass reads `0/0` from its arm 0 onward. That looks like
the two processes agreeing and it is silence: the pipe was already dead when the second
pass began. The rule this belongs to is already in the record — *a hang and a clip look
identical in a count* — and this is its sharpest form: **an arm that wedges the pipe
destroys every measurement after it, including the one that was supposed to replicate
it.** A boot containing the whole bind yields exactly one valid pass, and that pass must
be read from its position in the log, not from the total.

**What the wedge localises.** The bind's declarations are individually safe (10–12, all
4/4). A shader upload alone is safe (b518 arm 7, 4/4). `SP_FS_PVT_MEM` is emitted on
every draw already, so it is not the candidate it looked like. What is left is the one
thing b520 deliberately did not vary: the **order**. fd3 writes the stage control, then
the length, then the control registers, then `OBJ_START` **last** as the latch; this
driver writes `OBJ_START` before the length and the stage control last (§7.23). A latch
committed before its data is exactly the shape of thing that deadlocks a state machine.

So the wedge is not a nuisance that invalidated the boot — it is **evidence for the
order hypothesis**, and it makes b521 the highest-value next boot rather than a
consolation. b520 excluded one candidate and promoted another in the same submission.

## 7.28 b521: the order was not the cause — a bind in a drawing submission is fatal

b520 left one candidate standing: the bind's **order**, which is inverted against
fd3 (§7.23). b521 changed that and nothing else. Arm 13 calls a new
`op2_c3_shader_bind_fd3()` which emits the same values in fd3's sequence, taken from
`fd3_program.c` (25.0.7) rather than from memory:

```
HLSQ_CONTROL_0..3
HLSQ_VS_CONTROL, HLSQ_FS_CONTROL
SP_VS_LENGTH_REG
SP_VS_CTRL_REG0, 1, PARAM
SP_FS_LENGTH_REG
SP_FS_CTRL_REG0, 1            two dwords, NOT three
SP_VS_OBJ_OFFSET_REG, 2       OFFSET then OBJ_START -- the latch, last
SP_FS_OBJ_OFFSET_REG, 2       OFFSET then OBJ_START -- the latch, last
```

`op2_c3_shader_bind()` was left untouched, so the init stream and the baseline arms
are unchanged and comparable.

**Result: arm 13 wedges exactly as before.** `fences 0/4`, `changed 0/0`, and every
draw after it reads `0/4` to the end of the boot — the same signature b520 produced
with the driver's own order. The kernel line confirms the arm ran the new path:
`b521 arm 13 declares hlsq 0 ctrl 0 bind fd3`.

So the order is not what wedges the CP. A bind issued inside a drawing submission is
fatal on this part **whatever its sequence**.

**And the boot confirms it against itself.** The runner counts arm 6 — the constant
path's liveness check — and expects two, one per process. b521 reports
**`arm 6 CHANGED: 1`**. Exactly one pass in the whole boot saw a pipe that could still
retire a fence; every other pass, in either process, measured a dead one. That is the
§7.27 rule showing up as a number instead of a caution: after the wedge, the
replication is not agreement, it is silence, and the only valid reading is pass 1.

**What F4b-2a has now excluded, one variable at a time:**

| candidate | boot | result |
|---|---|---|
| the address pair (`OBJ_START`+`OBJ_OFFSET`) | b517 | safe, inert |
| a shader load, direct transport | b518 | inert |
| a shader load, indirect transport | b519 | inert |
| the declarations (stage control, `CTRL_REG0/1`, both) | b520 | inert, pipe live |
| the bind's **order** | b521 | **still wedges** |

Five mechanisms, five separate boots, one surviving conclusion: **the program cannot
be placed by anything the drawing submission emits.** That is not a defect in the
stream — it is the shape of the part. The SP takes its program at bind time, and a
bind is not something a draw may contain here.

**This closes the draw-time route and settles what F4b-2a must be.** The rung asks for
the fragment **name** to select the program. The name reaches the kernel on every
draw (`F4b-2a fs "ca_uber_fragment_lp0_cp0_fo1" prog 1 where 0`), so the mapping is
already there; what is missing is that the program is written to the FS's own page
**once, at init** (line 4898) and never changes. The correct implementation is
therefore to select **at init**, before that page is written — per-name, not
per-draw. That is what the rung literally asks for, and b517–b521 have now shown, five
different ways, that the per-draw form cannot work.

The remaining open question is narrower than it was: whether the selection can be
deferred to *pipeline creation* rather than kernel init, since SpringBoard names the
pipeline after boot. If the page can be rewritten and the bind re-issued in a
**submission of its own** before the draw, the ordering problem disappears — that is
the b522 idea, and it is now the only draw-adjacent route left.

## 7.29 b522: the page the FS executes cannot be rewritten either — the fetch is cached per address

b517–b521 all concluded "a draw cannot replace the program". Before accepting that,
one gap had to be checked: **every one of those arms wrote a page the FS does not
execute.**

b518 proved by arithmetic that the fragment stage runs `kIr3FsProbe` from offset 0 of
`fShaderFsVirt`, and line 4976 writes that page **exactly once, at init**. But the arms
wrote `gOP2FsPageVirt` — a different page — and moved `SP_FS_OBJ_START` to point at it.
If the FS ignores `OBJ_START`, those writes landed where the SP never reads, and "no
effect" was guaranteed before the boot started.

b522 stopped moving the pointer and wrote the page the SP is already executing. Arm 9
carries the only name whose program is a *different colour* (`fo2` → `kIr3Quarter`,
0.25, expected `0x40404040`), so it is the only arm where "the page changed" and "the
output changed" can be told apart. Every other arm restores `kIr3FsProbe`, so no arm is
explained by the one before it.

**The write is confirmed in the log, with the right program:**

```
OP2 GPU8916 F4b-2a: b522 wrote the EXECUTING page 0x91b3c000 with the
SELECTED program (where 9, prog 2)
```

**And the output did not move: arm 9 still reads `0xffffffff`.** The write happened, to
the right page, with the right program, and the SP did not see it.

That is the project's own rule arriving where it had never been applied — *the fetch is
cached per ADDRESS* — and it explains the whole b517–b521 series without any need for
a mysterious latch: every one of those arms either rewrote an address the SP had
already executed, or moved a pointer the FS ignores.

**Arm 13 was retired in this boot and behaved as an inert control** — `fences 4/4`,
`0xffffffff`, no wedge. With the wedging arm gone the arm sweep is measurable in both
passes for the first time since b519.

**But the boot then panicked, and it must be recorded as unattributed.** After the
seventeenth page write, and after a *successful* control draw (`fences 4/4`,
`changed 4096/4096`, `first 0xffffffff`), the kernel took a data abort
(`x2 = x3 = 0x80`, i.e. a 128-byte copy) and the dump was truncated by the death of the
console. Two explanations fit and the evidence does not yet separate them:

- **latent, exposed by progress** — b520 and b521 wedged the pipe at arm 13, so no real
  draw ever *executed*; b522's draws do execute, and the fault is in the render path
  those boots never reached. The plugin's own draw had already returned an error
  (`OP2 METAL: F4b: draw -> kr 0xe00002bc`) before the control draw succeeded;
- **mine** — the page write added in this boot.

The memcpy itself is unlikely to be the site: it ran and logged **seventeen** times
successfully before the fault, and the fault lands after a draw completes rather than
inside `drawPrepare`. But "unlikely" is not "measured", and this project does not accept
that. **The separating boot is the same kernel with the page write removed and arm 13
still retired** — if it panics too, the fault is pre-existing and the wedge had been
hiding it; if it does not, the write is the cause and b522's result needs re-reading.

The arm measurements above stand either way: they were all taken before the fault, and
arm 6 was still `0x0000ffff`.

**Both in-draw routes are now closed, for different reasons:**

| route | why it fails |
|---|---|
| rewrite the page the FS executes | cached per address — b522, logged and measured |
| move `OBJ_START` to a different page | the FS ignores it — b519 arm 9 pointed at a page holding 0.25 and the box did not move |

So the program is fixed by whatever runs at **init**, and nothing a draw emits can
change it. What has *not* been tested is the one configuration that differs in kind
rather than degree: **a bind in a submission that contains no draw.** Every bind this
project has issued inside a live drawing context has either been inert or wedged; a
standalone bind submission is a different question, and it is now the only one left.

## 7.30 b523: the panic is pre-existing — the wedge had been hiding a fault in the surface path

b522's arm-9 measurement was sound but its boot died, so the death had to be attributed
before anything could rest on the result. b523 is the separating control: **the same
kernel with the page write removed and arm 13 still retired.** One variable.

**It panics identically** — kernel data abort, `x2 = x3 = 0x80`, at essentially the same
point in the boot. So the page write is exonerated and **b522's result stands unchanged:
the fetch is cached per address.**

The mechanism is visible in the counts, and it is the more important finding. The code
that runs after a control draw has a guard:

```
if (ctl.landed != 4U) {  "NO SURFACE VERDICT" ... return true;  }
s = op2_surface_copy(id);            <-- the fault is at or after here
```

| boot | control draws | "NO SURFACE VERDICT" early returns |
|---|---|---|
| b520 | 153 | 149 |
| b521 | 236 | **237** |
| b523 | 17 | **0** |

In b520 and b521 the pipe was wedged, so every control draw failed to retire, the guard
fired every time, and the function returned **before touching the surface**. In b523 the
pipe is alive, the control draw retires `4/4` every time, the guard passes, and the code
reaches `op2_surface_copy()` — where it aborts.

**So the wedge was not only costing measurements; it was masking a fault.** Every boot
from b520 back has been running with a dead pipe that short-circuited the surface path
before it could fail. The moment the pipe works, the surface path faults.

**What this means for F4b-2a.** The rung is no longer blocked on the program — it is
blocked on this. Per-name selection is now understood: the fetch is cached per address,
so the page cannot be rewritten in place; a different address needs a bind, and every
bind in a live drawing context has been inert or fatal. But none of that can be tested
while a working pipe kills the kernel on the first real draw. **The next boot is not a
shader boot — it is this fault.**

Two things make it tractable: it is deterministic (two boots, same signature, same
place), and it is localised to one function's tail. The `x0 == x1` in the dump — source
and destination the same register pair — with a 128-byte length is a shape to read
carefully rather than guess at, and `op2_surface_copy()` is the first thing to examine.

## 7.31 b524: the overflow was the panic, and the fix reaches a second wedge at the ring

### The fault §7.30 pointed at was one frame too late

§7.30 closed with "`op2_surface_copy()` is the first thing to examine". It is not.
`op2_surface_copy()` is a locked table lookup and a `retain()`; with a 128-byte copy it
cannot fault. The log had already named the fault, two lines before the abort:

```
OP2 GPU8916 F4b: surface target holds 128 dwords, too small for a 64 box (4096 dwords)
OP2 PANIC: Kernel data abort.
    x0: 0xfffffff000801000  x2: 0x00000080  x3: 0x00000080  x8: 0x0000000000001000
```

`x8 = 0x1000 = 4096 = box * box`; `x2 = x3 = 0x80 = 128` = the surface's own size;
`x0` = the surface's kernel address. And the writer is the b515 sentinel:

```c
if (gOP2FsArm) {
    for (q = 0; q < box * box; q++) kb[q] = 0xa5a5a5a5U;   /* 4096 dwords */
    op2_flush_dcache((vm_offset_t)kb, (vm_size_t)(box * box) * 4U);
}
```

4096 dwords written into a buffer holding 128 — 16 KB into 512 bytes. **The refusal
came from `drawInto`, which is called after this loop.** A guard that runs after the
write cannot prevent the write. That is the whole bug, and the "too small" line was
printed by the very function that was asked to protect a buffer the caller had already
overrun.

The fix is to move the same test in front of the first store, against the same `total`
`drawInto` would have tested — not a second opinion, the same test relocated:

```c
region = box * box;
if (gOP2FsArm && total < region) { "b524 surface %u (%ux%u pitch %u) holds %u dwords,
    too small for a %u box (%u dwords) - ... refusing" ; return false; }
```

**b524's answer: no panic.** `panic lines: 0`. The data abort is gone, and a surface too
small is now a refused measurement that the verdict can read.

### What the boot then produced: the first complete live-pipe arm table

One instrumentation change came with the fix, and it changed no behaviour: the control
line now carries `ARM where %u prog %u`. It had to. With the surface leg refused, the
**control draw is the only measurement an arm produces**, and until now that line did
not say which arm it belonged to — the arm's answer could only be recovered by counting
lines backwards through two processes' interleaved output, which is exactly how b520's
140 arm lines were first misread as "the sweep runs twice". `where 99` means "not an
arm", so a stale `gOP2FsWhere` cannot masquerade as a live one.

| where | prog | count | first | changed | fences |
|---|---|---|---|---|---|
| 0–5 | 1 | 2 each | `0xffffffff` | 4096 | 4/4 |
| **6** | 1 | 2 | **`0x0000ffff`** | 4096 | 4/4 |
| 7–8 | 1 | 2 each | `0xffffffff` | 4096 | 4/4 |
| 9 | 2 | 1 | `0xffffffff` | 4096 | 4/4 |
| 9 | 2 | 1 | `0xcdcdcdcd` | 0 | **0/4** |
| 10 | 1 | 1 | `0xffffffff` | 4096 | 4/4 |
| 10 | 1 | 1 | `0xcdcdcdcd` | 0 | **0/4** |
| 11–13 | 1 | 1 each | `0xffffffff` | 4096 | 4/4 |

Pass 1 completed all fourteen arms with a live pipe — 14 of 14 at `4/4`, `changed
256/4096` on the surface, and **arm 6 the only one whose value moved** (`0x0000ffff`,
its constant block holding a texture coordinate). That is the F4b-2a baseline the rung
has never had: every line attributable by name, one variable per arm, no wedge, no
panic. **Arm 13, retired, is inert** — `4/4`, `0xffffffff` — which is what "retired"
should look like and had not been demonstrated before.

It also confirms the rung's standing result from the other side: arm 9 names
`ca_uber_fragment_lp0_cp0_fo2` (prog 2), the name is accepted, and the control still
reads `0xffffffff` — the program `kIr3FsProbe`. **The name selects nothing that
executes.**

### The new fault: the draw at WPTR = 0, and a ring that cannot recover

Pass 2 got through nine arms and then died. The transition is exact:

```
control ... RPTR=151 WPTR=151 start=0 w=151
control: fences 0/4 rbbm 0x80004001 busy HI,CP_NRT,GPU rptr 151 wptr 151
control: tail wait=0 zpass=0 flush=0 ... -- parked at CP_WAIT_FOR_IDLE:
    the PIPE never went idle, so the draw is holding it
```

`start=0` is the **only** `start=0` in the entire boot. `RPTR=151 = WPTR=151`, so the CP
fetched the whole 151-dword stream; it then parked at `CP_WAIT_FOR_IDLE` because the 3D
pipe never went idle. `wait=0 zpass=0 flush=0` — nothing after the wait executed.

So the pipe dies at the first stream that begins at ring offset 0, after 23 clean draws.
**This is a second, independent wedge.** It is not arm 13's: arm 13 wedges on the 14th
draw of a ring cycle, and b520 and b521 reproduced it with two different bind orders,
while this one needs 23 draws to appear and no bind at all. It was simply never reached
before — every earlier boot wedged at arm 13 or panicked at draw 17, both before the
ring's first wrap.

What happens next is worse than the wedge, because it is permanent:

```
control: CP did not catch up (RPTR=176 WPTR=74244) - appending anyway
C3Y: ring full: WPTR=74244 + 1024 > 16384
control: ring full (need 1024 dwords, ring 16384)
```

The driver wrote `start + w = 302`; the register reads back **74244**. `RPTR` freezes at
176. And `op2_c3_ring_wrap()` then latches it:

```c
if (wptr >= A306_RB_CP_DWORDS) { *wptrIn = wptr; *padOut = 0U; return 0U; }  /* gives up */
```

Once WPTR is past the ring size, the wrap helper **declines to wrap**, `ensure_room`
returns 0, and `op2_gpu_ring_append` reports "ring full" for ever. **138 arm lines after
this point read `changed 0/0` — that is silence, not agreement**, and the same is true
of the 42 guard passes that follow. The sweep is not re-measuring anything.

Two things the boot cannot say, and both are instrumentation gaps rather than results:

- **Whether WPTR = 0 was a wrap or a reset.** There is no wrap accounting anywhere in
  the log — `gOP2C3Wraps` is printed by the fill path only, and `op2_c3_ring_wrap` logs
  nothing. `start=0` is the only evidence, and it does not distinguish the two.
- **What holds the pipe busy.** The CP reached the end of its stream, so the pad is not
  what the CP choked on; the draw is. But the boot cannot say whether the wrap pad left
  the 3D pipe in a bad state or the draw itself was the first one to hang.

### A count with a varying denominator

b524 ran **42** guard passes, not the 10 that b520 ran and that the memory carried
forward. The sweep is one pass per plugin load, and how many processes load the plugin
varies per boot (`plugin loaded (pid 46 backboardd)` and others). So "140 arm lines" is
not a valid expectation and the b524 verdict printed the right number for the wrong
reason. A count without its denominator misreads in both directions; here the
denominator is not a constant of the port.

### What the next boot must be

Not a shader boot, and not a bind. **Instrument the wrap, and change nothing else**:
log WPTR before `ensure_room`, whether it wrapped, the pad length and the pad's first
dword, RPTR at the wrap, and RPTR after the pad is consumed. That separates "the pad
leaves the pipe busy" from "the first post-wrap draw hangs", which is the one question
standing between this port and a compositor that draws more than 23 frames.

## 7.32 b525: the pad is an odd number of zero dwords, and that is a desync

### The instrument

b524 could not see the wrap: `gOP2C3Wraps` is printed by the fill path only and
`op2_c3_ring_wrap` logs nothing, so `start=0` was the whole of the evidence. b525 changes
nothing behavioural — the same two calls, in the same order, with the same arguments —
and only reads what was previously discarded:

```
b525 ring draw N (what): wptr W rptr R need N pad P wrap W start S   /* first 40 draws */
b525 WRAP draw N (what): at A pad P odd O hdr H rptr R -> wptr W start S
```

`ensure_room`'s return value had been `(void)`-discarded; it is now the answer to "did this
draw wrap".

### The ring's accounting, which b524 could not supply

| draw | wptr | rptr | pad | wrap |
|---|---|---|---|---|
| 0 | 6333 | 6333 | 0 | 0 |
| 24 | 9873 | 9873 | 0 | 0 |
| 39 | 15224 | 15224 | 0 | 0 |
| **40** | **15375** | 0 | **1009** | **1** |

Two things this settles. **`wptr == rptr` at every single draw** — the CP fully caught up
after each submission, so the pipe was healthy and nothing was accumulating. And **WPTR
advances by the stream length (~144–161 dwords), not by the 1024-dword reservation**, so
a ring cycle holds about a hundred draws; the wrap came at draw 40 only because the boot
had already spent 6333 dwords before the first one logged. b524's `start=0` at draw 24 was
the same event, reached sooner because that boot's surface leg was refused and its draws
were shorter.

### The hypothesis, and it holds

Both pad variants are compiled out (`A306_D4_TYPE2_PAD = 0`, `A306_D4_NOP_PAD = 0`), so
`op2_c3_ring_wrap` writes `pad` **zero** dwords. A zero dword is not a skip: this file's
own encoder says `cp_type3_packet(op,cnt)` stores `cnt-1`, so a zero dword is a **type-0
header with one payload dword — a two-dword packet**. Consecutive zeros therefore pair up:

- pad **even** — the last pair is (4094, 4095), and the CP arrives at `ring[0]` on a
  packet boundary;
- pad **odd** — the last header is at **4095** and its payload is `ring[0]`, so the CP
  eats the first dword of the next stream and decodes everything after it one dword late.

`pad = 16384 - wptr`, so the pad is odd exactly when `wptr` is odd. The prediction was
therefore sharp, and the boot returned it:

```
b525 WRAP draw 40 (control): at 15375 pad 1009 odd 1 hdr 0x00000000 rptr 0 -> wptr 0 start 0
    -> control fences 0/4   first 0xcdcdcdcd
control: tail wait=0 zpass=0 flush=0 ... parked at CP_WAIT_FOR_IDLE:
    the PIPE never went idle, so the draw is holding it
```

`pad 1009` is odd, `hdr 0x00000000` is the type-0 header the pad opens with, the draw
that followed retired **0 of 4** fences and left the window at its untouched prefill
(`0xcdcdcdcd`), and the CP parked at `CP_WAIT_FOR_IDLE`. Then `ring full` 990 times.
**No panic** — 0 lines.

### What this boot cannot separate, and must not be read as separating

There was **one wrap in the boot**. So "an odd pad desyncs" and "any wrap kills the pipe"
predict the same observation here. The mechanism is consistent, the encoding supports it,
and the parity was predicted before the boot — but it is not yet *separated*. **b526 is
that separation**: pad to an even count and leave everything else alone. If the pipe
survives the wrap, the odd pad was the cause; if it dies again, the wrap itself is, and
the search moves to what the CP does at the boundary rather than to the pad's parity.

The fix itself is one rule, and it is the same one the disabled type-2 branch already used
for the ring's last dword — a **self-contained one-dword packet at 4095**, which the init
prefill already writes into every filler cell:

```c
uint32_t zpad = pad & ~1U;                       /* even, so every pair is whole */
for (i = 0; i < zpad; i++) ring[wptr + i] = 0U;
if (zpad < pad) ring[wptr + zpad] = cp_type3_packet(CP_NOP_OP, 1);  /* 4095 */
```

> **Corrected by §7.33.** b526 made exactly this change, verified it in the log
> (`zpad 1008`, `last 0xc0001000`), and the wedge was **unchanged** — same draw, same
> `0/4`, same `CP_WAIT_FOR_IDLE`, same 74244. The desync described above is a real defect
> of an odd-length pad and is now fixed, but it is **not** what holds the pipe. Read the
> mechanism here; do not read the causal claim.

## 7.33 b526: the pad's alignment was a real defect and NOT the cause

§7.32 concluded that an odd-length all-zero pad desyncs the CP. That is true of the pad,
and b526 fixed it — but b526 also shows it is not what kills the pipe, so the causal half
of §7.32 is withdrawn here rather than edited there.

**The fix is in the image and it ran.** One rule, the same one the disabled type-2 branch
already used for the ring's last dword: an even number of zeros, and a self-contained
one-dword NOP in the last dword when the length is odd.

```c
uint32_t zpad = pad & ~1U;
for (i = 0; i < zpad; i++) ring[wptr + i] = 0U;
if (zpad < pad) ring[wptr + zpad] = cp_type3_packet(CP_NOP_OP, 1);
```

The wrap line prints the ring's last dword, so this is verified in the log rather than
inferred from the source — `cp_type3_packet(CP_NOP_OP, 1)` is `0xc0001000`:

```
b526 WRAP draw 40 (control): at 15375 pad 1009 odd 1 zpad 1008 hdr 0x00000000
    last 0xc0001000 rptr 0 -> wptr 0 start 0
    -> control fences 0/4   first 0xcdcdcdcd
```

`zpad 1008` — the even count. `last 0xc0001000` — the NOP is in the ring's last dword.
`last=zero` count: **0**. So the pad is now correctly terminated, and the pad length is
unchanged from b525 (1009, still odd) because it is derived from WPTR — which means this
is a controlled comparison of **content only**, not of a luckier parity.

**And the failure is byte-for-byte the same as b525:**

```
control: fences 0/4 ... RPTR=151 WPTR=151 start=0 w=151
control: tail wait=0 zpass=0 flush=0 ... parked at CP_WAIT_FOR_IDLE:
    the PIPE never went idle, so the draw is holding it
control: CP did not catch up (RPTR=176 WPTR=74244) - appending anyway
C3Y: ring full: WPTR=74244 + 1024 > 16384
```

Same draw, same fences, same untouched prefill, same park, same 74244. So:

**The odd-pad desync is refuted as the cause of the wedge.** It was a genuine defect — an
odd pad really does end its last packet at dword 4095 and eat `ring[0]` — and it is now
fixed. But the pipe dies at the first post-wrap draw whether the pad ends on a boundary or
not, so alignment was not what held it.

### What the negative result buys

The pad is off the suspect list, and two things remain, in order of cheapness:

1. **The pad's effect, not its alignment.** The pad still writes ~504 type-0 packets, and
   a type-0 packet is a *register write* — 504 writes to register 0, immediately before a
   3D draw. The disabled `A306_D4_NOP_PAD` branch replaces all of that with a single
   type-3 `CP_NOP` whose count covers the whole pad, so the CP skips it without touching
   the register file. If the wrap then survives, the zero pad's register writes were
   perturbing the 3D pipe; if it still dies, they were innocent.
2. **The wrap itself.** If (1) fails, the fault is the boundary transition, and the next
   probe is the CP's own position across it rather than anything the driver writes.

One thing §7.32 read as an anomaly is now explained, and it was never one: `rptr 0` in the
wrap line is read at the *end* of `op2_c3_ring_wrap`, after the pad is published and the
drain poll has run. It is the CP sitting at the start of the new cycle — the wrap working,
not failing.

`A306_D4_NOP_PAD` has a history worth respecting: b457 enabled it and the CP consumed the
pad and then stalled 80 dwords into the next stream. That was the fill path, with a
different submission shape, and it is a reason to read the result carefully rather than a
reason to skip the test.

## 8. The ladder from "it loads" to "the wallpaper renders"

Each rung is a boot, and each rung's test can fail.

| rung | change | test |
|---|---|---|
| **F1** | return non-nil for every `new*` / `*WithDescriptor:` and log every call | the log carries the full call sequence CA issues for one wallpaper, in order — **DONE in b493/b494** (25 calls, table in §7) |
| **F2** | record that sequence into a display list instead of discarding it | the log prints the recorded list: pipeline function name, vertex buffer bytes, textures, draw call, viewport, scissor — **DONE in b494** (four names, two indexed draws, real quad geometry) |
| **F3** | `newTextureWithDescriptor:iosurface:plane:` resolves the surface to a physical address via `OP2_KMD_SURFACE` | **DONE in b495** — the plugin names the surface by id and the kernel prints `phys`, `contig`, `below4g`; the stride matches the create line. The original test ("matches the address the framebuffer is scanning out") was wrong: **no surface is ever the scanout buffer**, every one is offscreen |
| **F4a** | `commit` translates the display list into a CP ring submission and returns a fence — **the plumbing only**: single-word `CP_MEM_WRITE` packets, no shader, no geometry, no state group | the fence completes, `rptr` advances, and a known fill value appears in the surface — **DONE, b497 for the pixel and b499 for the repeatability**. b497 wrote 8 KB into surface id 2, read all 2048 dwords back as `0xff0000ff`, and the panel showed a blue line: the first GPU-produced pixel in this port. b499 then landed **8 of 8 chunks with 32/32 fences and 0 wrong**, which is the version that matters — the chunk that only works when its ring offset is zero is not a working path, and b498 showed the index bug behind it. A draw would have tested the fill **and** a shader, a state group, a geometry and a rasteriser — five more things that can each look like "the fill did not land" |
| **F4b** | per-name ir3 (or PM4) shaders for the names in the b494 display list, driven by that list | a vertex program runs, a fragment program runs, and the surface's contents change in a way the CPU can attribute to the geometry — not to a fill. **Split in two, because the first half was already true:** F4b-1 (b511) = the pipe draws into the surface at its own stride, and b513 put that quad on the panel as a correctly proportioned white square. F4b-2a (b514–b519) = the **fragment** name selects the program (`fo0` → `0xffffffff`, `fo1` → `0x80808080`, `fo2` → `0x40404040`, an unknown name **refused by name**), so the mapping is per-name rather than per-index — **OPEN, but the pipe is no longer opaque**: b518 proved by arithmetic that the running program is `kIr3FsProbe` (`0x0000ffff` from a moved constant block, predicted to the byte) and that it lives on the FS's **own** page, so b514–b517 were rewriting a slot nothing reads; b518 also showed a **direct** `CP_LOAD_STATE type SHADER` in a drawing submission is inert, which is the form b408 had concluded from. What is proved: the refusal by name, the selection logic, and which program actually executes. What is not yet proved: that a program placed by the *name* runs. b519 asked that with an **indirect** shader load and the answer was no — the load was emitted, from a page holding 0.25, and the box did not move (§7.22). b520 bisected what a bind *declares* and excluded that candidate (arms 10–12 sit on the baseline with the pipe live), while the whole bind wedged the CP; b521 then put that same bind in **fd3's order** and it **still wedged** (`fences 0/4`, every later draw `0/0`). Five mechanisms are now excluded one variable at a time — the address pair, a shader load in either transport, the declarations, and the order — so **nothing a drawing submission emits can place the program**. The rung therefore resolves to selecting the program **at init**, before the FS's own page is written: per-name, not per-draw, which is what F4b-2a literally asks for (§7.28). b522 then closed the last in-draw route: every arm had been writing a page the FS never executes (`fShaderFsVirt` is written once at init), and writing **that** page with a different program changed nothing — **the fetch is cached per address** (§7.29). So both in-draw routes are closed — rewrite = cached, `OBJ_START` = ignored — and the program is fixed by whatever runs at init. **b524 then cleared the blocker underneath all of it**: b522/b523's panic was the b515 sentinel writing `box*box` dwords into a surface holding 128, with the size guard inside `drawInto` — after the write; the check now runs before the first store and the boot takes **no panic**. That gave the first complete live-pipe arm table (§7.31): 14 of 14 arms `4/4`, arm 6 the only value that moves, **arm 13 retired and inert**, and arm 9 naming `fo2` still reading `0xffffffff` — so the name selects nothing that executes, now measured with a working pipe rather than inferred. **The one configuration never tested is a bind in a submission that contains no draw**, and it is no longer the next boot: b524 found a **second wedge at the ring's first wrap** (the draw at `start=0` parks the CP at `CP_WAIT_FOR_IDLE`, and a WPTR past the ring size makes `op2_c3_ring_wrap` refuse for ever), which caps the pipe at ~23 draws and must be instrumented before a compositor or another bind is worth attempting (§7.31). **b525 instrumented it and named it**: the ring's pad is `pad` ZERO dwords, a zero dword is a two-dword type-0 packet (`cp_type3_packet` stores `cnt-1`), and the single wrap in the boot took `pad 1009 odd 1 hdr 0x00000000` — an odd pad leaves a header at dword 4095 whose payload is `ring[0]`, so the CP eats the first dword of the next stream; that draw retired 0/4 and parked at `CP_WAIT_FOR_IDLE` (§7.32). One wrap per boot means "odd pad" and "any wrap" are not yet separated — **b526 padded to an even count and changed nothing else**, and the pad is now provably correct (`zpad 1008`, `last 0xc0001000`) with the **same** `0/4` and the same `CP_WAIT_FOR_IDLE`: so alignment was a real defect and **not** the cause, and the pad is off the suspect list (§7.33). What remains is the pad's *effect* — ~504 type-0 register-0 writes immediately before a 3D draw — and the wrap boundary itself. F4b-2b = the same for `vsName`, still carried but not yet selecting |
| **F5** | the recorded display list drives the frame — the VS consumes the recorded vertex buffer through VFD, the FS samples a texture through TPL1, and the composite blends | four tests, each one a constant-colour, constant-geometry path cannot pass: **change one vertex** in the buffer and the drawn shape changes; **change one texel** and that pixel changes; **overlap two quads** and the overlap is a blend, not the last quad; **two names in one commit** and one frame carries two different results. Each is falsifiable by the CPU alone — the buffer and the texture are ours to edit, and a path that ignores them produces identical pixels for any edit |

### F5 is written down before it is reached, because it sizes everything else

The four tests are ordered by cost, not by ambition. Test 1 needs no texture path
at all — it asks only whether the vertex stage reads the buffer we handed it. Test
2 needs the whole TPL1 path and nothing else. Test 3 needs two draws in one
submission. Test 4 needs the selection mechanism F4b-2a is still looking for.

What they share is the rule that makes them tests rather than demonstrations: **the
CPU must be able to change the input and predict the pixel.** A frame that comes
out right when the input is wrong is the failure this port keeps meeting — the
panel showed dashes for eleven boots while every instrument agreed on the buffer
we had written (§7.16). So each F5 test edits one dword of an input we own and
asserts the output *moves*, before it asserts the output is correct.

None of the four may share a boot with another. Two edits in one boot separate
neither, and the last one always looks like the cause.

**Test 1 is already writable, because the display list recorded the geometry.** The
first quad's vertices are in the recorded buffer as floats — `0.00 162.00 0.00 1.00`
— so the edit is one component and the prediction is arithmetic: move that `0.00`
by `+64.00` and the drawn edge must move by 64 × 480/1242 ≈ **24.7 px** on the
panel (§7.16's scale, the same one that turned the 64×64 quad into a 25 px square).
A picture that is identical before and after the edit is the falsifier: it means the
vertex stage is not reading the buffer, whatever the geometry on screen looks like.

F4a's boot also had to fix the ring's own contract, and the three defects are
worth keeping as a rule rather than a story (details in §7, b496): **a boot flag
that names a capability must be able to run it.** If satisfying the flag's
precondition requires three other flags, the flag is a request, not a control —
and a nested guard with no `else` will report nothing at all, which is
indistinguishable from success in a log that only prints what ran.

Rung F1 is the one that matters next, because everything after it is sized by
what it records. **b490 is F1**, and the two rules it has to obey come straight
from the asserts in §5: never return nil from a `new*` method, and never let
`MTLAddDevice`'s protocol asserts fire.

The one design decision that is already settled by the evidence: **the AIR in
`default.metallib` is never executed.** Our device is handed a function *name*
and asked for a pipeline. So F4 needs a hand-written ir3 (or PM4 shader) per
name CA actually uses — `ca_uber_vertex_lp0/lp1` and
`ca_uber_fragment_lp0_cp{0,1}_fo{0,1}` for the composite path, and `clear_vert`
/ `clear_frag` if the surface needs clearing — not an AIR→ir3 compiler.


## 7.34 b527: the instrument never fired, because the failure moved upstream of it

b527 asked where the 3D pipe goes busy across the wrap, and removed the `CP_ME_CNTL = 0`
write that the source had called the prime suspect since b460. It answered **neither**:
the boot produced **zero wraps**, so `op2_c3_ring_wrap` was never reached and not one of
the five `A3XX_RBBM_STATUS` snapshots was ever printed.

```
wraps taken:          0      (b525 and b526: 1 each)
st4 idle:             0
st4 busy:             0
me HALT set:          0
ring full:          512
control draws:        0
panic lines:          0
```

**A null result, not a refutation.** The `CP_ME_CNTL` removal is *untested* — it cannot
be credited or blamed for anything, because the code path containing it never executed.
That distinction is the whole content of this section.

**What the boot does show.** The GPU did initialise and it did reset the ring. The
periodic health line reports the stored post-init values:

```
OP2 GPU8916 C2: alloc=1 ring=0x91b60000 status=0x91b38000 rb=0x91b60000/0x0800000d
    me=0x00000000 exec=1 scratch=0xc0ffee01 mem=1 word=0xbeef5678
    rptr=5 wptr=5 fault=0x00000000
```

`rptr=5 wptr=5` — the ring starts healthy. And the reachability sweep retired its fence,
which is the one thing in the boot that proves the CP was alive:

```
OP2 GPU8916 C3S: ring[19..136] fences 8/8 alive=0xc3b20001 ... rptr=136
```

Then RPTR stops at **176** — 40 dwords later — and never moves again, while WPTR climbs
to **74244** with no wrap ever taken:

```
OP2 GPU8916 F4: CP did not catch up within 128 ms (RPTR=176 WPTR=74244) - appending anyway
OP2 GPU8916 C3Y: ring full: WPTR=74244 + 780 > 16384
```

74244 is b526's exact end-state, and 176 is where b526's RPTR also froze. That is not
retention across the reboot: the init line above shows 5/5 in *this* boot, and the timer
ticks are monotonic across the whole log, so the order is real. The CP parks at ring
offset 176 in both boots — once after a wrap, once before any wrap.

**So the ring filled from 5 to past 16384 without a single successful wrap**, and that is
the defect b527 uncovered by accident. `op2_c3_ring_wrap` logs nothing when it declines
(`wptr >= A306_RB_CP_DWORDS` returns early), and once WPTR is past the ring size it
declines for the rest of the boot — so "no wrap line" and "ring pushed past its own end
by appends that never asked" produce the same silence.

**The capture was also lossy in exactly the wrong place.** The host lost the console
between tick 4 and tick 10 — a 92-second wall-clock gap for 6 ms of kernel time, at the
USB hand-off — which is where the GPU init's detail lines live. `ring rewound`,
`ring PROGRAMMED` and `ME unhalt` are all absent from this log while the periodic C2
health line survived. That is why the init looked, for a while, like it had never run.

**The rule this boot costs:** *an instrument placed behind a gate you have not proved is
reached measures nothing.* b525's instrumentation fired because the wrap happened; b527's
did not because the failure moved earlier, and a log with no wrap line reads identically
whether the wrap was skipped or the ring never got there. b528 therefore has to make the
boot self-explaining **upstream** of the wrap: print the ring state at the top of
`drawInto` before the ring-full early return, print every append that returns `~0U` with
WPTR, and give `ring_wrap`'s decline branch the voice it has never had.

## 7.35 b528: the snapshots fired, and the wrap commits into a busy pipe

b527's five `A3XX_RBBM_STATUS` snapshots were written for a wrap that never happened. b528
took one, and they printed:

```
b527 PIPE at 15375 st0 80004001 st1 00000001 st2 80004001 st3 c000c001 st4 80000001
    me 00000000 00000000 00000000
names: after-pad HI  after-drain HI,GPU
```

**Bit 0 is not a busy bit.** The driver aliases it — `RBBM_STATUS_ALWAYS_ON` is
`RBBM_STATUS_HI_BUSY` — so the `HI` in the names line is the always-on bit and every
snapshot carries it. Reading the hex with that correction:

| point | value | pipe state |
|---|---|---|
| st0 entry, before the pad | `80004001` | **CP_NRT + GPU** — already busy |
| st1 after pad + flush | `00000001` | idle |
| st2 after `wait_idle` | `80004001` | **CP_NRT + GPU** — still busy |
| st3 after `WPTR = 0` | `c000c001` | CP_NRT + VBIF + GPU_NOHC + GPU |
| st4 after the drain poll | `80000001` | GPU |

**st2 is the finding.** It is read *after* `op2_c3_wait_idle()` returned, and the 3D pipe
is still running. `op2_c3_wait_idle` polls `CP_ME_CNTL.BUSY` — the microengine that walks
the ring — and the ME can be idle while the fixed-function pipe it just fed is not. So
every wrap since b524 has committed a new stream into a pipe that had not drained, and
the comment above `wait_idle` has claimed the opposite since b449: *"with BUSY clear the
CP has stopped walking the ring, so there is no window in which it could read a pointer
mid-stream."* True, and beside the point.

**A fence landing is not a pipe drain.** The fence is `CP_MEM_WRITE`, executed by the CP
when it reaches that packet; it proves the CP got there, not that the 3D work retired.
That is why 25 of 27 control draws retire `4/4` and the one after the wrap retires `0/4`:
the wrap is the only submission that arrives without the pipe having gone quiet first.

**`CP_ME_CNTL = 0` was inert, and b527's removal is now tested rather than untested.**
`me` reads `0x00000000` at entry, after the write's old site, and after the commit — HALT
was never set, so there was nothing for that write to re-enable. The removal is exonerated
as a cause and shown to have been unnecessary.

**And the pointer was never ours to blame.** All eight `CP_RB_WPTR` writers now route
through `op2_ring_publish()`, which logs the label, the value and RPTR:

```
#  who        w        rptr     flag
1  ib         11       5
2  sub-a      136      16
3  sub-b      93       144
...
24 sysmem-a   8209     8061
```

24 publishes, **zero out of range** — and the register later reads `74244` with RPTR
frozen at `176`. So no path of this driver wrote that value. b528 cannot say where it
comes from (the CP writing back, or a wedged read), but it can say it is not ours, which
removes the whole "who pushed WPTR past the ring" line of enquiry that b527 opened.

`b528 WRAP DECLINED` also gave the silent early-return a voice for the first time: four
refusals, all `wptr 74244 >= ring 16384, rptr 176`.

**b529 is the change this pays for:** `ring_wrap` waits for the *pipe* — polling
`RBBM_STATUS` until `GPU_BUSY` and `CP_NRT_BUSY` are clear on three consecutive reads, up
to 100 ms — and refuses to wrap at all if it will not drain. Three consecutive reads
because b528 saw st1 clear and st2 busy with no submission between them: the bits flap as
the pipe finishes, so one read is not an answer.

> **CORRECTION (§7.37).** The reading of `st2 80004001` below — that the wrap "commits
> into a busy pipe" — does not survive b530. That exact value, `ALWAYS_ON | CP_NRT | GPU`,
> is what `RBBM_STATUS` reads on every one of 56 drain attempts in a boot where 25 control
> draws retired `4/4` with `changed 4096/4096` and the CP never once failed to catch up.
> The bits are not a pipe-busy signal, so st2 never showed a busy pipe. What stands from
> this section: the snapshots fired, `me` is 0 throughout (so b527's removal was inert),
> and all eight WPTR writers were cleared with zero out of range.

## 7.36 b529: the wrap fix was never tested, but the GPU turned out not to be dead

b529 replaced the wrap's ME-only wait with a pipe drain (`RBBM_STATUS` clear on three
consecutive reads, 100 ms cap) and refused to wrap if the pipe would not drain. The boot
took **zero wraps** — so, for the third round running, the change is **untested rather
than refuted**. Nothing in the log can credit or blame it.

```
wraps taken:          0      (b528: 1)
pipe drained:         0
pipe STILL BUSY:      0
control draws:        4      (all 4/4)
ring full:          640
did not catch up:   320
panic lines:          0
```

**What the boot does establish, and it is worth more than the fix was.**

The arm sweep completed — every arm visible in the log retired `4/4`, the last of them
`arm 10 [ARM 9 + HLSQ STAGE CONTROL]`. Draws 15..23 walked the ring monotonically,
`wptr == rptr` at each one, from 8501 to 9722. The ring was healthy and the sweep worked.

Then SpringBoard loaded the plugin and made its first real Metal fill:

```
F4: CP did not catch up within 128 ms (RPTR=192 WPTR=74244) - appending anyway
C3Y: ring full: WPTR=74244 + 780 > 16384
F4: ring full (need 780 dwords, ring 16384)
```

and from that line on, 640 `ring full` and 320 `did not catch up`, **every one of them
carrying the same frozen pair**. Between draw 23's live read of `wptr 9722` and this
first read of `74244` there is no publish of ours — b528 put all eight on the record and
every one was in range.

**74244 is the same number in b526, b527, b528 and b529.** Four boots with different
histories produce the same WPTR on a 16384-dword ring. A value that does not depend on
history is not a value this driver's appends produced.

**And the GPU was never dead.** A later C3S sweep, at `t=156 s`, retired `fences 8/8`,
and the periodic health line kept reading `status=0x80004001`. So the boot did not end
because the hardware broke. It ended because nothing in the driver could put the ring
back: `op2_c3_ring_wrap` declines for `wptr >= CP_DWORDS`, `op2_gpu_ring_append`
refuses, and each is correct in isolation while together they make the fault permanent
for the remaining 300 seconds of the boot.

**A latent wild write, found on the way.** `op2_c3_ensure_room`'s room test was
`wptr + need <= A306_RB_CP_DWORDS` — an unsigned add on a value that is supposed to be
inside the ring. With `wptr = 0xFFFFFF00` the sum wraps to `0x2C` and the test **passes**,
so the caller appends "with room" and writes at `ring + 0xFFFFFF00`. That is the b515
sentinel's shape exactly: a bound checked in a form the fault can step around.
`op2_gpu_ring_append` had the same test in the opposite direction — `wptr + need >
CP_DWORDS` also wraps, so it returned `0xFFFFFF00` as a valid append position.

**The capture was lossy in a way that cost a measurement.** `b526 ring draw` printed 9
times where 24 were expected, `b528 ENTER` 0 times where 12 were, and
`b528 WRAP DECLINED` 0 times where 4 were — the console dropped them under the load of
170 plugin loads, and the 92-second USB hole at tick 4-10 took the rest. The image
contained every one of those strings; the lines were emitted and lost. **A log is not a
recording of everything the kernel said**, and this boot is the first where that
distinction changed the reading rather than merely annoying it.

**b530 is the change this pays for**, in one idea — *an implausible pointer is not a full
ring*: `ensure_room` range-checks WPTR before the room test and calls
`op2_c3_ring_resync()`, which publishes RPTR back as WPTR (safe precisely because a WPTR
the CP can never walk means no work of ours is outstanding), reads it back, and if the
register will not hold the value, re-establishes the ring the way `ringStart()` does.
Plus `op2_ring_publish` now reads the register back after writing it, which is the
measurement that settles the 74244 question: if the read-back is what we wrote, the
register is ours and the value came from elsewhere; if it is not, every `start` this
driver ever computed came from a register that does not hold what we put in it.

## 7.37 b530: the register is truthful, and the drain predicate can never pass

b530 was built to recover a ring whose pointer had left it. It never got the chance — no
`b530 RING RESYNC` line and no `b530 ring pointer out of range` line — because the pointer
never left the ring. Its own fix is therefore **untested**. But the instrument it added
answered two questions that were blocking everything else.

```
panic lines:             0
DRIFT lines:             0        (24 publishes, every read-back == the value written)
RING RESYNC attempts:    0
append range refusals:   0
control draws:          25        (all 25 retired 4/4)
ring full:            1162
did not catch up:        0        (b529: 320)
```

**1. `CP_RB_WPTR` holds what we write.** Every one of the 24 publishes reads back exactly
the value `op2_ring_publish` put in it. So the 74244 that four boots ended on was **not a
misread**. Something wrote it — and it was not any path of this driver, which b528
established by putting all eight writers on the record with zero out of range. The
remaining author is the hardware.

**2. `RBBM_STATUS`'s busy bits are not a pipe-busy signal on this GPU.**

```
56 x  b529 WRAP PIPE STILL BUSY rbbm 0x80004001 HI,CP_NRT,GPU
 1 x  OP2 GPU8916 alive: ... status=0x80004001 hi_busy=1
```

`0x80004001` is `ALWAYS_ON | CP_NRT | GPU`, and it is the value at **every** one of the 56
drain attempts — across the whole boot. In the same boot, 25 control draws retired `4/4`
with `changed 4096/4096 first 0xffffffff`, i.e. the pipe rasterised 4096 dwords to
`0xffffffff` 25 times, and `did not catch up` is **0**, i.e. the CP caught up every single
time. **A status register that reports "GPU busy" while the GPU is demonstrably drawing
and the CP is demonstrably caught up is not measuring what its bit is called.**

This refutes b529's fix **as a predicate** — `op2_c3_wait_pipe_idle` waits for bits that
are permanently set, so the wrap is refused for ever and the ring fills (`ring full` 1162,
up from 640) — and it **corrects §7.35**. b528 read `st2 80004001` after `wait_idle`
returned and concluded the wrap "commits into a busy pipe". The same value appears here
with the pipe provably working, so st2 never showed a busy pipe at all: it showed the
same always-on pair. **The conclusion in §7.35 that rests on st2 is withdrawn**; what
survives from that section is the part that does not depend on the bit — the snapshots
fired, `me` is 0 throughout, and the eight writers were cleared.

**3. The ring's own accounting was right all along.** Draws 0..39 walked WPTR monotonically
from 8501 to 15224 with `wptr == rptr` at every one, then the room check refused at
`15375 + 1024 > 16384` — a genuinely full ring, not a broken pointer. The ring holds about
42 draw-pairs, and the sweep is 40+, so the wrap is not an edge case: it is on the path of
every sweep.

**The obvious next move is already closed, and the source says so.** The pad is `pad`
ZERO dwords — ~504 TYPE-0 packets, each a write of 0 to CP register 0, executed one at a
time. b526 fixed their *parity* and never their *content*, so "make the pad one skipped
NOP instead" looks like the untested option. It is not: `A306_D4_NOP_PAD` and
`A306_D4_TYPE2_PAD` are both set to 0 in this file **because b457 and b458 each measured
them**, and each wedged the CP at `rptr 80 of 138`, inside a packet, with `me=0x20000000`,
while the zero pad at the same WPTRs stayed clean. Both encodings are closed by
measurement, not by neglect.

**b531 is therefore a different mechanism, and it is one that has never been tried: do not
walk a pad at all — re-establish the ring.** The sequence `ringStart()` uses at init
(`RB_CNTL`, `RB_BASE`, `WPTR = 0`) builds a working ring from nothing every boot, and
b530 already wrote it as `op2_c3_ring_resync()`. If reprogramming `RB_BASE` resets the
CP's internal read pointer, the wrap needs no pad, no drain predicate, and no type-3
packet: it is the same operation as boot, applied mid-boot. b531 calls it from the wrap,
logs RPTR on both sides, and drops the RBBM predicate — which is not a second variable but
the precondition for testing the first, since with it in place the wrap never runs.

## 7.38 b531: a null result of a new kind — the sweep never reached the ring's end

b531 was built to answer whether the ring can be re-established mid-boot. It was not
asked. **No `b531 WRAP` line was printed — and for the first time in five boots, this is
not because the ring filled up: the whole sweep finished 5,749 dwords short of the end.**

```
b526 ring draws:         30        (15 control, 15 surface — the 144-dword draws)
wptr at draw 0:        6333
wptr at draw 29:      10635
ring:                 16384
shortfall:             5749 dwords   (~19 more draw-pairs)
fences:                 115        (all 4/4)
b531 WRAP:                0
b528 WRAP DECLINED:       0
b530 RING RESYNC:         0
ring full:                0        (b530: 1162)
did not catch up:         0        (b529: 320)
panic lines:              0
arm verdicts:          14/14       (arm 6 the only mover: 0x0000ffff)
```

**This is a measurement, not a silence.** Every instrument that would have printed on the
wrap path is present in the image (`b531 WRAP`, `b528 WRAP DECLINED`, all four `b530 RING
RESYNC` strings — verified with `strings -a out/b531-b1.img`), and the path each guards
was never reached because **WPTR never got near `A306_RB_CP_DWORDS`**. The draws advanced
≈297 dwords per pair from 6333 to 10635 and stopped when the arm sweep ended at arm 13.
There was no wedge, no `ring full`, no missed fence: the ring has 5,749 dwords of headroom
left and the sweep simply ran out of arms first.

**Two separate instruments count draws in this boot and they do not agree, correctly.**
`b526 ring draw` counts every ring submission (30: 15 control, 15 surface, 144 dwords
each). The `control into the driver's own page` line is the *verdict* instrument and prints
15, each `changed 4096/4096` — a full-surface rasterisation. The arm table's `changed
256/4096` is a different surface (the 256-dword probe quad, not the 4096-dword control
page), so `256/4096` and `4096/4096` in one log are not a contradiction; they are two
different destinations. Any count quoted from this boot must name its instrument.

**So four consecutive boots (b529, b530, b531) have now failed to test their own fix, for
three different reasons**, and the reasons matter more than the fixes:

- b529: the fix's precondition (`RBBM` says drain) can never be satisfied — testable, and
  the fault was in the test.
- b530: the ring never left range, so the recovery never ran — a genuine null result.
- b531: **the ring never filled** — the experiment's premise (a sweep of 40+ draws always
  crosses 16384) was inherited from b520's ring occupancy and is false in this boot, where
  the sweep starts at 6333, not 0.

The occupancy is the variable that was never held. `wptr` at the first arm is whatever the
boot's earlier draws left behind — 6333 here — so the number of draws needed to reach the
wrap is `(16384 - start) / 148`, not a constant. **A test whose premise is "the ring will
fill" must measure the fill, not assume it.** The next boot must either drive the ring to
the end deliberately (repeat a cheap draw until `wptr + 780 > 16384`, which is exactly the
condition `op2_c3_ensure_room` already computes) or start the sweep at a known WPTR.

**What b531 did confirm, unchanged from b524–b526:** the arm table is 14/14 with all
fences 4/4, arm 6 (`CONST@128`) the only arm that changes a pixel (`0x0000ffff`), every
other arm still reading `0xffffffff` — and arm 9's naming of `fo2` still fails to select
its program, with `fo9` correctly REFUSED BY NAME at the end. The FS stage executes; the
program still cannot be replaced by a draw.

## 7.39 b532: construct the state, do not wait for it

b531's null result was not a mechanism failure, so b532 changes no mechanism. It changes
the *setup*: the ring is driven to its end deliberately before the sweep begins, so the
wrap is taken by arm 0 rather than hoped for by draw 28.

**The construction.** On the first `drawInto` of the boot, before anything else, the
driver repeats the draw that is already running — same target, same program, same stream,
same fence, only an 8×8 box instead of 64×64 — until `wptr + need > A306_RB_CP_DWORDS`.
That is the exact condition `op2_c3_ensure_room` tests, so the loop stops one draw short
and the *next* draw is the one that wraps. Nothing new is submitted: these are the control
draws that have retired 4/4 in every boot since b524.

Three properties make the fill honest rather than convenient:

- **It uses the real draw.** A hand-built filler stream would be a new packet shape, and
  any failure would be ambiguous between the filler and the wrap. The stream length `w`
  does not depend on the box — `op2_c3_sysmem_stream_d` is not given one — so an 8×8 fill
  advances the ring by exactly the same ~153 dwords a 64×64 draw does.
- **It is one-shot** (`gOP2EdgeDone`), and it is silent in the per-draw instruments
  (`gOP2EdgeFilling`) so sixty filler submissions do not consume the forty-line budget the
  arm table needs. It logs its own start, every tenth draw, and — the part b531 lacked —
  **its final wptr and headroom, whichever way it ends**.
- **It says which way it ended.** `the NEXT draw takes the wrap` means the experiment is
  set up; `the fill ran out before the edge` means it is not, and then the headroom in the
  same line says by how much. A null result now names its own cause instead of needing
  archaeology.

**The guard, and why it is not the path.** A wrap *during* the fill would reset WPTR to 0
and make the loop run for ever, so `gOP2C3Wraps` is checked after every fill draw and the
loop breaks. It should be unreachable — the loop's own test breaks first — and the runner
says so in those words if it fires, because "the guard fired" and "the fill did not reach
the edge" are different findings and a boot that reported the second when the first
happened would be b531 all over again.

## 7.40 b532: the fill worked, the wrap fired, and the resync turned out to be a tautology

The construction did exactly what it was built to do, and then the thing it was built to
test failed in a way that can be named in one line of code.

```
b532 EDGE: wptr 6333 -> 15405 in 63 fill draws, headroom 979 need 1024
           wraps 0 - the NEXT draw takes the wrap
b532 fill: fences 4/4                         63 of 63   (every filler draw retired)
b531 WRAP at 15405                            8         (all at the same offset)
b530 RING RESYNC ... - TOOK, the ring resumes 8
b530 RING RESYNC ... RB_CNTL/RB_BASE          0         <-- STEP 2 NEVER RAN
rptr moved                                    0 of 8
ring full                                    98
control draws 4/4                             0 of 41
did not catch up                             94
panic lines                                   0
```

**1. The fill is proven and it is reusable.** 63 draws at 144 dwords each took WPTR from
6333 to 15405, stopping 979 dwords short of the end — one draw short of the wrap, exactly
as designed. Every filler draw retired `fences 4/4`. The premise that had been wrong for
three boots ("the sweep will reach the wrap") is now a measurement, and the next
experiment does not have to guess at it.

**2. The wrap fired.** Eight times, all at 15405, which is the b531 gate doing its job.
After b531's null result this is the first boot in four that actually exercised the wrap
path.

**3. `op2_c3_ring_resync()` cannot work, and the reason is its own first step.**

```c
rp   = op2_rd(gpu, AXXX_CP_RB_RPTR);
op2_wr(gpu, AXXX_CP_RB_WPTR, rp);          /* step 1 */
back = op2_rd(gpu, AXXX_CP_RB_WPTR);
if (back == rp) { "TOOK, the ring resumes at rptr"; return; }   /* <-- always taken */
... RB_CNTL, RB_BASE, WPTR = 0 ...          /* step 2 -- UNREACHABLE here */
```

**At a wrap, WPTR already equals RPTR.** That is not an accident of this boot: it has been
true at every draw since b524 (`wptr == rptr` at each), and it is the definition of a ring
whose work has been consumed. So step 1 writes into WPTR the value that is already in it,
reads it back, finds them equal, reports "TOOK", and **returns before step 2**.

The "TOOK" line is therefore a tautology, not a measurement. It is the same class as the
rules this project already has — *a test that can pass without the thing it tests
happening is not a test* — and it is the reason b530's resync never did anything either.

**4. So RB_BASE is still untested, and that is the honest reading.** Zero `RB_CNTL` /
`RB_BASE` lines appear in the whole log. Nothing in this boot says whether reprogramming
`RB_BASE` resets the CP's read pointer; the experiment that would say so never ran its
decisive half. The next change is one line: **at a wrap, skip step 1 and program
RB_CNTL / RB_BASE / WPTR = 0 unconditionally**, then read RPTR back and say what it
became. Step 1's "write RPTR back" is only meaningful when WPTR is *outside* the ring,
which is the case it was written for in b530 — not the case at a wrap.

**5. The consequence, and it is the predicted one.** WPTR stays at 15405, so
`op2_c3_ensure_room` refuses every append for the rest of the boot: `ring full` 98,
`did not catch up` 94, and all 41 control draws retire `0/4` with `changed 0/4096`. The
sweep ran twice and every arm in both passes reads `0/4`. A ring that cannot wrap cannot
recover — the same shape as b529, now with a cause instead of a mystery.

**6. A correction, because the first verdict was wrong.** The runner's original decoder
printed *"RB_BASE DOES NOT RESET THE READ POINTER"* from `rptr did not move`. That is a
conclusion about code that never executed. The decoder now measures which resync step ran
and refuses to draw the RB_BASE conclusion unless step 2 is present in the log; the
corrected reading is above. The lesson is the project's own, applied to an instrument
rather than to the driver: **an inference from an absence is only valid if the code that
would produce the presence is known to have run.**

## 7.41 b533: reach the RB_BASE step that has never run

b532 closed the question of *why* the wrap fix never worked and left exactly one mechanism
untested. b533 runs it.

**What b532 established.** `op2_c3_ring_resync()` returns at its first step. Step 1 is
`op2_wr(WPTR, RPTR)` plus a read-back; at a wrap `WPTR` already equals `RPTR`, so the write
is a no-op, the read-back confirms it, the function prints "TOOK, the ring resumes at rptr"
and returns **before** `RB_CNTL` and `RB_BASE`. Eight wraps in b532 produced eight "TOOK"
lines and zero `RB_BASE` writes.

**What b462 had already closed.** `CP_RB_RPTR_WR` behind `CP_RB_CNTL.RPTR_WR_EN` is
honoured as a register write and **ignored as a pointer write**: RPTR went 136 → 144, it
advanced rather than reset. That is why `op2_gpu_rewind()` has never rewound anything, and
why it is not the mechanism b533 reaches for.

**So one mechanism is left, and it is the one `ringStart()` uses every boot.**
`op2_c3_ring_reprogram()` does `RB_CNTL`, `RB_BASE`, `WPTR = 0` — the same three writes
that build a working ring from nothing at init — with no precondition and no early return,
then polls RPTR for up to 20 ms and prints **both** the value it had before and the value it
settles on. The wrap calls it instead of the resync. That is the single variable this boot
changes.

**The failure mode is known, and it is not silent.** If `RB_BASE` does not reset the read
pointer, the reprogram leaves `WPTR = 0` with `RPTR` still at the old position — the b316
hazard b463 wrote down: a gap of `(0 − RPTR) mod CP_DWORDS` of stale dwords for the CP to
walk, which b461 measured as RPTR past the end of the ring, BUSY, no fence landed. The
append's own guard catches it in the same boot and says so —
`ring inconsistent: WPTR=0 < RPTR=n - appending at RPTR` — so a failed reprogram is legible
rather than a wedge with no cause on the record. The runner counts those lines separately.

**The three answers, and what each would mean:**

- `RB_BASE DOES reset the read pointer`, and the draw after it retires 4/4
  → the ring cycles. A wrap is the boot sequence applied mid-boot, and F4b-2a has a live
  pipe for the whole sweep.
- `RB_BASE DOES reset the read pointer`, but the draw after it retires 0/4
  → the pointer was never the fault. What fails is the first fetch after a reset, which is
  a different problem from the one b531 and b532 were chasing.
- `RB_BASE does NOT reset the read pointer`
  → **both** mechanisms for moving the read pointer are closed by measurement, and a wrap
  on this hardware needs a second ring buffer — write the next stream into the other one
  and flip `RB_BASE` to it — not a pointer reset.

## 7.42 b533: THE WRAP IS SOLVED

`RB_BASE` resets the read pointer. Eight wraps, eight resets, zero failures — and in the
window where that path was live, **every single draw retired and the ring never filled**.

```
b533 REPROGRAM 1 (the wrap): wptr 15405 rptr 15405 ...
b533 REPROGRAM 1: RB_CNTL 0x0800000d RB_BASE 0x91b60000 wptr 0,
                  rptr 15405 -> 0 after 0 us - RB_BASE DOES reset the read pointer
b531 WRAP at 15405 (979 dwords of pad NOT written):
          re-established the ring, rptr 15405 -> 0 wptr 0 - the CP took it
```

| | while the reprogram path was live | after the 8-wrap gate |
|---|---|---|
| `ring full` | **0** | 128 |
| `did not catch up` | **0** | 120 |
| control draws | **315, all 315 at `4/4`** | 88, only 43 at `4/4` |
| wraps | 8, every one `the CP took it` | — falls back to the pad |
| panic | 0 | 0 |

**1. `RB_BASE` DOES reset the read pointer — measured, not inferred.** Eight out of eight
attempts took RPTR to 0, in **0 µs** — the register is honoured synchronously, not after a
delay. This closes the last open mechanism: `CP_RB_RPTR_WR` is ignored as a pointer write
(b462), and `RB_BASE` reprogramming resets it (b533). The wrap was never unfixable; the
function that was supposed to fix it simply never reached the write that does it.

**2. The ring cycles.** Wraps fired at 15405, 15928 and 16047, and each one re-established
the ring and let the next stream execute. `ring full` was **zero** and `did not catch up`
was **zero** for the entire window — 315 control draws, 315 of them `fences 4/4` with
`changed 4096/4096`. The full arm table ran 14/14 with every fence `4/4`, arm 6
(`CONST@128`) the only mover at `0x0000ffff`, exactly as in every unwrapped boot.

**3. The only thing that broke it again was my own gate.** b531 put a counter of 8 on the
reprogram so a runaway ring could not bury the log. When it exhausted, the code fell
through to the pad — the path five boots measured to death — and the ring wedged within
the same second: `ring full` 0 → 128, `did not catch up` 0 → 120, and the draws dropped to
43 of 88. The gate was a safety device for an untested path; now that the path is measured,
it is only a way to reintroduce the fault it was protecting against.

**4. What this does NOT solve.** F4b-2a is untouched: arm 9's naming of `fo2` still reads
`0xffffffff`, and the program still cannot be replaced by a draw. What has changed is that
the pipe is now live for the whole boot instead of dying at the first wrap, so a sweep can
be as long as it needs to be.

**Next: remove the gate.** `b531n < 8U` should go, and the pad path with it — a wrap should
always reprogram, and the pad should become unreachable rather than the fallback.

## 7.43 b534: delete the gate and delete the pad

b533 solved the wrap and then lost it again inside the same second, to a safety device of
mine. b534 removes both the device and the thing it fell back to.

**The change is a deletion, and that is the point.** `b531n < 8U` is gone: a wrap always
reprograms. The pad path — 280 lines that had been measured to death across b456–b529 — is
**deleted**, not left unreachable behind the `return`. A fallback that still compiles is a
fallback somebody eventually takes, and this one has now cost six boots. Its readings are in
§7.33–7.42, which is where they belong: a comment is not a record and dead code is not a
comment.

Three consequences follow, and each is recorded rather than tidied away:

- `gOP2C3WrapParts`, `gOP2C3WrapBusy` and `gOP2C3WrapMe` are removed. They were written only
  by the pad; leaving them would make the b476 line print `flush 0 idle 0 me 0 wptr 0 poll 0`
  for ever — an instrument that reads as a measurement of zero instead of as a measurement
  that no longer exists. The b476 "five parts" line goes with them; the line above it still
  reports what the wrap cost, measured on the path that actually runs.
- `pad`, `i`, `rp`, `busy1` and `busy4` leave `op2_c3_ring_wrap`'s declarations. The build
  named all five as unused, which is the compiler confirming the deletion was complete.
- The `why` label passed to the reprogram becomes `"the wrap, b534"`, so the log names the
  build that took the path.

**The preflight is now two-sided, and that is new.** Every preflight in this project has
proved a string was *present* — which cannot distinguish a new kernel from the old one,
because the old one has it too, and a failed build leaves the previous kernel for mkimages
to package. b534's preflight also requires `b476 parts %u`, `b527 PIPE at %u` and
`b529 WRAP PIPE` to be **absent**, because those strings existed only inside the deleted pad.
Verified both ways: it passes on `b534-b1.img` and rejects `b533-b1.img` on all three.

**What this boot asks.** Not "does the reprogram work" — b533 answered that eight times — but
**"does it keep working"**: with no gate to fall through and no pad behind it, does the ring
cycle for the whole boot and does every draw keep retiring? The counters are whole-boot
`ring full`, `did not catch up`, `ring inconsistent`, control draws at 4/4, and arm verdicts
at 4/4. If any of those is non-zero now, the cause is no longer the wrap mechanism.

## 7.44 b534: the gate moved one level down and I followed it

b534 removed the call-site gate and deleted the pad. The boot then produced the cleanest
diagnosis of the whole investigation — of my own reasoning:

```
wraps taken:              280
b533 REPROGRAM verdicts:    8      <-- attempts 9 onward did NO writes
ring full:                544
did not catch up:           0
control draws:            360, all 360 at 4/4
```

**Every draw that ran, worked.** Not one fence failed and nothing timed out. The ring was
not broken by the wrap mechanism; it was broken by a counter.

`b531n < 8U` was gone from `ring_wrap`, but `op2_c3_ring_reprogram()` had **its own**
`if (tries >= 8U) return;` — and b534's comment asserted it was harmless: *"it stops a ring
that CANNOT be re-established from burying the log, and it is not on the path of a ring that
can."* That sentence was wrong, and the boot refutes it in one line. Attempts 9–280 did no
writes at all, while `ring_wrap` still returned 1 and still printed *"re-established the
ring"* — a success claim from a function that had returned before doing anything.

**The rule this earns: a rate limit that disables the action is not a rate limit.** The
counter was written to protect the log from a ring that cannot be re-established. It was
preventing the ring from being re-established. The two are different, and only one of them
was ever the problem.

**b535 moves the gate from the writes to the printing.** The three register writes and the
RPTR poll run on **every** wrap, unconditionally; `tries` now only decides whether the line
is printed (first eight), and a *failure* is always printed up to its own cap of eight —
because "it worked quietly" and "it stopped working quietly" must not look the same in a
log. The build label becomes `the wrap, b535` so the preflight can tell the two images
apart.

**Two instrument faults fixed in the same round**, both found by reading the log against
itself rather than trusting it:

- The decoder's build-label detection searched only the `REPROGRAM %u: RB_CNTL …` verdict
  line, which carries no label, so a correct b534 image was reported as "NOT b534". The
  label lives on the line above. It is now searched on every line.
- The b534 reading originally said "the pad is gone and the gate is gone in THIS image",
  which was true of the call site and false of the function. It now names the exact
  discrepancy — *N wraps produced only M reprogram verdicts* — which is the measurement that
  identifies the fault, rather than a summary that hides it.

**b535's question.** With nothing gating the writes, does the ring cycle for the whole boot
with `ring full` at zero? The counter to watch is no longer the verdict count — that is
capped at 8 by design — but `ring full`, `did not catch up`, and whether the control draws
stay at 4/4 across a boot with hundreds of wraps.

### 7.45 b535 — the ring cycles for the whole boot, and the fault is closed

`out/b535-run.out`, live capture 480 s, `the wrap, b535` label on all eight verdicts.

```
fill: wptr 6333 -> 15405 in 63 draws, headroom 979 need 1024 -- set up the wrap
wraps taken:            13
reprogram verdicts:      8        (the printing cap, by design)
rptr resets:             8 of 8   (0 us each)
wrap offsets: 15405, 15928, 16047, 16047 x10
control draws:         540, of which 540 at 4/4   (ALL)
arm verdicts:           14, of which 14 at 4/4
ring full: 0   did not catch up: 0   ring inconsistent: 0   panic: 0
```

**This is the first boot in the whole investigation with nothing to explain.** Every
denominator is full: 540 of 540 control draws retired 4/4, 14 of 14 arm verdicts, 13 wraps,
zero ring-full, zero catch-up, zero panic. b533's window (315/315 over 8 wraps) and b534's
counter-limited window (360/360 over 280 wraps with 544 refusals) are both superseded: the
count of refusals is now **0 over a boot that wrapped 13 times**.

**What is measured, and what is inferred — the distinction the printing gate forces.**
Wraps 1–8 carry a full `REPROGRAM %u: … rptr %u -> %u after %u us` verdict. Wraps 9–13
carry only the `b531 WRAP` line, because `tries <= 8U` now silences the print. That is by
design, but it means **the per-wrap RPTR read is absent for the last five**, and it would be
dishonest to quote "13 successful reprograms" as thirteen measurements. What licenses the
claim is structural, not statistical: the three writes and the RPTR poll are unconditional
and precede the `b531 WRAP` print on the only path that reaches it, and the **failure
channel is instrumented past the gate** (`rpAfter >= 64U` prints even when `talk` is false,
up to its own cap). Zero failure lines over five silent wraps therefore means five silent
successes — the negative channel is what carries the evidence, and it is empty. A gate on a
print is only safe when the failure it could hide is printed elsewhere.

**The repeating wrap offset was checked, not assumed.** `16047` ten times looks exactly like
the "same number in four boots" anomaly that was not evidence of a writer (b530). Here the
sequence is 15405 → 15928 → **16047, then flat**, which is *convergence*: each cycle starts
at wptr 0 after a reprogram, so the wrap point is a function of the stream sequence between
two wraps; once the cycle boundary locks onto the repeating draw sequence the value stops
moving. A ring that did **not** return to zero each cycle could not reproduce the same wrap
point from a different starting phase — the flat tail is corroboration of the reset, not a
substitute for it.

**Why it took seven boots.** The mechanism was never missing. `op2_c3_ring_resync` contained
the writes that work (b533 proved `RB_BASE` resets RPTR) but returned at a tautological first
step (b532); when that was bypassed, an 8-counter at the call site re-introduced the fault
(b534); when *that* was deleted, an identical 8-counter inside the callee did it again, under
a comment asserting it was harmless. Three separate places, one mistake: **a counter placed
where the action is, to protect the log from the action.** The pad was never the fault either
— it was what the fall-through reached once the counter ran out.

**The port now has a ring that wraps.** Ring capacity is no longer a design constraint on a
submission path: a boot can append ~200 k dwords through a 16,384-dword ring and every draw
still retires. That is the precondition F4b-2a was waiting on — the sweep can now be
arbitrarily long, which is what the "bind in a submission with NO DRAW" route needs.

## 7.46 b536: the bind in a submission with no draw — and a stop that printed nothing

The change was the last untested draw-adjacent route: submit the bind as its own stream,
with no draw in it, so the program enters the SP's store without a draw being able to
replace it. Slot 15 of the sweep (`fsWhere = 14`, the FS page at offset 0) submits
`op2_c3_shader_bind` plus four fences and nothing else, then draws normally.

**What the boot printed.** 28 arm verdicts — arms 0..13, in **both** processes. The `fo9`
guard printed `REFUSED BY NAME (correct)` twice. Then the submission path went silent for
the rest of the capture:

```
control draws        30   = 2 processes x 15
arm verdicts         28   = 2 processes x 14
b536 BIND-ONLY lines  0
arm 15 verdict        0
b524 refusals         0
panic                 0
```

**Thirty is the denominator that matters.** `drawSurface` prints its control line at the
*end*, so a thread blocked anywhere inside it prints nothing, and fifteen controls per
process is exactly arms 0..13 plus the non-arm control. Two processes, fifteen each, and
then nothing — that is not "the sweep finished early", it is **both threads inside the
kernel at the same place**: slot 15's draw.

**Why this is a null with a shape and not a hang.** The kernel stayed alive throughout —
backboardd, eMMC and the timer ticks all kept printing. `gShadedTried` is a one-shot, so
the process that never returns from a kernel call stops sweeping forever while everything
else keeps running. A one-shot that stops sweeping and a wedged kernel look identical from
outside; only the tick stream separates them, and it says the kernel was fine.

The one CPU-side pipe-window read in that path was the only candidate for a stop that
swallows its own `IOLog`. b537 removed it and the same draw completed. That is a
one-pair causal claim, not a proof — but it is the only difference between the two boots
in that path.

## 7.47 b537: the bind retires alone, the surface was the wall, and my verdict was wrong twice

Three changes: the readback removed from slot 15's path, an `ENTER` trace at the top of
`drawInto` for `gOP2FsWhere == 14`, and `STEP 1 / STEP 2 / fences` around the bind-only
submission. A `sweep: %u slots` line at the top of the plugin's sweep names the bundle.

**The bundle question is settled.** Fifteen sweeps, every one printing
`sweep: 16 slots, guard at 14, arm 15 last`. b536's null was not a stale bundle.

**The bind-only submission retires.** One measurement, and it is the first of this
mechanism in the project:

```
STEP 1  room for 384 dwords, wptr 4594 rptr 4594
STEP 2  submitting 101 dwords at 4594
fences 4/4, wrap 0, rptr 4695 wptr 4695 -- the bind retired with no draw in its submission
```

A stream containing the bind and no draw is accepted by the CP and retires on its own
fences. Ring `ring full` 0, 240 of 240 controls at 4/4, panic 0.

**The verdict file said the wrong thing, and the log says why.** `out/b537-run.out` reads
"THE TRACE STOPS AT ENTER (control): the CONTROL draw did not return." It did return —
29 times out of 29. Every `ENTER (control)` is followed by the control readback line:

```
control: fences 4/4 ... rptr 10328 wptr 10328
control into the driver's own page 0x91b93000: ... ARM where 14 prog 2
b524 surface 3 (256x1 pitch 512) holds 128 dwords, too small for a 64 box (4096 dwords)
    - the sentinel was NOT written and the draw was NOT submitted, refusing
```

The `ENTER (surface)` line never appeared because `drawInto(surface)` was never **called**:
the b524 guard returns before it. Two independent errors produced the false verdict, and
they are the same error twice:

1. **The trace's own condition was too wide.** It fires on `gOP2FsWhere == 14`, and
   `gOP2FsWhere` is never cleared, so every later draw in the boot prints it — including
   the F4b path. Line 5301's `ENTER (control)` is followed by `ARM where 99 prog 0`, which
   is proof that that one is not slot 15 at all. 29 ENTERs = 15 slot-15 controls + 14 F4b
   controls, and I read them as 29 attempts at the bind.
2. **Absence was attributed to the preceding event.** No `ENTER (surface)` was taken to
   mean the control draw hung. The producing code for that line had not run, and the
   thing that stopped it prints its own refusal two lines earlier. An inference from
   absence is only valid if you have checked that the code that would have printed was
   reached.

**What actually happened, and it is the more useful result.** `gSurfaceId` is overwritten
by *every* texture creation with a non-zero surface id (`op2_texture_from`), so the sweep
draws into whatever texture was created last. Before the first swap that was the display —
surface 2, 1242x2208, pitch 5120 — and the sweep measured **one real pass**. After the
swap it latched onto a 256x1 helper: surface 3, then 4..16, 128 dwords each, all too small
for a 64x64 box. Over fifteen sweeps:

```
15 verdicts with ok 1        one per arm -- the first pass only
209 verdicts with kr         e00002bc -- refused before submission
210 b524 refusals            15 for each of surfaces 3..16
```

**The F4b-2a table has exactly one sample per arm, not fifteen.** And that one sample says:
arms 0..5, 7..13 and 15 all report `changed 256/4096 first 0xffffffff`; arm 6 reports
`first 0x0000ffff` and CHANGED. So the instrument does discriminate — arm 6 moves it — and
the bind-alone did not move arm 15 off white. A test whose answer is the same for fourteen
of fifteen arms is not yet measuring the thing it names, but it is not blind either.

**Two facts left unexplained by that one pass.** The quad is 64x64 in a surface of pitch
5120, so a covered box would change ~3904 of the 4096 compared dwords; it changed **256**
with `outside 0`. 256 is 64 columns by 4 rows. Whether the quad is 4 rows tall, or the box
comparison is reading the wrong stride, is not yet separated. And `first 0xffffffff` is the
same value the *control* target reports, which is worth remembering before calling it "the
shader produced white".

> **CORRECTED IN §7.48.** Neither fact was unexplained. `drawInto`'s own comment predicts
> `changed 256/4096` for a 64x64 quad at a 5120-byte pitch — rows 0..3 are what a 4096-dword
> linear window can see. 256 is the signature of a *correct* square, not of a short one.
> The paragraph above is kept because it is what I concluded at the time; the number was
> located in code and I did not read it.

**Rule added.** A counter that latches "the last thing seen" is not a selection: `gSurfaceId`
selects the last texture created, which is an accident of SpringBoard's allocation order and
changed under the sweep mid-boot.

## 7.48 b538: the target is chosen by size — and 256/4096 was never an anomaly

**The change.** `op2_texture_from` latched `gSurfaceId` for every texture that carried a surface,
so the sweep drew into "the last texture created". It now takes the first texture whose
descriptor can hold the 64 box and never replaces it. The kernel's arm trace and the bind-only
block now also require `gOP2FsArm`, so they cannot fire on a draw that is not the SHADED one.

**The latch works, and it is visible in one line.**

```
b538 target: surface 2 from a 1242x2208 texture holds a 64 box -- latched once, never replaced
b538 sweep: 16 slots, guard at 14, arm 15 last, target 2 (1242x2208, 0 rejected)
```

and the kernel's own reading of the same draw agrees: **16 surface draws, 1 distinct surface,
surface 2, 1242x2208 pitch 5120.** The plugin's claim and the kernel's observation are two
instruments on one fact, which is what makes the table below a measurement.

**Zero refusals.** `b524 too small: 0`, `no such surface: 0`, `kr` verdicts 0. Fifteen arms drew,
all into the same surface, in one pass. b537's defect — 210 refusals over 15 sweeps — is closed.

**The table is the b537 table, reproduced under a controlled target:**

```
arms 0..5, 7..13, 15   changed 256/4096  first 0xffffffff
arm 6                 changed 256/4096  first 0x0000ffff   CHANGED
```

Same values, same target, no refusals. Two independent passes (b537's first, b538's only) now
agree on all sixteen arms.

**I was wrong about 256/4096, and the kernel said so before I did.** §7.47 called it unexplained
and guessed at a four-row quad. The prediction is written at the top of `drawInto` (line 18146):
a 64x64 quad at a 5120-byte pitch puts **rows 0..3 x cols 0..63** inside a 4096-dword linear
window — "`changed 256/4096`", and 4096 would mean the pitch was ignored while 0 would mean the
draw wrote nothing. 256 is the signature of a *correct* full-square draw, not of a short one.
The comment existed; I did not read it before calling the number an anomaly. That is the rule
about never quoting an anomaly you have not located in code, met from the wrong side: the number
was located, and it was mine that was wrong.

So `changed 256/4096` is the instrument working. What it measures is the top four rows of a
64-row quad, and `first 0xffffffff` is the quad's top-left fragment: **white**.

**The sample count did not improve, and the reason is structural.** b538 ran one sweep, not
fifteen, and the log says why:

```
plugin loaded (pid 46 backboardd)  -> target 2 (1242x2208)  -> sweep, 15 arms drew
plugin loaded (pid 42 SpringBoard) -> target 3 (256x1) NOT latched -> "no surface id"
plugin loaded (pid 123..135 ...)   -> target 4..16 (256x1) NOT latched -> "no surface id"
```

Seventeen loads, one sweep. **Every SpringBoard process creates a 256x1 helper as its first
surface and never a qualifying one**, so with a size rule it latches nothing and bails out of
the one-shot. Only backboardd holds the display, and `gShadedTried` lets it sweep once. So the
table is still one sample per arm — but now it is one sample on a target that was chosen on
purpose, which is strictly better than b537's one accidental sample.

**A regression I introduced and did not intend.** The same `gSurfaceId` is what the F4 fill path
uses, and a 256x1 surface was good enough for it. Every SpringBoard process now prints
`F4: no surface id -- nothing to fill`. The fill test is disabled in sixteen processes by a
change that was meant to affect only the arm sweep. The next round must split the two: one latch
for "any surface" (fills, as before) and one for "a surface that can hold the box" (the sweep).

> **FALSIFIED IN §7.49.** The split was made, and the bail-outs went *up* (15 → 19). The latch
> was never the cause: those processes create a `162x162 surface=0x0` texture first, which
> cannot set `gSurfaceId` at all, and b537 got the display texture first only because of
> allocation order. Kept because it is what I concluded at the time.

## 7.49 b539: eight passes, one target, and the same table every time

**The change.** Two latches with two names (`gSurfaceId` = last surface, any size, for the fill;
`gBoxSurfaceId` = first surface that can hold the box, for the sweep) and eight passes per
process instead of one. The kernel did not change, and its strings stayed b538 so the preflight
could prove it.

**Every pass ran, on the same target, and the table did not move.**

```
b539 sweep 1/8 .. 8/8: 16 slots, guard at 14, arm 15 last, target 2 (1242x2208, 0 rejected)
```

```
arm 0..5, 7..13, 15   changed 256/4096  first 0xffffffff   x8 each
arm 6                 changed 256/4096  first 0x0000ffff   x8
```

120 `ok 1` verdicts, **0 `kr`**, **0 b524 refusals**, 121 control draws all at 4/4, `ring full` 0,
`did not catch up` 0, 0 panics in this boot. The kernel counted 121 surface draws on **one**
distinct surface (surface 2, 1242x2208, pitch 5120) — 120 from the sweep plus F4b-1's own.

All eight bind-only submissions retired on their own fences, at eight different ring offsets
(4594, 9145, 13696, 2866, 7417, 11968, …) across three wraps. A submission containing the bind
and no draw is now measured, repeated, and ordinary.

**The table is no longer a single sample, and the answer did not change.** Fourteen arms write
`0xffffffff` eight times out of eight; arm 6 writes `0x0000ffff` eight times out of eight. The
name does not select the program on any of the sixteen arms, and the bind-alone route does not
change that. That is now a measurement with a denominator rather than one pass.

**The "fill regression" I reported in §7.48 was not one, and b539 is what falsifies it.** §7.48
said the size rule had disabled the fill in sixteen processes because the box latch took
`gSurfaceId`. b539 removed the size rule from `gSurfaceId` — and the bail-outs *increased*, 15
to 19. So the latch was never the cause. The log says what is:

```
b539: first texture in those processes   162x162  surface=0x0  id=0     (no IOSurface)
b537: first texture in the same place    1242x2208 surface=0x15fd28be0 id=2
```

The fill needs `gSurfaceId != 0`, and a texture created without an IOSurface cannot set it. In
b537 the display texture happened to be created before the first commit; in b538/b539 a
162x162 texture with no surface came first and the display came later. **It is allocation order,
not a latch, and it differs boot to boot.** The correct statement about the fill is: it runs
only if some surface-bearing texture exists by the first commit, and that is a race the driver
does not control.

The rule this cost: **a count that changes when you revert the change you blamed is not evidence
for that change.** §7.48 had a correlation across one boot pair and a mechanism that sounded
right; the mechanism was testable and it was wrong.

---

## §7.50 — b540: the FS's output moved for the first time, and the movement is not the name

**The boot.** One kernel change: the bind-alone submission that lived inside the sweep (gated on
`gOP2FsArm && gOP2FsWhere == 14U`) is deleted, and the same bind — `op2_c3_shader_bind()` plus
four fences, 101 dwords — is issued **once per process at the top of `drawInto`**, before the
first draw that process makes. The plugin change is one label: slot 15 stops being "the bind
alone" and becomes a plain draw judged against `0x80808080` like arms 0..5 and 7..13.

**The question.** Does a bind issued BEFORE the first draw load the program — or is ordering not
the reason either?

**The boot was clean, and this time the denominators are all present.**

```
b540 sweep lines:          8        (8 passes, one process, in order)
INIT-BIND:                 1        (once per boot: 101 dwords at wptr 6333, fences 4/4, wrap 0)
arm lines / ok 1:        120 / 120  (16 slots x 8 passes, minus the guard)
arm lines / kr:            0
b524 refusals:             0
control draws at 4/4:    144 / 144
ring full:                 0        wraps taken: 8        panic lines: 0
surface draws:           121        distinct surfaces: 1   (surface 2, 1242x2208, pitch 5120)
```

**The answer is that the output moved.** Every arm, all eight passes:

```
                     b539                        b540
arms 0-5, 7-13, 15   0xffffffff  x8 each         0xffff0000  x8 each
arm 6                0x0000ffff  x8              0x00000000  x8
```

The F4 fill is unchanged — `0xff0000ff`, `wrong 0` — so this is not a change to the render path.
It is a change to what the fragment stage produces, and it is the first one this series has
measured. **A bind issued before the first draw does something that a bind inside a draw does
not.**

**What moved is exactly two channels, and it moved the same way in both groups.** Written as
RGBA bytes (the identity order the file has used since b387):

```
arm 6    0x0000ffff -> 0x00000000      (1,1,0,0) -> (0,0,0,0)
others   0xffffffff -> 0xffff0000      (1,1,1,1) -> (0,0,1,1)
```

In both rows R and G fall from 1.0 to 0.0; B and A do not move. The two groups differ only in
B and A, and they keep differing.

**Arm 6 is what makes this a statement about the PROGRAM and not about the constants.** Arm 6
uploads `kFsConstZero` — a block that is already zero everywhere except `c0.xy`. Its b539 output
`(1,1,0,0)` therefore cannot be reading those two 1.0 channels out of the constant file; they
were hard-coded by the program. In b540 those same two hard-coded channels read 0.0. A constant
cache cannot zero an immediate. So the program that executes is not the program that executed in
b539 — and the init bind is the only thing that changed.

**The name still does not select, and that is measured, not inferred.** Arms 0..13 all name fo1
and must produce `0x80808080` if the name selects; arms 9 and 15 name fo2 and must produce
`0x40404040`. Neither value appears anywhere in the boot, in any of the eight passes. All
fourteen fo1 arms and both fo2 arms draw one identical dword. So what the init bind loaded is a
single program for the whole process, not the one each arm names.

**What is NOT established, and must not be read into the above: which program.** The value
`0xffff0000` matches none of the three programs in `kOp2FsProgs`. It is also not `kIr3MovOne`
(`0xffffffff`, which is what the page at offset 984 held at the moment of the init bind, because
`where 99 >= 10` selects `kIr3MovOne` — so the init bind did not load the page either). A
program that writes R=G=0 and B=A=1 with the constant block's `c0.zw` arriving correctly is not
one this driver has a name for yet, and guessing which existing one it is would be the same
mistake §7.47 and §7.48 made.

**The next boot's question, therefore, is not "did the bind work" — it did — but "what did it
load", and it has to be asked with a program whose output is unique.** The cheapest form: put
`kIr3MovQuarter` (0.25, `0x40404040`) in the page at the FS offset *before* the init bind, so
that a bind that loads the page produces a value that exists nowhere else in the boot. If the
arms then read `0x40404040`, the init bind loads the page and the route to F4b-2a is to have the
*name* choose what is in the page at that moment. If they read `0xffff0000` again, the init bind
is loading something that is not the page, and the search moves to what else carries a program
into the SP.

The rule this boot adds: **an arm whose constants are already zero is the control that
separates "the program changed" from "the constants changed" — use it before believing either.**

### §7.50a — the panel, read by the person in front of it (b540)

The log's readback samples **dword 0 of the box**. The panel shows all 3904 pixels of it. This is
what the reader reported, and it is the measurement that decides the channel order:

> "white/gray horizontal line, top-left to top-right, with a red square block at the top-left
> which has some random white pixels — at a glance they look like text/glyphs but not
> recognisable clearly; it has both white and yellow pixels."

**The red square is the b540 change, on the panel.** Its geometry is the kernel's own: the log
says `draw id 2 ... box r0-60 c0-63`, i.e. 64 columns by 61 rows at the top-left of surface 2,
and that is where the square is. Its colour is the arm's read-back value:

```
0xffff0000   bytes 00 00 ff ff   surface format is 'BGRA' (0x42475241)
             B=0x00  G=0x00  R=0xff  A=0xff   =  opaque RED
```

So the arm's fragment output is **r0 = (1.0, 0.0, 0.0, 1.0)**. This is the first time a value
this project has read back has been confirmed by a colour on the panel, and it is worth stating
what it rules out:

- it is **not** `kIr3MovOne` (1,1,1,1 — white, and invisible against a white status bar)
- it is **not** `kIr3MovHalf` (0.5 grey) or `kIr3MovQuarter` (0.25 dark grey)
- it is **not** `kIr3FsProbe`, whose `r0.x` and `r0.y` are both hard-coded 1.0 and cannot
  produce G = 0
- it is **not** `kIr3CopyConst` with either constant block: `kFsConst` is
  (0.28125, 0.28125, 1, 1) → `0xff4848ff`, `kFsConstZero` is (0.78125, 0.78125, 0, 0) →
  `0x00c8c800`
- it is **not** the sampler, whose texture is white left of `A306_TEX_SPLIT` and black at or
  right of it, and holds no red at all

So §7.50's "the program that executes is not the one that executed in b539" now has a second,
independent witness: **the executed program is not any program this driver has a name for.**

**Why this boot was the one that made it visible, and b539 was not.** In b539 the box drew
`0xffffffff` — opaque white — into the top-left corner, which is exactly where the status bar is.
A white square on a white status bar is not a thing anyone can see. b540's red is the first value
this series has ever drawn there that differs from what the compositor paints over it.

**The white and yellow pixels inside the square are the compositor's, not ours.** They are
glyph-shaped, they sit where the status bar's clock sits, and the surface format makes them
`0xffffffff` (white) and `0xffffff00` (yellow: B=00 G=ff R=ff A=ff) — a white glyph with
subpixel-antialiasing fringes. They appear *over* our red because the compositor's status bar is
composited after the plugin's draw in the same frame. That ordering is itself a fact worth
keeping: **our draw goes into the surface before the compositor's final pass, so anything the
compositor repaints lands on top of us.**

**The horizontal line across the top is not the fill.** The fill writes 2048 dwords of
`0xff0000ff` (blue) at offset 0 and runs **once** per process (`gFillTried`); the line the reader
sees is white/grey and runs the full width, which is the status bar. b497's blue line was visible
because that boot had no compositor frame over it. This boot does. It is not a regression in the
fill — the fill's read-back is unchanged, `wrong 0`, 2048/2048 — it is the fill being painted
over, and the same one-shot-versus-every-frame asymmetry that makes the arm's box persist.

**What the log could not have told us, and now can.** The readback reports `first` (dword 0) and
a count of dwords that differ from the before-image. A box that is uniformly red and a box that
is red at dword 0 and something else at pixel 3000 produce the same line. The reader's "white
and yellow pixels" is exactly that ambiguity — resolved here by the glyph shapes, but only
because the pattern happened to be recognisable. The next boot should close it by construction:
**a histogram of the box's distinct dwords, printed with its counts**, so "the fragment shader
wrote one colour" is a line in the log rather than an inference from a shape on a screen.

---

## §7.51 — b541: the bind does not load the page, and the box was never one colour

**Two changes, one experiment and one instrument.** Before the init bind, the FS offset of the
page is overwritten with `kIr3MovQuarter` (0.25 → `0x40404040`) and the dcache flushed, so "the
bind loaded the page" now has a colour that exists nowhere else in the boot. And `drawInto()`
prints a histogram of the dwords each draw changed — four buckets plus an overflow — for the
first ten draws. Kernel only; the plugin is byte-for-byte b540's, which is why the sweep lines
still say `b540 sweep`.

The boot was clean: 8 passes, 120 arm samples, 0 `kr`, 0 refusals, 164/164 control draws at 4/4,
ring full 0, 12 wraps, 0 panics, 121 surface draws on one surface.

### The answer to the question the boot asked: the bind does not load the page

```
b541 PAGE: kIr3MovQuarter (0.25, 0x40404040) at FS offset 984 of 0x91b3b000
fo1-named arms drew:  0xffffff00   (all 14, x8 each)
0x40404040 anywhere in the log:  the PAGE line, and arm 9's `expect` text. Nowhere else.
```

The planted program never ran. So the init bind **does not** load the program at the address it
names, and the block-6 `CP_LOAD_STATE` upload — the only other copy of a program in the
submission — is the remaining candidate.

### The instrument found something larger: the box is a patchwork, and it always was

```
surface histogram: 4 distinct in 256 changed dwords --
    0xffffff00 x59   0xffff00ff x41   0xffff0000 x138   0xffffff29 x2   other 16
control histogram: 4 distinct in 4096 changed dwords --
    0xffffff00 x762  0xffff00ff x669  0xffff0000 x2355  0xffffff29 x8   other 302
b532 fill histogram (an 8x8 filler draw, 64 dwords):
    0xffffff00 x20   0xffff00ff x6    0xffff0000 x32    0xffffff29 x2   other 4
```

The same four values, in the same proportions, on **every arm and every pass** — 256 of 256
changed dwords accounted for, and the identical counts repeated on all four surface draws that
the gate printed. As `'BGRA'`:

```
0xffff0000  B=00 G=00 R=ff A=ff   red
0xffffff00  B=00 G=ff R=ff A=ff   yellow
0xffff00ff  B=ff G=00 R=ff A=ff   magenta
0xffffff29  B=29 G=ff R=ff A=ff   yellow, a little blue
```

**Every value has R = 1.0 and A = 1.0. Only G and B move, and they move independently.** That is
a fingerprint, and it excludes every program in this driver: `kIr3MovOne`/`Half`/`Quarter` are
uniform; `kIr3CopyConst` moves all four channels together; `kIr3FsProbe` has `r0.y` hard-coded at
1.0 and cannot produce G = 0; the sampler's texture is white-or-black, i.e. all four channels
equal. Something is writing R and A from constants and G and B from a per-fragment source.

### What this costs: `first` was one pixel, and it was the box's top-left edge pixel

Every line in this project reports `first` = `meas[0]` — dword 0, the first pixel of the box —
and `changed` = a count. **A box that is uniformly red and a box that is red at dword 0 and
magenta at pixel 3000 produce the same line.** That is not a hypothetical: b539's "14 arms drew
0xffffffff", b540's "all 120 samples moved to 0xffff0000", and every "the name does not select"
conclusion in §7.21-7.50 were statements about ONE PIXEL of a patchwork.

The conclusions that survive are the ones that compared *whole tables against each other*: the
patchwork is identical for every arm, so the name still does not select. What does not survive is
the arithmetic of "the FS's output is X" — the FS's output is a set.

### §7.50a's reading of the panel was wrong, and the reader was right

§7.50a said the white and yellow pixels inside the red square were the compositor's status-bar
clock, on the strength of their glyph-like shape. The histogram says otherwise: the box itself
contains yellow (`0xffffff00`) at 23% and a fourth value at 16%, and the reader described exactly
that. **The white/yellow pixels were OUR fragments.** The shape was a misread of a dither-like
pattern, and "it looks like text" was not evidence — it was a pattern that resembles text at a
glance.

The correction is marked in place rather than rewritten, because the error is instructive: a
mechanism that explains an observation is not evidence that it produced it. The histogram cost
one boot and settled what the shape could not.

The compositor-ordering fact in §7.50a stands on its own (the status bar IS composited over our
draw — that is why the square is where it is), but it was not the explanation for those pixels.

**The next boot's question is now much sharper.** The executed program writes R = 1, A = 1 and
takes G and B from a per-fragment source. The candidates are few and each has a different
signature: a dither of a mid-grey constant would put G and B at 0 and 1 in a fixed matrix with
`0x29`-like intermediates; a texture read would put the sample in every channel equally (it does
not); a read of the framebuffer itself would give arbitrary bytes (close to what `0x29` suggests).
The cheapest discriminator is to move the constant block: if the pattern's G/B split follows
`kFsConst`, it is a constant being dithered; if it does not move at all, the source is not a
constant.

## §7.52 — b542: the constant block reaches the output, in R and in A, and nowhere near the patchwork

One variable, and it is a value rather than a packet: `kFsConst`'s `c0` went from
`(0.28125, 0.28125, 1.0, 1.0)` to `(0.25, 0.50, 0.75, 1.0)`. Four dwords, three of them new, none of
them 0 and none of them 1, so any of the three arriving in the surface is a value that exists
nowhere else in this driver. The boot proves the block was the one it ran with before anything
else is read:

```
OP2 GPU8916 F4b-2a: b542 CONST c0 0x3e800000 0x3f000000 0x3f400000 0x3f800000 c1.x 0x3f800000
```

`0x3e800000` = 0.25, `0x3f000000` = 0.50, `0x3f400000` = 0.75, `0x3f800000` = 1.0.

### The measurement

The histogram is over the dwords that **changed**, in the same 4096-dword window, on the same
surface, in both draws that reach it.

| | b541 | b542 |
|---|---|---|
| surface, bucket 1 | `0xffff0000` ×138 | `0xffbf0000` ×137 |
| surface, bucket 2 | `0xffffff00` ×59 | `0xffbfff00` ×57 |
| surface, bucket 3 | `0xffff00ff` ×41 | `0xffbf00ff` ×43 |
| surface, bucket 4 | `0xffffff29` ×2 | `0xffbf00a2` ×2 |
| surface, other | 16 | 17 |
| fill, bucket 1 | `0xffff0000` ×32 | `0xffbf0000` ×32 |
| fill, buckets 2–4 | ×20 / ×6 / ×2 | ×20 / ×8 / ×2 |

Decoded with R in byte 2 (the `BGRA` order the panel fixed in §7.50):

```
b541  B=00 G=00 R=ff A=ff    b542  B=00 G=00 R=bf A=ff
      B=00 G=ff R=ff A=ff          B=00 G=ff R=bf A=ff
      B=ff G=00 R=ff A=ff          B=ff G=00 R=bf A=ff
      B=29 G=ff R=ff A=ff          B=a2 G=00 R=bf A=ff
```

**One channel moved, on every pixel of both draws: R from `ff` to `bf`.** Nothing else in the
table moved. The counts shift by one or two, in both directions, on a pattern that is otherwise
byte-identical; the ±2 is not attributed to anything here.

### R = c0.z, on three points, one of them independent

| c0.z | R | source |
|---|---|---|
| 1.0 | `0xff` | b541 |
| 0.75 | `0xbf` | b542 |
| 0.0 | `0x00` | b542, arm 6 |

`0xbf` = 191, and 0.75 × 255 = 191.25. The third row is the one that makes this a line rather
than a coincidence: arm 6 uploads `kFsConstZero`, whose `c0` is `(0.78125, 0.78125, 0, 0)` — a
block that is already zero except for the two UV dwords — so it is the one arm in the sweep
whose `c0.z` is 0, and it is the one arm whose R is `0x00`. It is judged on *change*
(`kChangedOnly[6]`), so it reports a different pixel than the other arms; the match is in the
channel value, not in the position.

The three new values were also separable: `c0.x` = 0.25 would have given `0x3f` and `c0.y` = 0.50
would have given `0x7f`. Neither appears anywhere in either boot.

**So the constant block reaches the output.** The fragment stage is a program that reads `c0`, and
that is the first control this project has had over what the FS produces.

### A follows a constant too, and this boot cannot say which

A stayed `ff` in b542 and was `00` in arm 6. `c0.w` was 1.0 in both b541 and b542 and 0 in
`kFsConstZero`; `c1.x` was 1.0 in both and 0 in `kFsConstZero`. The two registers were equal in
all three samples, so **A = c0.w and A = c1.x fit the data equally well**. That is a design
error in this boot, not a finding: the block changed four dwords when one would have sufficed,
and the fourth dword (`c0.w`, left at 1.0) is exactly the one that would have separated them.

### The patchwork is not a constant — which is what §7.51 asked

§7.51 ended with a question and a prediction: *"if the pattern's G/B split follows `kFsConst`, it
is a constant being dithered; if it does not move at all, the source is not a constant."* G and B
did not move. The four values keep their exact structure (`G=0,B=0` / `G=1,B=0` / `G=0,B=1` /
the odd `B=a2`), the proportions are within two pixels of b541's, and the 8×8 window still shows
the same four values. **The G/B split is not a dithered constant.** It is produced by something
this boot did not touch.

### Why the panel looked unchanged, and the reader was right again

R fell from 100% to 75% of full scale. The box is still predominantly red, the yellow and magenta
speckles keep their G and B, and the geometry did not move by a pixel. "Basically the same
colours" is the correct description of a 25% drop in one channel, and it is also the description
that would have been given if nothing had happened — which is why the histogram, not the panel,
has to be the instrument that answers the question. The panel confirmed the *absence* of a big
change; only the readback could see the small one.

### What the moving channels say about the program

Under `BGRA`, the shader's component 2 lands in R. So the measured mapping is `r0.z → R` and
`r0.w → A`, and the program that executed writes `c0.z` to `r0.z` and something to `r0.w` that is
1.0 in every arm except the zero-constant one. `kIr3FsProbe` — the program both the page and the
init upload carry — is exactly:

```
mov r0.x, 1.0      mov r0.y, 1.0      mov r0.z, c0.z      mov r0.w, c1.x      end
```

The two channels that moved are the two the probe reads from the constant file, and the two that
did not move are the two it fills with the immediate 1.0. That is a two-for-two match on the tail
and a two-for-two miss on the head. Either the probe is executing and its two immediate moves are
not landing (leaving `r0.x`/`r0.y` holding 0.0 and 1.0 from an earlier program — which is what
`B`/`G` = `00`/`ff` with a rare `a2` looks like), or a program with the same tail executes and
nothing of ours is running at all. **This boot cannot separate those, and neither can any boot
that only moves constants.** The separation needs a program whose output is not a permutation of
what is already in the tables.

### Boot integrity

8 of 8 passes, in order, one process; 16 slots; target 2 at 1242×2208 with 0 rejected; 121
surface draws on one surface; 120 arm samples, all `ok 1`, 0 `kr`, 0 refusals; the init bind
retired 4/4 once, at wptr 6333, 101 dwords; 3 wraps; ring full 0; 0 panic lines. The control
draws were 121 of 121 at 4/4.

### Ops — the run was killed during its capture, and the log was still complete

The runner was launched in the background and the phone entered fastboot by hand. Attempt 1 of
the system flash died at `e00002ed` after 300 s with `-S150M`; attempt 2 with `-S64M` completed,
92 OKAY, 184 s. The progress line's chunk counter overran its own total (`chunk 46/21`, 219%) —
cosmetic arithmetic in the runner, not a bad flash.

The process was then **killed while `m2-capture.py` was still running**, by a blocking poll on the
background task rather than by anything on the device. The runner therefore printed no analysis.
The log it had already written nevertheless contains all 8 passes, 121 draws and 120 arm samples,
so the round is measurable: the analysis section was extracted from the runner verbatim (lines
295–767, `bash -n` clean) and run against `/tmp/b542-live.log` with `L` set, which is how the
tables above were produced. **A blocking wait on a background run can kill it. Read the log file
and run the join standalone instead.**

### The next question

Since the init upload and the page carry the same bytes, no constant experiment can tell which one
the SP is executing. b543 changes **the program in both copies at once** to one that reads two
constants the current program does not read — `r0.z ← c0.x` (0.25) and `r0.w ← c0.y` (0.50). The
prediction is `R = 0x3f` and `A = 0x7f`, values that exist in no table in this driver. If R stays
`0xbf`, the executing program is a third copy that has not been found, and the search moves to it.
If R becomes `0x3f`, the program we write is the program that runs, and F4b-2a reduces to making
the *name* decide which program is written — at init, since b519 settled that a per-draw shader
load is inert in both transports.

## §7.53 — b543: the program we write is not the program that runs, in any of three copies

b543 changed **the program**, not a constant: `kIr3FsProbeXY`, whose two tail instructions read
constants the old program does not read.

```
mov r0.z, c0.x   0x00000000 0x20244002      (was: c0.z, 0x00000002)
mov r0.w, c0.y   0x00000001 0x20244003      (was: c1.x, 0x00000004)
```

The encoding is self-consistent and was checked against the array, not assumed: the low dword is
`CONST << 2 | SWIZ`, so `c0.z` = 0<<2|2 = 2, `c1.x` = 1<<2|0 = 4, `c0.x` = 0, `c0.y` = 1. The
bytes went into **all three copies at once** — the FS page (`memcpy(fShaderFsVirt, ...)`, line
5123), the block-6 `CP_LOAD_STATE` upload (line 5276), and the shader bind's own upload (line
7990). `kFsConst` was not touched, so the program is the only variable.

Prediction: `R = 0x3f` (c0.x = 0.25) and `A = 0x7f` (c0.y = 0.50), in both draws, on every arm.

### The measurement

The boot ran the new kernel, and said so in the capture:

```
OP2 GPU8916 F4b-2a: b543 PROG kIr3FsProbeXY r0.z <- c0.x (0x00000000 20244002)
                    r0.w <- c0.y (0x00000001 20244003), in page + block-6 upload + bind
OP2 GPU8916 F4b-2a: b543 PROG kIr3FsProbe (NOT uploaded) r0.z <- c0.z (0x00000002 20244002)
                    r0.w <- c1.x (0x00000004 20244003)
```

The arm table is unanimous, 8 samples each:

| arm | program under test | first |
|---|---|---|
| 0 | page@984 = 0.5, upload = 1.0 | `0xffbfff00` |
| 1 | upload = 0.5, page@984 = 1.0 | `0xffbfff00` |
| 2 | both = 0.5 (b515 control) | `0xffbfff00` |
| 3 | own page @0, OBJ_OFFSET 0 | `0xffbfff00` |
| 4 | shared page offset 0 | `0xffbfff00` |
| 5 | own page + 2-reg rebind | `0xffbfff00` |
| **6** | **CONST@128, zero constant block** | **`0x0000ff00`** |
| 7 | arm 5 + FS shader load | `0xffbfff00` |
| 8 | arm 7, load by address | `0xffbfff00` |
| 9 | arm 8, name fo2 → 0.25 | `0xffbfff00` |
| 10–13 | HLSQ / FS_CTRL / the whole bind | `0xffbfff00` |
| 15 | plain draw after the init bind | `0xffbfff00` |

Surface histogram, both draws: `0xffbf0000 ×131`, `0xffbfff00 ×62`, `0xffbf00ff ×46`,
`0xffbf01a2 ×2`, other 15 — 256 dwords. Fill: `×28 / ×20 / ×12 / ×2`, other 2 — 64 dwords.
Decoded with R in byte 2: **R = `0xbf`, A = `0xff`, on every pixel of both draws.**

`0xbf` is `c0.z` = 0.75. It is not `c0.x` = 0.25 (`0x3f`), and A is not `c0.y` = 0.50 (`0x7f`).
The values are b542's values. **Nothing moved.**

Arm 6 is the control that makes this readable: it uploads `kFsConstZero`, whose `c0.z` is 0, and
it is the one arm whose R is `0x00`. So the executing program is still reading `c0.z` — the OLD
instruction — on the boot that replaced that instruction in every copy the driver writes.

### What the same table eliminates, independently of b543

- **The page at +984 is not the source.** Arm 0 writes 0.5 there and draws `0xffbfff00`; if the SP
  read that page the box would be `0x80808080`.
- **The block-6 upload is not the source.** Arm 1 writes 0.5 there and draws `0xffbfff00`.
- **The bind's own upload is not the source.** Arm 13 runs the whole bind, whose upload is
  `kIr3CopyConst`; CopyConst predicts `B = c0.x = 0x3f`, `G = c0.y = 0x7f`, i.e. `0xffbf7f3f`. The
  arm drew `0xffbfff00`.

So b515's two copies, b519's indirect load, and b520's whole bind are all inert, and b543's third
and fourth copies are inert with them.

### A defect found while looking for the fourth copy

The bind (`op2_c3_shader_bind`, line ~8118) hard-codes the fragment object:

```c
const uint32_t fsObjOff   = (arm 3/5/14) ? 0U : (128U - A306_INSTRLEN);   /* 124 */
const uint32_t fsObjStart = (arm 3/5/14) ? gOP2FsPagePhys : shaderPhys;  /* the SHARED page */
```

and writes `SP_FS_OBJ_OFFSET_REG + 1 = fsObjStart`. `drawPrepare()` had already written that same
register to `fShaderFsPhys` (line 5242), and the bind runs **later** — so the bind overwrites the
pointer with the shared page at +984. That is why filling `fShaderFsPhys` changed nothing: it is
not the page the bind declares.

But the bind's declaration does not govern the fetch either: arm 0 changes exactly that page at
exactly that offset and the output did not move. **So the executing program is at neither address
this driver names, and no `CP_LOAD_STATE` of type SHADER changes it** — while the constant file
is still re-read on every draw (§7.52). Those two facts together are the state of F4b-2a.

### Three bugs in the verdict block, and what they teach

The block that judges this boot was wrong three times before it was right, and each one is a rule:

1. **It reported "NO b543 PROG LINE" on a log that had the line.** The regex demanded `0x` on both
   dwords; the kernel prints the first with `0x` and the second with `%08x`, so the rendered text is
   `(0x00000000 20244002)`. A pattern written from the format string does not match the text.
2. **It called an unchanged table "THE OUTPUT MOVED".** The baseline was a dict of **counts**
   (`137/57/43/2`); this boot's counts are `131/62/46/2`, because the compositor's text covers a
   different number of the box's pixels every boot, and one bucket's G moved by one bit. A
   baseline of counts is not a baseline of values, and it fails on every boot in the same
   direction. The verdict now tests the **channel values**: `R = 0xbf` and `A = 0xff` everywhere is
   the old mapping; `0x3f/0x40` in R with `0x7f/0x80` in A is the new one.
3. **It printed a literal `%s`.** A `print` with a format placeholder and no `%` operator is a
   verdict that cannot name what it measured.

### Boot integrity

8 of 8 passes, in order, one process; 16 slots per sweep; target 2 at 1242×2208, 0 rejected; 121
surface draws on one surface; 120 arm samples, all `ok 1`, 0 `kr`, 0 refusals, 0 `no such surface`,
0 b524; the init bind retired 4/4 exactly once at wptr 6333, 101 dwords, wrap 0; 150 control draws,
all 150 at 4/4; 9 wraps; ring full 0; did not catch up 0; **0 panic lines**.

### Ops — a partial partition, and a device check that lied

Attempt 1 of the system flash died at `e00002ed`/`e00002d8` after 295 s on `-S150M`, having written
2 of 21 chunks. The partition was then **PARTIAL**, which is the one state that must not be booted.
Attempts 2–8 all reported **"device present, flashing immediately"** while the phone was not on the
bus at all: `wait_fastboot` accepted any non-empty capture, and the capture held the host's
`Brokered program policy check unavailable`, not a serial. The phone was enumerating as
`VIV`/`0x8916` **"Generic CDC"** — present as a serial device, absent as fastboot.

Both copies of `wait_fastboot` (in `flash-system-robust.sh` and in the runner) now require the mode
word `fastboot` in the capture, and print what they rejected. Proven both ways: a real device gives
`rc=0`; a fake `fastboot` that prints the noise gives `rc=1` and names the noise. The chunk order
now leads with `-S64M`, which completes in 184 s, instead of `-S150M`, which has now died twice at
295 s. The full flash then completed: **92 OKAY, total time 183.821 s**, and the capture ran 700 s.

### The next question

Every copy and every address this driver writes has been varied and none of them moves the output,
while `c0.z` still reaches R on every draw. The next test must therefore **not be another copy**. It
should vary the one piece of FS state that is not a program body and not a constant: the instruction
count, `SP_FS_LENGTH_REG`. If the length register is live, truncating the program changes the
output, and the executing program is bounded by a register we control — which locates it. If the
length register is inert as well, then the fragment state this driver writes does not govern the
fragment stage at all, and F4b-2a becomes a question about which submission actually draws the box.

## §7.54 — b544: the instruction count is inert too, and only two of the four moves land

b543 proved that no copy and no address we write is the program the SP executes. b544 stops writing
programs and varies the one piece of FS state that is neither a program body nor a constant: the
instruction count.

`SP_FS_LENGTH_REG` goes from **5 to 1**, at all three sites that write it (`drawPrepare`, the bind,
and fd3). Everything else is held still:

- **`FS_CTRL0`'s own SHADERLENGTH field stays at 5.** That is what makes this a test of
  `SP_FS_LENGTH_REG` and not of the pair.
- **The program is b543's** `kIr3FsProbeXY`, unchanged — the capture says so.
- **The constants are b542's**, unchanged — the capture says so.
- **The VS length is untouched.**

Why 1 and not 4: truncating only the `end` leaves all four register writes intact and would produce
the *same* output whether the register were live or inert. A test that cannot fail is not a test.
Length 1 removes three of the four moves, so a live register **must** change what lands.

### The measurement

```
OP2 GPU8916 F4b-2a: b544 FS LEN 1 (was 5) in SP_FS_LENGTH_REG at all 3 sites;
                    FS_CTRL0 SHADERLENGTH stays 5
```

Surface, both draws: `0xffbf0000 ×136`, `0xffbfff00 ×62`, `0xffbf00ff ×41`, `0xffbfffff ×11`,
other 6 — 256 dwords. Fill: `×30 / ×20 / ×10 / ×2`, other 2 — 64 dwords.

```
0xffbf0000   B=00 G=00 R=bf A=ff
0xffbfff00   B=00 G=ff R=bf A=ff
0xffbf00ff   B=ff G=00 R=bf A=ff
0xffbfffff   B=ff G=ff R=bf A=ff
```

**R = `0xbf` and A = `0xff` on every pixel of both draws**, with the count at 1 instead of 5. The arm
table is b543's table exactly: 15 arms `0xffbfff00`, arm 6 `0x0000ff00`, 8 samples each.

**The instruction count does not govern the fragment stage either.**

### One tail bucket moved, and it is not attributed

The fourth bucket went from `0xffbf01a2 ×2` (b543) to `0xffbfffff ×11`, and "other" fell from 15 to
6. Both draws show it, so it is not the compositor's text — but "other" is by construction whatever
is *not* in the top four, so a bucket growing from 2 to 11 pixels can push values out of the list
without any pixel changing. **One boot cannot separate "the count did something to the box's edge"
from "the top-four list reshuffled".** It is recorded, not explained, and the load-bearing statement
is the one above: R and A did not move.

### The precise fact this boot adds

The executing program writes **r0.z from `c0.z`** and **r0.w from `c1.x`**, and never writes
**r0.x** or **r0.y**. Under `BGRA` that is `B = 0`, `G` undefined, `R = c0.z`, `A = c1.x` — which is
exactly instructions **2 and 3** of `kIr3FsProbe`, and *not* instructions 0 and 1 (the two
`mov r0.x/r0.y, 1.0` immediates).

That is a sharper object than "nothing we write works". Two candidates fit it, and they make
different predictions:

1. **The immediate form does not land.** `mov.f32f32 r0.x, 1.0` uses encoding `0x20444000`, the
   constant reads use `0x20244002`. If this SP drops the immediate form for FS movs, r0.x and r0.y
   are simply never written and keep whatever the register file holds — 0 for x, per-pixel garbage
   for y, which is exactly the `G ∈ {00, ff}` patchwork.
2. **The fetch starts two instructions in.** Then instructions 0 and 1 never execute at all, and
   the same two registers are never written.

These differ by a testable amount: shifting `OBJ_OFFSET` two instructions earlier makes (2) produce
the full program — `B = ff, G = ff` — while (1) is unaffected by the address and stays `B = 00`.

### What is now ruled out, and what is left

| channel | varied in | result |
|---|---|---|
| program bytes, FS page | b543 | inert |
| program bytes, block-6 upload | b543 | inert |
| program bytes, bind upload | b543 | inert |
| the page at +984 | arm 0 | inert |
| the upload | arm 1 | inert |
| OBJ_START / OBJ_OFFSET | arms 3, 4, 5 | inert |
| the whole bind | arm 13 | inert |
| indirect shader load | arms 8, 9 | inert |
| **instruction count** | **b544** | **inert** |
| **the FS constant file** | **b542** | **LIVE** |

There is no fourth shader upload site to find: `OP2GPU8916.cpp` is the only file in the kernel that
mentions `CP_STATE_TYPE_SHADER` or `SP_FS_*`, and the Metal plugin builds no CP packets at all — it
submits through the KMD user client. So "a copy we have not found" now has to mean a copy that is
not written by a `CP_LOAD_STATE` in this source tree, or a program the SP already holds.

### Boot integrity

8 of 8 passes, in order, one process; 16 slots; target 2 at 1242×2208, 0 rejected; 121 surface draws
on one surface; 120 arm samples all `ok 1`; the init bind retired 4/4 exactly once at wptr 6333,
101 dwords; 121 control draws, all 121 at 4/4; 3 wraps; ring full 0; **0 panic lines**.

### Ops

The system partition was fully re-flashed earlier in this session (§7.53), so this round ran
`SKIP_ROOTFS=1` — the plugin is unchanged and the rootfs was written in full, which is the only
condition under which skipping is allowed. Boot flash 0.27 s, capture 700 s.

The verdict block was proven in all four directions before the run: a log without the b544 line
prints **NOT JUDGED** and exits (a verdict that fires on a boot that never wrote the count would be
about the wrong experiment); the three real branches print **INERT**, **LIVE and the first
instruction is ours**, and **LIVE but not provably ours**. The preflight is two-sided: exit 0 on
`out/b544-b1.img`, exit 1 on `out/b543-b1.img` with exactly one complaint, the b544 string — so the
delta between the two images is one variable.

### The next question

Instructions 0 and 1 never land; 2 and 3 do. b545 should shift `OBJ_OFFSET` two instructions earlier
and change nothing else. If the box turns `B=ff G=ff` (white), the fetch was starting two
instructions in and the page *is* the source — which would explain every null in b543 at once. If it
does not move, the immediate form is the explanation, and the next step is a program built only from
constant reads, which removes immediates from the question entirely.

## §7.55 — b545: the declared offset is inert too, and the "immediate form" does not explain b543

b545 moved **one** number: the fragment object offset the bind declares, from 123 to 121 — two
instructions earlier, so that a fetch starting two instructions in would land on instruction 0. The
program stayed b543's, the constants stayed b542's, and `SP_FS_LENGTH_REG` went back to 5 so b544's
count would not be a second variable. The *write* offset was not touched: `drawPrepare` still puts
the program at +984.

```
OP2 GPU8916 F4b-2a: b545 FS LEN 5 (b544 ran 1) FS OFF 121 (was 123) in SP_FS_CTRL_REG0
```

Surface, both draws: `0xffbf0000 ×138`, `0xffbfff00 ×55`, `0xffbf00ff ×47`, `0xffbfffa2 ×2`,
other 14. Fill: `×28 / ×20 / ×10 / ×2`, other 4. **R = `0xbf`, A = `0xff` on every pixel.** The arm
table is unchanged: 15 arms `0xffbfff00`, arm 6 `0x0000ff00`, 8 samples each.

**The offset is not the cause.** Moving the declaration two instructions earlier changed nothing, so
the fragment stage is not fetching from the address this driver declares.

### The tail bucket is noise, and b544 said so in advance

| boot | 4th bucket | count |
|---|---|---|
| b543 | `0xffbf01a2` | 2 |
| b544 (count = 1) | `0xffbfffff` | 11 |
| b545 (count = 5, offset = 121) | `0xffbfffa2` | 2 |

Three different values for the same bucket across three boots that each moved a *different* variable,
two of which are inert. It drifts on its own. That retroactively settles §7.54's open note: the
`0xffbf01a2 → 0xffbfffff` move was **not** the instruction count, and it was right not to attribute
it. The load-bearing channels — R and A — have never moved.

### A correction to §7.54's own conclusion

§7.54 ended with "the immediate form becomes the remaining explanation". **That is wrong, and this
boot is what makes it wrong.** The immediate form would explain only the *head* — why `r0.x` and
`r0.y` are never written. It cannot explain the *tail*, because b543 changed a **constant read**,
not an immediate: instruction 2 went from `c0.z` (low dword 2) to `c0.x` (low dword 0), and R did
not follow. If the program at our address were executing, R would have become `0x3f`. It stayed
`0xbf`.

So the two observations are separate facts and must not be merged:

- **the head does not land** — `B = 00`, `G` per-pixel garbage;
- **the tail is not ours** — changing a constant-read instruction in every copy changes nothing.

The second is the stronger statement, and it says the executing program is not the one we write,
regardless of how its first two instructions are encoded.

### What the three nulls together establish

| what was varied | boots | result |
|---|---|---|
| program bytes in page, block-6 upload, bind upload | b543 | inert |
| the page at +984 / the upload | arms 0, 1 | inert |
| OBJ_START / OBJ_OFFSET | arms 3, 4, 5, **b545** | inert |
| the whole bind / indirect load | arms 13, 8, 9 | inert |
| instruction count | b544 | inert |
| the FS constant file | b542 | **LIVE** |

Every knob that would configure a *program* is inert; the one knob that feeds a *constant* is live.
That is not a picture of "the program is somewhere we have not looked yet" — it is a picture of a
fragment stage whose program this driver does not set, executing something that reads dword 2 and
dword 4 of the constant file we upload.

### Boot integrity

8 of 8 passes, in order, one process; 16 slots; target 2 at 1242×2208; 121 surface draws on one
surface; 120 arm samples all `ok 1`; the init bind retired 4/4 once; 129 control draws, all 129 at
4/4; 5 wraps; ring full 0; did not catch up 0; **0 panic lines**.

### Ops — an arithmetic error caught before it shipped

The white-box prediction was first written as `0xffffffff`. That is wrong: with R = `c0.z` = 0.75,
all four moves give `B=ff G=ff R=bf A=ff` = **`0xffbfffff`**. The synthetic verdict test — built to
prove the branch fires — returned "THE OUTPUT MOVED, BUT NOT TO WHITE AND NOT TO BLACK" on a
white-box log, which is how the error was found. The test was wrong in the same way the prediction
was; both are fixed, and the comment in the kernel now carries the correction and its provenance.

### The next question

The remaining discriminator has never been run: **move the VERTEX constants.** Every colour
experiment so far has moved `kFsConst`. If the box's colour actually comes from the vertex stage —
which is `kIr3CopyConst` reading `kVsConst` — then changing `kVsConst` moves R and every FS-program
null is explained by the colour never coming from the FS at all. If `kVsConst` does not move it, the
fragment stage is painting and the program it runs is simply not ours to configure.

---

## 7.56 — b546: the reference names the program (and two earlier claims fall)

### Why this section exists

b543, b544 and b545 were designed from this driver's own behaviour: each one moved a register the
submission already wrote and watched. All three were null. The prompt was fair — the vendored
reference tree (`ref/fd3/`, `ref/mesa-22.3.6/a3xx.xml`, `ref/a3xx_gpu.c`) had been in the repository
the whole time and had not been opened for four boots. It is open now, and it says four things.

### 1. `SS_INDIRECT` was already tested, and it was null

fd3's `emit_shader()` (`ref/fd3/fd3_program.c:100-140`) defaults to `SS_INDIRECT` — `src = SS_DIRECT`
only under `FD_DBG_DIRECT`. Our shader upload is `SS_DIRECT` (`op2_c3_load_state`, `OP2GPU8916.cpp`
dword0 `CP_STATE_SRC_DIRECT << 16`), and the constant path was switched to `SS_INDIRECT` in b423
after b419/b420 measured that `SS_DIRECT` does not deliver. That asymmetry is exactly the shape of
the deadlock — every program knob inert, the one constant knob live — and it is **already refuted**:
b519 arms 8 and 9 emitted the FS shader load with `SS_INDIRECT` from a page holding 0.5 and again
from one holding 0.25, and both boxes stayed `0xffffffff`. No boot needed; the hypothesis was
measured four hundred boots ago and the code said so.

### 2. §7.54 over-claimed: the count has two fields and b544 moved one

`ref/mesa-22.3.6/a3xx.xml:1412-1415` documents `SP_FS_CTRL_REG0.LENGTH [31:24]` — "FS length, unit
= 256bits". fd3 writes **both** that field (`A3XX_SP_FS_CTRL_REG0_LENGTH(fpbuffersz)`) and
`SP_FS_LENGTH_REG.SHADERLENGTH(fp->instrlen)`. b544 moved only the second, 5 → 1, and deliberately
left the first at 5. The result was inert, and that is consistent with *either* register being the
one that governs. So §7.54's headline — "the instruction count is inert" — is only true of
`SP_FS_LENGTH_REG`, and the field b544 held still is the one that could have been live. The correct
statement is "one of these two", which is the rule the b542 design error already cost us.

### 3. §7.55 moved the wrong field: placement, not entry

`ref/mesa-22.3.6/a3xx.xml:1283-1292` splits `SP_*_OBJ_OFFSET_REG` into three fields:

| field | bits | meaning |
|---|---|---|
| `FIRSTEXECINSTROFFSET` | 0:15 | **the entry point** — "start executing here" |
| `CONSTOBJECTOFFSET` | 16:24 | constant object start, 128-bit aligned |
| `SHADEROBJOFFSET` | 25:31 | where the object sits |

b545 moved `SHADEROBJOFFSET` 123 → 121 — the *placement* — and nothing moved. A fetch that starts
two instructions late is expressed by the first field, which this driver has written 0 to since
b343 and has never varied. §7.55 therefore did not test the hypothesis it was built to test, and its
conclusion ("the declared offset is inert") is a statement about placement only.

### 4. The arithmetic names the program, and it is the vertex one

`kIr3CopyConst` (`OP2GPU8916.cpp:2950`) is four moves and an `end`:

| instr | instruction | surface channel |
|---|---|---|
| 0 | `r0.x <- c0.x` | B = `0x3f` |
| 1 | `r0.y <- c0.y` | G = `0x7f` |
| 2 | `r0.z <- c0.z` | R = `0xbf` |
| 3 | `r0.w <- c0.w` | A = `0xff` |
| 4 | `end` | — |

Entered at **instruction 2** it writes `r0.z` and `r0.w` and nothing else: **R = 0xbf, A = 0xff,
B = 0x00, G unwritten.** That is byte for byte what every boot since b542 has drawn (`0xffbf??00`),
R = `c0.z` on three independent points (b541, b542, arm 6), A on a constant, B never anything but
00, G the per-pixel 00/ff patchwork of §7.51. It is also why `0x3f` and `0x7f` appear **nowhere** in
any histogram this project has taken: instructions 0 and 1 have never executed.

And `kIr3CopyConst` is the **vertex** program — what `drawPrepare()` writes at offset 0 of the
*shared* page. The FS can only reach that page through the defect b543 found, `op2_c3_shader_bind`
hard-coding `fsObjStart = shaderPhys`. So the fragment stage has been executing the vertex program,
two instructions in, and all three copies b543 rewrote were copies nobody reads. b515's arm 0 (0.5
at page +984) and arm 1 (0.5 in the upload) are explained the same way: both are the wrong slot.

`A = c0.w` or `c1.x` remains unseparated — the two have been equal in every sample — and CopyConst
reads `c0.w`, which is consistent rather than proved.

### b546 — the same shift, moved from the declaration to the bytes

b545 moved the declaration and left the bytes at +984. b546 moves the **bytes** 16 further in
(`A306_PROG_SHIFT_B546`) on both page copies and leaves every declaration, length, upload and offset
untouched; offset 0 is written by nothing this round, on purpose. One number, and not b545's number.

| outcome | what it means |
|---|---|
| uniform `0xffbf7f3f` | all four moves ran: the shared page is the source and the fetch starts +16 bytes past the declared start. The patchwork in G/B vanishing is the proof `r0.x`/`r0.y` are written at last. |
| R=`0x3f`, A=`0x7f` | the FS's **own** page is the program (`kIr3FsProbeXY`'s tail reads `c0.x`/`c0.y`) — a different page, same conclusion: our bytes ran. |
| black / `0x00000000` | the SP does read the +0 slot: the address is +0 and the "+2" is not a fetch offset. |
| unchanged `0xffbf??00` | the shift is inert too; the +2 is not an address offset and `FIRSTEXECINSTROFFSET` is the knob. |

What this boot does **not** claim: that the entry is +2. It tests the one compensation that does not
depend on knowing the units of the entry field, and every outcome above is informative.

### The three claims that fall

- §7.54 "the instruction count is inert" → inert **for `SP_FS_LENGTH_REG`**; `SP_FS_CTRL_REG0.LENGTH`
  was never moved, so the count has not been tested.
- §7.55 "the declared offset is inert" → the **placement** field is inert; the **entry** field was
  never varied.
- §7.55 "the immediate form becomes the remaining explanation" → already corrected in place, and now
  doubly wrong: the explanation that fits all four boots is that the program which runs is not the
  one being configured, which is a statement about the address and the copy, not about the opcode.

---

## 7.57 — b546: the shift moved the picture, and the verdict was blind to it

### What changed

The program was written 16 bytes further into both pages (`A306_PROG_SHIFT_B546`) and offset 0 was
left holding whatever was there before. Every register, length, upload and declared offset was
untouched — this was the first boot in the series that moved the *bytes* rather than the *declaration*
(b545 moved the declaration and left the bytes at +984).

### What happened

| | b545 | b546 |
|---|---|---|
| dword 0 (`first`) | `0xffbfff00` | `0xffbfffff` |
| B | `00` | **`ff`** |
| G / R / A | `ff` / `bf` / `ff` | `ff` / `bf` / `ff` |

B moved on **all 120 arm samples**, and the sampled box became `4 distinct in 256 changed, other 157`
— **identical on all 9 passes**, so the pattern is deterministic, not noise. On screen the box was
blue, pink, green, yellow and red. All 120 arms still agree, so the **name still does not select**.

### The verdict was wrong, and a human caught it

The b546 verdict enumerated four values, computed R and A from those four, and printed **"THE SHIFT
IS INERT TOO"** — while 157 of 256 sampled pixels sat in the bucket it called `other` and never
looked at. The person looking at the phone reported blue, pink, green and yellow, and was right.

This is the same failure as the count-baseline bug (§7.53) in a new dress: **a verdict may not read a
null off the subset it happens to enumerate.** The fix, in `tools/b546-run.sh` and every runner
derived from it:

- the fraction in `other` is part of the measurement, and a large `other` is a *movement*, not a null;
- a `partial` branch for the case where one of the two fingerprints appears;
- `same_as_before` requires the enumerated set to be within the known old alphabet **and** `other` to
  be small, instead of testing `Bs == [0x00]` (which b545's own table already violated: B was
  `{00, ff, a2}`).

### The confound, named before the next boot

b546 left offset 0 stale. So "the box changed" cannot be separated from "we deleted the program from
the address the SP reads". The movement is real; its cause is **not named**. §7.56's "+2
instructions" remains the leading arithmetic, not a confirmed mechanism.

### Boot integrity

9 passes, 120/120 arm samples `ok 1`, fences 4/4 on every surface draw, wraps re-establishing
normally (rptr → 0, wptr 0, "the CP took it"), **0 panic lines**.

### b547 — the compensation moves from the address into the bytes

Address back to 0 (b545's placement, the last known behaviour); the program gains two leading `nop`s:

| instr | | surface channel |
|---|---|---|
| 0 | `nop` | — |
| 1 | `nop` | — |
| 2 | `mov r0.x <- c0.x` | B = `0x3f` |
| 3 | `mov r0.y <- c0.y` | G = `0x7f` |
| 4 | `end` | — |

Length stays 5, so `SP_FS_LENGTH_REG`, `SP_FS_CTRL_REG0.LENGTH`, the HLSQ `INSTRLENGTH` and every
packet length are untouched. One variable: the bytes.

**Why it does not depend on knowing the offset.** Fetch at the declared start → `nop, nop, mov, mov,
end`. Fetch two instructions in → `mov, mov, end`. **Both give B=`0x3f` and G=`0x7f`.** The boot asks
only whether the bytes we write are the bytes that run — the question F4b-2a has been unable to answer
for thirty-three rounds. Neither value has ever appeared in any table this project has taken.

Known and accepted: the same program goes to the shared page, which is the **vertex** program, so the
clip position becomes `(c0.x, c0.y)` = `(0.25, 0.5)` and the box may move or shrink. That is b516
arm 4's predicted signature, and if it happens it is a second confirmation that the VS reads the same
page.

| outcome | reading |
|---|---|
| B=`0x3f` and G=`0x7f` | the bytes ARE the program; F4b-2a is down to the name |
| one of the two only | one constant move executed — a first, and a different world |
| unchanged `0xffbf??00` | the pad is inert; the FS executes none of our copies |
| black | nothing drew, or the VS's position collapsed — read the fill table first |

---

## 7.58 — b548: the box comes back, and the fragment copies are dead

### What changed

b547's collapse showed that writing the padded program to the *shared* page destroys the vertex
stage's clip position. b548 restored that page to its vertex program and left the pad on the three
**fragment** copies only: the FS's own page, the block-6 upload and the bind upload. Length 5, shift
0, no register touched.

### What happened

```
surface: 4 distinct in 256 changed -- 0xffbfff00 x61  0xffbf00ff x44
                                    0xffbf0000 x137  0xffbf0001 x2   other 12
```

Decoded: **R = `0xbf`, A = `0xff` on every pixel; B and G back to the 00/ff patchwork; no `0x3f`, no
`0x7f` anywhere.** Byte for byte b542–b545. The box returned (256 changed dwords, `other` 12), so the
vertex restore took, and the fragment output did not move by one value.

The fill drew almost nothing: `3 distinct in 6 changed dwords` on one pass, `0 distinct in 0 changed`
on the others. In b545 the fill painted 64 dwords. The fill path and the surface path are therefore
not the same program, and the fill is the one that has gone quiet.

### What b547 and b548 establish together

| boot | what it did | what it proves |
|---|---|---|
| b547 | pad on the **shared** page | the vertex stage executes instructions **2 and 3** of it — the clip position became exactly `(c0.x, c0.y, undefined, undefined)` and nothing drew. **The entry is two instructions in.** |
| b548 | pad on the **three fragment copies** | the fragment stage reads **none** of them — no value moved. |

Neither statement was available from a colour experiment; the first came from geometry, the second
from a null with a live instrument in front of it.

### The remaining candidate

`op2_c3_shader_bind` declares `fsObjStart = shaderPhys` with `SHADEROBJOFFSET = 123`, i.e. shared
page **+984**, and `+984` holds `kIr3MovOne`. With the entry at +2 instructions the fragment fetch
would land at **+1000** — an address this driver has never written. That is b549: write the padded
program at `shared + 1000`, leave `+0` (the vertex program) and `+984` (MovOne) exactly as they are,
so the box cannot collapse and the only variable is that one write.

| outcome | reading |
|---|---|
| B=`0x3f`, G=`0x7f` | the FS reads the address the bind declares and the entry is +16 — F4b-2a is down to the name |
| unchanged `0xffbf??00` | the declared address is dead too; every copy this driver can name is excluded |
| no box | not b549 — nothing the vertex stage reads was touched |

## 7.59 — b550: the register names the FS's own page, and the fragment stage executes it

**The defect, fixed.** `drawPrepare()` writes `SP_FS_OBJ_START = fShaderFsPhys`. Then
`op2_c3_shader_bind()` — which runs *after* it — overwrote that same register with `shaderPhys`,
the **shared** page. Every boot from b343 on therefore declared the shared page to the fragment
stage, and the FS's own page was filled and never named. b550 changes exactly two things:
`fsObjStart = gOP2ShaderFsPhys` (published as a global because the bind is a static free function
and cannot read the member) and `fsObjOff = 0` instead of 123.

**The measurement.** `FS OBJ_START = FS PAGE 0x91b35000 (offset field 0)`, and every enumerated
dword in both histograms has B=`0x40` and G=`0x80`:

| value | count (surface, 256) | count (fill, 64) | B | G | R | A |
|---|---|---|---|---|---|---|
| `0x00008040` | 109 | 31 | 40 | 80 | 00 | 00 |
| `0xff008040` | 72 | 21 | 40 | 80 | 00 | ff |
| `0x00ff8040` | 54 | 10 | 40 | 80 | ff | 00 |
| `0x69008040` | 2 | 2 | 40 | 80 | 00 | 69 |
| other | 19 | 0 | — | — | — | — |

B and G are `c0.x` = 0.25 and `c0.y` = 0.5, written by `kIr3FsPad2XY` **entered at instruction 2**;
R and A are the channels the program never writes, and they take the 00/ff patchwork. This is the
first table in the series that no earlier program can explain. The user's panel reading —
"yellow/orange and green" — is `0x00ff8040` (R=ff) and `0x00008040` (R=00): the same two dwords,
seen from the other end.

**The prediction was a pair, and the pair resolved.** c0 = (0.25, 0.5, 0.75, 1.0); 0.25 is `0x40`
rounded and `0x3f` truncated, 0.5 is `0x80` and `0x7f`, and 0.75 — the only value this project had
ever seen — is `0xbf` both ways. The old pre-registration said "B=0x3f, G=0x7f" and would have
rejected a true positive. The conversion is **round-to-nearest**. A mixture of the two rules is
explicitly not this program and the verdict now says so.

**What this re-reads.** Every null about the fragment copies was taken while the register pointed at
the shared page:

- b541 (page plant), b543 (FS page program), b544–b546 (length/placement), b548 (three copies),
  b549 (shared +1000, the declared address) — all inert **for a register that had already been
  overwritten**. They are not evidence that those copies are dead; they are evidence that the
  register was.
- b522 wrote the FS page with the name-selected program, per arm, logged 17 times with the right
  program, and the output did not move. That was read as "the fetch is cached per address". It has
  a simpler explanation: the register named the shared page, so the FS page was never read at all.
  **The caching claim is not established** and has to be re-measured now that the address is live.

**What did not move.** Every arm drew `0x00008040` except arm 6. The name still does not select the
program, because the FS page's contents are a constant in `drawPrepare()` and no arm writes them.
F4b-2a's address half is closed; the remaining half is to make the name choose what is written to
`fShaderFsVirt`.

**One unexplained datum, recorded rather than explained.** Arm 6 (zero constants, "predict BLACK")
drew `0x0000c7c7` — B=G=`0xc7`, 8 samples of 8 — where the zero block should give B=G=0. It is the
only arm that differs, the value is one no program in this driver writes, and it is the first lead
the arm mechanism has produced. Do not fold it into the b550 result; it needs its own boot.

Boot health: 120/120 arms drew, 0 refusals, 0 panics, 133/133 control draws at 4/4, 5 wraps.

## 7.60 — b551: the name reaches the kernel, and the program is latched at the FIRST fetch

**What the boot did.** `drawPrepare()` now writes `kOp2FsProgs[gOP2FsProg].prog` to the FS page
instead of `kIr3FsPad2XY`. The kernel's own per-draw line shows the name IS selected:

```
OP2 KMD: F4b-2a fs "ca_uber_fragment_lp0_cp0_fo1" prog 1 where 0 ... -> first 0xffffffff
OP2 KMD: F4b-2a fs "ca_uber_fragment_lp0_cp0_fo2" prog 2 where 9 ... -> first 0xffffffff
```

`prog 1` for fourteen arms and `prog 2` for where 9 and 14 — so `gOP2FsProg` follows the name.
And **every one of the 120 arms drew `0xffffffff`**: the surface histogram is *one distinct value
in 256 changed dwords*. Two different programs, one identical result. The panel was a completely
white box.

**Why white.** `0xffffffff` is `kIr3MovOne` — `fo0`, index 0, the value `gOP2FsProg` holds before any
name has been selected. The FS page is written in `drawPrepare()`, which `stateProbe()` calls, and
the *first* `stateProbe` of the boot runs before any `SUB_SHADED` has named anything. So the first
content written to the page is `fo0`, and that is what every later draw executes. The in-draw
re-bind was emitted 128 times (`FS re-bind ... objstart 0xb2c13000`) at an address the init bind
never named, and it changed nothing either.

**Two claims fall, and the first is the important one.**

**1. THE ENTRY IS 0, NOT +2.** §7.56 made "the SP enters the program two instructions past its
declared start" the live hypothesis, from b547's geometry and b550's colours. Both used
`kIr3FsPad2XY`, whose first two instructions are **nops** — so entering at 0 and entering at 2
execute the same instructions and produce the same pixels. The pad could never have distinguished
them. b551 does: `kIr3MovOne` at +2 would write only z and w, leaving B and G the 00/ff patchwork;
the box is *uniformly* `0xffffffff`, which needs all four channels written. The entry is 0.

Consequence: `expect` in `kOp2FsProgs` (`0x80808080` for fo1) is the correct prediction after all,
and the arm table's `MISMATCH` is a real mismatch rather than a mis-stated prediction.

**2. The program is latched at the first fetch.** The page is rewritten on every draw (stateProbe
runs per draw — 325 `C3Y: step` lines against 120 arm draws) and flushed each time, and the output
never moves. A fresh address written in-draw (128 `FS re-bind` lines, all to `0xb2c13000`) does not
move it either. So the SP takes the program once, from the page the INIT bind named, and neither a
new content nor a new address afterwards reaches it.

**What this means for F4b-2a.** "The name selects the program" cannot be done by rewriting the page
per draw — the write is real and it is simply not read. The name has to be known *before the first
fetch*, which means before the init bind. That is b552: hold the init bind until the first draw that
carries a name, and put that name's program on the page first. The prediction is then that name's
own colour (`0x80808080` for fo1), and the rung closes for one name per boot rather than per arm.

Boot health: 120/120 arms, 0 refusals, 0 panics.

## 7.61 — b552: the program is latched by the FIRST DRAW, not by the bind

**The change.** The init bind refuses to run until `op2_c3_fs_select()` has succeeded, and it writes
that name's program onto the FS page immediately before declaring it.

**It waited, and it wrote the right program.** The capture carries both:

```
b552 DEFERRED BIND after 65 unnamed draws, prog 1 [ca_uber_fragment_lp0_cp0_fo1],
                  page virt 0xfffffff002a74000 phys 0x91b3e000
b552 FS PROG name 1 [ca_uber_fragment_lp0_cp0_fo1] instr0 3f000000 20444000 ... expect 80808080
```

Sixty-five draws reached `drawInto` before any name existed. The bind then ran once, with the page
non-NULL (so the write ran), holding `kIr3MovHalf` — 0.5 in all four channels — and declared that
page at offset 0.

**And the box is still `0xffffffff`:** one distinct value in 256 changed dwords, 120/120 arms.
`kIr3MovOne`, index 0, the program the page held during those sixty-five draws.

**So the latch point is the FIRST DRAW, not the bind.** Those 65 draws fetched the program while the
page still carried index 0, and the SP never looked again. Deferring the bind to draw 66 is already
too late — the fetch it was meant to control had happened 65 draws earlier. b551's conclusion was
right about the latch and wrong about what triggers it.

**Why this cannot be fixed by scheduling the bind.** The first draw of the boot is the driver's own
fill (130 control draws appear in this log, the first long before any `SUB_SHADED`), and QuartzCore
names its fragment shader later. So no name exists at the moment the program is decided. The page's
content at that first draw is whatever `gOP2FsProg` defaults to — index 0.

**What is left, and it is now a design question rather than a measurement.** Two routes:

1. Make a name exist before the first draw — the plugin declares its fragment name at load time,
   ahead of `-commit`. Then the page's first content is that name's program, and the box shows its
   colour. This demonstrates the channel end to end, for one name per boot.
2. Prove the rule with a third colour first (b553): leave everything alone and change only the
   *initial* `gOP2FsProg` from 0 to 2. The page then holds `kIr3MovQuarter` at the first draw and the
   prediction is `0x40404040` — a value that has never appeared in this series. That is the missing
   control for "the page content at the first draw is what runs", and it costs one constant.

Route 2 first: it is one variable, it cannot be confused with the name plumbing, and if it fails
then route 1 cannot work either.

Boot health: 120/120 arms, 0 refusals, 0 panics.

## 7.62 — b553: the page's content at the FIRST DRAW is what runs

**One initialiser.** `static uint32_t gOP2FsProg = 2U;` — nothing else changed from b552.

**The prediction was `0x40404040` and the box is `0x40404040`:** one distinct value in 256 changed
dwords, 120/120 named samples. That is `kIr3MovQuarter` — 0.25 in all four channels — and it is a
dword that appeared nowhere earlier in this series: not `0xffffffff` (index 0), not `0x00008040`
(the pad), not `0x80808080` (fo1). On the panel it reads as dark grey, because 0x40 is a quarter of
each channel and a quarter of alpha.

The capture carries the initialiser itself, so this is not a verdict about a stale image:

```
b553 INITIAL PROG 2 [ca_uber_fragment_lp0_cp0_fo2] expect 40404040 -- the page the FIRST draw fetches
```

**And the deferred bind still ran, after 65 draws, with prog 1 — and did not take.** That is the
second confirmation of b552 in the same log: the bind wrote `kIr3MovHalf` at draw 66 and the box
stayed at index 2's quarter, so the fetch it was meant to control had happened 65 draws earlier.

**The chain is now complete and each link is measured, not inferred:**

| link | boot | how it was measured |
|---|---|---|
| the register names the FS's own page | b550 | pad's colour appeared; `FS OBJ_START = FS PAGE ...` |
| the entry is instruction 0 | b551 | uniform `0xffffffff` needs all four channels written |
| the program is taken once, by the first draw | b552 | bind at draw 66 wrote fo1; box unchanged |
| what it takes is the page's content at that draw | b553 | index 2 → `0x40404040`, a value never seen before |

**What remains is not a defect and cannot be fixed by moving the bind again.** At the first draw of
the boot no fragment *name* exists: the first draw is the driver's own fill, and QuartzCore names its
shader later. So the program is decided before there is anything to select it with. The next step is
therefore a lifecycle change, not a GPU experiment — the name must exist before the first draw, which
means the plugin declaring its fragment name at load time, ahead of `-commit`.

## 7.63 — b554: the name must exist before the first draw, and §7.62 was half wrong

**§7.62's last paragraph was an inference and it was wrong in its cause.** It said: *at the first draw
of the boot no fragment name exists, because the first draw is the driver's own fill and QuartzCore
names its shader later.* The conclusion — the name has to arrive earlier — survived; the reason did
not, and the reason is what decides whether the fix is possible at all.

b552's log, already on disk, settles it without a boot:

```
line 1354  OP2 AGX: user client opened (type=1)
line 1354  OP2 METAL: plugin loaded (pid 46 backboardd)
line 1473  OP2 GPU8916 C3Y: step 0 VFD_INDEX_MAX=0x00000005   <- the FIRST draw
```

Zero `C3Y: step` lines precede line 1354 — the whole file was counted, not sampled. **The plugin is
already loaded when the first draw of the boot happens.** The 65 unnamed draws b552 counted all fall
between those two line numbers: they are draws made after `+load` and before the first submission
that carried a name. So the name was never missing because the plugin had not loaded; it was missing
because **a name could only travel inside a submission that also drew**, and the first such
submission came 65 draws too late.

That distinction is the difference between "impossible" and "a lifecycle defect", and it is why b554
is worth a boot rather than an architectural redesign.

**The change, and it is one variable.** A fourth submission kind, `OP2_KMD_SUB_DECLARE` (4u), selects
the program `fsName` names and draws nothing — no surface, no ring packet, no arm, so it is safe at
`+load` when the plugin has no device, queue or texture. `op2_c3_fs_declare()` is
`op2_c3_fs_select()` plus the measurement: **how many draws had already reached `drawInto` when the
name arrived.** The plugin sends it as the first statement of `+load`, before the device class is
built, with `ca_uber_fragment_lp0_cp0_fo1`.

fo1 and not fo2, and the choice is the experiment: the kernel's initialiser is still index 2 (b553),
so the incumbent colour is `0x40404040` and a declare that takes **must** move it. Declaring fo2
would predict the colour already on the panel and could pass with nothing having happened.

**A defect found by reading the return path, before any boot.** The tail of `op2_kmd_submit()`
returns `kIOReturnSuccess` only when `ok || refused`. A declare sets neither — it has no fill and no
draw result — so a *successful* declare would have returned `kIOReturnError`, and because IOKit does
not copy the structure output back on an error return, the plugin would have read `ok 0 status 0x0`
for a declare that worked. That is b515's trap running in the opposite direction. Fixed by setting
`ok` from the same expression that sets `out.ok`. The verdict now also refuses to treat a non-zero
`kr` as a refusal, for the same reason.

## 7.64 — b554: the name selects the program. F4b-2a's mechanism is complete.

**Predicted `0x80808080`, measured `0x80808080`, 120/120 named draws, 256/256 changed dwords.**
The three instrument lines, in the order they matter:

```
b554 DECLARE "ca_uber_fragment_lp0_cp0_fo1" -> prog 1, 0 draw(s) before this name (named 0, initbound 0), expect 80808080
b554: DECLARE "ca_uber_fragment_lp0_cp0_fo1" -> kr 0x0 ok 1 status 0x0
b552 DEFERRED BIND after 0 unnamed draws, prog 1 [ca_uber_fragment_lp0_cp0_fo1], page virt 0xfffffff002a5d000
```

`0 draw(s) before this name` is the whole experiment: b552's 65 became 0, because the name is said at
`+load` instead of inside the first submission that drew. The page's virtual address is non-NULL in
the deferral line, so `drawPrepare()` had already run — the program on the page at the first fetch was
the one the declare had selected, written by the ordinary per-draw path, not by the deferral.

**There is no `b553 INITIAL PROG` line, and its absence is the second half of the proof.** That print
sits inside `if (gOP2WaitN == 1U)`, i.e. in the branch that runs when *no* name exists. With a name at
draw 0 the branch is never reached, so the initialiser — still index 2 — was never consulted. The
absence is only evidence because the code that would have printed it was reachable on every previous
boot and is proven present in the image by preflight.

**The panel could not have decided this, and that is worth recording.** Both programs write a
non-opaque alpha, so both composite dark over black:

| boot | dword | colour × alpha | composite |
|---|---|---|---|
| b553 | `0x40404040` (kIr3MovQuarter) | 0.25 × 0.25 | `#101010` |
| b554 | `0x80808080` (kIr3MovHalf) | 0.50 × 0.50 | `#404040` |

The box is four times brighter than b553's and still reads as "dark grey" — the observation *"same
box is now gray or like black"* is consistent with the change, not evidence against it. This is the
first rung where the read-back and not the panel is the primary evidence, and it is the read-back
that is unambiguous.

**The split by name is the last link.** 104 samples selected fo1 and 16 selected fo2 — every one of
the 16 drew `0x80808080` too. A name that arrives after the fetch cannot move a latched program, so
the selection has to happen before the first draw and nowhere else. That is now measured twice in one
log: once by the count (0) and once by the arms that lost.

**F4b-2a is closed.** The chain, every link measured:

| link | boot | how |
|---|---|---|
| the register names the FS's own page | b550 | the pad's colour appeared; `FS OBJ_START = FS PAGE ... (off 0)` |
| the entry is instruction 0 | b551 | uniform `0xffffffff` needs all four channels written |
| the program is taken once, by the first draw | b552 | the bind at draw 66 wrote fo1 and the box did not move |
| what it takes is the page's content at that draw | b553 | index 2 → `0x40404040`, a dword never seen before |
| **a name that exists before that draw selects it** | **b554** | **declare at `+load`: 0 draws, `0x80808080` ×120** |

**The open question this raises is architectural, not a defect.** This GPU takes the fragment program
**once per boot**. A Metal driver on it can therefore run one fragment program at a time, chosen at
load, and nothing in a draw can change it. Whether that is a real property of the SP or an artefact of
the address we declare is now the only question left in F4 — and it is a new rung, not a fix to this
one.

## 7.65 — b555: the address does not reach the SP. The latch is per boot.

§7.64 closed F4b-2a's mechanism and left one question: the fragment program is taken once, but *once
per what*? The two worlds were "the SP holds one program for the whole boot" and "the fetch is keyed by
address, so a new address would be re-fetched" — and the second would make per-draw program selection
reachable by rotating pages.

**A correction first, because it changed the design and it is the kind of thing this document has to
carry rather than quietly fix.** The first draft of b555's premise was "no boot has ever declared a
second physical page to the fragment stage". That is false, and b554's own log says so: arms 5, 7, 8,
9 and 10-13 each emit a two-register re-bind inside the drawing submission naming arm 3's page —

    FS re-bind (arm 5) objoff 0x00800000 objstart 0xb2d10000 (page 0xb2d10000, bind_in_draw 0)
    ... 128 such lines, eight slots × sixteen passes ...

— and arm 9, whose name is fo2, put `kIr3MovQuarter` (0.25) on that page while still drawing
`0x80808080`. So "a different page, holding a different program, declared in the drawing submission"
had already been measured, and it did not move the output. b555 would have been a repeat if it had
been built on the claim as first written.

**What b555 actually adds.** The re-bind lands *after* `drawPrepare()` has written `OBJ_START = page A`
in the same submission, so a fetch latched at the state block's commit would never see it; and an
in-draw bind is the shape b520 found wedges this CP. Two instruments were therefore still untested:

- a bind in a submission **of its own** naming a *different* page — b552's named the same page A, and
  it retired 4/4;
- the eight self-re-binding slots carrying that new page, rather than arm 3's.

b555 issues both, at a known arm draw, so the comparison is **paired inside one boot**: every arm has
four samples on each side, and no boot-to-boot variation can explain a difference.

**The instrument.** `kIr3MovEighth` = 0.125 → `0x20202020` under the rounding rule b550 measured
(`0x1f1f1f1f` if the rule is truncation); neither value has appeared in any table since b514. A second
4 KB page holds it, written **once** and never rewritten, so a change in the read-back cannot be the
bytes. `op2_c3_fs_arm_tick()` counts SUB_SHADED submissions from `OP2AGX` — not from `drawInto()`,
because the b532 fill draws are nested inside an arm's own `drawInto` with the arm flag still set, and a
counter there would count up to 160 draws for one arm — and flips at **arm draw 61**, the boundary
between pass 4 and pass 5 of the 8×15 sweep. 60 arm draws is exactly four complete passes.

**Measured.**

    b555 PAGE B 0x91b32000 holds kIr3MovEighth 0.125 (dwords 3e000000 20444000), page A 0x91b31000
    b555 FLIP at arm draw 61 (after 60): FS OBJ_START 0x91b31000 -> 0x91b32000
    b555 FLIP BIND at arm draw 61: OBJ_START 0x91b32000, 101 dwords at 2714, fences 4/4, wrap 0

    before the flip  64 re-bind lines, objstart 0x999f8000  (page C)
    after  the flip  64 re-bind lines, objstart 0x91b32000  (page B)

    paired table: every arm, before and after, drew 0x80808080 ×4
    120/120 samples, 0 after-samples that failed to draw or to write

So after arm 61 page B was in force for **every** draw: the eight re-binding slots declared it
themselves, and the seven that write no `OBJ_START` of their own inherited the flip bind. All sixty
still drew `0x80808080` — the program that the first fetch took.

**One instrument did not fire, and the verdict was rewritten because of it.** `stateProbe()`'s
`OBJ_START` write was made flip-aware too, and its `DECL page B` line never printed. The reason is
structural, not a failure: `stateProbe()` is the F4b-1 probe and it is **not in the path the sweep
draws through** — the only writers of `SP_FS_OBJ_START` in a drawing submission are
`op2_c3_shader_bind()` and the eight slots' re-bind (three sites in the whole file, checked by grep).
The first version of the verdict said "declared by the drawing submission from arm draw 61", which
would have been a claim about a writer that never wrote; it now names the bind and the re-bind, and
says plainly why the probe line cannot appear.

**The conclusion, and its strength.** Three distinct physical addresses have now been put in force
after the first fetch — page A (the same address, new bytes: b551/b552/b553), page C with fo2's program
(b554's arms 5-13), and page B with 0.125 (b555) — and the read-back has not moved by one dword. The
address does not reach the SP once the program has been taken, so the one-program-per-boot latch is a
property of the part and not an artefact of the experiments having rewritten one page.

**What is left is structural, not another register.** A second pipe or context, or a re-init of this
one, are the only shapes that could give a second program in one boot. Until one of them is measured,
a Metal driver on this part must design around one fragment program per boot: a single program that
serves every draw, with the per-draw difference carried by constants (which *are* re-read per draw —
b519's arm 6 and b420) rather than by the program.

## 7.66 — b556: the latch is the instruction cache, and §7.65 is withdrawn

**The objection §7.65 could not answer.** b555 ended with "the one-program-per-boot latch is a
property of the part". A property of the part has to survive the reference implementation, and it does
not: fd3 emits a full program state per draw and changes fragment programs inside one frame as a
matter of course (`fd3_program_emit`, one `SP_FS_OBJ_START` reloc per program). If real a3xx silicon
can do that, then what b550–b555 measured was a property of *the state this port writes*, and the
question becomes which field of that state holds the fetch.

**The field, from the register database rather than from a hypothesis.** `a3xx.xml`,
`SP_FS_CTRL_REG0` (dword 0x22e0): bit 1 = `INSTRBUFFERMODE`, bit 2 = `CACHEINVALID`. And
`adreno_common.xml`, enum `a3xx_instrbuffermode`:

    BUFFER => execute out of state memory
    CACHE  => use available state memory as local cache
    NOTE that when CACHE mode, also set CACHEINVALID flag!

This file has written bit 1 set and bit 2 clear since b343 — BUFFER, never invalidated. b405's CACHE
arm cleared bit 1 and left bit 2 clear, which is exactly the half of the pair the note warns about,
and it could not have detected a refetch anyway: both copies held the same bytes, so "the page
program ran" was the answer under either mechanism. So "the fetch is cached and nothing clears it"
had only ever been measured in a configuration where nothing asked for it to be cleared.

**The boot.** One variable against b555, which is its own control: the flip at arm draw 61 still
declares page B (0.125), and from that arm on every write of `SP_FS_CTRL_REG0` — the bind's, and
`stateProbe()`'s — carries CACHE (bit 1 clear) + CACHEINVALID (bit 2 set). Page A's bytes, the offset,
the length, the constants, the arms and the CMDLINE are untouched.

**Which writer was reached, measured and not assumed.** The arm sweep does not draw through
`stateProbe()` — its `b555 DECL page B` line has never printed, in b555 or in b556 — and
`drawPrepare()` does not write `SP_FS_CTRL_REG0` at all. So the only writer in the sweep's path is
the flip bind, and its read-back (`0x05340414`) is the proof that the pair reached the SP. The mode a
draw executes under is whatever the last bind left, which is why one bind at the flip governs every
later arm. An earlier draft of this section said "`drawPrepare()`'s per-draw block", which would have
been a claim about a writer that never wrote; the kernel comments were corrected the same way after
the run, and the image that produced these numbers predates the correction by comments only.

**Measured.**

    b555 PAGE B 0x91b33000 holds 3e000000 20444000 (0.125), page A 0x91b31000
    b555 FLIP at arm draw 61 (after 60): FS OBJ_START 0x91b31000 -> 0x91b33000
    b556 MODE CACHE|CACHEINVALID from this arm on: FS_CTRL0 bit1=0 bit2=1
    b555 FLIP BIND at arm draw 61: 101 dwords at 2714, fences 4/4, wrap 0
    b556 CTRL0 readback 0x05340414: instrbuffer CACHE (bit1=0) cacheinvalid bit2=1 -- the pair LANDED

    before the flip  60 samples, 0x80808080 (all 15 arms, 4 each)
    after  the flip  60 samples, 0x20202020 (all 15 arms, 4 each)
    after-samples that did not draw or did not write: 0
    control draws 121/121 at 4/4, wraps 3, ring full 0, kernel panic 0

The register read-back is what makes the null falsifiable and it is the reason this boot is not
another b555: `0x05340414` is the written value, bit for bit, read out of the block after the bind
retired. So the mode reached the SP, and the colour that changed is a statement about the fetch.

**What it establishes.** The fragment program is fetched into an instruction buffer and cached; a
declared address is not looked at again while that copy is valid; and `CACHEINVALID` is the field that
drops it. Three addresses in b551–b555 were invisible because nothing invalidated the copy — not
because the address cannot reach the SP. b555's structural conclusion is therefore **withdrawn**, and
so is the driver rule that followed from it: a Metal driver on this part does *not* have to run one
fragment program per boot. Per-draw program selection is available, by declaring the address and
invalidating in the same submission.

**What it does not say.** Two bits moved together, as the reference says they must, so this boot does
not separate "the mode switch made the SP fetch" from "the invalidation did". b405's CACHE-only arm is
not a separation either — it could not have seen a refetch. The clean follow-up is one bit: CACHE with
`CACHEINVALID` clear (bit1=0, bit2=0) against page B, same flip, same table; if that also draws
`0x20202020`, the mode is the trigger and the invalidation is redundant for a declared address, and if
it draws `0x80808080` the invalidation is load-bearing and must be written with every program change.

**One writer was again not reached, and the verdict does not claim it.** `drawPrepare()`'s FS block
prints `b555 DECL page B` once when it first declares the new address, and that line did not appear —
in b556 or in b555. The sweep's drawing submissions do not pass through that block; the writers that
matter are the bind and the eight self-re-binding slots, and the 64 post-flip re-bind lines name
`0x91b33000`. The mode that landed is the bind's. The per-draw write in `drawPrepare()` is correct
code on a path this sweep does not take, and it is kept for the path that does.

## 7.67 — what b556 re-opens, and what it leaves standing

b556 changed what "the output did not move" means. Every null taken **after the first fetch** was
taken against a cached instruction copy that nothing invalidated, so it is evidence about the cache
and not about the field it was attributed to. Every null taken **at init**, before any draw, is
untouched: there was nothing cached to answer for it.

The classification is mechanical, and it is the only thing that decides it:

| claim | section | when the write happened | status after b556 |
|---|---|---|---|
| a fresh page declared in-draw → no change | §7.21–7.22 (b517) | after the first fetch, new address | **RE-OPENED** — a new address *is* fetched once the cache is invalidated |
| the executing page rewritten in-draw with 0.25 → no change | §7.22 (b519) | after the first fetch, same address | **RE-OPENED** — cached copy, nothing invalidated |
| the bind's declarations do not reload (arms 10–12) | §7.27 (b520) | after the first fetch | **RE-OPENED, and now explained** — the declaration was `SP_FS_CTRL_REG0` with BUFFER and CACHEINVALID clear; b556 is that register with the bit set, and it reloads |
| a bind inside a drawing submission wedges the CP | §7.27–7.28 (b520/b521) | structural | **STANDS** — a wedge is not a colour, and no cache state produces fences 0/4 |
| the executing page cannot be rewritten | §7.29 (b522) | after the first fetch, same address | **RE-OPENED** — "cannot be rewritten" was "was not invalidated" |
| the bind does not load the page | §7.51 (b541) | at init | **STANDS** — the page, not the bind's upload, is what runs |
| which copy runs: ProbeXY, CopyConst, the arithmetic | §7.53–7.57 (b543–b546) | at init | **STANDS** |
| the entry is two instructions in (geometry moved) | §7.55 (b547) | at init | **STANDS** |
| the fragment stage reads none of the three copies | §7.58 (b548) | every draw — the FS page memcpy is in `drawPrepare()` | **RE-OPENED** — cached, and b556 shows the declared page is read on a refetch |
| three addresses, not one dword moved | §7.59–7.65 (b550–b555) | after the first fetch | **SUPERSEDED** by b556 |

"Re-opened" is precise and it is not "the opposite is true". b522 did not show the page is rewritable;
it showed that a rewrite without an invalidation is invisible. b548 did not show the fragment copies
are dead; it showed the same. The opposite has to be measured, and the cheapest measurement is now
obvious and it is not a new register:

**one page, rewritten in place, plus CACHEINVALID.** If the SP refetches from the address it is
already executing when the copy is invalidated, then a driver never has to rotate pages at all — it
writes the program it wants into the page the stage already names and drops the cache. That is
strictly simpler than the two-page scheme §7.66 proposed, and it is one boot: the b556 kernel with the
flip replaced by a page-A rewrite of `kIr3MovEighth` plus the same mode pair.

What is *not* on this list, and must not be quietly folded into it: b520/b521's wedge, and every
init-time result. A cache explanation that also swallowed a CP deadlock would be the same mistake in
the other direction.

## 7.68 — b557: the cache is keyed by the address, and a second writer turns out to be inert

**The question b556 left open.** b556 moved two things at the flip — the declared address (page A →
page B) and the mode pair — and the stage refetched. Which of the two did it is the driver's memory
model: if an invalidation is enough, one page rewritten in place serves every program; if the address
has to move, the driver keeps N pages and rotates them. b522 had asked half of this and got "no", but
it invalidated nothing, so its null was about the cache and not about the write.

**The boot.** b556's kernel with the address left alone: at arm draw 61 the FS page is rewritten in
place with `kIr3MovEighth` and flushed, `gOP2FsAltOn` is never set, and the flip bind declares **page
A** with the same CACHE + CACHEINVALID pair. One variable against b556, which is the control: b556
proved the pair makes the stage refetch, so a null here cannot be "the invalidation does not work".

**Measured.**

    b557 FLIP at arm draw 61 (after 60): page A 0x91b33000 REWRITTEN IN PLACE with 0.125
         (address UNCHANGED, bytes 3e000000 20444000)
    b555 FLIP BIND at arm draw 61: OBJ_START 0x91b33000, 101 dwords at 2714, fences 4/4, wrap 0
    b556 CTRL0 readback 0x05340414: instrbuffer CACHE (bit1=0) cacheinvalid bit2=1 -- the pair LANDED

    before the flip  60 samples, 0x80808080
    after  the flip  60 samples, 0x20202020   (all 15 arms, 4 each, 0 that failed to draw or write)
    control draws 121/121 at 4/4, wraps 3, ring full 0, panic 0

**So the cache is keyed by the ADDRESS, not by the bytes.** An invalidation refreshes the copy under
the name the stage already uses. b522's null is fully explained by the missing invalidation, and the
two-page rotation §7.66 proposed is unnecessary: a driver writes the program where the stage is
already looking, drops the copy, and draws. That is cheaper than rotating pages and it is one page of
memory per stage.

**The unplanned finding, and it corrects §7.65.** The eight self-re-binding slots still declared arm
3's page — `objstart 0xb2fb0000`, 64 lines before the flip and 64 after, byte-identical — and that page
holds the *selected* program, 0.5 for most arms and 0.25 for arm 9. Every one of those arms, arm 9
included, drew `0x20202020` — page A's 0.125. So the address that governs the fetch is the **bind's**,
and the per-draw re-bind's `OBJ_START` is inert.

That matters for how §7.65 reads. It described the flip as issued "by a bind of its own … and by the
eight self-re-binding slots", i.e. as two independent instruments naming the same page. They did name
the same page, but only one of them was ever capable of mattering — and b555's own numbers said so
without being read that way: page B was declared twice, by both writers, and the stage drew page A's
0.5. Two writers naming the same address are not two instruments.

**What this does not say.** The mode pair is written once, at the flip, and arm 13's own fd3-order bind
still writes BUFFER with no invalidation. Arm 13 drew 0.125 like the rest, which is consistent with
"the copy stays until something invalidates it" and does not show that a later BUFFER write re-fetches
anything. Whether an invalidation is needed per program change or only when the mode is entered is not
separated here; the safe rule for the driver is the one b556 measured — write the pair with the bind
that names the new program.

**For the driver, three rules now stand on measurement:** change a fragment program by writing it into
the page the stage already names and declaring that page from a **standalone bind submission** carrying
CACHE + CACHEINVALID (b556, b557); never emit the bind inside a drawing submission (b520/b521's wedge);
and expect the per-draw `OBJ_START` write to change nothing (b557).

## 7.69 — b558 (pre-registered): the vertex stage is asked the same question

§7.66–7.68 are all about the **fragment** stage. The port has never changed the vertex program of a
running process, and fd3 does it per draw. The reference gives the vertex stage the same field:
`SP_VS_CTRL_REG0` (0x22c4) carries the identical pair — bit 1 `INSTRBUFFERMODE`, bit 2
`CACHEINVALID` — with the same `a3xx_instrbuffermode` enum and the same note. That is the hypothesis,
and it has never been measured on this part.

**One variable: the vertex program.** From arm draw 61 `drawPrepare()` writes `kIr3CopyConst` instead
of `kIr3FetchVertex` at `fShaderVirt + 0` — the shared page's offset 0, which is the program
`VS_OBJ_START = fShaderPhys` names. **No address moves** (b557: the bind's address governs), and
`gOP2FsCacheInv` stays false, so the FS page is untouched and `FS_CTRL0` keeps BUFFER. The fragment
program is therefore not part of this experiment, and the colour must not move.

Every live bind goes through `op2_c3_shader_bind`, whose `vs[3]` is built from
`op2_vs_ctrl0_mode()`; after the flip every bind submission carries CACHE + CACHEINVALID.
(`op2_c3_shader_bind_fd3` writes a hard-coded BUFFER but has **no callers** — it is dead code, and a
reader who finds it should not mistake it for the per-draw path.)

**The prediction is a measured signature, not a colour.** b547 and b548 both ran `kIr3CopyConst` on
this page by accident and both recorded `changed 0/4096` with `first 0xa5a5a5a5` on every arm: the clip
position collapses to one point, nothing rasterises, the box vanishes. So:

| after the flip | reading |
|---|---|
| `changed 0/4096`, `first 0xa5a5a5a5`, every after-sample | **the vertex stage refetched** — the pair does for the VS what it does for the FS; F4b-2b closes, F5's geometry test unblocks |
| identical to before, VS readback shows bit1=0 bit2=1 | **the vertex stage did not refetch despite the pair** — a real asymmetry between the stages; a driver must re-bind or re-issue, not rewrite |
| identical to before, VS readback does *not* show the pair | **not judged** — the mode never reached the SP |
| neither | a third value; name it arm by arm before concluding |

The VS readback is printed beside b556's FS readback precisely so a null cannot be ambiguous — the
mistake b555 made, and the one that cost it a boot.

## 7.70 — b558: the vertex stage refetches, and F4b-2b closes

Booted 2026-12-02 16:43 image, 720 s capture (`/tmp/b558-live.log`, 878847 B). The flip is issued at
the **start of pass 5**, arm draw 61, before that pass's first draw — so pass 5 arm 0 is already a
post-flip sample and the split is 60 before / 60 after.

| | samples | `changed` | `first` |
|---|---|---|---|
| before | 60/60 | 256/4096 | `0x80808080` |
| after | 59 parsed (+1 unreadable) | **0/4096** | **`0xa5a5a5a5`** |

Every post-flip sample changed **no dword** in the sampled window and read the untouched sentinel.
**That does not mean the box vanished, and the panel said so** — see the correction below. What it
means is narrower and still conclusive: the draw stopped writing the top of the target, while every
other field in the submission stayed fixed. Since the only variable was the vertex program (the FS
readback proves the fragment stage never moved), the vertex stage refetched.

### CORRECTION — the box did not vanish, and the instrument cannot see it

The user, watching the panel, reported **"box did not disappear"**. That observation is the falsifier
and it is right; the first version of this section read the null as "nothing rasterised" and was wrong.

The cause is in the instrument, not in the stage. `drawSurface()` writes the sentinel into
`box * box` = **4096 dwords** (16384 bytes, `A306_DRAW_TGT_BYTES`) from the target's base. That is a
64×64 window *only if the target is 64 pixels wide*. The arm sweep's target is the plugin's surface,
**1242×2208 with pitch 5120** — 1280 dwords per row. So the sentinel covers **3.2 rows**, and the
sampling window sees the box's **top 4 rows and nothing else**:

| | |
|---|---|
| sentinel region | 4096 dwords = 3.20 rows of a 5120-byte pitch |
| the box | 64 rows × 64 px |
| rows the instrument can see | 0–3.2 |
| box pixels never re-sentineled | **3904 (61 rows)** |

So `changed 256` before the flip is the box's top four rows, and `changed 0` after it is those same
four rows going unwritten. The box's other 61 rows were **never cleared**, so they still hold the grey
from a pre-flip frame — which is exactly the box the panel is showing. The panel and the surface never
disagreed; I was reading a 4-row slit and calling it the whole screen.

**What survives, and what does not.** The conclusion "the vertex stage refetched" survives: with the
same box, same address, same mode pair and an unmoved FS, the draw's coverage of the target changed,
and the only variable was the VS program. What does not survive is the phrase "the box vanished", and
with it the b547/b548 reading of `changed 0` as "no pixels at all" — those boots were read through the
same 4-row window, and nothing in them established that the rest of the box was empty.

**This must be fixed before F5.** F5 measures where an edge lands (`+64.00` → ≈24.7 px). Measuring an
edge through a 4-row window at the top of the screen would be the same mistake in a new place: the
sentinel has to cover the box's real footprint — 64 rows × the surface pitch — not `box * box` dwords
assumed to be a square.

**What the panel should show now, and it is a prediction:** the sentinel `0xa5a5a5a5` is a *light* grey,
and it spans the full 1280-pixel row width for 3.2 rows. So the top ~3 rows of the screen should carry
a light horizontal band above the surviving 61 rows of box. If that band is there, the correction is
confirmed on the panel as well as in the arithmetic.

**The instrument held.** Flip bind: 101 dwords at 2714, `OBJ_START 0x91b43000` (the shared page), fences
4/4. `b558 VSCTRL0 readback 0x05200414` — CACHE, bit1=0, bit2=1, the pair landed. `b556 CTRL0 readback
0x05340412` — BUFFER, bit1=1, bit2=0: the fragment stage stayed exactly where it was all boot, so the
colour was never a variable here. The eight re-bind slots wrote `0xb337a000` 64 times before and 64
times after, byte-identical, and it changed nothing — b557's "the bind's address governs" holds under a
second, independent experiment.

**One line is not a lost draw.** 120 arm lines exist (8 passes × 15) but 119 parse: pass 5's arm 4
arrived with another console line printed through it (`arm 4 [shOre2 S BpMaSgGe…`). The draw retired;
the sample is unrecoverable. Its neighbours bracket it — pass 5 arm 3 and arm 5 both read
`changed 0/4096 first 0xa5a5a5a5` — so nothing rests on the missing one.

**The rest of the boot.** 121/121 control draws at 4/4, 0 ring full, 0 did not catch up, 3 wraps, 0
panic. The console went silent at t=400 s, earlier than b556 (580 s) and b557 (700 s), with no panic
and no fault line — the last output is a routine watchdog marker after an `lsd` SIGSEGV. That crash is
pre-existing and not b558's (351 occurrences in b556, 425 in b557, 220 here); the early silence is
**not explained and is not attributed** to this change. Watch it in b559.

**F4b-2b closes.** `SP_VS_CTRL_REG0`'s pair does for the vertex stage what `SP_FS_CTRL_REG0`'s does for
the fragment stage, and the driver rule is now measured on both: write the program where the stage is
already looking, declare that page from a standalone bind carrying CACHE + CACHEINVALID, draw. One page
per stage. F5's geometry test — move one vertex component by `+64.00` and watch the drawn edge move —
is unblocked **once the sentinel window covers the box's real footprint** (see the correction above);
until then the instrument cannot see the edge it is meant to measure.

## 7.71 — b559: the same flip through a window that can see the box, and the panel agrees

Booted 2026-12-02 17:15 image. The flip is unchanged from b558; the **instrument** is the variable.
The boot states its own window before it measures anything:

```
b559 WINDOW 64x64 at stride 1280 = 80704 dwords from the base;
     b515 read 4096 LINEARLY = 3.20 rows here
```

| | samples | `changed` | `first` |
|---|---|---|---|
| before | 60/60 | **4096/4096** | `0x80808080` |
| after | 60/60 | **0/4096** | `0xa5a5a5a5` |

**4096, not 256.** That is the whole 64×64 box written, against b558's four-row window — so the strided
sentinel did what it was built to do, and the old number is now the anomaly rather than the baseline.
After the flip the entire footprint reads unwritten, 60/60, with no unparseable line this time.

**The panel agrees, for the first time in this series.** The user reported a **light grey box with a
blue horizontal line**. Both are predicted:

- the **light grey box** is the sentinel `0xa5a5a5a5` over the full 64×64 footprint. The draw no longer
  covers it, so the sentinel is what the panel shows — which is exactly what the old 3.2-row window
  could never have produced, because it never wrote the other 61 rows.
- the **blue horizontal line** is the F4a fill from b497: eight 256-word chunks of `0xff0000ff` into
  surface id 2, 2048 words = 8192 bytes = 1.6 rows of a 5120-byte pitch. It has been there since the
  first GPU-produced pixel in this port and is not part of this experiment.

So surface and panel finally describe the same object. b558's conclusion is confirmed by an instrument
that can see the box it is talking about.

**The rest of the boot.** Flip bind 101 dwords at 2714, `OBJ_START 0x91b3c000`, fences 4/4. VS readback
`0x05200414` — CACHE, bit1=0, bit2=1: the pair landed. FS readback `0x05340412` — BUFFER, bit1=1,
bit2=0: the control never moved, so the colour was never a variable. 121/121 control draws at 4/4,
0 ring full, 0 did not catch up, 3 wraps, 0 panic.

**F4b-2b is closed on a measurement that could have failed.** The strided window is now the instrument
F5 test 1 needs: an edge that moves 24.7 px is visible to it, where the old window would have shown a
four-row sliver of the shift.

## 7.72 — b560 (pre-registered): F5 test 1, the vertex DATA through a fresh address

F4b closed the question *which program* the vertex stage runs. F5 asks the other half of a vertex
pipeline: **does the geometry a draw produces come from the vertex bytes the stream points the VFD
at, and can that address move mid-run?** No boot in this project has ever moved it.

### The design is forced by a measurement, not chosen

The obvious test — rewrite the same page with different vertices — was already run, in b435:

> b435 rewrote the page in place and got twelve draws of the same block, so this boot stops reusing
> an address (the `A306_D4_FRAMES` block in `OP2GPU8916.cpp`).

Twelve submissions 400 ms apart, each after refilling the page at the same address, produced **one**
block: the probe at frame 0's position read 400, the probe at frame 11's read 0. b436 changed only
the address (`base + k*64`) and the loop drew twelve blocks at twelve positions. So the VFD fetch is
keyed by **address**, exactly as b436 measured instruction fetches to be, and a same-address rewrite
is a test that cannot pass.

**b560 therefore moves the address.** Page B is a separate page, allocated once, written once, never
rewritten: the same six vertices, the same quad, with the right edge at **x=32** instead of x=64.
From arm draw 61 the stream's `VFD_FETCH(0)` names page B.

### The scale is read from the code, not assumed

`GRAS_CL_VPORT` is written by this file's own stream builder as `XOFFSET 0.0, XSCALE 1.0,
YOFFSET 0.0, YSCALE 1.0` (`vpOne` in `op2_c3_sysmem_stream_d`), so a vertex coordinate **is** a window
coordinate. b431's bar agrees: twelve slots at x=27..452 measured as columns 27..452.

> **Correction to §7.71's last line.** "An edge that moves 24.7 px" came from a 480/1242 ratio that
> does not apply: the viewport scale for this geometry is 1.0, so a vertex moved by 64 moves the edge
> by 64 px. The prediction below is in pixels with no conversion, and (E)'s extents are the check.

### What changes — one variable

| | before arm 61 | after arm 61 |
|---|---|---|
| `VFD_FETCH(0)` address | page A (`gOP2C3VbPhys`) | **page B** (`gOP2VsAltPhys`) |
| page B's vertices | — | right edge **x=32**, left edge x=0 |
| vertex program | `kIr3FetchVertex` | `kIr3FetchVertex` (unchanged) |
| `SP_VS_CTRL_REG0` | BUFFER | BUFFER (unchanged) |
| fragment program / mode | untouched | untouched |

Nothing rewrites page B, so no invalidation question arises; the page is fetched once, as b436's
frames were. The left edge stays at x=0 **on purpose**: dword 0 of the window is what the plugin's
per-arm `MATCH` tests, so keeping it written keeps the colour a control instead of turning every
post-flip sample into a `MISMATCH` on top of a geometry result.

### The prediction

| | `changed` | box |
|---|---|---|
| before (page A, x=64) | 4096/4096 | r0-63 c0-63 |
| after (page B, x=32) | **2048/4096** | **r0-63 c0-31** |

2048 = 32 columns × 64 rows, exactly. An off-by-one at the fill rule would read 1984, not 4096 —
the two readings are 2048 dwords apart.

| reading | meaning |
|---|---|
| after = 2048, box c0-31 | **the data path is live**; the geometry follows the bytes at the address the stream named |
| after = 4096, box c0-63 | the address did not move the geometry — contradicts b436; (D) says whether the stream carried page B |
| after = 0 | the fetch from page B returned nothing usable (the b547/b548 signature), not a pass |
| after = 1024 | a right edge at x=16 — the wrong page or the wrong constant |

**Panel:** the last frame is the sentinel's light grey over the 64×64 window with a white box on its
**left half only**, and b497's stale blue line visible from column 64 rightwards. The box should look
half as wide as it did in b559.

### A finding that is about the build, not the GPU

`gOP2VsFlip` and `gOP2FsFlipPending` no longer have writers. `clang -O2` proves both always false and
**deletes** what depended on them: the `if (gOP2FsFlipPending)` bind block in `drawInto()` and its
`IOLog` strings, and `kIr3CopyConst` itself (the ternary in `drawPrepare()` folds).

So the b560 image is **missing strings every preflight from b556 to b559 required**, and that absence
is correct. The b560 preflight states the same fact positively — `kIr3FetchVertex` present **without**
`kIr3CopyConst`, and the b558/b556 bind strings required **absent**. **A flag with no writer is not a
mechanism, and dead code is not an instrument.**

## 7.73 — b560: F5 test 1 passes — the geometry follows the vertex data at a fresh address

Booted 2026-12-02 17:34, image `out/b560-b1.img` sha `31e01245`. One variable: from arm draw 61 the
stream's `VFD_FETCH(0)` names **page B** — a second vertex page, written once, holding the same six
vertices with the right edge at x=32 instead of x=64. Program, mode pair and fragment stage untouched.

| | samples | `changed` | box | `first` |
|---|---|---|---|---|
| before (page A, x=64) | 60/60 | **4096/4096** | **r0-63 c0-63** | `0x80808080` |
| after (page B, x=32) | 60/60 | **2048/4096** | **r0-63 c0-31** | `0x80808080` |

**Both instruments agree, and the arithmetic is exact.** 2048 = 32 columns × 64 rows. The extent lost
its **right** columns and kept c0 and every row, so the change is the right edge and nothing else —
a translation would have moved c0, a vertical change would have moved the rows. `first` is
`0x80808080` on every arm on both sides, which is the colour control: the pixel the plugin tests was
written with the same value while the extent halved.

**The colour "mismatch" is a property of arm 9, not of this boot.** 4 samples mismatched after the
move and **4 did before it, on the same arm** (arm 9, `fo2 -> 0.25`, expects `0x40404040`, measures
`0x80808080`). My first verdict counted after-samples only and printed "THE COLOUR MOVED ON 4 OF 60";
the comparison is before-against-after, and on that comparison the colour did not move at all. Fixed
in the runner, and the fixed verdict was re-run on this capture rather than re-flashed.

**The panel agrees, and it corrected my wording.** The user reported **"dark gray and light gray
making up a square and a blue horizontal line"**. That is the box's `0x80808080` on the left half and
the sentinel's `0xa5a5a5a5` on the right half — two greys, one square, exactly the footprint the
extent measures — plus b497's stale blue line. The runner header had said "white box"; the box in
this sweep has always been `0x80808080`, as §7.71's own table says, so the header was wrong and is
corrected.

**The rest of the boot.** 120/120 control draws at 4/4, 0 ring full, 0 did not catch up, 3 wraps,
0 panic. Page A `0x91b8e000`, page B `0x91b3f000` — different addresses, as required.

### What F5 test 1 establishes

The vertex data path is live and its **address** can move mid-run. Combined with F4b, a driver can
now change, without re-initialising the pipe:

- the **program** — write it where the stage looks, declare CACHE + CACHEINVALID, draw (§7.66-71);
- the **geometry** — write the vertices to a page the stage has not fetched yet and point
  `VFD_FETCH` at it (this section).

And one thing a driver **cannot** do: rewrite vertices at an address the stage has already fetched.
b435 measured that null, and b560's positive is the same fact from the other side.

**Next: F5 tests 2-4** — change one texel (the whole TPL1 path), overlap two quads so the result is a
blend rather than the last quad, and two names in one commit. Each is its own boot.

## 7.74 — b561 (pre-registered): F5 test 2a, the fragment stage samples for the first time

Written while `out/b561-run.out` was still capturing, before any line of it was read. The prediction
below is the one frozen in the image's own `IOLog` and in the runner's header.

### Why test 2 could not be asked

F5 test 2 is "change one texel and that pixel changes". It could not be asked, and the reason is a
fact about **this port**, not about the GPU: **the fragment stage has never sampled anything.**

`kIr3SamTex` has been in the file since b472, and so have `op2_c3_tex_fill()`, `op2_c3_tex_state()`,
`A306_TEXSAMP0/1` and `A306_TEXCONST0..3`. Every one of them had **no caller**. `gOP2TexVirt` was
never allocated, the three tables were never written, and no stream ever carried the bind — so
`TPL1_TP_FS_TEX_OFFSET` (0x2342) had never been written by a drawing submission either. Every
fragment this port has produced is a `mov` of an immediate.

A texel cannot be changed in a stage that has never read one.

### What b561 adds

One page and three tables, allocated in `drawPrepare()` and written once:

| block | where (byte offset in the constant page) | dwords |
|---|---|---|
| sampler `A3XX_TEX_SAMP` | 256 | 2 |
| descriptor `A3XX_TEX_CONST` | 264 | 4 |
| mip address table | 280 | 14 |

The mip table is a list of **raw addresses**, one `OUT_RELOC` per level in `fd3_emit.c` with the
remaining entries zero, so entry 0 is the texture page and entries 1-13 are `0`. `op2_c3_tex_state()`
loads all three (`ST_SHADER` 2-dword units for the sampler, `ST_CONSTANTS` 4- and 1-dword units for
the descriptor and the table) and then writes 0x2342 with SAMPLEROFFSET 16, MEMOBJOFFSET 16 and
BASETABLEPTR 14 × 16 = 224 — the table's base and the offset it is loaded at written from **one
expression** so they cannot disagree.

The texture is 16 × 16 RGBA8, 64-byte rows, **white for x < 8 and black from x = 8**, NEAREST on both
filters, CLAMP_TO_EDGE on all three axes, one mip level.

### The one variable

From arm draw 61 the ten dwords at the FS slot are `kIr3SamTex` instead of `kIr3MovHalf`:

```
mov.f32f32 r1.x, c0.x
mov.f32f32 r1.y, c0.y
sam.f32    r0.xyzw, r1.xy, s#0, t#0
end
nop
```

Same length, same offsets, same program count — so `SP_FS_LENGTH_REG`, the OBJ_OFFSET, the HLSQ
footprint and every packet length in the submission are untouched. The swap mechanism is **b557's,
already measured**: the same address with new bytes, plus `CACHE` + `CACHEINVALID` from a bind of its
own, which is why this sets `gOP2FsRewrite` and arms `gOP2FsFlipPending`.

The vertex page from b560 is **gone** — nothing fetches it any more, and a line claiming otherwise
would have been false. The geometry is therefore not a variable, and the footprint **must not move**.

### The UV, corrected before the result was read

The comments said `kFsConst`'s `c0.xy` is `0.28125`, the centre of texel 4. **It is not.**
`kFsConst`'s first dword is `0x3e800000` = **0.25**, and `0.28125` is `A306_TEX_UV_WHITE_X`, a macro
with **no user at all**. And `c0.y` is `0x3f000000` = 0.5, which is row 8, not row 4.

So the sampler reads u = 0.25, v = 0.5. `0.25 × 16 = 4.0` and `0.5 × 16 = 8.0` are texel
**boundaries**, not centres: whether NEAREST rounds them to texel 3 or 4 is a centering convention
this boot does not control. It does not need to. The white half is **8 texels wide**, so 3 and 4 are
both deep inside it and no rounding can reach black. The prediction survives; the *reason* printed
for it had to be corrected, and a premise quoted from a comment turned out not to be a measurement.

### The prediction, paired

| | FS slot | expected `first` | expected footprint |
|---|---|---|---|
| arms 0-60 | `kIr3MovHalf` | **`0x80808080`** | r0-63 c0-63, 4096 changed |
| arms 61-120 | `kIr3SamTex` | **`0xffffffff`** | r0-63 c0-63, 4096 changed |

**The before side is what makes this a result.** `kIr3MovOne` also produces `0xffffffff`, so an
after value of white on its own could be the old program still running. The *pair* — 0.5 before,
white after — cannot be produced by one program.

The falsifiers, in the order they should be read:

- **`0x00000000` after** — it sampled BLACK. A black texel is a texel, so TPL1 is returning data; the
  descriptor chain or the coordinate is wrong. First suspect already written down at `kIr3SamTex`:
  `end` is a consumer of a cat5 producer with **no `(sy)` bit**, the one convention the reference
  states only as "as far as we know". Second: a descriptor WIDTH read as something other than 16,
  which would put u = 0.25 at texel 16 and clamp to black.
- **`0x80808080` after** — the swap failed, not TPL1. Read the FS `CTRL0` readback: `0x05340414`
  means `CACHE + CACHEINVALID` landed and the SP refetched, in which case the bytes it refetched are
  not the sampler.
- **a third value** — name it before concluding; on only some arms it is a partial fetch.
- **the footprint moving** — the geometry is not a variable in this boot, so a footprint change means
  something else moved with the fragment program and the colour cannot be attributed to the sampler.

## 7.75 — b561: a null, and it is not yet attributable

Booted 2026-12-02 18:21, image `out/b561-b1.img` sha `729db211`. One variable: from arm draw 61 the
ten dwords at the FS slot (`fShaderVirt + 984`, the address the bind declares) become `kIr3SamTex`
instead of `kIr3MovHalf`. The texture page and its three tables are a precondition, present from
`drawPrepare()`'s first call.

| | samples | `changed` | box | `first` |
|---|---|---|---|---|
| before | 60/60 | **4096/4096** | **r0-63 c0-63** | `0x80808080` |
| after | 60/60 | **4096/4096** | **r0-63 c0-63** | `0x80808080` |

**The precondition is up.** Every part of it reported, and each one is a separate instrument:

- `b561 TEX page 0x91b3e000, 16x16 RGBA8 pitch 64, left half white (x<8) right half black;
  mip[0] 0x91b3e000; sampler/descriptor at const+256/+264, mip at +280` — and **`mip[0]` is the page**,
  so the chain sampler → descriptor INDX 0 → mip[0] is consistent with the bytes that were filled.
- the flip bind: `101 dwords at 2714, OBJ_START 0x91b3f000, fences 4/4, wrap 0`, **retired 4/4**.
- the FS mode pair: readback **`0x05340414`** — `CACHE`, bit1=0 bit2=1, **the pair landed**.
- the VS control: readback **`0x05200412`** — `BUFFER`, bit1=1 bit2=0, **the pair did not land**, as
  intended; the vertex stage is not a variable.
- 121/121 control draws at 4/4, 0 ring full, 0 did not catch up, 3 wraps, 0 panic.

**And the colour did not move.** Both sides `0x80808080`, the footprint identical on both sides, so
the geometry is excluded and the null is about the fragment stage.

### Why this is not attributable yet

Two readings survive, and this boot cannot separate them:

1. **the slot write / refetch did not happen**, so the sampler was never asked — a null about b557's
   mechanism in *this* boot, not about TPL1;
2. **the slot write happened and `kIr3SamTex` executed**, and the sample did not reach `r0` — the ROP
   then kept the previous fragment colour, which is `0x80808080` because that is what the previous
   program wrote.

The distinguishing fact is that **b557 moved this same slot `0x80808080 → 0x20202020` at the same
address with the same pair**, so the mechanism *has* worked in this port. What b561 did not carry is a
**known-good program in the same boot as the sampler**. A boot with one program and no control cannot
say which of the two failed — the same defect as an arm with zero constants, moved into time.

### Three defects the log exposed, all in the reading rather than the boot

- **The verdict printed "NO TEXTURE LINE" while the texture line was in the log.** The regex expected
  `const+256+264`; the code prints `const+256/+264`. A verdict greps *rendered* text — this is the
  same rule as §7.72's, and it caught a correct image reporting a missing precondition. Fixed, and
  the corrected analysis was re-run on this capture rather than re-flashed.
- **Section (D) still described b560**: "the FS mode must not have moved". b561 moves it on purpose.
  Corrected to require `CACHE + CACHEINVALID` on the FS and `BUFFER` on the VS.
- **The UV premise was wrong.** The comments — and the image's own `IOLog` — said `c0.xy` is `0.28125`
  = the centre of texel 4. `kFsConst`'s first dword is `0x3e800000` = **0.25**, and `0.28125` is
  `A306_TEX_UV_WHITE_X`, a macro with **no user**. `c0.y` is 0.5, which is row 8, not row 4. So
  `0.25 × 16 = 4.0` and `0.5 × 16 = 8.0` are texel **boundaries**. The prediction survives because the
  white half is 8 texels wide and no rounding can reach black — but **a premise quoted from a comment
  is not a measurement**, and this one had been copied forward through three sections.

### The next boot

Put a known-good program in the same slot in the same boot: `kIr3MovEighth` (0.125, measured
`0x20202020` in b557) from arm draw 61, and `kIr3SamTex` from a later threshold. Three populations in
one submission stream:

| arms | slot holds | if the mechanism works | if it does not |
|---|---|---|---|
| 0-60 | `kIr3MovHalf` | `0x80808080` | `0x80808080` |
| 61-90 | `kIr3MovEighth` | **`0x20202020`** | `0x80808080` |
| 91-120 | `kIr3SamTex` | `0xffffffff`, or `0x20202020` if the sampler itself returns nothing | `0x80808080` |

The middle row is the whole point: it re-measures b557's mechanism **inside this image**, so the third
row can be read. `0x20202020 → 0xffffffff` is a working sampler; `0x20202020 → 0x20202020` is a
working swap with a sampler that does not write `r0`; anything ending `0x80808080` means the mechanism
broke and the sampler was never asked.

## 7.76 — b562 (pre-registered): the known-good control and the sampler in one stream

Written while `out/b562-run.out` was still capturing, before any line of it was read. Image
`out/b562-b1.img` sha `4f3b6c25`, cmdline 247 bytes, preflight RC=0 on b562 and **RC=1 on b561 with
five specific rejections** (three b562 strings missing, two b561 strings still present).

Two transitions, one submission stream, and **one variable each**:

| arm draw | FS slot | what it is |
|---|---|---|
| 0-60 | `kIr3MovHalf` | the baseline, 0.5 |
| 61 | ← `kIr3MovEighth` (0.125) | **the control** — b557 measured `0x20202020` from this slot at this address |
| 91 | ← `kIr3SamTex` | **the sampler** |

Both transitions use b557's mechanism unchanged: the bytes under the address the stage already
declares, plus `CACHE + CACHEINVALID` from a bind of its own. The texture page and its three tables
are a precondition present since `drawPrepare()`'s first call — unchanged from b561, where they all
reported.

### The prediction, and the four outcomes that separate the readings

| rung | expected | if the mechanism works |
|---|---|---|
| 0-60 | `0x80808080` | — |
| 61-90 | **`0x20202020`** | the write and the refetch are live **in this boot** |
| 91-120 | **`0xffffffff`** | a texel fetched through TPL1 |

- **`0x80808080` at the control** → the mechanism failed in this boot. The sampler was never asked,
  and b561's null was never a test of TPL1. The `sam` encoding is not implicated at all.
- **`0x20202020` at the control, `0x20202020` at the sampler** → the swap works and the SP executed
  `kIr3SamTex`, but the sample did not reach `r0`. The first suspect is already written at
  `kIr3SamTex`: `end` consumes a cat5 producer with **no `(sy)` bit**.
- **`0x20202020` → `0xffffffff`** → the sampler works, F5 test 2a passes, and "change one texel"
  becomes askable.
- **`0x20202020` → `0x00000000`** → it sampled black: the descriptor chain or the coordinate, not the
  swap.

### The control that must not move

No vertex and no fetch address changes, so **every rung must read `changed 4096` and
`box r0-63 c0-63`**. The verdict refuses the colour if any rung's `changed` is not 4096, because a
rung that stopped drawing is not a rung that sampled.

### The runner was proved before the flash

Nine branches, each on a synthetic log built to reach it: pass, control-null, sample-not-in-r0,
black, third value, mixed, footprint-short, sampler-never-fired, and refusal-after-control. The old
b561 capture is **refused** (`THE CONTROL NEVER FIRED`), which is the negative control that says the
new verdict cannot pass on an old log.

## 7.77 — b562: the control did not move, and the reason is that b561/b562 wrote a DEAD slot

Booted 2026-12-02 18:42, image `out/b562-b1.img` sha `4f3b6c25`. Two transitions, one stream:
`kIr3MovEighth` from arm draw 61, `kIr3SamTex` from arm draw 91.

| rung | samples | `changed` | `first` |
|---|---|---|---|
| 0-60 `kIr3MovHalf` | 60 | 4096 | `0x80808080` |
| 61-90 `kIr3MovEighth` | 30 | 4096 | **`0x80808080`** |
| 91-120 `kIr3SamTex` | 30 | 4096 | **`0x80808080`** |

Every instrument reported: flip bind `101 dwords at 2714, OBJ_START 0x91b78000`, retired 4/4; FS
readback `0x05340414` (the pair landed); VS `0x05200412` (BUFFER, the control); footprint 4096 at all
three rungs; 121/121 control draws at 4/4, 3 wraps, 0 panic. And **the control, whose colour b557 had
already measured, did not move.**

That is the answer to the question b562 was built to ask, and it is not about TPL1 at all.

### The cause, and it is mine

**The fragment stage has had its own page since b396.** `fShaderFsPhys` holds the program at offset
**0** and the bind declares it with `SHADEROBJOFFSET 0`. The shared page's `+984` slot — which b549's
comment calls "the address the bind declares" — has been **dead for the fragment stage since b396**,
and that comment is stale.

b561 and b562 wrote `fShaderVirt + 984`. The bind names `fShaderFsPhys`. Two different pages, so no
write could ever have moved that colour.

The log states it without my having to infer it:

- `b550 FS OBJ_START = FS PAGE 0x91b78000 (off 0), FS page 0x91b78000`
- `b562 CONTROL ... ` flip bind `OBJ_START 0x91b78000`

One page, named twice, and the bytes went somewhere else.

**And nothing else writes the FS page during the sweep.** `stateProbe()` writes it from
`kOp2FsProgs` — and `stateProbe` never draws in this sweep (§7.65's finding, which is why b555's
instrument was silent). The deferred init bind writes it once, at the first named draw. So from arm
draw 1 to arm draw 120 the FS page holds whatever that one write left: `kIr3MovHalf`, 0.5. That is
the `0x80808080` on **every arm of every boot since b514**, and it is why the per-arm selection has
never changed the colour — the arms' own `sel` was written into the same dead slot.

### What this re-reads, and what it does not

- **b556 and b557 stand.** Both rewrote *page A* — `fShaderFsPhys`, the FS's own page — and their
  colour moved. They were writing the right page; that is why they worked.
- **b552/b554 stand.** Their "the name selects the program" result came through the deferred bind,
  which writes the FS page, and §7.62's "the SP takes the program once, from the page at the first
  draw" is the same fact.
- **b561 and b562 do not stand as tests of TPL1.** Neither asked the sampler anything. They are two
  nulls about a write that never reached the stage.

### The next boot

`op2_c3_fs_arm_tick()` now writes the page the bind declares — `gOP2ShaderFsVirt` — and prints that
page's physical address so the log can be compared with the bind's `OBJ_START` instead of assuming
they agree. Same two rungs: control (`kIr3MovEighth`) at 61, sampler (`kIr3SamTex`) at 91.

Prediction, unchanged in shape and now aimed at a live page:

| rung | expected |
|---|---|
| 0-60 | `0x80808080` |
| 61-90 | **`0x20202020`** |
| 91-120 | **`0xffffffff`** |

If the control still does not move, the page is not the whole story and the next instrument is a
readback of `fShaderFsVirt`'s first two dwords from the kernel, not another colour.

## 7.78 — b563: the mechanism works on the page the bind declares, and the third rung is isolated

Booted 2026-12-02 19:00, image `out/b563-b1.img` sha `30beb878`. Same two rungs as b562; the only
change is that both transitions write `gOP2ShaderFsVirt` — **the page the bind declares** — and flush
the dcache.

| rung | samples | `changed` | `first` |
|---|---|---|---|
| 0-60 `kIr3MovHalf` | 60 | 4096 | `0x80808080` |
| 61-90 `kIr3MovEighth` | 30 | 4096 | **`0x20202020`** |
| 91-120 `kIr3SamTex` | 30 | 4096 | `0x20202020` |

**The control moved.** `0x80808080 → 0x20202020` at arm draw 61, on the same page the bind names —
and this time the log proves the two are the same page rather than assuming it:

```
arm draw 61: page 0x91b4c000 <- kIr3MovEighth 0.125 -- THE CONTROL
THE PAGE IT WROTE vs THE PAGE THE BIND DECLARES:
  wrote 0x91b4c000   bind OBJ_START 0x91b4c000   SAME PAGE
```

That closes §7.77: the null in b561/b562 was the dead shared-page slot, and nothing else. The
fragment stage reads what the driver writes when the driver writes the page the bind declares.

### The third rung, and why it is still two readings

The sampler rung sat exactly at the control's `0x20202020`. Two explanations survive:

1. **the second write was never invalidated.** `gOP2FsFlipPending` is set `false` where the bind is
   emitted (`OP2GPU8916.cpp:19285`), so the pair was declared **once**, at draw 61. At draw 91 the
   page changed and no bind declared `CACHE + CACHEINVALID` afterwards, so the SP kept the program it
   had cached — `kIr3MovEighth` — and `kIr3SamTex` was never fetched.
2. **the sampler ran and its result never reached `r0`** — the `(sy)` finding written at
   `kIr3SamTex`.

Reading 1 is a property of **my** code and is cheaper; reading 2 is a property of the encoding. b563
cannot separate them, and the `(sy)` bit is only the answer to reading 2. So the next boot re-arms the
bind at the second transition — one line — and the log's second `FLIP BIND` line is the instrument
that says whether the invalidation was declared.

### What b563 establishes

The write path is now measured end to end on the live page: **write the bytes where the bind points,
flush, declare `CACHE + CACHEINVALID`, draw** — and the colour follows. That is b557's rule,
re-established on the page it was always about, with the address comparison that b557 lacked.

## 7.79 — b564: F5 test 2a PASSES — the fragment stage samples, and the sampler is coordinate-sensitive

Booted 2026-12-02 19:13, image `out/b564-b1.img` sha `2c4391b9`. One change from b563: the bind is
**re-armed** at the second transition, so `CACHE + CACHEINVALID` is declared again after the page
changes.

| rung | samples | `changed` | `first` |
|---|---|---|---|
| 0-60 `kIr3MovHalf` | 60 | 4096 | `0x80808080` |
| 61-90 `kIr3MovEighth` | 30 | 4096 | **`0x20202020`** |
| 91-120 `kIr3SamTex` | 29 | 4096 | **`0xffffffff`** (27) + **`0x00000000`** (2) |

**Two binds, same page, both retired:** `bind 1 at arm draw 61, OBJ_START 0x91b3f000` and
`bind 2 at arm draw 91, OBJ_START 0x91b3f000`. That is the instrument that separates §7.78's two
readings, and it says the second write *was* invalidated — so the third rung is a real measurement,
not a cached program. The `(sy)` question is answered by not arising.

### The black samples are the strongest part of the result

The two `0x00000000` samples are **arm 6**, and arm 6 is the arm labelled `CONST@128 predict BLACK`
in the table this project has carried since b515. It reads its constants from `kFsConstZero` at
offset 128, whose `c0.x` is **0.78125 = texel 12** — the black half of the same 16×16 texture. Every
other arm reads `c0.x = 0.25` (texel 3/4, the white half) and drew `0xffffffff`.

So the same program, on the same page, in the same sweep, returned **white for the arms whose constant
points at the white half and black for the one whose constant points at the black half**. That is not
a colour test any more — it is the sampler reading the coordinate the constant file supplies and
returning the texel at that coordinate. A `mov` cannot do that, and neither can a sampler ignoring its
input.

### The verdict had to be per-arm, and that is a correction to my own reading

My first pass called this "a third value" because it compared the **set** of colours. The prediction
was never a set: it is per arm, and arm 6's black is its predicted value. The verdict now checks each
arm against its own prediction (`BLACK_ARMS = {6}`), which is the rule this project already had —
classify by arm — applied to a colour instead of a count. The set-based branch is kept as a fallback
and now names the arms that disagree.

### What F5 test 2a establishes

The TPL1 path this port has carried since b472 without a caller is live:

- the texture page, the sampler, the descriptor and the mip table are wired consistently
  (`mip[0]` = the page, `sampler/descriptor at const+256/+264, mip at +280`);
- a `sam` instruction executes in a fragment program and writes `r0`;
- the UV comes from the fragment constant file, so the sampled texel follows the constants;
- the mechanism for changing the fragment program mid-run is **write the page the bind declares,
  flush, re-arm the bind, draw** — one invalidation per change.

### The rest of the boot

121/121 control draws at 4/4, 0 ring full, 0 did not catch up, 3 wraps, 0 panic. One arm draw is
missing from the sweep (119 of 120; arm 12 has 7 samples instead of 8) and the verdict does not depend
on it — noted rather than explained.

**Next: F5 test 2b** — change ONE TEXEL and require that pixel to change. That is now askable, and it
needs the same discipline: a new texel value at a fresh address (b435's rule), the control in the same
boot, and the per-arm expectation written down before the flash.

## 7.80 — b565: F5 test 2b, pre-registered before the flash

### The question, and why it is four texels

b564 closed "does the fragment stage sample". b565 asks the next question and only that one: **does the
colour follow the TEXTURE DATA, at an address the part has not read before?**

The coordinate is `kFsConst` `c0.xy` = `0x3e800000` / `0x3f000000` = **0.25 / 0.5**. On a 16-wide image
those are texel *boundaries* — `0.25 × 16 = 4.0` and `0.5 × 16 = 8.0` — so the texel actually read is
one of four: **(3,7), (4,7), (3,8), (4,8)**. The centering convention (round-down vs round-nearest) is a
property of the sampler this port does not set.

Changing one texel would therefore be a test with three ways to look like a null. So page B changes all
four, and each gets a different colour, which turns the ambiguity into an instrument — the colour that
comes back **names** the texel:

| texel | value | colour |
|---|---|---|
| (3,7) | `0xff0000ff` | RED |
| (4,7) | `0xff00ff00` | GREEN |
| (3,8) | `0xffff0000` | BLUE |
| (4,8) | `0xffff00ff` | MAGENTA |

Page B is a **separate allocation**, not an offset in page A, because b435 measured that a rewrite at an
address the part has already read is a null — the fetch is keyed by ADDRESS.

### The two transitions, one variable each

| arm draw | what changes | how it is carried |
|---|---|---|
| 61 | FS page ← `kIr3SamTex`, `mip[0]` = page A | program change: write, flush, **re-arm the bind** |
| 91 | `mip[0]` → page B | **no** program change: the descriptor and mip table, reloaded by `op2_c3_tex_state()` every draw |

The second transition is deliberately *not* re-armed: an invalidation is owed for a program change, and
there is none. If the colour fails to move at 91, that is a fact about the descriptor or the table, not
about the SP's cache — and the two addresses in section (D) are the first thing to read.

### The per-arm prediction, written before the flash

| arms | expected |
|---|---|
| 0–60 | `0x80808080` — `kIr3MovHalf`, nothing sampled |
| 61–90 | `0xffffffff` — page A, the white half |
| 91–120 | **one** of the four colours — page B |
| **arm 6, both rungs** | **`0x00000000`** — `kFsConstZero`, `c0.x` 0.78125 = texel 12, the black half, which neither page touches |

Arm 6 black at both rungs is the control that says the program is a sampler and not `kIr3MovOne`: a
constant program gives the same colour on every arm, and b564 already measured that split.

### What each outcome means

- **one of the four, arm 6 black** → the texel change reached the sampler. F5 test 2b passes, and the
  colour names the centering convention.
- **`0xffffffff` unchanged** → the mip change did not reach the stage; read the two addresses in (D).
- **`0x00000000` on arms other than 6** → the table points at a page that is black where page A was white.
- **arm 6 not black** → the sampler stopped reading its coordinate, and the boot is not about texel data.
- **a fifth value** → name it before it is interpreted.

The footprint must not move: no vertex and no fetch address changes, so `changed` stays 4096 and the box
stays r0–63 / c0–63.

### A defect the fixtures found in the verdict itself

Two bugs in my own verdict were caught by synthetic logs before the flash, and both are the same shape —
a set compared where a membership was meant:

- the per-arm table read `seg[i][a]` on a `defaultdict`, which **materialises an empty arm** for every
  arm present in another rung; those empty arms were then reported as "not the prediction". Fixed to
  `.get(a)` plus an explicit skip of empty row lists.
- the page-B check demanded every arm show **all four** colours. Each arm draws **one**. Fixed to
  `len(_got) == 1 and _got <= set(TEXELS)`.

Eleven branches now fire on synthetic logs, and b564's own capture is refused with the right reason
("this log is from a build without it"). The real b564 log also re-parses: 119 samples, arm 6
`0x00000000`, every other arm `0xffffffff` — the parser reproduces b564's finding from the raw capture.

### The stale premise, corrected before the flash

The b561 texture line printed `c0.xy = 0.28125 = texel (4,4) = WHITE`. `kFsConst[0..1]` are
`0x3e800000`/`0x3f000000`, i.e. 0.25/0.5, since b542 — so the line asserted a premise the boot does not
have, in the one capture I was about to read to decide a texel question. Corrected in the print and in
the two comments that carried it, and rebuilt. The verdict never read that string; the *reader* would
have.

## 7.81 — b565: F5 test 2b PASSES — the colour follows the TEXELS, and the colour names the texel

Image `out/b565-b1.img`, md5 `f8b0f04bf4319586f4862829c64f88fd`, capture `/tmp/b565-live.log`
(1,238,271 B), runner output `out/b565-run.out`.

### The result, per arm

| arms | no sampler | sampler, page A | sampler, page B |
|---|---|---|---|
| every arm except 6 | `0x80808080` ×4 | `0xffffffff` ×2 | **`0xffff00ff`** ×2 |
| **6** (`CONST@128 predict BLACK`) | `0x80808080` ×4 | **`0x00000000`** ×2 | **`0x00000000`** ×2 |

`changed` 4096 in all three rungs; 60 / 30 / 30 samples; box `r0-63 c0-63` on both sides.

**The box drew `0xffff00ff` — MAGENTA — which is texel (4,8).** On the panel that is a pink square,
which is what the screen showed.

### What the colour names

`c0.xy` = 0.25 / 0.5, and 0.25 × 16 = 4.0, 0.5 × 16 = 8.0 are exact texel boundaries. The sampler read
**(4,8)**, not (3,7): at an exact boundary this sampler takes the **higher** index in both axes. That is
`floor(u·W + 0.5)` / round-nearest-with-ties-up, and it is now a measured property rather than an
assumption — so the next boot can change exactly one texel, at (4,8).

### Why this is not a coincidence of the descriptor

The only thing that changed at arm draw 91 is `mip[0]`, from page A `0x91b73000` to page B `0x91b74000`:

- **two distinct addresses**, which is what b435 requires — a rewrite at an address the part has already
  read is a null, so page B is a separate allocation;
- the program did **not** change at 91, and the bind was **not** re-armed — one `FLIP BIND` line in the
  whole boot, at draw 61, `page written 0x91b78000  bind OBJ_START 0x91b78000  SAME PAGE`;
- the geometry did not move (`changed` 4096 ×89 before, ×30 after, same box), so a colour that moved
  while the extent did not can only be the fragment stage's doing;
- **arm 6 stayed black at both rungs** — it reads `kFsConstZero`, texel 12, which neither page touched. A
  sampler that had stopped reading its coordinate would have gone white with the others.

### The `expect` field in the log is stale, by design

The arm lines carry `expect 0x80808080 … MISMATCH` on the sampler rungs. That field is the plugin's own
before/after expectation from the `0x80808080` era and is **not** a verdict: 28 of the 30 page-B draws
read MISMATCH and every one of them is correct. Classify by `first`, never by `expect`.

### The rest of the boot

121/121 control draws at 4/4, 0 ring full, 0 did not catch up, 3 wraps, 0 panic, 8/8 sweeps in order on
target 2 (1242×2208). **The console did not go silent**: 14,768 lines, live output to the last line — so
the b556–b559 silence trend is not reproduced by this boot.

### F5 is now closed on its first two tests

1. **geometry follows the vertex DATA at a new address** — b560.
2. **the fragment stage samples** — b564.
3. **the colour follows the TEXEL DATA at a new address** — b565, and the colour names the texel.

**Next: F5 test 3** — overlap two quads and require a blend rather than the last quad, with the texel at
(4,8) now known.

## 7.82 — b566: F5 test 3a, pre-registered — does the RB read the destination?

### Why this is 3a and not test 3

F5's composite test is "overlap two quads and the overlap is a blend, not the last quad". Its
prerequisite has never been established in this port: **that the RB reads the destination at all.**
`RB_MRT[0].BLEND_CONTROL` (0x20c7) has been `0` — "no blend" — since docs/08 wrote the register map, so
every draw this driver has submitted has been a plain write. Asking "do two quads mix" before "does the
RB read what is already there" would confound the overlap with the blend path, so the split is the same
one test 2 took: 3a is the mechanism, 3b is the overlap.

### The test needs one draw, one variable

`drawSurface()` writes `0xa5a5a5a5` over the whole box **immediately before every arm draw** (b524), so
the destination is **constructed, not inherited** — that is what makes this one variable and one draw:
no second quad, no second page, no geometry change, no bind.

| arms | program | blend | prediction |
|---|---|---|---|
| 0–60 | `kIr3MovHalf` (0.5 in every channel) | off | `0x80808080` |
| 61–90 | `kIr3MovHalf` | **on** | **0x92..0x93 in every channel** |
| 91–120 | `kIr3MovOne` (alpha 1.0) | on | `0xffffffff` |

The middle rung is the test: `0.5 × 0x80 + 0.5 × 0xa5 = 0x92.5`, a value **strictly between** the
fragment's colour and the destination's. No single-writer path can produce it. The third rung is the
control: the same blend with a source whose alpha is 1.0 must give back the source exactly, so the mix
is driven by the fragment's **alpha** and not by a constant the RB invents.

### The registers, and why they are not a reconstruction

From `ref/mesa-22.3.6/a3xx.xml`, `RB_MRT` is an array at **0x20c4, stride 4**:

| word | fields |
|---|---|
| `RB_MRT[0].CONTROL` 0x20c4 | `READ_DEST_ENABLE`(3) `BLEND`(4) `BLEND2`(5) `ROP_CODE`(8..11) `COMPONENT_ENABLE`(24..27) |
| `RB_MRT[0].BLEND_CONTROL` 0x20c7 | `RGB_SRC_FACTOR`(0..4) `RGB_OPCODE`(5..7) `RGB_DEST_FACTOR`(8..12) `ALPHA_SRC`(16..20) `ALPHA_OPCODE`(21..23) `ALPHA_DEST`(24..28) `CLAMP_ENABLE`(29) |

`SRC_ALPHA` = 6, `ONE_MINUS_SRC_ALPHA` = 7, `ADD` = 0 (adreno_common.xml), so
`MRT0.BLEND_CONTROL` = `0x27060706` and `MRT0.CONTROL` = `0x0f000c38` (the old word plus `0x38`). The
a3xx.xml comment on `BLEND`/`BLEND2` — "both these bits seem to get set when enabling GL_BLEND" — is why
both are set rather than the one the name suggests.

### What each outcome means

- **0x92..0x93, then 0xffffffff** → the RB blended: the destination is readable, both factors are
  applied, and the result follows the source's alpha. F5 test 3a passes.
- **0x80808080 unchanged** → the two fields did nothing: either 0x20c4/0x20c7 are not the registers the
  RB reads, or the bits are not where the map puts them.
- **0xa5a5a5a5** → the destination was read and the source was not added: a source factor of **zero**,
  so the enable works and the factor encoding is wrong.
- **between, but not 0x92..0x93** → it blended with different arithmetic. Name the value first.
- **the alpha rung is not 0xffffffff** → the mix is not alpha-driven, so the middle rung is not
  attributable and the boot is not a pass.

The footprint must not move: `changed` 4096 in all three rungs, box `r0-63 c0-63` both sides.

### Two defects the fixtures found before the flash

- **The pass headline printed before the alpha control was checked**, so a fixture whose control had
  failed still read "F5 TEST 3a PASSES". The headline now depends on both the value and the control.
- **(D) compared the control word with itself** (`want_mix` printed twice), which is exactly the "a
  comparison that cannot fail" shape. It now compares the word the kernel logged against the predicted
  one and says so in the verdict.

Also: the b566 image legitimately does **not** contain `kIr3SamTex` — nothing references it this boot, so
`-O2` does not emit it. The inherited preflight required it, which would have rejected a correct image
(the b560/b565 lesson, in the other direction). The check now requires `kIr3MovHalf` **and**
`kIr3MovOne`, and requires `kIr3SamTex` to be **absent**.

## 7.83 — b566: F5 test 3a PASSES — the RB reads the destination and blends

Image `out/b566-b1.img`, md5 `3c7231ea6ce81d24178c8f581a1781fd`. Capture `/tmp/b566-live.log`
(531,711 B — the run was stopped after the sweep, so it is the first ~2 minutes of the boot; all 120
arm draws, both transitions and 121 control draws are in it, which is everything the verdict reads).

### The result

| arms | blend off | blend **on** | alpha 1.0 |
|---|---|---|---|
| all 15 variants | `0x80808080` ×4 | **`0x92929292`** ×2 | `0xffffffff` ×2 |

`changed` 4096 in all three rungs; 60 / 30 / 30 samples; box `r0-63 c0-63` on both sides of the
transition (61 draws before, 60 after, every one `changed 4096`).

**`0x92929292` is the predicted mix, exactly.** `0.5 × 0x80 + 0.5 × 0xa5 = 146.5 → 0x92` in every
channel, which is a value strictly between the fragment's colour and the destination's — nothing a
single-writer path can produce. And the alpha rung returned `0xffffffff` exactly, so the mix is driven
by the fragment's **alpha**, not by a constant the RB invents.

### What it establishes

- `RB_MRT[0].CONTROL` 0x20c4 and `RB_MRT[0].BLEND_CONTROL` 0x20c7 **are** the registers the RB reads,
  and the a3xx.xml field layout is right: `MRT0.CONTROL` went `0x0f000c00 → 0x0f000c38`
  (`READ_DEST_ENABLE|BLEND|BLEND2`), `BLEND_CONTROL` `0 → 0x27060706`
  (`SRC_ALPHA / ADD / ONE_MINUS_SRC_ALPHA`, alpha pair included, `CLAMP_ENABLE`).
- The RB **reads the destination** — the prerequisite for any composite.
- Both factors are applied as GL's `src*a + dst*(1-a)` with no extra scaling (the value is the exact
  prediction, not merely inside the interval).
- The blend needs **no bind and no invalidation**: it is two dwords in the 0x20c0 packet, which the
  stream rewrites on every draw. One `FLIP BIND` in the whole boot, at the alpha transition.
- The footprint did not move, so a colour that moved while the extent did not can only be the fragment
  stage's doing.

### Two defects found and fixed after the flash, on the same capture

- **My prediction of the blend-control word was wrong by one field**: I wrote `0x27000706` and the
  kernel wrote `0x27060706` — I had dropped `ALPHA_SRC` (6 << 16). The kernel was right; (D) caught the
  disagreement because it *prints the comparison*. Corrected in the runner and here.
- **Section (E) still split on b565's TEXEL B line**, so it reported "no before and no after" — true of
  the marker, false of the boot. It now splits on the blend transition and reads 61 / 60 draws.

Neither changes the result: both were re-sliced on the same capture, with no re-flash.

### Boot health

121/121 control draws at 4/4, 0 ring full, 0 did not catch up, 3 wraps, 0 panic.

**Next: F5 test 3b** — the overlap itself. Two quads, one offset so they overlap, and the overlap must
be the mix rather than the last quad. Every mechanism it needs is now measured: the geometry path
(b560), the texture selection by `mip[0]` (b565), and the blend (b566).

## 7.84 — b567 (pre-registered): F5 test 3b, the overlap

§7.83 closed the *prerequisite*: the RB reads the destination and applies both factors. It left the
composite itself untested, and the composite is what F5 actually asks for — two quads whose overlap
is a blend and not the last quad. b567 asks it in one frame with three regions that must disagree.

### The three rungs

| arm draws | what is drawn | left half | right half |
|---|---|---|---|
| 1–60 | one draw, page B (magenta, α=1.0) | `0xffff00ff` | `0xffff00ff` |
| 61–90 | **two** draws, blend **off** | `0x8000ff00` | `0xffff00ff` |
| 91–120 | **two** draws, blend **on** | `0x??7f807f` | `0xffff00ff` |

Draw 1 is page B over the whole box. Draw 2 is page A, whose `(4,8)` texel is green at alpha `0x80`,
clipped to `x < 32` by `GRAS_SC_SCREEN_SCISSOR` — which the stream already writes from
`gOP2C3ScissorW` on every draw, so the clip is **one global** and no vertex moves. The colour
difference between the two draws is **one dword** in the mip table (`mip[0]`), which
`drawPrepare()` writes from `gOP2TexB` — b565's mechanism, unchanged.

Neither mechanism needs a bind: `gOP2Overlap` and `gOP2BlendOn` are flags read where the stream is
built, not pages that have to be declared.

### The prediction, per channel

The second draw's fragment is `(R,G,B,A) = (0, 1, 0, 0.5)`; the destination is draw 1's magenta
`(1, 0, 1, 1)`:

```
R = 0*(128/255) + 255*(127/255) = 127   0x7f
G = 255*(128/255) + 0*(127/255) = 128   0x80
B = 0*(128/255) + 255*(127/255) = 127   0x7f
```

Both RGB products are exact, so the RGB of the mix **cannot depend on the RB's rounding**; the alpha
product is not (`128²/255²` does not land on an 8-bit boundary), so the verdict masks byte 3.

Averaging the packed dwords instead — `0.5*0x8000ff00 + 0.5*0xffff00ff = 0xbf7f807f` — happens to
agree here, and that is a coincidence of this pair: it is *not* the arithmetic, and it would have
been `0xc0ff80ff` for a different pair. A dword is four channels, not a number.

### The independent instrument

`drawSurface()` pre-fills the box with `0xa5a5a5a5` before every arm draw, and `changed` counts dwords
that differ from that pre-draw image. From arm 61 each arm issues **two** `drawInto()` calls, so:

- draw 1 changes **4096** of 4096 (the whole box),
- draw 2 changes **2048** of 4096 — exactly half, because it is clipped to 32 of 64 columns.

That number is a second, unrelated witness to the clip: a capture whose colours look right but whose
`changed` is 4096 on both draws means draw 2 covered the whole box and the right half is a coincidence
of the two draws having the same colour.

### The failure branches, and what each one would mean

| observation | meaning |
|---|---|
| rung 2 left = `0xffff00ff` | draw 2 never landed: the scissor clipped everything, or `mip[0]` did not return to page A and draw 2 rewrote draw 1's colour |
| rung 2 right = `0x8000ff00` | **the scissor did not clip** — the screen scissor is not the register that clips in bypass mode, or the split is not in the target's coordinate space |
| rung 3 left = `0x8000ff00` | **the second quad replaced the first** — the exact thing the test exists to exclude; the destination is a draw's output here, so the difference from b566 is the source alpha |
| rung 3 left = `0xffff00ff` | draw 2 vanished on the blend rung only, so the two blend dwords are implicated rather than the draw |
| rung 3 left = anything else | the overlap is a value; name it before building on it |

The right half is the load-bearing probe. It is the only region where "draw 2 covered everything"
is visible, and it must read `0xffff00ff` in **both** rungs.

### Two defects in the instrument, found before the flash

- **The `first` field was parsed one group early** — `outside` and `first` are adjacent captures in
  the draw line, and the verdict read `outside` (always 0) as the colour. Every "rung 1 first-dword"
  would have been `0x00000000` and the arm-6 control would have looked like 60 black arms. A fixture
  with 59 magenta and one black draw is what caught it.
- **The first `REGIONS` line is printed *after* arm 61's own two draws**, so "the draws before it"
  is 62 in a 60-arm rung, not 60. The verdict now peels the pair off by its shape (4096 then 2048)
  and reports the rung as 60.

Both were found by running the verdict against synthetic captures before the device was touched, and
against b566's capture — which it refuses, as it must.

### What a pass would establish

Not "the blend works" — §7.83 established that. It would establish that a **GPU-written destination**
can be the destination, that a clipped second draw lands where the scissor says, and that the two
compose. That is the whole of F5's composite, measured in one frame with the single-draw region
still visible beside the overlap.

### The first attempt produced a 126-byte capture, and it cannot be attributed

The flash was clean (`sending 'boot' (10544 KB)... OKAY`, `writing 'boot'... OKAY`) and the capture
opened 30 s later, but it holds **126 bytes**:

```
[USB] core-only console initialized
[USB] bus reset
[USB] bus reset
```

and then nothing for the full 480 s. A healthy boot prints one more line at that exact point —

```
[SHIM] live USB console up; XNU appends to it after handoff
```

— and this boot printed neither that line **nor its other branch**,

```
[SHIM] live USB console NOT configured; boot 1 will be silent
```

The second absence is what makes this unreadable, and I wrote the first version of this section as
though only the first one existed. `ramoops_putc()` writes the RAM ring **unconditionally** and
mirrors to USB only when `shim_usb_echo` is set — and it is set from the first byte of `shim_main()`.
So both branches write the ring; the difference between them is only whether the bytes reach the
*host*. The capture reads the host side, so it sees the same 126 bytes in two very different worlds:

1. the shim hung inside `usb_console_init()` between the second bus reset and console-up, or
2. the shim ran to the handoff, found the gadget not configured, said so into the ring, and XNU
   booted **silently** — which is precisely what the string promises.

The shim's own waits are bounded (`6 s` for ready, then `1.5 s`), so (1) requires a hang inside
`usb_console_init()` itself; (2) requires only that the host never opened the port. The capture
cannot tell them apart, and an absence is not a cause unless the printing code was **reached** —
here the same absence is produced by a boot that never reached it and by one that reached it and
wrote into a channel nobody was reading.

The arbiter is the ring, not the capture: boot 2 replays it (`VIVO_DUMP_PREV_RAMOOPS`). If the ring
holds the shim's handoff lines and b567's `REGIONS` lines, this boot **measured the overlap** and
only the console was lost. That is the first thing to do on the next power cycle, before re-flashing
anything — and it is why "126 bytes" must not be recorded as "the boot did not run".

### A third instrument defect, and it refused a correct build

The first version of the preflight demanded the four bytes `0x8000ff00` in the image. They are not
there: the texel is a **store of an immediate**, so the value is a `MOVZ`/`MOVK` pair in the code and
never four contiguous bytes. The preflight therefore rejected a correct build — the same failure as
§7.80's inherited string, in a different form: a check that names a property of the *source* and
tests it against the *binary*.

The fix is better than the check: `op2_c3_tex_fill()` now **reads the dword back out of the page**
after storing it and prints it once, and the preflight requires that line. It is a measurement of the
writer rather than of the reader — the reader is the colour — but the whole mix depends on that one
dword, and a line that says `= 0xffffffff` names the failure in one glance instead of leaving it to
be inferred from a wrong colour.

## 7.85 — b567: the overlap is a null with two candidates, and the capture cannot choose

Capture 992,511 B (`/tmp/b567-live.log`), 121 arm draws, **121/121 at fences 4/4**, 4 ring wraps, no
kernel panic. All three transitions fired where they were supposed to — `FS SAMPLER` at arm 1,
`OVERLAP ON` at 61, `BLEND ON` at 91 — and the texel read-back printed `dword 132 (x=4 y=8) =
0x8000ff00`, so the second draw's source colour was the one the prediction uses.

The rung before the overlap is healthy, and its shape is worth recording because it is not what the
runner assumed: 56 magenta, **four** black and one grey.

| first dword | count | what it is |
|---|---|---|
| `0xffff00ff` | 56 | page B sampled at (4,8) — the sampler working |
| `0x00000000` | 4 | the `CONST@128` control, which the sweep repeats **every 15th arm** (6, 21, 36, 51) |
| `0x80808080` | 1 | arm 0, the draw *before* the tick installed the sampler |

So "one black arm" was an assumption about the sweep, not a property of it.

### The null

All 60 `REGIONS` lines report **magenta in every probe**, and all 60 post-overlap draws report
`changed 0/4096`. Draw 2 changed nothing, in every arm, in both rungs.

That is exactly two mechanisms:

1. the screen scissor discarded every fragment of draw 2, or
2. `mip[0]` never moved back to page A, so draw 2 wrote draw 1's colour again.

**And the capture cannot separate them**, because both produce the same two numbers. `changed 0`
means "the box after draw 2 equals the box before it" — true when draw 2 wrote nothing and true when
it wrote the colour that was already there. The colour is magenta either way. The verdict said so
("either the scissor clipped everything away, or `mip[0]` did not move back"), which is honest and
useless: b567 is a null with two candidates, not a measurement.

Two arms out of 60 ended at the pre-fill `0xa5a5a5a5`, i.e. *neither* draw wrote that arm. Both are
inside the overlap rungs and both coincide with a ring wrap, so they are recorded as an open anomaly
rather than folded into the null.

### Three instrument defects, found after the run

- **The health counter counted `com.apple.panicreport` as a panic** and reported five. Those are BSR
  service entries from userland, not kernel panics. The count now excludes them and reports 0.
- **The `(C)` table printed the value sets in decimal** (`[0, 4294902015]`), which is unreadable for
  a dword that is four channels. It prints hex.
- **The "peel the overlap's own pair off" logic was for a line that is printed once per DRAW.** The
  `F4b: draw id` line is emitted at the end of `drawSurface()`, so it is **once per arm**, not once
  per `drawInto()` — 121 lines for 121 arms. The peel was dead code in this capture and would have
  mis-split a future one; it is gone.

## 7.86 — b568 (pre-registered): the separator

One rung, one variable removed. For arms 61–75 the second draw is **not clipped**, so it differs from
draw 1 by `mip[0]` alone:

| arm draws | second draw | whole box | left / right |
|---|---|---|---|
| 1–60 | none | `0xffff00ff` | — |
| 61–75 | **unclipped**, page A | `0x8000ff00` | — |
| 76–90 | clipped `x<32`, page A | — | `0x8000ff00` / `0xffff00ff` |
| 91–120 | clipped, blend on | — | `0x??7f807f` / `0xffff00ff` |

The first rung is the answer to §7.85:

- **whole box `0x8000ff00`** — the page switch works and the scissor was the killer;
- **whole box `0xffff00ff`** — the page switch never reaches the second draw, and the scissor is
  innocent.

And the frame now carries the two variables it is made of. Every `REGIONS` line ends with
`scissor %u mip0 0x%08x` — the width draw 2 was given, and the address the CPU left in the mip table
after it. If `mip0` still names page B, the table is the answer and no colour needs interpreting; if
it names page A and the box is still magenta, the SP did not re-read a table whose content changed
in place, which is b435/b557's address-keyed fetch applied to the mip table rather than the program.

The verdict names which of those two it is, by comparing `mip0` against the addresses the boot
printed for the two pages — not by inference from a colour.

## 7.87 — b568: the separator answers b567, and exposes a sharper question

Capture 1,011,967 B, 121 arm draws, **121/121 at 4/4**, 0 kernel panic, 4 wraps. The three transitions
fired at 1 / 61 / 91 and the texel read back `0x8000ff00`.

The frame fell into exactly the three predicted groups — and the extra arms are the sweep's own
structure, not noise:

| group | arms | what it shows |
|---|---|---|
| `scissor 0 / blend 0` | 14 + 1 black | the unclipped second draw |
| `scissor 32 / blend 0` | 14 + 1 black | the clipped second draw |
| `scissor 32 / blend 1` | 28 + 2 pre-fill | the blend |

The black arms are the `CONST@128` control, which the sweep repeats every 15th arm; the pre-fill arms
are arms where **neither** draw wrote. Neither is a failure of the mechanism under test.

### The answer

Every one of the 60 `REGIONS` lines printed

```
scissor 0 or 32   mip0 0x91b78000
```

`0x91b78000` is **page A** — the page the second draw was told to use. So:

- **draw 1 read page B** (its table said B, and it painted magenta — page B's colour), which proves
  the table *does* follow the flag between arms;
- **draw 2 read page B** with a table that said **A**;
- and `0x8000ff00` appears **nowhere** in the capture — not in one probe, not in one arm.

The scissor is exonerated: rung A was unclipped and the box still did not change. What is left is
that the mip table's new content did not reach the SP even though the CPU had written it and the
read-back proves it was there.

### What this boot still cannot say

"Draw 2 wrote page B" and "draw 2 wrote nothing" produce the **same colour**, because draw 1 has
already painted the whole box magenta. Removing the scissor did not remove that confound, and no
texture-based variation can: the only thing that would distinguish "landed with the wrong page" from
"did not land" is a colour that is neither page B's nor the destination's, and the colour is the
variable under suspicion.

That is a limit of the *design*, not of the instrument, and it is why b569 does not try to settle it
by colour. It changes the one thing this boot proved wrong — the load packet — and reads the colour
as the answer to that question only.

### A fourth instrument defect

The verdict reported **"THE UNCLIPPED SECOND DRAW WROTE SOMETHING ELSE"**, because the rung's value
set was `{0x00000000, 0xffff00ff}` — the `CONST@128` control arm contributed a black value and the
check demanded a uniform magenta. The control arms are a *legitimate minority* of every rung (one in
fifteen), so a uniformity test over a rung is the wrong test; the separator's signal is the
**presence of green**, and its absence is what the verdict should branch on.

Corrected in the verdict before b569 is read: a rung is judged by whether `0x8000ff00` appears, and
black/pre-fill arms are reported as counts beside it rather than as failures. b568's capture is
re-sliced with the fix — no re-flash, since the capture did not change.

## 7.88 — b569 (pre-registered): two mip tables

The load is `CP_LOAD_STATE` with `SS_INDIRECT`: the packet names a **source address** and a
destination in the SP's state store. b568 sent the same address, the same offset and the same count
for both draws of an arm, and only the *content* behind that address changed — which is precisely
the case b435/b557 measured as a null, one level up. There the part was the SP reading a program;
here it is the CP reading a state block.

So the table gets a second address (`const+280` and `const+336`). Both hold the **selected** page, so
a load that arrives always delivers the right value; what differs between the two draws is the
packet's source address.

| rung A (unclipped, page A) | meaning |
|---|---|
| turns `0x8000ff00` | the source address was the variable; the load had been dropped, and the fix is one line |
| stays `0xffff00ff` | the packet is not the variable, and the second draw is not rasterising at all |

If it is the second, the next witness must not be a colour: `outside` counts dwords changed
**outside** the box, so a second draw moved off the box reports itself whatever page it reads.

Every `REGIONS` line now also prints `mipb`, the second table. If `mip0` and `mipb` disagree then
"one expression, two copies" is false and the selection is being written twice with different values
— which would be a different defect, visible in the same line.

## 7.89 — b570 (pre-registered): three colours instead of two

b568 and b569 both ended with the left half at `0xffff00ff`, and both were unreadable. The defect is
in the **frame**, not in the instrument: draw 1 painted the whole box magenta before draw 2 ran, so

* "draw 2 landed and sampled page B", and
* "draw 2 produced no fragments at all"

are the same dword. A test whose two answers are one colour is not a test, however many lines it
prints. §7.87 named the sharper question and then built a frame that could not answer it.

b570 moves the pre-fill into view. For arms 61–75 **draw 1 keeps only `x >= 32`**, so the left half
still holds the `0xa5a5a5a5` that `drawSurface()` wrote before either draw. Draw 2's own clip is
`x < 32` in every rung, so the left half now has three distinguishable values:

| left half | meaning |
|---|---|
| `0x8000ff00` | draw 2 landed and sampled page A — the mechanism works, b567–b569's null was elsewhere |
| `0xffff00ff` | draw 2 landed and sampled page B — the table is ignored although it reads back page A |
| `0xa5a5a5a5` | draw 2 produced no fragments — the colour is exonerated, the stream is the subject |

The rungs are then:

| group (`scissor`, `blend`) | arms | draw 1 | draw 2 | prediction |
|---|---|---|---|---|
| `(32, 0)` | 61–75 | right half only | left half, page A | left one of the three above |
| `(0, 0)` | 76–90 | whole box | left half, page A | left `0x8000ff00`, right `0xffff00ff` |
| `(0, 1)` | 91–120 | whole box | left half, page A, blend on | left `0x??7f807f`, right `0xffff00ff` |

### The field that had to change with the design

b568 printed the scissor **draw 2 used**. That was the variable then; in b570 it is the constant 32 in
every rung, and printing it would put all 120 arms in one group — a line identical in every rung is
not a description of the rung, and the verdict groups on exactly that number. The `REGIONS` line now
prints **draw 1's X**, captured where it is set (`sc1x`), and `scB` is deleted rather than kept
alongside: a second capture of a constant is how a stale field survives a redesign, still parsing and
still meaning nothing.

### What the blend rung predicts, computed channel by channel

Draw 1 leaves `0xffff00ff` (alpha 1.0) under the left half; draw 2 writes `0x8000ff00` (alpha
`0x80` = 128/255) with `SRC_ALPHA / ONE_MINUS_SRC_ALPHA`:

```
R =   0*(128/255) + 255*(127/255) = 127 = 0x7f
G = 255*(128/255) +   0*(127/255) = 128 = 0x80
B =   0*(128/255) + 255*(127/255) = 127 = 0x7f
A = 128*(128/255) + 255*(127/255) = 191.25  -> 0xbf or 0xc0, not exact
```

so the verdict compares `v & 0x00ffffff == 0x007f807f` and masks alpha. Averaging the packed dwords
instead (`0.5*0x8000ff00 + 0.5*0xffff00ff = 0xbf7f807f`) would have been arithmetic on four channels
at once and would have predicted a wrong `0xc0ff80ff`.

### Falsifiers

* If the left half is `0xa5a5a5a5` in the first rung, the colour is not the question at all: a second
  submission in the same arm is fine (draw 1 landed), so what separates draw 2 from draw 1 is the
  stream it is built from.
* If it is `0xffff00ff`, the SP samples page B with a table that reads back page A, and a second
  *source* address does not change it (b569). The next variable is then the load's **destination** in
  the SP's state store: `BASETABLEPTR = 14*16` is the same for both draws, and a load into an address
  already holding a table may be dropped for the same reason a program rewrite is (b435/b557).
* If rung B is not green while rung A is, the difference between the rungs is what draw 2 writes
  **over**, not its scissor — which would move the question from the draw to the RB's handling of a
  second pass over a live destination.

## 7.90 — b570: the three-colour frame answers it — draw 2 lands and samples PAGE B

b570 ran the full sweep (121 draws, all `fences 4/4`, no panic). The first rung is the one that
matters, and it read **magenta** in 14 of its 15 frames:

```
b570 REGIONS box 64 r0 c0=0xffff00ff c31=0xffff00ff c32=0xffff00ff c63=0xffff00ff
   | blend 0 overlap 1 scissor 32 mip0 0x91b78000 mipb 0x91b78000
```

`mip0` is page A (`0x91b78000`, the same value the `b561 TEX page` line names), yet the left half —
the half **draw 1 never touched** — is page B's `0xffff00ff`. So the pre-registered middle outcome is
the answer: **draw 2 lands, and samples page B.**

### The number that proves draw 1 was clipped

The frame alone could not have said this: magenta on the left is also what "draw 1 ignored its
scissor and painted the whole box" looks like. The discriminator is the draw-2 measurement, which is
taken against draw 2's **before image** — the state draw 1 left behind:

```
draw id 2 ... changed 2048/4096 box r0-63 c0-31 outside 0 first 0xffff00ff
```

2048 dwords changed, and every one of them in `c0-31`. Had draw 1 painted the left half, draw 2
writing the same magenta there would have changed **zero**; instead it changed all 2048. So the left
half was still the `0xa5a5a5a5` pre-fill when draw 2 ran, and draw 1 was confined to `x >= 32`.

That is also the first measurement in this series of a scissor with a **non-zero X origin**: b567 and
b568 only ever clipped at `x < 32` from an origin of 0. The `sc1x` field (`scissor 32`) and the
`changed` footprint agree, which is what a two-sided reading of one fact looks like.

### What it means

Draw 2's fragments reach the target. They carry the texel of the page the **first** load of the arm
put there, not the page the table names at the moment draw 2 runs. b569 moved the load's *source*
address and nothing changed; b568 moved the *content* behind one address and nothing changed. The
load is therefore not being re-read into the SP's state store — the store still holds what the arm's
first load wrote.

Four of the sixty frames are not magenta and are named here so that "the rung is magenta" is a
statement about 56 frames: two all-zero (`0x00000000` at all five probes) and two all-prefill
(`0xa5a5a5a5`), each adjacent to the arm-6 control draw that runs into the driver's own page. They
are neither a pass nor a mix, and the verdict reads the dominant value rather than assuming
uniformity.

### Next: the destination, not the source

`op2_c3_tex_state()` loads three blocks per draw, and two of them have had the same source and the
same destination since b420:

| block | destination | source | varied so far |
|---|---|---|---|
| samplers (2 dwords) | 16 | `const+256` | never |
| descriptor (4 dwords) | 16 | `const+264` | never |
| mip table (14 dwords) | **224** | `const+280` / `+336` | source only (b569) |

`A306_TPL1_FS_TEX_OFFSET` names that 224 in its high half, so the table's base and the load's
destination are one expression seen from two sides. b571 gives each page its **own** destination —
224 for page A, 238 for page B — and makes the register name the same one. One expression, two
values, exactly the shape that closed the program-rewrite question (b533-35): a load into an address
the SP has already been given is a null, so a second page needs a second address.

| outcome | meaning |
|---|---|
| left half turns `0x8000ff00` | the destination was the cache key; the fix is one expression and F5's mechanism is complete |
| stays `0xffff00ff` | the fragment state is cached as a **block**, not per destination, and the next variable is a per-draw program (the b558 route) rather than a state address |

## 7.91 — b571: the destination moved the READ, and the load did not follow

b571 gave each page its own slice of the state store — page A at 224, page B at 238 — and derived
`BASETABLEPTR` from the same expression. The result is not a colour at all:

```
control histogram: 1 distinct in 4096 changed dwords -- 0xaa1303e0 x4096
b571 REGIONS ... c0=0xffff00ff c31=0xffff00ff c32=0xaa1303e0 c63=0xaa1303e0
   | blend 0 overlap 1 scissor 32 mip0 0x91b48000 mipb 0x91b48000 mipdst 224/238
```

Every page-B draw in the boot — the control draw at arm 0, the 60 single-draw arms, and draw 1 of
every overlap arm — returns **one dword replicated over all 4096 pixels**: `0xaa1303e0` (or one of
three siblings: `0x39009260`, `0xa84439cc`, `0x8d80a196`). A uniform fill from a constant `c0.xy` is
what a sampler returns when it fetches a texel from a **bogus address**: the same coordinate, the same
junk dword, everywhere.

### Two facts, and they are both two-sided

1. **The register is honoured.** Had the sampler still read 224, the page-B draws would have returned
   page B's `0xffff00ff` — the value b568-b570 measured. They return junk instead, so the read moved
   with `BASETABLEPTR`. The register was never the problem, and now that is measured rather than
   assumed.
2. **The load did not arrive.** The table at 238 is junk, so nothing wrote it. And 224 still returns
   page B's texel to draw 2 (which loaded page A there), so that load did not arrive either.

So b570's null was never "the SP ignores the table". It is "the load lands only at 224", and b571
moved the read away from the only address the load accepts. That is why the frame got *worse* and the
measurement got *better*.

### Why 238 and not 240

The reference keeps `BASETABLEPTR` at 224 for every texture and selects a texture with
`TEX_CONST_2.INDX = 14 * i`, loading all of them from one packet at 224 with `NUM_UNIT = 14 * n`. Its
second table therefore sits at **238** — exactly where b571 put page B's — and on this part the load
at 238 was dropped.

The difference between 224 and 238 that the part can see is **alignment**: 224 = 16 × 14, 238 = 16 ×
14 + 14. If the table base must be a multiple of 16 dwords, the next legal slot is 240, and
`240 + 14 = 254` still fits below the 256-dword const block.

## 7.92 — b572 (pre-registered): 240 instead of 238

One number changes: `A306_TEX_MIP_DST_B = A306_TEX_MIP_DST_A + 16`. Everything else — the one
expression for the register, the frame, the rungs — is b571's, which is b570's.

| observation | meaning |
|---|---|
| single-draw arms turn `0xffff00ff`, overlap left turns `0x8000ff00` | the base must be 16-dword aligned; the destination is a real key, and 224 is free for page A because nothing wrote it first |
| single-draw arms stay junk | alignment is not the constraint; the load only accepts 224, and the next variable is `TEX_CONST_2.INDX` (the reference's own selector) with `BASETABLEPTR` fixed |

The second prediction is the one that matters even if the first fails: it says the load's destination
is a **fixed address** on this part, which would make the state store a one-shot resource and push
the whole question onto the descriptor's index — a different mechanism with a different fix.

## 7.93 — b572: 240 is junk too — the load accepts 224 and nothing else

Same frame, one number moved, and the answer is the same shape as b571's:

```
control histogram: 1 distinct in 4096 changed dwords -- 0xdeadbeef x4096
b572 REGIONS ... c0=0xffff00ff c31=0xffff00ff c32=0xdeadbeef c63=0xdeadbeef
   | blend 0 overlap 1 scissor 32 mip0 0x91b36000 mipb 0x91b36000 mipdst 224/240
```

`0xdeadbeef` is `A306_FILL` — the driver's own fill pattern, not a texel. So the page-B draws still
sample a place that holds no table, and the value differs from b571's `0xaa1303e0` because the
address differs. That is the second confirmation of the same pair of facts:

* the **register** moved the read (a different base, a different junk dword);
* the **load** did not land at 240 either.

Alignment is therefore not the constraint: 224 and 240 are both multiples of 16, 238 was not, and all
three behave identically — 224 works, everything else is empty.

### What that leaves

The load's destination is a **fixed address on this part**, and the only selector left is the one the
reference actually uses. fd3 does not move `BASETABLEPTR` per texture: it keeps it at
`BASETABLE_SZ * FRAG_TEX_OFF` and puts every texture's table in **one packet** at that address
(`NUM_UNIT = BASETABLE_SZ * num_textures`), then selects with `TEX_CONST_2.INDX = BASETABLE_SZ * i`.
Our descriptor has `INDX = 0` and always has.

## 7.94 — b573 (pre-registered): both tables in one packet, INDX selects

Three changes, and they are one mechanism seen from three sides:

| change | from | to |
|---|---|---|
| the mip load | 14 units from `const+280` or `+336` | **28 units from `const+280`**, always |
| the register | `BASETABLEPTR` 224 or 240 | **224**, always |
| the descriptor | `TEX_CONST_2.INDX = 0` | **14 when page B**, else 0 |
| the two tables | both hold the *selected* page | **slot 0 = page A, slot 14 = page B**, fixed |

The content is now **invariant**: the packet carries both pages' tables on every draw, so a load that
is accepted once and dropped afterwards is harmless — the store holds the same 28 dwords either way.
The selection moves to `INDX`, which is a field of the *descriptor*, and the descriptor is a
different block at a different destination (16).

| observation | meaning |
|---|---|
| page-B draws `0xffff00ff`, overlap left `0x8000ff00` | `INDX` is the selector; F5's mechanism is complete |
| **single-draw arms turn `0x8000ff00`** | `INDX` was ignored, so both draws read slot 0 (page A). The descriptor load is then the first-wins suspect, and the next variable is its destination |
| junk again | the 28-unit packet was refused; the store only accepts 14 units at 224, and the two tables have to come from two *draws*, not two slots |

The middle row is the one that makes this boot worth running even if it fails: it is a colour the
single-draw arms have never shown in this series, so it cannot be confused with a null.

## 7.95 — b573: both tables landed, and the second draw still read the first draw's slot

b573 put both tables in one 28-unit packet at 224 (slot 0 = page A, slot 14 = page B), fixed
`BASETABLEPTR` at 224 and selected with `TEX_CONST_2.INDX`. The junk is gone — every draw returns a
real colour again — and the frame says something new:

```
b573 REGIONS ... c0=0xffff00ff c31=0xffff00ff c32=0xffff00ff c63=0xffff00ff
   | blend 0 overlap 1 scissor 32 mip0 0x91b3f000 mipb 0x91b78000 mipindx 0/14
```

`mip0` and `mipb` now hold **different** pages (`0x91b3f000` and `0x91b78000`), which is the point of
the change: the block carries page A in slot 0 and page B in slot 14. All 121 draws return page B,
including the ones whose descriptor says `INDX 0`.

So the selector did not apply to the second draw. Both draws read **slot 14** — draw 1's value — even
though draw 2's own stream carries a descriptor with `INDX = 0`. The 28-unit packet was accepted
(no junk), so the store holds both tables; what did not happen is a *re-read* of the descriptor for
draw 2.

That is the same freeze the b568-b572 series kept hitting from the other side, and it is now stated
precisely: **within one arm the texture state is read once, at the first draw, and the second draw's
loads change nothing.** Across arms it does update — b565 changed `mip[0]` per arm and the colour
followed — so the freeze is per arm, not per boot.

## 7.96 — b574 (pre-registered): re-arm the bind before the second draw

The port already owns the mechanism for "make the SP re-read what it has cached": the bind with
`CACHE | CACHEINVALID` in `SP_FS_CTRL0` (b556), which is what a mid-run program change uses
(b533-35). b574 sets `gOP2FsFlipPending` immediately before draw 2, so draw 2's submission opens
with the same bind the flip issues — the one b558 measured retiring 4/4 at eight ring offsets.

Nothing else moves: the frame, the rungs, the two tables, `INDX 0/14`, `BASETABLEPTR` 224.

| observation | meaning |
|---|---|
| left `0x8000ff00`, right `0xffff00ff` | the freeze was the program fetch: re-arming is the fix, and F5's mechanism is complete |
| left stays `0xffff00ff` | the freeze is in the state store itself, not the fetch; the next variable is a second constant page for the second draw (b565's "a SECOND allocation" trick, applied to the state's source) |
| the `b558 FLIP BIND` line fires twice per arm | the instrument that says the re-arm actually happened — without it a null is unreadable |

## 7.97 — b574: the re-armed bind retired 61 times and the read never moved

b574 armed `gOP2FsFlipPending` immediately before draw 2, so draw 2's submission opens with the
`CACHE | CACHEINVALID` bind that b556 measured as the port's way of forcing the SP to re-read a
program it has cached.

**The instrument fired.** `grep -c "b558 FLIP BIND"` = **61** — the flip's own bind plus one per
overlap arm (60). The re-arm ran on every arm, at 101 dwords, `fences 4/4`, `wrap 0`, exactly the
shape b537/b539/b552 measured retiring. So the null is not "the packet never went out".

**The frame did not move.** All 60 arms, read back from the target:

```
b574 REGIONS box 64 r0 c0=0xffff00ff c31=0xffff00ff c32=0xffff00ff c63=0xffff00ff
   r63 c0=0xffff00ff | blend 1 overlap 1 scissor 0 mip0 0x91b39000 mipb 0x91b3c000 mipindx 0/14
```

and grouped over the whole capture: 60 lines, every one of them `0xffff00ff` at `c0`, `c31`, `c32`,
`c63` and `r63 c0`. (`blend` 1 in 30, `blend` 0 in 30; `scissor` 32 in 15, 0 in 45 — the rungs
b570 introduced, unchanged.)

**The draw-2 landing is not the question any more, and this boot settles it with a reader.** The
per-draw line for the arm draws — a different line from the 121 the plugin's own draws emit — reads

```
draw id 2 ... changed 2048/4096 box r0-63 c0-31 outside 0 first 0xffff00ff
```

in **16** draws. 2048 dwords is the left half, `c0-31` is the left half, and `first` is dword 0 of
the box, which is *in* the left half. So draw 2 changed the left half from the `0xa5a5a5a5` pre-fill
to `0xffff00ff`: it produced fragments, and the colour it produced is page B's.

That closes the last alternative reading of b573. "Both draws read page B" is not "draw 1 painted
everything and draw 2 did nothing" — draw 1 is clipped to `x >= 32` in 15 arms and the left half is
still magenta in those arms, so the magenta on the left was written by draw 2.

**What this rules out.** The freeze is not the program fetch. The bind that re-reads the program
ran, retired, and left the texture read exactly where it was. `SP_FS_CTRL0`'s cache invalidation
reaches the instruction store; it does not reach whatever holds the texture descriptor.

## 7.98 — b575 (pre-registered): does *any* descriptor field reach the second draw?

b573 varied `TEX_CONST_2.INDX` and b574 re-bound the program. Both nulls. There are two shapes left,
and they predict different next mechanisms, so b575 separates them with one field:

* **the descriptor load is one-shot** — the second draw's `SB_FRAG_TEX` / `ST_CONSTANTS` load is
  accepted and ignored, and no field of it can ever differ between two draws;
* **`INDX` specifically is not the selector** — the descriptor *does* reach the second draw, and the
  field b573 moved simply is not the one that picks the mip table slot.

The probe is `TEX_CONST_0.SWIZ_X = A3XX_TEX_ZERO (4)`. It is a descriptor field, it is in the same
four dwords as `INDX`, and it changes the sampled colour without touching the mip table, the
`BASETABLEPTR` or the page:

| | draw 1 | draw 2 |
|---|---|---|
| page | B (`0xffff00ff`) | **B** — the same page |
| `INDX` | 14 | **14** — the same slot |
| `SWIZ_X` | identity (0) | **ZERO (4)** |
| scissor | `x >= 32` | `x < 32` |

Both draws sample the *same texel*, so the mip table is not a variable at all. The two halves of one
frame are therefore the same draw differing by one descriptor field, and the right half is the
control: it must stay `0xffff00ff`.

The prediction is computed from the byte order this project measured, not typed. Page B's texel is
`0xffff00ff`, i.e. byte 0 = `ff` (B), byte 1 = `00` (G), byte 2 = `ff` (R), byte 3 = `ff` (A)
(`0xffff0000` is RED because byte 2 is). Zeroing the first output channel removes one of the two
`ff` bytes:

| observation | meaning |
|---|---|
| left `0xffff0000` | `SWIZ_X` names byte 0 (B): the descriptor reaches draw 2, so `INDX` is simply not the selector and the next variable is the field that is |
| left `0xff0000ff` | `SWIZ_X` names byte 2 (R): same conclusion, different channel mapping |
| left still `0xffff00ff` | the `SB_FRAG_TEX`/`ST_CONSTANTS` load is one-shot: no descriptor field can differ between two draws, and the next variable is the transport (the reference's `SS_DIRECT` for this block, the one substitution this port made) |

Both positive rows are one conclusion, so the verdict accepts the set `{0xffff0000, 0xff0000ff}` and
prints whatever it got — a four-value prediction is a set of allowed values, not four at once.

Two other things move, and both are instruments rather than variables:

* the flip re-arm of b574 is **removed**, so `b558 FLIP BIND` must appear exactly **once** — the
  preflight asserts the count, which is how a removed mechanism is proved removed;
* the blend rung is off for the whole run (`A306_BLEND_ARM` past the last arm), because a zeroed
  swizzle may zero alpha and an alpha-dependent mix would make the left half depend on two things.

## 7.99 — b575: the descriptor load is ONE-SHOT

b575 asked the first of the two remaining questions on its own: **does a descriptor written for draw
2 reach the fetch that draw 2 performs?** Both draws sample page B at `INDX 14`, so the mip table,
the `BASETABLEPTR` and the page are not variables; the only difference between the two halves of a
frame is `TEX_CONST_0.SWIZ_X = A3XX_TEX_ZERO` on draw 2. Draw 1 is clipped to `x >= 32`, so the left
half is draw 2's output and the right half is the control.

```
b575 REGIONS box 64 c0=0xffff00ff c31=0xffff00ff c32=0xffff00ff
   desc 0x4cc068c0 SWIZ-PAGE mip0 0x91b39000 mipb 0x91b3a000 indx 14      x56
b575 REGIONS box 64 c0=0x00000000 c31=0x00000000 c32=0x00000000
   desc 0x4cc068c0 SWIZ-PAGE mip0 0x91b39000 mipb 0x91b3a000 indx 14      x4
```

**The writer is proved.** `desc` is the dword read back out of the constant page at `const+264`
after draw 2's `drawPrepare`, and `want` is `TEX_CONST_0` recomputed field by field from a3xx.xml
with `SWIZ_X = A3XX_TEX_ZERO`:

```
TILE_MODE 0 | SRGB 0 | SWIZ_X 4<<4 | SWIZ_Y 1<<7 | SWIZ_Z 2<<10 | SWIZ_W 3<<13
| MIPLVLS 0 | MSAATEX 0 | FMT 0x33<<22 | NOCONVERT 0 | TYPE 2D 1<<30  =  0x4cc068c0
```

All 60 lines read `0x4cc068c0` and all 60 are flagged `SWIZ-PAGE`. So the probe was in the page, the
page was flushed (`op2_flush_dcache` at the end of `drawPrepare`), and the submission that drew
carried a `CP_LOAD_STATE` naming it.

**The reader did not move.** 56 of 60 frames are `0xffff00ff` at `c0`, `c31`, `c32` — the left half
and the right half are the same colour. The other 4 are `0x00000000` on both halves: those are arms
where draw 1 did not land either, so they are blank frames and not a statement about the descriptor.
The verdict's control (right half `0xffff00ff` in every frame that drew) holds, so the left half is
draw 2's own output and it is the unswizzled texel.

Draw 2 also landed: `changed 2048/4096 box r0-63 c0-31 first 0xffff00ff` on the overlap arms, i.e.
2048 dwords of the left half rewritten from the pre-fill to page B's magenta.

**So `SB_FRAG_TEX` / `ST_CONSTANTS` is loaded once and never re-read inside an arm.** b573 moved
`INDX`, b574 re-bound the program, b575 moved `SWIZ_X` — three different fields and one whole
re-fetch mechanism, and the second draw's fetch is the first draw's state every time. The block is
not merely refusing `INDX`; it is refusing the block.

Two things this rules out that were still live:

* it is not the *field* — b575's field changes the colour through the sampler's own channel mapping
  and touches nothing the mip table owns;
* it is not the *writer* — the page is proved to hold the probe, so a null here is about the part.

The remaining difference from the reference is the **transport**. `fd3_emit.c:171-228` emits this
exact block with `SS_DIRECT` — the descriptors ride in the ring — and it works on this silicon.
This port substitutes `SS_INDIRECT` for every one of the three texture loads, on b420's measurement
that `SS_DIRECT` does not deliver in the submission that draws. b420 measured that for the FS
*constants* block; nobody has measured it for `SB_FRAG_TEX`.

## 7.100 — b576 (pre-registered): the transport, as a rung, not as a leap

b575's null is about the block, so the next variable is how the block is delivered. b576 keeps
b575's frame exactly — both draws page B at `INDX 14`, draw 2 with `SWIZ_X = ZERO`, draw 1 clipped to
`x >= 32` — and moves only the transport of the sampler and descriptor loads:

| arms | sampler + descriptor | mip table |
|---|---|---|
| 61..90 | `SS_INDIRECT` (b575's own, the control) | `SS_INDIRECT` |
| 91..120 | **`SS_DIRECT`** — the four descriptor dwords ride in the ring | `SS_INDIRECT` |

The mip table stays indirect in both rungs: it is the one load whose content is invariant across
draws, so it is not a variable, and changing it would make a null unreadable.

A rung rather than a whole boot because the failure modes are not all the same colour, and the
control is inside the frame:

| right half (draw 1) | left half (draw 2) | meaning |
|---|---|---|
| `0xffff00ff` | `0xffff0000` / `0xff0000ff` | **`SS_DIRECT` DELIVERS PER DRAW.** The freeze was the transport, and F5's mechanism is complete: the descriptor is what carries the page |
| `0xffff00ff` | `0xffff00ff` | `SS_DIRECT` delivers and is still one-shot, so the latch is downstream of the CP's own load — the state store itself, and the next variable is the `TPL1_TP_FS_TEX_OFFSET` write that this port issues on every draw and fd3 issues once |
| **not magenta** | `0xffff00ff` | `SS_DIRECT` is **one draw late**: draw 1 of arm N used arm N-1's draw-2 descriptor, which is the swizzled one. Readable precisely because the probe is in the *draw-2* descriptor |
| junk on both | junk on both | `SS_DIRECT` does not deliver for this block either, and the transport is dead on this part |

The third row is why the probe is on draw 2 rather than on draw 1: a one-draw-late transport is
invisible to a test whose two draws differ only in a field that is the same in both.

`arm %u` is added to the REGIONS line. b575's four blank frames cannot be named from the capture --
the line carries no arm number, and correlating 60 lines with 60 `ARM where` lines by position is an
assumption about interleaving that the serial log does not support. A frame the verdict has to
discard must be a frame the log can identify.

## 7.101 — b576 run 1: inconclusive, and the runner said so itself

The first b576 boot produced no measurement. Recording it as its own section rather than folding it
into 7.101's result, because a boot that never armed the probe is not a null and must not be read as
one.

**What happened.** Flashed 19:04 (`Sending 'boot' OKAY`, `Writing 'boot' OKAY`, 11.602 s), 600 s
capture. `/tmp/b576-live.log` stopped at 89,727 bytes and 1347 lines and froze at 19:05:13.

**The last line is cut mid-token.** The file ends:

```
OP2 RPM: Sending msg 17 (set=0, rsc=0x616f6
```

`IOLog` emits whole formatted lines, so a kernel that *stopped printing* leaves a newline at the end.
A cut inside a token means the byte stream was severed abruptly. That is all it means — see the
correction below, because I first read it as proof of a host-side fault and it is not.

**CORRECTION — the mid-token cut does not name the side that cut it.** My first reading was "bytes
lost between device and host, so the capture dropped and the kernel kept running". The capture's own
bookkeeping refutes it, and `m2-capture.py` had been printing the answer all along:

- `m2-capture.py:93` breaks a session after 90 s of silence once it has seen bytes, then reopens the
  port and writes a second `##### SESSION n #####` marker (`:70`).
- Run 1's log contains **exactly one** `##### SESSION` marker, at 19:04:44. The good b575 log also
  contains exactly one — because it never went silent. So run 1 broke at ~19:06:43 and then found
  **no port to reopen** for the remaining ~7.5 minutes.
- The runner printed `    /tmp/b576-live.log: 89727 bytes` *after* the capture returned, so
  `m2-capture` ran its full 600 s and exited normally. The reader did not die.
- At 19:19 there is no `/dev/cu.usbmodem*` and `system_profiler SPUSBDataType` lists no USB device.

So the device **left the USB bus** at 19:05:13 and never re-enumerated. That is a device-side event,
not a host-side one. Whether the kernel panicked without printing, was reset by the watchdog, or
powered off, this log cannot say — and it does not need to, because no b576 code had run.

**The rule this replaces.** "A truncated last line is evidence about the transport, not about the
device" is wrong as stated: an abrupt reset truncates mid-token exactly as a dropped reader does. The
two are separated by *bookkeeping*, not by the shape of the tail — the SESSION markers say whether
the reader reopened, and the USB enumeration says whether the device is still there. Use those; the
tail shape alone decides nothing.

Supporting facts, all consistent:

- one `Cmdline:` and one `boot-args` line — no panic-reboot; `panic|Debugger called` matches 0;
- line 352 is `stage A complete, service published as OP2GPU` in **both** b575 and b576, so the boot
  reached the same point on the same path;
- b576 stalled at line 1347; b575's first arm-loop marker is line 1916. The loop had not started.

**Nothing b576 changed had run.** Zero `b576` markers of any kind: `FS SAMPLER`, `OVERLAP ON`,
`TRANSPORT` and `REGIONS` all never fired. `gOP2C3DescSwiz` is initialised to 0, so
`drawPrepare`'s `d[0] = A306_TEXCONST0 | gOP2C3DescSwiz` is byte-identical to b575 until the overlap
arms begin; and the `SS_DIRECT` branch is only reachable from arm 91. This boot cannot have been
broken by the b576 change, and it cannot be cited against it.

**The runner refused it, which is the point.** This is the b575 defect (four blank arms folded into
the control set) fixed and then exercised on a real capture:

```
!! the overlap never armed -- every frame is one draw and the
   probe was never run. NOTHING below is a result.
!! the transport never switched: both rungs used the same
   transport and this boot cannot separate them.
```

`(A)` reported all three transitions NEVER FIRED, `(B)` the flip bind 0, `(C)` 0 REGIONS lines
parsed, `(D)` no frames. A silent boot produced a refusal, not an H1.

**Same family as b556 (580 s), b557 (700 s), b558 (400 s), b559 (40 s)** — intermittent console
silence, no panic. b570–b575 and b565/b566 did not hit it, so it is not a regression introduced by
this round.

**Re-run.** `tools/b576-run.sh:259` does `rm -f /tmp/${TAG}-live.log`, so run 1 was copied to
`/tmp/b576-live-run1.log` before run 2 was launched with `TAG=b576r2`. No grep in the runner reads
`TAG` (only the three log-path lines do), so the tag separates the files without touching the
verdict. The image is unchanged — `sha256 e114c816…`, 10,799,104 bytes — so the re-run is a
capture, not a rebuild.

## 7.102 — b576: the transport is NOT the difference, and the freeze is in the state store

Run 2 (run 1 is §7.101 — inconclusive). Image `out/b576-b1.img`, `sha256 e114c816…`, capture
`/tmp/b576r2-live.log` (519,678 B), 0 panic, 0 `abort()`.

### The rungs fired, and the boot is internally sound

```
(A) FS SAMPLER fired at arm draw 1 | OVERLAP ON at arm draw 61 | TRANSPORT SS_DIRECT at arm draw 91
(B) b558 FLIP BIND fired 1 time(s) at arm draws [1]  -- the re-arm is GONE
(C) 60 REGIONS parsed, desc 0x4cc068c0 == want, SWIZ-PAGE on 60/60, indx 14
    rung split: 30 lines tr 0, 30 lines tr 1
(E) c0 == c31 in 56/56 drawn frames
```

Blank frames 67, 82 (rung 0) and 97, 112 (rung 1) — **two per rung**, so the blanks are not a
transport artifact. 56 drawn frames = 28 + 28.

**Draw 2 provably landed on the left half**: `changed 2048/4096 box r0-63 c0-31` on 120 lines (60
two-draw arms × 2 log lines each), `outside 0`. The test is not vacuous in the "nothing drew" sense.

### The answer, and it is branch 2 of four

| rung | arms | frames | left | right |
|---|---|---|---|---|
| 0 — `SS_INDIRECT` (control) | 61–90 | 28 | `0xffff00ff` | `0xffff00ff` |
| 1 — `SS_DIRECT` | 91–120 | 28 | `0xffff00ff` | `0xffff00ff` |

**`SS_DIRECT` delivers and is still one-shot.** Rung 0 reproduces b575's null exactly, so the control
is inside this boot; rung 1 moves the transport and nothing moves with it. The reference's transport
is therefore *not* why fd3 works, and b420's "SS_DIRECT does not deliver" is irrelevant here — this
block is refused in both forms. The latch is downstream of the CP's own load: the state store itself.

### The caveat that decides how much this boot is worth

**`SWIZ_X`'s effect on the sampled colour has never been measured in this project.** §7.98 introduced
it as "the probe" and §7.98's table lists the expected colours as *predictions*. So strictly, b576's
two rungs are both magenta and cannot separate "the descriptor does not reach draw 2" from "`SWIZ_X`
is an inert field" — if it is inert, both rungs would be magenta whatever the transport did.

b576 is not alone in this, and that is what saves the conclusion: **b573's probe was `INDX`**, a field
whose effect *is* established — it selected slot 14 for draw 1 in that same boot (all 121 draws read
page B, not page A at slot 0). Draw 2's `INDX = 0` still read slot 14. That null does not depend on a
predicted field, so the "the descriptor is not re-read" conclusion stands on b573; b576 adds that the
transport is not the reason.

### The asymmetry this boot exposed, which reframes the whole wall

b565 changed `mip[0]` from page A to page B **mid-boot**, at draw 91, with no program change and no
bind re-arm, and the colour followed white → magenta. So a texture-related field **does** reach a
later draw. Why does that one work and `INDX`/`SWIZ_X` not?

- the **mip table** is a *memory structure* the TPL1 reads through `BASETABLEPTR` — content written
  into the constant page is seen on the next fetch, which is exactly b565;
- the **`TEX_CONST` descriptor** is a *latched register file* — loaded once and not re-latched by
  anything this port issues.

And "per submission" cannot explain it: `drawInto()` builds the stream with `op2_c3_sysmem_stream_d`
and then kicks it through `op2_c3_sysmem_run` with four fences, so **draw 1 and draw 2 are already
two separate submissions**, each with its own `op2_c3_tex_state()` load. The latch is not the
submission boundary.

### What follows

Stop fighting the latch. The page can be carried on the path b565 measured as live — the **mip
table** — and F5 test 3b does not need the descriptor to refresh at all. §7.103.

## 7.103 — b577 (pre-registered): carry the page on the path that is measured live

### What b576 left

The descriptor is a latched register file. `INDX` (b573), `SWIZ_X` (b575) and the transport (b576)
all fail to reach a second draw, and `drawInto()` kicks and waits per draw, so the latch is not the
submission boundary. Meanwhile b565 moved `mip[0]` from page A to page B at draw 91 of the same boot
and the colour followed white → magenta. **A memory structure is live; a latched register is not.**

So b577 stops trying to refresh the descriptor. It moves the page onto the mip table and pins the
descriptor so that it cannot be a variable.

### One change, and the descriptor is deliberately frozen

| | b576 | b577 |
|---|---|---|
| `TEX_CONST_2.INDX` | 0 on draw 2, 14 on draw 1 | **14 on both draws** |
| `TEX_CONST_0.SWIZ_X` | ZERO on draw 2 | **identity on both draws** |
| slot 14's `mip[0]` | page B on both draws | **page B on draw 1, page A on draw 2** |
| transport | indirect → direct at 91 | indirect, always |

The descriptor is now **byte-identical on both draws of every arm**, which is the point: if the left
half changes colour, the only thing that can have changed it is the table content. The `SWIZ_X` probe
is removed rather than kept — b576 could not separate "does not reach" from "inert", and an unmeasured
field in a boot that needs one variable is a liability.

### The frame, and why draw 1 now paints the whole box

`b570`–`b576` clipped draw 1 to `x >= 32`. That was right while the question was "does the descriptor
reach draw 2", and wrong for this one: F5 test 3b needs draw 2 to composite **over draw 1**, so the
destination under draw 2 must be draw 1's output and not the `0xa5a5a5a5` pre-fill. Draw 1 therefore
paints the whole box; draw 2 still paints `x < 32` only, so the right half remains draw 1's own
output — the frame carries its own control.

### The rungs and the predictions

| rung | arms | draw 1 | draw 2 | right half | left half |
|---|---|---|---|---|---|
| 0 | 1–60 | page B, whole box | — | `0xffff00ff` | `0xffff00ff` |
| 1 | 61–90 | page B, whole box | page A, `x<32`, **no blend** | `0xffff00ff` | `0x8000ff00` |
| 2 | 91–120 | page B, whole box | page A, `x<32`, **blend** | `0xffff00ff` | `0x??7f807f` |

Page A's (4,8) texel is `0x8000ff00` — green at alpha `0x80` — and page B's is `0xffff00ff`, opaque
magenta, both measured in b565. The blend is computed per channel, not typed: with `src_alpha =
128/255` over magenta, `R = B = 255·(127/255) = 127 = 0x7f` and `G = 255·(128/255) = 128 = 0x80`, and
both terms are exact because 255 divides, so the RGB cannot depend on the RB's rounding. Alpha is not
exact (`128²/255²` does not land on an 8-bit boundary) and the verdict masks it.

### The four outcomes

| right | left rung 1 | left rung 2 | meaning |
|---|---|---|---|
| magenta | `0x8000ff00` | `0x7f807f` | **THE TABLE IS LIVE AND F5 TEST 3b PASSES** — the overlap is the mix, not the last quad. The freeze is a descriptor problem, not a texture-state problem, and it is now a *rendering-correctness* issue rather than a blocker |
| magenta | `0x8000ff00` | `0x8000ff00` | the table is live and the blend did not take in this frame — which b566's `0x92929292` says is not what the RB does, so this would point at the frame rather than the part |
| magenta | `0xffff00ff` | `0xffff00ff` | the table is **also** latched within an arm: the whole texture state is per-arm, not per-field, and the next variable is what an arm boundary does that a draw boundary does not |
| **green** | — | — | the table is **one draw late**: draw 1 of arm N used arm N−1's draw-2 table. Readable only because the control is draw 1's |

The fourth row is why the right half is printed: a table that lags one draw leaves the *control*
green, and a test that only looked at the left half would read it as a pass.

### What b577 does not test

Whether the descriptor can be made to refresh. That question stays open and is now clearly separable:
it matters for programs that change a texture's *format* or *swizzle* mid-frame, not for choosing
which texture to sample.

## 7.104 — b577: the mip table is latched within an arm too — the freeze is the ARM

Image `out/b577-b1.img`, `sha256 611a7f98…`, capture `/tmp/b577-live.log` (1,088,767 B), 0 panic.

### The writer did exactly what the boot asked

```
(A) FS SAMPLER 1 | OVERLAP ON 61 | BLEND ON 91        (B) FLIP BIND 1 time, at arm draw 1
(C) 60 REGIONS: desc 0x4cc06880 IDENTITY 60/60
    slot 14 on draw 1 == page B 0x91b3b000 on 60/60
    slot 14 on draw 2 == page A 0x91b3a000 on 60/60
(D) single draw, arms 1..60: 111/111 frames 0xffff00ff
(E) c0 == c31 in 56/56 drawn frames
```

The page pair is the mechanism, and both sides of it were **written and read back against the
addresses the log itself declares** — page A from `b561 TEX page`, page B from `b577 FS SAMPLER`, 60/60
each. The descriptor was pinned (`IDENTITY` on every line), so it cannot have been a variable.

**The cache-coherency alternative is excluded.** `drawPrepare()` flushes `gOP2ConstVirt` at line 6147,
after the descriptor and table writes at 6063–6100, on every draw. The CP was not reading a stale
cache line.

### The answer

| rung | arms | frames | left | right |
|---|---|---|---|---|
| 0 — no blend | 61–90 | 28 | `0xffff00ff` | `0xffff00ff` |
| 1 — blend | 91–120 | 28 | `0xffff00ff` | `0xffff00ff` |

**THE MIP TABLE IS LATCHED WITHIN AN ARM TOO.** Slot 14 pointed at page A for draw 2 and draw 2 still
sampled page B. So the freeze is not the field (`INDX`, `SWIZ_X`), not the transport (`SS_DIRECT`), and
not "table versus descriptor": **the whole texture state is captured once per arm.**

No-draw arms, named and excluded: 67 and 82 (`0x00000000`), 97 and 112 (`0xa5a5a5a5` — the pre-fill
survived, so both draws were lost). Four of a hundred and twenty, in both rungs.

### This is now one statement covering b565

b565 changed `mip[0]` at draw 91 and the colour followed; b577 changes the same entry for draw 2 of an
arm and it does not. The two are consistent only if the state is read **at the first draw of each arm**
— which is exactly what §7.95 concluded from the descriptor side, now established for the table as
well. What an arm boundary does that a draw boundary does not is **still unknown**, and it is the only
open question left: both are `drawInto()` submissions with their own `op2_c3_tex_state()` load and
their own four fences.

### A verdict defect, found and fixed without re-flashing

The first pass refused a correct boot: its single-draw scan matched **every** `c0-63` draw in the
capture, including the three F4b control draws at `0x80808080` and the eight `0x00000000` lines of the
blank arms, and reported `111/121` with `control_ok` false. The arm draws start at the FS SAMPLER
marker, so the slice is that marker; and a frame where neither draw landed is named and excluded
rather than counted against the control (b575's defect, in a new place).

Re-sliced from the same capture — **no re-flash** — the control is 111/111 and both rungs are the
verdict above. The distinction the first pass blurred is the one that matters: a population error
looks exactly like a broken boot.

### Next: the composite across two arms

If the state is per-arm, F5 test 3b is still reachable — draw 1 in arm N and draw 2 in arm N+1, with
the pre-fill suppressed on the second arm so arm N's output survives as draw 2's destination. That is
the same overlap, one arm later, and it needs no latch to be broken. §7.105.

## 7.105 — b578 (pre-registered): the composite across an arm boundary

### What b577 closed, and what it left

The texture state is captured once per **arm**: b577 wrote slot 14 = page A for draw 2, with the
descriptor byte-identical, and draw 2 still sampled page B. b565 moved the same entry **across arms**
and the colour followed. So the state updates at an arm boundary and not inside one, and nothing this
driver does differs between the two cases except which arm it is.

b578 therefore stops trying to break the latch. It moves the composite **across the boundary**: one
draw per arm, two arms per frame.

| arm | pre-fill | draw | page |
|---|---|---|---|
| odd | whole box | draw 1: whole box | B — magenta `0xffff00ff` |
| even, blend OFF | **left half only** | draw 2: `x < 32` | A — green `0x8000ff00` |
| even, blend ON | **nothing** | draw 2: `x < 32` | A — green over magenta |

### Why there are three pre-fill cases and not two

If the even arm skipped the sentinel everywhere, two states would be **physically identical**: "the
state is stale, so draw 2 repeated draw 1's colour" and "draw 2 never landed" would both leave the odd
arm's magenta on the left half, and no colour test could separate them. Resetting the left half to the
sentinel makes three states three colours:

| left half | meaning |
|---|---|
| `0xa5a5a5a5` | draw 2 produced no fragments |
| `0xffff00ff` | draw 2 landed and sampled **page B** — the state did **not** cross the boundary |
| `0x8000ff00` | draw 2 landed and sampled **page A** — it **did** |

The blend rung cannot have that sentinel, because its destination must be the other quad's output.
That is why it is the second rung, and why its verdict is gated on the first one's answer rather than
read on its own.

### The rungs and the predictions

| rung | arms | frames | left | right |
|---|---|---|---|---|
| 0 — no blend | 2–60 (even) | 30 | `0x8000ff00` | `0xffff00ff` |
| 1 — blend | 62–120 (even) | 30 | `0x??7f807f` | `0xffff00ff` |

The right half is the odd arm's own output, never repainted — the control, and the proof that the
surface persisted across the boundary. The mix is computed per channel (`R = B = 0x7f`, `G = 0x80`,
alpha masked), as in §7.103.

### The answers

- rung 0 `0x8000ff00` **and** rung 1 `0x7f807f` → **F5 TEST 3b PASSES.** Two quads, one offset, the
  overlap is the blend and not the last quad, with the composite carried across an arm boundary
  because the state is per-arm.
- rung 0 `0xffff00ff` → the state does **not** cross the boundary either, which contradicts b565 and
  has to be re-examined against it. Rung 1 is then refused rather than reported as a blend finding.
- rung 0 `0xa5a5a5a5` → draw 2 produced no fragments; the page was never sampled.
- rung 1 `0x8000ff00` → the page moved and the blend did not take — a frame finding, since b566
  measured the RB reading its destination.

### What this boot does not test

Whether the latch can be broken. That remains open and is now a *rendering-correctness* question
(texture format or swizzle changing mid-frame), not a blocker for the overlap composite.

## 7.106 — b578: F5 test 3b passes — the overlap is the blend, carried across an arm boundary

Image `out/b578-b1.img`, `sha256 26a94d12…`. Capture `/tmp/b578r2-live.log`, 1,114,367 B. Run 1 was
killed by hand at 4m22s (33,023 B, preserved as `/tmp/b578-live-run1.log`) and is not a result; the
run below is the second capture of the same image.

### The writer, before any colour is believed

| check | result |
|---|---|
| `b578 REGIONS` lines parsed | 60 |
| descriptor `0x4cc06880` recomputed field by field, `SWIZ_X = IDENTITY` | IDENTITY on **60/60** |
| odd arm slot 14 == page B `0x91b79000` | **59/59** |
| even arm slot 14 == page A `0x91b78000` | **60/60** |

The one line that does not carry a page is arm 2, whose value is `0x00000000` — its odd arm is arm 1,
and arm 1 runs the single-draw path, so there was no previous value to carry. That is the design, not
a miss; it is named here rather than folded into the denominator.

Transitions fired where the rungs put them: `FS SAMPLER` at arm draw 1, `OVERLAP ON` at 2,
`PAIR BLEND ON` at 62. The flip bind fired **once**, at arm draw 1 — b574's per-arm re-arm is gone
from this image, so the one-shot flag is no longer being asked to serve a second transition.

### The frame

Odd arms paint the whole box from page B: **112/112 frames read `0xffff00ff`**. That is the control,
and it holds on every frame in the capture that has a colour at all.

| rung | pairs | frames | left | right |
|---|---|---|---|---|
| 0 — no blend | 1–30 | 26 | `0x8000ff00` ×26 | `0xffff00ff` ×26 |
| 1 — blend | 31–60 | 28 | `0xbf7f807f` ×26, `0xffff00ff` ×2 | `0xffff00ff` ×28 |

**Rung 0 answers the latch question.** The left half is page A's green, and only draw 2's own mip table
named page A. The state crosses the arm boundary. b577's within-arm latch is therefore an **arm**
boundary and not a draw boundary — the same statement b565 made from the other direction.

**Rung 1 is F5 test 3b.** `0xbf7f807f` is the mix, computed per channel over the odd arm's magenta with
`src_alpha = 128/255`:

- `R = B = 255·(127/255) = 127 = 0x7f`
- `G = 255·(128/255) = 128 = 0x80`

Both terms are exact, so RGB cannot depend on the RB's rounding. The observed `0xbf` in the alpha byte
was expected to be unreadable and is not: `0.5·0x80 + 0.5·0xff = 191.5 → 0xbf` is the **same**
`SRC_ALPHA` factor applied to the alpha channel, which is what §7.83 read out of
`MRT0.BLEND_CONTROL = 0x27060706` — the same enum on both pairs. The comparison still masks alpha, but
the value corroborates b566's register read instead of being a loose end.

Two quads, one offset, and the overlap is the blend — not the last quad — with the composite carried
across an arm boundary because the texture state is captured once per arm.

### The frames that are not evidence, named

- **Damaged pairs — 8, 22, 38, 52, 68, 98.** One half has no colour (`0x00000000`), so neither the page
  nor the blend can be read from that pair. Four of them fall in rung 0 (hence 26 of 30), two in rung 1
  (hence 28 of 30). Excluded, and explicitly **not** a null about the part.
- **Magenta in rung 1 — arms 82, 112.** Left half `0xffff00ff`, i.e. draw 2 produced no fragments.
  These are counted and printed, and the rung's verdict is **count-based** (`26 mix, 0 raw green,
  2 magenta, 0 other`) rather than colour-only, because with the sentinel suppressed on the blend rung a
  lost draw 2 and a stale state leave the same colour. Rung 0 already excluded staleness, which is why
  the pair of rungs is read together and not on its own.
- **`0x40008000` on the left of arms 68 and 98** — green over **black**, i.e. the odd arm never drew.
  Both are already excluded as damaged pairs; recorded so the value is not mistaken for a blend result.

### The panel agrees

The user's own read of the device during the capture — "gray pink rectangles" — matches the surface
this verdict describes: the sentinel `0xa5a5a5a5` showing as gray where no draw landed, and page B's
magenta everywhere the odd arm painted. Per §7.50a the panel and the reader are separate witnesses, and
here they do not disagree.

### Two verdict defects, both fixed without re-flashing

1. Arm 2's `mipb0 = 0x00000000` was being counted as a page mismatch. It is now exempted **and named**
   with its reason, rather than the denominator being quietly widened.
2. Damaged pairs were folded into the control, which let a frame where neither draw landed count against
   a correct boot. They are now separated, with both halves printed.

Neither needed a re-flash: the capture already contained the answer, and both defects were in the
reading of it. That is the second boot in a row (§7.104) where the instrument, not the part, was wrong.

### What this closes, and what it does not

**Closed:** F5 test 3b. All three mechanisms are now measured on the device — geometry follows the
vertex data at a new address (§7.73), mip[0] selects the texel (§7.81), and the RB reads its
destination and blends (§7.83, §7.106). The composite across an arm boundary is the arithmetic, not
the last quad.

**Not closed:** the within-arm latch. It no longer blocks the overlap, but it is a rendering-correctness
question in its own right — a title screen that changes texture format or swizzle between draws inside
one frame will not see the change. The mechanism this port now relies on is "one texture state per
arm", and a frame that needs two is a frame this driver will draw wrong.

## 7.107 — b579 (pre-registered): F5 test 4, two names and one frame

### What is left of F5

F5 names four tests. Three are closed: geometry (b560), the texel (b565), the blend (b578). The fourth
is *two names in one commit and one frame carries two different results* — the only one that asks about
**program selection** rather than data, and the one whose mechanism F4b-2a left open. §7.19 says it
plainly: what is proved is the refusal by name and the selection logic; what is not is *that a program
placed by the name runs*.

b558 came close and does not close it. Its flip was the **vertex** stage, and its own readback
(`SP_FS_CTRL_REG0 0x05340412`, BUFFER) says the fragment stage never moved all boot. So the FS has
never been switched mid-run in a way that worked, and this port has been running one fragment program
since b396.

### The two names, and why these two

Both programs already exist and both colours are already measured — nothing here is a guess, which is
the rule that cost b560 a boot.

| program | length | what it reads | colour |
|---|---|---|---|
| `kIr3SamTex` | 10 dwords | TPL1, the texel at the UV | `0xffff00ff` — page B's (4,8) magenta (§7.81) |
| `kIr3FsProbe` | 10 dwords | constants only, no sampler | `0xffbfffff` |

`kIr3FsProbe` is `r0.x = 1.0, r0.y = 1.0, r0.z = c0.z, r0.w = c1.x`. With `kFsConst` c0 =
`(0.25, 0.5, 0.75, 1.0)` and c1.x = 1.0, and the measured mapping `r0.x -> B, r0.y -> G, r0.z -> R,
r0.w -> A`, that is `A = 0xff, R = 0xbf, G = 0xff, B = 0xff` = **`0xffbfffff`**. `c0.z = 0.75 -> 0xbf`
is not a fresh prediction either: b542 moved c0.z and read `0xbf` back.

The two colours differ in **both** the mechanism that produces them and the bytes that are compared, so
a half that changes colour can only have changed because the *program* changed. The texture page, the
slot, the descriptor and the geometry stay fixed for the whole boot.

### The frame

Blend is **off** for this boot: F5 test 4 is about names, not compositing, and a blend would turn two
colours into a third and make the comparison a computation instead of an identity. Each arm constructs
its own half and touches nothing else, so neither arm can erase the other's result.

| arm | pre-fill | program | draw | predicted |
|---|---|---|---|---|
| odd | `x >= 32` | `kIr3SamTex` | `x >= 32` | `0xffff00ff` |
| even | `x < 32` | `kIr3FsProbe` | `x < 32` | `0xffbfffff` |

One frame therefore carries `0xffbfffff` on the left and `0xffff00ff` on the right. The pre-fill is
still there, for the reason b578 established: without it, "the draw produced no fragments" and "the
program did not change" are the same colour. Here it is the sentinel `0xa5a5a5a5`, and it gives a third
state for free.

### The mechanism, and what makes it different from b574's failure

b574 re-armed the bind before every arm and moved nothing — because it was re-arming the **texture**
state, which is latched for the arm. The program is a different object: it lives at an address the bind
declares, and b558 measured that write-page + flush + re-arm + draw *does* change which program the
vertex stage executes.

So the arm tick does what the b558 flip does, once per arm, with a **counter** and not a flag: a
one-shot flag cannot serve two transitions (§7.70's b563), and this boot needs 60 of them. The
instrument must count the re-arms and compare the address the bind declares against the address the
program was written to — the b562 rule, which b577's writer check also used.

### The answers

- left `0xffbfffff` **and** right `0xffff00ff` → **F5 test 4 PASSES**, on the half it can be asked
  here. The name selects, per arm, and one frame carries two results from two programs.
- left = right = `0xffff00ff` → the FS program does not change across the arm boundary. That
  contradicts nothing measured, and it would make the fragment program one-per-boot: a real constraint,
  and the reason the F4b-2a question stayed open for so long.
- left = right = `0xffbfffff` → both halves ran the probe. Either the odd arm drew after its program was
  replaced, or the write reaches a page both arms read. Not a selection finding.
- left `0xa5a5a5a5` → draw 2 produced no fragments; the program was never executed.

### What this boot does not test, stated before the flash

**"One commit."** This port's submission is structurally one draw: `op2_c3_sysmem_stream_d` takes a
single index count and a single target, and `drawInto()` kicks and fences per call. So a frame here is
two arms, two submissions, and this boot proves *two names, one frame, two results* — not two draws
inside one ring submission. That half needs the stream builder to emit two draws, which is a
restructuring rather than a rung, and it is a **performance** property, not a correctness one: a
compositor that draws each layer in its own submission is slower and still right.

The per-arm latch from §7.106 is not tested either, and is now the constraint that matters most: this
port can change the texture state between arms and not within one, so a frame needing two texture
states is two arms by construction.

### The instrument, proved before the flash

Image `out/b579-b1.img`, `sha256 58fa8f81b477a709…`. The change is small on purpose: b578's arm
machine already alternates the pre-fill and the draw per arm, so this boot varies **one thing** — the
40 bytes of program on the FS's own page — and pins everything else. `gOP2TexB` is forced true on both
arms, so the page, the slot and the descriptor are constants of the boot; `gOP2BlendOn` is forced false,
so no third colour can appear. `gOP2BlendSaid` is deleted with the rung it announced, because a
one-shot with no writer is not a mechanism (§7.70).

The transition is a **state variable compared against the arm's want** (`gOP2C3Prog`), not a flag: b563's
rule. A program already in the page is not rewritten; a change always re-arms the bind and counts itself.

Proved both ways before anything was flashed:

- preflight on `b579-b1.img` → passes, naming every required string; on `b578-b1.img` → **refused** on
  four counts (missing `b579 PROG`, still carrying `b578 REGIONS`, `b578 PAIR BLEND ON`, `mipb0`).
- the verdict on six fixtures, one per branch: pass → `F5 TEST 4 PASSES`; no swap → *the program does
  not change across the boundary*; both halves the probe → *both halves ran the probe*; left half the
  sentinel → *draw 2 produced no fragments*; a broken control rung → **the probe rung is refused
  rather than reported**; a damaged pair → excluded and named.
- the verdict on the real `b578` capture → `NO REGIONS line parsed ... NO VERDICT`.

Waiting on fastboot. Capture 720 s.

## 7.108 — b579: F5 test 4 passes — the name selects the fragment program

Image `out/b579-b1.img` `sha256 58fa8f81…`. Capture `/tmp/b579-live.log`, 1,267,967 B, the full 720 s
with one `##### SESSION` marker. The console did **not** go silent this boot — the intermittent fault
of §7.70 did not recur, as in b565/b566/b578.

### The writer, before any colour is believed

| check | result |
|---|---|
| `b579 REGIONS` lines parsed | 60 |
| descriptor `0x4cc06880` recomputed, `SWIZ_X = IDENTITY` | IDENTITY on **60/60** |
| `b579 PROG` writes | **59**, first at arm draw 62, last at 120 |
| `b558 FLIP BIND` | **60** — the boot's own at arm 1, then one per write |

59 writes for 59 arms (62–120) is the design: the even arm asks for the probe and the odd arm asks for
the sampler back, so the program alternates every arm and a write is never skipped. The bind count
tracks the write count, which is the check §7.70 demanded — a single bind serving 59 transitions would
have been b563's defect again.

### The frame

| rung | frames | left | right |
|---|---|---|---|
| 0 — no swap, arms 2–60 | 26 | `0xffff00ff` ×26 | `0xffff00ff` ×26 |
| 1 — swap, arms 62–120 | 28 | `0xffbfffff` ×26, `0x0000ffff` ×2 | `0xffff00ff` ×28 |

**Rung 0 holds.** Both arms sampled page B, so `0xffff00ff` on the left is a reachable value and the
probe's colour is not an absence — the control rung is why rung 1 can be read at all.

**Rung 1 is F5 test 4.** 26 of 28 frames carry `0xffbfffff` on the left and `0xffff00ff` on the right:
one frame, two halves, two programs, the same page, the same slot, the same descriptor, the same
geometry. `0xffbfffff` is the probe's prediction to the byte — `r0 = (1.0, 1.0, c0.z, c1.x)` with
`kFsConst` c0.z = 0.75 and c1.x = 1.0, read as `A=ff R=bf G=ff B=ff`. **The name selects the fragment
program, and the selection survives to the pixels.**

This closes the question §7.19 left open. It is the first time in this port that the fragment stage has
been switched mid-run in a way that worked: b558's flip was the vertex stage, and its own readback said
the FS never moved.

### `0x0000ffff` on arms 82 and 112 — named, not folded in

Two frames read `0x0000ffff` on the left. That is not noise and not "other": it is the **probe with
`c0.z = 0` and `c1.x = 0`** — `(1, 1, 0, 0)` = `A=00 R=00 G=ff B=ff`, which is exactly `kFsConstZero`'s
own output as measured in §7.16. The probe is the only program in this boot that reads the constant
file, so a zero constant block is invisible to the sampler and shows up only here.

**Two causes produce that dword and this frame cannot separate them:**

1. the constant block read as zero, or
2. the program's last two instructions not landing, leaving `r0.z`/`r0.w` at zero.

They are excluded from the program verdict with both named, and they are **not** a null about the name:
the program those frames ran was the probe — the probe's own two immediate moves are what made the
frame readable at all. Deciding between the two causes needs an instrument that reads the constant block
back, which this boot does not carry.

### The anomalous arms are the same eight in two different boots

| boot | arms with a damaged half | arms with a third colour |
|---|---|---|
| b578 | 8, 22, 38, 52, 68, 98 | 82, 112 |
| b579 | 8, 22, 38, 52, 68, 98 | 82, 112 |

Two different images, two different variables, the **same eight arms**. 68 and 98 also reproduce
b578's symptom exactly — right half `0x00000000`, the odd arm never drew. The two families are
`{8, 38, 68, 98}` and `{22, 52, 82, 112}`, each with period **30** arms and offset by 14.

So this is a property of the arm sweep and not of either boot's change, and it is **open**: the
sweep's period of 30 is the one number that should drive the next instrument. It is not attributed here,
because two boots that vary different things and show the same arms is a correlation, not a cause.

### Three verdict defects, all fixed without re-flashing

1. The first pass read `0x0000ffff` as "the write and the bind are not in step" — a **guess** dressed as
   a finding, when the value is a specific dword with a prior measurement behind it. Replaced by the two
   named candidates above.
2. An "odd arms 0/0 read 0xffff00ff" line counted rows that cannot exist: `REGIONS` prints only on the
   pair arm. A check with zero samples reads like a pass, so it now says where the odd arm's colour
   actually is — the right half.
3. `n_other` still counted the zero-constant frames after they were named, printing `2 zero, 2 other`
   for the same two frames.

All three were in the reading of a capture that already contained the answer. That is the third boot in
a row — §7.104, §7.106, here — where the instrument, not the part, was what needed fixing.

### Where F5 stands

All four tests are now answered on the device:

| test | boot | answer |
|---|---|---|
| change one vertex | b560 §7.73 | geometry follows the vertex data at a new address |
| change one texel | b565 §7.81 | the colour names the texel; the sampler takes the higher index at a boundary |
| overlap two quads | b578 §7.106 | the overlap is the blend, computed per channel |
| two names, one frame | b579 §7.108 | the name selects the fragment program |

The fourth is answered on the half this port can ask. **"One commit" is still not tested**: the
submission is structurally one draw — `op2_c3_sysmem_stream_d` takes a single index count and a single
target — so a frame here is two arms and two submissions. That needs the stream builder to emit two
draws, which is a restructuring, and it is a performance property rather than a correctness one.

**Still open, and now the largest thing on the board:** the per-arm texture latch (§7.106) and the
period-30 anomaly above. Both are rendering-correctness questions, and both are the kind that a
compositor will meet on its first frame with two layers.

## 7.109 — b580 (pre-registered): where the eight anomalous arms sit in the ring

### What two boots agree on

b578 and b579 vary different things — the texture page, then the program — and both have exactly eight
anomalous arms: **8, 22, 38, 52, 68, 98** with a damaged half, and **82, 112** with a third colour.
68 and 98 also reproduce the same symptom to the half: the odd arm's draw is simply absent.

The gaps are 14, 16, 14, 16, 14, 16, 14. That is not a period of 30 arms with jitter; it is a period of
about **30 draws**, because each arm is two submissions and only the pair arm prints a colour. A clock
of 30 draws is not a number either boot's change could produce — neither the page nor the program has
anything to do with how many draws have been issued.

### The wrap is already excluded, by arithmetic rather than by argument

The capture wraps at **draw 97** and **draw 177** — a period of 80 draws, not 30. The ring is
`A306_RB_CP_DWORDS` = `1 << (13 + 1)` = 16,384 dwords, and a stream is ~200 dwords, which is the same
~80. So the anomaly is not the ring's own period.

What is **not** excluded is *where in the ring* each draw begins. A draw that starts near the end of the
buffer, or whose append raced a wrap, is a different draw from one that starts at 0 — and nothing in
either record says which of the eight arms those were. Excluding it by arithmetic is not the same as
excluding it by measurement, which is the distinction §7.70 paid for.

### What b580 changes: nothing, except one line

No mechanism, no colour, no geometry. b579's configuration is kept **exactly** — the program swap, the
pinned page, the blend off — so the eight arms should reappear and the only new information is their
position. One line per **arm**:

```
b580 ARM arm %u pair %u seq %u start %u w %u need %u wrap %u landed %u wp %u->%u rp %u
```

`start` is where the draw's stream began in the 16,384-dword ring, `w` how long it was, `wrap` whether
the append padded past the end, `landed` the fences the submission retired, and `wp0 -> wp1` / `rp` the
pointers the append saw. `arm` and `seq` are both printed because they are two different clocks: the
sweep's and the machine's.

It is a line of its own, not a field on `REGIONS`, for the reason b578 already met: `REGIONS` carries
eight fields, IOLog cuts at about 250 characters, and a field that falls off the end is a field the
verdict silently reads as absent.

**Per arm and not per pair.** The two arms of a pair are two submissions, and the anomaly has appeared
in each of them in a different boot — 68/98 lost the *odd* arm's draw, 82/112 lost the *even* arm's
constant block. A line that printed only the pair would read one side and claim two.

### The answers

| anomalous arms | normal arms | verdict |
|---|---|---|
| `landed < 4` | `landed == 4` | the submission itself did not complete; the colour is downstream of that |
| `start + w > 16384` | inside | the anomaly is the end of the ring, and the next boot is about the wrap and the pad |
| `wrap != 0` | 0 | the anomaly is the wrap |
| inside the normal range of starts, `landed == 4`, no wrap | — | **the ring is excluded**, and the next instrument goes upstream: the vertex buffer, the constant page and the texture tables are the three things an arm writes that its own draw reads |
| no anomalous arm at all | all | **the anomaly did not reproduce** — which would make it variable-dependent after all, and is a result, not an empty one |
| mixed | mixed | no verdict, and said so: a mixed answer is the absence of a finding |

### The instrument, proved before the flash

Image `out/b580-b1.img`, `sha256 ed56914f06f0e191…`.

- preflight on `b580-b1.img` → passes; on `b579-b1.img` → **refused**, missing `b580 ARM`.
- the verdict on five fixtures, one per branch: ring normal → *the ring is excluded*; `landed < 4` on the
  eight → *the fences failed*; `wrap != 0` on the eight → *the arms that wrapped*; streams past the end
  → *the end of the ring*; no anomalous arm → *the anomaly did not reproduce*.
- the verdict on the real `b579` capture → `NO b580 ARM line parsed ... NOT a null about the ring`.

Two fixture defects were found and fixed in the process, both in the fixtures rather than the verdict:
the first emitted a `REGIONS` line for the **odd** arm, which the real boot never prints, so 30 odd arms
classified as "still sampling"; and the first set of ring fixtures changed the ring but not the colour,
so there was no anomalous arm to look up. A fixture has to reproduce the capture's *shape* as well as
its strings.

Waiting on fastboot. Capture 720 s.

## 7.110 — b580: the ring is excluded, by measurement and not by arithmetic

Image `out/b580-b1.img` `sha256 ed56914f…`. Capture `/tmp/b580-live.log`, 1,317,119 B, the full 720 s,
one `##### SESSION` marker. The console did not go silent again.

### The writer, and one line that is absent by construction

| check | result |
|---|---|
| `REGIONS` lines | 60 |
| descriptor recomputed, `SWIZ_X = IDENTITY` | **60/60** |
| `PROG` writes | 59 (first 62, last 120) |
| `FLIP BIND` | 60 |
| `b580 ARM` lines | **119** |

119 is right and must not be read as a lost line: the ARM line lives inside the pair block, and **arm 1
is the boot's own first arm**, which runs the single-draw path before `OVERLAP ON` fires at arm 2. So
arm 1 is the one arm that cannot print it. Named here rather than left to look like a gap.

### The anomaly reproduced, arm for arm

Same eight arms, same two symptoms, a third image with a third variable:

| arms | symptom | b578 | b579 | b580 |
|---|---|---|---|---|
| 8, 38, 68, 98 | right half blank — the **odd** arm's draw is absent | yes | yes | **yes** |
| 22, 52, 82, 112 | left half blank — the **even** arm's draw is absent | yes | yes | **yes** |

In rung 1 the second family reads `0x0000ffff` instead of blank, for the reason §7.108 gives: the even
arm's probe ran, and read a zero constant block.

### The ring is excluded — and this time by measurement

§7.109 excluded the wrap *by arithmetic*: wraps at ~80 draws, anomaly at ~30, so they cannot be the
same clock. Arithmetic is not measurement, and the record said so. b580 makes it a measurement, because
**two normal arms actually wrapped and were correct**:

| arm | seq | start | wrap | landed | left | right |
|---|---|---|---|---|---|---|
| 48 | 98 | 0 | **1** | 4 | `0xffff00ff` | `0xffff00ff` |
| 88 | 178 | 0 | **1** | 4 | `0xffbfffff` | `0xffff00ff` |

Both are exactly what their rung predicts. A wrap, a pad, and a read pointer at 0 are therefore
demonstrably harmless — the first time this port has shown that rather than argued it.

Against that, all eight anomalous arms:

| arm | seq | start | w | wrap | landed | start+w |
|---|---|---|---|---|---|---|
| 8 | 18 | 2739 | 172 | 0 | 4 | 2911 |
| 22 | 46 | 7192 | 155 | 0 | 4 | 7347 |
| 38 | 78 | 12299 | 172 | 0 | 4 | 12471 |
| 52 | 106 | 1248 | 155 | 0 | 4 | 1403 |
| 68 | 138 | 7062 | 172 | 0 | 4 | 7234 |
| 82 | 166 | 12929 | 155 | 0 | 4 | 13084 |
| 98 | 198 | 4154 | 172 | 0 | 4 | 4326 |
| 112 | 226 | 10021 | 155 | 0 | 4 | 10176 |

None wrapped, every one retired four fences, none ran past 16,384, and their starts (1,248–12,929) sit
**inside** the normal arms' range (0–14,884) rather than beyond it. Counted both ways: `landed < 4` is
0/8 anomalous against 0/52 normal; `wrap != 0` is 0/8 anomalous against **2/52 normal**. The one ring
signature that occurs at all occurs only on correct frames.

**Verdict: the draw arrived, the submission completed, and the frame is wrong anyway.** The ring is not
the cause, and neither is the submission.

### The number is sharper than §7.109 had it

§7.109 said "period ~30 draws, because each arm is two submissions". The `seq` field now says it
exactly, and the answer is better than that:

| family | seq values | gaps |
|---|---|---|
| A — the odd arm's draw vanishes | 18, 78, 138, 198 | **60, 60, 60** |
| B — the even arm's draw vanishes | 46, 106, 166, 226 | **60, 60, 60** |

Not one clock of 30 with jitter — **two clocks of exactly 60 submissions each, offset by 28**. 60
submissions is 30 arms is 15 frames. Eight failures in 242 submissions is 1 in 30, which is why the
coarse reading said 30; the `seq` column separates it into two causes that each fire every sixtieth
submission.

> **CORRECTED by §7.112.** This paragraph is wrong, and b581 measured why. There is **one clock of
> exactly 30 submissions**, with no jitter: the suspect arms are 7, 22, 37, 52, 67, 82, 97, 112 — gaps of
> 15, 15, 15, 15, 15, 15, 15 — and `seq == 2*arm + 2` for all eight. The 14/16 alternation and the
> apparent 28 offset came from counting the arms that **print a colour** (`REGIONS` runs on the pair arm)
> instead of the arm whose **draw is missing**, which is `arm - 1` whenever the right half is blank. The
> +1/+0 alternation is the whole of it. Read §7.112, not this paragraph, for the period.
>
> **CORRECTED AGAIN by §7.116, and the second correction is the larger one.** There is no period and no
> anomaly: the eight arms are **slot 6 of the userspace sweep**, whose constant block is the zero block at
> page+128 and whose label in `kArm[6]` is `"CONST@128    predict BLACK"`. The 30 is `kWhere`'s sixteen
> slots minus the guard, times two submissions a frame. §7.110's ring exclusion stands — and its
> population was a control.

Nothing in this port has a period of 60 submissions, 30 arms or 15 frames: `gOP2ArmN` and
`gOP2DrawSeq` are plain incrementing counters with no modulo, the plugin has no periodic logic, and the
only periodic machinery in the driver is the ring itself, now excluded. So the period belongs to
something this port does not count — which is why the next instrument must count **time** as well as
draws.

### What the next instrument has to discriminate

Two readings fit a period of 60 submissions and nothing in the code has that period:

1. **A wall-clock event.** The sweep is slow enough that 15 frames is a fixed interval, and something
   fires on a timer — a power or clock event, a watchdog, another thread touching the GPU. This
   predicts the anomalous submissions sit at a near-constant interval in microseconds, and that the
   interval stays constant even if the draw rate changes.
2. **A GPU-internal period.** Something in the CP or the caches cycles on a count of submissions this
   port cannot see. This predicts the anomalous submissions sit at a near-constant interval in
   *draws* and drift in time when the draw rate changes.

The instrument is one line's worth of change: the `us` since the previous submission, the duration of
that submission's own fence wait, and the fence value it used. If the eight sit at a constant `us` and a
drifting `seq`, it is (1); if the reverse, it is (2). Both answers send the next boot somewhere
different, which is the test of whether an instrument is worth a boot.

### What this boot did not do

It did not look upstream. §7.109 promised that a clean ring would send the search to the vertex buffer,
the constant page and the texture tables — the three things an arm writes that its own draw reads — and
that is where it now goes. It also did not ask the panel: the user's "gray pink rectangles" is a reading
of b578, and §7.50a's rule that the panel and the reader are separate witnesses means b579 and b580
have one witness each, not two.

## 7.111 — b581 (pre-registered): when, as well as which

### What is left after b580

The ring is out. What remains is one number with no owner: **two clocks of exactly 60 submissions, offset
28**, and nothing in this port counts in sixties. `gOP2ArmN` and `gOP2DrawSeq` are plain incrementing
counters, the plugin has no periodic logic, and the only periodic machinery in the driver was the ring,
which §7.110 excluded by measurement.

So the period belongs to something this port does not count, and there are two candidates: a **wall
clock** (a timer, a power or clock event, a watchdog, another thread touching the GPU) or a
**GPU-internal count** (something in the CP or the caches that cycles on a submission count this port
cannot see).

### What b581 changes: nothing that draws

No mechanism, no colour, no geometry, no state. b580's configuration is kept exactly, so the same eight
arms should reappear a fourth time and the only new information is **time**. Three fields, on a line of
their own:

```
b581 T arm %u pair %u seq %u gap %u us dur %u us fv 0x%08x subs %u
```

| field | what it measures | why it can discriminate |
|---|---|---|
| `dur` | the longest fence wait inside the arm, from `t0` immediately before `op2_c3_sysmem_run()` to `t1` after the retry loop | if a wall-clock event interferes with a submission it should **stall** it; a count-based state loss should leave the submission's own duration untouched |
| `subs` | how many `drawInto()` submissions the arm made | a draw that never reached the ring is not a draw that landed, and `landed 4` cannot tell those apart |
| `gap` | wall time from the previous arm's line to this one's | the periodicity record: it says what 60 submissions costs in microseconds, and whether that cost is steady |

`dur` is the **max** over the arm's submissions, not the last, because the pair arm draws twice and a
stall in the earlier draw would be hidden by the later one. `subs` and `dur` are zeroed at the arm tick
rather than at the line, because b580's line prints *after* the arm's draws and arm 1 never prints at
all — zeroing at the line would have counted arm 1's work against arm 2.

The line is separate from b580's for the reason §7.109 already paid for: b580's line is about 200
characters, IOLog cuts near 250, and a field that falls off the end is a field the verdict reads as
absent.

### The answers, and one this boot cannot give

- **anomalous `dur` far above the normal `dur`** → the submission stalled, so something outside the draw
  interfered. That is the wall-clock reading, and the next boot is about what fires.
- **anomalous `dur` indistinguishable from normal** → nothing stalled. The state was already wrong when
  the draw ran, which is a count-based loss and points at the state the draw reads, not at time.
- **anomalous `subs` below the arm's usual count** → a draw never happened, and the colour is downstream
  of a missing submission rather than of a bad one.
- **everything normal** → no verdict. The eight arms are anomalous and their timing is not, which is a
  real result and excludes the whole timing family.

**What one boot at one speed cannot settle, stated before the flash:** if the sweep is deterministic then
the eight anomalies are 60 submissions apart whether the cause is time or count, so their `gap` values
will look steady either way. `gap` therefore cannot decide this on its own. The discriminator that works
inside one boot is `dur` — a stall is a wall-clock signature and no count-based loss produces one. If
`dur` comes back flat, the honest next step is a **second boot at a different draw rate** (an `IODelay`
per arm): a wall-clock period moves in `seq` when the rate changes, a count period does not. That boot is
not this one, and b581 exists to say whether it is needed.

### The instrument, proved before the flash

Image `out/b581-b1.img`. No mechanism is touched, so the preflight and the fixture checks are the same
two-direction test as every boot since §7.107:

- preflight on `b581-b1.img` → passes, naming `b581 T`; on `b580-b1.img` → **refused**, which is the
  check that the flash is the image that was just built.
- the verdict on fixtures for each branch above, and on the real b580 capture → refused, because it has
  no `b581 T` line.

## 7.112 — b581: the period is exactly 30 submissions, and it is a COUNT, not a clock

> **CORRECTED by §7.116.** The number is right and the cause is wrong. The period is 30 submissions
> because a sweep pass is **15 draws** — `kWhere` has sixteen slots and slot 14 is refused by name — and
> a frame is two submissions: 15 × 2 = 30, eight passes = 120 arms. It is a count of something written
> down in userspace, not a property of the machine. Everything below about *how* the eight were located
> (the reporter sits one arm from the arm whose draw is missing) is correct and is what made the
> arithmetic legible at all. Read "the period is the machine's" as "the period is `kWhere`'s".

Image `out/b581-b1.img` `sha256 16bdd115…`. Capture `/tmp/b581-live.log`, 1,155,327 B, one
`##### SESSION` marker, **all 119 arm lines, 119 timing lines and 60 frames present**.

The capture window was cut short: the runner was killed at 730 s and the log's last display line reads
`no swap for 524 s`, so this is a **524 s window, not the 720 s it asked for**. That does not touch the
result — the sweep completes inside the first 90 s and every arm and frame is in the capture — but it is
stated rather than glossed, because "the capture ran its window" is a claim §7.70 already paid for.
Health: `abort() 56`, `OP2 panic 0`, `a refusal 0`. The writer checks hold: `REGIONS 60`, descriptor
`IDENTITY 60/60`, `PROG 59`, `FLIP BIND 60`.

### The correction, first, because it is the important part

**§7.110's "two clocks of exactly 60 submissions, offset 28" is wrong, and b581 shows why.** The period
is **one clock of exactly 30 submissions** with no jitter at all.

| | §7.110 (b580) | §7.112 (b581) |
|---|---|---|
| arms named | 8, 22, 38, 52, 68, 82, 98, 112 | **7, 22, 37, 52, 67, 82, 97, 112** |
| gaps | 14, 16, 14, 16, 14, 16, 14 | **15, 15, 15, 15, 15, 15, 15** |
| seq | 18, 46, 78, 106, 138, 166, 198, 226 | **16, 46, 76, 106, 136, 166, 196, 226** |
| seq gaps | 28, 32, 28, 32, 28, 32, 28 | **30, 30, 30, 30, 30, 30, 30** |

The difference is not noise, it is **which arm was being named**. `REGIONS` prints only on the pair arm,
so b580's verdict counted the arms that *report* a colour. But a right-half blank is the **odd** arm's
draw missing — the reporting arm is innocent, and the suspect is `arm - 1`. Naming the reporting arm
gives `suspect + 1` for the odd family and `suspect + 0` for the even one, and that +1/+0 alternation is
exactly the 14/16 gap and the apparent 28 offset.

b581's verdict times the **suspect** arm, and the alternation disappears: 15, 15, 15, 15, 15, 15, 15, and
`seq == 2*arm + 2` exactly for all eight. **One cause, every thirtieth submission, no jitter.**

This is the project's costliest rule landing on its own record: *a measurement of the writer is not one
of the reader.* §7.110 measured the arm that spoke. §7.112 measures the arm that failed.

### Time or count: count

| | n | median | min | max | spread |
|---|---|---|---|---|---|
| baseline `gap` | 110 | 42,214 µs | 21,393 | 96,484 | 4.5× |
| suspect `gap` | 8 | **41,831 µs** | 26,475 | 98,419 | **3.7×** |

The suspects' wall-clock spacing is **indistinguishable from the baseline's** — same median to within 1%,
and if anything *less* variable. A timer firing at a fixed interval would put them at a near-constant
`gap` while their `seq` drifted. They do the opposite: constant `seq` to the submission, `gap` scattered
across 26–98 ms like every other arm.

**So the period is in submissions, not in wall time.** The wall-clock family is excluded — power
collapse, a watchdog, another thread, a refresh — and the search stays inside the GPU and the state the
draw reads.

### What the duration cannot say, and why it is reported anyway

| | n | median | min | max | spread |
|---|---|---|---|---|---|
| baseline `dur` | 110 | 9,132 µs | 672 | 66,238 | **98.6×** |
| suspect `dur` | 8 | **6,951 µs** | 2,495 | 68,993 | 27.7× |

The suspects are **not slower** — their median is below the baseline's, and their maximum is inside the
baseline's range. There is no evidence of a stall.

But the honest statement is narrower than "no stall": the baseline itself spans 672–66,238 µs, a 98-fold
spread, so this instrument cannot exclude a stall finer than that. The verdict printed **NO VERDICT** on
`dur` for exactly this reason, and that is the right answer — a comparison whose control is 98× wide has
no power. `dur` was built to answer "did something hold the submission", and the answer is *nothing
measurable did*.

`subs` is the other half: **2 on every one of the 119 arms**, the failing ones included. The draw was
submitted on every arm. There is no missing submission to explain any colour.

### What b581 settles and what it hands on

Settled:

- the period is **30 submissions exactly**, one cause, no jitter;
- it is a **count**, not a clock — the wall-clock family is excluded by measurement;
- the failing arms **were submitted** (2 submissions each) and **did not stall** beyond the noise floor;
- the fault alternates between the odd and even arm of the pair, which is what a 30-submission period
  looks like when an arm is two submissions.

Handed on: something cycles every thirtieth submission and makes one arm's draw produce nothing. Thirty
submissions is about 4,800 dwords of stream, which is not the ring (16,384) and not any counter this port
keeps. The next instrument should stop asking *when* and start asking **what the draw read** — the
pre-registration's upstream list, the vertex buffer, the constant page and the texture tables.

The cheapest version of that question is already available: **the probe names its constants.** b579
proved `kIr3FsProbe` renders `0xffbfffff` from `c0.z = 0.75`, and b542 proved a moved `c0.z` is read back.
So an arm-dependent value in `c0.z` makes the frame report *which arm's constant block the GPU actually
used*. If the anomalous arm draws with a previous arm's constant, the colour names that arm and the
mechanism is stale state with a measurable distance — 30 submissions back, or one.

## 7.113 — b582 (pre-registered): the frame names its own arm

### What b581 left

The anomaly is a **count of exactly 30 submissions**, with no jitter, and it is not a clock. The draw was
submitted (`subs 2` on every arm) and did not stall beyond a noise floor 98× wide. So the question is no
longer *when* — it is **what the draw read**.

b581 could not answer that because it only ever measured the *submission*. b582 measures the *input*.

### The instrument: put the arm number in the red channel

`kIr3FsProbe` computes `r0 = (1.0, 1.0, c0.z, c1.x)`, and b542 established `r0.z -> R` by moving `c0.z`
and reading `0xbf` back. So **`c0.z` is a red byte**. Store the arm number there and the surface reports
which arm's constant block the GPU actually used:

| red byte | meaning |
|---|---|
| the arm's own number | the draw read its own constant block |
| a **different** number | stale state — and the number *is* the distance |
| `0xa5` (the whole dword `0xa5a5a5a5`) | the draw never happened; that is the pre-fill |

Every half of every frame therefore resolves to one of three states instead of "wrong", which is the
difference between a mechanism and an absence.

### The encoding, and why it is built by hand

`c0.z` is a float and this kext cannot compute one — the kernel runs with FP/SIMD disabled, which the
port has recorded since b559. So `op2_b582_arm_const()` builds the IEEE754 bits with integer arithmetic:
`x = m / 512`, `m = ceil(arm * 512 / 255)`.

That is not a convenience, it is the design. `m` is chosen so `x * 255` lands in `[arm, arm + 0.5)`, so the
red byte is `arm` **whether the RB truncates or rounds** the unorm8 conversion — a mode this port has
never established, and one that would otherwise put every reading off by one and turn a stale-state
finding into a rounding artifact. Checked on the host for all 121 arms before the build: 0 failures.

### The frame

| arm | pre-fill | program | draws | predicts |
|---|---|---|---|---|
| odd | whole box | `kIr3FsProbe` | right half | right = `0xff<odd>ffff` |
| even | left 32 | `kIr3FsProbe` | left half | left = `0xff<even>ffff` |

The odd arm runs first and fills the whole box with the sentinel; the even arm then fills only the left
32 and draws it. So a missing odd draw leaves the **right** half sentinel and a missing even draw leaves
the **left** half sentinel — the pre-fill is what makes "missing" a distinct colour rather than a
guess (b578's lesson, kept).

Everything else is pinned: page B on both arms, blend off, and **the program is the probe on both arms**,
so the program cannot be the variable (b579 measured that one). `c0.z` is the only thing that moves.

### The answers

- **both halves name their own arm on every frame** → the constant block is read correctly on all 120
  arms, and the anomaly is *not* in the constants. The next boot moves to the vertex buffer.
- **a half shows `0xa5a5a5a5`** → that arm's draw produced no fragments at all, and the constant block was
  never read. The anomaly is a lost draw, not a stale read.
- **a half names a different arm `k`** → stale constants, with the distance `expected - k` measurable. If
  `k` is consistently 30 back, the mechanism is named: the draw reads a constant block that is thirty
  submissions old, and the next boot is about what advances that pointer.
- **every frame's red byte is off by the same amount** → that is the conversion mode, not staleness, and
  the verdict must subtract it before judging any arm. An offset shared by all 119 arms is a property of
  the hardware; an offset shared by eight is a property of the fault.

### What this boot does not settle, said before the flash

The constant block is **one of three** inputs the draw reads; the vertex buffer and the texture tables are
the others. A clean read here excludes only the constants. It is still the right first probe because it is
the only one of the three that can be made to *speak* — geometry cannot name an arm, and the texture path
is the one the per-arm latch already proved unreliable.

It also cannot say *why* a stale block would be read. It can only say whether it is read, and from how far
back, which is what the next instrument needs in order to aim.

### The instrument, proved before the flash

Image `out/b582-b1.img`, `sha256 10d94ed7…`. Build exit 0, and no warning names the new code — the unused
functions the compiler lists are all pre-existing.

**The encoder was checked on the host before the kernel was built**: all 121 arms 0..120 decode to
`x * 255` in `[arm, arm + 0.5)`, so the red byte is `arm` under truncation *and* under rounding, 0
failures. That check is the whole reason the encoding is `ceil(arm*512/255)/512` rather than `arm/255`.

- preflight on `b582-b1.img` → passes, naming `b582 C`; on `b581-b1.img` → **refused**, missing
  `b582 C arm`, which is the check that the flash is the image just built.
- the verdict on five fixtures, one per branch: all-own → *every half names its own arm*; sentinel halves
  on the eight → *a lost draw*; halves naming `arm-30` → *stale constants, 30 behind*; **every** half off
  by one → the offset is measured as −1, named as the unorm8 mode, and the verdict still says *own*;
  mixed → *no verdict, reported as such*.
- the real `b581` capture → **refused**, and this one mattered: a b581 log *does* carry `REGIONS` lines, so
  without the `b582 C` gate the verdict would have judged colours that were never arm-encoded and called
  every one of them "names some other arm". The gate is the b565 rule applied forward.

One defect was found by the fixtures and fixed before the flash, and it is the same class as §7.112's:
the first verdict read capture group 7 as the right half's colour, but group 7 is the **label** `32` — so
`right` held 32 and every right half read as stale. A regex group is not a field, and a fixture that only
checked "did it print a verdict" would have passed it.

**Not flashed.** The device left fastboot during the build — it is on the serial console printing timer
ticks, so it booted rather than sitting in the bootloader. The image is built and proved; it waits.

## 7.114 — b582: the state the draw reads is ZERO, not stale

> **CORRECTED by §7.116.** The measurement is exact and the cause is wrong. `0x0000ffff` is not a load
> that failed to take effect: it is the **zero constant block read correctly**, on exactly the eight arms
> whose `where` is 6 — slot 6 of the userspace sweep, `"CONST@128    predict BLACK"`. `kFsConstZero` has
> `c0.z = 0` and `c1.x = 0`, so the probe predicts `0x0000ffff` there to the byte. b582's instrument was
> right and its baseline was the other block's. The `0`-sentinel count and the arm-naming method below
> both stand, and the method is what closed the thread in the end.

Image `out/b582-b1.img` `sha256 10d94ed7…`. Capture `/tmp/b582-live.log`, 1,017,041 B, one
`##### SESSION` marker, the full 720 s. `abort() 46`, `OP2 panic 0`, no refusal. Writer: **120 `C` lines,
60 `REGIONS`, 119 `ARM` lines, and exactly ONE `PROG` write** — the program is written once at arm 2 and
never again, so it cannot be this boot's variable.

### The answer, and it is not the one the pre-registration guessed

| outcome | predicted | measured |
|---|---|---|
| a half names its own arm | 120/120 if the constants are fine | **111/120** |
| a half is the sentinel `0xa5a5a5a5` | a lost draw | **0** |
| a half names a *different* arm | stale, distance measurable | **0** |
| a half is **`0x0000ffff`** | *not predicted* | **9** |

Nine halves — one per bad arm plus arm 2's exemption — are `0x0000ffff`, and that dword is a state this
boot did not anticipate. It is the probe **with `c0.z = 0` and `c1.x = 0`**:

| channel | value | where it comes from |
|---|---|---|
| G, B | `0xff` | `r0.x` and `r0.y` are **immediates** in `kIr3FsProbe` |
| R | `0x00` | `r0.z = c0.z` |
| A | `0x00` | `r0.w = c1.x` |

**G and B being `0xff` is the proof the program ran.** The fragment stage executed, and the two constants
it reads both came back **zero**. No arm has `R = 0` (they start at 1), so this dword cannot be a stale
arm name — it is its own state, and the verdict now has a name for it.

**So the mechanism is not staleness. The state load for those submissions did not take effect, and the
draw ran against zeros.**

### It also explains the two symptoms that looked different

b578 and b579 reported the first family as **`0x00000000`** — "the right half blank" — and the second as
`0x0000ffff`. Two colours, read as two symptoms, and §7.110 chased the difference. They are one:

- that boot's odd arm ran the **sampler**, so a zeroed state gave a zeroed **texture**, which samples
  black → `0x00000000`;
- this boot's odd arm runs the **probe**, so the same zeroed state gives `0x0000ffff`, because the probe's
  first two moves are immediates and still produce `G = B = 0xff`.

**Same cause, and the colour changed only because the program did.** The "right half blank" was never a
lost draw: it was a draw against zeros, and only the sentinel could have told those apart — which is why
the pre-fill stayed in.

### The period held, to the submission

| | b581 | b582 |
|---|---|---|
| suspect arms | 7, 22, 37, 52, 67, 82, 97, 112 | **7, 22, 37, 52, 67, 82, 97, 112** |
| gaps | 15 ×7 | **15 ×7** |
| seq | 16, 46, 76, 106, 136, 166, 196, 226 | **identical** |

Two different images, a different program, a different variable, and the same eight arms at the same
eight submissions. The period is a property of the machine, not of the experiment — which is what a
reliable instrument is supposed to show.

### The encoding did what it was built to do, and the measurement says so

The conversion offset came back **+0** across all 120 halves. The encoder was built so that the red byte
is `arm` under truncation *and* rounding, precisely because this port had never established which the RB
does. It did not need the tolerance — but the tolerance is why the reading can be trusted rather than
assumed, and `+0` is now the measurement of a mode that was a guess an hour ago.

### Two verdict defects, both fixed on the same capture without re-flashing

1. **`0x0000ffff` was read as "names arm 0"**, and the verdict duly reported *stale constants, distance
   `[2, 7, 22, 37, 52, 67, 82, 97, 112]`*. Those numbers are the **expected arm numbers**, not
   distances — the tell that the reading was nonsense. Replaced with the `zero-const` state above.
2. **Arm 2's right half was judged as a fault.** Arm 1 is the boot's own first arm and runs *before* the
   probe is written (the `PROG` line fires at arm draw 2), so it still samples; arm 2's right half is the
   sampler's `0xffff00ff`. Named and exempted — §7.106's arm-2 rule, and the same reason.

That is the **fourth boot in a row** (§7.104, §7.106, §7.108, here) where the instrument, not the part,
was what needed repairing. The pattern is consistent enough to be a property of the method: a verdict
written before the answer is known has to be given a name for every state the answer can take, and the
first capture is where the missing names show up.

### What this hands on

The state **load** is the suspect, not the state's contents. The three inputs the draw reads are the
vertex buffer, the constant page and the texture tables, and all three arrive through `CP_LOAD_STATE`;
a zeroed constant block and a zeroed texture at the same submissions is one dropped load, not two
failures.

The next instrument is the b562 rule applied to the load itself: **print, per arm, the base address the
draw DECLARES for the constant file and the number of dwords the stream loads there**, and compare it
against the address the write went to. If the declared base is right and the load is present, the loss is
inside the CP; if the base is wrong on exactly those arms, the address is the mechanism.

## 7.115 — b583 (pre-registered): the load, named, and issued twice

### What b582 left

The state the draw reads is **zero** at exactly every thirtieth submission. Zero is not stale: stale would
name the previous arm, and no arm has `R = 0`. So either the load never took effect, or the state was
cleared after it. b582 could not tell those apart, because it only read the *result*.

### The two things this boot does, and only one of them changes anything

**1. The address, printed per arm** — the b562 rule. The packet's third dword is the base HLSQ fetches
from, so `b583 L` records what the draw *declares*, the page the CPU *wrote*, and the block's offset:

```
b583 L arm %u base 0x%08x phys 0x%08x off %u num 8 loads 2
```

If `base` were 0 on exactly the bad arms, the GPU would be reading address 0 and the zeros would be an
address problem, not a load problem. This costs nothing and excludes a whole family — or names it.

**2. The same load, emitted twice.** Same block, same destination, same base, three dwords further on. A
load is idempotent, so the intended state is unchanged; what changes is how many times the CP is asked to
perform it.

### The three answers

| result | reading | next boot |
|---|---|---|
| the eight arms stop being zero | a single load is occasionally **lost**, and doubling masks it | why every thirtieth packet is dropped |
| the period **moves** (30 → ~24, since the load's state grows by a quarter) | the CP's indirect-state store is a fixed arena that **wraps**, and the period is its size over the state volume | the arena: its size, and what else shares it |
| the period stays exactly **30** | a submission **count**, not a volume, and the state is cleared *after* the load | what the draw itself writes |

The third is the one that would most change the search: it would move the cause from the load to the
draw, which is where the per-arm latch (§7.106) already lives.

### What it deliberately does not do

It does not touch the vertex constants, the texture state, the program, the page or the blend. The
duplicate is on the FS constant block alone, because that is the one input b582 could read back by name.
If the result is "the constants are fixed but the frame is still wrong somewhere", that is a real finding
about which block is dropped, not a reason to duplicate everything at once.

One risk is stated rather than hidden: the duplicate adds three dwords to every submission, so the stream
width goes 155..172 → 158..175. The verdict prints the width range so the change is visible, and b581
already established that the period is counted in **submissions**, not dwords (the `seq` gaps were exactly
30 while `w` varied 155..172), so a wider stream should not move the period on its own. If it does, that
contradicts b581 and is a finding in itself.

### The instrument, proved before the flash

Image `out/b583-b1.img`, `sha256 ebadc46d…`.

- preflight on `b583-b1.img` → passes; on `b582-b1.img` → **refused**, missing `b583 L`.
- the verdict on five fixtures rebuilt to this boot's shape (each arm carries an `L` line, and the stream
  width is the widened one): all-own, lost-draw, stale-30, shared-offset, mixed — all five fire.
- the real **b582 and b581 captures → refused**, because neither carries an `L` line. That gate is
  b583-specific: without it the verdict would judge a boot whose load was never duplicated and report the
  eight arms as the effect of a change that boot did not make.

## 7.116 — b583: the eight arms are the sweep's own slot 6, and the anomaly was never an anomaly

### What the load line answered

Both halves of the pre-registration came back, and one of them was not the question asked:

```
(B2) 120 load line(s)
     base == phys + off on 120/120
     phys != 0 on 120/120
     off value(s): [0, 128]
     VERDICT THE ADDRESS IS CORRECT ON EVERY ARM.
     stream width: 158..175 dwords (b582 measured 155..172 ...)
```

`base == phys + off` **120/120**, `phys != 0` **120/120**. The address family is excluded by measurement:
the draw never declares address 0, and never declares an address that differs from the one the CPU wrote
to. That was the one branch §7.115 said would "name a whole family". It did not name it; it closed it.

The duplicate load did nothing, and the width proves it arrived: **+3 dwords** on every stream, exactly the
cost of one more `CP_LOAD_STATE`. All 120 arms kept the colour they had in b582, and the period stayed at
exactly 30 submissions. That is the third row of §7.115's table — a submission **count**, not a volume —
and it is the row that moves the search away from the load.

### What the load line was not asked for, and answered anyway

`off` is a **two-valued** variable on this boot, not a constant:

```
off value(s): [0, 128]
arms with off 128: 7, 22, 37, 52, 67, 82, 97, 112
```

Those eight are the eight suspects. §7.114 had them as `[7, 22, 37, 52, 67, 82, 97, 112]` from the
colour side; §7.112 had them from the timing side; b580 from the ring side. Three independent
instruments, one list, and now a fourth — the offset the load declares — produced the same eight
**before** looking at a colour.

### The attribution: nobody in the kernel chooses 128

`gOP2FsWhere` has exactly one setter and exactly one caller:

| site | what it is |
|---|---|
| `OP2GPU8916.cpp:3986` | `op2_c3_fs_where()` — the only writer of `gOP2FsWhere` |
| `OP2AGX.cpp:310` | `op2_c3_fs_where(in.fsWhere)` — the only caller |
| `OP2KMD.h:193` | `uint32_t fsWhere;` — a **userspace** field |
| `OP2Metal.m:1854` | `in.fsWhere = guard ? 0u : kWhere[i];` |
| `OP2Metal.m:1690` | `kWhere[16] = {0,1,2,3,4,5,6,7,8,9,10,11,12,13, 0, 14}` |
| `OP2Metal.m:1717` | `kArm[6] = "CONST@128    predict BLACK"` |

So `off 128` is **slot 6 of the userspace sweep**, and the driver is doing exactly what it was told. The
`memcpy` at `:6199` that fills page+128 with `kFsConstZero` is gated on the same `gOP2FsWhere == 6U`, so
the two agree by construction: the block the load names is the block the driver filled.

### The arithmetic, and why the period was 30

Sixteen slots, and slot 14 is the guard — refused **by name** before any state is touched, so it draws
nothing. A pass is therefore **15 draws**, and `OP2_SHADED_PASSES` is 8: `15 × 8 = 120`, which is the 120
arms in the capture. Slot 6 of pass *p* is arm `15p + 7`:

```
p:      0   1   2   3   4   5   6   7
arm:    7  22  37  52  67  82  97 112      gaps 15 ×7
seq:   16  46  76 106 136 166 196 226      seq == 2*arm + 2, gaps 30 ×7
```

**The period was the sweep's.** One pass is 15 arms; two submissions per arm is 30. §7.112 measured the
number exactly and attributed it to the machine — "the period is the machine's" — because a number that
regular has to be a clock or a count of something physical. It was a count of something *written down*:
`kWhere` has sixteen entries and one of them is refused.

The parity alternation §7.112 had to explain with a `+1/+0` correction is the same arithmetic: the gap is
15, which is odd, so slot 6 alternates between the odd arm (draw 1, the whole box) and the even arm
(draw 2, `x < 32`). The 14/16 gap and the apparent 28 offset were both the 15-step stride, read through a
reporter that sits one arm away.

### The prediction, and it held to the byte

`kFsConstZero` (`:4671`) is `(0.78125, 0.78125, 0, 0)` in c0 with c1 all zeros. The pinned program is
`kIr3FsProbe`, `r0 = (1.0, 1.0, c0.z, c1.x)`, `r0.z → R`:

| family | c0.z | c1.x | predicted | measured |
|---|---|---|---|---|
| 112 arms, `off 0` (`kFsConst`, plus the b582 tag) | arm/255 | 1.0 | `0xff<arm>ffff` | `0xff<arm>ffff` ×112 |
| 8 arms, `off 128` (`kFsConstZero`) | 0 | 0 | **`0x0000ffff`** | **`0x0000ffff`** ×8 |

And under the *sampler* program the same block reads `c0.xy = 0.78125` — the centre of texel 12, in the
black half — so it predicts `0x00000000`. **That is b578/b579's "right half blank."** One arm, two
programs, both predicted to the byte, and the arm's own name in `kArm[6]` says which: `predict BLACK`.

### The direct table, per arm

The KMD already prints the `where` it was handed and the colour that came back, so the capture carries the
whole cross-tabulation and no inference is needed:

```
arm  off  where  first       changed
  1    0     0   0xffff00ff   4096   (runs before the probe is pinned: the sampler)
  2    0     1   0xff02ffff   2048
  3    0     2   0xff03ffff   4096
 ...
  7  128     6   0x0000ffff   4096   <-- slot 6 of pass 0
 ...
 22  128     6   0x0000ffff   2048   <-- slot 6 of pass 1
 ...
120    0    14   0xff78ffff   2048   (0x78 = 120)
```

**120/120 arms match their prediction.** `where == (arm - 2) mod 15` on every arm, `first` names the arm
on every arm, and every arm wrote (`changed` is 4096 on the odd arm — the whole box — and 2048 on the even
one — `x < 32`). Every draw landed, every draw read the block its own `where` declared.

One incidental result: `0x0000ffff` has **alpha 0** and the RB still wrote it (4096 pixels changed), so an
alpha-0 fragment is **not** discarded on this part. The alternative branch at `:4666` is closed.

### What this retracts

- **§7.110** — "the ring is excluded" stands, but the eight arms it was excluding the ring *for* were slot
  6. The measurement was sound and its population was a control.
- **§7.112** — "the period is the machine's" is **wrong**. It is `kWhere`'s length minus the guard, times
  the pass count. `b581`'s timing result (a count, not a wall clock) stands and was right for a reason it
  did not guess: the count is 15, written in an array in userspace.
- **§7.114** — "the state load did not take effect; the draw ran against zeros" is **wrong in its cause**.
  The load took effect and delivered a block whose `c0.z` and `c1.x` are zero. The measurement was exact;
  the baseline it was compared against was the other block's.
- **b578's** "a right-half blank is the ODD arm's draw absent" is **wrong**: the draw happened and wrote
  black. b578's own data said so — `0x00000000` is not the `0xa5a5a5a5` pre-fill — and §7.114's `0`
  sentinel count confirmed it. *A blank is a colour when the program was asked to produce black.*

### What this does not retract

**F5 tests 1, 2a, 2b, 3a, 3b and 4 all stand.** None of them compared a slot-6 arm against a non-slot-6
arm as its variable: they moved vertex data (1), the UV constant (2a), texel data (2b), the blend (3a/3b)
and the program name (4), each within one boot and each read back from the panel or from `first`. The
per-arm latch (§7.106) also stands — it was measured on the page, the slot, the descriptor and `mip[0]`,
never on slot 6.

What changes is the status of the anomaly itself: **there is no periodic fault.** The driver has been
drawing all 120 arms correctly, and five boots of instrumentation were pointed at the one arm the harness
builds to be different.

### The rule this cost

**A control that lives inside the population under test is indistinguishable from a fault.** Every boot
from b578 to b583 asked "which arms disagree with the others" and the honest answer was "slot 6, because
it is slot 6". The instruments were all correct — b582's `c0.z` tag is the best instrument in this
document — and none of them could see it, because the sweep's own deliberate-black arm was inside the
denominator. The fix is not a better instrument; it is to **print the harness's intent on the line**: the
`where` field was in the capture from b514 onward, one `grep` away, and it was never cross-tabulated
against the arm number until the `off` column made it a two-valued variable.

The same shape as "a measurement of the writer is not one of the reader": here it is *a measurement of the
reader is not one of the request*. The colour said zero; the request said zero; nobody compared them.

### b584 — the falsification, one variable

An explanation that only fits is not a measurement. b584 is `b582` plus one line: **the tag is written at
the offset the load names**, `(gOP2FsWhere == 6U) ? 128U : 0U`, computed locally because
`gOP2C3FsConstOff` is assigned at `:6411`, *below* the write — reading the global there would hand this
arm the previous arm's offset, which is the b565 defect class.

| | tag at +0 (b582) | tag at +off (b584) |
|---|---|---|
| 112 arms, `off 0` | `0xff<arm>ffff` | `0xff<arm>ffff` (unchanged) |
| 8 arms, `off 128` | `0x0000ffff` | **`0x00<arm>ffff`** |

The alpha byte on the eight is `0x00` and not `0xff` because it is `c1.x` of `kFsConstZero`, which is 0.
That is predicted here, before the flash, and it is the only difference between the two families.

If the eight instead stay `0x0000ffff`, the block the load reads is **not** the block this write reaches,
and §7.114's stale load is right after all. Both outcomes are a measurement, and the second one would
re-open the whole thread with a sharper question. The duplicate load is reverted, so b584 is b582 plus one
line — b583 measured the duplicate inert (width +3, colour unchanged on 120 arms, period unmoved), so
removing it is a revert to a measured baseline and not a second variable.

Image `out/b584-b1.img`, verdict gated on a `b584 C` line and on `b584 L ... loads 1`, so a b583 capture
(which says `loads 2`) is **refused** rather than judged.

## 7.117 — b584: the tag follows the load, and the thread is closed by construction

### The prediction, and it held on all 120 arms

b584 wrote the arm tag at the offset the load names — `(gOP2FsWhere == 6U) ? 128U : 0U` — instead of at
page+0. §7.116 predicted the eight off-128 arms would move from `0x0000ffff` to `0x00<arm>ffff`, and that
the alpha byte would be `0x00` because it is `kFsConstZero`'s `c1.x`, which is 0.

```
arm    off    got          expected
7      128    0x0007ffff   0x0007ffff
22     128    0x0016ffff   0x0016ffff
37     128    0x0025ffff   0x0025ffff
52     128    0x0034ffff   0x0034ffff
67     128    0x0043ffff   0x0043ffff
82     128    0x0052ffff   0x0052ffff
97     128    0x0061ffff   0x0061ffff
112    128    0x0070ffff   0x0070ffff
(111 further off-0 arms are not listed; 111/111 of them match)
```

The red bytes are the arm numbers in hex — `0x07, 0x16, 0x25, 0x34, 0x43, 0x52, 0x61, 0x70` — which is
`15p + 7` for `p = 0..7`, the sweep's own stride read straight off the framebuffer. **All eight moved, and
the alpha byte is `0x00` exactly as the block's contents predicted.** 111 off-0 arms kept
`0xff<arm>ffff`. `119/119` judged arms match.

### Two independent computations of the same offset, and they agree

The kernel computes this offset twice, and the boot compared them per arm:

| | where | reads |
|---|---|---|
| the load (`:11440`) | `gOP2C3FsConstOff`, assigned at `:6411` inside `drawPrepare` | `base = gOP2ConstPhys + off` |
| the tag write (`:6231`) | `(gOP2FsWhere == 6U) ? 128U : 0U`, computed locally | `gOP2ConstVirt + off` |

**`the write and the load name the same block on 120/120 arm(s)`.** That comparison is also the
measurement that the local computation was *necessary*: `gOP2C3FsConstOff` is assigned **below** the write,
so reading the global there would have handed each arm the previous arm's offset and the tag would have
landed at page+0 on exactly the eight arms that read page+128 — reproducing b582's symptom while looking
like a correct instrument. The b565 defect class, caught by a comparison instead of a recollection.

The tag also equals the encoder's own value on `120/120`, so the integer encoding is right and the
conversion offset is +0 (b582 measured it; this recomputes it).

### The negative result that is a positive one

`§7.114`'s "the state load did not take effect; the draw ran against zeros" is **excluded by
construction**: a block whose `c0.z` and `c1.x` this boot *chose* came back through the program. That is
not "the load is not lost" — it is the stronger statement this port has been missing:

**The FS constant block is delivered from the address the packet declares, and its contents are read, on
every arm, at two different offsets.** The `CP_LOAD_STATE` + `SS_INDIRECT` path is correct for the
constant file, measured at both ends (address and contents) on 120 arms.

The duplicate load's absence is confirmed too: `stream width 155..172`, b583's `158..175`.

### The population, settled

b582's verdict counted **9** zero-const halves. b583's capture, counted directly, has **8** — and they
alternate:

```
(7,'right') (22,'left') (37,'right') (52,'left') (67,'right') (82,'left') (97,'right') (112,'left')
```

which is the 15-step stride through a two-arm frame: an odd arm is draw 1 (the whole box, so the right
half) and an even arm is draw 2 (`x < 32`, the left half). The alternation §7.112 had to patch with a
`+1/+0` correction is the same fact. **b582's ninth was its own half-mapping, not an arm.** In b584 the
count is 0, because all eight now name themselves.

### State of F5

**F5 is complete: tests 1, 2a, 2b, 3a, 3b and 4 all pass, and the "periodic anomaly" that five boots
chased was the sweep's own control slot.** §7.110/§7.112/§7.114 are marked CORRECTED in place; the ring
exclusion, the per-arm latch and every F5 test stand.

Health: `abort() 5`, `OP2 panic 0`, no refusal, one `##### SESSION` marker, display lines to 670 s of the
720 s window. The console-silence fault did not reproduce — the seventh boot in a row without it.

### What is actually open now

1. **The per-arm latch (§7.106)** is the one structural limitation left in the drawing path: the whole
   texture state is captured at the first draw of each arm, so *a frame that needs two texture states is a
   frame this driver draws wrong*. Every F5 test passed by keeping one texture state per arm. This is now
   the top correctness item, and it was unblocked by closing the anomaly.
2. "One commit" — a frame is two submissions because the stream builder takes one index count. That is
   performance, not correctness, and it is stated as untested rather than assumed.
3. The b578–b584 instrumentation is diagnostic scaffolding. It costs log bandwidth on a console that has
   gone silent four times, and it should be retired deliberately rather than accumulated.

## 7.118 — b585: the flush is not the latch, and the page is only mostly coherent

### The hypothesis, and its premise was already false

§7.106 says a second draw's texture state is never re-read while a state change across an arm boundary is,
and both are submission boundaries. The one thing that happens per arm and not per draw was this line in
`drawPrepare()`: the only flush of the constant page — the page that holds the FS constants **and** the
texture tables, i.e. every input the latch is about. So the candidate was coherency: the state reaches the
GPU only because the flush pushes it, and a second draw inside an arm has no flush in front of it.

b585 removed the flush on arms 30..59 and printed, per arm, the dword the CPU wrote. The control is the
other 90 arms, which keep theirs.

**The boot refuted its own premise before it refuted the hypothesis:** `238` `b585 F` lines for 120 arms.
`drawPrepare()` runs **twice per arm** — b581's `subs == 2`, seen directly — so there is no arm in which
the flush is missing between the two draws. "A second draw has no flush in front of it" was false as
stated. The verdict dedupes by arm (238 → 120) rather than counting the two calls as a population.

### The answer

```
flushed   : 89/89 name themselves
UNflushed : 28/30 name themselves
arm 37  flush 0  got 0x0016ffff  expected 0x0025ffff  c0z 0x3e160000
arm 39  flush 0  got 0xff26ffff  expected 0xff27ffff  c0z 0x3e1e0000
```

**The flush is not the delivery.** Twenty-eight of thirty arms with no flush at all still read the dword
the CPU wrote in the same arm. The state reaches the GPU without it, so coherency is not the latch and
§7.106 stands unexplained by this route.

### What the boot did find, and it is worth keeping

Two arms read **stale content at the correct address**, and both are stale by exactly the age of the
*line* they read:

| arm | block | read | distance | why that distance |
|---|---|---|---|---|
| 37 | +128 | `0x16` = 22 | **15** | the +128 block is written only on the sweep's slot-6 arms, so its last write was 15 arms earlier |
| 39 | +0 | `0x26` = 38 | **1** | the +0 block is written every arm, so its last write was the arm before |

That is a per-line write-back effect, not an addressing error: the load named the right block both times
and got an older value out of it. `op2_flush_dcache` is `dc civac` per 64-byte line over the range, so
without it a dirty line stays in the CPU cache until something else drains it — and "something else"
drains it most of the time, which is why the failure rate is 2/30 and not 30/30.

**So the flush stays.** It is not the answer to §7.106, and it is a real safety net: 2 wrong reads out of
30 without it is exactly the kind of fault that looks like a bug somewhere else.

### Why the verdict printed MIXED, and why that was right

The pre-registration offered two branches — "the flush delivers" and "the part snoops" — and the data is
neither: it is snooped 28 times and pushed 2 times. The verdict refused to fold that into whichever family
was larger, which is correct, and the reading above comes from the two rows it printed rather than from
its own label. **A mixed answer is a finding when the mixture has a structure; here the structure is the
line's age.**

### What is left for the latch

b436 measured this GPU's fetches to be **cached per address** — "the same address with new contents returns
the old bytes". That is the same shape as the latch, and it is the one candidate consistent with every
null in b570..b577 (`INDX`, `SWIZ_X`, the transport, `mip[0]`: each was changed *at the same address*, and
none reached the second draw, while b565 changed `mip[0]` to a *different page* across an arm and the
colour followed). The next instrument for §7.106 is therefore a descriptor block at a second address, not
another field at the first one.

It is worth stating plainly that this is not blocking anything today: the current frame draws two texture
states correctly by putting them on two arms, one submission each. §7.106 is a structural limit on
*performance and shape* (a frame that needs two texture states in one submission), not a wrong pixel.

Health: `abort() 3`, `OP2 panic 0`, no refusal, 60 frames, 120 arms -- **and the console silence
reproduced**, which it had not done in the eight boots before this one: three `##### SESSION` markers
at 19:54:07, 19:57:01 and 19:59:46, i.e. two silence breaks with the reader reopening each time. The
sweep completed inside session 1, so the measurement above is unaffected; but the fault is live, it is
not panic-driven, and it is now reproducible often enough to instrument rather than hope away.

## 7.119 — b586: the flush restored, and §7.118 confirmed in both directions

### Two jobs, one boot

b585 removed the constant-page flush on arms 30..59 to test whether coherency was the per-arm latch. It was
not (28/30 arms still read fresh), but **2 of the 30 read stale**, each by exactly the age of the line.
That skip is a deliberate defect and it does not stay in the driver. b586 reverts it, and the revert is
also the reversal test of b585's attribution: an explanation that only fits one direction is a hypothesis,
and putting the thing back is how it becomes a measurement.

`doFlush = true` on every arm, and the line is kept so the capture still says per arm that the flush ran
and what the CPU wrote — a boot whose flush state is not printed cannot be compared with b585's at all.

### The result

```
239 parsed line(s) -> 120 distinct arm(s)   (two per arm: drawPrepare runs twice)
flush 0 arms: none
119/119 judged arms name themselves

b585's two stale arms, this boot:
arm 37   off 128   got 0x0025ffff   expected 0x0025ffff
arm 39   off 0     got 0xff27ffff   expected 0xff27ffff
```

Arm 37 read `0x0016ffff` (arm 22, fifteen back) without the flush and reads `0x0025ffff` with it. Arm 39
read `0xff26ffff` (arm 38, one back) and reads `0xff27ffff`. **Both were named before the boot and both
moved.** `flush 0 arms: none` is a gate, not a note: if the revert had not reached the image the verdict
would have refused rather than judged a defect as a control.

**So the staleness was the missing flush.** §7.118's reading stands — the page is only *mostly* coherent,
`dc civac` is what makes it reliably so, and the flush is a real safety net rather than the answer to
§7.106. The defect is out of the driver.

Health: `abort() 5`, `OP2 panic 0`, **one `##### SESSION` marker** — the console silence did not reproduce
this boot, which is consistent with it being intermittent rather than with anything this change touched.

### What the thread now says, in one place

| boot | question | answer |
|---|---|---|
| b584 | does the tag follow the load? | **yes**, 119/119; §7.114 excluded by construction |
| b585 | is the flush the latch? | **no**, 28/30 reach without it; but 2/30 read stale |
| b586 | was that staleness the flush? | **yes**, both arms clean with it restored |

Three boots, one question answered each time, and the driver is back to a state where every input it writes
reaches the GPU. §7.106 — the per-arm latch — is untouched by all three and remains what it was: a limit on
how many texture states a single submission can carry, with b436's per-address fetch cache as the only
surviving candidate.

> **A grep trap, recorded because it cost a minute:** `grep 'flush 0'` on a b586 capture returns 122 hits
> and not one of them is the per-arm flush — they are `OP2 KMD: draw tail wait 0 zpass 0 flush 0`, a draw
> flag that predates this work. Anchor on `b586 F arm`. The verdict does; a bare substring grep does not.

## 7.120 — b587: M3 reaches the scanout, and the boot dies of my own instrument

b587 was the first kernel-only M3 step: `op2_gpu8916_draw_into(surface, box)`, called once from
`AppleCLCD::vsyncFired` on `op2gt=1`, pointed at the surface the display pipe is actually scanning
(`default surface 1`, `op2_surface_create_physical(0x83200000, 480, 854, 1920, BGRA)`). Same entry point
the sweep uses, same box, same program. The only variable is **which surface** — the one thing the sweep
could never vary.

It drew:

```
OP2 GPU8916 F4b: draw id 1 phys 0x83200000 480x854 pitch 1920 box 64 geom 64x64/1920
    fences 4/4 changed 4096/4096 box r0-63 c0-63 outside 1 first 0xff14ffff 9671 us
OP2 GPU8916 F4b-2b: b587 M3 surface 1 box 64 phys 0x83200000 landed 4 changed 4096/4096
    first 0xff14ffff rows 0..63 cols 0..63 outside 1 us 9671
```

`changed 4096/4096` at `rows 0..63 cols 0..63` on the scanout's own physical address, `fences 4/4`.
`first 0xff14ffff` is arm 20's tag — `0x14 = 20`, and `b584 C arm 20 … expect 0xff14ffff` is the line that
predicted it. So the draw carried the live arm's identity into the surface the pipe reads.

**Then the kernel died, and the death is the finding.**

```
OP2 PANIC: Kernel data abort. (saved state: 0xfffffff004212fb0)
    x24: 0xff13ffffff13ffff
    pc:  0xfffffff007372528  esr: 0x96000004  far: 0xff13ffffff14003f
cpu_signal failed in DebuggerXCallEnter
VIVO: initiat
```

Symbolised against `xnu/BUILD/obj/kernel.development.msm8916` (base `0xfffffff007004000`):
`pc = _cache_lookup_path+0x358`, which is

```
fffffff007372514:  ldr  x24, [x10, x8, lsl #3]   ; x24 = namecache_hash[bucket]
fffffff007372528:  ldr  x8,  [x24, #0x40]        ; <-- fault
```

and `x24 + 0x40 = 0xff13ffffff13ffff + 0x40 = 0xff13ffffff14003f` — **the fault address is the bad pointer
plus the field offset, to the byte.** `0xff13ffffff13ffff` is two copies of `0xff13ffff`, which is arm 19's
fragment colour: eight bytes of the probe's uniform output sitting in a kernel hash table where a
`struct namecache *` belongs. `esr 0x96000004` = same-EL data abort, translation fault level 0. The panic
handler's own reset message is cut mid-word (`VIVO: initiat…`, `machine_routines.c:725`) by the console
death that has been open since b556, and the phone came back in fastboot — which is where the 720 s
capture window ends.

### The cause is the call, not the draw

**`drawSurface()` has no lock, and nothing else in this driver does either** (`grep -c 'IOLock\|IOSimpleLock\|mutex'`
over `OP2GPU8916.cpp` = 0). b587 called it from the framebuffer's vsync **workloop** while the plugin's
thread was inside it. Three readings, all inside the capture, none of them an argument:

1. **The sweep's own arm lines sit inside the M3 call.** Between the M3 control draw and the M3 surface
   draw the log carries arm 19's and arm 20's full draws — `b584 C arm 20`, `b586 F arm 20`, `b511 vb
   page`, `b584 L arm 20`, `pair A: fences 4/4`, `b580 ARM arm 20 … landed 4`, `b581 T arm 20 … subs 1`.
   One `drawSurface()` call, and another thread's arm ran in the middle of it.
2. **The tag moved under it.** The M3 control draw read `first 0xff13ffff` (arm 19) and the M3 surface
   draw read `first 0xff14ffff` (arm 20). The only writer of that tag is `drawPrepare()` from
   `op2_b582_arm_const(gOP2ArmN)`, on the sweep's thread.
3. **`changed 256/4096` on the control.** Both threads draw their control into the *same* 16 KB page
   (`fDrawTgtPhys`) and both pre-fill it with `0xcdcdcdcd`; a second pre-fill between one thread's draw
   and its read-back leaves exactly the intersection. In eight boots of captures every control draw reads
   `4096/4096` (odd arm), `2048/4096` (even arm, left half) or `0/4096` (before the first draw).
   **`256` appears exactly once, and it is this one.**

`op2_gpu_ring_append()` reads `CP_RB_WPTR` and returns it as the append position; the caller writes there
and publishes. Two threads that both read the same WPTR both build at the same offset, and the GPU then
executes a blend of two PM4 streams. A blend is how a colour-buffer base register becomes a value no
program wrote — and a fragment write to that value is exactly eight bytes of `0xff13ffff` in the namecache.
Session 2 is the control: same call, no collision, no 256, no panic.

### Session 2: the same boot again, and it survives

The panic handler's "autonomous panic reset to recovery" reset the phone, it booted the same image, and the
console reopened at **20:49:08** — the capture is 716,412 B and has **two `##### SESSION` markers**. The
second boot drew the same box into the same surface at the same vsync:

```
OP2 GPU8916 F4b: draw id 1 phys 0x83200000 480x854 pitch 1920 box 64 geom 64x64/1920
    fences 4/4 changed 4096/4096 box r0-63 c0-63 outside 0 first 0xff0bffff 26997 us
OP2 GPU8916 F4b-2b: b587 M3 surface 1 box 64 phys 0x83200000 landed 4 changed 4096/4096
    first 0xff0bffff rows 0..63 cols 0..63 outside 0 us 26997
```

`0x0b` = 11, the arm that was live, and `outside 0`. No panic: the boot went on to `timer tick: 44500`,
eMMC traffic and a full userland (`logd`, `launchd`, `rapportd`, `callservicesd`).

**Session 2's 122 control draws are `{0, 2048, 4096}` and not one of them is 256.** Same build, same call,
same surface, same vsync, same box — one session carries the 256 and dies, the other carries 2048 and
lives. That is the two-sided comparison the first reading of this boot did not have, and it is what turns
"two threads were probably inside it" into "the boot that had two threads inside it is the boot that
died". Session 1's `outside 1` goes with them: a mangled stream wrote *somewhere else in the same
surface*, and the tail checksum is what noticed.

### What this does and does not say

- **Does:** the M3 *route* works, twice. A named surface, resolved from the driver's own table to its
  physical address, drawn by the same `drawSurface()` the sweep uses, retires 4/4 and reports the box at
  rows 0..63, cols 0..63 with the live arm's colour.
- **Does not:** say the panel moved. **`no swap for … nz~…` never printed in either session, and it never
  can while a client is drawing:** the readout is gated on `(count % 600) == 0 && !flush`, and
  `flush = fDirty && (count % fFlushTicks) == 0` with `fFlushTicks = 4` on this panel — 600 is a multiple
  of 4, so the readout requires `!fDirty` and a dirty framebuffer is the normal state. The b587 verdict
  made that line its precondition and could therefore only ever refuse; b588 samples the surface with
  `op2_fb_sample_nz()` either side of the draw instead.
- **Does not:** make `outside 1` mean anything on its own. `m->outside` is a boolean (`sumA != sumB ||
  …`), not a count; it is read here as part of the same event as the 256, not as a separate finding.
- **Retracts** the reading that `first 0xff14ffff` was an anomaly: `0x14` is 20, the arm that was live, and
  `b584 C arm 20` predicted that exact dword one line earlier.
- **Records a defect in b587's own verdict:** its health line counts `"OP2 panic"` and the kernel prints
  `OP2 PANIC`, so it reported `OP2 panic 0` on a capture that contains one. A case-sensitive substring is
  not a match, and a health counter that cannot see the failure it exists to count is worse than none.

### The instrument this boot earns

`256/4096` is a **fingerprint of an invalid capture**, and it is cheap to test: a boot whose control draws
read anything outside `{0, 2048, 4096}` is a boot where two threads were inside `drawInto()`, and nothing
else in it can be believed. b588's verdict refuses on that alone, before it looks at M3.

The fix is one lock with two entry points. `op2_kmd_submit()` takes it around the name and the draw
(`op2_c3_fs_where` / `op2_c3_fs_arm` must be inside it, or the M3 draw can have its `where` changed under
it), `op2_gpu8916_draw_into()` takes it around its one draw, and `drawSurface()` **refuses** if it is
called without it — a guard at the entry points is the b524 shape ("a guard that runs after the write
cannot prevent the write"), so the guard is *inside* the function that must not be re-entered. A
contention counter (`IOLockTryLock` fails → count → `IOLockLock`) makes the lock's own work measurable:
the M3 line will print `waited N`, and N > 0 is the collision, seen rather than inferred.

And the panel readout should not have to survive ten seconds of a boot that may not: b588 samples the
scanout surface with `op2_fb_sample_nz()` immediately **before and after** its draw. The sampler strides 8
in x and y, so a 64x64 box at (0,0) contributes exactly 64 samples of the 6,420 the surface has, and the
delta is ours whether or not the pipe is looked at again.

## 7.121 — b588 (pre-registered): the draw lock, and what each outcome means

Image `out/b588-b1.img`, sha256 `2173c974a9a947576c4dc1355b10ed59cca112b89d16d4c2742d3dbfe560c58d`,
255-byte cmdline (`… op2gt=1`), kernel only. Built clean; preflight passes it and rejects b587's image on
the new required strings.

**What changed.** `gOP2DrawLock` (`IOLockAlloc` in `OP2GPU8916::start`), taken by
`op2_gpu8916_draw_begin()` / `op2_gpu8916_draw_end()` from exactly two entry points —
`op2_kmd_submit()` (around the name **and** the draw, for SUB_DECLARE, SUB_DRAW/SUB_SHADED and SUB_FILL)
and `op2_gpu8916_draw_into()` (around its one draw). `drawSurface()` now **refuses** if `gOP2DrawLocked`
is 0: the guard is inside the function that must not be re-entered, because a lock taken by callers
protects only the callers that remember (b524's shape).

**What it measures.** `op2_gpu8916_draw_begin()` uses `IOLockTryLock` first and counts the block, so
`waited N` on the M3 line is the collision *seen*. And the M3 line's neighbour is new:
`op2_fb_sample_nz()` on the scanout immediately before and after the draw — the readout that §7.120 showed
can never fire while the framebuffer is dirty.

**The predictions, written before the boot.**

| reading | meaning |
|---|---|
| control draws all in `{0, 2048, 4096}` | the instrument is clean. Any other value is the b587 race fingerprint and the verdict refuses before it looks at M3. |
| `waited 0` | the sweep was not inside `drawSurface()` when the framebuffer asked. The lock was never needed *this* boot — which is not the same as the lock being unnecessary: b587's session 1 is what happens when the timing differs. |
| `waited > 0` | the two paths met, and the boot survived it. That is the strongest form of the result: the collision that panicked b587 is now a queue. |
| `changed 4096/4096`, `first 0xff<arm>ffff`, `rows 0..63 cols 0..63`, `outside 0` | the draw is the same draw b587's session 2 made. |
| `nz` delta > 0, at most 64 | the box is in the surface object the framebuffer calls `fSurface` and hands to the pipe. M3's memory half is met **with the lock held**. |
| `outside 1` again | the tail checksum moved without a second thread in the call — that would be a real finding, and the only other writer to that surface is the console. It is not expected. |
| any `OP2 PANIC` | the lock did not remove the collision, and §7.120's attribution is wrong. That is the outcome that costs the most and teaches the most. |

**The panel is still not the question this boot asks.** `nz` before/after is the surface, not the screen;
the pipe's own readout needs a clean framebuffer and this build does not create one. If the delta is
positive and the panel is still blank, the next question is the pipe's address (`0x83200000` on both
sides) and the scaler, not the draw.

## 7.122 — b588: the lock holds, the collision was real, and the panel's blank is the COMPOSITOR's source

Image `out/b588-b1.img` sha256 `2173c974a9a947576c4dc1355b10ed59cca112b89d16d4c2742d3dbfe560c58d`.
Capture 1,333,503 B, **one session, no panic**.

### The lock did its job, and the boot says so in its own words

```
OP2 GPU8916 F4b-2b: b588 DRAW LOCK allocated -- one draw at a time, plugin and framebuffer together
OP2 GPU8916 F4b-2b: b588 DRAW LOCK CONTENDED -- another thread was inside drawSurface(); this draw waited for it.
    b587's panic was this without the wait
```

`waited 1` on the M3 line. The collision §7.120 inferred from a `256/4096` control reading **happened
again on this boot**, was counted, and was absorbed:

```
draw id 1 phys 0x83200000 480x854 pitch 1920 box 64 geom 64x64/1920
    fences 4/4 changed 4096/4096 box r0-63 c0-63 outside 0 first 0xff21ffff 5722 us
b587 M3 surface 1 box 64 phys 0x83200000 landed 4 changed 4096/4096 first 0xff21ffff
    rows 0..63 cols 0..63 outside 0 us 5722 lock 1 waited 1
b588 M3 scanout nz 95 -> 159 of 6420 (delta 64), bbox x 0..336 y 0..480
```

- **122 control draws, readings `{0, 2048, 4096}`** — not one 256. The fingerprint that marked b587's
  first session invalid is absent, and it is absent *while the lock reports contention*, which is the
  strongest form this can take: the two threads met and the instrument stayed clean.
- `first 0xff21ffff` — `0x21` = 33, the arm that was live (`b584 C arm 33 … expect 0xff21ffff`).
- `outside 0`, and `nz` rose **exactly 64** — the 64 samples a 64x64 box at (0,0) can reach on this
  surface's 8-pixel grid, out of 6,420. Not "some", not "more than zero": the number the geometry
  predicts.
- The draw took **5,722 us** against b587's 9,671 and 26,997: it started when the other thread let go.

**M3's memory half is met, with the lock held, on the surface the framebuffer hands the pipe.**

### And the panel is still blank — for a reason none of these numbers could show

The same capture, a few hundred lines later:

```
OP2 FB: b478 census #1 1 surfaces, 1 full-screen, fullest 2 1242x2208 nz~212/43056 (0.4%) shown 2 nz~212/43056
OP2 FB TL min1: presents=4 kicks=106 shown=2 panel_nz=1/412 surface_nz=212/43056
    active=0x83200000 direct=0x95f54000 fphys=0x83200000 off=0
OP2 FB CP: copy=4 skip_src=0 skip_bounds=0 surf=1242x2208 bpr=5120 off=0x0 len=0xac8000 dst_nz=1
OP2 FB SRC: src_nz_at_copy=201 (cap 200) dst_nz=1 panel_nz=1 surface_nz=212
```

The compositor is not showing `0x83200000`. It is **copying surface 2 — the client's 1242x2208 render
surface at `0x95f54000` — over it**, 480x854 at stride 1920, on every present (`copy=4, 10, 16, … 34`).
`direct=0x95f54000` is the flip the driver *could* make and does not. So:

1. **Anything drawn into surface 1 is erased before the panel can see it.** b587 and b588 both aimed
   there. That is why `outside`, `changed` and `first` were all correct and the panel never moved: the
   measurement was right and the target was wrong.
2. **The blank panel is the CLIENT surface being empty**, not the copy being broken: `surface_nz=212 of
   43,056` = 0.4%, and a faithful downsample of 0.4% into 412 samples is ~1 sample, which is exactly
   `dst_nz=1/412`. The copy is doing its job on an almost-empty source.
3. **A 64x64 box cannot survive that copy even if it were in the source.** 4,096 px of 2,743,296 is
   0.15%; through the 1242→480 downsampler it is under one pixel of the panel. The box was never a
   visible test — it is a *memory* test, and it has now passed as one.

### What M3 becomes

The denominator in docs/10's M3 line — "`panel_nz` is a large fraction of 43056 instead of 456" — is
**43,056, and that is the client surface's sample count, not the panel's** (6,420). So M3 was always a
statement about the surface the compositor reads, and the right target is `op2_fb_last_shown_id`
(surface 2 on this boot), not `fSurface->id`.

The next instrument, in order:

| boot | change | reading that closes it |
|---|---|---|
| b589 | draw into the surface the compositor shows, not the panel buffer, with a quad that covers a real fraction of it (a full-width band, not a 64 box) | `surface_nz` jumps by the band's own sample count, and `panel_nz` follows within a present |
| b590 | if `panel_nz` does not follow, the downsampler is the defect: `dst_nz` against the source's own sample count, per present | `dst_nz` tracks `src_nz_at_copy` or it does not |
| b591 | then the direct flip (`direct=0x95f54000`) instead of the copy, with the scaler | the pipe's `src0` changes and `panel_nz` is the source's |

This is the same boundary the MediaTek port sits on: their Metal-drawn UI and Photos work and their
texture-heavy wallpapers do not, which is a source-content question, not a compositor one. Their
compositor reads a surface Metal filled. Ours reads a surface Metal has barely touched — 0.4%.

**Health.** No panic, one session. `abort()` 71, and it is not this build: 66 are `pkd` in a restart loop
and 5 are `cloudd`, which is b586's own count. Both begin at line 5,451 — long after the draw at 2,714 —
and neither is a kernel path.

## 7.123 — b589: the band reaches the PANEL, and the rasteriser gives it a quarter of the width

Image `out/b589-b1.img` sha256 `48adf202bfc22efbc2305628988e71f2db2c46cce1e88a4dc28fa00622b574d1`.
Capture 1,334,527 B, one session, no panic, 122 controls all `{0, 2048, 4096}`.

**What changed.** The M3 draw aims at `op2_fb_last_shown_id` (the surface `present()` copies) and waits for a
present, so the id is real — it fired at vsync 2305, not 1810. The vertex page and `gOP2DrawGeom` get a band
(`gOP2M3BandW/H`), gated on `gOP2FsArm == 0` so the sweep's 64x64 quad and every F5 measurement are
untouched. The measurement window stays 64x64, so `outside` is expected to be 1.

```
OP2 GPU8916 F4b-2b: b587 M3 surface 2 box 64 phys 0xb2287000 landed 4 changed 0/4096
    first 0xff78ffff rows 0..0 cols 0..0 outside 1 us 792 lock 1 waited 0 band 1242x256
OP2 FB: b589 M3 source nz 212 -> 308 of 43056 (delta 96) on surface 2
OP2 FB: copy 1242x2208 -> 480x854 stride 1920 dst_nz=4/412
OP2 FB: HALF-BLACK? present #2 surf 2 (1242x2208) top_nz~308 bottom_nz=0
```

`0xff78ffff` = RGB(120,255,255) — **cyan**. `changed 0` because the window already held that colour from
the sweep's own draw of the same arm (the band and the box use the same program).

**The band is on the panel.** The surface's own ASCII dump (`op2_fb_ascii_surface`, 48x40 over 1242x2208)
grew from two rows in b588 to five in b589, and the copy's destination rose `1 -> 4` of 412 — the first
time a draw this driver made has been visible on the screen.

**But the width is not the width the geometry declares.** The band asked for 1242x256; the ASCII shows a
narrow tall shape — about three characters (≈78 px) wide and five rows (≈256 px) tall — beside the 64x64
box, which is the *square* in the P a human sees. `nz` rose **96** samples where the band predicts 4,960,
and the copy carried 3 of them. So the height is honoured and the **width is clipped to about a sixteenth
of the surface**, or the fragments are being rejected across the rest of each row.

**The prediction failed and it is recorded as a failure.** §7.121 predicted a band of 4,960 samples and a
`dst_nz` near 44. The reading is 96 and 4. What the boot establishes is narrower and still worth having:
a GPU draw aimed at the compositor's surface reaches the panel, and the rasteriser does not draw the
rectangle the vertex page asks for.

**b590 must measure the extent before it changes anything.** Two lines, both free: the source sample
already leaves `op2_fb_samp_x0..y1` set (b588's verdict printed them; b589's did not), and
`op2_fb_ascii_surface(tgt, "band")` right after the draw turns the shape into 40 rows of text at the
moment it is drawn. Candidates to separate with that reading: the vertex x (a float, written verbatim),
`GRAS_SC_SCREEN_SCISSOR`, and the `(w >> 5) << 4` field at :14020 — a 1242 there is 38, and 38<<4 is 608,
not 78, so the scissor is the likelier of the two.

## §7.124 — b590: the band is 32 px of a 1242-px quad, and the control draw says why

Image `out/b590-b1.img` sha256 `bb41d380510df71ba9c117ea46a164f33a612a4f6c7d5a2b2d400c7f7bbbe8ab`.
Capture `/tmp/b590-live.log`, 795,903 B, one `##### SESSION`, no panic, 122 control draws reading
`{0, 2048, 4096}`. The console stopped writing at `timer tick: 156500` with the kernel alive -- §7.120's
open issue, not a fault of this boot.

**What changed: the instrument, not the draw.** Rows 0..255 of the target are filled with `0xffab12cd` — a
value no program in this driver produces — before the draw, and every pixel is classified after it: `ours`
(fragment colour), `zero` (a black write), `other` (a blend or a third writer, value printed), `untouched`
(the sentinel). The extent is the bbox of everything that is **not** the sentinel, so it does not depend on
the colour at all. That is the one thing §7.123 could not do: its `+96` non-zero samples are equally
consistent with **32 px of cyan** and **1242 px of black**, and no reading of that capture separates them.

```
OP2 FB: b590 before: surface 2 1242x2208 bpr 5120 nz 212/43056 content x 0..1240 y 0..56
OP2 FB: b590 sentinel 0xffab12cd into rows 0..255 of 1242 columns, bpr 5120
OP2 GPU8916 F4b-2b: b587 M3 surface 2 box 64 phys 0x978f9000 landed 4 changed 2048/4096
    first 0xff78ffff rows 0..63 cols 0..31 outside 1 us 905 lock 1 waited 0 band 1242x256
OP2 FB: b590 after: nz 4992/43056 content x 0..1240 y 0..248
OP2 FB: b590 written x 0..31 y 0..255 (32x256) -- ours 0 zero 0 other 8192 untouched 309760
OP2 FB: b590 other first ff78ffff/8192 00000000/0 00000000/0 00000000/0
OP2 FB: b590 map r0|#+..............................................|
```

**P1 confirmed, P3 excluded.** 8,192 px written = exactly 32 x 256, all `0xff78ffff`; **309,760 px untouched
and 0 px black**. So the fragments were never generated beyond x=31 — this is a clip, not a colour, and the
height (256 of 256) is honoured. §7.123's inference is now a measurement, and the number is 32, not "about
78" and not "a sixteenth".

**The falsifier is in the same submission.** The control draw, into the driver's own **64x64** page at pitch
256 — a different surface with a different width — read `changed 2048/4096` too:

```
OP2 GPU8916 F4b: control into the driver's own page 0x91b95000: fences 4/4 changed 2048/4096
    outside 0 first 0xff78ffff (prefill 0xcdcdcdcd)
```

A clip identical on a 1242-wide surface and a 64-wide one **cannot be a property of either target**. That
kills every geometry theory in one line: the pitch, the width, `BIN_WIDTH` (`(w>>5)&0xff)<<4`, the bin
size, the viewport, and the vertex x. The only per-draw state here that bounds x is
`GRAS_SC_SCREEN_SCISSOR` (0x2074), and it is written from `gOP2C3ScissorW`.

**And that global is leaked.** It is set to `A306_OVERLAP_SPLIT` (32) by the overlap test's second draw
(`:21372`) and cleared **only on the failure path** (`:21377`). On success it outlives its draw:

- 120 of the sweep's 122 draws into surface 2 read `changed 2048/4096 box r0-63 c0-31` — this scissor
  working as designed;
- the last submission before the band was `arm 120 pair 1` (`b580 ARM arm 120 pair 1 seq 244`), i.e. the
  branch that sets it;
- `waited 0` on the band's own line, so the sweep was idle and the band inherited the state rather than
  racing it;
- b588's M3 box read `changed 4096/4096` (full width) because it ran **mid-sweep** with `waited 1`, right
  after a pair-A draw where the scissor is 0. Same code, a different leftover.

That is the b560 shape of defect exactly: **a global that outlives its draw**, and it is why b589's band
drew 32 px of a 1242-px quad.

**The panel is the fourth witness, and the photograph of it is the fifth.** User report: *"starting top
left cyan vertical bar 10%, purple/magenta 90% to end"*, then a photograph (`color-band.jpeg`). The violet is
the sentinel — 1242 rows of it — so **the 1242 -> 480 copy carries the full width**, which is a new fact:
b589 could not tell a narrow draw from a lossy copy, and this boot separates them.

The photograph was decoded and measured rather than read (1200x1600, PNG via `zlib`, 100 rows through the
band):

| | photo px | maps to |
|---|---|---|
| cyan strip | median **16** (min 0, max 17) | 16 / 1.21 = **13.2 panel px** |
| band width | median **580** | 580 / 1.21 = **479 panel px** = the full width |
| ratio | **2.76 %** | 34 source px, against the log's 32 |

1.21 is 580 photo px per 480 panel px. The prediction from the log is 32 source px -> 12.4 panel px -> 15.0
photo px, and the measurement is 16. So **the photograph agrees with the probe to within one photo pixel**,
and the "10 %" in the verbal report was an estimate on a 13-px bar — recorded as an estimate, superseded by
the measurement. The structure (a narrow strip at the top left, the full-width band behind it) is P1, and
the band's height in the photograph is 128 px of a ~1100-px panel = 11.6 %, against 256 of 2208 = 99 panel
rows = 11.6 %.

**An instrument defect, named rather than folded in.** `op2_fb_band_ours()` tested R in bits 0..7 and B in
bits 16..23, i.e. it read the dword as RGBA. The fragments are **BGRA** in memory (RULES, from b554:
"0xffff0000 is RED, byte 2"), so `0xff78ffff` — B=ff G=ff R=78 A=ff — was counted as `other` and printed as
`other first ff78ffff/8192`. That is a **label, not a measurement**: the extent, the untouched count and
`changed` were all correct on that boot, and the value it printed is the fragment colour to the byte. The
predicate is fixed for b591; the b590 capture is re-sliced through `tools/b590-verdict.py`, which relabels
from the printed value and says so, rather than re-flashing a boot to correct a bucket.

**b591, pre-registered.** One statement: `gOP2C3ScissorW = 0U` after the pair draws, at the leak — not in
the band's entry, because the leak is that line's fault and a draw must not leave state the next draw did
not ask for. Every caller sets all three before its own draw, so it is inert for the sweep; the boot
re-measures that rather than assuming it.

| reading | prediction |
|---|---|
| `b591 BAND SCISSOR x 0 w 0 h 0` | the override is clear at the band |
| `written` | `x 0..1241 y 0..255`, ours 317,952, zero 0, other 0, **untouched 0** |
| `changed` | 4096/4096 (and the control 2048/4096 — the control's clip is the pair's own business) |
| panel | an **all-cyan** top band, 480 x ~99, and **no violet anywhere** |

If `written` is still 32 px while the scissor line reads 0, the clip is not the scissor, and the next
candidates are the vertex `x` (a verbatim float) and the rasteriser state that b590 could not separate.

## §7.125 — b591 boots and draws; the capture was lost, and the loss was ours

Image `out/b591-b1.img` sha256 `bc9db6ddf9b028aa96592c2529228b58e76ac1cbe346abe86fada6782249e08d`.
One statement changed the driver: `gOP2C3ScissorW = 0U` after the overlap test's two draws (`:21387`), at the
leak rather than in the band's entry; plus b590's `ours` predicate corrected to BGRA (a label, §7.124); plus a
`b591 BAND SCISSOR x %u w %u h %u` line that prints the inherited state before the draw uses it. Preflight
proven both ways — b591-b1 rc=0, b590-b1 rc=1 (the marker is measured absent from b590's image).

**The band's result is UNMEASURED, and this section does not claim one.** The boot ran, the sweep ran, the
draw ran — and the capture stopped at 7,935 bytes, mid-token, at `OP2CPU(1): ACC map begi`. That is a
truncated tail, so it names no side that cut it (§RULES). The bookkeeping that classifies it is a *re-probe*
of the same phone:

```
22:28  timer tick: 126000  reads=957465 multi=11657 pc=0xfffffff00716876c
22:30  timer tick: 163500 ... 164500
       OP2 FB: b476 no swap for 271 s -- scan shows 2, was 2 (nz~4992)
       VivoTouch: F11 alive n=1260 changes=6
```

The kernel had been alive the whole time. So the boot did not hang at CPU1, the sweep was not skipped, and
the panel has been carrying whatever the band drew since vsync ~1810.

**What actually cut it: `tools/m2-capture.py` gave up on 90 s of silence.**

```python
if got and time.time() - last > 90:
    break
```

The console stalled between `ACC map begi` and `ACC map ok`; the tool broke out of the session, closed the
port and — with no port present at that instant — never reopened it. **A stalled console that resumes on the
same fd and a reset are different events, and `os.path.exists` is what tells them apart.** The tool now marks
a long silence (`##### SILENCE > 90 s: the port is still here, so this is a stalled console and NOT a reset
-- still reading #####`) and keeps reading; a session ends only when the port goes away or the window closes.

**This reframes the standing open item.** MEMORY has carried "the console goes silent with no panic" since
b556 with five boots behind it (b556 580 s, b557 700 s, b558 400 s, b559 40 s, b585 2 breaks), and every one
of those was read as a *console* stall with the kernel alive. That much is still true — but at least this
instance is a stall that **recovers**, and our reader was converting a recovery into a lost capture. The test
that separates the two is now cheap and is in the tool: a silence with the port present is a stall; a silence
with the port gone is a reset. b556/b557/b558/b559/b585 should be re-read with that in mind before the item
is called a driver problem.

**What the next boot must produce** (§7.124's table, unchanged): `b591 BAND SCISSOR x 0 w 0 h 0`,
`written x 0..1241 y 0..255` with ours 317,952 and **untouched 0**, `changed 4096/4096`, and a panel that is
all cyan with no violet. Nothing about this boot narrows those predictions — it only shows that the image
runs and that the measurement is one capture away.

## §7.126 — b592: eight reps, the scissor clear, the band still 32 px — and the control full

b591's capture was lost (§7.125), so its one-line fix had never been *measured*: the boot ran, the panel
showed a band, and no number existed. b592 changes nothing about the draw and makes it happen eight times,
so that the measurement no longer depends on a single tick arriving at a console that is listening.

**The result, and it is a negative one.** Eight reps, all identical:

```
b592 rep 1..8 of 8 at vsync 2145 / 3610 / 5410 / 7210 / 9010 / 10810 / 12610 / 14410
b591 BAND SCISSOR x 0 w 0 h 0            (all eight)
b590 written x 0..31 y 0..255 (32x256)   (all eight)  ours 8192 zero 0 other 0 untouched 309760
b587 M3 surface 2 ... changed 2048/4096 first 0xff78ffff rows 0..63 cols 0..31
control into the driver's own page: fences 4/4 changed 4096/4096
panel_nz=49/412  dst_nz=49/412  surface_nz=4992/43056   (unchanged from b590)
```

**b591's prediction failed, and it failed in the one way §7.124 said would cost the most and teach the
most.** The scissor reads `x 0 w 0 h 0` on every rep — the fix took, the override is gone — and the band is
still 32 px. So the clip was never the screen scissor.

### The falsifier inverted, and that is the whole finding

b590's argument was: the band was clipped to 32 on a 1242-wide target **and the control was clipped to the
same 32 on a 64-wide target**, and a clip identical on two targets of different widths cannot be a property
of either, so it is shared state.

b592 has the same instrument pointing the other way. The control now reads **4096/4096** — all sixty-four
columns — where b590 read 2048. **b591's clear changed the control and did not change the band.** That
dissociation is the result:

- the shared scissor *was* the control's clip, and b591's fix is real and is now proven;
- the band's 32 px is therefore a property of **the band's own draw**, and every shared-state explanation
  of it — the leaked global, and with it the whole family of "the previous draw left something behind" —
  is excluded by measurement rather than by argument.

That also retires b590's inference cleanly: the two draws were not clipped by one value after all. They
coincided at 32 because the shared scissor was 32 and the band's own limit is *also* 32 — the same number
from two different places, which is why one fix could move one and not the other.

### The instrument that had to be fixed before it could measure

The first version of this boot repeated the draw every **600** ticks, four times. `OP2_FB_VSYNC_US` is
16667, so that is ten seconds, and four reps at 30/40/50/60 s would have sat **entirely inside** the console
stall that ate b591 — a stall that did not end until ~126 s. A repetition whose whole span is shorter than
the outage it exists to survive buys nothing, and it would have looked exactly like a resilience fix.

The b590 capture settles the spacing: its draw landed at vsync 2153 about 36 s in, and its 3600-tick
timeline lines (`OP2 FB TL min1..min5`) are ~62 s apart, so ~58 Hz. The build was redone at **1800 ticks ×
8** — 30 s to 240 s — before anything was flashed. b587's comment saying "about 39 s at 15 Hz" is wrong by
a factor of four and is corrected where it is used.

**One number still does not close.** Rep 8 fired at vsync 14410, and the capture's own `timer tick` counter
reads 191000 when the port goes away — so 14,410 vsync ticks completed in at most 191 s, i.e. ≥75 Hz, where
16667 us says 60 Hz. Either the vsync timer fires faster than its timeout, or `fVsyncCount` advances more
than once per fire, or `timer tick` is not milliseconds. This does not touch the measurement — all eight
reps fired and all eight agree — but it means the wall-clock column of the table above is approximate, and
the next boot should print both counters on the same line rather than leave two clocks disagreeing in
silence.

### What is left, and it is now a short list

The band's own draw declares, in code, everything that could bound x. For a 1242-wide band:

| field | value for 1242 × 256 | value for the 64 × 64 control |
|---|---|---|
| vertex page | `(0,0) (1242,0) (0,256)` | `(0,0) (64,0) (0,64)` |
| `RB_FRAME_BUFFER_DIMENSION` | `1242 \| 256<<14` | `64 \| 64<<14` |
| `GRAS_SC_SCREEN_SCISSOR` TL/BR | `0` / `1241 \| 255<<16` | `0` / `63 \| 63<<16` |
| `GRAS_SC_WINDOW_SCISSOR` (0x2079) | from `gOP2C3Geom` | from `gOP2C3Geom` |
| `RB_RENDER_CONTROL.BIN_WIDTH` | `((1242>>5)&0xff)<<4` = **608** | `((64>>5)&0xff)<<4` = **32** |

Every one of those is computed, not measured. Two are worth naming before the next boot because they are
the only ones whose *unit* is ambiguous in this file's own comments:

- **`BIN_WIDTH` is 32 for the control and 608 for the band.** 32 is also the number the band is clipped to,
  and the coincidence is not evidence — but it is exactly the kind of coincidence that has cost this
  project a boot before (§7.116: a control inside the population under test). The field is packed `>>5`
  with the comment "takes the target's width in PIXELS", and no boot has ever read the register back.
- **`GRAS_SC_WINDOW_SCISSOR`** is written from `gOP2C3Geom` on every draw and has never been read back
  either; b359 wrote it and measured nothing.

### What the next boot must do

Not another theory. **Print the five values above for the band's own submission** — the geometry word, both
scissors' TL/BR, `rbrc`, and the first six floats of the vertex page as bit patterns — and print the same
five for the control in the same boot. A table with both sides filled in answers the question by inspection;
the current table has one side computed from source and the other side absent.

The panel is the second witness and it is unchanged: 49/412 with a narrow cyan strip on violet, which is
what a 32-px draw downsampled to 480 looks like and is not what a 1242-px draw looks like.

## §7.127 — b593: the band has never had a draw of its own

§7.126 ended with a list of five computed fields and the instruction to print them for the band *and* the
control in one boot. b593 does that, and the answer is not in any of the five.

### What the boot printed

Eight reps, each producing two submissions — the control, then the band. Every rep is identical, so one
rep is the table:

```
b593 DECL #1 geom 64x64    pitch 256   numIdx 6 idxMax 5 verts 6
b593 EMIT #1 fbdim 0x00100040 scr 0x003f003f win 0x003f003f rbrc 0x00000020 buf 0x00100008
b593 PAGE #1 phys 0x91b70000 d0-5 00000000 00000000 449b4000 00000000 00000000 43800000

b593 DECL #2 geom 1242x256 pitch 5120  numIdx 6 idxMax 5 verts 6
b593 EMIT #2 fbdim 0x004004da scr 0x00ff001f win 0x00ff04d9 rbrc 0x00000260 buf 0x01400008
b593 PAGE #2 phys 0x91b70000 d0-5 00000000 00000000 449b4000 00000000 00000000 43800000
```

Read against the prediction written in `tools/b593-run.sh` before the flash:

| field | predicted | measured | |
|---|---|---|---|
| control fbdim / scr / win / rbrc / buf | `00100040 003f003f 003f003f 00000020 00100008` | identical | ✓ |
| band fbdim | `0x004004da` | `0x004004da` | ✓ |
| band **win** scissor | `0x00ff04d9` | `0x00ff04d9` | ✓ |
| band rbrc / buf | `0x00000260` / `0x01400008` | identical | ✓ |
| band **scr** scissor | `0x00ff04d9` | **`0x00ff001f`** | ✗ |
| vertex page d2/d3 | `449b4000` / `00000000` | `449b4000` / `00000000` | ✓ |

**Four of the five declared values are exactly right and the fifth is exactly the defect.** `0x00ff001f` is
`y2 = 255, x2 = 31`. The geometry is 1242 wide, `RB_FRAME_BUFFER_DIMENSION` says 1242, the window scissor
says 1241, and the vertex page holds `449b4000` = 1242.0 — the page was built from the arguments, which was
the open question §7.126 could not answer.

### The one line that produces it

```c
const uint32_t sw = (gOP2C3ScissorW != 0U) ? gOP2C3ScissorW : gOP2C3Geom->w;
const uint32_t br = (gOP2C3ScissorX + sw - 1U) | ((sh - 1U) << 16);
```

`br` has x2 = 31, so `sw` was **32** — while `gOP2C3Geom->w` was 1242 in the same submission (DECL #2 says
so, and DECL is printed in the same function, a few hundred lines later). The override was therefore
**non-zero for this draw**, and there is exactly one writer of it: `gOP2C3ScissorW = A306_OVERLAP_SPLIT`
(32), inside the F5 overlap test's pair block.

### Why the band entered that block

`gOP2Overlap` is **sticky**. It turns on at the first arm past `A306_OVERLAP_ARM` (`:4197`) and is never
cleared, because the F5 test owns every draw for the rest of the boot. The M3 band draws after the sweep,
from the framebuffer's vsync workloop, on `gOP2FsArm == 0` — and the pair block's condition was
`if (gOP2Overlap)`, with no arm test. So the band was drawn **as the overlap test's second quad**, and that
quad is clipped to 32 px on purpose: the whole point of F5 test 3b is "draw 2 covers only the left half".

**The band has never had a draw of its own.** The 32 px was never a leak, a latch, a driver bug or a
rasteriser fault. It is the F5 experiment's own scissor, applied to a draw that had nothing to do with F5.

### What this corrects, in place

- **§7.124's mechanism was wrong.** `gOP2C3ScissorW` was not inherited from `arm 120 pair 1`; it was set by
  the band's own submission, one line before the scissor was written. The observation ("the value was 32")
  and the measurement (8,192 px, 309,760 untouched) both stand; the attribution does not.
- **§7.126's dissociation was right and its conclusion was one step short.** The control *did* move from
  2048 to 4096 when b591 cleared the global, and the band *did not* — because the control runs **before**
  the pair block and the band runs **inside** it. "The clip is a property of the band's own draw" was
  correct; "and therefore downstream of the declaration" was not.
- **b591's clear is kept.** It is correct hygiene — a draw must not leave state the next draw did not ask
  for — and it is what made the control full. It simply cannot reach the band, which sets the global again
  after entering.
- **b590's falsifier reading needs one more clause.** "A clip identical on a 1242-wide and a 64-wide target
  cannot be a property of either" is sound in general, but here the two draws were not clipped by the same
  thing: the control was clipped by the leaked global at entry, the band by the same global set again
  inside. Two writers, one value, one boot. That is why clearing one writer moved one draw.

### The fix, and it is one condition

```c
if (gOP2Overlap && gOP2FsArm) {     /* was: if (gOP2Overlap) */
```

This is the gate the F5 name test twelve hundred lines above already uses (`:21218`), and it is the
semantics both experiments actually have: a pair is two **arms**. With it, the band falls to the plain
`surface` branch with `gOP2DrawGeom` 1242×256 and the override at 0, so the screen scissor becomes 1241 —
the window scissor's value. Nothing about the sweep changes: arms run with `gOP2FsArm` true.

The boot also prints `b594 BAND PLAIN geom WxH pitch P` on that branch, so the capture says which branch ran
rather than requiring it to be inferred from a number.

### The prediction for b594

```
b594 BAND PLAIN geom 1242x256 pitch 5120          every rep
b593 EMIT #2 ... scr 0x00ff04d9 win 0x00ff04d9    (31 becomes 1241)
b590 written x 0..1241 y 0..255 (1242x256)        ours 317952 zero 0 other 0 untouched 0
b587 M3 surface ... changed 4096/4096             (was 2048/4096)
panel   an all-cyan top band, 480 x ~99, and NO violet anywhere
```

If `BAND PLAIN` appears and `scr` is still `0x00ff001f`, a second writer of the override exists and the next
instrument is to print `gOP2C3ScissorW` at the scissor write itself. If `BAND PLAIN` does not appear, the
gate did not take and the image is not the one this section describes.

### Instrument notes

`gOP2DbgN < 6U` limits **six groups per submission**, and the counter is reset per rep — so all eight reps
print two groups each, not the first three. §7.126's arithmetic ("6 groups = 3 reps") was wrong about this
and is corrected here rather than left to mislead a later reading.

`tools/b590-verdict.py` gained section (G), which pairs each `DECL` with the `EMIT` that follows it and
**refuses** when a submission declares one width and clips to another:

```
REFUSED -- THIS SUBMISSION DECLARES 1242 px AND CLIPS TO 32.
```

b593's capture trips it (rc=1) and b590's does not. That check is the one that would have caught this class
of error three boots earlier: a pixel count is a measurement of the declaration that produced it, and a
verdict that reads the count without the declaration is reading the wrong object.

## §7.128 — b594: the band is 1242 px, and M3's draw is whole

b593 named the mechanism (§7.127) and b594 is the one-condition fix: the F5 pair block is gated on
`gOP2FsArm`, so the band takes the plain `surface` branch. Everything else — eight reps, the same
instrument, the same cmdline — is unchanged, so this boot measures the same thing the last three did.

**Every prediction written before the flash matched.** Eight reps, identical:

```
b592 rep 1..8 of 8 at vsync 2145 / 3610 / 5410 / 7210 / 9010 / 10810 / 12610 / 14410
b594 BAND PLAIN geom 1242x256 pitch 5120
b593 EMIT #2 fbdim 0x004004da scr 0x00ff04d9 win 0x00ff04d9 rbrc 0x00000260 buf 0x01400008
b590 written x 0..1241 y 0..255 (1242x256) -- ours 317952 zero 0 other 0 untouched 0
b587 M3 surface 2 ... landed 4 changed 4096/4096 first 0xff78ffff rows 0..63 cols 0..63 band 1242x256
control ... changed 4096/4096
```

| predicted | measured |
|---|---|
| `BAND PLAIN` on every rep | every rep |
| `scr 0x00ff04d9` (31 → 1241) | `0x00ff04d9`, equal to `win` |
| `written x 0..1241`, ours 317,952 | exactly that |
| untouched 0, zero 0, other 0 | 0, 0, 0 |
| `changed 4096/4096` (was 2048) | 4096/4096 |
| all-cyan panel, no violet | for the eye, below |

Every sampled row reads `x 0..1241 ours 1242 zero 0 sent 0`, and the 48-column map is solid `#` on all
eight rows. **Not one pixel of the band is left at the sentinel** — the quad covered the whole width, so
this is a draw, not a clip and not a colour.

### M3's acceptance criterion was wrong, and the boot says so

`docs/10` states M3 as *"`panel_nz` is a large fraction of 43056 instead of 456"*. That criterion was
written before the sentinel existed, and the sentinel makes it uninformative:

- `surface_nz` reads **4992/43056 in b590, b592, b593 and b594 alike**. It did not move when the band went
  from 32 px to 1242 px, because the sentinel fill is 1242×256 = 317,952 px → 4,968 stride-8 samples, and
  the fill has been full width since b590. `4992` is the sentinel, not the band.
- `panel_nz` reads **49/412 in every one of those boots** for the same reason: 412 samples at stride 997
  over 480×854, and 11.6 % of the panel is non-zero because the *violet* covers the band's rows. Cyan
  replacing violet changes the colour and not the count.

So the nz numbers were never measuring the thing M3 asked about. **The extent is the measurement**, and it
moved: 8,192 px → 317,952 px, `changed` 2048 → 4096, `scr` 31 → 1241. M3's criterion should be restated as
the extent of a textured draw over the full surface width, which b594 satisfies, rather than as an nz
fraction the sentinel dominates.

The panel is now the only remaining witness, and it is a colour question rather than a count: the top
256 rows of the 1242×2208 surface are all `0xff78ffff` and contain no sentinel, so the band must appear
**all cyan with no violet in it**, 480 × ~99 px at the top of the panel. If violet is still visible there,
the copy is not carrying the region the probe read, and that is a different defect from any of b589–b594.

### What did not change, checked rather than assumed

- The boot's draw 0 still reads `changed 0/4096 first 0x80808080 ARM where 99 prog 0` — byte-identical in
  b592, b593 and b594. It is `drawBootProbe`, it runs before any arm, and it is not a regression.
- 127 control draws read `4096/4096` across the boot, so the sweep is unaffected: arms still take the pair
  path (`gOP2FsArm` is set immediately before each arm's `drawSurface` and cleared at the `done:` label in
  `OP2AGX.cpp`), and the band cannot nest inside an arm because both hold `gOP2DrawLock`.
- No panic, one session, and the capture ran to its full 720 s.

### The scaffolding this retires

The b590–b593 diagnostic layer did its job and its value is now in the record, not in the code: the
sentinel fill/probe, the DECL/EMIT/PAGE instrument, the rep loop and `b591 BAND SCISSOR`. They cost a
draw and a console line per rep and they answered a question that is closed. They should be removed in one
deliberate round — after the panel is confirmed — rather than left to accumulate as the next reader's
false lead, which is what §7.116 and §7.127 both warn about.

## §7.129 — b595: the retirement round, and the clock item closed

§7.128 ended with M3's draw whole and one instruction: retire the scaffolding that answered the 32-px
question, in one deliberate round, once the panel confirms. b595 removes and adds nothing to the draw. It
also closes §7.126's open clock discrepancy, because that needed one line and this was the boot to spend.

### What was removed, and what was deliberately kept

| removed | why it could go |
|---|---|
| `b593 DECL` / `EMIT` / `PAGE` (3 lines per submission, 2 per rep) | it named the field that said 32 (§7.127). That question cannot be asked again, and §7.116's lesson is that a diagnostic which outlives its question becomes the next reader's false lead. |
| `b591 BAND SCISSOR` | b594 removed the *mechanism* it watched for: the pair block cannot run for a non-arm draw, so the state it printed cannot be wrong in the way it existed to catch. |

| kept | why it is not scaffolding |
|---|---|
| b590 sentinel fill + probe | **the fill is not optional.** Without it a later rep reads the previous rep's cyan, so rep 1 would be a real measurement and reps 2..8 would be echoes of it. Eight reps would silently become one, and the agreement check would pass by construction. |
| `b592 rep` × 8 | the console lost b591's single draw and has now lost b595's last two; a repetition is the only defence that does not depend on the console. |
| `b594 BAND PLAIN` | one line, and it is the statement of *which branch ran*. The two failure modes — a 1242-wide band with a correct scissor, and a 32-wide one — are identical without it. |
| `b587 M3 surface ... changed` | the guard. A band clipped to 32 again reads `2048/4096`, so the regression is caught by the measurement rather than by a witness to the state that causes it. |

### The result: indistinguishable from b594, which is the whole point

Six of the eight reps were captured before the console went away (§ below). All six are identical:

```
b592 rep 1..6 of 8 at vsync 2261 / 3610 / 5410 / 7210 / 9010 / 10810
b594 BAND PLAIN geom 1242x256 pitch 5120
b590 written x 0..1241 y 0..255 (1242x256) -- ours 317952 zero 0 other 0 untouched 0
b587 M3 surface 2 ... changed 4096/4096 first 0xff78ffff rows 0..63 cols 0..63 band 1242x256
```

`written x 0..1241`, ours 317,952, zero 0, other 0, untouched 0, `changed 4096/4096` — every field the
same as b594, and **zero occurrences of `b593` or `BAND SCISSOR` in the capture**. The map is solid `#` on
all eight rows and every sampled row reads `x 0..1241 ours 1242 zero 0`. Verdict P2, rc=0, no panic, one
session.

That is what a retirement round has to show: deleting five stores and two print blocks from the stream
builder changed no number. If `changed` had moved, one of those stores would have been load-bearing, and
that is exactly what this boot existed to rule out.

Rep 1 fires at vsync **2261**, not 1810. The gate is a lower bound (`count >= at + n*period`) and also
requires a present to have happened, so the first qualifying tick is the first one after 1810 with a
surface to draw into. Not a defect — but it is why the rep deltas are 1349 then 1800, and a later reader
comparing them to the period should know that before concluding anything.

### The clock item, closed — and the earlier inference was wrong

§7.126 recorded that rep 8 fired at vsync 14410 while the capture's `timer tick` read 191000 at port-loss,
"implying ≥75 Hz against `OP2_FB_VSYNC_US` 16667", with two counters in two files and no boot that printed
both. b595 prints both on the rep line, and adds a third, independent clock: `no swap for N s` is
`idleTicks / 19200000` — the 19.2 MHz architected timebase, which is neither of the two counters.

| | value |
|---|---|
| `no swap for 13/23/34/44 s` preceded by `timer tick` 33000/39000/45000/50500 | **~565 vtimer interrupts per second** |
| rep deltas, ticks per 1800 vsyncs | 16958, 16179, 16602, 16843 → **9.25 ticks per vsync** |
| therefore | 565 / 9.25 = **61 Hz** |

**The vsync is 60 Hz, `OP2_FB_VSYNC_US` 16667 is correct, and the "≥75 Hz" was an artifact of reading
`timer tick` as milliseconds.** The counter increments per vtimer interrupt at ~565 Hz, so 191000 ticks is
≈ 338 s, not 191 s — and 338 s comfortably contains rep 8 at vsync 14410 (= 240 s). Two counters that
disagree in silence usually means one of them is not in the units it looks like.

The arithmetic also confirms §7.128's wall-clock column rather than correcting it: 1800 ticks at 60 Hz is
30 s, so the eight reps span 30 s to 240 s, which is what that section said. The rep deltas are noisy by
about 5 % (16958 vs 16179 for the same nominal 1800) because `op2_timer_tick_count` is read live at print
time rather than sampled atomically with `count` — so the per-rep ratio should not be read to three
decimals, and the mean is the number.

### What (G) became, and what it can no longer do

(G) paired each submission's `DECL` with its own `EMIT` and refused when a submission declared one width
and clipped to another. With those lines gone it moved to **(A3)**: the width `drawSurface` was *asked*
for — `band WxH` in the GPU line, which survives — against the width the probe found *written*.

- b594 and b595: `asked 1242, wrote 1242` — nothing clipped this draw.
- b592: `CLIPPED: asked for width 1242, wrote width 32` — the same finding (G) made, from two lines
  instead of six.

**(C) could never have covered this**, and it is worth stating because it was the first thing I reached
for: (C) predicts `changed` from the *measured* extent, so a clipped draw agrees with itself. The
declaration is the only second opinion, which is why (G) had to exist and why its replacement has to be
this comparison rather than a stricter (C).

(A3) **reports rather than refuses**. A clipped draw is a true measurement of a clipped draw, and b592's
P1 was a correct reading of one; refusing would destroy the ability to read the captures that established
the mechanism. A regression is still caught, by P2, which requires the full declared width.

What is genuinely lost is the ability to name *which* of the five fields disagreed. That is worth one boot
when a clip appears, and not worth a line per draw on every boot in between — and it is recoverable: the
five stores are four lines of code, in git at `5a71f0c`.

### The console went away at about 200 s, and that item is still open

Session 1 ran 08:30:27 → ~08:34 and the port disappeared after rep 6 (vsync 10810 = 180 s). No panic:
`panic 0`, `abort() 22`, one session. The capture tool classified it correctly — `SILENCE: the port went
away`, which is the *reset* branch, not the `SILENCE > 90 s: the port is still here` stall branch — so the
USB device genuinely left the bus rather than the console going quiet on a live device.

Two facts, recorded rather than resolved:

- **b594 ran the full 720 s and delivered 8 reps; b595 delivered 6 and lost the port at ~200 s.** That
  looks like a candidate regression from the removal — and the captures already in hand exclude it:
  **b592, which carried the whole instrument, also lost the port** (after all 8 reps, at ~338 s by the
  clock arithmetic below), while b593 and b594 kept it for their full windows. Port loss is therefore
  intermittent and pre-existing, and it is not the retirement's. What remains true is that b595's loss came
  earlier than any recent boot's.
- The known item (b556 580 s, b557 700 s, b558 400 s, b559 40 s, b585 3 sessions) is intermittent, and
  200 s is inside its observed range.

The measurement does not depend on resolving it: the reps are independent, so 6/6 agreeing is 6 independent
readings, and rep 1 already shows the full band. **A diagnostic boot is not needed to clear the retirement
— b592 is that boot, and it was run before the change.**

### Where M3 stands

`docs/10`'s M3 is satisfied as an extent: a textured quad drawn over the full 1242-px width of the surface
the compositor copies, measured at 317,952 px, on every rep of two consecutive boots. The one thing no
counter in this port can answer is whether the panel shows it, and that is answered by looking: **an
all-cyan top band, 480 × ~99, with no violet anywhere in it.**

With the scaffolding gone, what remains behind `op2gt=1` is the minimum that can still fail: one band, one
sentinel, one probe, one line of verdict input. That is the shape it should keep.

### The panel witness, and M3 closed

The last section above left one question to the eye. The answer, on b595:

> **"currently i see cyan only 480x99"**

Read against the prediction registered before the flash — *an all-cyan top band, 480 × ~99, and NO violet
anywhere in it* — that is an exact match on both numbers, and it settles three things at once:

- **The band reaches the panel.** 256 rows of the 1242 × 2208 surface is 256/2208 × 854 = **99.0 panel
  rows**, and the measurement was 256 rows; the observed height is 99. A clip to 32 px would have been 99
  rows tall and 12 panel columns wide, which is not what is there.
- **The 1242 → 480 copy carries the full width.** 1242 px downsampled to 480 gives 480 — the whole panel
  width — so a *narrow* draw and a *lossy* copy are now distinguished by the same observation. §7.124 used
  the photograph to argue this; this is the same argument made by the finished draw.
- **No violet anywhere** means the sentinel that filled rows 0..255 is entirely covered by cyan. The band
  did not merely exist in memory; it covered the region it declared, which is the extent result arriving
  through a second, independent path.

**M3 is closed.** Its criterion in `docs/10` was written before the sentinel existed and has been corrected
there: `panel_nz` is a large fraction of 43,056 *because the sentinel is*, and it read 49/412 in b590,
b592, b593 and b594 alike while the band went from 32 px to 1242 px. The replacement is the extent
(317,952 px of cyan, `untouched 0`, `changed 4096/4096`, 6/6 reps on two boots) **plus** the panel showing
structure rather than a flat fill — which is what `docs/10` asked for in its second clause all along. The
count was the clause that could not work.

## §7.130 — b596: 512 rows, and the layer's height is the geometry's

M3 checked 1242 × 256 → 480 × 99 once. One check cannot distinguish "the height follows the vertex
page" from "256 happened to land on 99 rows", and the second would mean the extent is produced somewhere
other than where this driver thinks it is — a doubt every M4 layer would inherit. So b596 changes one
constant, `OP2_FB_BAND_ROWS` 256 → 512, and nothing else.

**Every prediction matched, on all eight reps** (this boot's console survived its full window, unlike
b595's):

```
b592 rep 1..8 of 8 at vsync 2257 / 3610 / 5410 / 7210 / 9010 / 10810 / 12610 / 14410
b594 BAND PLAIN geom 1242x512 pitch 5120
b590 written x 0..1241 y 0..511 (1242x512) -- ours 635904 zero 0 other 0 untouched 0
b587 M3 surface 2 ... changed 4096/4096 first 0xff78ffff rows 0..63 cols 0..63 band 1242x512
```

| predicted | measured | |
|---|---|---|
| `BAND PLAIN geom 1242x512` | `1242x512`, pitch 5120 | ✓ |
| extent 1242 × 512 = 635,904 | `ours 635904`, `untouched 0`, `zero 0`, `other 0` | ✓ |
| `changed` still 4096/4096 | `4096/4096` | ✓ |
| panel ~198 rows | for the eye, below | — |

**The height is the geometry's.** The vertex page, `RB_FRAME_BUFFER_DIMENSION`, both scissors, the pitch
and the sentinel fill are all derived from `bh`; doubling `bh` doubled the extent exactly (317,952 → 635,904
= 2 × 317,952), and `untouched 0` says the fill and the draw agree about the rectangle to the pixel. That
is axis-aligned scaling in y as a property of the driver rather than an anecdote about one boot.

`changed` staying at 4096/4096 is the second half of the prediction and it is the useful one: the
measurement window is still 64 × 64, so a boot reporting 8192 would have meant the window moved — a
different boot than this one. It did not.

### The instrument this exposed, and it is mine

`op2_fb_band_probe()` samples six fixed rows — `{0, 1, 63, 64, 128, 255}` — chosen when the band was 256
rows. **On a 512-row band none of them is above 255**, so the row evidence stops halfway through the
extent it is supposed to describe.

This does not weaken the result — `untouched 0` is computed over the whole `bh` rectangle, and the panel is
the second witness — but a reader comparing the row lines against `y 0..511` would be right to ask why no
row past 255 appears, and the answer should be in the record rather than left to be rediscovered:

- the row list is a **sample**, not the measurement; the measurement is the extent, which covers the
  rectangle the fill covered;
- the sample was sized for the rectangle it was written against, and the rectangle changed;
- the next round that touches the probe should make the row list a function of `bh` (e.g. `bh/4`,
  `bh/2`, `bh-1`) rather than a constant, so it cannot silently stop covering its own subject. **A sample
  set that is fixed while the population grows is §7.116's shape one level down.**

### What this does not establish

It does not establish *scaling* in the compositor's sense — a layer whose content is resampled to a
different size. It establishes that the extent of a layer is the geometry the driver declares, at a size
it did not have before. That is the precondition for scaling, not scaling.

It also says nothing about two layers. The band is still one quad, one texture state, one submission; M4's
multiple layers need a second texture state in the same frame, and §7.106's per-arm latch means that is one
submission per layer rather than one submission for the frame.

### The panel, and what it must show

**An all-cyan top band, 480 × ~198**, with no violet in it: 512/2208 × 854 = **198.0 panel rows**, against
99 for the previous boot. A band still 99 rows tall would mean the panel is showing a cached or
independently-sized region rather than the layer, and that would be a different defect from any in
b589–b595 — one where the copy, not the draw, decides the size.

## §7.131 — b597: the other texture page changes nothing, and the instrument cannot say why

b597 added a second band on page B (rows 0..255 of the 512-row band) and predicted a 1:1 split. **The
split did not happen, and the result is a negative one worth keeping.**

```
b597 LAYER page 1 1242x256                                   8/8 reps -- the draw RAN
b587 M3 surface ... changed 0/4096 first 0xff78ffff rows 0..0 cols 0..0 outside 0 band 1242x256
b587 M3 surface ... changed 4096/4096 first 0xff78ffff rows 0..63 cols 0..63 outside 1 band 1242x512
b590 written x 0..1241 y 0..511 (1242x512) -- ours 635904 zero 0 other 0 untouched 0
b590 other first 00000000/0
```

Layer B executed on every rep — the `LAYER page 1` line is unconditional and printed before the draw, and
the GPU line for it carries `band 1242x256`, so the geometry reached the stream. What it did not do is
change a single sampled pixel.

### What this boot cannot say, and that is the finding

`changed` counts samples that **differ from what was there before the draw**. Layer A reads 4096/4096
because the sentinel (violet) was there and cyan replaced it. Layer B reads 0/4096 — and that value is
produced by **two different worlds**:

1. page B produced the same cyan layer A had already written there, or
2. page B produced nothing at all.

The sentinel fill happens **before layer A**, so by the time layer B runs the region under it is already
cyan. Both worlds leave cyan. **The instrument was built to detect a colour that was not there; it cannot
detect a draw that reproduces the colour that is.** That is my defect, not the driver's, and it is the
same shape as §7.124's label error: the number is right and the question is wrong.

### What it does say, and it excludes the page as the colour source

`other first 00000000/0` and `other 0` say no pixel anywhere in the band holds a colour other than the
cyan `0xff78ffff`. So **page B does not change this band's colour.** Two readings survive:

- `gOP2TexB` is not honoured on the band's path (the descriptor is built from something else), or
- the band's fragment program does not sample the texture at all, in which case no page can change it.

The second is supported by the colour itself. `kIr3FsProbe` is documented as constants-only and yields
`0xffbfffff`; page A is green with alpha `0x80`; page B is magenta `0xffff00ff`. The band is
`0xff78ffff` — **none of the three.** So the band's cyan comes from something this file does not name, and
until that is named, no second layer can be given a different colour by choosing a page.

That is now the open question, and it is a better question than the one b597 asked: not "does the page
switch work" but "what is this draw reading".

### The next instrument, and it needs no new buckets

Two changes, both cheap:

1. **Fill the second layer's rectangle with the sentinel AFTER layer A and BEFORE layer B.** Then
   `changed 0` can only mean "wrote nothing" (`untouched 317952` survives) and a cyan result can only mean
   "wrote cyan" (`ours` covers it). The buckets already exist; only the order of the fill moves.
2. **Print what the band's draw reads**: `gOP2C3Prog`, `gOP2TexB`, and the first four dwords of the
   constant block at the address the packet declares. That is four numbers on one line, and it answers
   "where does `0xff78ffff` come from" rather than inferring it from three exclusions.

Point 1 is the one that must happen first, because without it the next boot cannot tell a silent success
from a silent failure either.

---

## §7.132 — b598: the band's colour is the last arm's tag, and the page was never the lever

b597 ended with two worlds and no way to separate them, and with a second defect that was mine: the
sentinel was filled **before layer A**, so layer B's rectangle was already cyan when B ran. An instrument
built to notice a colour that is not there cannot notice a draw that reproduces the colour that is.

### The two changes, both instruments

1. **The sentinel is re-filled between the layers** — after layer A, before layer B. Nothing about either
   draw moves; only the order of the fill. Now `changed 0/4096` can only mean *wrote nothing* (the
   sentinel survives) and a cyan result can only mean *wrote cyan*.
2. **The draw prints what it reads**: `gOP2C3Prog`, `gOP2TexB`, and the first four dwords of the constant
   block at the address the packet declares.

### The result, 8/8 reps

```
b587 M3 surface 2 box 64 ... changed 4096/4096 first 0xff78ffff ... band 1242x512
b598 READS prog 1 texB 0 const 0x3e800000 0x3f000000 0x3ef10000 0x3f800000
b587 M3 surface 2 box 64 ... changed 4096/4096 first 0xff78ffff ... band 1242x256
```

Both draws wrote (`changed 4096/4096`, `untouched 0`), so the fill did its job and layer B is not a
no-op. And layer B is cyan — the same colour — because it runs **the same program with the same
constants**. b597's `changed 0/4096` was a draw that succeeded at reproducing what was already there.

### The decode, field by field

```
c0.x = 0x3e800000 = 0.250000000
c0.y = 0x3f000000 = 0.500000000
c0.z = 0x3ef10000 = 0.470703125
c0.w = 0x3f800000 = 1.000000000

0.470703125 x 255 = 120.029  ->  120 = 0x78
0.470703125 x 256 = 120.500  ->  texel centre 120.5 = texel 120
```

`0x78` is the band's RED byte. The value is not a colour: it is `op2_b582_arm_const(120)`, computed the
same way the sweep computes it —

```
m = ceil(120 * 512 / 255) = ceil(240.94) = 241
j = 7   (241 -> 120 -> 60 -> 30 -> 15 -> 7 -> 3 -> 1)
(127 + 7 - 9) << 23      = 125 << 23 = 0x3e800000
(241 - 128)   << 16      = 113 << 16 = 0x00710000
                           total       = 0x3ef10000   <- exactly what the draw read
```

— and the last line the sweep printed before the band drew is:

```
b584 C arm 120 off 0 c0z 0x3ef10000 expect 0xff78ffff -- the RED byte is the arm
```

The band's `first` is `0xff78ffff`. **The band renders the last arm's tag.** Not a texture, not a blend,
not a page: the number the sweep left in `c0.z`, written into RED by the fragment program.

`prog 1` is `kIr3FsProbe`, which is constants-only and has no sampler at all. That is why b597's page
switch could not move the colour — there is nothing to sample — and it retires the page as a lever for
this draw rather than leaving it "unexplained".

### What this changes for M4

The lever for a second, distinguishable layer is the **constant**, not the page: `c0.z` is the only field
of `c0` that reaches a colour channel. And the mechanism cannot be a poke from outside `drawSurface()`:
`drawPrepare()` writes `c0.z` itself on **every** draw, from `gOP2ArmN` (:6341), so a value written before
the call is overwritten by the code that owns the field. It has to be an override that `drawPrepare()`
reads — one writer, one reader, set and cleared under the draw lock, exactly like `gOP2M3BandW/H`.

### The lesson, and it is the third time

Three exclusions is one short of a mechanism. b597 argued "the band is none of three known colours,
therefore its colour is unexplained"; four numbers that *name the value* ended the argument in one boot.
The cheap instrument was not the clever one — it was the one that printed the field the program reads.

## §7.133 — b599: two layers in one frame, and the second one is white

b598 ended with a lever and no pull: `c0.z` is the only field of the constant block that reaches a colour
channel, and `drawPrepare()` writes it on **every** draw from `gOP2ArmN` (:6341), so a value poked in
before `drawSurface()` is overwritten by the code that owns the field. b599 changes exactly one thing —
`op2_gpu8916_draw_band()` takes a fifth argument, a tag:

```
tag 0    no override -- the sweep's own tag, i.e. bit-identical to b596
tag 255  this ONE draw renders arm 255's constant instead
```

`gOP2BandTag` (:5221) is read at the `c0.z` write and set/cleared on both exit paths of the draw, under
`gOP2DrawLock` — one writer, one reader, the same shape as `gOP2M3BandW/H`. It cannot be a poke because
the field has an owner; it can be an override because the owner can be taught to ask.

**Why 255, and it is arithmetic rather than taste.** `op2_b582_arm_const(255)`: `m = ceil(255*512/255) =
512 = 2^9`, so the exponent is `127 + 9 - 9 = 127` and the mantissa is zero — `0x3f800000`, i.e. `1.0`,
i.e. RED `0xff`, i.e. **white**. White is the one colour `op2_fb_band_ours()` cannot absorb: it requires R
in `0x60..0x90`, so layer B lands in `other` **by name**, not by luck of the threshold.

### The result, 8/8 reps, 16 GPU lines

```
b599 TAG 1242x512 tag 0   -> no override, the sweep's tag: arm 120 -> c0z 0x3ef10000
b599 TAG 1242x256 tag 255 -> c0z 0x3f800000
b584 C arm 120 off 0 c0z 0x3f800000 expect 0xffffffff -- the RED byte is the arm
written x 0..1241 y 0..511 (1242x512) -- ours 317952 zero 0 other 317952 untouched 0
other first ffffffff/317952 00000000/0 00000000/0 00000000/0
row 0/64/128/192     x 0..1241 ours 0    zero 0 sent 0
row 256/320/384/448  x 0..1241 ours 1242 zero 0 sent 0
```

Predicted before the flash: `ours 317952` + `other ffffffff 317952` + `untouched 0`. Measured: the same
numbers, on every rep. `317,952 = 1242 x 256` twice, and `2 x 317,952 = 635,904` — exactly the extent b596
measured for a single 512-row layer. **The split is not a new measurement; it is the old one, partitioned.**

### Three independent witnesses that the constant is the lever

1. **The probe's buckets.** `ours` holds the cyan half, `other` holds `0xffffffff` and nothing else, and
   `untouched 0` says neither layer left a hole. Two colours, one frame.
2. **The sweep's own control.** `b584 C arm 120 off 0 c0z 0x3f800000 expect 0xffffffff` — the sweep, which
   knows nothing about the band, computes the same expected colour from the same constant. The override
   reached the fragment stage, and an instrument that was already there says so.
3. **The panel.** "white and cyan band from left to right" — full width (1242 -> 480) with both colours
   present, which a clipped or missing layer B could not produce. 512 rows of a 2208-row surface is 198
   rows of 854: ~99 white above ~99 cyan, and the surface's own row evidence puts white at rows 0..255
   (layer B, drawn second) and cyan at 256..511 (layer A).

### The latch's price, counted

16 GPU lines for 8 reps is not noise: **two layers are two submissions**, because §7.106's per-arm latch
means one texture state per arm. The frame is correct and it is twice the work. That is the constraint M4
lives under, now visible in a line count rather than in prose — and it is the reason the rung after this
one is not "more layers" but "a descriptor block at a second address".

### The defect this boot exposed, and it is in the map

The eight-row map printed `#` for **every** cell, including the white half:

```
r0|################################################|
...
r7|################################################|
```

`#` means "ours", so the map claims a solid cyan band over a band that is half white. The cause is in the
classifier, not the capture (:2863):

```c
line[x] = (nHit == 0U) ? '.' :
    (nO >= nZ) ? ((nHit == 4U) ? '#' : '+') :
    ((nHit == 4U) ? '0' : '-');
```

A sample that is neither the sentinel, nor zero, nor `ours` increments `nHit` and neither `nO` nor `nZ`,
so `nO >= nZ` is `0 >= 0` and the cell prints `#`. **The map has three buckets and the probe has four;**
`other` has no glyph. This is b596's fixed row list one level up — the classification predates the
population it now covers — and it is worse, because the map is the artefact a reader compares against the
panel. The next round adds the glyph (`other` must not render as `#`), and the fixture must prove it: a
map of a half-white band that still prints solid `#` is the failing case.

### The lesson

b598 named the field and b599 pulled it, and the second layer cost one argument and no new pipeline. The
expensive part of M4 was never the draw — it was finding which field the fragment program actually reads.
**A lever you can name is a lever you can pull**; everything before b598 was looking for a lever in the
texture, where there was nothing to sample.

## §7.134 — b600: the map gets the fourth bucket, and no number moves

b599's band was half white and its map printed `#` for every cell. The classifier (:2863) had three
buckets — sentinel, zero, `ours` — and a sample that was none of them incremented `nHit` and neither `nO`
nor `nZ`, so `nO >= nZ` was `0 >= 0` and the cell fell through to `#`. The probe above it had four
buckets. **The map is the artefact a reader compares against the panel, so the blindness sat exactly
where it could not be noticed.**

The per-row line had the same defect and it is the worse of the two, because it reads as a measurement:

```
b599:  row 0 x 0..1241 ours 0 zero 0 sent 0        <- 1242 px of white, and none of it named
```

### The change: two fields and one glyph, no draw

```
row   ... ours %u zero %u OTHER %u sent %u     (four buckets, printed)
map   'X' = other, 'x' = partial               (majority of four samples per cell)
+     a legend line, once per probe, so the capture says which glyph means what
```

No geometry, no constant, no tag moves. That is the round's own falsifier: **every total must be
bit-identical to b599's**, and a total that moves means something other than the instrument changed.

### Proven in both directions before the flash

Re-reading b599's own capture with the new verdict:

```
** THE MAP CANNOT SEE `other`: 317952 px of it in the numbers, 0 glyph(s) for it in the map.
VERDICT  REFUSED -- THE MAP'S OWN PRECONDITION FAILED.
             legend line present: no
```

The numbers above the refusal survive it — refusing is not discarding. b590–b598 regress unchanged
(P1/P1/P2/P2/P2/P2/P2, b591 and b593 rc=1). So the fix was falsifiable before it was ever flashed: the
old capture is the fixture that must fail, and it does.

### The result, 8/8 reps

```
b600 map legend . sentinel # ours X other 0 zero -- four buckets, like the probe
b590 row 0/64/128/192    x 0..1241 ours 0    zero 0 other 1242 sent 0
b590 row 256/320/384/448 x 0..1241 ours 1242 zero 0 other 0    sent 0
b590 map r0..r3 |XXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXX|
b590 map r4..r7 |################################################|
b590 written ... ours 317952 zero 0 other 317952 untouched 0
VERDICT  P4 ... map: 1536 `other` glyph(s), legend present
```

1536 = 8 reps x 4 rows x 48 columns, exactly. Every total is b599's, digit for digit: the instrument
changed and the measurement did not. **The map now shows what the panel shows** — white above cyan — which
is the first time the two artefacts a reader compares have agreed without arithmetic in between.

### The first attempt was a null, and it is worth recording as one

The first flash of b600 wrote cleanly (`Sending OKAY`, `Writing OKAY`) and produced a **0-byte** log over a
full 720 s window; the verdict refused it as "NOT A b590 CAPTURE" and recovery could not reach fastboot.

Zero bytes is not "the kernel died": the shim prints `[USB] core-only console initialized` **before XNU is
entered**, so a crashed kernel still leaves a banner. No banner at all means the phone never booted the
image — most likely it left fastboot on its own after `fb reboot`, the behaviour that already cost b595 and
b597. That is an absence, and the block's own rule applies: **the cause of an absence is not inferred from
the absence.** The discriminator was a power cycle and a re-flash, and the re-flash booted and captured
8/8. Nothing about b600 was learned from the null, and nothing about b600 was concluded from it.

### The lesson

An instrument that cannot render the population it counts does not fail — it answers a different question
confidently. This one answered "is the band cyan?" for a band that was half white, and it answered it in
the one place a human looks first. The cheap fix is a fourth glyph; the expensive part was noticing that
the map had never been able to disagree with itself.

## §7.135 — b601: the second layer is translucent, and the counts hold still

b600 ended with two layers that differ in one constant and every band pixel at alpha `0xff`. The reason
was in the program, not the draw:

```
kIr3FsProbe, five instructions:
  r0.x = 1.0            immediate
  r0.y = 1.0            immediate
  r0.z = c0.z           CONST 0, SWIZ 2   -> RED    (b542, b598)
  r0.w = c1.x           CONST 1, SWIZ 0   -> ALPHA
```

**The colour and the alpha come from two different constant files.** The block is sixteen dwords,
`c0 = [0..3]` and `c1 = [4..7]`, so `c1.x` is index 4 — one dword over from the `c0.z` that b599's
override writes. A boot that moves only `c0.z` can never move the alpha byte, and every measurement up to
b600 agrees with that.

### One field, plus the blend that consumes it

```
layer A   tag 0    alpha 0            -> no override, kFsConst's own 1.0
layer B   tag 255  alpha 0x3f000000   -> 0.5, and gOP2BlendOn goes with it
```

`gOP2BlendOn` is what puts `MRT0.CONTROL_BLEND` and `MRT0.BLEND_MIX` into the `0x20c0` packet (:10539).
With it false the RB writes the fragment's colour and never reads the destination — so an alpha of 0.5
would write `0x80ffffff` and prove only that a byte moved. The round asks whether the RB **uses** it, so
the two travel together and the `b601 DRAW` line prints both, so neither can be assumed.

### The prediction, and the destination that makes it arithmetic

b598 re-fills the SENTINEL over layer B's rectangle between the layers, so the destination is
`0xffab12cd` and not layer A's cyan. `SRC_ALPHA` / `ONE_MINUS_SRC_ALPHA`, ADD, on white at `a = 0x80`:

```
R = (0xff + 0xab)/2 = 0xd5      G = (0xff + 0x12)/2 = 0x88 or 0x89
B = (0xff + 0xcd)/2 = 0xe6      A = (0x80 + 0xff)/2 = 0xbf
```

Predicted `other first` = `0xbfd588e6` or `0xbfd589e6`, count 317,952. Measured, 4/4 reps captured:

```
b601 DRAW 1242x256 tag 255 alpha 0x3f000000 blend 1
b601 ALPHA c1x 0x3f000000 -> r0.w -> A, blend 1
b590 other first bfd589e6/317952 ...
b590 written ... ours 317952 zero 0 other 317952 untouched 0
row 0/64/128/192 other 1242   row 256/320/384/448 ours 1242
VERDICT P6
```

`0xbfd589e6` is one of the two predicted values, and the two differ only in the G channel's rounding at a
.5 boundary — which is why the prediction was a SET and not a value. `A = 0xbf` is the alpha blend itself:
`0.5*0.5 + 1.0*0.5 = 0.75`.

**The counts did not move.** `ours 317952`, `other 317952`, `untouched 0` are b600's numbers exactly. Only
the value changed. That is the inverse of b594's failure, where the numbers moved and the criterion could
not see it:

> **A criterion built on counts cannot see a colour change, and a criterion built on a value cannot see an
> extent change. M3 needed the extent; M4 needs the value.**

### Three defects in the new verdict section, all mine, all caught before they mattered

1. **`0x3f000000` is a float bit pattern, not a byte.** Dividing it by 255 gave an alpha of 4 million.
   `struct.unpack` is the decode; the shader's 0.5 is `0x80` once quantised.
2. **The alpha channel is not a third colour.** `SRC_ALPHA` multiplies the source's own alpha, so the
   value blended into A is `a8`, not `0xff`. Getting this wrong makes the expected alpha `0xff` and
   rejects a correct frame — a prediction that fails on the right answer.
3. **Summing `other` counts across reps doubles the extent.** Every rep prints its own `other first`;
   summing them read a correct frame as "the extent moved". The reps agreeing is (A2)'s job.
   And the range test compared whole dwords, which accepts everything numerically between the box's ends;
   it is per channel now.

None of the three survived to a verdict, and all three are the same shape: **the expected value was
computed from something that was not the thing the GPU reads.**

### The panel

The top ~99 rows must now be a pale blue-lavender tint (`0xd5, 0x89, 0xe6`) rather than white, with cyan
below. A pure white top would mean the alpha did not take; an unchanged flat cyan would mean layer B did
not draw.

### Scope

4/8 reps: the console left the bus after rep 4 (the intermittent loss of §7.123, not this round). Four
independent reps agree, `panic 0`, one session. The mechanism is measured; the population is smaller than
planned and says so in (A2)'s bookkeeping line rather than being counted as eight.

### The panel witness, measured rather than described

The user's photograph of the panel, sampled in the image (1200x1600, screen at x 420..650):

```
cyan band   RGB (128, 247, 249)     surface 0xff78ffff -> (120, 255, 255)
pink band   RGB (236, 196, 248)     surface 0xbfd589e6 -> (213, 137, 230)
edges       pink 418..505, cyan 508..594 -- 88 px each, equal to within a pixel
```

Three things are established and one is not.

1. **The top band is not white.** White is `(255,255,255)` -- three equal channels. The measured
   `(236,196,248)` has G 40-50 below R and B, and the cyan band in the SAME photograph renders G at 247,
   so the camera is not suppressing green. The top band is a tint.
2. **The tint's channel order is the blend's.** `0xbfd589e6` is B `0xe6` > R `0xd5` >> G `0x89`, and the
   photograph is B 248 > R 236 >> G 196. The order survives; that is the signature.
3. **The geometry is exact.** Two bands of 88 px at this photograph's scale are 99 panel rows each --
   `512/2208 x 854 / 2 = 99.0` -- so the split is the geometry's and neither band is clipped.
4. **Not established: the absolute levels.** The photograph's G is lifted by ~59 counts against the
   surface's 137. A gamma curve would do that, but the same curve applied to the cyan's R (120) would
   give ~180, and it reads 128 -- so this is the camera and a glossy screen under a light source, not a
   display transform. **The panel is a witness to presence, order and extent, not to level.** That is the
   RULES line exactly: a measurement of the writer is not one of the reader, and the reader here is a
   phone camera.

The colour also explains itself: the sentinel is `0xab12cd`, so it has high R and B and almost no G. A
half-white over it keeps R and B high and pulls G down -- which is why a 50% white layer reads as pink
rather than as grey.

## §7.136 — b602: the clip is the scissor, and the sentinel counts it

b601 closed the third rung of M4 by moving a value. The fourth rung is different in kind: it does not add a
field, it **removes pixels** — and the whole of b590–b594 is the record of how badly this driver used to
answer "why is this draw narrower than I asked for".

The register pair was never the problem. `GRAS_SC_SCREEN_SCISSOR_TL/BR` (`0x2074`/`0x2075`) is written on
every draw and read back as:

```
sw = gOP2C3ScissorW ? gOP2C3ScissorW : gOP2C3Geom->w
BR = (X + sw - 1) | ((sh - 1) << 16)
```

`gOP2C3ScissorW` was the field b590 blamed for the 32-px band, and b592 dissociated it — the 32 px was
`gOP2Overlap` sticky with no arm test, a second quad of F5 test 3b. The register was innocent then. b602
makes it **guilty on purpose**, which is the only way to know the difference between a field that is read
and a field that merely exists.

### One number, and what it must partition

```
layer B   rows 0..255, 1242 wide, tag 255, alpha 0x3f000000, clip 621
layer A   rows 256..511, 1242 wide, tag 0,   alpha 0,          clip 0
```

The clip goes on **layer B only**, so the boot is still one variable: the top half must lose 621 columns
and the bottom half must not move. Predicted before the flash:

```
BR        = (0 + 621 - 1) | ((256-1) << 16) = 0x00ff026c
other     = 621 * 256                       = 158976   (inside the clip, blended)
untouched = (1242 - 621) * 256              = 158976   (outside it, still sentinel)
ours      = 1242 * 256                      = 317952   (layer A, unclipped)
                                              635904   (the full band, partitioned)
```

### Measured — every field, 8/8 reps

```
b602 CLIP 1242x256 scissor 621 tl 0x00000000 br 0x00ff026c
b590 written x 0..1241 y 0..511 (1242x512)
     ours 317952  zero 0  other 158976  untouched 158976
b590 other first bfd589e6/158976
row   0/64/128/192   x 0..620   ours 0    zero 0 other 621 sent 621
row 256/320/384/448  x 0..1241  ours 1242 zero 0 other 0   sent 0
map r0..r3 |XXXXXXXXXXXXXXXXXXXXXXXX........................|
map r4..r7 |################################################|
VERDICT P8
```

Four independent things agree at once, and each one is a different kind of claim:

1. **The word.** `br 0x00ff026c` is the value the arithmetic produces, field by field — `X`=0, `Y`=0,
   `W`=621, `H`=256. The register took what the packet declared.
2. **The partition.** `317952 + 158976 + 158976 = 635904`, which is the band b596 established and b599
   split in two. The clip did not shrink the frame; it **moved 158,976 pixels from one bucket to another**.
3. **The value.** `other first 0xbfd589e6` is b601's colour exactly. A scissor cuts geometry, not shading
   state — so the alpha and the blend survived a change to the clip, which is what you want from an
   independent lever and what you would not get if the three were one field.
4. **The rows.** Rows 0..191 stop at column 620 and are sentinel beyond it; rows 256..448 still run to
   1241. The clip is in the row line at both halves, in the same submission.

**`untouched` is the interesting bucket.** It has read `0` on every boot since b594, because the band
covered everything it asked for. It is now 158,976 px of `0xffab12cd` — the sentinel, sitting where the
GPU was told not to draw. An absence that is *counted* is a measurement; the whole reason b594 could not
see its own 32 px is that nothing counted what was missing.

### (A3) cannot see this, and that is the correct answer

The declaration check compares the width `drawSurface` was asked for with the width the probe found
written, and this boot it printed:

```
drawSurface was asked for width 1242 and wrote width 1242: the declaration and
the pixels agree, so nothing clipped this draw.
```

Both halves of the band are in one draw, layer A is unclipped, and layer A is full width — so the union
extent is 1242 and (A3) is right to say nothing clipped *it*. The check measures the union; the clip is a
property of a member. **A check on a sum cannot see a change in one term**, which is b594's lesson with
the sign flipped: there, a criterion on the wrong quantity passed a broken frame; here, a criterion on the
right quantity correctly declines to speak about a thing it does not measure. (J) is the section that
does, and it was written for this boot.

### The map was corrupted in one row, and the verdict survived it

One rep's `map r2` line reads:

```
OP2 FB: b590 map r2|XXXXXXXXXXXXXXXXXXXXXXXX....................S.E.R|FATAL_ABORT: pid=226[loPd Bc ...
```

The console interleaved a userspace `FATAL_ABORT` line into the middle of the map row, so five glyph
columns are garbage in one row of one rep. b600's refusal only asks whether the map can render `other` at
all; it does not and cannot detect a row overwritten after the fact. The verdict still stands because
**the counts are the measurement and the map is a picture of it** — the row line for the same rows is
intact, and the arithmetic never touches a glyph. The residual hazard is worth naming: a corrupted map
that still contains an `X` would render as a plausible map. If a future round ever needs the map as
evidence rather than as illustration, it needs a checksum, not a parser.

### Scope

8/8 reps, 16 GPU lines, `panic 0`, one session, `lock 1 waited 0`. Two things outside the verdict, both
recorded rather than folded in:

- **`abort() called` 71 times** this boot, against 5 (b600) and 14 (b601) — all userspace `lsd`/`logd`
  restarts, `panic 0`, no kernel frame in any of them. The rate is rising across three boots and nothing
  in this round explains it; it is on the open list, not in the verdict.
- **The console stayed up the whole 720 s**, which the last three boots did not. That is luck, not a fix,
  and the intermittent loss of §7.123 is unchanged.

### The panel prediction

The top ~99 rows should now be **pink on the left half and dark violet on the right half** — the sentinel
`0xab12cd` is a deep magenta with almost no green, so the split is not subtle — with the cyan band below
it unchanged and full width. Pink across the whole top would mean the scissor was not read; a narrower
cyan band would mean the clip leaked into layer A.

### M4 is closed

| rung | boot | what moved | witness |
|---|---|---|---|
| scaling (y) | b596 | `OP2_FB_BAND_ROWS` 256 -> 512 | extent 635,904 |
| two layers | b599 | `gOP2BandTag` | `other 0xffffffff 317952` |
| alpha | b601 | `c1.x` + `gOP2BlendOn` | `0xbfd589e6` |
| clipping | b602 | `gOP2C3ScissorW` | `other 158976` + `untouched 158976` |

General compositing is four measured levers, each independent, each with its own instrument. What M4 has
**not** answered is the cost question: every layer is a submission, because §7.106's per-arm latch allows
one texture state per arm. A frame of N layers is N arms. That is a performance wall, not a correctness
one, and the instrument that would move it is a descriptor block at a second ADDRESS (b436: fetches are
cached per address), not another field.

## §7.137 — what the client asks for, and what we answer

b602's capture was read for the clip. A few hundred lines above it, the same capture holds the answer to a
different question — the one docs/09 exists for. It was found by counting the plugin's own lines rather
than by a new boot, and it is written down because it changes what "next" means.

**backboardd loads the plugin and CoreAnimation composes a frame.** The whole sequence, in order, from
`OP2 METAL:` in b602:

```
dev newLibraryWithFile:error:
dev newTextureWithDescriptor:iosurface:plane:
    texture pf=80 1242x2208 surface=0x115d1c1b0 id=2 plane=0
dev newTextureWithDescriptor:
    texture pf=80 1242x2208 surface=0x0 id=0 plane=0
FUNCTION ca_uber_vertex_lp0
FUNCTION ca_uber_fragment_lp0_cp0_fo0
O  newRenderPipelineStateWithDescriptor:error:   -> dummy
O  commandBuffer                                 -> dummy
O  renderCommandEncoderWithDescriptor:           -> dummy
    setViewport 0.0,0.0 1242.0x2208.0 z=0.00..1.00
    setVertexBuffer idx=1 off=0 len=262144
V  setScissorRect:                               -> 0
    setRenderPipelineState 0x115d22510
    setVertexBuffer idx=0 off=64
    DRAW indexed type=3 count=6 itype=0 off=320
    index bytes [12 B] 0 1 2 2 3 0
    texture pf=80 194x237 surface=0x0
V  replaceRegion:...                             -> 0
    setVertexBuffer idx=2 off=336
O  newSamplerStateWithDescriptor:                -> dummy
V  setFragmentTexture:atIndex:                   -> 0
V  setFragmentSamplerState:atIndex:              -> 0
    setFragmentBuffer idx=1 off=352
    setRenderPipelineState 0x115d31d10
    setVertexBufferOffset idx=0 off=384
    DRAW indexed type=3 count=6 itype=0 off=640
V  endEncoding                                   -> 0
```

That is a CoreAnimation composite frame, and it is **the workload M4 was built for**: a 1242x2208 pass, a
full-screen viewport, two quads of six indices each, a texture that is an IOSurface, a CPU-uploaded
194x237 texture, a scissor, two pipeline states. Two layers, one frame — the thing b599 built, and the
thing b602's scissor is called with.

### The gap, stated as a measurement

`commit` on the command buffer runs `op2_fill_once()`: eight 1-KB blue fills and one canned 64x64 box,
once per process, into `gSurfaceId`. **The recorded frame above is traced and dropped.**

Two specific defects, and both are visible in the trace rather than inferred:

1. **The render pass descriptor is never read.** `renderCommandEncoderWithDescriptor:` receives the
   descriptor whose colour attachment names the second texture — the 1242x2208 one created *without* an
   IOSurface, i.e. the pass's actual target. The plugin ignores it and draws into `gSurfaceId`, which was
   latched at texture creation from the *first* texture it saw. Those are different surfaces.
2. **`setFragmentTexture:atIndex:` is not implemented.** It falls through the resolver and returns 0, so
   the one bind that says *what to composite* is the one that leaves no record. The trace can name the
   geometry, the viewport and the program, and cannot name the source.

### What this means for the milestone ladder

M3 and M4 built a compositor and **nothing calls it**. That is not a wasted month — the client's frame is
two layers, one full-screen quad each, with a scissor and a texture, which is precisely what M4 measured —
but it is a fact the ladder did not say out loud, and it should have.

The next milestone is therefore not another kernel rung:

| | |
|---|---|
| **M6.1** | the sampler reads a **surface the system wrote** — the texture descriptor's address, dimensions and pitch move from the 16x16 toy to a 1242x2208 IOSurface at pitch 5120. The read primitive. |
| **M6.2** | **the client's own draw** reaches the ring — the render pass descriptor's colour attachment becomes the target, `setFragmentTexture:atIndex:` is recorded, and the recorded quad is submitted instead of the canned box. |
| **M6.3** | the **program** the client names (`ca_uber_fragment_lp0_cp0_fo1`) is what runs, which is F5 test 4 applied to the real name. |

M6.1 is one variable and is the right next boot. Its prediction has three distinguishable outcomes and
they must all be printed, or the boot answers nothing:

- **the surface's own content** in the band -> the sampler reads a real surface at a real pitch;
- **the 16x16 toy pattern** -> the program moved and the descriptor did not;
- **a solid colour** -> the address, the pitch or the UVs are wrong, and the line that printed them is the
  only thing that can say which.

And one prerequisite that is not optional: the surface is written by the CPU, so it must be flushed
(`dc civac`) before the GPU samples it. §7.118 measured what happens otherwise — 2/30 arms read stale, by
the age of the line.

## §7.138 — the sampler reads a constant, so no image can be composited yet

§7.137 ended with M6.1 written as "point the texture descriptor at a real surface". Reading the two programs
that would have to run shows that is the wrong next boot, and the reason is worth more than the boot.

`kIr3SamTex`, the only program in this driver that samples:

```
mov.f32f32 r1.x, c0.x          <- the UV comes from a CONSTANT
mov.f32f32 r1.y, c0.y
sam.f32   r0.xyzw, r1.xy, s#0, t#0
end
```

**Every fragment of the quad samples the same texel.** That is exactly what a probe wants — b565 stepped
`c0.x`/`c0.y` and read the texel each coordinate landed in — and it is exactly what a composite cannot use.
Moving the descriptor to the client's 1242x2208 surface would paint the whole band with ONE texel of it.

The rest of the chain agrees, and it is three separate confirmations rather than one:

| | |
|---|---|
| `kIr3FetchVertex` | writes HPOS (`r0.x`, `r0.y`) from the fetched vertex and `r0.z`/`r0.w` from `c0`; it emits **no varying** |
| `PC_PRIM_VTX_CNTL` | `0x240` — `STRIDE_IN_VPC` is 0, which is fd3's value for "a shader with no varyings" (`fd3_emit.c:619`) |
| the band's FS | `kIr3FsProbe`, which reads `c0.z`/`c1.x` and never touches the sampler at all |

So there is no interpolated value anywhere in this driver, and **that — not the texture address — is what
stands between M4 and a composited image.**

### The corrected ladder

| | | why here |
|---|---|---|
| **M6.1** | a **varying**: one UV that changes across the quad | the primitive. Nothing downstream can be composited without it. |
| **M6.2** | the **descriptor**: address, dimensions, pitch -> a real surface | one line, once M6.1 works |
| **M6.3** | the **client's quad**, from the pass descriptor's real attachment | the product step |

### b603, designed before it is built

One variable: the UV. The geometry, the program's length, the texture, the page and the band all stay.

The toy texture is white for `x < 8` and black for `x >= 8` (§7.130's page A), so a UV that runs 0 -> 1
across the quad must produce **a two-colour band split at the midpoint**, and the existing buckets already
count it:

```
left half   u < 0.5 -> texel x < 8 -> white 0xffffffff -> R = 0xff -> `other`
right half  u >= 0.5 -> texel x >= 8 -> black 0x00000000 -> R = 0x00 -> `zero`
band 1242 wide -> 621 and 621 columns, 621 x 256 = 158,976 px each
map: `x` for the left 24 glyph columns, `0` for the right 24
```

Three outcomes, all countable, and the boot is worth nothing unless it can tell them apart:

- **split at the midpoint, 158,976 / 158,976** -> the varying arrives and the UV spans the texture;
- **one colour across the band** -> the varying did not reach the FS, and the UV is still `c0`;
- **a split at 1/16 of the width** -> the UV arrived but was not scaled to the texture's 16 texels, which is
  a different defect with a different fix.

The last one is the reason the prediction is a *position* and not a colour: a UV that is right in kind and
wrong in scale still produces two colours.

### What has to be derived before the boot, not recalled

Four things must agree and **none of them may be written from memory** — the whole cost of b590-b594 was
attributions made before the field was read:

1. the VS's varying output register and the `SP_VS_OUT_REG` ncomp/regid that declares it;
2. the matching `SP_FS_IN_REG`;
3. `STRIDE_IN_VPC` = 1 in `PC_PRIM_VTX_CNTL`, and the interpolator's own setup;
4. the ir3 form that reads a varying in a fragment shader.

Each has a reference in `ref/` and each is one grep away. The boot is cheap; a wrong attribution is what
this project has paid for repeatedly.

## §7.139 — the varying, derived as far as the tree allows

§7.138 said four encodings must come from `ref/` before b603 is built. Three are there. Deriving them
corrected the fourth, which is the point of deriving rather than recalling.

### What the reference actually says

`fd3_program.c:262-320` emits the whole linkage, and `a3xx.xml` gives the field layouts:

```
SP_VS_PARAM_REG   0x22c6   POSREGID 0:7 | PSIZEREGID 8:15 | POS2DMODE 16 | TOTALVSOUTVAR 20:24
SP_VS_OUT[i]      0x22c7+i, 8 entries
                           A_REGID 0:7 | A_HALF 8 | A_COMPMASK 9:12
                           B_REGID 16:23 | B_HALF 24 | B_COMPMASK 25:28
SP_VS_VPC_DST[i]  0x22d0+i, 4 entries
                           OUTLOC0 0:6 | OUTLOC1 8:14 | OUTLOC2 16:22 | OUTLOC3 24:30
SP_FS_FLAT_SHAD_MODE_REG_0  0x22e8   one bit per scalar: 1 flat, 0 smooth
VFD_DECODE[i]     0x2266+i, 16 entries   ... | SWITCHNEXT 30   <- chains one decode into the next
```

**`SP_FS_IN_REG` does not exist in this ISA.** §7.138 listed it and that was a recollection, not a
derivation. On a3xx the fragment stage gets varyings from the **VPC**, addressed by
`SP_VS_VPC_DST[i].OUTLOC`, and reads them with a barycentric instruction. There is no input register to
declare.

### b603's state, as far as it can be pinned today

One smooth `vec2` varying, carrying a UV. The VS side needs **no new ALU opcode** — only cat1 `mov`, which
this file already encodes:

```
VFD_DECODE[0]   REGID regid(1,0)=4, WRITEMASK 0x3, SWITCHNEXT 1     position xy
VFD_DECODE[1]   REGID regid(3,0)=12, WRITEMASK 0x3, SHIFTCNT 2      uv xy
VS_CTRL_REG1    INITIALOUTSTANDING 4   (was 2)
VS program      mov r0.x,r1.x  mov r0.y,r1.y  mov r0.z,c0.z  mov r0.w,c0.w
                mov r2.x,r3.x  mov r2.y,r3.y  end                  7 instructions, was 5
SP_VS_PARAM_REG POSREGID 0 | PSIZEREGID 0 | TOTALVSOUTVAR 1        = 0x00100000
SP_VS_OUT[0]    A_REGID regid(2,0)=8 | A_COMPMASK 0x3              = 0x00000608
SP_VS_VPC_DST[0] OUTLOC0 8                                        = 0x00000008
PC_PRIM_VTX_CNTL 0x240 | STRIDE_IN_VPC 1                          = 0x00000241
FLAT_SHAD_MODE_0  0 -- smooth, because a flat varying is one value and proves nothing
```

Two consequences that are easy to miss and would each cost a boot:

1. **The VS program grows from 5 instructions to 7.** Every other program in this file was written to the
   same length on purpose ("every length and offset register in the submission is untouched"), so
   `A306_INSTRLEN` and the two length registers have to move with it. This is the one place b603 is not a
   one-line change.
2. **`STRIDE_IN_VPC` is 1, not 2.** It counts *vec4 slots* to the fragment stage (`align(total_in,4)/4`),
   and one `vec2` varying is one slot.

### The one hole, and it is not guessable

The fragment shader must read the varying. In ir3 that is a barycentric instruction (`bary.f` / `bary.s`),
and **this tree does not contain the ir3 ISA**: `ref/mesa-22.3.6/` holds `a3xx.xml`, `adreno_common.xml` and
`adreno_pm4.xml` only. Every program in this driver today is cat1 `mov`, cat5 `sam`, or `end` — there is no
ALU instruction anywhere to copy the form from.

Attempts to obtain it, so the next reader does not repeat them:

| route | result |
|---|---|
| `gitlab.freedesktop.org/.../ir3-cat2.xml` (raw) | verification wall |
| `raw.githubusercontent.com/mesa3d/mesa/mesa-22.3.6/...` | 404 |
| `cgit.freedesktop.org/.../plain/...` | fetch blocked by the tool's fallback policy |
| web search | no relevant results |

**So b603 is blocked on one encoding with no local reference, and it must be vendored rather than
recalled.** The concrete step is to add mesa 22.3.6's `src/freedreno/isa/ir3-*.xml` to `ref/mesa-22.3.6/`
alongside the three files already there — the same version, from the same tree, so the ISA and the register
definitions cannot disagree.

A boot built on a recalled `bary.f` encoding would be the b590 mistake in a new place: a measurement
attributed to a field nobody had read.

## §7.140 — the blocker is cleared: `ldlv`, not `bary`, and the ISA is now vendored

§7.139 ended with b603 blocked on a barycentric encoding that `ref/` did not carry. Both halves of that are
now resolved, and the second half is the interesting one.

### The ISA is in the tree, and it is the right generation

Vendored from the GitLab API at `ref=mesa-22.3.6` — the same version as the three register XMLs already
here — into `ref/mesa-22.3.6/`:

```
cbbdb85371f0f6089662fef49e139b9facc60cfbc62634835b3049deb91b8e2a  ir3-cat1.xml
7702207d3142c2f2bac5a9a5d484f0d803a4d3ab068b2c15fb7f02b46b0e63ce  ir3-cat2.xml
625911db63a8e24cd4d7412328ef789f6f9c19c41a15de94ce9fae6ce19d4c4e  ir3-cat5.xml
362853cbde05ebf055bc1ecd90cf9dd2a5b09ca0c6bd75916a3dae7c3b80cd99  ir3-cat6.xml
92d74379eea16366b7c06c4b09c49fbdf7538d3d23b98259bc31ca6e0e187921  ir3-common.xml
```

**The first file tried was the wrong generation, and that is worth recording.** AOSP's mirror
(`platform/external/mesa3d`, `refs/heads/main`) serves an `ir3-cat2.xml` that is byte-for-byte the same size
as 22.3.6's and decodes cleanly — and it would have produced a wrong program, because its cat1 `mov-const`
moved the constant-source marker from bit 53 to bit 12 of the source field. On a gen-600+ ISA
`mov r0.z, c0.z` and `mov r0.z, r0.z` differ by one bit.

The check that settles it is the one this project already trusts — **the reference must reproduce an
encoding that has been measured working**:

| the driver's bytes | what the 22.3.6 ISA says | agrees |
|---|---|---|
| `0x20044000` for `mov r0.x, r1.x` | `mov-gpr`: SRC 0:7, bit 53 = 0 | yes |
| `0x20244000` for `mov r0.x, c0.x` | `mov-const`: SRC 0:10, bits 11:31 = 0, **53:54 = 01** | yes — bit 53 = 1 |
| `0x40000000` for cat2 | bits 61:63 = `010` | yes |
| `0xa0c01f00` for `sam` | cat5 = `101`; OPC 54:58 = `00011` = 3 -> `0x00c00000` | yes |

Three opcodes, four encodings, all matching bytes the hardware has already executed. That is what licenses
using this file for an encoding that has *not* been executed yet.

### `bary.f` is derivable, and it is not what we need

```
bary.f   cat2 (61:63 = 010), SRC1 0:15, SRC2 16:31, DST 32:39, bits 53:58 = 111001, bit 50 = 0
```

`ir3_compiler_nir.c:create_frag_input` shows what the two operands are:

```c
struct ir3_instruction *inloc = create_immed(block, n);
instr = ir3_BARY_F(block, inloc, 0, ctx->ij[IJ_PERSP_PIXEL], 0);
```

SRC1 is an **immediate** carrying the varying's `inloc`; SRC2 is the **ij** — and the ij is a *sysval input*
(`SYSTEM_VALUE_BARYCENTRIC_PERSP_PIXEL`), which the backend assigns to a register by a path this tree does
not contain. So `bary.f` trades one unknown for another.

### The gen<6 path uses `ldlv`, and it removes the unknown entirely

The same function, four lines down:

```c
} else if (ctx->compiler->flat_bypass) {
    if (ctx->compiler->gen >= 6) {
        instr = ir3_FLAT_B(block, inloc, 0, inloc, 0);
    } else {
        instr = ir3_LDLV(b, inloc, 0, create_immed(b, 1), 0);
```

**On gen < 6 — a3xx — mesa reads a varying with `ldlv`, not with a barycentric.** `ir3-cat6.xml` describes
it as *"LoaD Local Varying - read directly from varying storage"*, and its whole encoding is in the file:

```
ldlv   cat6 (61:63 = 110), bit 0 = 0, OFF 1:13, bits 22:23 = 11,
       SIZE 24:31, DST 32:39, bits 54:58 = 11111, TYPE 49:51
```

`ldlv` has no ij, no sysval, and no second unknown: the varying is addressed by `OFF` — the same `OUTLOC`
that `SP_VS_VPC_DST` writes. And whether the storage holds an interpolated value is decided by
`SP_FS_FLAT_SHAD_MODE_REG_0` (0x22e8): 1 flat, 0 smooth. That register was already derived in §7.139.

### b603's fragment program, in full

```
ldlv.f32 r1.xy, l[8], 2      { 0x02C00010, 0xC7C20004 }
sam.f32  r0.xyzw, r1.xy, s#0, t#0   { 0x00000009, 0xa0c01f00 }
end                          { 0x00000000, 0x03000000 }
```

**One instruction is new.** The `sam` and `end` dwords are `kIr3SamTex`'s, byte for byte — the program the
F5 arm sweep has already executed hundreds of times. So the boot introduces exactly one unexecuted
encoding, and the two instructions around it are controls.

`OFF` = 8 is `SP_VS_VPC_DST[0].OUTLOC0` = 8, so the VS's varying and the FS's read name the same slot.

### The two things still assumed, stated as assumptions

1. **`SIZE` = 2 for a vec2.** The field is fed from `srcs[1]` as an unsigned immediate and mesa passes 1
   for the single-component flat case; 2 is the count of components, not a derived fact. If `SIZE` means
   something else the UV arrives wrong and b603 says so — the prediction below is a position, not a colour.
2. **Smooth interpolation reaches local storage.** This is the inference from `flat_bypass` being a
   compiler flag while `SP_FS_FLAT_SHAD_MODE` is the hardware bit: interpolation happens before the FS
   reads, and the FS only chooses where to read. b603 is the test of it, and it is a good test because a
   flat varying and an interpolated one differ in exactly one observable: whether the band splits.

### b603, unchanged in its prediction

Toy page white for `x < 8`, black for `x >= 8`; UV running 0 -> 1 across a 1242-wide band:

```
midpoint split      other 158976 + zero 158976, map `x` left / `0` right   -> the varying arrives
one colour          still `c0`, or the varying is flat                     -> `ldlv` did not deliver
split at 1/16       UV arrived unscaled                                    -> SIZE or OFF is wrong
```

## §7.141 — the varying is a register the fetch already wrote, so nothing grows

§7.140 designed b603 with a second vertex attribute: `VFD_DECODE[1]` chained by `SWITCHNEXT`, a 7-instruction
vertex shader, `TOTAL_IN` 2 -> 4, and both length registers moved. That is correct and it is the expensive
way to do it. Reading `drawPrepare()` to place the state shows a cheaper one that is also the one this file
is shaped for.

### `r1` is already the varying

`kIr3FetchVertex` is five instructions and its first two are:

```
mov.f32f32 r0.x, r1.x        <- HPOS.x from the fetched vertex
mov.f32f32 r0.y, r1.y        <- HPOS.y
```

`r1` still holds the fetched vertex after the program ends, and `SP_VS_OUT[i].A_REGID` names **any** GPR —
including one the program never wrote as an output. So:

```
SP_VS_OUT[0].A_REGID = regid(1,0) = 4     A_COMPMASK = 0x3
```

**The varying is the vertex position, in pixels, and the vertex program does not change by one dword.**

### The scale moves to the fragment shader, which has room for it

A pixel coordinate is not a UV. The scale is two multiplies — and the fragment slot is five instructions
wide, which is exactly enough:

```
ldlv.f32 r1.xy, l[8], 2          { 0x02C00010, 0xC7C20004 }   the varying, in pixels
mul.f32  r1.x, r1.x, c0.x        { 0x10000004, 0x40C00004 }   1/w
mul.f32  r1.y, r1.y, c0.y        { 0x10010005, 0x40C00005 }   1/h
sam.f32  r0.xyzw, r1.xy, s#0, t#0 { 0x00000009, 0xa0c01f00 }   kIr3SamTex's own dword
end                              { 0x00000000, 0x03000000 }
```

Five instructions, ten dwords — **the same length as every other program in this file**, so
`A306_INSTRLEN`, `SP_VS_LENGTH_REG`, `SP_FS_LENGTH_REG`, the OBJ_OFFSET and the HLSQ footprint all stay
exactly where they are. That is the property b514, b561, b579 and b602 each relied on, and it survives.

`mul.f` is derived from the same vendored file: cat2, `SRC1` 0:15, `SRC2` 16:31, `DST` 32:39, OPC 53:58 =
`000011` = 3 -> `0x00c00000`; the constant source carries the same bit-12 marker that
`#multisrc-const` gives (`11:13 = x10`).

### What the state costs

```
SP_VS_OUT[0]      0x22c7 = 0x00000608   A_REGID 4, A_COMPMASK 3
SP_VS_PARAM_REG   0x22c6 = 0x00100000   TOTALVSOUTVAR 1, POSREGID 0, PSIZEREGID 0
SP_VS_VPC_DST[0]  0x22d0 = 0x00000008   OUTLOC0 8
PC_PRIM_VTX_CNTL  0x21ec = 0x00000241   STRIDE_IN_VPC 1, polymode 0x240
FLAT_SHAD_MODE_0  0x22e8 = 0x00000000   smooth
```

Five dwords, no second attribute, `TOTAL_IN` unchanged at 2, `VFD_DECODE[0]` unchanged. `c0.x`/`c0.y` in
the fragment constant file carry `1/w` and `1/h`, computed once when the band asks — the same block whose
`c0.z` `drawPrepare()` already writes on every draw.

### Why this is worth writing down rather than just doing

The §7.140 design would have worked and would have cost a page-layout change: every program in this file is
five instructions, several comments say so explicitly, and a 7-instruction vertex program breaks the
invariant that has made every program swap since b514 attributable. **The cheaper design is not a shortcut;
it is the one that keeps the instrument clean.**

The prediction does not change. Toy page white for `x < 8`, black for `x >= 8`, UV running 0 -> 1 across a
1242-wide band: a correct varying splits the band at its midpoint, `other 158976` + `zero 158976`, map `x`
left and `0` right. One colour means the varying did not arrive or is flat; a split at 1/16 means `OFF` or
the scale is wrong.

## §7.142 — b606: the block that was fatal without ever running

b606 = b603 minus the tex-state gate term, so: `pv` select + four state words + the scale block. It panicked
with b603's exact registers — x0 `0xfffffff007005490`, x2 `0xfffffff00760cc1c` — a third occurrence — and its
own log proves the scale block never executed.

**The measurement, because it is the entire argument.** `b584 C arm %u` is printed by `drawPrepare()` at
:6546; the scale block is at :6624. b606 never printed that line, so it died *before* the block. And the band
had not been drawn at all: in b605 the arm sweep ends at log line 5022 and the first `b603 VAR` — printed at
:22241, the only assignment to `gOP2BandVar` — is at line 5203. Both logs are identical up to arm 1's verdict
(b605 1955, b606 1952), so the line numbers are comparable. `gOP2BandVar` was therefore 0 throughout the arms,
the gate `gOP2BandVar != 0U && gOP2M3BandW != 0U && gOP2M3BandH != 0U` was false, and the block was skipped.

**So the scale block is fatal by its PRESENCE in `drawPrepare()`, not by its behaviour.** The code that
actually dies is between the function's entry and :6546 — `IOMallocContiguous`, `memcpy(kFsConst)`,
`memcpy(kVsConst)`, `c[2] = op2_b582_arm_const()` — and that source is byte-identical in b605, which boots.
Only the compiled function differs, so the mechanism is codegen: frame size or register allocation. It is not
a logic error in the block, and it could not have been found by reading the block.

The fault site remains unnamed. The frame is truncated before ESR/FAR/PC, and the kernelcache's `LC_SYMTAB`
does not parse (41,597 entries whose `n_strx` resolves to garbage), so b605's and b606's `drawPrepare` could
not be disassembled and compared; a byte diff of the two kernels is 1.59 MB of shift and carries nothing.

**And the bisect was not safe until the control ran.** b603 panicked twice, but b604 and b605 each booted
*once*. Two single boots cannot separate "the scale block is causal" from "the fault is latent with a fixed
site". `tools/b605b-run.sh` re-booted b605 unchanged, same sha256 `5254d514…`, and it booted identically:
PANIC 0, `b584 C arm 3` ×11, `b603 VAR` ×6, 6 band reps, 1 session — every count equal to b605's first boot.
The boot side is now n=2 and the table reads b603 PANIC ×2, b606 PANIC ×1, **b607 PANIC ×1**, against b604
BOOT ×1, b605 BOOT ×2.

b607 is the fourth panic and it matters: the block moved into a `static` **noinline** helper,
`op2_c3_band_scale(uint32_t *)`, verified present in the build as `__ZL17op2_c3_band_scalePj` at
`0xfffffff00773d5e8` with `saidScale` scoped to it. `drawPrepare()` then contributed a compare and a call
instead of a body — and it still died at arm 1 with the same registers, before the call could be reached.
So "the frame grew" is dead too. **Any change to that function's compiled shape kills the boot**, which is a
different and much narrower claim than "the block is wrong".

**The rule.** A bisect attributes a fault only to code that *ran*. "This build contains it" is not "this
build executed it" — the same error as measuring the writer instead of the reader, which is the one this port
has paid for most often.

## §7.143 — the band was never submitted: rptr frozen at 8400, and a draw that cannot fail

b605's own capture says the band painted nothing — every row `all sentinel`, `delta 0`, `untouched 317952`.
Read against the panel, which was showing two full-width strips, that looked like a contradiction between two
surfaces. It is not. **The band draws after the first were never submitted to the GPU at all.**

**The measurement.** One band draw retired:

```
b587 M3 surface 2 box 64 phys 0x95a5a000 landed 4 changed 4096/4096 first 0xff78ffff
     rows 0..63 cols 0..63 outside 1 us 39432 lock 1 waited 0 band 1242x512
```

The eleven after it reported `phys 0x0 landed 0 changed 0/0`, and the control draw that decides that reported:

```
control into the driver's own page 0x91b98000: fences 0/4 changed 0/4096 first 0xcdcdcdcd
```

`0xcdcdcdcd` is the prefill, untouched. Across ten of those failures the ring is identical:

| | rptr | wptr | rbbm |
|---|---|---|---|
| every failure | **8400, frozen** | 8479 -> 9914, climbing | `0xe1484003` |

`busy` lists `CP_ME, CP_NRT, PC_DCALL, VPC, SP, HLSQ, GPU_NOHC`. **The GPU stopped consuming the ring at
8400 and never resumed**, and every draw after it was written into a ring nothing was reading.

**Two defects, and the second is the one that hid the first.**

1. The wedge itself. Fences stop at `0x500004ea`; the driver wants `0x500004ec` and everything after. The
   hanging submission is the one right after `0x4ea`.
2. `drawSurface()` returns `true` when the control draw does not retire (:21443 — `if (ctl.landed != 4U) {
   ... return true; }`), with the result still zeroed. So the caller sees `phys 0x0 landed 0 changed 0/0` and
   carries on. **A no-op is reported as a successful draw.** The all-dot map and `untouched 317952` are this,
   not a GPU that painted nothing, and every measurement downstream of a band draw was trusting a result that
   could not fail.

**`box 64` is not the draw extent.** :22392 says so directly — "with a band the measurement window is still
64x64, so `outside 1` is the expected reading". The band drew 1242x512 and `outside 1` is the designed
witness. Reading `box 64` as the geometry produced a wrong diagnosis and is recorded here so it is not made
again: **the measurement window and the draw extent are different numbers that both appear on one line.**

## §7.144 — the varying was exported from r2, and nothing writes r2

The first draw that carries the varying gets `fences 3/4`, then wedges. b608 removed the varying fragment
program and kept the wiring, and it **wedged identically** — same `rptr 8400`, same `rbbm 0xe1484003`. So the
program is exonerated and the wiring is causal.

Every stalled submission reports `fault=0x00000000 int0=0x00000000`. There is **no fault**: the GPU is
waiting, which means it was asked for a value that never arrives.

**The defect, from the reference.** `a3xx.xml:1346-1354`:

```
A_REGID     low 0  high 7    type a3xx_regid
A_HALF      pos 8
A_COMPMASK  low 9  high 12
```

The driver has emitted `0x00000608` since b603. Decomposed against those fields: `A_REGID` = 8, `A_HALF` = 0,
`A_COMPMASK` = 3 (x and y, correct). The comment beside it read "0x608 = A_COMPMASK 0x6 | A_REGID 4<<8" —
the two fields in each other's bit positions, and an expression that does not even produce 0x608.

**What 8 means is measured, not recalled.** b392 (`:11030`, `:18097`) put `SP_FS_MRT[0].REGID` at 0 and the
store read r0; at 4 it read r1 — the store followed the field. So `a3xx_regid` is `(num << 2) | comp`:

| field | value | register |
|---|---|---|
| `SP_VS_PARAM_REG.POSREGID` | 0 | r0 — correct, the clip position |
| `SP_VS_OUT[0].A_REGID` | 4 | r1 — what b609 now writes |
| `SP_VS_OUT[0].A_REGID` | **8** | **r2 — what b603 through b608 wrote** |

`kIr3FetchVertex` writes `r0.x`, `r0.y`, `r0.z`, `r0.w` and *reads* `r1`. **Nothing in this driver writes
r2.** `SP_VS_OUT[0]` was therefore asking the VPC to interpolate a register no instruction produces, and the
interpolator waits forever on it — which is exactly the signature: no fault, `VPC,SP,HLSQ` busy, `rptr`
frozen.

**Where the error came from, because it will recur.** §7.141 said the vertex program "loads the position into
r1 and never writes it again". The program does the opposite — r1 is the *source*, r0 the *destination*. The
misreading is not cosmetic: it made "export r1" feel already-true, so the register field was never checked
against the value written. **A claim that a thing is already correct is the one least likely to be verified.**

b609 changes exactly one constant, `0x00000608` -> `0x00000604`, and nothing else: same `A_COMPMASK`, same
`TOTALVSOUTVAR`, same `VPC_DST`, same `PRIMVTX 0x241`, same named FS as b608, no scale. Prediction before the
flash: if it boots and the band's draws retire, the regid was the wedge and the wiring is correct; if it
wedges identically, 8 was already r1, this reading of `a3xx_regid` is wrong, and the next suspect is whether
the VPC accepts a register the *fetch* wrote rather than one an *instruction* wrote — which costs a sixth
vertex instruction and breaks the length invariant.

## §7.145 — b609: the register was not the wedge, and the stride is documented as 1-but-never-1

b609 changed `SP_VS_OUT[0].A_REGID` 8 -> 4 and nothing else. The capture confirms the field moved —

```
b603 LINK VS_OUT0 0x00000604 PARAM 0x00100000 VPC_DST0 8 FLAT 0 PRIMVTX 0x241
```

— and the wedge is **byte-for-byte the same as b608**: `landed 4` ×1, `landed 0` ×11, `fences 0/4` ×30,
`fences 3/4` ×2, `rptr 8400` frozen ×10, PANIC 0.

**What that establishes.** The wedge does not depend on *which* register is exported. **What it does not
establish** — and what b609's own runner claimed before this correction was written — is that the `a3xx_regid`
reading was wrong. Both 4 and 8 name registers no *instruction* writes, so both fail for the same reason and
the boot cannot discriminate the encoding. b392's measurement (REGID 0 read r0, 4 read r1) still stands.

**Two readings survive**, and only one of them costs an instruction:

- (a) the VPC refuses any register the vertex shader does not **write**. r1 and r2 both fail. The fix is a
  sixth vertex instruction, which breaks the 5-instruction length invariant every swap since b514 depends on.
- (b) the export is not the wedge, and another field of the wiring is.

**The reference points at (b), and at one field.** `a3xx.xml:1072-1078`, `PC_PRIM_VTX_CNTL`:

```
STRIDE_IN_VPC: ALIGN(next_outloc - 8, 4) / 4
(but, in cases where you'd expect 1, the blob driver uses 2,
 so possibly 0 (no varying) or minimum of 2)
```

The formula gives 1 for one varying at OUTLOC 8: `next_outloc` 12, `ALIGN(12-8,4)/4 = 1`. This driver wrote
the formula's answer — `0x241`, `STRIDE_IN_VPC` = 1, bits 0:4. **The reference then says the blob never
writes 1**: 0 for no varying, and a minimum of 2 otherwise. A field whose legal values are `{0} ∪ [2,31]` was
handed 1, and a VPC that cannot assemble its varying block *waits* — which is precisely the signature: no
fault, `VPC,SP,HLSQ` busy, `rptr` frozen.

It also explains the invariance b609 measured. A wrong stride is wrong for every register, so correcting
`A_REGID` could not have helped.

**b610** changes one field, `0x241` -> `0x242`, keeping `A_REGID` 4, `TOTALVSOUTVAR` 1, `VPC_DST` 8, the
named FS and no scale. Prediction before the flash: boots -> the stride was the wedge and the varying exists;
wedges identically -> (b) is dead, (a) survives, and the sixth instruction must be costed before it is spent.

## §7.146 — b610: the stride is not it, and b604 is the control that makes the wiring causal

b610 changed `STRIDE_IN_VPC` 1 -> 2 and nothing else. The capture confirms it moved —
`b603 LINK VS_OUT0 0x00000604 PARAM 0x00100000 VPC_DST0 8 FLAT 0 PRIMVTX 0x242` — and the wedge is
identical to b605, b608 and b609: `landed 4` ×1, `landed 0` ×11, `fences 0/4` ×30, `fences 3/4` ×2,
`rptr 8400` frozen, PANIC 0.

**The control that makes the wiring causal was already in hand and had not been read.** b604 carries no
varying wiring at all:

| build | wiring | reps | `landed 4` | `landed 0` | `fences 0/4` | rptr frozen |
|---|---|---|---|---|---|---|
| b604 | **none** | 7 | **14** | **0** | **0** | **0** |
| b605b | all five | 6 | 1 | 11 | 30 | 10 |
| b609 | all five, regid 4 | 6 | 1 | 11 | 30 | 10 |
| b610 | all five, stride 2 | 6 | 1 | 11 | 30 | 10 |

b604 retired **14 of 14** band draws, and those reps are the same two heights (512 and 256) that the wedging
builds die on. So the height is not a variable, and **the wiring is causal** — established by a control, not
by subtracting a difference in the source.

**Two fields have now been varied with no effect**, and the invariance is itself the evidence:

- b609: `A_REGID` 8 -> 4 (r2 -> r1)
- b610: `STRIDE_IN_VPC` 1 -> 2

Whatever wedges is wrong for **every** register and **every** stride. The one property r1 and r2 share is
that **no instruction writes them**: `kIr3FetchVertex` is `mov r0.x, r1.x` and three more — r1 is the fetched
attribute, r2 is written by nothing at all, and r0 is the only register an instruction in this driver
produces.

**b611** therefore exports **r0** (`A_REGID` 4 -> 0, `0x604` -> `0x600`) with every other field held. This is
the positive form of the test: deleting `SP_VS_OUT[0]` would test the same idea negatively while leaving
`TOTALVSOUTVAR` 1 describing a varying that is not declared — two faults at once. The varying this produces
is the clip position, not a UV: a wrong value in a correct shape, which is what the question needs.

**One defect noted and deliberately not fixed yet.** The base state writes `SP_VS_PARAM_REG` inside a
3-dword block from 0x22c4 (:7427), with `PSIZEREGID` = `0xFC` — the value b341 identified as the difference
between a draw that covers nothing and one that covers its target. The per-draw block then rewrites
`0x00100000`, which sets `PSIZEREGID` back to **0**, i.e. "the point size lives in r0.x", which is the
position's x and negative. That is a real defect, it is not the wedge (a negative point size covers nothing
without stalling the pipe), and it must not be bundled with this boot.

## §7.147 — b611: r0 wedges too, and `busy` names the whole pipeline, not a stage

b611 exported **r0** — `A_REGID` 4 -> 0, `0x604` -> `0x600` — the one register an instruction in this driver
actually writes (`mov r0.x, r1.x` and three more). The capture confirms it moved
(`VS_OUT0 0x00000600 PRIMVTX 0x242`) and the wedge is identical to b605/b608/b609/b610: `landed 4` ×1,
`landed 0` ×11, `fences 0/4` ×30, `fences 3/4` ×2, `rptr 8400`, PANIC 0.

**Three registers and two strides, five boots, one signature.** r2 (nothing writes it), r1 (the fetch writes
it), r0 (an instruction writes it); stride 1 and stride 2. The exported register is therefore **not** the
wedge, and the stride's *value* is not either.

**The reading error, because it cost three boots.** Every stalled submission reports

```
busy HI,CP_ME,CP_NRT,PC_DCALL,VPC,SP,HLSQ,GPU_NOHC,GPU
```

That is the **entire pipeline**, and the log's own tail says "parked at `CP_WAIT_FOR_IDLE`: the PIPE never
went idle". Reading "VPC and SP are busy" as "the interpolator is the fault" is over-reading a *global* stall
as a *stage* identification — the same class of error as measuring the writer instead of the reader. It sent
b609, b610 and b611 at the register field. **A busy bit says a block has not drained, not that it is the
cause**; only removing an input names a cause.

**The ring trace, which is worth having exactly.** In b611:

| submission | start | fences |
|---|---|---|
| rep 1 layer B, 1242x512, no wiring | — | **4/4**, `landed 4 changed 4096/4096` |
| rep 1 layer A, 1242x256, wiring | 8161 | **3/4** — one fence never fires |
| rep 2 layer B | 8324 | **0/4**, `rptr` stops at **8400** |

So the VAR draw is submitted, partially completes, and wedges the pipe; every later draw is written into a
ring the CP has stopped reading. `rptr` freezing *inside* the next submission is collateral, not a second
fault — the distinction matters because it is what makes the VAR draw the only suspect.

**Two candidate causes remain, and they are the only untested split in the wiring:** the four state words,
and `PC_PRIM_VTX_CNTL` being nonzero in `STRIDE_IN_VPC`. **b612** reverts that register to `0x240` — the value
all 14 retiring band draws use, so a known-good state rather than a second new one — and keeps the four
words. If it boots, nonzero `STRIDE_IN_VPC` is the wedge and the reason 1 and 2 both failed is simply that
both are nonzero. If it wedges, the four writes stall the pipe and the first to bisect is
`SP_VS_PARAM_REG`, the only one that clobbers a field b341 showed to be load-bearing.

**Noted, not yet acted on:** `VPC_VARYING_INTERP` (0x2282) and `VPC_VARYING_PS_REPL` (0x2286) are written
nowhere in this driver. The interp default is `SMOOTH = 0` and therefore valid, but `a3xx_repl_mode` has
**no zero value** (`S = 1`, `T = 2`, `ONE_T = 3`), so `VPC_VARYING_PS_REPL` = 0 is an undefined mode. That is
a candidate only if b612 fails, and it is recorded here so it is not rediscovered as new.

## §7.148 — b612: PRIMVTX is innocent, the four writes are the wedge, and the six-build identity problem

b612 reverted `PC_PRIM_VTX_CNTL` to `0x240` — the value all 14 retiring band draws use — and kept the four
state words. The capture confirms `PRIMVTX 0x240`, and the wedge is unchanged: `landed 4` ×1, `landed 0` ×11,
`fences 0/4` ×30, `fences 3/4` ×2, `rptr 8400`.

So `PC_PRIM_VTX_CNTL` is **innocent**, and the four register writes are what stall the pipe. That is the only
suspect left, and it is a set of four.

| build | changed from the previous | result |
|---|---|---|
| b608 | varying FS out, wiring in | WEDGE |
| b609 | `A_REGID` 8 -> 4 (r1) | WEDGE |
| b610 | `STRIDE_IN_VPC` 1 -> 2 | WEDGE |
| b611 | `A_REGID` 4 -> 0 (r0, instruction-written) | WEDGE |
| b612 | `PRIMVTX` -> 0x240 | WEDGE |

**b613 splits the four in two**, which identifies it in two boots rather than up to four: kept is the
declaration (`SP_VS_OUT[0]`, `SP_VS_PARAM_REG`); dropped is the destination and the mode
(`SP_VS_VPC_DST[0]`, `SP_FS_FLAT_SHAD_MODE_0`). A boot names the dropped pair, a wedge names the kept pair,
and b614 finishes either way.

**The identity problem, and the fix.** From b605 to b612 — seven builds — every image was
**string-identical to its neighbours**. `0x604`, `0x242`, `0x240`, `0x600` are code constants, not strings,
so no check on the image could tell them apart and the sha256 was the entire identity. Every runner carried
a paragraph saying so, and every runner had to refuse the previous builds by hash.

b613 emits a new line — `-- b613: VPC_DST and FLAT_SHAD NOT emitted` — so the capture itself names the
build. That is worth doing on purpose: **a build that changes only a constant should also change a string**,
even a diagnostic one, because the string is the only identity a flash can be verified against. Seven
consecutive hash-only builds is seven chances for a wrong image to look like a right one.

## §7.149 — b613: the panic is not the scale, it is any change to this function's SHAPE

b613 removed two of the four state writes — `SP_VS_VPC_DST[0]` and `SP_FS_FLAT_SHAD_MODE_0` — to split the
set in two. It **panicked**, and the frame is b603's, b606's and b607's:

```
OP2 PANIC: Kernel data abort. (saved state: 0xfffffff004302b30)
   x0: 0xfffffff007005490   x2: 0xfffffff00760cc1c
```

— the identical pair, differing only in the stack address, immediately after an arm's verdict. **A build with
nothing to do with the scale reproduced the scale panic.**

**So the panic is not about the scale block. It is a latent fault that any change to the compiled SHAPE of
this path triggers, and immediate-only changes do not:**

| build | change | shape | result |
|---|---|---|---|
| b603 | scale block added | changed | **PANIC** |
| b606 | scale block, gate term removed | changed | **PANIC** |
| b607 | scale block moved to a noinline helper | changed | **PANIC** |
| b613 | **two calls removed** | changed | **PANIC** |
| b608 | ternary -> constant | immediate | BOOT |
| b609 | `A_REGID` 8 -> 4 | immediate | BOOT |
| b610 | `STRIDE_IN_VPC` 1 -> 2 | immediate | BOOT |
| b611 | `A_REGID` 4 -> 0 | immediate | BOOT |
| b612 | `PRIMVTX` -> 0x240 | immediate | BOOT |

The b607 result is what makes this precise: moving the block into its own function *removed* a body from
`drawPrepare()` and added a call, and it still panicked. So it is not frame growth in one direction — it is
that the function does not survive being recompiled differently. Removing code panics exactly as adding it
does, which is why "make the block smaller" was never going to work.

**The consequence for the bisect, which is the reason this section exists.** Splitting the four writes by
removal is impossible: every "write three instead of four" build is a shape change and dies before it can
answer anything. **Values are the only available axis.** That is a hard constraint on the remaining work, and
it would have been discovered five boots earlier by removing one call instead of editing constants.

**And a defect in the instrument, found the same boot.** b613's runner checked for the build's marker string
and, not finding it, printed *"THE IMAGE WAS NOT b613"* — for a boot that had simply died before reaching the
band path that prints the marker. The marker check was gated on nothing. It is now gated on the band path
having run at all, and a dead boot falls through to the panic branch. **A check that cannot distinguish "the
feature is absent" from "the boot never got there" reports the wrong one confidently** — the same defect the
verdicts have been fixed for, reappearing in a runner written the same day as the fix.

**b614** therefore restores the four writes at b612's shape and changes **one immediate**: `SP_VS_PARAM_REG`
from `0x00100000` to `0x0000FC00`, which is exactly what the base state writes at :7427 and exactly what all
14 retiring band draws use. The per-draw value had been setting `TOTALVSOUTVAR` 1 *and* dropping
`PSIZEREGID` to 0, which b341 showed means "the point size lives in r0.x" — the clip position's x, negative.

## §7.150 — b614: the pipe runs with all four writes. A bootable baseline, and two fields changed at once

b614 restored the four state writes at b612's shape and set `SP_VS_PARAM_REG` to `0x0000FC00` — the value the
base state writes at :7427 and the value all 14 retiring band draws use. **It drew.**

```
PANIC 0     'b584 C arm 3' 11     b603 VAR 7 / LINK 14
band draws landed 4 : 14          landed 0 : 0
control fences 0/4  : 0           control fences 3/4 : 0
'rptr 8400' frozen  : 0           ring 10550 -> 12140
```

Fourteen of fourteen band draws retired, nothing wedged, and the ring advanced past the point where every
build since b605 had frozen. **This is the first bootable baseline since b605**, and it establishes something
the last six boots could not: **the four register writes are harmless in themselves.** The wedge was never
the act of writing them.

**But it changed two fields, not one, and the runner said "one immediate".** That was wrong:

| field | b612 | b614 |
|---|---|---|
| `PSIZEREGID` bits 8:15 | `0x00` | `0xFC` |
| `TOTALVSOUTVAR` bits 20:24 | 1 | 0 |

Either could have removed the wedge, and b614 cannot separate them. **b615** sets `TOTALVSOUTVAR` back to 1
with `PSIZEREGID` still `0xFC` — `0x0010FC00` — which separates them in one boot.

**The rule this keeps teaching, now written down because it has now cost three runner corrections.** A
register like `SP_VS_PARAM_REG` is a *packed field*, and comparing two values of it as "one constant changed"
is a claim about the fields, not about the number. `0x00100000` -> `0x0000FC00` looks like one edit and is
two. **Decompose both values field by field before calling a change single.** The same mistake, in the same
family, was §7.144's: `0x608` "looked like" `A_COMPMASK 0x6 | A_REGID 4<<8` and was `A_REGID 8`.

**What b341 predicts for b615.** b341 measured that `PSIZEREGID` 0 makes a draw *cover nothing but still
retire* (b337/b340) — it does not stall the pipe. So the expected answer is that b615 wedges, `TOTALVSOUTVAR`
1 is the wedge, and `PSIZEREGID` is exonerated twice over. If instead b615 boots, then `PSIZEREGID` 0 was
stalling the pipe in *this* configuration and b341's result does not transfer — which would need explaining
before anything else is built on it.

## §7.151 — b615: the wedge is TOTALVSOUTVAR, and it is one packet position

**b615 wedged. That was the pre-registered prediction and it is the answer** — PARAM
`0x0010FC00` (TOTALVSOUTVAR 1, PSIZEREGID 0xFC) stalls the pipe, so PSIZEREGID is exonerated
and the varying count is the wedge. But b615 did not wedge *at the start*, and the difference
between "wedges" and "wedges here" is the whole value of the boot:

```
b615   retires 306   first failure line 5196   fences 3/4  RPTR=8324  start=8161 w=163
b612   retires 306   first failure line 5210   fences 3/4  RPTR=8324  start=8161 w=163
b614   retires 332   first failure        none
```

b612 and b615 differ in exactly one field of one register — PSIZEREGID 0x00 vs 0xFC — and
their first failure is **the same fence (`0x500004e8`), the same `RPTR` (8324), the same
`start`/`w` (8161/163), and the same retire count (306)**. b614, whose only difference is
TOTALVSOUTVAR 0, crosses `rptr 8324` and retires **26 more times** before the capture window
closes (332 − 306 = 26, exactly). After b615's failure there are **zero** retires in the rest
of a 230 s boot.

So the claim §7.150 left open is closed on both sides:

| build | PARAM | PSIZEREGID | TOTALVSOUTVAR | outcome |
|---|---|---|---|---|
| b612 | `0x00100000` | 0x00 | 1 | wedge at rptr 8324 |
| b615 | `0x0010fc00` | 0xFC | 1 | wedge at rptr 8324 |
| b614 | `0x0000fc00` | 0xFC | 0 | passes rptr 8324, 332 retires |

**PSIZEREGID is not the wedge, and b341 did not need to transfer**: it never was. What the three
builds prove is narrower and better — *declaring one VS output varying, when the vertex stage
exports none, kills the pipe at a specific point in the stream, not at the first draw.*

**That last qualification is the finding, and it is the reason the b615 runner's wording had to be
corrected.** The runner said "STILL WEDGED -- exactly as b612", which is true of the mechanism and
false of the onset: the first 306 draws carried the same declaration and retired 4/4. A declaration
that is fatal only after 306 repetitions is not a rejection at parse time; it is a **resource that
is consumed one draw at a time and never returned**. The VPC is told, per draw, to interpolate a
slot the SP never fills — and the obvious reading is that each such draw leaves an allocation
behind until there is none.

**Two things this does NOT say, both worth writing down before they get assumed:**

- **306 is not a budget, it is a position.** The packet stream is deterministic and identical
  between b612 and b615, so the 306th draw is the same draw in both. The identical number is
  *expected* under both readings — a budget of 306 and a particular draw at index 306 — and this
  boot cannot separate them. What it does separate is that b614, at the same position, is unharmed.
- **The userland UI arriving is a coincidence of time, not a cause.** `USERLAND UI LIT` appears at
  line 5187 (b615), 5209 (b612) and **5239 (b614, which does not wedge)**. It is within ten lines
  of the failure in the two builds that fail and is followed by 332 healthy retires in the build
  that does not. It was checked *because* it looked causal, and it is not.

**b616 is already built and is the right next move** (`0x00a628e4…`): keep TOTALVSOUTVAR 1 and tell
the **VPC** the same thing — `VPC_ATTR` TOTALATTR 1, `VPC_PACK` NUMFPNONPOSVAR 1 / NUMNONPOSVSVAR 1,
applied only to the band draw through `gOP2BandVar`. a3xx.xml says the two PACK fields are "always
seem to be set to same as TOTALATTR"; until now this driver told the SP "one varying out" and the
interpolator "none". A VPC asked to interpolate into no slot is a wait, which is the exact signature
here: `fault 0 int0 0`, `me=0x20000000`, `parked at CP_WAIT_FOR_IDLE`.

**And b616's criterion has to be a number, not a boolean.** "Boots" is satisfied by 306 draws —
which *is* the failure. The bar is b614's own: **more than 306 control retires and zero
`fences 3/4`**. The b615 runner's `LAND4 >= 2` branch would have called a build that dies at 306 a
success had `F34` not caught it; the count is the measurement, and it is available in every capture.

### §7.151a — the failing draw is not rejected, it stops at exactly half

One number from the same two captures, worth separating from the verdict because it constrains
*where* the stall is:

```
b612  first failing control draw: changed 2048/4096  outside 0  first 0xff78ffff
b615  first failing control draw: changed 2048/4096  outside 0  first 0xff78ffff
b615  the draw before it:         changed 4096/4096  outside 0  first 0xff78ffff
```

The draw **started correctly** — the first dword is the same `0xff78ffff` the successful draws
write — and stopped at exactly half the 64×64 measurement window. A draw refused at issue would
have left `changed 0/4096`; this one left 2048. So the exhaustion happens **inside** the draw, at
the point where the second half of the tile needs the varying, and the fence that never returns is
that draw's own completion fence.

**What it does not tell us:** why half. There is no bin-height configuration in this driver to
point at (`grep BIN_HEIGHT` → nothing), and 32 rows is not a boundary the code names. Recorded as
a repeatable signature with no mechanism attached, because the next build either makes it
disappear — which is the answer — or makes it reappear, in which case its shape is the only clue
we have.

## §7.152 — b616: the VPC count is not the contract, and §7.151's "306" was a SCHEDULE

**b616 did what b615 could not and returned a null**: it told the VPC the same number the SP was
told — `VPC_ATTR` TOTALATTR 1, `VPC_PACK` 0x00010100 — and the pipe stalled in exactly the same
place. Pre-registered as "if it dies at 306 again, the VPC count is not the whole contract"; it did.

```
b616  PARAM 0010fc00  VS_OUT0 00000600  retires 306  fences 3/4 x2  frozen rptr x10  page distinct 1
```

**But the reason it died "at 306 again" is not a count, and §7.151 said it was.** Three measurements,
all free, all from logs already on disk, dismantle it:

**1. The ring address is exonerated.** The first failure is at `start=8161 w=163` → `RPTR=8324` in
b605, b608, b609, b611, b612, b615 and b616 — seven builds. The ring is ~15360 dwords usable and
it **wraps**: b615 and b605 each wrap three times before the failure, at 62, 158 and 255 retires.
Position 8324 was therefore **crossed cleanly three times** and failed on the fourth pass. An
address that is harmless three times is not the cause.

**2. The count is identical because the STREAM is identical.** The rptr progression is the same
dword for dword in b605, b608, b612, b615 and b616 (`144 544 854 1265 1575 …`). Every build since
b605 emits the same packets in the same order; only the *values* inside them moved. So "306 draws"
and "rptr 8324" are one fact, and neither could ever be separated by these boots.

**3. The failure is the FIRST draw that carries the declaration, and 306 is just how many draws
came before it.** This is the one that matters:

```
first `b603 VAR` line      retires AFTER it
b614  line 5185 (VSOUTVAR 0)      26      <- the declaring draw is harmless
b615  line 5166 (VSOUTVAR 1)       0      <- and the pipe is dead
b616  line 5175 (VSOUTVAR 1)       0
```

The first band draw of the boot is the first draw that declares a varying, and it arrives ~60 s in,
when userland lights the surface. **306 is the number of sweep draws that happened to precede it**,
identical across builds because a deterministic boot reaches the client's first present after a
deterministic number of draws. b605's own note said exactly this — *"the very next draw … gets
`fences 3/4`"* — and §7.151 turned that into a budget it never measured.

**The correction, stated plainly: the declaration stalls the pipe AT THE DRAW THAT CARRIES IT.** It
always did. There is no leak, no 306-slot pool and no accumulating resource; there is one draw that
the GPU will not complete, and every build has been failing on it since b605. What b615 and b616
bought is the elimination of two candidate causes — PSIZEREGID, and the VPC's declared slot count —
not a new mechanism.

**What survives from §7.151:** the three-build table (b612/b615 wedge, b614 passes) is still a real
measurement of *which field* is fatal, and PSIZEREGID is still exonerated twice. **What does not:**
"a resource consumed one draw at a time", and "306 is not a budget, it is a position". Both were
readings of a coincidence that a wrap count and a VAR-line position dissolve in five minutes.

**And the rule this earns, because it is the same mistake this project keeps making in new
clothes:** *an identical number across builds is evidence of a fixed schedule, not of a shared
resource, unless the builds' streams differ.* Here the streams were byte-identical, so the number
was the clock — and the clock was the client's first present.

## §7.153 — the reference emission, obtained: the varying path is TWO passes, and this driver has one

`ref/mesa-22.3.6/` held the ISA but not the emitter, so every question about *which registers a
varying needs* has been answered by inference. The emitter is now on disk at
`ref/mesa-22.3.6/fd3_program.c` (18,024 bytes, fetched from the Android mirror of mesa `main`;
`fd3_emit.c`, 38,265 bytes, alongside it). It is C, not XML, so the generation warning that applies
to the ISA does not apply to it — and it answers b616's question in one read.

**1. `TOTALATTR` is not a number you choose, and the value is not the same in both passes.**

```c
   if (emit->binning_pass) {
      OUT_PKT0(ring, REG_A3XX_VPC_ATTR, 2);
      OUT_RING(ring, A3XX_VPC_ATTR_THRDASSIGN(1) | A3XX_VPC_ATTR_LMSIZE(1) | ...);
      OUT_RING(ring, 0x00000000);
   } else {
      ...
      OUT_PKT0(ring, REG_A3XX_VPC_ATTR, 2);
      OUT_RING(ring, A3XX_VPC_ATTR_TOTALATTR(fp->total_in) | ...);
      OUT_RING(ring, A3XX_VPC_PACK_NUMFPNONPOSVAR(fp->total_in) |
                        A3XX_VPC_PACK_NUMNONPOSVSVAR(fp->total_in));

      OUT_PKT0(ring, REG_A3XX_VPC_VARYING_INTERP_MODE(0), 4);
      OUT_RING(ring, vinterp[0]); ... OUT_RING(ring, vinterp[3]);
      OUT_PKT0(ring, REG_A3XX_VPC_VARYING_PS_REPL_MODE(0), 4);
      OUT_RING(ring, vpsrepl[0]); ... OUT_RING(ring, vpsrepl[3]);
      OUT_PKT0(ring, REG_A3XX_SP_FS_FLAT_SHAD_MODE_REG_0, 2);
      OUT_RING(ring, flatshade[0]); OUT_RING(ring, flatshade[1]);
   }
```

**The binning pass is told `TOTALATTR` 0. The render pass is told `total_in`, and it is told three
more register groups that the binning pass does not get.** b616 wrote `TOTALATTR` 1 with no pass
distinction — the render-pass value applied to a driver that only has one pass — and it stalled. That
is not a surprise any more: it was half of a two-pass protocol.

**2. The three groups the render pass needs, and what this driver writes of them.**

| register | offset | fd3 (render pass) | this driver |
|---|---|---|---|
| `VPC_ATTR` / `VPC_PACK` | 0x2280 / 0x2281 | `total_in`, `total_in` | written, band only (b616) |
| `VPC_VARYING_INTERP[0..3]` | **0x2282..0x2285** | `vinterp[]` | **never written** |
| `VPC_VARYING_PS_REPL[0..3]` | **0x2286..0x2289** | `vpsrepl[]` | **never written** |
| `SP_FS_FLAT_SHAD_MODE[0..1]` | 0x22e8 / 0x22e9 | `flatshade[]` | written (0) |

**The two missing groups are contiguous with the one the driver already writes.** 0x2280 through
0x2289 is one run: ATTR, PACK, INTERP[0..3], PS_REPL[0..3]. The driver's existing packet writes 2
dwords of that run; the reference writes 10.

**3. What the values would be, for our one smooth vec2 varying.** From the component walk
(`compmask & 0x1` and `& 0x2` → `SMOOTH`, `& 0x4` → `0b10` ZERO, `& 0x8` → `0b11` ONE; `loc++` per
component), and `vpsrepl` stays zero unless a varying feeds a point coordinate: **all ten dwords are
zero for this draw.** That is worth knowing before the boot, because it means the experiment is not
"write the right values" — it is "write them at all", and a null then means the *reset* value of the
interpolator's mode table is already zero and the table was never the problem.

**4. The structural consequence, stated before b617 rather than after it.** The reference produces
varying data in the binning pass and consumes it in the render pass. `docs/11` §7.126/§7.129 record
that this driver runs **no binning pass at all** (`ENABLE_GMEM` clear, `BUF_BASE` a system address,
"no binning pass, no resolve"). If the mode tables are the last render-pass difference and b617
still stalls, then the varying is not blocked by a register — it is blocked by the absence of the
pass that writes the data the interpolator reads, and that is a rung of a different size.

## §7.154 — b617: the mode tables are not it, and the null is PROVED to have run

**0 retires after the declaring draw.** Same signature as b615 and b616: `fences 3/4` x2, frozen rptr
x10, 306 total retires, control page 1 distinct dword.

**And this null is not a null about the build.** The band draw's `VPC_ATTR` packet grew from 2 dwords
to 10, and the failing packet's own length moved with it:

```
b616  first failure  start=8161 w=163
b617  first failure  start=8161 w=171      <- +8, exactly the 8 dwords added
```

So the ten-dword packet **reached the ring and was consumed**, and the pipe still stalled. That is the
difference between "the change did not take" and "the change took and did not help", and it is the
first time this series has had it for a varying experiment. It also settles an old confusion: the draw
that fails **is** the band draw — the `control:` prefix on the line is the measurement's label, and the
packet length is what proves which draw it belongs to.

**§7.153's closing paragraph was wrong and this is the correction.** It said *"the reference produces
varying data in the binning pass and consumes it in the render pass."* The reference says the opposite:

```c
   if (emit->binning_pass) {  ... VPC_ATTR: THRDASSIGN|LMSIZE ...  VPC_PACK 0 }
   else                     {  ... VPC_ATTR: TOTALATTR(total_in) ... VPC_PACK(total_in) ... }
```

The **binning pass is told `TOTALATTR` 0** — it handles no attributes at all. The varying is declared
and interpolated in the **render pass**, which this driver does have. So "no binning pass" was never
an explanation of the stall, and the fact that b617 closed the render-pass register set without moving
it does not point at the binning pass for the reason I gave.

**What it does point at, and the distinction matters.** A varying is not only interpolated — it is
**stored**. The VPC writes per-bin data to a buffer whose address, size and pipe layout come from
registers this driver never writes, all of them belonging to the binning infrastructure
(`ref/mesa-22.3.6/fd3_gmem.c`):

```c
   OUT_PKT0(ring, REG_A3XX_VSC_BIN_SIZE, 1);      /* bin_w, bin_h        */
   OUT_REL0(ring, fd3_ctx->vsc_size_mem);         /* VSC_SIZE_ADDRESS    */
   OUT_PKT0(ring, REG_A3XX_VSC_PIPE(i), 3);       /* config, DATA_ADDRESS, DATA_LENGTH */
   OUT_PKT0(ring, REG_A3XX_VSC_BIN_CONTROL, 1);   /* BINNING_ENABLE      */
```

`grep -c "VSC_" OP2GPU8916.cpp` → **4, and every one of them is a comment or a register dump.** The
driver writes none of these. That is a coherent reason a draw with no attributes completes and a draw
with one does not: **position goes straight to the RB; an attribute has to be written somewhere, and
the somewhere is unconfigured.** `fault 0`, `int0 0`, `parked at CP_WAIT_FOR_IDLE` is what a write
into an unconfigured destination looks like from the CP's side — a wait, not a fault.

**Stated as a hypothesis, not a finding.** It is consistent with every measurement in b605-b617 and it
is *not* yet measured. The next boot has to be chosen so that it distinguishes it from the cheaper
alternative below, rather than assuming it.

### The cheaper question, which comes first

The position **is** interpolated — every draw gets one, with `TOTALATTR` 0, and the band draws a flat
colour from it. The driver's own convention says where it lives: `SP_VS_VPC_DST` is written as
`loc + 8` because *"after r0 0..3 and clip 4..7"*. If that is right, then **l[0..3] already holds the
interpolated position in the FS's local memory, and the FS can read it without declaring anything.**

That is one dword of ISA. `kIr3FsVarTex`'s first pair is `0x02C00010, 0xC7C20004` = `ldlv.f32 r1.xy,
l[8], 2`, whose OFF field is bits 1:13 → `(0x02C00010 >> 1) & 0x1fff` = 8. Setting OFF to 0 gives
`0x02C00000` — `ldlv r1.xy, l[0], 2` — and every other dword stays byte-for-byte, so the program length,
both length registers and the shape of the function do not move.

**The prediction, pre-registered:** with `TOTALVSOUTVAR` 0 and no wiring (b614's known-good
configuration) and only that one dword changed, the band's control page will hold **more than one
distinct dword** — a gradient or a split — because the UV then comes from the pixel's own position.
A single distinct value means l[0] is empty, the position is not delivered there, and the VSC
hypothesis above is the next rung.

---

## §7.155 The verdict harness must emit exactly one token, and a checker must know what its input can bear

b618's harness was written the way all the others were: a chain of `if`/`elif`, each branch printing a
sentence in prose. Proving it exclusive meant reading the printed text, and the reading was wrong —
`flat_notlanded` counted **two** branches. The cause was not a logic fault: the `DIST == 1` outcome
*contains* a qualifier ("BUT THE BAND DID NOT LAND"), nested inside the branch rather than as a sibling,
so a checker that counts labels counts the parent and the qualifier.

That is an ambiguity in the *instrument*, and it is the same family as b600's map: **a checker that
counts lines is answering a different question from the one the harness is answering.** The fix is not
prose. Each outcome now prints exactly one `VERDICT: <token>` line, and the token is what is counted.

Two properties then had to be separated, because only one of them is true of every input:

- **EXCLUSIVITY** — one verdict per log. True of any log whatsoever. This is the property that makes a
  reading reproducible instead of a judgement call.
- **DISTINCTNESS** — every token differs. This is a property of a **coverage set**: a synthetic set
  built to reach every outcome. Real logs are not a coverage set. Two real captures (b616, b617) both
  reading `wrong_image` is the *correct* answer; demanding distinctness of them reports a fault that is
  not there. `tools/verdict-exclusive.sh` asserts the first always and the second only under `--cover`.

**A check that cannot fail is not a check**, so the checker is proved in three directions, not two:

| direction | input | required |
|---|---|---|
| coverage | 8 synthetic fixtures, one per outcome | 8/8 exclusive, 8 distinct |
| refusal | `/tmp/b616-live.log`, `/tmp/b617-live.log` | both `wrong_image`, and the harness prints *why* |
| negative control | a deliberately ambiguous two-label harness | **FAIL** |

The third one is the one that is usually skipped. Without it, "PASS" means only that the checker ran.

The slice that makes this possible is `"=== the facts, measured from the log ==="` onward — the harness
proper — with `$L` and `$MARK` supplied from outside. **`$MARK` must be supplied**: leaving it unbound
makes `grep -F ""` match everything and every log look like the right image, which is how an earlier
version of this proof reported a b616 log as "THE DECLARING DRAW RETIRED".

## §7.156 The VSC destination is the binning pass's, not a varying's — the hypothesis in §7.154 is falsified

§7.154 recorded, as a hypothesis, that *"a varying is also STORED … an attribute needs a destination,
and the destination is unconfigured."* Reading the reference properly falsifies it at zero boot cost.

`fd3_gmem.c:1007` gates the whole VSC consumption on `use_hw_binning(batch)`, and that is:

```c
return fd_binning_enabled && ((gmem->nbins_x * gmem->nbins_y) > 2);
```

so with **≤ 2 bins** — or with scissor optimization active, which returns false at line 149 — fd3 takes
the `else` branch: `PC_VSTREAM_CONTROL` 0, `CP_SET_BIN_DATA` **not emitted**, no `BIN_DATA_ADDR`, no
`BIN_SIZE_ADDR`, no VSC pipe read at all. And that path renders varyings correctly. Therefore:

- **VSC is where the BINNING PASS puts the VS output it hoisted, so the render pass need not re-run the
  VS per bin.** It is an optimization's storage, not the place a varying lives.
- **"No VSC ⇒ no varying" does not follow.** The render pass can interpolate a declared varying with
  every VSC register untouched.
- The §7.154 wedge story — *a write into an unconfigured destination is what a wait looks like* — is
  therefore **not** the explanation of the `TOTALVSOUTVAR` 1 stall. It was a coherent story, and
  coherence is what made it worth writing down as a hypothesis; it is not evidence.

What survives is the cheaper question, which is the one b618 asks, and its priority is now higher
rather than lower: if a varying needs no external destination, then the interpolated position that
every draw already produces is the most likely thing to be readable in the FS's local memory.

Two corrections to the reference inventory itself, both found while checking this:
`ref/fd3/` is where the C sources are (`ref/mesa-22.3.6/` holds only the XMLs), and four of the eight
files in `ref/fd3/` are 14-byte `404: Not Found` stubs — `adreno_common.xml`,
`freedreno_ringbuffer.c`, `freedreno_ringbuffer.h`, `msm_ringbuffer.c`. The three that matter are
`fd3_program.c` 17,250 B, `fd3_emit.c` 33,180 B, `fd3_gmem.c` 36,974 B; the byte counts recorded at
§7.153 (18,024 / 38,265 / 41,947) are wrong, so a later reader comparing sizes would suspect
corruption where there is none.

### §7.155a The gate the harness was missing, found by reading the code instead of the result

Writing the exclusivity proof forced a read of `op2_c3_fs_select()`, and that read found a hole the
harness had carried since it was written: **`kIr3FsPosTex` is reached only if the plugin's declared name
resolves to index 1.** `gOP2FsProg` defaults to 0, so an unresolved name leaves the boot running
`kIr3MovOne` — a constant, which reads **flat by construction**. b618's `flat_landed` branch would have
said *"l[0] is NOT the pixel coordinate"* in that case, which is a fact about program 0, not about l[0].

This is RULES' oldest failure — *a check must tell "the feature is absent" from "the boot never got
there"* — and it was live in the harness that was about to be used. `op2_c3_fs_declare()` does print
`b554 DECLARE "%s" -> prog %d`, so the discriminator already existed in the log; nothing was checking it.
A ninth outcome, `prog_not_selected`, now gates every conclusion about the page.

**And the gate's own value is known before the boot:** both b616 and b617 print
`b554 DECLARE "ca_uber_fragment_lp0_cp0_fo1" -> prog 1, 0 draw(s) before this name`. So it reads 1 on
this exact configuration, which is what makes a `prog_not_selected` verdict on b618 informative rather
than noise — a gate whose expected value is unknown cannot distinguish a real anomaly from its own
misfire.

Fixture set is now 9, and the proof is 9/9 exclusive, 9 distinct, plus the two refusal logs and the
ambiguous-harness negative control.

---

## §7.157 b618: the program ran, the pipe did not stall, and neither witness can see it

b618 booted. `8c9bfeec…`, 256-byte CMDLINE with `op2gt=1`, preflight passed standalone and refused b617.
The facts, all measured:

| fact | value | what it settles |
|---|---|---|
| `PANIC` | 0 | no shape fault |
| `b618 band draws` | 14 (7 frames) | the band path ran |
| `b603 VAR` lines | **0** | nothing declared — the round's premise held |
| `fences 3/4` | **0** | **no wedge** — the b615 stall is absent |
| band `landed 4 / 0` | **14 / 0** | every band draw retired |
| control retires | 332 | the control path ran |
| `FS program selected` | **prog 1** | the gate of §7.155a passed |
| `b552 FS PROG instr0` | **`02c00000 c7c20004`** | the new program is in place — `ldlv r1.xy, l[0], 2` |

**The positive result is real and it is the first of its kind: reading `l[0]` with nothing declared does
not stall the pipe.** b615/b616/b617 all wedged at the draw carrying the declaration, with
`fences 3/4` and `landed 0`. b618 retires 14/14 with `fences 3/4` 0. So `ldlv` into the fragment stage's
local memory is not itself the wedge, and the wedge is specific to declaring an output.

**The negative result is that the round's criterion was blind.** The harness printed `flat_landed`:
*"THE CONTROL PAGE HOLDS ONE DISTINCT DWORD — l[0] is NOT the pixel coordinate in a usable form."*
That conclusion is not supported, and the reason is in the logs already on disk.

### The criterion has been reading a constant since b582

The control page's value across every capture that carries the histogram:

| builds | control page | note |
|---|---|---|
| b564–b566 | `0x80808080` | FS wrote 0.5 in all four channels |
| b567–b570, b573–b581 | `0xffff00ff` | the FS program's later instructions changed |
| b571 | `0xaa1303e0` | a deliberate test pattern |
| b572 | `0xdeadbeef` | a deliberate test pattern |
| **b582 – b618** | **`0xff04ffff`** | **12 of 13 captures** |

So the page *is* sensitive to the FS in general — it tracked a 0.5 output to `0x80808080`, and it carried
two hand-placed patterns. But from **b582** it has read `0xff04ffff` in every capture, including:

- b598, where `c0.z` was moved to reach a colour channel,
- b604, with no varying wiring at all,
- **b614 and b617, whose FS program provably wrote 0.5 to r0.xyzw** (`instr0 3f000000 20444000`),
- **b618, whose FS program reads `l[0]` and samples** (`instr0 02c00000 c7c20004`).

A program that writes a constant and a program that samples a texture cannot both produce `0xff04ffff`
unless something between the FS and the page dominates the value. **So the distinct-dword count on this
page has not been a measurement of the FS since b582.** The single exception, b606/b607 at `0xffff00ff`,
is the pair whose added code panicked — a third state, not a counterexample.

The band page is no better for this question: b618 reads `first 0xff78ffff changed 4096`, **byte-identical
to b614**. It *is* FS-sensitive when the experiment is aimed at it (b599/b600 `0xffffffff`, b601/b602
`0xbfd589e6` — the alpha experiments moved it), but for b618 it did not move, and its red channel is the
arm TAG written from `gOP2ArmN` (§7.135), not a sampled texel.

**This is M3's lesson again, one layer out.** §7.129: *"nz never measured the band; the EXTENT did."*
Here: *the distinct-count never measured the FS; a constant did.* The criterion `distinct > 1` is
satisfied by a page that holds any single value — **including one that no longer depends on the program
under test** — so it cannot fail when the instrument dies. A criterion whose failure mode is
indistinguishable from its success is not a criterion.

### What b618 therefore establishes, and what it does not

- **Establishes:** `ldlv r1.xy, l[0], 2` is a legal, non-wedging instruction in this pipeline with
  `TOTALVSOUTVAR` 0; the band path runs it 14/14; no declaration is needed to reach it.
- **Does not establish:** anything about the *contents* of `l[0]`. The prediction registered in
  `tools/b618-run.sh` and in §7.154 — *"more than one distinct dword"* — **failed**, but it failed
  against a witness that cannot move, so the failure is a fact about the witness, not about `l[0]`.

### The next boot is differential, not absolute

The absolute criterion is dead. What survives is a comparison the dead page cannot fake: **make a change
that must move the page if `l[0]` is live, and ask whether the page MOVES**, rather than asking what
value it holds.

`c0.x`/`c0.y` are the UV scale, currently 1/w and 1/h. Setting them to 1.0 makes the UV the coordinate
itself. If `l[0]` carries a live per-fragment coordinate, the UV changes and the sampled texel changes —
the page moves. If `l[0]` is empty, the UV stays 0 and the page is bit-identical.

**And the boot is its own positive control:** a page that cannot move for a known UV change is a blind
witness and must be fixed before any further question is asked; a page that moves has answered the
question and validated itself in the same capture. That is one constant, no program change, no new
call — the shape rule of §7.149 is not touched.

### §7.157a Two near-misses found while checking that verdict

**1. `prog 0` is a literal, not a reading.** The control line ends
`ARM where %u prog %u` in the `gOP2FsArm` branch but
`ARM where 99 prog 0` — **a hardcoded string** — in the else branch. b618's line is the else branch, so
`prog 0` says only "this was not an arm". For one step it looked like the control draw had run program 0
while the DECLARE said 1, which would have explained the flat page as *the wrong program ran* and made
the whole `page_blind` reading a misattribution. **A rendered number in a log is not a variable until
its print site is read** — the same family as b561's format-string grep and b613's marker check.

**2. The two lines the verdict compares are not the same draw.** The histogram is gated on
`gOP2DrawSeen < 10U` (line 21590) and therefore describes an **early** draw; the
`control into the driver's own page …` line prints on **every** draw. The runner takes `tail -1` of each
independently, so it compares an early histogram against a late control line. In b618 those disagree on
the page's first dword — `first 0xff78ffff` from the last control line, `0xff04ffff x4096` from the last
histogram — and the disagreement is an artefact of the gating, not a property of the page.

**A comparison of two `tail -1`s is only a comparison if both lines are emitted once per event.** The
fix, for the next harness: print the histogram on the same draws as the control line (or print the
histogram's own draw index and compare only matching indices). Until then, the *across-builds* comparison
in §7.157 is still valid — every capture's histogram is the same early draw — but the *within-boot*
comparison of histogram against control line is not.

This also means the page is not frozen within a boot: it reads `0xff04ffff` at an early draw and
`0xff78ffff` at a later one. What froze at b582 is the **early** draw's value, and that is the one the
criterion has been reading.

---

## §7.158 b618 did not measure l[0] — the page printed the arm constant's own prediction

§7.157 concluded that b618's control page was **blind**, on the evidence that it read `0xff04ffff` in
12 of 13 captures including builds whose fragment programs provably differed. That conclusion was also
wrong, and the log had been printing the refutation next to the measurement the whole time:

```
b584 C arm 120 off 0 c0z 0x3ef10000 expect 0xff78ffff -- the RED byte is the arm
```

`b618`'s band page read **`0xff78ffff`**. The log predicted exactly that dword, from the arm constant,
before the draw. `0x3ef10000` is `0.470703125`, which is `0x78` after the unorm conversion, and the four
bytes of `0xff78ffff` are `r0 = (1, 1, c0.z, c1.x)` — which is `kIr3FsProbe`, byte for byte.

**There is exactly one program in the tree that computes `(1, 1, c0.z, c1.x)`: `kIr3FsProbe`.** And it is
written to the same page the selected program is written to:

```c
/* op2_gpu8916_draw_arm, :22078 */
const bool wantProbe = true;
const uint32_t wantProg = wantProbe ? 1U : 0U;
...
const uint32_t *prog = (wantProg == 0U) ? kIr3SamTex : kIr3FsProbe;
memcpy(gOP2ShaderFsVirt, prog, A306_INSTRLEN * 8U);
```

with the b582 comment directly above it explaining why it is a constant: *"here it must be a CONSTANT or a
stale reading could be the program instead of the constant block."* That was right for b582 and it was
never restored. **b618 therefore ran `kIr3FsProbe` for the thirty-seventh time and its `ldlv r1.xy, l[0], 2`
never mattered.**

This is b604's defect class exactly — a term that was correct for one experiment and outlived it. The
project has now paid for it twice.

### What this does to §7.157

§7.157 said the witness was blind. It was not. The page was reading **a real value, and a value the log
itself had predicted**. The fault was *which program ran*, not whether the page works. The distinction
matters: "the instrument is dead" and "the instrument is measuring the wrong subject" have different next
moves, and §7.157 would have spent the next boot rebuilding a page that was never broken.

Both readings failed for the same reason, and it is worth naming: **neither round had a positive control
for the witness.** b618 asked whether the page moved when the program changed, but never established that
the page *could* move for a program whose output it knew. A witness that has never been shown to respond
cannot have its flat reading believed, in either direction.

### The rule this adds

**When the log already contains a prediction, compare the measurement against it before inventing a new
explanation.** `expect 0xff78ffff` was printed on every capture of every build since b598. The measurement
matched it exactly and nobody read the two side by side — the harness grepped `control histogram` and
`b587 M3 surface` and never looked at the line that says what those should hold. A prediction that is
already in the log is the cheapest possible check and this project skipped it for 36 builds.

### b619: the positive control, pre-registered

The next question is not about `l[0]`. It is: **does a program's `r0` reach the page at all?** One program
with four distinct immediates answers it and cannot be confused with the probe, a sampler, or any
constant:

| instr | source | byte | note |
|---|---|---|---|
| 0 | `mov r0.x, 0.25` | `0x40` | 63.75, exact |
| 1 | `mov r0.y, 0.50` | `0x80` | 127.5, exact |
| 2 | `mov r0.z, 0.75` | `0xbf` | 191.25, exact |
| 3 | `mov r0.w, 1.00` | `0xff` | 255, exact |
| 4 | `end` | | |

The page must read **`0xffbf8040`**, a value that appears in no capture this project holds (checked against
every `/tmp/b5*-live.log` and `/tmp/b6*-live.log`, not assumed). Three outcomes, three different worlds:

- **`0xffbf8040`** — all four bytes: the program ran from instruction 0 and its `r0` reaches the page. The
  witness is alive, b618's flat reading was the probe, and the `l[0]` question is **unanswered rather than
  answered negatively**.
- **`0xffbf????`** — high half only: the fetch enters at instruction 2. b546/b551 claimed this and b396
  argued against it (a four-mov program at the FS page's offset 0 produced `0xffffffff`, which entry at 2
  could not). b619 is the direct test, and if entry really is 2 then every program since b551 has been
  running its last three instructions — including b618's `ldlv`, which sat at instruction 0.
- **`0xff78ffff`** — unchanged: the probe is still winning, or the page the FS reads is not the page
  `drawPrepare()` writes. The next rung is then the page identity (`fsObjStart = shaderPhys`, b543's
  hard-code), not another program.

One variable: the ten dwords. `OP2_FB_LAYER_B_VAR` 0, `gOP2BandTex` 1, no wiring, no declaration, same
call count, same frame — §7.149's shape rule untouched. Image `7c70cab8…`, preflight proved both ways
(b619 passes, b618 refused as *"its page read 0xff78ffff, which is the PROBE's output"*), verdict harness
proved in three directions: 10 fixtures 10/10 exclusive and 10 distinct, real b618/b617 logs both refused,
and a deliberately ambiguous harness still FAILS.

---

## §7.159 b619: the fragment program has been uncontrollable since b582, and the log said so in every boot

b619 returned `probe_still_wins` — the third pre-registered world. Its gate passed
(`b554 DECLARE "ca_uber_fragment_lp0_cp0_fo1" -> prog 1`) and the telltale was provably in the page at
declare time (`b552 FS PROG ... instr0 3e800000 20444000` = `mov r0.x, 0.25`). Then the band's page read
`0xff78ffff` on **all 14 draws**.

### The mechanism, measured rather than argued

Two lines, adjacent in time, same address:

```
b552 DEFERRED BIND ... prog 1 [ca_uber_fragment_lp0_cp0_fo1],
     page virt 0xfffffff003446000 phys 0x91b45000
b579 PROG at arm draw 2: FS page 0x91b45000 <- kIr3FsProbe, 1 write(s) so far.
```

The F5 arm block wrote `kIr3FsProbe` over the program the plugin had declared, on the first arm draw.
`gOP2C3Prog` is assigned in **exactly one place** — that block (`:22140`) — and never by the declare, so it
is 0 when the block runs, `wantProg` is 1, and `wantProg != gOP2C3Prog` is true on every boot. The write is
not a leftover that fires sometimes; it is unconditional by construction.

### What that means, and it is not about l[0]

**Since b582 the fragment program has been uncontrollable.** Whatever the plugin declares, the arm block
replaces it before the first draw. The evidence is in the captures, one line per boot, unread:

| captures | `b579 PROG ... <- ` |
|---|---|
| b600 – b619, **21 of 21** | `kIr3FsProbe` |
| `b579 REGIONS ... prog ` in b618, b619 | `PROBE`, 60/60 |

b618 and b619 both measured the probe and reported it under another name. b618's `ldlv l[0]`, b619's four
immediates — neither program ever ran.

### This closes §7.157 and §7.158 as well, and they were both wrong in the same direction

- §7.157 said the control page was **blind** because it read `0xff04ffff` in 12 of 13 captures. It was not
  blind. `0xff04ffff` is `r0 = (1, 1, c0.z, c1.x)` with `c0.z = 4/255` — **the probe's own byte structure**,
  which is why it was constant: the probe is a constant program and the control draw's `c0.z` is fixed.
- §7.158 said the band page was the probe's output. That part was right, and it stopped one step short: it
  attributed the probe to a *stale constant* rather than to an **unconditional writer**, so the fix it
  proposed was to change the program, which the writer then overwrote again.
- Both rounds failed for the reason RULES already names: **the log contained the refutation and it was
  printed next to the measurement.** `b579 PROG ... <- kIr3FsProbe` has appeared in every capture since
  b600. Nobody read it for 20 builds.

### A new kind of evidence: reachability is checkable in the artifact, before a boot

b620 changes `const bool wantProbe = true;` to `false`. That makes `wantProg` the compile-time constant 0,
which equals `gOP2C3Prog` 0, so the guard is false — and because `gOP2C3Prog` is only ever assigned inside
that guard, the compiler proves the whole branch unreachable and **deletes the `b579 PROG` string with it**.

That was discovered by the preflight refusing the image: `b579 PROG at arm draw %u` is *absent from the
string table of a build that still contains the source line*. It is the strongest form of the b616 lesson
(a packet length proves a change ran) one step earlier in the chain: **a string's presence in the binary
proves a branch is reachable, and its absence proves the compiler could not reach it — no boot required.**
The preflight now refuses if that string is present, because its presence would mean the boolean did not
reach the build.

The live gate is therefore the neighbouring line, which prints straight from `gOP2C3Prog`:

```
b579 REGIONS arm 120 pair 1 prog PROBE ...     (b619, 60/60)
b579 REGIONS arm 120 pair 1 prog DECLARED ...  (b620, required)
```

Its expected value in the previous build is known, which is what makes a `PROBE` reading on b620 an
anomaly rather than noise.

### b620: the pre-registration

| band page first dword | world |
|---|---|
| `0xffbf8040` | the declared program ran and its `r0` reached the page — the fragment stage is controllable, and b618's flat page was the probe |
| `0xff78ffff` | the guard did not take; something else places the probe |
| `0xffbf????` | the fetch enters at instruction 2 — settles b546/b551 against b396, and every program since b551 ran its last three instructions |
| anything else | `unclassified`; do not explain it from this build |

One immediate. No call added or removed, no condition restructured — the b608-b612 class that boots. Image
`52cf4b03…`, preflight proved both ways standalone (b620 passes, b619 refused as *"its page read
0xff78ffff because the arm block still wrote"*), verdict harness proved in three directions: 11 fixtures
11/11 exclusive and 11 distinct, real b619/b618 logs both refused as `wrong_image`, and a deliberately
ambiguous harness still exits 1.

---

## §7.160 b620: removing one writer revealed the next — there were always two, and the panel and the page agreed

b620 booted, and its gate passed on both sides: `b579 REGIONS ... prog DECLARED` **60/60** (b619 read
`PROBE` 60/60), `b579 PROG` count **0**, and the `b579 PROG` string is not in the image at all because the
compiler proved the branch unreachable. The probe write is gone.

The band's page then read **`0x8000ff00`** on all six draws — and that is a dword this project already
names:

```c
#define A306_TEX_A_HALF_DW      0x8000ff00U  /* green, alpha 0x80 */
```

`0x8000ff00` is **texture page A's texel**. A texel colour can only come from a `sam`, and the only sampler
program in the tree is `kIr3SamTex`. The log says who put it there, and it is not the writer b620 removed:

```
b552 DEFERRED BIND ... prog 1 [...] page virt 0xfffffff0034e5000 phys 0x91b36000
b578 FS SAMPLER at arm draw 1: page 0x91b36000 <- kIr3SamTex, slot 14 mip[0] <- page B
```

**Same page, and arm draw 1 — before the probe's arm draw 2.** So the page has had two unconditional
writers since b574/b582, and they stack:

| arm draw | writer | gate | payload |
|---|---|---|---|
| 1 | `:4365` | `!gOP2FsTex` (false-initialised, set true only there) | `kIr3SamTex` |
| 2 | `:22136` | `wantProg != gOP2C3Prog` (always true, §7.159) | `kIr3FsProbe` |

In b619 the probe was the *second* of the two, which is why only the probe appeared. b620 removed the second
and the first took over. `b574 REFUSED` is 0 in the capture, so the block ran past its guard and executed
the write.

### The rule this adds

**Removing one writer does not prove the writer was unique.** `grep -n gOP2ShaderFsVirt` returns three
writes — `:4365` (the F5 sampler arm), `:20874` (the declare), `:22136` (the probe) — and the declare is one
of three, not the owner of the page. Every "the declared program now runs" conclusion needs all three
accounted for. b620 accounted for one and asserted the conclusion; the page refuted it in the same capture.

### The positive result, and it is a first

**The panel and the page agreed, exactly.** The operator reported a **green** band; the page read
`0x8000ff00`, which the source names *"green, alpha 0x80"*. Every previous round had a page value that no
observer could confirm — `0xff78ffff` (cyan-ish), `0xff04ffff` — and readings were argued from the log
alone. Here the two independent witnesses matched to the byte, which validates the whole chain: program →
page → panel. It also shows the sampler path works end to end, which M6.2 needs.

### b621: make the second writer serve the declaration instead of fighting it

The block at `:4365` must **not** be deleted. It is what sets `gOP2FsCacheInv`, `gOP2FsRewrite` and
`gOP2FsFlipPending` — the re-arm protocol of §7.106 without which a rewritten page is never re-fetched. Its
**protocol** is needed; only its **payload** is wrong. So b621 changes one expression:

```c
memcpy(gOP2ShaderFsVirt, kOp2FsProgs[gOP2FsProg].prog, A306_INSTRLEN * 8U);
```

The writer then writes what was declared, and the re-arm runs over it. Prediction: the band page reads
**`0xffbf8040`** (the telltale), and the panel turns **orange** (R 0xbf, G 0x80, B 0x40 as BGRA) — a
prediction the operator can check by eye independently of the log, which is the thing b620 bought.

---

## §7.161 b621: the fragment stage is controllable — and the panel settled the channel order

b621 changed one expression: the F5 block at `:4384` now writes `kOp2FsProgs[gOP2FsProg].prog` instead of
`kIr3SamTex`. Everything else was b620's.

The boot, all measured:

| fact | value |
|---|---|
| `PANIC` | 0 |
| `b603 VAR` | 0 (nothing declared) |
| `fences 3/4` | **0** (no wedge) |
| band `landed 4 / 0` | **6 / 0** |
| control retires | 316 |
| `b579 REGIONS ... prog` | **DECLARED**, 60/60 |
| `b579 PROG` writes | **0** (string not in the image at all) |
| `b578 FS SAMPLER ... <- ` | **the DECLARED program** (b620 said `kIr3SamTex`) |
| band page first dword | **`0xffbf8040`** on all 6 draws |
| `FS program selected` | prog 1 |

**`0xffbf8040` is the telltale, byte for byte:** `mov r0.x, 0.25` → 0x40, `r0.y, 0.5` → 0x80, `r0.z, 0.75` →
0xbf, `r0.w, 1.0` → 0xff. All four instructions executed from instruction 0, and `r0` reached the page.

### The panel, and what it settled

The operator reported an **orange** band. Under BGRA that is R 0xbf, G 0x80, B 0x40 — the dword's three
colour bytes in exactly the order the page holds them.

That closes an ambiguity the source itself had flagged at `:5105`: *"0x8000ff00 is R=00 G=ff B=00 under
byte 0 = R AND under byte 0 = B"* — the b620 texel could not distinguish the two orders because R and B
were both zero. **The telltale has four different bytes, so it can, and it did: the order is BGRA.** Every
colour experiment from M4 onward should be read that way.

It is also the second consecutive round in which panel and page agreed to the byte, and the first in which
the panel confirmed a *predicted* value rather than merely matching one after the fact.

### What this closes

**The fragment stage is controllable.** For the first time since b582, the program the plugin declares is
the program that executes. The four-round chain, each step measured rather than argued:

| round | question | answer |
|---|---|---|
| b618 | which program ran? | not the declared one — the page held `kIr3FsProbe` |
| b619 | is the probe a stale constant? | no — an **unconditional writer** at arm draw 2 |
| b620 | is that the only writer? | no — **a second** at arm draw 1, gated `!gOP2FsTex` |
| b621 | can the writer serve the declaration? | **yes** — it writes what was declared and re-arms over it |

### The rule this adds

**A writer that must exist should be made to write what the caller asked for, not deleted.** The F5 block
is the re-arm of §7.106 — `CacheInv`, `Rewrite`, `FlipPending` — and deleting it would have removed the
mechanism by which a rewritten page is ever re-fetched, trading a visible fault for an invisible one. b620
deleted the probe write because that block's whole purpose was the probe; b621 *retargeted* this one because
its purpose is the protocol.

### b618's criterion is valid only now

b618 asked whether the control page held more than one distinct dword and read `1`, which was reported as
"l[0] is empty". That reading was worthless — the probe was running, and a constant program reads flat by
construction (§7.157, §7.159). **A flat reading is evidence only once the program under test is the program
that runs**, which is what b621 established. So the l[0] question is not answered negatively; it is
**unasked until now**.

### b622: the l[0] question, asked properly

`kIr3FsPosTex` goes back at index 1 — `ldlv r1.xy, l[0], 2 / mul r1.x, c0.x / mul r1.y, c0.y / sam / end`,
with `c0.x`/`c0.y` = 1/w, 1/h. If `l[0]` carries the interpolated position, the UV varies across the band
and the sampler walks the texture; if it is empty, every fragment reads UV (0,0) and the band is one colour.

The texture is **split** (b565 measured a boundary at `floor(u*16+0.5)`), so the prediction is two-tone with
the boundary at the middle of the band — checkable by eye, and the distinct-dword count on the band page
carries the same fact in the log. This is the last rung before M6.3.

---

## §7.162 b622: the criterion fired and the values did not match — do not call this l[0]

b622 put `kIr3FsPosTex` back at index 1 (`ldlv r1.xy, l[0], 2` → `mul c0.x` → `mul c0.y` → `sam` → `end`)
with the stage now controllable (§7.161). Everything else was b621's.

Measured:

| fact | value |
|---|---|
| PANIC / `b603 VAR` / fences 3/4 | 0 / 0 / 0 |
| band draws, landed | 14, **14 / 0** |
| gate `b579 REGIONS ... prog` | **DECLARED** |
| F5 payload | **the DECLARED program** |
| histogram line / sampler line | 1938 / 1846 — the ordering precondition holds |
| **control histogram** | **4 distinct** — `0xffffffff` x3930, `0xffffff00` x150, `0xffffffce` x8, `0xffffff0c` x8 |
| b621's positive control | **1 distinct** — `0xffbf8040` x4096 |

The pre-registered criterion was `DIST > 1`, and it fired: **4, against a control of 1**. So the page is no
longer uniform, and something varies per fragment.

### But the values are not the texture, and that is the whole question

The texture is 16x16, **white `0xffffffff` left of x=8, black `0x00000000` at and right of it**, uniform in
y, with one green `0x8000ff00` at (4,8). A walk driven by `UV = l[0] * 0.25` would have to show those
dwords. b622 shows:

- **no `0x00000000`** — the UV never reached the black half, so the walk is narrow (u stayed below 0.5);
- **no `0x8000ff00`** — the one texel this project has *measured* this sampler returning (b620, UV =
  c0.xy = (0.25, 0.5), page read `0x8000ff00` uniformly) never appears;
- `0xffffff00`, `0xffffffce`, `0xffffff0c` — three dwords that are **not in the texture at all**.

`0xffffff00` is white with B=0. It is not a texel, not a blend of the texels present, and not the value
b620 measured for the green texel. So the variation is **not a texture walk**, and the four dwords have no
attribution to `l[0]` that survives the values.

### What this round therefore establishes, and what it does not

- **Establishes:** the control page varies per fragment in a boot where the declared program runs, the
  gate is `DECLARED`, nothing is declared, and the previous boot's identical instrument read exactly 1.
  The instrument is live and the stage is controllable.
- **Does not establish:** that `l[0]` carries the position. The pre-registered criterion was necessary and
  is not sufficient — a page that varies for *any* reason satisfies `DIST > 1`, and §7.157's lesson is
  exactly that a criterion whose failure mode is indistinguishable from its success is not a criterion.

**The rule, restated because it has now bitten twice:** a count criterion needs a *content* check. The
distinct-dword count says "not uniform"; only the dwords themselves can say "these are texels". b622's
harness now prints that check rather than asserting the conclusion.

### The decisive datum is spatial, and it costs no boot

The histogram cannot say whether the 150 `0xffffff00` pixels form a **stripe** (a walk crossing one texel
boundary, which is what a coordinate would produce) or are **scattered** (noise, a sampler fault, or a
partial write). The panel can: a thin vertical band of a different colour inside a white field is a walk;
speckle is not. That observation is the next measurement, and it decides whether b623 asks about `l[0]`'s
*range* or about the sampler.

### §7.162a The panel says white, and that is the answer: `l[0]` is empty

The operator reported a **uniform white band** — no stripe. That closes §7.162's open question: the four
dwords are not a texture walk, and the count criterion's extra three values are not structure.

Two boots now agree, and they are complementary:

| boot | UV source | page | what it proves |
|---|---|---|---|
| b620 | `c0.xy` = (0.25, 0.5) | `0x8000ff00` = texel (4,8) | **the sampler is correct** |
| b622 | `l[0] * 0.25` | white = texel (0,0) | **`l[0]` is ~0** |

A sampler that returns the right texel for a known UV, and returns texel (0,0) for a UV taken from `l[0]`,
leaves one consistent reading: **`l[0]` is empty.** The band is white because white is texel (0,0).

### And the vertex program says why

```c
static const uint32_t kIr3FetchVertex[10] = {
    0x00000004U, 0x20044000U,   /* mov r0.x, r1.x */
    0x00000005U, 0x20044001U,   /* mov r0.y, r1.y */
    0x00000002U, 0x20244002U,   /* mov r0.z, c0.z */
    0x00000003U, 0x20244003U,   /* mov r0.w, c0.w */
    0x00000000U, 0x03000000U,   /* end            */
};
```

It writes **r0 only** — the clip position — and emits **no varying output at all**. So the two observations
that have bracketed this problem for twenty builds are the same fact seen from both ends:

- `TOTALVSOUTVAR` **0** → the VPC allocates no varying space → `l[0]` is empty → the FS reads 0 (b622);
- `TOTALVSOUTVAR` **1** → the VPC waits for a varying the VS never writes → the pipe stalls at the draw that
  carries the declaration (b615–b617).

**The declaration and the writer must match, and neither half exists yet.** That is why the wedge survived
every attempt to fix it from the fragment side: b616 told the VPC the count, b617 gave it the mode tables,
and neither could matter because nothing on the vertex side ever produces a value.

### What this changes about M6.1

M6.1 was framed as "the FS needs a varying". It is now **"the VS must write one, and only then may the FS
declare one"** — and the fragment-side work of b616/b617 is not wasted, it is the half that runs once the
vertex half exists. The next rung is a vertex program that writes a varying, which is a different axis from
every round since b603, and it must be designed against the VS output-register convention rather than
guessed.

## §7.163 b623: the complete set still wedges — and the same capture refutes "l[0] is empty"

b623 assembled the varying configuration in full for the first time. Six boots had each supplied one half of
one configuration; b623 supplied the set:

| boot | stride | TOTALATTR | VPC_PACK | outcome |
|---|---|---|---|---|
| b610 / b611 | 2 | 0 | 0 | wedge |
| b615 | 0 | 0 | 0 | wedge |
| b616 / b617 | 0 | 1 | 0x10100 | wedge |
| **b623** | **2** | **2** | **0x20200** | **wedge** |

### The configuration is right and the pipe still stalls

811,263 bytes, 1 session, `PANIC 0`, 12 band draws, 6 wiring blocks, 6 `b623 VAR` lines, 306 control
draws retired. The wiring block wrote exactly what the reference's arithmetic gives, and the line proves it:

```
b623 SET COMPLETE VS_OUT0 0x00000600 PARAM 0x0010fc00 PRIMVTX 0x242 VPC_ATTR 0x10001002 VPC_PACK 0x00020200
```

`STRIDE_IN_VPC` 2, `TOTALATTR` 2, `PACK` 2/2 — `align(total_in,4)/4` floored at 2, with `total_in` = 2
components. And the draw that inherits it does not retire:

```
5218  control: fences 3/4, want 1342178536..1342178539, have 0x500004e8 0x500004e9 0x500004ea 0x500004e7
      (prefill 0xdeadbeef) RPTR=8173 WPTR=8173 fault=0x00000000 int0=0x00000000
5219  control: fences 3/4 rbbm 0xe1474003 busy HI,CP_ME,CP_NRT,TSE,RAS,RB,VPC,SP,HLSQ,GPU_NOHC,GPU
```

One event, and its position is the whole finding: the wiring is at line 5196, the stalled draw at 5218.
**The stall is the first draw that inherits the declaration** — the band draws before it retire, the ring
drains afterwards, and the signature is b615's byte for byte (`fences 3/4`, `VPC,SP,HLSQ` busy, `fault 0`).

**So no member of this set is the wedge.** Six boots spent one field each on a set that has no valid subset,
and the set, once assembled, is not the answer either. The render-pass VPC state axis is CLOSED from both
ends: a subset wedges and the whole set wedges.

### The same capture also refutes §7.162a

The control histograms all precede the first wiring line, so they describe draws with **no declaration at
all**:

```
1891..1971  control histogram: 4 distinct in 4096 changed dwords --
            0xff400000 x3018  0xff40ff00 x995  0xff401d00 x8  0xff407700 x8   other 67
```

All four listed dwords carry R = 0x40, the marker `kIr3FsVarCol` writes into `r0.z`. An empty `l[0]` can
produce exactly one dword, `0xff400000`. So **`l[0]` is not zero even with `TOTALVSOUTVAR` 0.**

§7.162a's "l[0] IS EMPTY" was an instrument limitation, not a measurement. Its UV was `l[0] * 0.25` and the
texture is white for `u < 0.5`, so `l[0] = 0` **and** `l[0] = 0.25` both return texel (0,0) — two worlds, one
colour, the b602 trap a register over. `kIr3FsVarCol` separates them because the value IS the output.

### The panel is the second witness, and it agrees

The operator's photograph shows two bands with a sharp boundary: layer A (1242×512, `var 0`) **violet and
uniform**, layer B (1242×256, `var 1`) **green with pixel-scale dark speckle**.

Under BGRA `kIr3FsVarCol` writes `B = l[0].x`, `G = l[0].y`, `R = 0x40`, `A = 0xff`:

- violet needs **B ≠ 0** — and the 64-wide control box reads `B = 0` on every dword. The only difference
  between the two is the quad's horizontal extent, which is exactly what a position-derived varying does;
- the green band's speckle is the page's **bimodal G** (`0` on 73.7 %, `0xff` on 24.3 %) seen at pixel
  scale. Page and panel agree on the presence of a varying and on its bimodality.

**What is NOT established:** 4 distinct dwords is not a ramp. A per-pixel interpolated coordinate over a
4096-pixel box would give tens of values, not four. The value is varying, geometry-dependent and not a
smooth coordinate — and the cause of the bimodality is not established by this capture.

### What this changes about the next rung

§7.162a's conclusion was "the VS must write a varying, and only then may the FS declare one". b623 says the
data is already in `l[0]` **without** a declaration, and that the declaration is the thing that wedges. So
the next rung is the cheap route b618 proposed, now with two independent witnesses behind it:

> **read the position out of `l[0]` with the declaration removed.** The declaration is what stalls the VPC;
> the slots below it (`r0` 0..3, clip 4..7) are interpolated anyway — that is what `VPC_DST = loc + 8` means.

### The harness refused a correct boot, twice, for arithmetic reasons

The first run printed `VERDICT: wiring_values_wrong` while printing the three values it wanted:
`VPC_PACK` is rendered `0x00020200` and compared against the string `20200`. The first fix converted the
*got* values from hex and left the *wanted* ones as bare decimals, so `0x20200` was compared with
ten-thousand-two-hundred and refused again. Both are the same defect one layer down.

Four more defects were fixed in the same pass, all of them "a measurement of the wrong subject":

- the content check printed `1 over 4`, which reads as "one of four passed" but meant `CONTENT_OK=1` over
  four dwords — the label was the defect, not the check;
- `landed 0` lines that also say `phys 0x0` are **probes with no bound surface**, not dropped draws; 11 of
  11 were of that kind, and counting them together turns "nothing to read yet" into "the draw failed";
- a wedge prints two lines and only the first carries `, want`, so `fences 3/4` counted one event twice;
- there was no way to re-read a capture, so a verdict defect cost a boot. `RESLICE=1` now reads the existing
  log first, before the image check and before waiting for fastboot.

The harness was proved in both directions: one `VERDICT:` token per run, and a real b622 capture is refused
as `wrong_image`.

## §7.164 b624: the varying is constant within a draw — it is per-draw state, not a coordinate

b623 left one question and a photograph could not answer it: the band showed no horizontal gradient, but
the panel witnesses presence, order and extent, never a level. b624 added a reader and nothing else — the
band probe now prints the dword at `x = 0`, `x = w/2` and `x = w-1` of every row it samples. The draw, the
program, the geometry, the state and the call count are b623's.

812,991 bytes, 1 session, `PANIC 0`, 12 band draws, 6 wiring blocks, 306 control draws retired, and b623's
single wedge event where it belongs (the control draw after the declaration).

### The measurement

48 row lines, 44 of them all-sentinel. The four that carry values, on the one frame that landed:

```
b590 row 256 x 0..1241 ours 0 zero 0 other 1242 sent 0 left 0xff400000 mid 0xff400000 right 0xff40ff00
b590 row 320 ...                              left 0xff400000 mid 0xff400000 right 0xff400000
b590 row 384 ...                              left 0xff400000 mid 0xff400000 right 0xff400000
b590 row 448 ...                              left 0xff400000 mid 0xff400000 right 0xff400000
```

`left != mid` in **0 of 4** rows. A linear ramp across a 1242-pixel band **must** change between the left
edge and the middle; nothing does. The one differing sample is `x = 1241`, the quad's last column, on one
row — an edge pixel, not a gradient.

Every dword carries R = 0x40, so these are `kIr3FsVarCol`'s output and not something else wearing its
bytes. The value is `0xff400000`: B = 0, G = 0, R = 0x40, A = 0xff — the value the program produces from an
**empty** `l[0]`.

### What this means, and it is not a contradiction

b623 measured that the value is **not constant across draws**: the violet band has B ≠ 0 while the 64-pixel
control box has B = 0 on every dword. b624 measures that it is **constant within a draw**. Together those
two are one statement:

> **`l[0]` is per-draw state. Its value depends on which draw reads it, and not on which pixel.**

That also explains the panel without any further assumption: two uniform bands of different colour are two
draws with two different constants, not one gradient seen coarsely. The probe's four rows are a third draw,
with a third constant — the empty one.

### So the interpolator is the gap, not the descriptor

A wallpaper is an image mapped across a quad: every pixel needs its own coordinate. A value that is constant
within a draw gives one texel stretched across 1242 pixels — a flat colour, which is exactly what the band
is. **M6.1 is therefore blocked at the VPC's interpolation, and no further state register can unblock it.**
The declaration already wedges (b623), and without it the value arrives but does not vary per pixel.

### The next instrument, and why it is a count with values beside it

The three-column test is a sample of a row; a row is 1242 pixels. The next reader should print **distinct
dwords per row** — one for a flat row, and a ramp cannot produce one. That is a count criterion, and §7.162
already showed a count can be met by values that are not the thing under test, so the values this build
prints stay on the same line: the count and its content are read together or not at all.

### The harness returned `mixed`, and that is the honest token

The pre-registered test was "three equal"; the data is "two equal and one differs at the last column", which
is not that branch. The half-width comparison (`left != mid`) is reported beside it and **labelled
post-hoc** — it is the test a ramp cannot pass, but it was not registered before the flash, so the verdict
token stays `mixed` and the reading is stated in prose with its reason. A criterion may be added after a
boot only if it is named as added.

### One alternative this does NOT exclude, and it is one immediate away

The conclusion above is "the VPC is not interpolating". That is the reading if `l[0]` **is** the varying
space. It is not the only one, and the driver's own convention argues against it:

> `SP_VS_VPC_DST[0]` is written as **8** — "r0 is 0..3, the clip position is 4..7, so the first varying slot
> is 8. The fragment stage's `ldlv ... l[8]` reads exactly this location."

So the declared varying lands at **`l[8]`**, and every boot from b618 to b624 read **`l[0]`**. b618's own
note says `l[0..3]` "should already hold the interpolated position" — that was the hypothesis under test, not
a measurement, and what b624 measured is consistent with `l[0]` being something else entirely: the vertex
stage's register file, which is a **snapshot taken once per draw**. A snapshot is exactly what a value that
is constant within a draw and different between draws looks like.

So before any work on the interpolator, one immediate settles it: **read `l[8]` instead of `l[0]`**, same
program shape, same five instructions, same state. If `l[8]` ramps, the varying was always being interpolated
and the last seven boots were reading the wrong address — which is the b602 trap in its general form: an
instrument that reports faithfully on a subject that is not the one under test.

## §7.165 b625: `l[8]` changes nothing — and the same program gives four values in one draw and one in another

b625 changed one immediate: `kIr3FsVarCol`'s `ldlv` offset from `l[0]` to `l[8]`, the slot
`SP_VS_VPC_DST` actually names. Same five instructions, same length, same registers, same state. Verified in
the packaged image: exactly one `0x02C00010, 0xC7C20000` pair, zero `0x02C00000, 0xC7C20000` pairs.

The first boot dropped off the bus at ~11.5 s with no panic (94,504 B, ends at `timer tick: 6500`). The
second boot, same image, ran the full 240 s (785,407 B, 12 band draws, 306 control draws retired). **So the
reset is not reproducible and it is not evidence about the slot** — it is a null about one boot.

### The measurement is identical, to the byte

```
b624 (l[0])  row 256  left 0xff400000 mid 0xff400000 right 0xff40ff00
b625 (l[8])  row 256  left 0xff400000 mid 0xff400000 right 0xff40ff00
             rows 320/384/448: 0xff400000 at all three columns, both boots
```

And the control histogram is the same distribution in both:

| boot | distinct | buckets |
|---|---|---|
| b624 | 4 | `0xff400000 x3090 0xff40ff00 x923 0xff401d00 x8 0xff400100 x8 other 67` |
| b625 | 4 | `0xff400000 x3031 0xff40ff00 x964 0xff401d00 x8 0xff400100 x8 other 85` |

So **the slot is not the explanation.** Two causes survive and this boot does not separate them:

1. the `ldlv` OFF field is inert — the encoding derived in b618 is wrong, and every slot reads the same
   place;
2. slots 0 and 8 genuinely hold the same data in this configuration.

### What the null did expose, and it is worth more than the slot question

**In the same boot, with the same program, the ladder's 64x64 control draw produces four distinct values and
the band produces one.** Every dword in both carries R = 0x40, so it is `kIr3FsVarCol` running in both —
the program is not the difference. The difference is the draw.

That is the first within-capture differential this project has had on the varying: the machinery is not
uniformly dead, it produces values in one draw and the empty value in another. So "the VPC does not
interpolate" (§7.164) is too broad — it does something in the control draw.

### Next instrument: the same three columns on the population that varies

The control draw's target is 64x64 at a 64-dword pitch, so "left, middle, right" is `x = 0, 32, 63` of its
own row. Printing those three dwords beside the histogram asks the question §7.164 could not:

- **G ramps across the box** -> interpolation works, and the band's flatness is a property of the **band
  draw's state**, not of the interpolator. That moves the work to M6.2, which is where it belongs;
- **G is bimodal across the box** -> the four values are not an interpolation, and the interpolator question
  is real at the only population that produces values at all.

## §7.166 b626: no horizontal variation in either population — and the criterion was wrong first

b626 put the three columns on the control box, the population that produces values, and the first verdict was
`control_ramps`. **That verdict was wrong, and the fault was the criterion, not the GPU.**

```
r0 0xff400000 0xff400000 0xff40ff00      rm 0xff400000 0xff400000 0xff40ff00
buckets: 0xff400000 x3058 (74.7%)  0xff40ff00 x954 (23.3%)  0xff401d00 x8  0xff401700 x8
```

Left equals middle in **both** sampled rows. Only the last column differs. The test was "any of the three
differs", which a boundary pixel always satisfies — so it fired on the edge column, exactly the column that
made b624 ambiguous. **A ramp test must ask whether the value changes over half the width**, because that is
the one difference a ramp cannot avoid; the right-hand column is reported, never tested.

Corrected verdict: **`control_flat`.** There is no horizontal variation in the control box either.

### What that closes

§7.165's differential was "four values in the control draw, one in the band". b626 shows the four are not a
gradient: they are `0xff400000` on 74.7 % of the box, `0xff40ff00` on 23.3 %, and two edge buckets of eight
pixels each. **Neither population interpolates.** The interpolator does not produce a per-pixel coordinate in
either draw, so the band's flatness is not a band-state problem — the earlier "move to M6.2" reading was an
artefact of the same weak criterion.

### The two worlds that remain, and one count separates them

23.3 % is very close to a quarter, and the panel's own read of the band was **speckle**, not a band of one
colour. A per-row count of `0xff40ff00` decides it:

- **about fifteen in every row** -> the odd value is scattered: a **dither**, and the panel agrees;
- **64 in some rows and 0 in others** -> a **step**, i.e. a property of the geometry.

A count criterion needs its content check (§7.162), so the count must be printed beside the row's three
columns, not instead of them.

## §7.167 b627: the declaration has a receiving half, and this driver has never written it

Written before the flash. The change is one field on `SP_FS_CTRL_REG1`; the finding that produced it came out
of the vendored references, not out of a boot, which is the point of §7.156's method.

### The offset map, which the file had only in fragments

`ref/mesa-22.3.6/a3xx.xml` puts the whole varying contract in one 10-dword window and one far-distant register:

| offset | register | what it declares |
|---|---|---|
| `0x2280` | `VPC_ATTR` | `TOTALATTR` 0:8, `PSIZE` 9, `THRDASSIGN` 12:27, `LMSIZE` 28:31 |
| `0x2281` | `VPC_PACK` | `NUMFPNONPOSVAR` 8:15, `NUMNONPOSVSVAR` 16:23 |
| `0x2282..85` | `VPC_VARYING_INTERP[0..3]` | 2 bits per component: `SMOOTH` 0, `FLAT` 1, `ZERO` 2, `ONE` 3 |
| `0x2286..89` | `VPC_VARYING_PS_REPL[0..3]` | point-sprite replacement |
| `0x228a/b` | `VPC_VARY_CYLWRAP_ENABLE_0/1` | cylinder wrap |
| `0x22c6` | `SP_VS_PARAM` | `POSREGID` 0:7, `PSIZEREGID` 8:15, `POS2DMODE` 16, `TOTALVSOUTVAR` **20:24** |
| `0x22c7..ce` | `SP_VS_OUT[0..7]` | A and B in one dword: `A_REGID` 0:7, `A_HALF` 8, `A_COMPMASK` 9:12, `B_*` at 16/24/25 |
| `0x22d0..d3` | `SP_VS_VPC_DST[0..3]` | four `OUTLOC`s per dword, 0:6 / 8:14 / 16:22 / 24:30 |
| `0x22e1` | `SP_FS_CTRL_REG1` | `CONSTLENGTH` 0:9, `CONSTFOOTPRINT` 10:19, **`INITIALOUTSTANDING` 20:23**, `HALFPRECVAROFFSET` 24:30 |
| `0x22e8/e9` | `SP_FS_FLAT_SHAD_MODE[0..1]` | one bit per scalar, `1` = flat |

The four writes b603-b626 has been tuning are `0x22c7`, `0x22c6`, `0x22d0`, `0x22e8` — **the producer's half**.

### The relation the reference states and this port never wrote down

fd3 writes the component count into **four** registers from **one** variable, `fp->total_in`:

- `VPC_ATTR_TOTALATTR(fp->total_in)` — `fd3_program.c:462`
- `VPC_PACK_NUMFPNONPOSVAR/NUMNONPOSVSVAR(fp->total_in)` — `:466-467`
- `stride_in_vpc = align(fp->total_in, 4) / 4`, floored at 2 — `fd3_emit.c:616-619`
- **`SP_FS_CTRL_REG1_INITIALOUTSTANDING(fp->total_in)` — `:353-356`**

b623 wrote the first three at 2 and the fourth at **0**, because this driver has never set bits 20:23 of
`0x22e1`. All three of its sites (`:7817`, `:10739`, `:10856`) compute
`CONSTLEN | CONSTFOOTPRINT << 10 | 63 << 24`, and a **drawing** submission emits none of them —
`A306_D4_BIND_IN_DRAW` is 0, so `op2_c3_shader_bind` is skipped at `:12187` and the band's draw inherits the
init stage's value. `INITIALOUTSTANDING` is 0 while `TOTALATTR` is 2.

**The VPC is told to produce two components and the shader processor is told it is owed none.** That is the
shape of `busy VPC,SP,HLSQ` with `fault 0` — a wait, never a rejection — and it is b350's fault on the other
stage: there `SP_VS_CTRL_REG1.INITIALOUTSTANDING` was 0 while `VFD_CONTROL_0.TOTALATTRTOVS` said 1 (`:17719`).
Same field, same handshake, the half this driver keeps forgetting.

### Why not `TOTALVSOUTVAR` 2 — refuted at zero boot cost

The tempting reading of b623 is "PARAM 0x0010FC00 is `TOTALVSOUTVAR` 1 where the set wanted 2". The reference
refutes it: fd3 passes **`fp->varying_in`** to `TOTALVSOUTVAR` (`:276`) and **`fp->total_in`** to the other
three. Two variables, two units — slots and components. b623's `1` is one slot, and the same submission's
`VS_OUT0 0x00000600` is one A slot with `A_COMPMASK 3` = two components. **1 and 2 are consistent.** Only the
component count was missing, and it is missing on the SP side.

This is the class of error the port keeps paying for: §7.163 read "each value is plausible" as "the set is
complete". The completeness test is not plausibility, it is *does every register the reference writes get
written*. Here one did not.

### The change, and its stated confound

```
SP_FS_CTRL_REG1 0x22e1 <- (CONSTLEN & 0x3ff) | (CONSTFOOTPRINT << 10)
                          | (A306_D4_VAR_NCOMP << 20) | (63 << 24)      = 0x3F201404
```

emitted inside the `gOP2BandVar` block beside b623's four writes. **The confound:** the register is written
whole, so `CONSTLEN`, `CONSTFOOTPRINT` and `HALFPRECVAROFFSET` also move from whatever the init stage left to
the values the file's three other sites use. If b627 wedges, the next boot writes only bits 20:23
(`0x00200000`) and isolates the field; the two boots together answer it.

### Predictions, written before the flash

- **`receiver_closed`** — no `control: fences 3/4`, the declaration still emitted (6 `SET COMPLETE`), the band
  still drew, control page `changed` > 0. **The handshake was the missing half**, and the question becomes what
  the varying *contains* — §7.166's corrected `mid != left` criterion, now on a population that arrives.
- **`wedged`** — same 3/4 signature. The SP-side count is not the wedge either; **both halves of the
  declaration are then exonerated** and what remains is structural: a render-pass submission cannot carry a
  varying without the binning pass. That is the next rung, not the next field.
- **`receiver_closed_but_empty`** — drained, `changed 0/4096`. A different fault.
- **`no_reach`** — no wedge but the declaration never ran. "Absent" and "never got there" are different things.

### The instrument error this build had to fix first

`tools/mkimages.sh`'s `BASE_CMDLINE` carries `op2_gpu=1` and **no `op2gt=1`**. Built plainly, b627's image
passed every string check except the ones that matter and would have booted with no band at all — the exact
trap `out/cmdline-good.txt` exists to prevent. The image was rebuilt with `CMDLINE="$(cat out/cmdline-good.txt)"`
(255/255 bytes) and the runner's preflight now refuses any image without `op2gt=1` **and** `op2_gpu=2047` **and**
`metal=2`, so a default build cannot be flashed by accident.

Image `out/b627-b1.img`, sha256 `b65a173d…ba02d5`. Runner `tools/b627-run.sh`.

## §7.168 b627: `INITIALOUTSTANDING` written, nothing moves — a null, and the count that produced a false "3"

### The result

`0x22e1` was written six times, once per declaration, with `0x3f201404` — `CONSTLEN` 4, `CONSTFOOTPRINT` 5,
`INITIALOUTSTANDING` 2, `HALFPRECVAROFFSET` 63. The line printed every time. And every measured number is
**identical to b626**:

| measurement | b626 | b627 |
|---|---|---|
| PANIC | 0 | 0 |
| band draws | 12 | 12 |
| `SET COMPLETE` | 6 | 6 |
| `b590 row` lines / with columns | 48 / 4 | 48 / 4 |
| control histogram lines | 5 | 5 |
| control at `fences 3/4, want` | 1 | 1 |
| control at `fences 0/4, want` | 10 | 10 |
| `NO SURFACE VERDICT` | 11 | 11 |
| control page `changed` | 0/4096 | 0/4096 |
| control `DISTINCT` | 4 | 4 |
| `r0 / rm` | `ff400000 … ff40ff00` | `ff400000 … ff40ff00` |

**`INITIALOUTSTANDING` is not the wedge.** With b623 the producer's four registers are exonerated and with
b627 the consumer's count is too. The field axis on the declaration is now closed: there is no remaining
register in fd3's varying emission that this driver writes with a wrong value, and no register in it that this
driver fails to write at all.

### The instrument error, because it is the transferable part

b627's runner printed the baseline as `b623-b626 = 3` and fired `wedged` on `F34 > 0`. Both were wrong in the
same way. `grep -c 'fences 3/4'` counts **lines**, and one stalled draw prints **three**: the
`control: fences 3/4, want …` line, the `control: fences 3/4 rbbm …` line, and the
`control into the driver's own page …: fences 3/4 changed …` line. All three carry the same `RPTR`/`WPTR`
(8175 in b627) and the same `ARM where 99`. **`3/4` is one draw, never three.** The `, want` form — which
§7.163's b602 correction already introduced for exactly this reason — gives the right count: 1.

So the runner's echo was a stale count written from the wrong grep, and the corrected text now states the
baseline as numbers rather than as a comparison: `3/4 = 1, 0/4 = 10, NO SURFACE = 11, DISTINCT = 4`, and a
`F04 == 10 && NOSURF == 11` guard that says out loud when the result is a null.

A second thing the baseline check found: `control: fences 0/4, want` is **also zero in b621/b622** and 10 from
b623 on. The declaration did not merely add one stalled draw — it stalled the whole control population. That
was invisible while the count was `3`.

### What this null does NOT prove

The write had **no readback**. A packet length proves the change ran; it does not prove the field was read
(§7.156). `op2_rd` needs a mapped base pointer and `op2_c3_sysmem_stream_d` has none — `stateProbe()` has
`fGPU` and could read `0x22e1` back, the stream builder cannot. So two worlds remain open and this boot
separates neither:

- the field is **inert on this part**, and the declaration's receiving half is somewhere else entirely;
- the field is **read and correct**, and the wedge is not a count mismatch at all.

### And the next rung is not the binning pass

§7.167 predicted "structural: the binning pass" if this wedged. **That prediction is withdrawn** — §7.156
already falsified it: `use_hw_binning()` is `fd_binning_enabled && nbins > 2`, and its FALSE branch emits no
VSC while fd3 renders varyings there. A pre-registered prediction that a later finding contradicts is not
evidence; it is a debt, and it is paid here rather than carried into the next build.

The untested candidate is b611's own fallback, written at `:11960-11965` and never acted on:

> *"even an instruction-written register stalls the VPC … What is left is that these four registers cannot be
> written per-draw at all — they are base state, and the write itself is what the VPC chokes on."*

That fits every observation better than any value theory: **six builds, six different value sets, one
identical stall.** The declaration is emitted mid-submission, immediately before a draw; fd3 emits it from
the program bind. The next experiment is to write the same values at the base-state position instead of
per-draw, which is a placement change and carries the known shape-panic risk (§7.149).

## §7.169 b628: `TOTALVSOUTVAR` is inert at 2 — the invariant is binary, not numeric

### The result

The first b628 boot died in the launchd bootstrap (34,088 B, `PANIC 0`, zero band draws — recorded and
discarded, §7.168's protocol). The re-run reached the band and the log says it plainly:

```
b623 SET COMPLETE VS_OUT0 0x00000600 PARAM 0x0020fc00 PRIMVTX 0x242 VPC_ATTR 0x10001002 VPC_PACK 0x00020200
```

`TOTALVSOUTVAR` **2** was in the stream, twice, and the declaring draw wedged at the **identical submission** —
`start=8002 w=173`, `RPTR=8175 WPTR=8175`, `fences 3/4` — with the control draws still hanging at `0/4`.
So `TOTALVSOUTVAR` is inert at 0, 1 **and** 2. §7.167's slots-vs-components reading was right, b615's
isolation of the field was measuring the *declaration becoming real*, not the field's value, and the field
axis is now closed for the second and last time.

### The invariant that survives is a binary

Read all seven wedges by value and no number is common to them:

| build | stride | ATTR | PACK | VSOUTVAR | INIT | result |
|---|---|---|---|---|---|---|
| b610/b611 | 2 | 0 | 0 | 1 | — | wedge |
| b614 | 0 | 0 | 0 | 0 | — | **drew** |
| b615 | 0 | 0 | 0 | 1 | — | wedge |
| b616/b617 | 0 | 1 | 0x10100 | 1 | — | wedge |
| b623 | 2 | 2 | 0x20200 | 1 | — | wedge |
| b627 | 2 | 2 | 0x20200 | 1 | 2 | wedge |
| b628 | 2 | 2 | 0x20200 | **2** | 2 | wedge |

What *is* common: **every build that declares any varying hangs; every build that declares none draws.** That
is a binary, and a binary cannot be fixed by a value. Combined with b623 (producer) and b627 (consumer), every
register fd3 writes for a varying has now been varied or written and none of them is the fault.

### What that leaves: the export

The one thing never tested with a *consistent* declaration is which register the VS exports.
`SP_VS_OUT[0].A_REGID` was varied once — b609/b610, `0 -> 4` — but with `TOTALATTR 0` and `PACK 0` around it,
i.e. a contradictory set, which §7.163 established hangs identically for its own reasons and therefore proves
nothing. b611 then went back to r0 on the argument that "r1 and r2 are never written by an instruction".

**That argument is wrong about r1.** `kIr3FetchVertex` does not write r1 — the **vertex fetcher** does, from
`VFD_DECODE(0).REGID = regid(1,0) = 4`. r1 holds the fetched attribute, per vertex, and nothing overwrites
it. It is the only register in the file carrying real per-vertex data that is **not** the clip position.

And r0 is the position, already claimed by `SP_VS_PARAM.POSREGID 0`. A VPC asked to consume the position
register a second time as an attribute is a configuration fd3 never produces, because in fd3 a varying's
source is `ir3_find_output(vp, slot)` and the position is a different slot with a different regid.

### b629, one immediate

`SP_VS_OUT[0]`: `0x00000600 -> 0x00000604` (A_REGID 0 → 4). Same `A_COMPMASK` 3, same `A_HALF` 0, same B 0.
The register set, the call count and the frame are b628's byte for byte.

- **draws** → the position register cannot double as a varying source. The declaration was never the fault;
  the export was, and it stayed invisible because r0 was the only register ever exported. The FS would read
  `r1.xy` = the fetched attribute — the first thing in this port that can ramp.
- **wedges identically** → the export register is irrelevant, the VPC cannot produce *any* declared
  attribute, and the fault is below the declaration: `VPC_ATTR.LMSIZE`/`THRDASSIGN`, or b611's untested
  per-draw placement fallback.

b629 was built and flashed; its first boot died in 167 bytes (USB init, two bus resets, port gone) and is
recorded as not-evidence. **Three of the last four boots have now died early with the port gone, and each
followed a boot that ended with a wedged GPU draw** — a warm reset may not clear the GPU's ring state, so one
wedged boot may poison the next. The next runs should follow a **cold** boot rather than a fastboot reboot.

## §7.170 b629: the export register is irrelevant — the declaration axis is exhausted

One immediate, `SP_VS_OUT[0].A_REGID 0 -> 4`, with the declaration otherwise byte-identical to b628. The log
confirms the value reached the stream (`VS_OUT0 0x00000604`, `PARAM 0x0020fc00`) and every measured number is
b626/b627's: 12 band draws, 6 `SET COMPLETE`, `fences 3/4` = 1 draw, `fences 0/4` = 10, `NO SURFACE` = 11,
`changed 0/4096`, `DISTINCT` 4, the same `r0 / rm`.

So r1 wedges exactly as r0 did, and the argument b611 used to go back to r0 — that r1 is unwritten — is now
moot either way: **whether the exported register holds the clip position or the fetched attribute makes no
difference to the stall.**

### What the four nulls together say

| boot | varied | result |
|---|---|---|
| b623 | the producer's four registers, at fd3's values | wedge |
| b627 | `SP_FS_CTRL_REG1.INITIALOUTSTANDING` (never written before) | wedge |
| b628 | `SP_VS_PARAM.TOTALVSOUTVAR` 1 → 2 | wedge |
| b629 | `SP_VS_OUT[0].A_REGID` 0 → 4 | wedge |

Every register fd3 writes for a varying has now been either varied or written, and none of them removes the
stall. **The declaration axis is exhausted by direct measurement, not by argument.** Any further poke at a
value in that set is now blind, which is why b630 changes the instrument instead.

### One logical hole this closes

The 10 control draws at `fences 0/4` are **not evidence about the declaration**. They run in the same pipe
*after* the declaring draw has already wedged it, so they cannot retire whatever their state says. Only the
first declaring submission — `start=8002 w=173`, `RPTR=8175`, `fences 3/4` — carries information. Any future
verdict that counts the `0/4` population as "draws that inherited the declaration and stalled" is counting
draws that were already dead.

### And the flakiness hypothesis held

b625 r1, b628 r1 and b629 r1 all died early with the port gone, and each followed a boot that ended with a
wedged GPU draw. b629's re-run, taken after a **cold** start, ran the full 240 s. That is one observation, not
a proof, but it is consistent: a warm reset does not clear the GPU's ring state, so a wedged boot can poison
the next one. **Cold-start between experiments.**

### b630: the instrument, because four nulls say the axis is closed

Every content claim since b624 — "`l[0]` is per-draw state", "the slot is not the explanation", "neither
population interpolates" — is a reading of `ldlv`. b625 left one branch explicitly open: *either the `ldlv`
OFF field is inert, or slots 0 and 8 hold the same data.* It was never closed, and the declaration axis is
now exhausted, so it is the next thing that can still change the picture.

`kIr3FsVarCol[0]`: `0x02C00010 -> 0x02C00040`, i.e. `ldlv.f32 r0.xy, l[8], 2` → `l[32]`. OFF is bits 1:13, so
`l[8]` is `0x10` and `l[32]` is `0x40`. One immediate, in a constant array, no code shape change.

- **the histogram changes** → OFF addresses local memory, the reader is sound, and every slot reading since
  b624 stands. The declaration is still the wedge and b630 does not touch it.
- **the histogram is byte-identical** → OFF is inert, b618's derived encoding is not addressing local memory,
  and **every slot reading since b624 measured one fixed location.** The content half of b624/b625/b626 would
  have to be retracted.

## §7.171 b630: the `ldlv` encoding is correct and `OFF` has no effect — the reader is not addressable

### The boot

`kIr3FsVarCol[0]`: `0x02C00010 -> 0x02C00040`, i.e. `ldlv.f32 r0.xy, l[8], 2` → `l[32]`. One immediate. The
capture is 782,591 B, `PANIC 0`, and **every number is b626/b627/b629's**: 12 band draws, 6 `SET COMPLETE`,
`fences 3/4` = 1 draw, `0/4` = 10, `NO SURFACE` = 11, `changed 0/4096`, `DISTINCT` 4, the same four dwords
`0xff400000 x3058`, `0xff40ff00 x954`, `0xff401d00 x8`, `0xff401700 x8`.

**`OFF` 8 and `OFF` 32 give byte-identical output.** The offset field does not steer the read.

### The encoding is not the explanation — verified field by field

The tempting conclusion is "b618's derived encoding is wrong". It is not. Decoded against
`ref/mesa-22.3.6/ir3-cat6.xml:245-263`:

| field | XML | `0x02C00010`/`0xC7C20000` | `0x02C00040`/`0xC7C20000` |
|---|---|---|---|
| bit 0 | `0` | 0 | 0 |
| `OFF` 1:13 | uint | **8** | **32** |
| `SRC` 14:21 | don't care | 0 | 0 |
| 22:23 | `11` | `11` | `11` |
| `SIZE` 24:31 | uint | 2 | 2 |
| `DST` 32:39 | `#reg-gpr` | 0 (r0) | 0 (r0) |
| `OPC` 54:58 | `11111` | `11111` | `11111` |

Every field matches, both times. **The instruction is a well-formed `ldlv` with the offset it was told to
use**, and the hardware returns the same bytes for two different offsets.

### What the XML does say that was missed

`ldlv` and `ldl`/`ldlw` are different addressing modes, and the difference is in the type of `OFF`:

- `ldl`/`ldlw` (ir3-cat6.xml:208-232): `<field low="1" high="13" name="OFF" type="offset"/>` plus
  `SRC` 14:21 as the base, displayed `l[{SRC}{OFF}]` — a base register plus a byte offset.
- `ldlv` (:245-263): `<field low="1" high="13" name="OFF" type="uint"/>`, `SRC` is `xxxxxxxx` (don't care),
  displayed `l[{OFF}]` — **the offset IS the address; there is no base.**

b618 derived the field layout from the `ldl` family and applied it to `ldlv`. The bits happen to be right, so
that error was harmless — but it means the model was wrong: for `ldlv` there is nothing to add `OFF` to, and
`SRC` being don't-care means the instruction carries no other address input. If the hardware ignores `OFF`,
there is no second way to name a slot in this instruction at all.

### The correction this forces on b624-b626

Two different things were being read in those boots, and only one of them is affected:

- **b624 and b626 read the FRAMEBUFFER** (the band probe and `gOP2DrawBox`). Those observations stand on
  their own: the band's value is constant within a draw, and the control box is 74.7 % / 23.3 % of two
  dwords. A pixel is a pixel whatever produced it.
- **The attribution of those pixels to "the varying at `l[0]`" does not stand.** If `ldlv` cannot be shown to
  address a slot, then "`l[0]` is per-draw state, not a coordinate" and "neither population interpolates"
  are statements about *some* local-memory location, not about the declared varying. b625's null — "`l[8]`
  is byte-identical to `l[0]`" — is now explained by the offset not working, not by the two slots holding
  equal data.

So the honest status of M6.1's content half: **the pixel observations are sound, the slot attribution is
unsupported.**

### The dependency that decides the next boot

The reader cannot be validated independently. Local memory is written only by the VS → VPC path, and that
path is exactly the thing that wedges, so there is no way to place a *known* value in a known slot while the
declaration is broken. **Reader validation requires a working declaration; interpreting the declaration
requires a working reader.** That is circular, and it means the reader must be left alone until the
declaration works.

The way out is that the declaration's success does not need the reader at all: **a declaring draw that
retires is visible in the fences and in `changed` on the driver's own page, with no varying read anywhere.**
So the next boot goes back to the declaration, on the one hypothesis never tested: b611's placement fallback
at `:11960` — that these registers cannot be written per-draw at all.

## §7.172 b631: the varying state moves to where the reference puts it — and the audit that says no register is missing

### The citation the placement rested on was wrong

The VPC block — `VPC_ATTR`, `VPC_PACK`, `VPC_VARYING_INTERP[0..3]`, `VPC_VARYING_PS_REPL[0..3]` — sat
about 700 dwords **before** `PC_PRIM_VTX_CNTL`, and the comment that put it there said fd3 emits it
"immediately before the draw (`fd3_program.c:413`)". Line 413 is a blank line inside the
interpolation-mode loop. The actual emit is at `:461-467`, inside `fd3_program_emit`, and
`fd3_emit.c:704` calls `fd3_program_emit` **after** the `PC_PRIM_VTX_CNTL` write at `:628`. The
reference's order is:

| | register | where |
|---|---|---|
| 1 | `PC_PRIM_VTX_CNTL` (`STRIDE_IN_VPC`) | `fd3_emit.c:628` |
| 2 | `SP_VS_CTRL_REG1`, `SP_VS_OUT` | `fd3_program.c:276-319` |
| 3 | `SP_FS_CTRL_REG1` (`INITIALOUTSTANDING`) | `fd3_program.c:353-356` |
| 4 | `VPC_ATTR`, `VPC_PACK`, `INTERP`, `PS_REPL` | `fd3_program.c:461-479` |
| 5 | the shaders, then the draw | `fd3_program.c:487-500` |

This driver's order was the reverse on the one pair that can deadlock: it told the VPC to produce two
attributes (`TOTALATTR` 2) **before** it told the VPC the stride those attributes are laid out with
(`STRIDE_IN_VPC` 2). A VPC sizing an attribute run from a stride it does not have yet has nothing to hand
the SP, and the SP waits for it — `busy VPC,SP,HLSQ`, `fault 0`, parked at `CP_WAIT_FOR_IDLE`, which is
the signature every declaring build since b623 has produced.

### Why an order fault and not a sixth value

Five nulls changed a **value** on a declaration that is complete: b623 (the producer set), b627
(`INITIALOUTSTANDING`), b628 (`TOTALVSOUTVAR` 2), b629 (`A_REGID` 4), b630 (`ldlv` OFF 32). All
byte-identical. The surviving invariant is **binary** — every build that declares *any* varying hangs,
every build that declares none draws — and a binary cannot be fixed by a value. It can be produced by an
order fault, because a zero `TOTALATTR` makes the stride irrelevant: with nothing declared, the two orders
are indistinguishable. No value theory and no order theory could be told apart until the order itself was
varied.

### The completeness audit (zero boot cost)

Every register `fd3_program_emit` writes is written by this driver. The `OUT_PKT0` list resolves to
`HLSQ_CONTROL_0`, `SP_VS_CTRL0/1`, `SP_VS_OBJ_OFFSET`, `SP_VS_LENGTH`, `SP_VS_OUT`, `SP_VS_VPC_DST`,
`SP_FS_CTRL0/1/2`, `SP_FS_OBJ_OFFSET`, `SP_FS_LENGTH`, `SP_FS_MRT[0]`, `SP_FS_OUTPUT`,
`SP_FS_FLAT_SHAD_MODE_0`, `SP_SP_CTRL`, `VPC_ATTR`, `VPC_VARYING_INTERP`, `VPC_VARYING_PS_REPL`. The only
one absent is `VFD_PERFCOUNTER0_SELECT`, where fd3 writes 0.

The values are the reference's, checked field by field against `a3xx.xml`:

- `VPC_ATTR.THRDASSIGN(1)` is bit 12 — `A306_D4_VPC_ATTR` has `1U << 12`.
- `VPC_ATTR.LMSIZE(1)` is bit 28 — it has `1U << 28`.
- `VPC_PACK` is `total_in` in both fields (`:466-7`) — the driver writes `NCOMP << 8 | NCOMP << 16`.
- `STRIDE_IN_VPC` is `align(2,4)/4 = 1`, floored by `MAX2(..., 2)` to **2** (`fd3_emit.c:616-618`) —
  `A306_D4_PRIMVTX_FD3_VARYING` `0x242` carries exactly bit 1 over `0x240`.

So b631 is **not** a missing register and **not** a wrong value. It is the order, or it is nothing.

### The change

One call, moved. The call count, the register set and every value are b630's; only the position in the
submission is different. b603/b606/b607 (code added) and b613 (calls removed) both panicked, so the shape
is preserved deliberately: the array and its single emit move together, still inside a bare scope, still
executed by every draw. Layer A of the same frame stays a control — it declares nothing, and its bytes
move with this block, so a layer A that wedges means the *move* broke the control.

### The order witness, because the claim is about position

The claim under test is a claim about **position**, so the capture has to carry a position. Both writes now
print their ring offset — `PC_PRIM_VTX_CNTL=0x... at w=%u` and `b631 VPC BLOCK at w=%u` — and the VPC
offset must be the **larger**. A boot that shows the old order did not run this change, and its fences are
not evidence about the hypothesis; the runner refuses with `order_not_run` rather than reporting.

### The prediction, written before the flash

- **`order_fixed`** — no wedge, band present, control page `changed` > 0 → the VPC sizes its attribute run
  at `VPC_ATTR` time from the stride it holds, so `TOTALATTR` must follow `STRIDE_IN_VPC`. M6.1's varying
  then exists end to end and the next question is its **content**.
- **`wedged_identically`** — 3/4 = 1, 0/4 = 10, NO SURFACE = 11, same `changed` → order is not the axis.
  The varying path is then complete, at the reference's values, in the reference's order, and still
  deadlocks; what remains is **structural** — the binning pass, or varying storage this driver has never
  allocated — and no further register will move it.
- **`drew_but_empty`** — no wedge but `changed` 0 → the pipe drained and wrote nothing, a different fault.
- **`panicked`** — the move changed the compiled shape after all; re-do it as a gate.

### A correction owed to b630

`ir3-cat6.xml:247` documents `ldlv` as **"LoaD Local Varying — read directly from varying storage"**. So
the reader was never the wrong instruction. Byte-identical results at `l[8]` and `l[32]` is equally what
**empty** varying storage looks like, and §7.171's conclusion ("`OFF` has no effect") is therefore not
established — the observation stands, the attribution does not. `bary.f` (`ir3-cat2.xml:177`) is not the
a3xx varying read and was rejected at zero boot cost.

## §7.173 b631: the order changes and nothing moves — the register axis of M6.1 is closed

### What the boot measured

863,487 B, `PANIC 0`, one session. The order witness fired on both halves and proves the relocation
reached the stream: `PC_PRIM_VTX_CNTL=0x242 at w=57`, `b631 VPC BLOCK at w=84` — the VPC state is 27
dwords **after** the stride now, which is fd3's order and was not this driver's. The band's packet is the
full 10 dwords with the reference's values (`ATTR 0x10001002 PACK 0x00020200`), and the non-band path still
emits its 2-dword packet (`ATTR 0x10001000 PACK 0x00000000`), so the control draws moved with it exactly as
designed.

Every measured number is b630's:

| | b630 | b631 |
|---|---|---|
| `control: fences 3/4, want` | 1 | **1** |
| `control: fences 0/4, want` | 10 | **10** |
| `NO SURFACE VERDICT` | 11 | **11** |
| control page `changed` | 0/4096 | **0/4096** |
| `control DISTINCT` | 4 | **4** |
| `r0 / rm` | `ff400000 ff400000 ff40ff00` | **identical** |
| `b623 SET COMPLETE` | 6 | **6** |

**The order is not the axis.** The varying path is now complete, at the reference's values, in the
reference's order, and it still deadlocks at the same submission.

### The two hypotheses that died at zero cost while writing this

- **`SP_SP_CTRL_REG.BINNING`** (bit 19) would have explained everything: `fd3_program.c:255` sets it during
  the binning pass, `:326` skips the varying setup there, `fd3_emit.c:615` skips `STRIDE_IN_VPC` and `:714`
  skips the fragment emit. An SP that believes it is binning never consumes a varying, so a declaration
  would deadlock and a zero `TOTALATTR` would not. The driver writes `0x22c0` as
  `(1U << 16) | (1U << 18) | (1U << 20)` = RESOLVE, CONSTMODE, SLEEPMODE(1). **Bit 19 is clear.**
- **`bary.f`** as the varying read: refuted in §7.172.

### What the register axis being closed actually means

Every register `fd3_program_emit` writes is written here, at the reference's values, in the reference's
order. Six boots (b623, b627, b628, b629, b630, b631) have varied every field that could plausibly matter
and the outcome has not moved by one byte. **No further register change can answer this**, and a seventh
one would be a boot spent to re-measure b623.

The remaining explanations are structural, and they are not state:

1. **The binning pass.** `fd3_gmem.c:944` emits it only when `use_hw_binning(batch)` (`:131`) is true, which
   §7.156 established is false at `nbins <= 2` — so fd3's own path for a single small target is the direct
   one this driver already emulates. Adopting binning means raising the target count, which changes what is
   being drawn, not just how.
2. **Varying storage that this driver has never allocated.** The VPC delivers varyings into local memory
   sized by `VPC_ATTR.LMSIZE`, and this driver sets it to the reference's 1 — but *allocating* that storage
   is a render-pass property, and a3xx has no `VPC_VARYING_LM_TRANSFER_CNTL` (searched: absent from
   `a3xx.xml`), so there is no register left to write for it.

Both are larger than a field. **M6.1's existence question is therefore closed as far as state can take it**,
and the ladder's next move is a decision about shape, not a register.

## §7.174 Scope for the structural rung: what the VPC needs that state cannot supply

Written to be approved before any code changes. Everything in the first three sections cost no boot.

### 1. Established

The declaration is complete at **register** level (every register `fd3_program_emit` writes is written
here) and now at **field** level:

| register | fields checked | result |
|---|---|---|
| `VPC_ATTR` | TOTALATTR, PSIZE, THRDASSIGN, LMSIZE | 4/4, reference's values |
| `VPC_PACK` | both fields = `total_in` | match |
| `PC_PRIM_VTX_CNTL` | STRIDE_IN_VPC = 2 in bits 0:4 | match |
| `SP_VS_PARAM_REG` | POSREGID 0, PSIZEREGID 0xFC, POS2DMODE 0, TOTALVSOUTVAR 2 (bits 20:24) | 4/4 |
| `SP_VS_CTRL_REG0/1` | THREADMODE, INSTRBUFFERMODE, footprints, THREADSIZE TWO_QUADS, SUPERTHREADMODE, LENGTH; CONSTLEN, CONSTFOOTPRINT, INITIALOUTSTANDING | match |
| `SP_FS_CTRL_REG0/1` | same set with THREADSIZE FOUR_QUADS, INOUTREGOVERLAP, HALFPRECVAROFFSET 63 | match |

Also established at zero cost: the draw is a **triangle list** with 6 vertices (`A306_D4_TRIS 1`,
`VFD_INDEX_MAX=0x5`); `VFD_VS_THREADING_THRESHOLD.REGID_VTXCNT` `0xFC` **is** fd3's "none"
(`regid(63,0)` = 63×4 = 252); the VS is exactly 5 instructions, so `A306_INSTRLEN 5` is right; and the
reader really ran (`FS PROG name 1 [fo1] instr0 02c00040`, b630's `ldlv` at OFF 0x40).

### 2. The evidence that fixes the shape of the question

Any **non-zero** engagement of the varying path hangs, in every combination tried:

- `TOTALATTR` 0 with stride 2 (b610/b611) — **nothing to produce**, hangs
- `TOTALATTR` 1 with stride 0 (b616/b617) — **nothing to lay out**, hangs
- the consistent set, 2 and 2 (b623/b627/b628) — hangs
- everything zero (b614 and before) — draws

So this is **not a count mismatch** and it cannot be tuned into consistency. The `TOTALATTR 0 + stride 2`
case is the decisive one: with no attribute to produce there is nothing for the SP to wait for, yet the pipe
parks. **The VPC cannot complete for any non-zero engagement**, and the reader is irrelevant — which is why
the "declaring draw with a non-reading FS" test I had planned is already answered and is not worth a boot.

### 3. The render-pass audit, and why it narrows to one thing

`fd3_gmem.c` is the render-pass state, and it writes 34 registers. Diffing them against this driver leaves
exactly these absent:

| register | offset | why its absence is consistent |
|---|---|---|
| `VSC_BIN_CONTROL` | 0x0c3c | binning pass — not run |
| `VSC_PIPE` | 0x0c06 | binning pass — not run |
| `VSC_SIZE_ADDRESS` | 0x0c02 | binning pass — not run |
| `RB_DEPTH_INFO` | 0x2102 | no depth buffer |
| `RB_STENCIL_INFO` | 0x2106 | no stencil buffer |
| `HLSQ_CONST_FSPRESV_RANGE_REG` | 0x2207 | constant-range reservation, not needed for 4 vec4 |

`VSC_BIN_SIZE` (0x0c01) **is** written. So the driver describes a bin **size** but never a bin **pipe**, a
bin-size **address**, or the bin control — i.e. it has the geometry's dimensions and none of its structure.

**That is the one candidate left.** The VPC is per-bin hardware: interpolation happens within a bin, so a
varying needs the bin geometry the VSC describes. A position-only draw never asks the VPC for anything, which
is exactly why every non-declaring build draws and every declaring build parks.

### 4. What the experiment requires

Three register groups, and they cannot all be one boot:

1. **`VSC_PIPE`** — one pipe covering the target (`1242 × 256`, i.e. the band's extent), plus the per-pipe
   bin counts.
2. **`VSC_SIZE_ADDRESS`** — a GPU-visible dword the hardware writes bin sizes into. **This is the risk**:
   the address must be real, GPU-writable memory, and a bad address is a new wedge with a *different*
   signature, not a null.
3. **`VSC_BIN_CONTROL`** — with `BINNING_ENABLE` **clear**. The goal is the render pass's bin geometry, not
   the binning pass; enabling binning would change what is drawn and confound the reading.

Ordering: after the tile/target setup, **before** `PC_PRIM_VTX_CNTL` — the same relationship
`fd3_gmem.c:944` establishes between the VSC setup and the draw.

### 5. How each result would be read

- **VPC stall gone** (`fences 4/4`, band present, `changed` > 0) → the bin geometry was the missing input,
  the varying exists end to end, and M6.1 closes.
- **Same stall, same numbers** → the VPC needs the actual binning pass, not just its geometry, and the
  ladder must run one — which means raising the target count and changing what is drawn.
- **New wedge signature** (`fences 2/4`, HLSQ-only, or a fault) → the VSC write itself is wrong and says
  nothing about varyings. Revert; do not carry it forward as a null.

### 6. Recommendation and its honest cost

This is a sub-milestone, not a boot: three register groups, one new GPU-visible buffer, one new ordering.
Landing it as one boot would make a failure unattributable, which is the error this project has paid for
most often.

The alternative is to **park M6.1** and spend the next boots on M6.2 (the descriptor) or M6.3 (the client's
quad), which are not blocked by this. I would rather park it than flash a change I cannot read — but if the
varying is the gate for everything after it, the three-boot ladder above is the shortest honest path.

## §7.175 Correction: §7.174's premise is false, and the instrument error behind it

Written the same session, before any code was built from §7.174. **§7.174's central claim is withdrawn.**

### What §7.174 got wrong

It argued that the VPC has "no bin to interpolate in" because the driver never writes `VSC_BIN_CONTROL`,
`VSC_PIPE` or `VSC_SIZE_ADDRESS`, while `VSC_BIN_SIZE` is present. Two reads kill it:

- `fd3_gmem.c:763 update_vsc_pipe` — the function that writes `VSC_SIZE_ADDRESS` (:771) and `VSC_PIPE[0..7]`
  (:782-788) — is called from the **binning pass** only.
- `fd3_gmem.c:868`, still inside `emit_binning_pass`, sets `VSC_BIN_CONTROL` back to **`0x00000000`** before
  the render pass runs.

So fd3's own **non-binned** render path configures no pipes and leaves binning disabled — which is exactly
what this driver does. The absence was correct, not a gap. Had this not been checked, it would have cost
three boots on a false premise, and the first one would have written a `VSC_SIZE_ADDRESS` pointing at memory
that does not exist.

### The instrument error that produced it

§7.174's audit asked **"does this driver write register X anywhere?"**. That question cannot distinguish
"written on the path under test" from "written on some other path", and it was the second kind that mattered
here:

`SP_SP_CTRL_REG` (0x22c0) is written at **:7517** (the stage-2 init stream, `sp = (1U << 20)`, SLEEPMODE
only) and at **:12904** — which is inside `if (A306_D4_RESOLVE_PASS && numIdx == A306_D4_RESOLVE)`. **No
drawing submission writes it at all**, while `fd3_program.c:252-256` writes it on every draw.

That looked like a find. It is not one, and the reason is worth keeping: fd3's render-pass value is
`CONSTMODE(constmode) | SLEEPMODE(1) | L0MODE(0)` where `constmode = ((vp->constlen + fp->constlen) > 256)
? 1 : 0` (`:205`). This driver's shaders are 4 vec4 each, so `constmode` is **0**, and the init value
`SLEEPMODE(1)` already equals fd3's render-pass value. **No divergence** — so the missing per-draw write is
harmless, and the "find" dies at zero cost.

**The rule this adds:** an audit of *presence* must be an audit of *reachability*. Record, for each register,
the guard on its write site — not just that a write exists.

### b630's null, restated correctly

The declaring draw never retires (`changed 0/4096`, `fences 3/4`), so the declaring draw writes nothing. The
output that *is* measured belongs to layer A, the non-declaring control, which runs the same FS program
(`fo1`, `ldlv`) with **no varying declared**. So b630's `l[8]` versus `l[32]` comparison was made on a draw
whose varying storage was empty — and identical bytes there is the expected result for *any* offset, which is
what §7.172 already said. It is not a measurement of `ldlv`'s addressing, and it never was.

### Decision

M6.1's existence question is **parked**, not closed by a finding. Six boots and every zero-cost audit have
failed to produce a register, a value, an order, a primitive, a length, a threading mode or a render-pass
register that differs from fd3 in a way that could deadlock the VPC. What is left is a defect in how this
driver drives the VPC that the reference diff cannot see, and finding it is a research task, not a boot.

The ladder moves to **M6.2, the descriptor**, whose blocker is a *measured* defect with a known shape
(PER-ARM LATCH, §7.106) and whose test does not need a varying: the FS already takes its UV from constants
(`c0 * 0.25`), so a textured quad is reachable without M6.1.

## §7.176 b632 (pre-registered): M6.2 — does the TP decode WIDTH, HEIGHT and PITCH?

Image `out/b632-b1.img`, `sha256 50818427…`. Runner `tools/b632-run.sh`. Written before the flash; the
verdict set below is the one the runner implements, and `tools/verdict-exclusive.sh --cover` was run against
fourteen synthetic logs first — fourteen distinct verdicts, one per log. That is the check this project has
been burned by skipping, and it costs nothing.

### The gap M6.2 names

Every texture this driver has sampled has been **16x16 RGBA8 at pitch 64**. The client's surface is
**1242x2208 at pitch 5120**. So `TEX_CONST_1.WIDTH`, `TEX_CONST_1.HEIGHT` and `TEX_CONST_2.PITCH` are three
fields that have never been decoded at any value but one.

**"The sampler works" (b565) is not evidence that they are decoded.** A TP that ignored all three and
hard-wired 16/16/64 would have produced every texture result this project holds — including b565's
coordinate walk, which is the result most often cited as proof that the sampler is understood. That is the
b602 trap in its general form: an instrument reporting faithfully about a subject that is not the one under
test.

### The instrument: a page that describes itself

Page C is 64x64 RGBA8 at pitch 256 — 16 KB, four pages, the first texture in this driver larger than one
page — and every texel encodes its own coordinate:

```
texel (x, y)  ->  byte0 = x, byte1 = y, byte2 = 0x80, byte3 = 0xff
stored dword  ->  0xff80yyxx
```

Byte 2 is a **marker**: no texel of page A or page B carries `0x80` there. Checked, not assumed — page A is
`0xffffffff` / `0x00000000` / `0x8000ff00` and page B is `0xff0000ff` / `0xff00ff00` / `0xffff0000` /
`0xffff00ff`, whose byte 2 is one of `0x00` or `0xff`. So a dword with `byte2 == 0x80` can only have come
from page C. That separates "the descriptor moved" from "the fetch still reads the old page" with a bit
pattern rather than an inference.

The byte order is **measured, not assumed**: b621 pinned it by storing `kFsConst = (0.25, 0.5, 0.75, 1.0)` and
reading `0xffbf8040`, so the shader's x reaches byte 0 and the target is BGRA8. `sam` writes `r0.xyzw` from
the texel in the format's own channel order with SWIZ identity and SWAP 0, so the round trip is byte0 ->
byte0 and the readout decodes without a permutation.

### The sweep is across draws, not across pixels

`kIr3SamTex` reads its UV from `c0.x`/`c0.y` — **a constant per draw**. Every fragment of a draw samples one
texel, which is why b623 could call this program blind and why it is sharp here: the coordinate is a
constant the CPU sets, and b584 measured that the FS constant block arrives from the declared address on
every draw.

So the sweep is three probes on successive band draws, and **this is why M6.1 being parked does not block
M6.2**:

| probe | u = v | u·64 | texel | expected dword |
|---|---|---|---|---|
| 1 | 0.15 | 9.60 | 9 | `0xff800909` |
| 2 | 0.55 | 35.20 | 35 | `0xff802323` |
| 3 | 0.85 | 54.40 | 54 | `0xff803636` |

None is a texel boundary, so the answer does not depend on which side of a boundary the TP rounds to — the
ambiguity b565 had to design a 2x2 block around.

### One precondition, and it is checked rather than assumed

`OP2_FB_LAYER_B_VAR` goes **1 -> 0**. With it at 1, layer B is the declaring submission: b631 measured it
stalling at `3/4` with the ten draws after it reading `0/4`, so layer B's rows are never written and the pipe
is wedged for exactly the measurement this boot needs. This restores b614's known-good configuration. It
changes no register the texture path reads and no program byte, and the verdict **refuses** if any band line
prints `var 1` rather than trusting the define.

### The prediction, with four distinguishable families

Each family is a distinct **triple**, so one field wrong is a different fingerprint and not just a different
colour:

| verdict | observed triple | reading |
|---|---|---|
| `descriptor_ok` | `0909 / 2323 / 3636` | W, H and PITCH are all decoded. 64x64 at pitch 256 is read correctly. |
| `width16` | `0202 / 0808 / 0d0d` | PITCH arrived, W and H did not — the TP computed the texel with 16/16. |
| `pitch64` | `0209 / 0823 / 0d36` | W and H arrived, PITCH did not — y is divided by four, the exact signature of a 64-byte stride over a 256-byte page. |
| `width16_pitch64` | `0002 / 0208 / 030d` | Neither arrived: the fetch behaves exactly as it did for page A/B, so the block it walks is not the block this build wrote. |

Plus the refusal branches: `wrong_image` (no init marker), `panicked`, `still_declaring` (the precondition
failed), `wrong_program` (the band's first two instruction dwords are not `00000000 20244004` — if they are
`02c00040 c7c20000` it ran the **varying reader** and its flat dword would look like a wrong texture),
`no_descriptor` (the boot never reached the texture setup), `no_band` (no row carried a colour),
`no_marker` (page C is not being read), `unknown_family` (marked dwords, none predicted), `partial` (one
family, some members — a draw that did not sample), `mixed` (two families in one boot — the per-arm latch,
§7.106, in the texture state).

### What `descriptor_ok` would and would not mean

It would mean the descriptor's geometry fields are decoded, which is the last thing between this driver and
a real surface. It would **not** mean a frame can be composited: the UV is still a constant per draw, so the
band is still one texel. The next boot after it points the same descriptor at a real IOSurface at pitch 5120
and asks whether the *address* holds; the UV problem stays M6.1's, and M6.1 is parked (§7.175).

### Two reader defects fixed on the way, both found without a boot

1. **`b584`'s witness line had seven conversions and six arguments** since b584 itself. `expect 0x%02x%02xffff`
   is three conversions, and the argument list supplied two, so `(tag %u` was fed the string pointer and
   `from %s` was fed whatever followed. **That line has never printed the tag it names**, and b584's verdict
   read it as a measurement. The compiler said so on every build since — `more '%' conversions than data
   arguments` — which is its own lesson: a warning that repeats is still a warning. The form is now one
   conversion per fact, because the dword's byte order is exactly what the line exists to report and
   rebuilding it inside the format string was the thing that broke.
2. **The runner's first identity check was unsatisfiable and its second was wrong.** It grepped the image for
   the b632 note above `kOp2FsProgs` — a **comment**, which is not compiled and which no image can contain —
   and it refused any image carrying b631's markers, which b632 legitimately keeps because it builds on
   b631. A check that always refuses is as useless as one that always passes. The identity marker is now a
   separate init string (`b632 M6.2`), and the program is witnessed **by its bytes at runtime**, not by a
   name in a table.
3. **`no_descriptor` was a dead branch** until (2) was fixed: the identity string was a substring of the
   descriptor line, so a boot that never reached the texture setup read as `wrong_image`. "The image is
   wrong" and "this image never got there" are different statements and must not be the same word.

## §7.177 b632: the TP decodes WIDTH, HEIGHT and PITCH — M6.2's first half is closed

Image `out/b632-b1.img`, `sha256 50818427…`. Capture `/tmp/b632-live.log`, 860,577 B, one session,
`PANIC 0`, 240 s, console alive at the end (`timer tick 136000`). Verdict `descriptor_ok`.

### The result

Three probes, three predicted coordinates, and **56 of 56 attributed samples correct**:

| rep | layer A (512 rows) | layer B (256 rows) |
|---|---|---|
| 1 | probe 1 -> `0xff800909` (9,9) | probe 2 -> `0xff802323` (35,35) |
| 2 | probe 3 -> `0xff803636` (54,54) | probe 1 -> `0xff800909` |
| 3 | probe 2 -> `0xff802323` | probe 3 -> `0xff803636` |
| 4 | probe 1 -> `0xff800909` | probe 2 -> `0xff802323` |
| 5 | probe 3 -> `0xff803636` | probe 1 -> `0xff800909` |
| 6 | probe 2 -> `0xff802323` | probe 3 -> `0xff803636` |
| 7 | probe 1 -> `0xff800909` | probe 2 -> `0xff802323` |

The descriptor the boot emitted: `CONST0 0x4cc06880`, `CONST1 0x40100040`
(`PITCHALIGN 4 << 28 | WIDTH 64 << 14 | HEIGHT 64`), `CONST2 0x00100000` (`PITCH 256 << 12`), `INDX 14 ->
mip[0] 0x91b70000`.

### Why this is not a coincidence wearing a pass

Three independent separations, and the first two were designed before the flash:

1. **The marker.** Every observed dword has `byte2 == 0x80`. Page A's texels are `0xffffffff`, `0x00000000`,
   `0x8000ff00` and page B's are `0xff0000ff`, `0xff00ff00`, `0xffff0000`, `0xffff00ff` — byte 2 is only ever
   `0x00` or `0xff`. So no texel of either old page can produce these values. The fetch read page C.
2. **The arithmetic.** x = 54 at u = 0.85 requires the TP to compute `u * 64`; y = 54 requires `v * 64` and a
   **256-byte row stride** (address 54·256 + 54·4). A 64-byte stride would have given (54,13) and a 16-wide
   texture (13,13). The two wrong-field families are in the log's own pre-registered text and neither appeared.
3. **The attribution, which is the part that actually settles it.** The verdict's criterion is a SET match, and
   a set match would also be satisfied by three correct dwords attributed to the wrong probes. So the
   attribution was checked by hand against the log afterwards: **every rep's layer A carried exactly the
   probe the A line named, and every layer B exactly its own**, 56 for 56 with no exception. The mapping is
   one-to-one with the probe counter, which a wrong texture state could not produce — a stale or latched
   descriptor would give one colour for every probe, and a wrong pitch would move y on all three.

### The instrument defect this exposed, and it is mine

**The verdict's criterion was weaker than the evidence.** A set match cannot distinguish "the right three
values" from "the right three values in the wrong order", and the wrong order is exactly what a per-arm latch
(§7.106) would look like: the same three coordinates arriving against the wrong probe numbers. The result is
correct — the attribution proves it — but the *verdict* would have called a swapped mapping a pass.

The rule: **when the instrument's readout is a set, the criterion must be the attribution, not the set.** The
next runner in this line checks probe N against its own draw's row, and refuses if the mapping is not the
identity.

### The wedge is gone, and that is a separate fact

`control: fences 3/4` **0**, `fences 0/4` **0**, `NO SURFACE VERDICT` **0**, 332 of 332 control submissions
retired, 56 of 56 band rows written (`sent 0` — every pixel the draw covered). This is the first boot since
b622 in which the band retires cleanly with the texture path live, and it confirms the precondition rather
than assuming it: `OP2_FB_LAYER_B_VAR = 0` removes the declaring submission, and with it the stall.

The `ours 0` field on every row is expected and not a fault: `op2_fb_band_ours` wants blue and green ≥ `0xf0`,
and these texels are `0x09`/`0x23`/`0x36` in the low bytes. The raw `left/mid/right` dwords are the readout.

### What is closed, and what the next boot has to ask

**Closed:** the descriptor's three geometry fields are decoded. 64×64 at pitch 256 is read correctly, and it is
the first geometry this driver has sampled that is not 16×16 at pitch 64. A TP that hard-wired 16/16/64 —
which would have produced every earlier texture result in this project — is excluded.

**Not closed, and it is now the only thing between this and a real surface:** 1242×2208 at **pitch 5120**.

And there is an arithmetic problem to settle at zero boot cost before any boot is spent on it:
`PITCHALIGN` is `log2(pitchalign / 16)` (`a3xx.xml:1726`), so the client's pitch needs
`log2(5120 / 16) = log2(320) = 8.32` — **not an integer, and the field cannot express it.** fd3 never writes
`PITCHALIGN` at all (`ref/fd3/` has no occurrence), which suggests the field is inert for a single-level
LINEAR texture and 0 is the reference's value. That has to be read before it is measured, not after: it is the
one field whose correct value for the client's surface may be "leave it alone".

**Still open, and unchanged by this:** the UV is a constant per draw, so the band is one texel. Compositing
the client's frame still needs a varying, which is M6.1 and is parked (§7.175).

## §7.178 — What the reference reading settled, at zero boot cost, and the confound it exposed

Two things were to be read before a boot was spent on pitch 5120: whether `PITCHALIGN` can express that
pitch, and what the reference does with the field. Reading them produced a third result that neither question
asked for and that changes the next boot's purpose.

### PITCHALIGN: the value is 0, and the reason the old argument gave for it was wrong

The field is `TEX_CONST_1` bits 28-31, and its own doc is the whole of what the XML says:

```
ref/mesa-22.3.6/a3xx.xml:1726   <!-- minimum pitch (for mipmap levels): log2(pitchalign / 16) -->
ref/mesa-22.3.6/a3xx.xml:1727   <bitfield name="PITCHALIGN" low="28" high="31" type="uint"/>
```

**The arithmetic is confirmed and is fatal to any attempt to express the client's pitch exactly.**
`log2(5120 / 16) = log2(320) = 8.32` — not an integer. The field is four bits of log2, so the candidates are
`8` (`16 × 2^8 = 4096`, the floor, and a *minimum* that the actual 5120-byte pitch satisfies) and `0` (no
minimum at all). It cannot say 5120.

**The old argument for 0 was an inference from an absence, and the absence was an incomplete corpus.** §7.177
recorded "fd3 never writes `PITCHALIGN` at all (`ref/fd3/` has no occurrence)". That is true of the four files
in the corpus, but the file that would write it is **not in the corpus**: the draw-path texture setup lives in
`fd3_texture.c`, and `ref/fd3/` holds only `fd3_draw.c`, `fd3_emit.c`, `fd3_gmem.c`, `fd3_program.c` and
`freedreno_util.h` (the other four entries are 14-byte `404: Not Found` stubs, and none of them is
`fd3_texture.c`). So "no occurrence" measured the download, not the reference. This is the standing rule —
*never infer a cause from an absence* — arriving through a door that looked like a citation.

**The conclusion survives, on a positive datum instead.** `fd3_emit.c:321-323` is a real `TEX_CONST_1`
emission, in `fd3_emit_gmem_restore_tex`, describing a real surface:

```c
OUT_RING(ring, A3XX_TEX_CONST_1_FETCHSIZE(TFETCH_DISABLE) |
         A3XX_TEX_CONST_1_WIDTH(psurf[i]->width) |
         A3XX_TEX_CONST_1_HEIGHT(psurf[i]->height));
```

It writes `WIDTH` and `HEIGHT` and **does not write `PITCHALIGN`** — the field is left at 0 in a path that
samples a real resource. That is a measurement of a writer, not an absence of one. Combined with the field's
own doc ("minimum pitch **for mipmap levels**") and this driver's `MIPLVLS 0` (`A306_TEXCONST0` leaves bits
16-19 zero), the reading is: **no derived level exists, so there is no level pitch to clamp, and 0 is both the
reference's value and the semantically correct one.** The next boot carries 0 and thereby measures it.

One incidental observation, recorded because it will matter if a field is ever doubted again: `fd3_emit.c`
writes `A3XX_TEX_CONST_1_FETCHSIZE`, a field that **does not exist** in `a3xx.xml` at `reg32 offset="1"`. The
`FETCHSIZE` in our XML is `VFD_FETCH_INSTR_0` bits 0-6 (`a3xx.xml:1186`), a different register. So
`ref/fd3/fd3_emit.c` and `ref/mesa-22.3.6/a3xx.xml` are from **different vintages**, and a field name is not
evidence of a bit position across them. Nothing in this boot depends on it; it is noted so that the next
person does not read one as the other.

### The confound: b632 did not separate PITCH from 4 × WIDTH

§7.177's headline is "the TP decodes WIDTH, HEIGHT and PITCH". The first two are established. **The third is
not**, and the reason is arithmetic:

```
page C:  WIDTH 64, PITCH 256          256 == 64 x 4
page A/B: WIDTH 16, PITCH 64           64 == 16 x 4
```

Every texture this driver has ever sampled has `PITCH == WIDTH × 4`, so a TP that ignores `TEX_CONST_2.PITCH`
entirely and computes its row stride as `WIDTH × 4` would produce **every** result in this project, b632's
included. The *pitch 64* hypothesis that b632 excluded is a different hypothesis — it is page A's legacy
constant, not `4 × WIDTH`. So b632 proved that the row stride is 256, which both remaining explanations
predict.

This is the b602 trap in its general form, and it is worth stating as a rule: **a field whose only measured
value coincides with a value derivable from another field has not been measured.** It is not enough that the
field had one value for a long time; the value must be one the other field cannot produce.

### What the next boot therefore asks

One page, one descriptor, one arm — the descriptor is latched per arm (§7.106), so a boot cannot vary
`PITCHALIGN` and `PITCH` against each other within itself. The ladder is across boots:

| boot | WIDTH | HEIGHT | PITCH | PITCHALIGN | question |
|---|---|---|---|---|---|
| b632 (done) | 64 | 64 | 256 | 4 | does the TP decode W and H at all? |
| **b633** | 64 | 4 | **5120** | **0** | is the stride `PITCH` or `4 × WIDTH`? |
| b634 (only if b633 fails) | 64 | 4 | 5120 | 8 | is `PITCHALIGN` the reason? |

`WIDTH` stays 64 so the x coordinate is comparable with b632's; `PITCH` becomes 5120 so the two hypotheses
predict different addresses; `PITCHALIGN` becomes 0, which is the value the reference leaves and which b632
never tested because it derived 4 from the pitch.

`HEIGHT` drops 64 → 4 for one reason only, and it is a budget reason rather than a hypothesis: at pitch 5120 a
64-row page is 320 KB. Four rows is 20 KB. Height is already established as decoded at 64, and the four rows
still give three distinct probe rows.

**The padding is the instrument.** The real texels occupy only the first 256 bytes of each 5120-byte row; the
remaining 4864 bytes are filled with a value that **encodes its own byte offset**:

```
texel  (x, y)      = 0xff80yyxx                        x < 64, y < 4
pad    at byte o   = 0xff810000 | ((o >> 2) & 0xffff)   o in [y*5120+256, (y+1)*5120)
```

So a wrong stride does not produce "wrong", it produces an offset the TP computed and we can read back:

| hypothesis | probe 2 (x 35, y 2) | probe 3 (x 54, y 3) |
|---|---|---|
| stride 5120 (**PITCH**) | `0xff800223` | `0xff800336` |
| stride 256 (**4 × WIDTH**) | `0xff8100a3` (offset 652) | `0xff8100f6` (offset 984) |
| stride 4096 (`PITCHALIGN` 8) | `0xff810823` (offset 8332) | `0xff810c36` (offset 12504) |
| stride 64 | `0xff810043` (offset 268) | `0xff810066` (offset 408) |

These four rows were produced by **simulating the page** — building the 20480-byte buffer exactly as
`op2_c3_tex_fill_c` will write it and reading it at each hypothesis's address — not by hand. The first hand
version of this table had two of the eight dwords wrong, which is the same defect class as `sw 32` beside
`w 1242`: an arithmetic step performed by assertion. The simulation is also what the runner's expected values
come from, so the doc and the criterion cannot disagree.

Probe 1 is `(9, 0)`, which is byte 36 under **every** stride — a control that must read `0xff800009`
whatever happens, and which reproduces b632's probe-1 value exactly.

**The criterion is the attribution, not the set.** §7.177's own finding: the runner checks probe N against its
own draw's row and refuses if the mapping is not the identity. A set of three correct dwords in the wrong
order is a latch signature, not a pass.

## §7.179 — b633 pre-registered: the stride question, and a criterion that cannot pass a swap

Built, packaged and proven before any flash. Image sha256
`4ccb10a9cf92d30c2bb7b46aac34c37d065216814612a9f4f5772d56ac371f6f`; kernel
`f73620e66890cf4d1d41c85a26434fee07dd8a06c43593ba236774dba2fc5f71`.

### The change, in one line

`A306_TEX_C_H` 64 → 4, `A306_TEX_C_PITCH` 256 → **5120**, `A306_TEX_C_PITCHALIGN` 4 → **0**,
`A306_TEX_C_PAD` 0x81 added, and `op2_c3_tex_fill_c` writes the padding as an offset encoder. The descriptor is
still derived from those defines, so the page and its description remain one set of numbers.

Emitted: `CONST0 0x4cc06880` (unchanged, and it reproduces b632's logged value exactly — the transcription
check), `CONST1 0x00100004` (PITCHALIGN 0, WIDTH 64, HEIGHT 4), `CONST2 0x01400000` (PITCH 5120).

### Two instrument changes that are not variables

**The fallback is now coherent.** If page C's allocation fails, `d[1]`, `d[2]` and `mb[0]` all describe page
A/B rather than describing page C and pointing at a 16×16 page. b632 had that latent defect: a fetch at y=54
would have addressed 14040 in a smaller buffer. It never bit because the allocation succeeded, and it would
have been read as "the TP cannot walk a pitch" if it had. On the success path — every boot that has ever
reached this code — the three dwords are byte-identical to b632's, so this cannot explain a result.

**The probe table carries two texels.** b632's page was 64×64, so one column described both axes. At 64×4 the
axes differ, and a single column would have made the print assert a `y` the fetch never used.

### The criterion, and why it replaces b632's

b632 matched the **set** of three dwords. That cannot distinguish the right three values from the right three
values **in the wrong order**, and a swapped order is exactly the per-arm latch (§7.106). b633 checks every
row line against the prediction printed by **its own band draw**. The pairing is geometric, not positional:
layer A draws 1242×512, layer B draws 1242×256 second and covers the top rows, so `r < 256` carries layer B's
probe and `r >= 256` layer A's.

The fixture set proves the difference rather than asserting it: `mixed.log` swaps each rep's two layers, so
its observed set is exactly `{0xff800009, 0xff800223, 0xff800336}` — b632's criterion would report
`descriptor_ok` — while **0 of 24 rows** match their own probe. b633 reports `mixed`.

### Verdicts, all fifteen reachable

| token | meaning |
|---|---|
| `pitch_5120` | stride is `PITCH`; the field is decoded and the descriptor is fully understood |
| `width4` | stride is `4 × WIDTH`; **PITCH has never been decoded in this project** |
| `pitchalign4096` | stride is `16 << 8`; the TP rounds the pitch and 5120 is inexpressible |
| `stride64` | page A's stride; the descriptor block never reached the fetch |
| `control_failed` | probe 1 did not read `0xff800009`, so nothing here is a pitch statement |
| `unknown_family` | page C was read but no predicted address appeared |
| `mixed` | the mapping is not the identity — the latch |
| `unattributable` | the rows could not be paired, so the criterion cannot be evaluated: a refusal |
| `no_marker` | no dword carries 0x80 or 0x81 in byte 2; the fetch is not reading page C |
| `no_capture` | the capture is empty: nothing was read, so nothing is claimed (§7.180) |
| `no_descriptor` / `no_band` / `wrong_program` / `still_declaring` / `panicked` / `wrong_image` | the standing refusals |

`tools/verdict-exclusive.sh --cover` over sixteen fixtures: **16 fixtures, 16 distinct verdicts, PASS** — one
`VERDICT:` per log and every outcome reachable. `tools/b633-fixtures.py` generates them, so the coverage claim
is re-runnable rather than a transcript.

### One bug the fixtures caught, recorded because it will recur

The attribution awk is a single-quoted shell string. An apostrophe in one of its comments (`one's`) ended the
program mid-script, and awk then parsed a truncated program and printed **nothing** — an empty result, not an
error in the log. The same program run with `awk -f` from a file worked, which is what made the difference
visible. The runner now carries that note beside the code.

### Not yet done

**Nothing has been flashed.** `PREFLIGHT_ONLY=1` passes and proves the image without touching the device; the
boot needs the phone in fastboot. The ladder is in §7.178: if this returns `width4` or `pitchalign4096`, the
client's 1242×2208 surface cannot be sampled in place at pitch 5120 and a copy to a describable pitch is the
cheap path — which is a change of plan for M6.3, not a failure of this boot.

## §7.180 — b633 first flash: the phone did not enumerate, and the harness called it a wrong image

**No result about the pitch.** The flash itself succeeded — `Writing 'boot' OKAY [ 0.273s]`, 11.6 s total —
and then `fastboot reboot` returned, and the capture produced **0 bytes**. The phone never came back: no
`/dev/cu.usbmodem*`, no `fastboot devices` entry, and nothing Android- or Qualcomm-like in the USB tree, over
a 200-second poll and again several minutes later. Nothing was read, so nothing here is a statement about
`PITCH`.

### The harness reported the wrong thing, and that is the finding worth keeping

It printed:

```
VERDICT: wrong_image
THE IMAGE WAS NOT b633. The init marker is absent and it prints unconditionally, so this is not a dead
boot's silence.
```

Every clause of that is true and the conclusion is false. The marker was absent because **the log was
empty** — the harness never distinguished "the image is wrong" from "the capture contains nothing", which is
precisely the rule RULES.md states as *a check must tell "absent" from "the boot never got there"*. The
verdict was confident, specific and about the wrong object.

The fix is a `no_capture` token, checked **first**, on `SZ < 64`, that refuses on its own words and says the
capture path failed rather than the image. Its message names the three things to check (power, enumeration,
cable) and states that the flash succeeded, so the image is on the device.

This is the second time in this milestone that a criterion passed while measuring the wrong thing — b632's
set match, and now this. The pattern is the same: **the check was about the presence of a string, and the
absence of the string had two causes that the check could not tell apart.** Coverage is now **16 fixtures,
16 distinct verdicts**, `--cover` PASS, with `no_capture` among them.

### What is not established

Nothing about pitch 5120, PITCHALIGN 0, or the padding instrument. The page, the descriptor and the
predictions in §7.178 stand unchanged and untested. The device needs to be powered and re-enumerated before
this boot can be read; until then the image is on the phone and unmeasured.

## §7.181 — b633 r2: `pitch_5120`. The row stride is `TEX_CONST_2.PITCH`, and PITCH is now separated

**`VERDICT: pitch_5120`.** 872,869 B, one session, `PANIC 0`, console alive at the end. 331 control
submissions retired, `fences 3/4` 0, `fences 0/4` 0, `NO SURFACE VERDICT` 0, `changed 4096/4096`.

| probe | uv | texel | observed | offset a correct fetch must have used |
|---|---|---|---|---|
| 1 | 0.15 | (9,0) | `0xff800009` | 36 — the same under **every** stride |
| 2 | 0.55 | (35,2) | `0xff800223` | 10380 = 2·5120 + 35·4 |
| 3 | 0.85 | (54,3) | `0xff800336` | 15576 = 3·5120 + 54·4 |

### Why this is not the same answer wearing a new boot

Three separations, and the third is the one b632 could not make:

1. **The padding was never read.** `grep -c 0xff81` over the whole log is **0**. Under a 256-byte stride,
   probes 2 and 3 address 652 and 984 — both inside row 0's padding — and the padding is an offset encoder,
   so those rows would have carried `0xff8100a3` and `0xff8100f6`. Neither appears anywhere.
2. **The y coordinate requires the stride.** `0xff800336` is texel (54,3). Byte 3·5120 + 54·4 = 15576 can
   only hold that texel if the TP walked 5120-byte rows; at 256 it would have read byte 984, which is
   padding. And y = 3 needs `v · 4` with `HEIGHT 4`, so HEIGHT is confirmed at a second value as well.
3. **The attribution, which is what the verdict now rests on.** 56 of 56 rows matched the prediction of
   **their own** band draw, checked by the runner and spot-checked by hand: in the probe-3 rep, layer B
   (1242×256, probe 1) carries `0xff800009` in rows 0–192 and layer A (1242×512, probe 3) carries
   `0xff800336` in rows 256–448. A set match cannot tell that from the same three dwords in the wrong
   order; this one can.

**The confound in §7.178 is therefore broken, and this is the first boot in the project that breaks it.**
Every earlier texture had `PITCH == WIDTH × 4`, so "the TP decodes PITCH" was an untested claim; b633's page
is 64 wide at pitch 5120, the two hypotheses predict different addresses, and the TP used 5120.

**`PITCHALIGN 0` is harmless here**, and this is the first boot to carry 0 — b632 derived 4 from its pitch.
The field could not have expressed 5120 anyway (`log2(320) = 8.32`), so the reading in §7.178 is now a
measurement: for a single-level LINEAR texture the field does nothing, and the client's own bytesPerRow can
be described as it stands.

### r1 was a capture failure, not an image fault — and it is the flaky-boot pattern again

r1 flashed `OKAY` and then the phone did not enumerate: 0 bytes, no port, no fastboot entry, nothing in the
USB tree for 200 s and again minutes later (§7.180). r2 was `SKIP_FLASH=1` — **the same image, never
rewritten** — and it booted and ran the full 240 s.

So the image was correct throughout and r1 measured the harness, not the part. This is the third instance of
the pattern already in the notes as *flaky boots are warm-reset poisoning*: a boot that follows a session
ending in a wedged GPU draw can die before the console comes up. The discriminator that would have saved the
round is the one now in the runner — `no_capture`, checked before anything is claimed about the image.

### One defect in the harness itself, found by reading its own stderr

`P=$(grep -ac 'OP2 PANIC' "$L" 2>/dev/null || echo 0)` — `grep -c` prints `0` **and exits 1** when there are
no matches, so the fallback fired on the ordinary no-panic path and `P` became `"0\n0"`. `(( P > 0 ))` was
then a syntax error, which returns non-zero, so the `panicked` branch **fell through** to the next test. It
never produced a wrong verdict here because `P` should be 0 on that path — but the branch was skipped for the
wrong reason, and a boot that really had panicked would have reached the next `elif` on the same error. Fixed
to `P=$(...); P=${P:-0}`. **A command substitution's exit status is part of its value.**

### What is closed, and what the next boot asks

**Closed:** `TEX_CONST_1.WIDTH`, `.HEIGHT` and `TEX_CONST_2.PITCH` are all decoded, each at two distinct
values, with PITCH separated from `4 × WIDTH`. `PITCHALIGN` at 0 is inert for this descriptor. The descriptor
is understood well enough to describe the client's surface.

**Next:** point `mb[0]` at the client's real IOSurface — 1242×2208 at pitch 5120, `WIDTH 1242`,
`HEIGHT 2208` — and the sampler becomes the read primitive for the client's frame. The UV is still a
constant per draw, so this samples one texel of the client's frame; compositing the whole thing still needs
the varying, which is M6.1 and is parked (§7.175).

## §7.182 — b634 pre-registered: the band's texture subject becomes the client's own surface

Built, packaged and proven before any flash. Image sha256
`4b9425fd7510f1c161ecda427912afd15874aeb92b1af0a776aa963f87883b0b`; kernel
`0b91809368c568cf34ded2527fa19c8002d155e7ea28175a9282e4d0454111d1`.

### What has never happened

b633 closed the descriptor: page C, 64×4 RGBA8 at pitch 5120, and the TP used PITCH. The descriptor is
understood. But every colour this driver has ever painted came from **page C** — a page *we* fill, whose texel
`(x,y)` is the encoding `0xff80yyxx`. That was the right instrument for decoding a descriptor and it is the
wrong subject for anything else: a colour from it says what the *descriptor* does, not what the *client's
frame* holds. The compositor copies surface 2 (1242×2208 at bpr 5120) over the FB on every present, and this
driver has never read one pixel of it back through the GPU.

b634 points the sampler at that surface.

### The change, in one line

In `op2_gpu8916_draw_band`, look up the surface the draw was asked for, take its physical base, offset,
width, height and bytesPerRow, and read the three probe pixels **on the CPU** before the draw. In
`drawPrepare`, if those five globals are set, build `TEX_CONST_1`/`TEX_CONST_2` from *them* and point `mb[0]`
at `phys + offset`; otherwise keep page C exactly as b633 left it.

The descriptor is built from the surface's own numbers, not from constants, for the reason the `A306_TEX_C_*`
block already states: a page and its description must be one set of numbers. A hard-coded 1242 beside a
runtime width would be two, and b593's `sw 32` beside `w 1242` is what that costs.

### The prediction is a CPU read, and that is the whole instrument

The client's frame is not ours, so its content cannot be predicted from an encoding the way page C's can.
What *can* be predicted is the dword at the address the TP must compute — and the CPU can read exactly that
address. So the driver reads the three probe pixels before the draw and prints them; the test is equality
between what the CPU found and what the band painted. The round trip is exact **regardless of channel order**
(b621: byte0 → byte0), so this does not depend on BGRA vs RGBA at all.

**The read-count is printed beside the predictions, and the runner refuses when it is not 3/3.** A prediction
of `0x00000000` is ambiguous between "the frame is black there" and "the read was skipped because `kaddr`
was 0 or the texel fell outside the allocation". Those are *black* and *never got there*, and this project's
rule is that a check must tell them apart. `kaddr` is printed on the same line so the two are separable.

### The self-reference, which cost a design pass

**The band covers rows 0..511 of the surface it samples.** The band's rectangle is filled with the
`0xa5a5a5a5` sentinel *before* the draw (`op2_fb_band_fill`), so a probe at row 331 would have read **our own
fill**, and the GPU's fetch would have raced the draw overwriting the very rows it samples.

That is a prediction of the instrument, not of the client's frame, and it would make a `surf_sampled` verdict
a statement about our own fill. So the surface gets its own probe table, `kOp2TexUVSurf`, whose rows are all
below 512:

| probe | u = v | texel | offset |
|---|---|---|---|
| 1 | 0.40 | (496, 883) | 883·5120 + 496·4 = 4,522,944 |
| 2 | 0.62 | (770, 1368) | 1368·5120 + 770·4 = 7,007,240 |
| 3 | 0.85 | (1055, 1876) | 1876·5120 + 1055·4 = 9,609,340 |

Every product is non-integer (`883.20`, `1368.96`, `1876.80`), so the texel is unambiguous under NEAREST and
does not depend on which side of a boundary the TP rounds to — b565 had to change a 2×2 block for exactly that
reason, and this boot does not. The `tx`/`ty` columns are left 0 on purpose: for this subject they are
*computed* from the surface's own extent, and storing them would be a second source of truth that could drift
from the one the read uses.

### The blast radius, and why it is witnessed rather than assumed

The descriptor is latched **per arm** (§7.106), and the band is its own ring submission — so a descriptor
written for the band's arm cannot reach the client's draws. That is a *claim*, so this boot measures it.

The obvious witness is wrong: the first non-band draw happens **before** the band ever runs, because the
client draws every frame. That line proves a non-band draw describes page C, which was already true in b633;
it does **not** test the claim this boot rests on. A witness that fires on the wrong side of the event is the
b555 shape — a trace whose condition never clears reporting on unrelated code.

So the band's own draw raises `gOP2TexBandRan`, and the first non-band draw **after** it prints
`NONBANDAFTER`. That one is the measurement. Both lines print the actual dwords *and* the expected page C
constants, so a reader compares actual against expected on one line rather than across two.

### The criterion: attribution, not a set match

b632 matched the **set** of three dwords; b633 replaced that with per-row attribution and b634 keeps it.
Every row line is compared against the prediction printed by **its own band draw**, and the pairing is
geometric: layer A draws 1242×512, layer B draws 1242×256 second and covers the top rows, so `r < 256` carries
layer B's probe and `r >= 256` layer A's.

**What it cannot do, stated up front.** A CPU read of an arbitrary frame is only a test if the frame
*differs* where the probes land. If all three predictions are the same dword, a wrong address returns that
dword too and the boot cannot tell them apart. So the runner requires at least two distinct predictions and
otherwise refuses with `degenerate_subject` — it does not pass. That is the b633 confound one level up: a
value that equals another hypothesis's value has not measured anything.

**Cross-rep consistency is deliberately not required.** The client redraws its frame between reps, so the same
probe may legitimately read a different dword next rep. b633 could demand consistency because page C was
written once at init; demanding it here would report a fault on a correct boot. What detects a latch is
`A_BAD` — a row carrying **another draw's** prediction.

### Verdicts, all eighteen reachable

| token | meaning |
|---|---|
| `surf_sampled` | the band painted what the CPU found in the client's own frame; the sampler is a read primitive for it |
| `mixed` | a row carries another draw's prediction (the latch) or a dword no probe predicted (a live-frame race) |
| `degenerate_subject` | the frame is flat where the probes land, so a wrong address would pass too — a refusal |
| `separation_failed` | the `NONBANDAFTER` witness is absent or carries the surface's descriptor |
| `probe_in_band` | a probe landed in rows 0..511, i.e. in what this driver writes — a prediction of the instrument |
| `subject_mismatch` | the `b634 SURF` line and b590's own `before` line disagree about the same surface |
| `wrong_geometry` | the subject is not 1242×2208 bpr 5120: a different question, not a null about this one |
| `no_prediction` | fewer than 3 CPU reads executed, so a `0x00000000` is ambiguous |
| `nosurf` | no surface subject; the band kept page C, so nothing here is a statement about the frame |
| `unknown_subject` | a BAND line names a subject this build does not have |
| `no_band` / `no_row` | the subject was found but no draw, or no row, followed |
| `wrong_program` | the band did not run the sampler |
| `unattributable` | the rows could not be paired, so the criterion cannot be evaluated: a refusal |
| `still_declaring` | the varying is still declared and the pipe is wedged (§7.166) |
| `no_capture` | the capture is empty: nothing was read, so nothing is claimed (§7.180) |
| `panicked` / `wrong_image` | the standing refusals |

`tools/verdict-exclusive.sh --cover` over eighteen fixtures: **18 fixtures, 18 distinct verdicts, PASS** — one
`VERDICT:` per log and every outcome reachable. `tools/b634-fixtures.py` generates them, so the coverage claim
is re-runnable rather than a transcript.

### Two defects the fixtures caught before any flash

**The SURF line prints "texel" once, not three times.** The runner parsed three `texel x,y) 0x…` matches; the
driver emits the texel only before the first prediction and then just the dword for the second and third. The
runner reported `degenerate_subject` on a correct log. The fixtures found it; the alternative was a boot read
as a failure of the part.

**A failed separation is a precondition, not a `mixed`.** The first draft tested `A_BAD > 0` before
`SEP_OK`, so a leaked descriptor was reported as `mixed` — which masks the cause, since a `mixed` reading is
then taken from the client's draws as well. Reordered so `separation_failed` precedes it.

### Not yet done

**Nothing has been flashed.** `PREFLIGHT_ONLY=1` passes and proves the image without touching the device; the
boot needs the phone in fastboot. `op2_fb_last_shown_id` is the surface the compositor copies, so the band is
aimed at the client's frame by construction — but if `nosurf` or `wrong_geometry` comes back, the finding is
about *which* surface that is, and is worth more than a colour.

**What a pass closes and what it does not.** `surf_sampled` makes the sampler a read primitive for the
client's frame — **one texel per draw**, because the UV is a constant in `c0.xy` and the sweep is across
draws. Compositing the whole frame still needs a per-fragment UV, which is the varying, which is M6.1 and is
parked (§7.175).

## §7.183 — b634 r1: `degenerate_subject`, and the reason is not the GPU. The client's quad is logged and dropped

Booted 240 s, 862,629 B captured, `PANIC 0`, one session. Image `4b9425fd…` as pre-registered.

### What the boot measured

| fact | value |
|---|---|
| subject | surface **2**, `0xb13e4000 + 0x0`, **1242×2208 bpr 5120**, seg `0xac8000` |
| corroboration | b590's own `before:` line says `1242x2208 bpr 5120` — an independent writer, same numbers |
| CPU reads | **3/3 executed**, `kaddr 0xfffffff0046c8000` |
| predictions | `(496,883) 0x00000000`, `(770,1368) 0x00000000`, `(1055,1876) 0x00000000` |
| rows | **56/56 matched their own draw's prediction** |
| separation | `NONBANDAFTER` **absent** |
| verdict | **`degenerate_subject`** |

So every mechanism the boot was built to test works. The lookup found the surface; the descriptor was built from
its own geometry; the CPU read the three addresses the TP must compute; the GPU returned the same dword in all
56 rows. **And the dword was zero everywhere, so none of it distinguishes a correct address from a wrong one.**
The refusal is right.

### Why the surface is empty — and it is not the sampler

`b590 before` at the first band iteration reports `nz 212/43056 content x 0..1240 y 0..56`. At the second, and
every one after it, `nz 0/43056`. **Between those two lines the only writes to surface 2 are the band's own two
draws** — `geom 1242x512/5120` and `geom 1242x256/5120`, no client draw, no clear:

```
b590 before: ... nz 212/43056 content x 0..1240 y 0..56
F4b: draw id 2 phys 0xb13e4000 ... geom 1242x512/5120 ... first 0x00000000
b634 BAND 1242x256 probe 2 ...
F4b: draw id 2 phys 0xb13e4000 ... geom 1242x256/5120 ... first 0x00000000
b590 before: ... nz 0/43056 content x 4294967295..0 y 4294967295..0
```

The band samples zero and paints zero across rows 0..511, and the surface's only content — 57 rows at the top —
is inside that rectangle. **The instrument destroyed the only thing it had to measure.** That is a finding about
the instrument, recorded here so no later boot repeats it: *a draw whose destination covers the rows it samples
is a destructive read.*

**That content is not the client's frame, and its origin is not established.** It cannot be the quad — the quad
is dropped (§ below). It is not the driver's own sweep either: all fourteen `b587 M3 surface 2` boxes are
`rows 0..63 cols 0..63`, while this content spans `x 0..1240`. So it is pre-existing (a boot logo or a
status-bar strip written before this driver took an interest), and this boot does not say which. Recorded as a
null rather than assigned to a convenient author.

But it is the smaller half. Even at the first iteration the three probes (rows 883/1368/1876) were below the
content and read zero, so the surface was already empty where they looked.

### The real finding: `backboardd` draws a quad and the shim throws it away

The log carries the whole client path, and it is not a GPU problem at all:

```
OP2 SURF: backboardd create id 2 1242x2208 fmt 0x42475241 bpe 4 bpr 5120 planes 0 size 11304960 keys 9
OP2 SURF: backboardd phys id 2 0xb13e4000 +0xac8000 bpr 5120 contig 1 below4g 1 scanout 0
OP2 METAL:   texture pf=80 1242x2208 surface=0x145e0cdc0 id=2 plane=0
OP2 METAL:   setViewport 0.0,0.0 1242.0x2208.0 z=0.00..1.00
OP2 METAL:   buffer len=262144 options=0
OP2 METAL:   setVertexBuffer idx=0 off=64 len=262144
OP2 METAL:   DRAW indexed type=3 count=6 itype=0 off=320
OP2 METAL:   index bytes [12 B] 0 1 2 2 3 0
```

`0x42475241` is **BGRA** — the format b621 measured, now confirmed from the creator's own call rather than
inferred. The surface is `contig 1 below4g 1`, which is exactly what b634's three guards required, and that is
why the lookup succeeded. The client wraps the surface as a texture, sets a full-panel viewport, binds a 256 KB
vertex buffer, and issues **one indexed draw of six indices — `0 1 2 2 3 0`, a quad** — twice.

And `tools/op2metal/OP2Metal.m:952-978` is where it dies:

```objc
- (void)drawIndexedPrimitives:… { … if (gArgLogs < OP2_ARG_LOGS) { … op2_log(@"  DRAW indexed …"); } }
- (void)drawPrimitives:…        { … if (gArgLogs < OP2_ARG_LOGS) { … op2_log(@"  DRAW …"); } }
```

Both entry points are **log-only**. They write a line and return. Nothing is encoded, nothing is submitted.
That is the "frame is traced and DROPPED" of the milestone notes, now a line number rather than a summary.

**So b634's subject was never going to be non-degenerate**, and the boot could not have returned anything else.
The refusal was correct and the boot was still worth running: it turned an assumption ("the client composes, we
just cannot read it") into a measurement ("the client composes, the shim discards it, and the surface is empty
for a reason that has nothing to do with the sampler").

### The program name lines up, which is the good news

The client's second draw selects `ca_uber_fragment_lp0_cp0_fo1` — the **same name** the band has been sampling
through since b621, and the one `kOp2FsProgs[]` already holds a five-instruction payload for. Its first draw
uses `…_fo0`, which is a different program and is *not* in the table. The vertex stage is `ca_uber_vertex_lp0`,
and the index buffer is a quad, so the geometry is four vertices and two triangles — not a varying problem at
all.

### What this changes

M6.3 is not "read the client's frame". **M6.3 is "make `drawIndexedPrimitives` submit".** The read primitive
b634 built is ready for it and needs no change: point `mb[0]` at surface 2 (already done), and the frame the
client finally paints will be readable one texel per draw. The ladder reorders:

1. `drawIndexedPrimitives` forwards the quad — vertex buffer (256 KB at the bound offset), index buffer, the
   `ca_uber_fragment_lp0_cp0_fo1` program, viewport 1242×2208, target surface 2.
2. Only then is a non-degenerate `surf_sampled` possible.

### Two things to fix in the instrument before the next read

**The band must not write the rows it samples.** Either move the destination below the probes, or sample only
rows the draw cannot reach. As built, the first band draw erases the frame it is measuring.

**`NONBANDAFTER` never fired.** With the client's draws dropped, no non-band draw followed the band, so the
per-arm separation was *not* tested — and the runner's `separation_failed` branch would have said so had
`degenerate_subject` not come first. When the shim starts submitting, that line becomes reachable and the
claim becomes measurable.

## §7.184 — the audit that comes before the next boot: where the varying is actually reachable, and the axis nobody has tried

Zero boot cost. Written because §7.183's result changes which question is worth a flash, and because b631's
lesson is that **an audit of PRESENCE must be one of REACHABILITY**.

### The declaration block is reachable only with `var != 0`

Every varying linkage register — `SP_VS_OUT[0]` 0x22c7, `SP_VS_PARAM` 0x22c6, `SP_VS_VPC_DST[0]` 0x22d0,
`SP_FS_FLAT_SHAD_MODE_0` 0x22e8 and `SP_FS_CTRL_REG1`'s `INITIALOUTSTANDING` — is emitted from **one** block,
guarded at `OP2GPU8916.cpp:12436` by:

```c
if (gOP2BandVar != 0U) {
```

`gOP2BandVar` comes from `draw_band(…, var)`. b634's log carries **14 band draws, every one `var 0`**
(`OP2_FB_LAYER_B_VAR` is 0). So in b634 that block never executed, and the pipe never had the chance to park.

That is not a fault — b634 was not asking about the varying. It is a boundary on what the last two boots can
say: **"any varying hangs" has never been tested in a boot that also carried the client's surface.** The two
facts sit in different boots, and a later boot that sets `var 1` will be the first to hold both at once.

### What the last seven wedges actually closed

Read by VALUE, not by build (§7.172's table, extended by b628/b629):

| axis | builds | result |
|---|---|---|
| producer's four registers | b623 | not the wedge |
| consumer's count (`INITIALOUTSTANDING`) | b627 | not the wedge |
| `TOTALVSOUTVAR` 0 / 1 / 2 | b628 | not the wedge |
| the export register (`r0` vs `r1`) | b629 | not the wedge |

The invariant is not a number. It is a **binary**: declare any varying and the pipe parks at
`CP_WAIT_FOR_IDLE` with `fences 3/4`, `busy VPC,SP,HLSQ`, `fault 0`; declare none and it draws. A wait, never
a rejection — which is what a producer/consumer count mismatch looks like, and yet every count has been tried.

The one hypothesis left standing in the file's own notes is structural: *a render-pass submission cannot carry
a varying without the binning pass.* That is expensive and has already been half-refuted — `update_vsc_pipe`
turned out to be binning-only, so its absence was **correct** (§7.174).

### The axis nobody has tried: the fragment position is not a varying

Every attempt above varies the **VS → FS linkage**. But the client's quad does not actually need a linkage
varying to get per-fragment texture coordinates. It needs a coordinate that changes per fragment, and the
rasterizer already produces one: **the fragment's own position**.

`gl_FragCoord` is generated by the rasteriser, not exported by the vertex shader. In this driver's terms that
is a read of the position storage — and b630 already established that `ldlv` itself is right and that `l[8]`
holding the same dword as `l[32]` is *also* what empty storage looks like, which is precisely why that null
was left open rather than read as "the varying is off".

So the next boot should not add a declaration at all. It should ask whether the FS can obtain a per-fragment
coordinate **without** one. If it can, the client's 194×237 texture can be scaled across the 1242×2208
viewport with no varying, and M6.3 stops waiting on the parked rung entirely.

**The prediction, written before any flash.** An FS program that derives its UV from the fragment position and
samples the texture:

- if the texture is scaled across the viewport → the fragment coordinate is reachable, the varying is not on
  the critical path for the client's quad, and M6.1 can stay parked;
- if every fragment reads one texel → the position is not reachable that way, the varying really is the only
  route, and the structural hypothesis (binning) becomes the next rung.

Either answer is decisive, and neither requires the pipe to survive a declaration — which is the whole reason
it is worth a boot.

### And one instrument fix that must travel with it

§7.183's destructive read stands: the band writes rows 0..511 of the surface it samples. Any read of the
client's frame must either move the band's destination off the sampled rows or sample rows the draw cannot
reach. **A boot that fixes the shader but not this will return a self-referential colour and look like a
shader failure.**

## §7.185 — b635 pre-registration: the fragment coordinate, the two bits it needs, and the prediction in the log

§7.184 named the axis and said it was worth a boot. This is that boot, written down before the flash so the
prediction cannot be adjusted to fit the colour.

### The change, and why it is exactly two bits and one program

`RB_RENDER_CONTROL.COORD_MASK` is `0x20c1` bits 14:17 (`a3xx.xml:869`), four one-bit fields that fd3 sets
together when the fragment shader reads `gl_FragCoord` (`fd3_emit.c:507`). **This driver has written `0x20c1`
in four places and every one of them left COORD_MASK at zero**, so the hardware has never placed a coordinate
anywhere. The band's stream now writes `X|Y` (`0xc000`) and leaves `BIN_WIDTH` alone.

`A3XX_HLSQ_CONTROL_1_REG_FRAGCOORDXYREGID` needs nothing: fd3 passes `regid(0,0)`, which is 0, and `0x2201`
appears in this source only as a `#define` — it has never been written, so its reset value is already the
register the reference asks for. `Z|W` are deliberately not set: the program reads `r0.xy` only, and asking
for two more coordinates would widen the change without widening the question.

The FS is a **new table entry**, `ca_uber_fragment_lp0_cp0_fo4`, so `fo1` keeps the constant-UV sampler that
b633's descriptor result rests on. It is two measured instructions with one field changed each:

    mul.f32 r1.x, r0.x, c2.x     was  r1.x, r1.x, c0.x
    mul.f32 r1.y, r0.y, c2.y     was  r1.y, r1.y, c0.y
    sam.f32 r0.xyzw, r1.xy, s#0, t#0

`c2` is eight zeros in every build and no program indexes it, which is the only reason it is safe to write.

### The divisor is not the surface's height, and that is the whole design

`c2.x = 1/1242`, `c2.y = 1/512`. The asymmetry is deliberate: `u` must sweep page C's 64 texels across the
band, but `v` is the pixel's position **inside the region this submission draws** — rows `0..h-1` — so
dividing by the surface's 2208 would put every row of a 512-row band in texel row 0 and leave the y axis
untested. That would be a one-axis experiment wearing a two-axis prediction.

The divisor is also a **constant in `c2`, not a property of the draw**. A 256-row submission uses the same
`1/512` and therefore only reaches `v = 255/512`, giving `ty = 0,0,0,0,1,1,1,1` where the 512-row one gives
`0,0,1,1,2,2,3,3`. Both are checkable, and where the two draws overlap (rows 0..255) they agree, because
`64/128` is 0 in both. **That is what lets a row be checked without knowing which layer wrote it.**

### The prediction, written before any flash

Page C is 64×4 with texel `(x,y) = 0xff80yyxx` and the sampler is NEAREST on both filters, so

    texel_x = floor(x*64/1242)    0 -> 0,  621 -> 32,  1241 -> 63
    texel_y = floor(y*4/512)      rows   0, 64 -> 0     rows 128,192 -> 1
                                  rows 256,320 -> 2     rows 384,448 -> 3

and a correct read is a 2-D ramp, at the row dump's eight rows and three columns:

| rows | left | mid | right |
|---|---|---|---|
| 0, 64 | `0xff800000` | `0xff800020` | `0xff80003f` |
| 128, 192 | `0xff800100` | `0xff800120` | `0xff80013f` |
| 256, 320 | `0xff800200` | `0xff800220` | `0xff80023f` |
| 384, 448 | `0xff800300` | `0xff800320` | `0xff80033f` |

Both boundaries are exact in float32: `1/1242` rounds to `0x3a5310e7` and 621 times it is exactly `0.5`, i.e.
32.000000 texels; `1/512` is `2^-9` exactly, so `y=128` is exactly 1.0 texel. With NEAREST sampling a UV on a
boundary resolves to one texel and is never blended from two.

**The middle column is not load-bearing.** It sits exactly on the 31/32 boundary, so a hardware rule that
rounds ties the other way reads `0xff80<ty>1f` and that is not a defect. The outer two are 0.026 and 0.974
texel units from any boundary, so **they** are the criterion. A fixture (`mid_tie`) carries the `0x..1f` form
and must still pass; without it a regression that rejected the tie would pass a coverage set and fail a boot.

### Two witnesses the build would otherwise lack

**COORD_MASK is a `#define`, so it emits no string.** A preflight that greps the image cannot tell a boot that
sets it from one that does not — and the colours cannot tell either, because "never asked for" and "not
reachable" both produce one dword per band. So the band stream prints the value it actually carries:

    b635 RBRC 0x0000c260 bin 38 coord 3

and the number is arithmetic: `(1242 >> 5) & 0xff = 38`, `38 << 4 = 0x260`, plus `0xc000` for `X|Y`. A
reading of `0x00000260` is the enable not reaching the ring, which is a different finding from a flat colour
and has a different next rung.

**The RAMP line is the driver stating its own prediction**, and the runner parses it and refuses
(`ramp_mismatch`) when it is not the arithmetic the runner applies. A criterion whose expected value is
computed in two places must be shown to agree in the log, not assumed to.

### The trap that nearly shipped: IOLog truncates at 255 characters

A first draft of the RAMP line carried its reasoning and put the y pattern at **character 275**. IOLog cuts at
**255** — measured, not assumed: b634's `DESCPAGEC` line stops at exactly 255 — so that draft would have
flashed, captured, and refused a perfectly good boot with `no_ramp`, and the fix would have looked like a GPU
finding. The line is now 157 characters with the y pattern at 129, and the runner reports the line's length
beside the values so a future edit that grows it is visible in the log rather than silent.

This is the same class as §7.177's lesson, one layer down: **a criterion must be able to tell "the value is
wrong" from "the value never reached the log."**

### The second trap: a prediction the GPU contradicts

The driver's y-pattern print was first computed as `(row * 4) / h`, i.e. from the band's height. That agrees
with the shader only when `h` is 512; for the 256-row submission it printed `0,0,1,1,2,2,3,3` while the
shader produces `0,0,0,0,1,1,1,1`. **The writer would have published a prediction its own GPU contradicts.**
It is now computed from `A306_FRAGCOORD_V_DIV` (512), the number `c2.y` must equal, and the `two_layers`
control pins it.

The fixtures caught both, before any flash. Neither was found by reading the code.

### What this boot does not ask

Not the varying (parked, §7.175). Not the descriptor (closed, §7.176-181). Not the client's frame: §7.183
showed the client's draw is dropped in userland and that the band's rectangle covers the rows it samples,
which makes a surface read a **destructive** read. The subject is page C again, because page C is the only
texture whose content this driver can predict to the dword, and the question here is about the **coordinate**.

### The instrument, and how it was proven before the flash

`tools/b635-run.sh` emits one `VERDICT:` per log from twenty possible tokens, and
`tools/b635-fixtures.py` builds one synthetic log per token. `verdict-exclusive.sh --cover` reports **20
fixtures, 20 distinct verdicts, PASS**; the two positive controls (`mid_tie`, `two_layers`) are proven
separately with exclusivity only, because by construction they reach the same verdict as a good boot.

Three defects were found this way and fixed before the flash:

1. the sed that parses the RAMP line emits **seven** fields (it captures the `x=0` column too) and the first
   mapping used six, shifting every value by one — every fixture refused with `ramp_mismatch`, including the
   good one;
2. `h2d()` was fed the `0x` prefix and `index("0123456789abcdef","x")` returns 0, making every value negative
   so no row could ever match;
3. `coord` appears twice in the RBRC line and a greedy match took the *explanation* (`coord 0 means …`) as the
   value, printing `coord 0` on a correct boot.

The b634 capture is refused as `wrong_image`, which is the other half of proving the harness.

### The verdicts, and what each would mean

| verdict | what it says | what it does **not** say |
|---|---|---|
| `ramp_sampled` | the texture is scaled by the fragment coordinate with no varying declared | that the client's quad works — `drawIndexedPrimitives` is still a stub |
| `flat` | one dword everywhere: the coordinate is not reachable this way | nothing about COORD_MASK, which is witnessed separately |
| `no_x_ramp` | `r0.y` reached the sampler and `r0.x` did not | nothing about the coordinate machinery as a whole |
| `no_y_ramp` | the texture is swept along x only; `v` never leaves texel row 0 | nothing about `u` |
| `mixed` | the ramp is not the identity | — the bad rows say whether it is a whole-texel-row shift (origin) or a race |
| `enable_absent` | COORD_MASK did not reach the ring | nothing downstream is readable |
| `ramp_truncated` | the console ate the prediction | a refusal about the instrument, not the GPU |
| `band_painted_nothing` | every parsed row is zero | **not** "the coordinate is unreachable" |

That last row is the distinction the project keeps paying for: **no colour is not a wrong colour.**

### If `ramp_sampled` comes back

M6.3 is unblocked without M6.1. The client's quad needs a per-fragment UV and it can have one — `r0.xy * c2`
with `c2 = (1/w, 1/h)` of whatever it draws into — and the next rung is the client's quad's own program, not
the linkage. The remaining gap is the one §7.183 found: `drawIndexedPrimitives:` is a log-only stub in the
shim, so there is still no quad to shade. **This boot removes the UV as a reason it could not work.**

## §7.186 — b635 result: the boot did not run the program it named

Flashed, one session, 240 s, **775,589 B, PANIC 0**, ten band draws, all forty dumped rows
non-sentinel. The runner's first verdict was `ramp_truncated`, **and that refusal was itself the
first finding: it was false.** The real verdict is `program_absent`.

### The false refusal, and the trap behind it

The RAMP line measured **413 characters**. It is 159. IOLog truncates at 255 (measured again in this
capture), and **a truncated record fuses the NEXT record onto the same line with no newline**. b634's
`SURF` line is exactly 255 chars, so `grep` returned:

    …predict by CPU read: (u 0.40 -> texel 496,883) 0x00000000, (0.62 -> 770,1368) 0x00000000, (0.85 -> 10OP2 GPU8916 F4b-2b: b635 RAMP 1242x512 …

Two records, one line. Every number the runner needed was present and parsed correctly; only the
length check disagreed. **A line-oriented parse is unsafe on a console that truncates**, because
truncation does not just lose the tail of one record — it corrupts the *anchor* of the next. The
runner now greps `-o` from its own token and adds the 22-character prefix back.

This is the same family as §7.185's own lesson, one level up: the check could not tell "the value is
wrong" from "the value is on a line with something else".

### THE FINDING: `gOP2BandProg` never reaches the band's draw

`b635 BAND … prog ca_uber_fragment_lp0_cp0_fo4 op 0x10080000 0x40c00004` is a **table lookup** —
`kOp2FsProgs[gOP2BandProg].prog` — not a readback. What the GPU executed is the FS page's content,
and the log states it directly:

    b552 FS PROG name 1 [ca_uber_fragment_lp0_cp0_fo1] instr0 00000000 20244004

**`fo1`, not `fo4`.** The reason is structural, not a bug in the selection: `gOP2BandProg` has
exactly four consumers — the three print sites (`:24661`, `:24745`, `:24757`) and `stateProbe()`'s
memcpy (`:8558`). **`op2_gpu8916_draw_band` writes no FS page at all.** Its entire body calls
`draw_begin`, `draw_waited`, `drawPrepare`, `op2_b582_arm_const`, `op2_surface_copy`, `draw_end` —
enumerated from the source, not assumed.

**Why b632 and b633 could not have caught this.** They set `gOP2BandProg = 1`, and `gOP2FsProg`
defaults to 2 but is set to **1** by `op2_c3_fs_select()` from the name QuartzCore submits. So the
override and the default were the same program: the mechanism was a **no-op by construction** and had
never been exercised. b635 is the first boot to set a different value, and the first that could
observe the override doing nothing.

### The forty rows, explained exactly, with no residual

The rows are not a mystery and not a ramp. `fo1` is `kIr3SamTex`: `mov r1.x, c0.x` / `mov r1.y, c0.y`
/ `sam`. `drawPrepare()` writes `c[0] = c[1] = uv`, and `uv` is selected by **`gOP2TexSurfPhys != 0`**
(`:7503`) — not by `surfOk`. `A306_BAND_SUBJECT_SURF` was 0, so the *descriptor* fell back to page C
while the *constants* still took `kOp2TexUVSurf` = 0.40 / 0.62 / 0.85.

So every fragment sampled page C at **u = v = probe**:

| probe | u = v | texel_x = ⌊u·64⌋ | texel_y = ⌊u·4⌋ | dword | observed |
|---|---|---|---|---|---|
| 1 | 0.40 | 25.6 → 25 | 1.6 → 1 | `0xff800119` | `0xff800119` |
| 2 | 0.62 | 39.68 → 39 | 2.48 → 2 | `0xff800227` | `0xff800227` |
| 3 | 0.85 | 54.4 → 54 | 3.4 → 3 | `0xff800336` | `0xff800336` |

**Six numbers, six exact.** Ten draws, three probes cycling, five samples each: the observed dword is
a function of the probe alone, identical at x = 0, 621, 1241 and at every row of the draw. That is
`fo1` with a constant UV, to the texel.

A second, smaller defect rides on this: **the descriptor gate and the constant gate disagree.**
`surfOk` tests `A306_BAND_SUBJECT_SURF && …`; the UV selector tests `gOP2TexSurfPhys != 0`. A boot
that means "measure page C" therefore still gets the *surface's* probe UVs. It was invisible until
this boot turned the switch off.

### The two witnesses that did not do their jobs

**`RBRC` printed the wrong stream.** `0x0000c020` → `BIN_WIDTH` 2 → the stream was **64–95 wide**, and
the record immediately after it reads `at w=57`. The band is 1242 wide, so its value is `0xc260`
(bin 38). The witness fired on a non-band stream that happens to pass through the same builder after
`gOP2BandProg` was set. **It proves the OR reaches the ring; it does not prove it for the band.**
`coord 3` is therefore real but not attributable to the draw under test.

**`COORD_MASK` was set for nothing.** No program that reads `r0.xy` executed, so the enable was
inert this boot. The value is not evidence of anything downstream.

### The panel, as an independent witness

The screen showed **two flat colour bands** — coral above, magenta below — and nothing else. That is
the two layer submissions, one colour each, with no gradient inside either band. The panel's job in
this series is to witness **presence and extent, not level** (§7.596-602), so this is corroboration
of *flatness*, not of the dword values — and it is the qualitative fact that matters here: a ramp
would have been visible as a gradient, and there is none.

### What this boot does NOT say

**It says nothing about the fragment coordinate.** `COORD_MASK` reached the ring; no shader that
consumes the coordinate ran. "The coordinate is unreachable" would be exactly the inference-from-an-
absence this project has paid for repeatedly. The question is still open, and it is still worth one
boot — but not this one, because the instrument was never connected.

### The next rung

Make the band's draw **write the program it names**. The rule already on record applies: *a writer
that must exist should be made to write what the caller asked for, not deleted.* `draw_band` should
copy `kOp2FsProgs[gOP2BandProg].prog` into the same FS page the existing path uses, immediately
before its submit, and clear the override on both exit paths as it already does for the tag and the
varying.

**The precondition for the next verdict must be a readback of the page, not the name.** A boot that
prints `prog fo4` and a boot that *runs* `fo4` are different events, and this boot is the proof. The
runner now refuses with `program_absent` when the `FS PROG … instr0` dwords disagree with the BAND
line's `op` dwords, and the fixture for it carries the **full correct ramp** — so if the precondition
were ever removed, that fixture would read as a PASS on a boot that never ran the shader.

Instrument state: **21 fixtures, 21 distinct verdicts, `--cover` PASS**; two positive controls
(`mid_tie`, `two_layers`) pass with exclusivity only; the b634 capture is refused as `wrong_image`.

## §7.187 — b636 pre-registration: the band writes the program it names

§7.186 established that b635's entire change was inert: naming a program does not run it, because
`op2_gpu8916_draw_band` writes no FS page. This is the boot that makes the name true, and it is the
same fragment-coordinate question b635 was supposed to ask.

### The change — one writer, called three times

A new static helper `op2_band_fs_prog(idx, first)` does exactly what the one-shot sampler install at
`:4945` does, in the same order:

    memcpy(gOP2ShaderFsVirt, kOp2FsProgs[idx].prog, A306_INSTRLEN * 8U)
    op2_flush_dcache(...)
    gOP2FsCacheInv = true;  gOP2FsRewrite = true;  gOP2FsFlipPending = true;
    first[0..1] = the two dwords read back from that same page

`draw_band` calls it with `gOP2BandProg` **immediately before `drawSurface()`**, then reads the page
back and prints it once. After the draw — on both exit paths — it calls it again with `gOP2FsProg`, so
the declared program is back in the page before `draw_end()`.

**No address moves.** The page stays where it has always been; only its contents change. A new
address would make this boot differ from b635 in two ways, and neither would be attributable.

**The restore is not tidiness.** The band's write is one draw long, like the tag, the alpha, the
scissor, the varying and the texture state. Leaving `fo4` in the page would change every draw *after*
the band — the sweep samples `c0.xy`, and `fo4` ignores it — so a boot that fixed the band's shader
and broke the sweep's would be a worse trade than the one being fixed.

### The precondition, and why it is a readback and not a name

    b636 PAGE 0x91b4a000 prog 4 first 0x10080000 0x40c00004

Those two dwords must equal the BAND line's `op` dwords. If they are `00000000 20244004` (fo1's), the
write did not land, and **every row below was shaded by the old program**. The runner refuses with
`program_absent` on that, and on a *missing* PAGE line as well — absence must not read as success,
because that is precisely the reading b635 produced.

The readback proves the write landed in the page the bind names. It **cannot** prove the GPU executed
it. The colours do that. The two are deliberately separate witnesses.

### The prediction — unchanged, and on record from §7.185

The program is still `fo4`, `c2` is still `(1/1242, 1/512)`, and the subject is still page C, so the
prediction does not move:

| rows | left | mid | right |
|---|---|---|---|
| 0, 64 | `0xff800000` | `0xff800020` | `0xff80003f` |
| 128, 192 | `0xff800100` | `0xff800120` | `0xff80013f` |
| 256, 320 | `0xff800200` | `0xff800220` | `0xff80023f` |
| 384, 448 | `0xff800300` | `0xff800320` | `0xff80033f` |

`x = 621` lands exactly on the 31/32 texel boundary, so `0x..1f` is admissible there and is not a
defect. The outer two columns are 0.026 and 0.974 texel units from any boundary; **they** are the
criterion.

### The outcomes, and what each one finally settles

| verdict | meaning |
|---|---|
| `ramp_sampled` | **The fragment coordinate is reachable without a varying.** M6.3 unblocks without M6.1; the remaining gap is the shim's `drawIndexedPrimitives` stub, not the UV. |
| `flat` | One dword per draw *with the program proven to have run*. The coordinate is not reachable this way, the varying really is the only route, and binning becomes the next rung. |
| `no_x_ramp` / `no_y_ramp` | One axis arrives and the other does not — a register or a component, not the mechanism. |
| `mixed` | The bad rows say whether it is a whole-texel-row shift (origin) or a race. |
| `program_absent` | The write did not land. A refusal about the instrument, and *not* a null about the coordinate. |

`flat` is the outcome that changes the project's plan, and it is only readable **because** the
precondition separates it from `program_absent`. That separation is the whole value of this boot.

### Instrument state

`tools/b636-run.sh`: 21 verdicts, `verdict-exclusive.sh --cover` reports **21 fixtures, 21 distinct
verdicts, PASS**; the two positive controls (`mid_tie`, `two_layers`) pass with exclusivity only; the
b635 capture is refused as `wrong_image`; `PREFLIGHT_ONLY=1` passes on `8e200a67…` without touching
the device. The preflight also requires **b635's marker to be GONE**, which is the stale-package
discriminator this build can finally use.

## §7.188 — b636 result: the write landed, and three faults stand between it and an answer

Flashed, 240 s, 849,427 B, PANIC 0. **b635's defect is fixed** and two of the three faults below are mine.

### What worked

    b636 PAGE 0x91b82000 prog 4 first 0x10080000 0x40c00004
    b558 FLIP BIND at arm draw 120: OBJ_START 0x91b82000, 101 dwords, fences 4/4

The named program is now **written** into the page the bind declares, read back from it, and the
re-arm bound exactly that page. Naming is running. That part of §7.186's next rung is done.

### Fault 1 (mine): the restore wrote an index, not the page's contents

    b636 RESTORE prog 2 first 0x3e800000 0x20444000

`kOp2FsProgs[2]` is `fo2` = `kIr3MovQuarter` (0x40404040). I restored `gOP2FsProg` on the assumption
that it names the page's contents. **It does not.** The page was bound from the *name* the shim
passed — `b552 DEFERRED BIND … prog 1 [ca_uber_fragment_lp0_cp0_fo1]` — while `gOP2FsProg` is still
its default **2**. So after every band draw the page holds `fo2`, and every later draw runs it.

This is the exact poisoning the restore was added to prevent, caused by restoring a *belief* instead
of a *state*. **The fix is to save the page's own ten dwords before overwriting and write those back**
— 40 bytes of the real thing, not an index into a table of what it ought to be.

### Fault 2 (mine): the verdict is false, on a witness §7.186 already condemned

`enable_absent` fired on `RBRC 0x0000c020` → `bin 2` → a 64-wide stream, while the band is 1242
(`0xc260`). §7.186 recorded, one section earlier, that this witness fires on the sweep's box and not
on the band — and this runner then used it as a precondition anyway. **The band's own RBRC has never
been seen.** A witness proven unattributable must be removed from the criterion or made attributable;
recording the fact and then relying on it is worse than never having measured it.

### Fault 3: the boot was not stable

Three distinct page-C allocations (`0x91b70000`, `0x91b93000`, `0x91b82000`) and three identity
markers mean the device booted **three times** in 240 s. Ten console sessions. `abort()` appears 124
times — the rising `lsd`/`logd` rate on the open list, which was 71 at b602. The 32 rows are
therefore a sample across an unstable boot, and the warm-reset pattern is now 4 instances.

### What the rows say — and why they are not an answer

They are **not the predicted ramp**. `first 0xff800200` at (0,0) is page C texel **(0,2)** where the
prediction is (0,0), and `0xff800240` appears, which is texel x = **64** — one past a 64-wide page,
i.e. a read into pitch padding. `ty` is **2 in every sampled row**, which reads as `v` constant in
[0.5, 0.75), i.e. `r0.y` ≈ 256–384 at every row: the signature of `r0` holding a per-draw value rather
than the fragment position.

That is *consistent with* "the coordinate is not placed". It is **not** that finding, because:

* the page was being overwritten with `fo2` between draws (fault 1);
* the rows span three boots (fault 3);
* and the texel does change with x, so this is not the clean one-dword `flat` either.

**No conclusion about the fragment coordinate is warranted from this boot.** The instrument was
connected for the first time and immediately reported three of its own faults; the honest reading is
"unreadable", not "unreachable" and not "reachable".

### The next rung, precisely

1. **Save and restore the page's own dwords** (10 dwords, 40 bytes) instead of `gOP2FsProg`. The
   restore must reproduce what was there, not what the driver believes should be there.
2. **Make the enable witness attributable**: print `RBRC` on the band's own stream, keyed on the band's
   width (`bin == 38`), or drop it from the criterion and let the colours carry the enable.
3. Then, and only then, the ramp question is askable — in a boot that is not rebooting.

---

## §7.189 — b637 pre-registration: the restore reproduces a state, and the witness must name the band

Image `7c4be9ebc3880ea2e18a5e25b28f529ad53f3de7d77aa788001df5536e82e1ba`. Marker
`b637 M6.3c STATERESTORE`. One measurement, two instrument repairs, nothing else changed: no call
added, no call removed, one new table entry, three new print sites.

### What this boot changes

**(1) The restore saves the page, not a belief.** `op2_band_fs_save(prev)` memcpy's the page's ten
dwords before the band overwrites them; `op2_band_fs_put(prev, NULL)` writes those forty bytes back
after the draw. §7.188 fault 1 was restoring `kOp2FsProgs[gOP2FsProg]` — an index into a table of
what the page *ought* to hold — when the page is bound from the **name the shim passed**
(`b552 DEFERRED BIND … prog 1 [ca_uber_fragment_lp0_cp0_fo1]`), and `gOP2FsProg` is still its
default 2. Restoring an index replaced `fo1` with `fo2` and poisoned every later draw. **A restore
that reproduces a state cannot be wrong about which program is bound.**

**(2) The enable witness is attributable or it is silent.** `RBRC` now prints only when
`(rbrc >> 4) & 0xff == (gOP2M3BandW >> 5) & 0xff` — the stream's own width field equals the band's.
The band is 1242 wide → `0xc260` → `bin 38`. §7.186 had already recorded that the old witness fired
on the sweep's box (`0xc020`, `bin 2`, 64 wide) and this runner used it anyway; that was §7.188
fault 2. Anything else prints as `RBRCOTHER`, named as a mismatch, so a boot whose band stream never
arrives can still say **which** stream was seen instead. Only `RBRC` is evidence.

**(3) The restore prints both sides.** `b637 RESTORE first 0x… 0x… saved 0x… 0x…` puts the pre and
post dwords in the log so the comparison happens in the capture rather than in the reader's
assumption. It is reported, not a refusal: the restore runs *after* the draw, so a failed restore
cannot invalidate this boot's rows — it poisons the next one.

### The prediction, stated before the flash

Page C is 64×4 RGBA8 at pitch 5120, texel `(x,y) = 0xff80yyxx`. `kIr3FragCoordTex` is
`10080000 40c00004` = `mul.f32 r1.x, r0.x, c2.x`; `c2 = (1/1242, 1/512)`. The sampler takes UV from
`r0.xy`, so with `COORD_MASK` on, `r0` is the fragment position and

    texel_x = floor(x * 64 / 1242)    x = 0 → 0, x = 621 → 32, x = 1241 → 63
    texel_y = floor(r * 4 / 512)      r = 0,64,128,192,256,320,384,448 → 0,0,1,1,2,2,3,3
    dword   = 0xff800000 | ty << 8 | tx

Both band submissions start at row 0, so the viewport-relative y **is** the absolute row and one
formula covers the 512-row and the 256-row layer. The driver prints this itself in the `b635 RAMP`
line; the runner computes it independently and **refuses if the two disagree** (`ramp_mismatch`) —
a criterion whose expected value is derived in two places must be shown to agree, not assumed to.

### Pre-registered verdicts

| verdict | precondition | what it would mean |
|---|---|---|
| `no_capture` / `wrong_image` / `panicked` | — | the boot said nothing about the image |
| `still_declaring` | a band line prints `var 1` | the pipe is wedged; no subject |
| `wrong_program` | `b634 BAND` present, or the BAND op is not `10080000 40c00004` | the coordinate program did not run |
| `no_descriptor` | no `DESCPAGEC` | the subject is unwitnessed; a wrong texture looks like a wrong coordinate |
| `no_ramp` | no `RAMP` line | a pass would be the runner agreeing with itself |
| `program_absent` | `b637 PAGE` ≠ BAND op, **or** no PAGE line | **the write did not land** — every row is the old program (b635's reading) |
| `ramp_truncated` | RAMP ≥ 255 chars | the console ate the prediction |
| `no_enable` | no `b637 RBRC` | COORD_MASK never witnessed; flat is ambiguous |
| `enable_absent` | RBRC ≠ `0x0000c260` | the OR was not applied, or another writer of `0x20c1` ran after this one |
| `ramp_mismatch` | driver and runner disagree | one of the two derivations is wrong |
| `no_band` / `no_row` / `unattributable` / `band_painted_nothing` | — | nothing was shaded, or nothing parsed |
| `flat` | all painted rows one triple | **the coordinate is not reachable this way; M6.1 cannot stay parked** |
| `no_x_ramp` / `no_y_ramp` | one axis alive | a field-level finding, not a null |
| `mixed` | some rows wrong | off-by-a-texel-row ⇒ origin/divisor (tile-relative); unpredictable ⇒ a race |
| `ramp_sampled` | every painted row matches | **M6.3 is unblocked without M6.1** |

`program_absent` is the one that must never be read as a finding. It is the exact reading b635
produced — and b635's rows were then explained **6/6 with zero residual** as `fo1` plus `c0.xy`
(`0xff800119` / `0xff800227` / `0xff800336`, one dword per draw). A shader that never ran produces a
perfectly self-consistent wrong answer.

### The instrument, proven before the flash

    fixtures 21, distinct verdicts 21
    RESULT: PASS -- one verdict per log, and every outcome reachable.
    controls mid_tie, two_layers -> ramp_sampled (both PASS; exclusivity only)
    PREFLIGHT_ONLY=1 -> sha256 is b637's; PAGE + RESTORE + RBRC + RBRCOTHER in;
                        b636's marker GONE; op2gt=1 metal=2 cpus=2 op2_gpu=2047
    RESLICE=1 TAG=b636 -> VERDICT: wrong_image

The `program_absent` fixture carries the **full correct ramp** alongside a page that holds another
program, so deleting the precondition would turn a never-ran shader into a PASS. The last line is
the one that matters most: the b636 capture is refused by the b637 runner, which is what makes
"b637 booted" a claim the image can support rather than one the operator asserts.

### What would make it unreadable again

The three-boot instability (§7.188 fault 3) is **not fixed** and this boot does not address it. If
the log carries more than one identity marker or more than one page-C allocation, the rows span more
than one boot and the ramp comparison has no single subject — whatever the numbers say. The
discriminator is `grep -ac 'b637 M6.3c STATERESTORE'` = 1.


---

## §7.190 — b637 result: the instrument is green, and page C is sampled from three texels

Flashed, 240 s, 892,325 B, **PANIC 0, one console session**. The three-boot instability of §7.188 did
not recur: **one identity marker, one page-C allocation.** Every repair from §7.189 held.

### The instrument, all green

    b637 PAGE 0x91b80000 prog 4 first 0x10080000 0x40c00004 prev 0x00000000 0x20244004
    b637 RESTORE first 0x00000000 0x20244004 saved 0x00000000 0x20244004
    b637 RBRC 0x0000c260 bin 38 coord 3 w 1242
    b637 RBRCOTHER 0x0000c020 bin 2 w 64
    b634 DESCPAGEC page C 0x91b93000 64x4 RGBA8 pitch 5120

* The band **runs the program it names**: the page readback is the BAND line's own op dwords.
* The restore **reproduces the state**: `first` and `saved` are identical. §7.188 fault 1 is closed —
  the page held what it held before the write, so no later draw was poisoned.
* COORD_MASK reached **the band's own stream**, matched on its width (`0xc260`, bin 38, coord 3).
  The 64-wide stream is now reported as `RBRCOTHER` and named a mismatch — §7.188 fault 2 is closed,
  and the witness that lied in b636 can no longer lie.
* The band painted its full extent: `written x 0..1241 y 0..511 (1242x512)`.

### The verdict

**`mixed`**, exactly as pre-registered. 0 of 56 painted rows match the ramp.

### What the rows actually contain

The folded texel set is the useful summary, and it is much sharper than "mixed":

    TEXELS SAMPLED : 168 samples -> 120 exact + 48 byte-cleared, 0 unclassifiable
                     set(tx,ty): (0,2) (16,2) (64,2) (16,0) (64,0)

Against a prediction of 12 texels — `tx ∈ {0,32,63}` at `ty ∈ {0,1,2,3}` — the GPU sampled **five**,
and the two that matter are absent:

* **`tx = 32` never appears.** The middle column lands on 16 (its half) and 64 (one past the last of
  a 64-wide page) instead.
* **`ty ∈ {1,3}` never appear.** Only rows 0 and 2 of a 4-row page.

The full-band histogram says the same thing at 635,904 pixels rather than 168 samples:

    b590 written x 0..1241 y 0..511 (1242x512) -- ours 0 zero 0 other 635904 untouched 0
    b590 other first ff800200/60615 ff800210/159453 ff000010/40022 ff800240/109395

Four values, 58 % of the band, all of them page-C texels from row 2 with `tx ∈ {0,16,64}`. **A ramp
over 64 columns and 4 rows cannot produce four values.** Whatever `r0.xy` holds, multiplying it by
`c2` is not sweeping page C.

### The `mixed` message's two causes are both refuted by this capture

The pre-registered text offered two explanations. Neither survives the data, and saying so is the
result:

* **"suspect a race"** — refuted. Six of the seven readouts are **byte-identical**, and the surface's
  non-zero count is `212 -> 9984` on the first band and `delta 0` on every band after. A race does
  not repeat to the dword.
* **"off by a whole texel row"** — refuted. An origin or divisor error shifts a ramp; it cannot
  collapse 256 reachable texels to five. And `c2` is verified rather than assumed:
  `0x3a5310e7` = 1/1242 and `0x3b000000` = 2^-9 = 1/512, which is what `A306_FRAGCOORD_V_DIV`
  says it must be.

### The trap I nearly walked into

`b590`'s `ours` / `zero` / `other` buckets are **the b623 varying criterion (`R == 0x40`), not the
ramp.** `ours 0` on all 635,904 pixels means "no pixel carries R 0x40" — it is a statement about the
parked M6.1 experiment and says nothing about the fragment coordinate. Reading it as a ramp finding
would have been b635's mistake exactly: a line that is arithmetically self-consistent and answers a
different question. **A bucket named `ours` is not a bucket named `ramp`.**

### Three instrument defects, all mine, all host-side

1. **`A_OK` read `yok`.** `s/.*ok=\([0-9]*\).*/\1/p` is greedy and `yok=` ends in `ok=`, so the
   runner printed **"RAMP MATCH: 7 of 56"** on a boot whose true count was **0 of 56**. The verdict
   survived only because `A_OK` is used in prose and not in a branch — luck, not design. Fixed by
   keying the extraction on the whole token, plus an `ok + bad == painted` assertion that exits
   before any verdict (it cannot fire from a log, so it is an instrument refusal and not a verdict
   no fixture could cover).
2. **`TAG="${1:-b635}"` silently ignored an exported `TAG`.** `RESLICE=1 TAG=b636 ./run.sh` read
   `/tmp/b635-live.log` and reported confidently on a boot that was not the one named. The verdict
   happened to be right; the attribution was wrong. **An instrument that reads the wrong file and
   answers confidently is the worst kind.**
3. **The `flat` branch requires `ntriple == 1`.** The signature of "no sweep" here is 4–5 values
   differing by one cleared byte, so `ntriple` was 11 and `flat` could not fire on a boot that is
   flat in substance. **A criterion that only recognises an outcome when the corruption is absent
   cannot recognise it when the corruption is present.** A `TEXELS SAMPLED` witness is now computed
   and reported — and it changes no branch, because a criterion amended after seeing the numbers, to
   flip the verdict those numbers produced, is not a criterion. The corrected criterion belongs in
   b638, written before b638 boots.

### And the console is now measurably unsafe

One record is **byte-interleaved** with another rather than truncated: `...over the paneEuRf_BeE` /
`codeP02x 1B:`. Two CPUs wrote the UART concurrently. The same window captures why — `logd` takes
SIGTRAP (sig 5) at a USER_BREAKPOINT and exits, and `lsd` is respawned into SIGSEGV (sig 11) under
four different PIDs. This boot: 8 `logd` SIGDELIV, 10 `logd` PROC_EXIT, 22 USER_BREAKPOINT, PANIC 0.

That is the open abort-rate item with its mechanism attached, and it is also a threat to every
token-anchored parse in this project: truncation loses a tail, **interleaving corrupts the middle**,
where a `grep -o` token can match a mangled record. The 56 row lines parsed consistently, so this
capture is clean — but the hazard is now on record.

### The next rung: stop inferring the coordinate, read it

Every round so far has inferred `r0` from which texel came back. That inference now has five
answers where it should have twelve, and no further texture experiment can say whether the fault is
in `r0` or in what the sampler does with it.

**b638 should write the coordinate to the colour.** A fifth program:

    mul.f32 r1.x, r0.x, c3.x    ; c3.x = 1/5  -> R = x/5, 0..248 over 1242
    mul.f32 r1.y, r0.y, c3.y    ; c3.y = 1/5  -> G = y/5, 0..102 over 512
    mov.f32 r0.xy, r1.xy        ; the colour IS the coordinate
    ...                         ; B, A fixed so the dword is identifiable
    end

Then a readback at a known `(row, col)` prints what the GPU thinks `x` and `y` are, to ±5 px,
instead of a texel index that four separate faults can also produce. `c2` stays untouched, so the
ramp program is not disturbed.

The cheaper first move, if a boot is dear: **double `c2.x` and change nothing else.** If `tx` doubles
the multiply works and the input is wrong; if `tx` does not move, `c2` is not reaching the shader.
That is a bisect by VALUE, which is the rule this project already paid for.

---

## §7.191 — b638 result: one texel, and the constant index is offset by eight

Flashed, 240 s, 1,522,759 B, PANIC 0, two sessions. The instrument stayed green (page readback =
the BAND's op dwords, restore reproduced, `RBRC 0xc260` bin 38 coord 3, page C 64x4 pitch 5120), and
the band's 17 binds all used the page that holds the fragcoord program (`OBJ_START 0x91b3e000`,
`b637 PAGE 0x91b3e000 prog 4 first 0x10080000 0x40c00004`).

    TEXELS SAMPLED : 192 samples -> 136 exact + 56 byte-cleared, 1 distinct texel
                     set(tx,ty): (0,0)

**Every one of 192 samples, across both layers and eight readouts, is texel (0,0).**

### My premise for this boot was wrong, and the reference says so

I built b638 on the reading that the program's second dword `0x40C00004` carried a **constant index
4**, i.e. `c0.x`. That is wrong: `ir3-cat2.xml` `#instruction-cat2-2src` fixes **SRC1 = bits 0:15,
SRC2 = bits 16:31**, and the low byte of the *second* dword is **DST** (`reg<<2|comp` → `0x04` is
`r1.x`). So `0x10080000 0x40C00004` is `mul.f32 r1.x, r0.x, <SRC2 0x1008>` and `0x1008` **is** a
constant operand, as its comment always said. `ir3-cat3.xml` is absent from the vendored set, but
cat2 carries the same 2src layout and the program is cat2.

**A comment and a field can disagree in either direction.** I trusted the field and distrusted the
comment; the reference said the comment was right.

### The boot is still decisive, because the two scales disagree

The change I actually made was to `kFsConst[0..1]`, and the sampled texel moved with it:

| boot | `kFsConst[0..1]` | texel | ⇒ u, v |
|---|---|---|---|
| b637 | (0.25, 0.5) | (16, 2) | u ∈ [0.250, 0.266), v ∈ [0.500, 0.750) |
| b638 | (1/1242, 1/512) | (0, 0) | u < 1/64, v < 1/4 |

**The operand does not read `kFsConst[8..9]`.** If it did, both boots would be identical — the two
dwords are the same in both. It tracks `kFsConst[0..1]`. Solving both for `r0` under
`u = r0.x · K.x`:

    b637 -> r0.x in [1.000, 1.062)   r0.y in [1.000, 1.500)
    b638 -> r0.x in [0.000, 19.406)  r0.y in [0.000, 128.0)
    INTERSECTION: r0 = (1.0, 1.0 .. 1.5)

**`r0` is (1,1). It is not the fragment position, and it is the same constant in both boots.**

### What this establishes

**The UV is a per-draw constant, not a per-fragment value.** Whether that constant is
`r0 · K` with `r0 = (1,1)` or `K` alone, the fragment position does not enter it — two boots with
two different scales both produce exactly one texel. So COORD_MASK's `coord 3` (witnessed on the
band's own ring stream in both boots) is **not** putting the coordinate into `r0`.

That is the answer to §7.186's question as asked: **a per-fragment UV cannot be had from the
fragment coordinate this way, because the coordinate is not in `r0`.** It is not the `flat` verdict —
that verdict still cannot fire (§7.190's `ntriple == 1` defect, unfixed by design) — but it is the
same finding, and it now rests on a solved number rather than a set of values.

### And it explains b635 retroactively

b635's 40 rows were explained **6/6 with zero residual** as `fo1` + `c0.xy`. `fo1` is `kIr3SamTex`,
whose UV is `mov r1.x, c0.x` — literally the constant. With `r0 = (1,1)` the fragcoord program's UV
is the constant too. **Both programs sample one texel per draw; the only difference is which constant
they read.** b635 and b637/b638 were never measuring different things.

---

## §7.192 — b639 pre-registration: name the index the table actually uses

Image `60595016f299c2c6f5b7911c3f930722267bf0efe19f75fe96223b3a984edd5f`. Marker
`b639 M6.3e IDX16`. One change: **the operand's constant index, `0x1008`/`0x1009` → `0x1010`/`0x1011`**
(16/17), and `kFsConst[0..1]` restored to (0.25, 0.5) so the probe UV is what its own comment says.

    mul.f32 r1.x, r0.x, <index 16>    0x10100000 0x40C00004
    mul.f32 r1.y, r0.y, <index 17>    0x10110001 0x40C00005

`SRC1` (0x0000/0x0001 = r0.x/r0.y) and `DST` (0x04/0x05 = r1.x/r1.y) are untouched.

### Three outcomes, all distinguishable

| what the GPU does | texel set | reading |
|---|---|---|
| index 16 reaches `kFsConst[8..9]` = (1/1242, 1/512), and `r0 = (1,1)` | **(0,0) only** | the offset is measured and `r0` is a constant — the coordinate is not in `r0`, and the fragment-coordinate route is closed |
| index 16 is not honoured, and `kFsConst[0..1]` = (0.25, 0.5) is still read | **(16,2)** as in b637 | the operand field is narrower than 5 bits, and the route stays open |
| `r0` really does carry the coordinate and only the offset was wrong | **the ramp**: tx 0/32/63, ty 00112233 | **M6.3 unblocks without M6.1** |

The first and second are the two that matter, and they differ in the texel — which is exactly why
`kFsConst[0..1]` is restored rather than left at 1/1242: with 1/1242 in both slots the first two
outcomes would both print (0,0) and the boot would answer nothing.

### Instrument

Unchanged from b637/b638: same 21 verdicts, `--cover` 21/21 PASS, same criterion and same RAMP
prediction (the driver's prediction does not change — only the shader's ability to satisfy it).
Preflight: sha256 is b639's, `IDX16` in, `b638 C0SCALE` GONE, `op2gt=1` `cpus=2` `metal=2`
`op2_gpu=2047`.

**Not flashed: the device left fastboot during the build.** Image built, packaged and verified in
both directions; waiting for the power cycle.

---

## §7.193 — b639 result: the operand cannot name c2, and the verdict was my own defect

Flashed, 240 s, 2,054,129 B, PANIC 0, **three sessions** (b637 had one, b638 two — the instability is
variable, not fixed). Instrument green: page readback `10100000 40c00004`, restore reproduced,
`RBRC 0xc260` bin 38 coord 3, `b634 BAND` zero.

    TEXELS SAMPLED : 96 samples -> 68 exact + 28 byte-cleared, 5 distinct texels
                     set(tx,ty): (16,0) (64,0) (0,2) (16,2) (64,2)

**That is b637's set, exactly** — same five texels, same order. b637 ran operand `0x1008`, b639 ran
`0x1010`, `kFsConst[0..1]` was (0.25, 0.5) in both, and **the output did not move by one texel.**

### The answer, and it is pre-registered outcome 2

> index 16 is not honoured, and `kFsConst[0..1]` is still read → **(16,2)** as in b637 → the operand
> field is narrower than 5 bits.

Confirmed. Combined with b638 — where changing `kFsConst[0..1]` **did** move the texel — the two
boots bracket the field:

| index used | expected if the field were 5 bits | observed |
|---|---|---|
| 8 (b637) | `kFsConst[8]` = 1/1242 → (0,0) | (16,2) = `kFsConst[0]` |
| 16 (b639) | `kFsConst[16]` — out of range | (16,2) = `kFsConst[0]` |

`8 & 7 = 0` and `16 & 7 = 0`. A 4-bit field would have given `8 & 15 = 8` and produced (0,0) in b637,
which it did not. **So the constant index field is 3 bits and spans `kFsConst[0..7]` — c0 and c1.
`c2` is not reachable from an FS instruction at all.**

That is a design-level finding, not a boot-level one: `kFsConst[8..9]` was created as "the fragment
coordinate's scale" and **no instruction can name it.** The driver's own per-draw writes are `c[2]`
(c0.z) and `c[4]` (c1.x) — both inside the reachable window — which is why they have always worked.

**So a scale for the fragcoord program must live in c0 or c1.** b638 put it in c0 and the multiply
did reach the sampler; the output was one texel because `r0` is (1,1). The constant was never the
blocker. `r0` is.

### And the verdict was false — the runner encoded a stale literal

`wrong_program` fired on `10100000 40c00004 != 10080000 40c00004`: the criterion carried **the
fragcoord program's bytes from the build it was written for**, so the build that changed exactly
that field was rejected. This is the b565 lesson — *an inherited check that rejects a correct image*
— living in a **verdict branch** instead of the preflight, where this project had already learned it.

Fixed: the expected program is now **the driver's own statement**, taken from the `b635 RAMP` line
(printed from the same `kOp2FsProgs[]` entry on the same boot), and a name disagreement between the
BAND and RAMP lines is a second way to reach `wrong_program`. A criterion may not remember a value
from a previous build.

Re-sliced the same capture: `mixed`, 0 of 32 rows. No re-flash for a criterion defect (b577/b578).

**b637's and b638's verdicts stand** — their op dwords were `10080000 40c00004`, which is what the
old literal demanded. Only b639 was affected.

### What b639 leaves open

`r0 = (1,1)` in three boots now (b637, b638, b639). The next question is why, and it has a cheap,
zero-risk answer: **read back `A3XX_HLSQ_CONTROL_1_REG` (0x2201)**. fd3 sets
`FRAGCOORDXYREGID(regid(0,0)) | FRAGCOORDZWREGID(regid(0,2))`; this driver has **never written that
register** and §7.186's reasoning rests on "its reset value is 0". If the reset value is not 0, the
coordinate is being placed in a register the shader does not read — which is exactly `r0 = (1,1)`.
A readback is not added draw code, so it does not carry the b603/b606/b607 panic risk.

## §7.194 — b640 was never a measurement, and the register was OURS all along

**The b640 result in the index has no evidence.** `3f3f0100` appears nowhere in the workspace except
`MEMORY.md`: there is no capture, no `b640-b1.img` (only `-b2`), and this document ended at §7.193.
A b2 image replays boot 1's ring, so with no b1 boot it had nothing to replay — flashing it produced
241 bytes of shim banner and a `wrong_image` verdict on a perfectly good image (see the runner defect
below). **b640 could not have produced a reading by that path.**

**And the number could not have been a reading anyway.** It is bit-identical to the driver's own
constant:

    #define A306_HLSQ1  ((1U << 8) | (63U << 16) | (63U << 24))     /* 0x3f3f0100 */

emitted into `0x2201` at **six** sites, all of the same form —
`op2_c3_type0(ring, w, A3XX_HLSQ_CONTROL_0_REG, v, 4)` with `v = {HLSQ0|HLSQ0_KICK, HLSQ1, HLSQ2,
HLSQ3}` — i.e. in the draw's own stream, four consecutive registers from `0x2200`. A readback of a
register we write on every draw can only return what we wrote. **This is the "a measurement of the
writer is not one of the reader" rule, arriving as an index entry rather than a log line.**

**So §7.186's premise was wrong for a reason that is ours.** It said "its reset value is 0 (= `r0`),
so nothing has to be programmed on that side". The driver *does* program it, to `63`:

    XYREGID 63 = regid(15,3) = r15.w
    ZWREGID 63 = regid(15,3) = r15.w

The FS reads `r0.xy` (`mul r1.x, r0.x, c2.x`). A coordinate written to `r15.w` is exactly the
`r0 = (1,1)` that b637, b638 and b639 all solved for, and exactly why the multiply reached the
sampler while every fragment read one texel.

**The index's b641 target was also wrong.** It recorded `0x00000100`, which sets only bit 8
(`VSSUPERTHREADENABLE`) and leaves both REGIDs at 63 — a boot that changes nothing, which the
pre-registration would then have read as "the coordinate is not produced at all". Per `a3xx.xml`
`FRAGCOORDXYREGID` is bits 16:23 and `FRAGCOORDZWREGID` bits 24:31, both `a3xx_regid` (`r*4 + c`),
and `fd3_program.c:242` passes `regid(0,0)` and `regid(0,2)`. The correct value is
`(rb & 0xFFFF) | 0x02000000` = **`0x02000100`**.

## §7.195 — b641: the register lands, and the coordinate still is not delivered

Built with two changes, both forced by the arithmetic above:

1. `A306_HLSQ1` → `0x02000100` (XYREGID 0 → `r0.xy`, ZWREGID 2 → `r0.zw`; low 16 bits preserved).
2. `kFsConst[0..1]` → `(1/1242, 1/512)` = `0x3a5310e7, 0x3b000000`. **Not optional:** b639 proved the
   constant-index field is 3 bits, so the program's operand `0x1010` wraps to index 0 and the UV
   scale *is* `c0.xy`. With `0.25/0.5` left in place and the real pixel coordinate in `r0`, the UV
   would reach 310 and clamp — a uniform texel that the runner would report as `flat`. A clamp and a
   constant `r0` are indistinguishable from the output alone.

Two-boot cycle, 1,126,178 B, 2 sessions, **PANIC 0** (2 cap resets). Every precondition witnessed:

| witness | value |
|---|---|
| `b640 HLSQ1` | `0x02000100 XY 0->r0.x ZW 2->r0.z` **LANDED**, every draw |
| `b637 RBRC` | `0x0000c260 bin 38 coord 3 w 1242` — the band's own stream, COORD_MASK X\|Y |
| `b637 PAGE` | `prog 4 first 0x10100000 0x40c00004`, agrees with `b635 BAND` |
| `b637 RESTORE` | `00000000 20244004` vs saved `00000000 20244004` — reproduced |

**Result: 56 of 56 rows painted, 1 distinct texel `(0,0)`, 0 of 56 rows matched the ramp.**

### The arithmetic, because the output alone does not say which constant `r0` holds

With the scale now `1/1242`:

    texel_x = floor(r0.x * 64 / 1242) = floor(r0.x / 19.406)

`texel_x = 0` at the **right** column (`x = 1241`) requires `r0.x < 19.406`. A delivered pixel
coordinate would be `1241` there and give `63`. The same holds on y: `floor(r0.y / 128) = 0` at row
448 requires `r0.y < 128` where a delivered coordinate would be `448` → texel 3. **So `r0` is small
and constant, and it is not the fragment position.**

### What that means

`HLSQ_CONTROL_1`'s `FRAGCOORD*REGID` placement is **necessary but not sufficient**. The register now
says "put the coordinate in `r0`", the enable is on the band's own stream, the program reads `r0` and
is proven written — and `r0` still does not carry it. The coordinate therefore has to be *produced*,
and the producer is the rasteriser/VPC IJ path, which this driver programs from the single block
guarded by `gOP2BandVar != 0` (§7.184). **M6.1 is back on the critical path**; the b635
pre-registration's second branch is the one that happened.

This is a negative with a complete witness chain, so it is a finding rather than a null: every
alternative — wrong program, unwritten page, absent enable, failed restore — is excluded by a line in
the same capture.

### Instrument defects found in the same session

- **The runner counted a cap reset as a panic.** The kernel prints `OP2 PANIC: "OP2: hard boot cap
  N s reached"` through the same prefix as a real panic, so `grep -c 'OP2 PANIC'` returned 2 on a boot
  whose every other line was green, and the verdict came back `panicked`. A criterion that fires on
  the normal path cannot distinguish success from failure. Fixed to exclude `hard boot cap`; the
  capture was **re-sliced, not re-flashed** (b577/b578), and the verdict became `flat`.
- **`CAPTURE_MIN=64` is too low.** A 241-byte shim banner passes it, so the `no_capture` branch never
  fired and the capture was attributed to the image as `wrong_image`. Empty-capture and
  wrong-image are different findings and the threshold has to be above a bare banner.

## §7.196 — b642: the complete mask lands, and the coordinate is still not delivered

fd3 sets **four** coord bits, not two. `fd3_emit.c:507` ORs `XCOORD | YCOORD | ZCOORD | WCOORD` when
the FS reads `gl_FragCoord`; b635 set only `X|Y` (`0xc000`) on the reasoning that "the program reads
`r0.xy` only". `COORD_MASK` is bits 14:17, so the complete value is **`0x3c000`** — and a partial mask
is a state no working driver ever writes.

b642 set it. One field, one register, by VALUE in a packet the stream already emits.

    RBRC on the ring     : 0003c260   (want 0003c260)
    COORD_MASK readback  : coord 3    (want 15)     <- the DRIVER's decode, not the register
    rows                 : 64  (all-sentinel: 0)
    TEXELS SAMPLED       : 192 samples -> 1 distinct texel, set(tx,ty):(0,0)
    RAMP MATCH           : 0 of 64 painted rows

**The register carries `0x0003c260`, i.e. mask `0xf`.** The "coord 3" beside it is a defect in this
driver's own print: it decoded `(rbrc >> 14) & 3U`, two bits of a four-bit field, so a complete mask
reported as a partial one. Fixed to `& 0xfU`. **A decode narrower than its field reports a partial
value as the whole one** — the packed-register rule, in a log line.

**Result: the band is still one texel.** Two of fd3's three `frag_coord` registers are now closed with
witnesses (HLSQ_CONTROL_1 in b641, RB_RENDER_CONTROL here). The third, `GRAS_CL_CLIP_CNTL.ZCOORD|WCOORD`
(bits 23/24, `fd3_emit.c:576`), is still clear — the band writes `0x003b0000` — but those bits name the
`z`/`w` components, which this program never reads, so they are a poor explanation for `r0.xy`.

### The ambiguity that now matters more than the third register

Every observation from b637 to b642 is equally consistent with **the FS executing a program whose UV is
`c0` exactly**. The fragcoord program is `mul r1.x, r0.x, c0.x`; with `r0 = (1,1)` that is `c0.x`, which
is bit-for-bit what `kIr3SamTex`'s `mov r1.x, c0.x` produces. So:

| boot | `c0.x` | observed texel |
|---|---|---|
| b637 | 0.25 | (16,2) |
| b638 | 1/1242 | (0,0) |
| b639 | 0.25 | (16,2) |
| b641, b642 | 1/1242 | (0,0) |

All five are `c0`. **"The coordinate is not delivered" and "the executing program is not the one we
think" are currently the same reading**, and b635 already caught one program-identity defect
(`program_absent`: the BAND line printed a table lookup while the page held fo1). Building M6.1's
varying plumbing on top of an unverified program identity would be building on the wrong assumption.

### b643, therefore, is a program-identity discriminator, not another state bit

Keep five instructions and change two operand VALUES (no added code — §7.149's panics here are about
shape, not scale): SRC2 `0x1010 → 0x1012` and `0x1011 → 0x1013`, so the program multiplies by
`kFsConst[2..3]` = `(0.75, 1.0)` instead of `c0.xy`. The three outcomes are then distinguishable by one
dword:

| observed | means |
|---|---|
| `0xff800000` texel (0,0) | the executing program ignores `r0` and reads `c0.xy` — **identity is wrong** |
| `0xff800330` texel (48,3) | the fragcoord program executes and `r0 = (1,1)` — identity right, coordinate absent |
| `0xff80033f` texel (63,3) | the coordinate **is** in `r0`, clamped by the 0.75 scale — **M6.3 unblocks** |

The RAMP line's prediction does not apply to that boot (it assumes the `1/1242` scale), so the criterion
must be the distinct-dword set, not `RAMP MATCH`.

## 7.197 b643 — the program-identity discriminator answers, and it answers against us

One boot, one session, PANIC 0, cap resets 2. Every state witness green:

```
b640 HLSQ1 0x02000100 XY 0->r0.x ZW 2->r0.z LANDED
b637 RBRC  0x0003c260 bin 38 coord 15 w 1242
b637 PAGE  0x91b82000 prog 4 first 0x10120000 0x40c00004 prev 0x00000000 0x20244004
b637 RESTORE first 0x00000000 0x20244004 saved 0x00000000 0x20244004  (reproduced)
b635 BAND  1242x256 prog ca_uber_fragment_lp0_cp0_fo4 op 0x10120000 0x40c00004
```

`0x10120000` is the b643 instruction: `mul.f32 r1.x, r0.x, c0.z`. The page holds it and reads back as it.
`kFsConst[0..3]` printed `0x3a5310e7 0x3b000000 0x3f400000 0x3f800000`, so `c0.z` is `0.75` and `c0.w` is
`1.0` — the multiplier is real.

Result: **8 painted rows, 24 samples, 1 distinct dword, texel (0,0)** — `0xff800000` in all three columns
of every row. Byte-identical to b641 and b642.

### The criterion's first row fired

`0xff800000` = the executing program ignores `r0` and reads `c0.xy`. The arithmetic is what makes it
decisive rather than another null:

- b637 and b639 ran `c0 = (0.25, 0.5)` and read texel `(16,2)`. `0.25 x 64 = 16` and `0.5 x 4 = 2`, so the
  UV was `c0.xy` **exactly**, or `r0 x c0.xy` with `r0 = (1,1)`.
- b643 multiplies by `c0.z = 0.75`. If the executing program were ours and `r0 = (1,1)`, `r1.x = 0.75`,
  `tx = 48`, `ty = 4 -> 3`: **`0xff800330`**. Observed `(0,0)`.
- The escape hatch is `r0 = 0`, and b637/b639 close it: `r0 = 0` there would have read `(0,0)`, not
  `(16,2)`.

So the operand `c0.zw` never executed. **The fragment shader is not running the program in the page we
write.**

### What this costs the two preceding results

The HLSQ1 write and the COORD_MASK write both still land — those are facts about registers and they
stand. But they are **not evidence about the coordinate**, because the executing program contains no
`mul` and never reads `r0` at all. §7.195's arithmetic ("`r0` is small and constant and is not the
fragment position") and §7.196's ("the complete mask lands, still one texel") were both computed over a
program that does not exist in the pipe. The conclusion they reached — that the coordinate is absent —
is true of the wrong subject: it is absent because nothing asks for it.

This is the b635 `program_absent` defect, and b636 did not close it. b636 proved **the write landed**; it
never proved **the fetch happened**. A page readback proves the memory, not the pipeline.

### Two mechanisms fit, and one experiment collapses both

1. **Wrong page.** The FLIP BIND prints `OBJ_START 0x91b82000` — the page we write. But the arm re-bind
   prints `objstart 0xa5854000 (page 0xa5854000)` 137 times, and `0xa5854000` is `gOP2FsPagePhys`. Two
   bind paths declare two different FS addresses. Which one sits in the stream immediately before the
   band's own draw was **not established**, so the band may be fetching a page we never write.
2. **Cached by address.** b522 already measured this and said so in the source: "wrote the page the FS
   executes with the name-selected program ... and the output did not move -- so the fetch is cached per
   address." If that holds, every per-draw write to `0x91b82000` is invisible and the SP still runs
   whatever it fetched at the first draw.

Both predict exactly what b637-b643 saw, and — this is the useful part — **both are collapsed by the same
change**: declare a page the SP has never fetched, holding the band's program. That is b436's rule (only a
descriptor at a SECOND ADDRESS collapses the per-arm latch) applied to the program page, and it is what
b517 was reaching for when it pointed `OBJ_START` at "a page the SP has never fetched from".

### b644

Give the band's program its own page, never previously declared, and make the band's draw declare it:

- allocate `gOP2BandFsPageVirt/Phys`, copy `kOp2FsProgs[gOP2BandProg].prog`, flush;
- set the declaration the band's draw uses to that address (not `gOP2ShaderFsPhys`);
- witness, in one line: the declared address, the page's first two dwords, and the fact that the address
  is one no earlier bind in this boot named.

| observed | means |
|---|---|
| texel `(48,3)` = `0xff800330` | the operand executed, `r0 = (1,1)` — **identity right, and the coordinate question reopens on a program that actually runs** |
| texel `(0,0)` = `0xff800000` | neither page nor cache explains it; the band's draw is not the draw we think, and the next suspect is the draw's own identity |
| a ramp | the coordinate was in `r0` all along and only the page was wrong — **M6.3 unblocks** |

`RAMP` does not apply to this boot either (it assumes the `1/1242` scale); judge on the distinct-dword
set.

## 7.198 b644 — a new page, a declared address, and the same texel: OBJ_START does not select the program

One boot, one init, one session, PANIC 0 (the only `OP2 PANIC` line is the 300 s cap). Every precondition
this boot rests on held, and each one is a line in the log:

```
b644 M6.3j NEWPAGE 0xb94d1000 first 0x10120000 0x40c00004 shaderpage 0x91b3d000 distinct 1 decls 0
b558 FLIP BIND ... OBJ_START 0xb94d1000, 101 dwords at 7692, fences 4/4
b558 FLIP BIND ... OBJ_START 0xb94d1000, 101 dwords at 8103, fences 4/4
b640 HLSQ1 0x02000100 XY 0->r0.x ZW 2->r0.z LANDED
b637 RBRC  0x0003c260 bin 38 coord 15 w 1242
b635 BAND  1242x256 prog ca_uber_fragment_lp0_cp0_fo4 op 0x10120000 0x40c00004
```

The band page is `0xb94d1000`, **distinct** from the shader page, it holds the b643 program
(`mul.f32 r1.x, r0.x, c0.z`), and the bind the band already owed declared it — twice, at two ring offsets,
retiring **4/4 fences** both times. No `NOBANDPAGE`.

Result: **168 samples, one distinct dword, `0xff800000` — texel (0,0).** Identical to b641, b642
and b643. (The population is **8 row indices at stride 64 — 0, 64, 128, 192, 256, 320, 384, 448 — read
back 7 times, three columns each**, which is 56 lines and 168 samples. An earlier draft of this section
said "56 rows" and that is not the same claim: the readback samples 8 rows, it does not enumerate 56.
Corrected in b646's capture, where the same 56 lines resolve into 8 indices × 7 passes. The prefix
episode stands too — the first read was a 862,662-byte prefix of a 1,123,106-byte log.)

### What this eliminates

Two independent mechanisms are now exhausted:

| boot | what changed | result |
|---|---|---|
| b643 | new BYTES at the same address | (0,0) |
| b644 | new BYTES at a new ADDRESS, declared by a bind with 4/4 fences | (0,0) |

So the fragment program is **not selected by `SP_FS_OBJ_START`**. Writing the page and naming it is
necessary for the record and sufficient for nothing. §7.186's framing ("`draw_band` writes no FS page at
all", fixed in b636) was a true statement about the wrong lever: b636 proved a write landed, b644 proves
the address it landed at does not decide what runs.

### Which program does run, and the shape of the answer

The output is a **texel**, not a colour: `0xff800000` is page C's texel (0,0) in the probe encoding
`0xff80yyxx`. A program that sampled `(0,0)` with `UV = c0.xy = (1/1242, 1/512)` is `kIr3SamTex` (fo1),
which is exactly the program the b621 block writes into the FS page at arm draw 1 and which §7.62 says is
fetched **once** and cached for the whole boot.

This also disposes of the bind's own `CP_LOAD_STATE`: `op2_c3_shader_bind` uploads `kIr3FsPad2XY`, whose
two movs write `r0.x = c0.x`, `r0.y = c0.y` **to the colour**. A colour would have read `0x3f`/`0x7f` in
R and A. Every boot reads a texel instead, so that upload never wins either.

### The two survivors, and the one boot that separates them

1. **Ordering.** The arm re-bind declares `gOP2FsPagePhys` (137 times in b643's log) and prints no ring
   offset. If one of those lands between the band's flip bind and the band's own draw, the band fetches
   `0xa5854000` and our declaration is simply overwritten. **This log cannot order them** — the flip bind
   prints its offset, the re-bind does not — so it is not excluded, only unproven.
2. **The instruction store.** If the SP executes a program loaded by `CP_LOAD_STATE` and never consults
   `OBJ_START`, then no address can ever matter, and the only lever is the load itself.

Both are closed by the same change, and it is one mechanism: **put `SP_FS_OBJ_START` for the band page in
the band's OWN draw stream**, beside the per-draw registers `drawPrepare()` already writes (RBRC and the
clip). Nothing can interleave inside a stream. If the texel becomes `(48,3)`, the ordering was the cause;
if it stays `(0,0)`, the instruction store is, and the next lever is a `CP_LOAD_STATE` of the band's
program immediately before the draw — the copy b515 already nominated as "the last one in front of the
bind, so if any copy reaches the SP this is the one that would win".

## 7.199 b645 — the address written inside the band's own submission, and the same texel

One boot, one init, PANIC 0 (both `OP2 PANIC` lines are 60 s caps). The change under test: `SP_FS_OBJ_START`
for the band's page, emitted by `drawPrepare()` immediately after the band's `RB_RENDER_CONTROL` packet —
inside the band's own submission, where nothing can be interleaved.

```
b645 M6.3k OWNSTART 0xb9a5d000 w 1242        (twice)
b644 M6.3j NEWPAGE 0xb9a5d000 first 0x10120000 0x40c00004 shaderpage 0x91b3e000 distinct 1
b637 RBRC  0x0003c260 bin 38 coord 15 w 1242
b640 HLSQ1 0x02000100 XY 0->r0.x ZW 2->r0.z LANDED
b558 FLIP BIND ... OBJ_START 0xb9a5d000      (four times)
```

Result: **168 samples (8 row indices at stride 64, read 7 times, three columns), one distinct dword,
`0xff800000` — texel (0,0).** Fourth boot in a row with the same reading.

### What this settles

§7.198 left two survivors. This boot kills the first one outright:

> an arm re-bind declaring `gOP2FsPagePhys` may land between the band's flip bind and the band's draw

It cannot. The declaration is now a packet inside the band's own stream, after `RB_RENDER_CONTROL`, and the
RBRC line proves this is the band's stream (`bin 38 coord 15 w 1242`). Both the flip bind and the draw's own
stream name `0xb9a5d000`, which holds the b643 program. **Nothing between the declaration and the draw can
name another page.** So the ordering hypothesis is dead, not merely unproven.

**`SP_FS_OBJ_START` is not the lever, by bind or in-stream.** Three routes to it are now closed: same
address with new bytes (b643), a new address declared by a bind (b644), and a new address declared inside
the draw (b645).

### The contradiction that now has to be explained

If the program came from the instruction store, the bind's `CP_LOAD_STATE` would be the source — and that
upload is `kIr3FsPad2XY`, whose movs write `r0.x = c0.x`, `r0.y = c0.y` **to the colour**, i.e. `0x3f`/`0x7f`
in R and A. It runs before every band draw. No boot has ever read a colour; every boot reads a page-C texel.

So the store is not reloaded by the bind either. **Both candidate sources are excluded, and the program that
runs samples with `UV = c0.xy`.** The only remaining shape that fits is that the fragment program is fixed
early in the boot and none of the later mechanisms — page, address, or `CP_LOAD_STATE` in the draw's bind —
changes it.

### b646

Put the load itself in the band's own stream: a `CP_LOAD_STATE` (`CP_STATE_BLOCK_FS`, `CP_STATE_TYPE_SHADER`)
of `kOp2FsProgs[gOP2BandProg].prog`, immediately before the draw's own packets, beside the b645 register
write. Three outcomes, and each names the mechanism rather than a value:

| observed | means |
|---|---|
| texel (48,3) = `0xff800330` | the store IS the source and it can be reloaded at draw time — **M6.3 unblocks** |
| texel (0,0) = `0xff800000` | the store is latched before the draw; the only lever left is the init path, and M6.3's per-draw model is wrong |
| a COLOUR (`0x3f`/`0x7f` in R and A) | `kIr3FsPad2XY` reached the store — the load works and our payload was not the one that landed |

The third row is why this is worth a boot even though the first two repeat the criterion: it distinguishes
"the load does not take" from "the load takes and carried the wrong program", which no address experiment
could ever tell apart.

## 7.200 b646 — the load in the band's own stream, and the record it should have been read from

One boot, one init, PANIC 0 (both `OP2 PANIC` lines are 60 s caps), capture closed at 1,129,250 bytes.
The change under test: a `CP_LOAD_STATE` of `kOp2FsProgs[gOP2BandProg].prog` **and** of `kFsConst`, both
inside the band's own submission immediately after the b645 `OBJ_START` write — fd3's order, registers
then load. Two loads rather than one, because a program that executes against a stale constant block
reads `(0,0)` for the same reason a program that never executes does.

```
b646 M6.3l OWNLOAD prog 4 0x10120000 0x40c00004 c0.zw 0x3f400000 0x3f800000
b637 RBRC  0x0003c260 bin 38 coord 15 w 1242
b644 M6.3j NEWPAGE 0xb78b1000 first 0x10120000 0x40c00004 shaderpage 0x91b45000 distinct 1
b645 M6.3k OWNSTART 0xb78b1000 w 1242
b637 PAGE  0x91b45000 prog 4 first 0x10120000 0x40c00004 prev 0x00000000 0x20244004
fences 4/4, band draw `geom 1242x256/5120` and `1242x512/5120`
```

Result: **168 samples — 8 row indices at stride 64, read back 7 times, three columns each — one distinct
dword, `0xff800000`, texel (0,0).** Fifth boot in a row with the same reading.

### The population, corrected

The readback prints one line per (row, pass). b644's section and b645's said "56 rows"; the 56 is a LINE
count and the rows are 8 indices at stride 64. Both sections are corrected. This matters beyond
bookkeeping: "56 rows agree" and "8 rows, seven times over, agree" are different statements about how
much of the band was sampled, and only the second one is true.

### This boot was predicted inert before it ran, by two measurements already on disk

That is the important part, and it is not a compliment to the design.

**§7.61-7.62** measured that the fragment program is taken **once, by the first draw of the boot, from
the page's content at that draw**, and that nothing afterwards reaches it:

> The SP takes the program once, from the page the INIT bind named, and neither a new content nor a new
> address afterwards reaches it. … Deferring the bind to draw 66 is already too late — the fetch it was
> meant to control had happened 65 draws earlier.

b553 proved the second half with a third colour: initialiser 2 → `0x40404040`, a dword that had appeared
nowhere. So the rule was measured, twice, in one log.

**§7.66** then said which field is the lever, and it is not the address:

> The fragment program is fetched into an instruction buffer and cached; a declared address is not looked
> at again while that copy is valid; and `CACHEINVALID` is the field that drops it. … Per-draw program
> selection is available, by declaring the address and invalidating in the same submission.

b556 measured it: `b556 CTRL0 readback 0x05340414`, `CACHE (bit1=0) cacheinvalid bit2=1`, and the box
moved `0x80808080 → 0x20202020` across the flip. 60 samples before, 60 after, 0 exceptions.

So b643 (new bytes, same address), b644 (new address via bind), b645 (new address in the draw) and b646
(the load in the draw) all varied **the address and the payload** — the two things §7.66 says are not
looked at while the copy is valid — and none of them wrote **the mode**. Four boots, and the one field
the reference names as load-bearing was never in any of them.

### Why the port believed otherwise, and the rule that is wrong

`MEMORY.md` carried this as settled fact:

> **F4b-2b (b558):** mid-run program change = write the page the bind DECLARES, flush, RE-ARM, draw;
> `CACHE+CACHEINVALID` = `SP_*_CTRL_REG0` bit1=0 bit2=1 (SP caches by ADDRESS).

Every clause is true and the rule is still wrong for the fragment stage, because **b558 measured the
VERTEX stage.** §7.69-70 says so in its own title — "the vertex stage is asked the same question", and
the instrument was the box vanishing when the VS ran the wrong program. The fragment stage is the one
that has a first-fetch latch (§7.61) and a mode field that must be re-written (§7.66). Applying the
vertex stage's per-draw protocol to the fragment stage is the exact error that produced b636, b643, b644,
b645 and b646.

The index is corrected to hold the two fragment-stage facts separately from the vertex-stage result.

### The one gap left, and b647

§7.66's own sentence names it: *"the mode a draw executes under is whatever the last bind left."* That is
an assumption about ORDER, and it has never been checked against the band's draw. `stateProbe()` writes
`SP_FS_CTRL_REG0` too — 30 `b556 CTRL0 readback` lines in b646's capture, all `0x05340414`, and **not one
of them is ordered against the band's draw.** If any writer between the flip bind and the band's RB
packets leaves BUFFER, the invalidation is overwritten before it is used.

b647 writes the pair **in the band's own submission**, after the `OBJ_START` write and the two loads and
immediately before the RB packets, where nothing can interleave. The value is the bind's own expression
with the mode pair forced, and the witness records `flag` — whether `gOP2FsCacheInv` was already set —
because `flag 1` makes this a question about ORDER and `flag 0` makes it a question about PRESENCE, and
those are different findings.

| observed | means |
|---|---|
| texel (48,3) = `0xff800330` | the mode was being overtaken — the invalidation was written but not last, and the address/payload work has been sound all along |
| texel (0,0) = `0xff800000` | the fetch does not happen at this draw under any mode this driver can write, and §7.66's mechanism does not extend to the band's path |
| a COLOUR | the load wins once the cache is actually dropped and carried `kIr3FsPad2XY` — the payload was wrong, not the mechanism |

## 7.201 b647 — built, not flashed: the per-draw fragment-program question is closed

b647 was written, built clean (exit 0, 0 errors, 196 `OP2GPU8916` references) and **not flashed**. The
reason is that source inspection makes it a provable no-op, and a boot that cannot differ is not worth a
cycle.

**The change it would have made.** Write `SP_FS_CTRL_REG0` with `CACHE|CACHEINVALID` inside the band's
own submission, on the theory that the flip bind's write was being overtaken (§7.66: *"the mode a draw
executes under is whatever the last bind left"*).

**Why it cannot differ.** `A3XX_SP_FS_CTRL_REG0` has exactly four writers in this file — `drawState()`
(8865), `op2_c3_shader_bind()` (11835), `op2_c3_shader_bind_fd3()` (11952) and the probe path (14053) —
and **none of them is in the band's stream builder.** The band's path is flip bind → its own packets →
RB. So the mode the band's draw executes under is the flip bind's, and b646's capture reads it directly:

```
b558 FLIP BIND at arm draw 120: OBJ_START 0xb9048000 ... fences 4/4
b556 CTRL0 readback 0x05340414: instrbuffer CACHE (bit1=0) cacheinvalid bit2=1 -- the pair LANDED
```

The read-back is not a measurement of the reader — it can only return what was written (b640's rule) —
but that is exactly the claim being checked here: **the writer wrote it.** So b647 would have written the
same value, in a stream where nothing else touches the field, and read `(0,0)` a sixth time.

### The full inventory, and what it closes

Every lever that exists at a later draw has now been written and measured:

| boot | written at the band's draw | result |
|---|---|---|
| b643 | new program BYTES, same address | (0,0) |
| b644 | new BYTES at a new address, declared by a bind | (0,0) |
| b645 | the new ADDRESS inside the draw's own stream | (0,0) |
| b646 | a `CP_LOAD_STATE` of the program **and** the constants | (0,0) |
| — | the MODE — already `CACHE\|CACHEINVALID` before the draw, no writer between | not a variable |

§7.61-62 measured why, six hundred sections ago: **the fragment program is taken once, by the first draw
of the boot, from the page's content at that draw, and nothing afterwards reaches it.** b553 proved it
with a third colour (`0x40404040`) that had appeared nowhere. Every boot in the table above was predicted
inert by that measurement and every one of them was.

**This closes per-draw fragment-program selection for this driver.** It is not closed as "impossible" —
§7.64 measured that it works when the program is declared before the first draw, and `0x80808080` came
back exactly as predicted. It is closed as "not reachable from a draw".

### A defect this boot did find

`gOP2BandFsDecl` is one-shot, and it does not survive to every band submission. At arm 120 the capture
carries twelve band submissions: the first two declare the band page (`0xb78b1000` at ring 7692 and
8171), and the other ten declare `0xb9048000`:

```
FLIP BIND at arm draw 120: OBJ_START 0xb78b1000 ... (x2 per boot)
FLIP BIND at arm draw 120: OBJ_START 0xb9048000 ... (x10 per boot)
```

So §7.198's "the bind the band owes declares THAT address, twice with 4/4 fences" is true of the first
pair of submissions and **false of the other ten.** The band's page reaches `SP_FS_OBJ_START` on those
ten only because b645 writes it inside the stream. That is worth knowing for its own sake: the
declaration was never a property of every band draw, and a boot that relied on it (b644) was relying on
the first submission of the arm.

### What this means for M6.3

M6.3's model was per-draw: submit the client's quad, install the client's program for that draw. The
second half is now measured to be impossible. What remains of M6.3 is the first half, and it is
independent:

- **make the client's quad submit** — `tools/op2metal/OP2Metal.m:952-978`,
  `drawIndexedPrimitives`/`drawPrimitives` are log-only stubs; the client issues one quad
  (`count=6 itype=0`, idx `0 1 2 2 3 0`), viewport 1242x2208, FS `ca_uber_fragment_lp0_cp0_fo1`;
- the program that draw runs will be whatever was latched at the boot's first draw. That is the
  compositor's own program, not the client's, and no draw-time state changes it.

So the honest sequencing is: submit the quad and read what it paints (that is a real measurement about
the geometry, the viewport and the destination, and it is M6.3's stated goal); and treat "the client's
shader runs" as a separate problem whose only known lever is the load-time declare of §7.63-64.

## 7.202 b648 — the pipeline descriptor is not recorded, and the boot changed shape

**The change.** `newRenderPipelineStateWithDescriptor:error:` has fallen through to the stub since b493 —
every frame says so: `MISS O newRenderPipelineStateWithDescriptor:error: … -> dummy`. So the plugin has
never known the client's vertex **stride**, nor the **offset** and **format** of the position attribute,
and the client's quad cannot be turned into vertices the driver's VS can fetch without them. b648
overrides the method and records every layout's stride, four attributes, and the vertex and fragment
function names. It changes no GPU state.

**The delivery, which is the expensive part and now known.** The plugin lives in the rootfs HFS, not the
boot image, so a plugin change is `build.sh` → `install-rootfs.sh` → `tools/flash-system.sh` — **2.8 GB,
185 s, 40 chunks** — and only then a boot cycle. That is a different class of operation from the 10 MB
boot images this project has been cycling.

**What the two boots measured: nothing about the descriptor, and a change in boot shape.**

| | b646 (before) | b648 | b648b |
|---|---|---|---|
| capture | 1,129,250 B | 607,812 B | 628,384 B |
| `plugin loaded` | 1 | 27 | 30 |
| `b554 DECLARE` | 1 | 27 | 30 |
| `F4b: draw id 2` | 194 | **0** | **0** |
| `b526 ring draw` | 40 | **0** | **0** |
| `setVertexBuffer` | 4 | **0** | **0** |
| `DRAW indexed` | 2 | **0** | **0** |
| `PIPE … vstride` | 0 | **0** | **0** |

The b648 marker prints (×30), so **the new plugin is on the device and loading.** The DECLARE still works
and still arrives before any draw (`0 draw(s) before this name`), so the GPU user client and the kernel's
GPU path are functional. But `drawSurface()` never ran — `b526 ring draw` is 0 — so the kernel drew
nothing, the client never set a vertex buffer, and no pipeline was built through the overridden method.
**The descriptor is not recorded and this increment measured nothing.**

Reproduced on two consecutive boots with no flash in between, so it is not variance.

**Two candidates, and neither is yet excluded.**

1. **The plugin change itself.** The override returns `op2_dummy()` explicitly where the forwarding proxy
   previously answered. If the proxy returned something the caller rejected, ~30 processes now proceed
   into Metal where b646 saw 1 — and the display path shows `SwapWait(0, 2147483651, 0) ended=0 done=0`,
   a swap that did not complete. More Metal clients, no swaps, no draws is a coherent chain.
2. **The system-partition flash.** The device mounts root **read-write** (`emmcrw=1`), so it writes to its
   own system partition at runtime; flashing the host's 2 Dec image reverts everything it had built since.
   That is not a neutral operation, and it was not treated as one before it was run.

**The one boot that separates them** is not a measurement of the GPU: restore the previous plugin in the
HFS, re-flash, and boot. If the boot returns to b646's shape (1 load, 194 draws), the plugin is the cause.
If it keeps 30 loads and no draws, the flash was — and the finding is that this port cannot afford to
change the plugin without accounting for the runtime state on the system partition.

**What is NOT claimed here.** That the descriptor is unavailable, that the override is wrong, or that the
client builds no pipeline. The client built none *in these two boots*; the previous boot built two. "Never
got there" and "absent" are different, and only the first is measured.

## 7.203 b648 resolved — the plugin killed backboardd, and the boot said so in words

**The cause was one line in the plugin's own logging, and the log named it.** The capture carries:

```
|backboardd| -[MTLVertexAttributeDescriptorArrayInternal count]: unrecognized selector sent to instance 0x103d17cc0
|backboardd| *** Terminating app due to uncaught exception 'NSInvalidArgumentException',
            reason: '-[MTLVertexAttributeDescriptorArrayInternal count]: unrecognized selector sent to instance 0x103d17cc0'
```

Twenty-seven times in one boot, once per respawn — which is what the "27 plugin loads" in §7.202 actually
counted. The send is `OP2Metal.m:867`, in `op2_new_pipeline`:

```c
nattr = op2_msg_ul(op2_msg_id(vd, "attributes"), "count");
```

**The assumption that failed was mine, and it is worth naming precisely.** §7.202's comment says "`nattr`
above may be 0 on this runtime" — I treated an absent selector as a getter that answers zero. It is not.
In Objective-C an unimplemented selector **raises**, and an uncaught exception terminates the process. So
the fix that was applied at the time (reading four attributes unconditionally, below the send) addressed
the *use* of the value and left the *call that produced it*. The loop was never reached: the send above it
threw first. A repair to a consumer is not a repair to a producer.

**Everything §7.202 measured as "the boot changed shape" follows from that crash, and none of it needs a
second cause.**

| | b646 | b648 |
|---|---|---|
| client surfaces (`b478 census`) | **1** (1242x2208) | **0** |
| `FB SW: swap= begin= end_ok=` | 2 / 2 / 2 | **0 / 0 / 0** |
| `FB CP: copy=` | 10 (`surf=1242x2208`) | **0 (`surf=0x0`)** |
| `op2_fb_last_shown_id` | 2 | **0 (never set)** |
| band draws (`b526 ring draw`) | 40 | **0** |
| `setVertexBuffer` / `DRAW indexed` | 4 / 2 | **0 / 0** |

The chain is mechanical, not statistical. `present()`'s copy path is the **only** writer of
`op2_fb_last_shown_id` (`OP2Framebuffer.cpp:3868`, guarded by `src != 0 && bpe == 4 && dstPixels != 0`),
and the band gate requires it non-zero:

```c
if (op2_fb_gputest_at != 0 && op2_fb_gputest_n < OP2_FB_GPU_REPS &&
    fb->fSurface != NULL && op2_fb_last_shown_id != 0 && ...)      /* :2375 */
```

backboardd died before it created a render surface → the census is 0 → the copy has nothing to copy →
`op2_fb_last_shown_id` stays 0 → **the band cannot draw, and `drawSurface()` is never entered**, which is
why `b526 ring draw` is 0. The client likewise never reached `setVertexBuffer`, so the plugin's draw
counters are 0 for the same reason.

`SwapWait(0, 2147483651, 0) ended=0 done=0` is therefore **not a stalled swap**: `swap=0 begin=0` says no
swap ever began. It was waiting on an id that no surface had been given. §7.202 read that line as evidence
of a stalled display path; the counters beside it say the path was never entered.

**The system-partition flash is exonerated as the cause, and the reason is a file date.** The class is not
in `Metal.framework` — that directory has no binary — it is in the dyld shared cache, which *is* on the
system partition. But that cache is
`/System/Library/Caches/com.apple.dyld/dyld_shared_cache_arm64`, **1,276,837,888 bytes, mtime 2022-12-08
08:43**, the original Apple artefact, never regenerated. A flash rewrites the partition but cannot change a
method list inside those bytes. And the crash was measured *on image state* — so image-state
`MTLVertexAttributeDescriptorArrayInternal` has no `-count`, the send throws on any boot, and the plugin
would have died identically before the flash. The last system flash before b648 was **25 Nov 16:05**; the
plugin sent no `-count` in any boot before b648, so no earlier boot could have tested it.

**What the flash *did* do, and it is real.** There is no separate data volume: the image carries
`var -> private/var` and `etc -> private/etc` at the root, so `/private/var` **is** on the system partition
and every system flash reverts the device's runtime state to the host image's 24 Nov state. That is a
standing cost of plugin work, it is not a new discovery about b648, and it does mean **b649's baseline is
not identical to b646's** — if b649 diverges in something the plugin does not touch, `/private/var` is the
first suspect.

**The fix (b649), two parts.** The guard belongs in the helper, not at each call site:

```c
static bool op2_responds(id obj, const char *sel)
{
    if (obj == nil) return false;
    return ((bool (*)(id, SEL, SEL))objc_msgSend)(obj,
        sel_registerName("respondsToSelector:"), sel_registerName(sel));
}
```

`op2_msg_ul`, `op2_msg_id` and `op2_msg_id1` all ask first and answer 0/nil when the selector is absent —
callers already nil-check, so an absent getter degrades to a missing line instead of a dead process. And
`-count` is gone: the attribute loop is bounded by the constant 4 and `nattr` is its **output**, so the
`PIPE … attr N` line now reports a count that was **measured** rather than one that was **requested** —
which is the stronger claim anyway, since a class that implements `-count` can still answer it wrongly.

**Two rules, and the second is the expensive one.**

- *An absent selector raises; it does not answer zero.* Any probe built on `objc_msgSend` must ask
  `respondsToSelector:` first, because the failure mode of getting it wrong is the death of the process
  being probed, and a dead client is indistinguishable from a client that declined to draw.
- *A probe must not be able to kill its subject.* This boot was a **record-only** increment whose entire
  purpose was to observe. It destroyed the thing it observed. Any change to the plugin should be assumed
  capable of taking backboardd down until a boot shows it did not.

**What is NOT claimed.** That b648's `-count` is the only defect in the plugin — only that it is the one
that fired. That `/private/var` drift is harmless — only that it cannot explain this crash. And that b649
will restore b646's shape: that is the measurement, and it has not been made yet.

## 7.204 b649 — the crash is gone, the boot is back to b646's shape, and the client's vertex layout is recorded

**The fix worked, and the pass condition was a positive one.** `tools/b649-verdict.sh` exits 0 on a
`PIPE … vstride` line with zero `unrecognized selector`, because that line cannot print without first
passing the exact send that terminated backboardd in b648. It is not an absence argument.

| | b646 | b648 | **b649** |
|---|---|---|---|
| `unrecognized selector` | 0 | **27** | **0** |
| client surfaces | 1 | 0 | **1** |
| `b526 ring draw` | 40 | 0 | **40** |
| `setVertexBuffer` / `DRAW indexed` | 4 / 2 | 0 / 0 | present (2 indexed) |
| `PIPE … vstride` | 0 | 0 | **8** |

`OP2 FB: b590 M3 band into the COMPOSITOR's surface 2 at vsync 2005 -> 4096 dword(s); the band is
1242x512 of a 1242x2208 surface` — the band draws again, into the same surface, at the same extent.

**The descriptor, as the client stated it.** Six of eight pipeline builds carry it, identically:

```
PIPE n vstride 64 attr 4
  PIPE layout 0 stride 64
  PIPE layout 1 stride 0
  PIPE layout 2 stride 0
  PIPE attr 0 fmt 31 off 0  buf 0
  PIPE attr 1 fmt 29 off 16 buf 0
  PIPE attr 2 fmt 29 off 24 buf 0
  PIPE attr 3 fmt 29 off 32 buf 0
```

`vstride 64`, one buffer (`bufferIndex 0` for all four), and the offsets are **self-corroborating**: fmt 31
is `float4` (16 B at 0..15), fmt 29 is `float2` (8 B), and the next offset is exactly the previous offset
plus the previous width — 0, 16, 24, 32, ending at 40 inside a 64-byte stride. The enum decode and the
offsets agree, which is a content check rather than a count check.

**`attr 4` is NOT a count the client declared, and must not be read as one.** The loop is bounded by the
constant 4 (b648's lesson: `-count` is not available), and `nattr` counts slots that answered non-nil. All
eight pipelines report 4, including the two degenerate ones whose getters return zeros — so the array
answers an object for every index. What distinguishes a real layout from a degenerate one is the
**content**: `vstride 64` with the coherent offsets above (6 builds) versus `vstride 0` with all four
attributes `fmt 0 off 0 buf 0` (2 builds). A count of 4 would have said nothing.

**The draw this belongs to.** `DRAW indexed type=3 count=6 itype=0 off=320` and `off=640` — the client's
single quad, `count=6`, matching §7.176's record of the one quad (`idx 0 1 2 2 3 0`). It is still dropped
in userland (`drawIndexedPrimitives` is a log-only stub), so **M6.3's remaining task is unchanged and is
now fully specified**: the geometry is known (4 vertices, stride 64, position `float4` at offset 0), the
index buffer is known (6 × u16 at offset 320), and the pipeline's program is known to be whatever was
latched at the boot's first draw.

**Two things this capture does NOT establish.**

- The `vs`/`fs` names in the `PIPE` line are **garbage** (`’ìÁ°`). The cause is structural, not a bug in
  the send: the function objects the descriptor hands back are the plugin's dummies, so `-name` returns a
  dummy and `UTF8String` returns a pointer into nothing. The names are recoverable from
  `newFunctionWithName:`'s own argument, which the plugin already logs — 11 of them, including
  `ca_uber_vertex_lp0`, `ca_uber_fragment_lp0_cp0_fo0`, `ca_uber_fragment_lp0_cp0_fo1`,
  `downsample_4_frag`, `narrow_blur_{7,15,19,23}_frag`. **Pairing a pipeline to its functions is therefore
  INFERRED, not measured** — the descriptor cannot name them.
- `FB SW: swap=` and `FB CP: copy=` are **absent from this capture**, not zero. Those readouts print on a
  600-tick period and this boot went silent before one landed. The verdict now says so in words rather
  than printing `?`.

**A tooling defect this boot exposed, in the verdict rather than the driver.** The capture ended with the
tool's own `##### SILENCE: the port went away #####` — the device went quiet with no panic, the standing
OPEN item — so `cycle.sh` never wrote its `=== captured N bytes` line and the first verdict run refused
with "capture not closed". That refusal was correct in form and wrong in fact: a file whose last write is
the capture tool's terminal marker is **complete**, and the boot stopped rather than the file being cut.
The verdict now accepts either closure and names which one it used; a file that stops mid-line with
neither marker is still refused, because that is what a killed runner leaves.

## 7.205 b650 — M6.3: the client's geometry crosses the user/kernel line, and it is the viewport

**The change.** `drawIndexedPrimitives` has been a log-only stub since b493. b649 recorded the quad's
SHAPE (stride 64, `float4` position at 0, indices `0 1 2 2 3 0`, viewport 1242x2208) but not its VALUES,
because the plugin's float log truncates at eight floats and vertex 0 alone fills them. b650 carries them:
`setVertexBuffer:atIndex:0` remembers the storage **past its offset** (`idx=0 off=64` — reading from the
base would have sent 64 bytes of whatever precedes the vertices), `newRenderPipelineState…` remembers the
stride, and the draw sends `OP2_KMD_SUB_QUAD` with 4 vertices and the six `u16` indices. The kernel logs
every vertex as **raw hex dwords** — not `%f`, because the kernel has no FP and a float format there would
be a second assumption — and reports `vGot`/`iGot` back.

**It draws nothing, deliberately.** "Does the client's geometry reach the kernel intact" and "does a draw
built from it paint the quad" are different questions; a boot answering both could not tell a broken
transport from a broken stream. A flat panel here is expected.

**The result, and the readback agrees on both sides:**

```
b650 QUAD -> kr 0x0 ok 1 vGot 256 iGot 12 | sent vBytes 256 iBytes 12 stride 64 count 6 itype 0
```

| vertex | position (x, y, z, w) |
|---|---|
| v0 | (0, 0, 0, 1) |
| v1 | (1242, 0, 0, 1) |
| v2 | (1242, 2208, 0, 1) |
| v3 | (0, 2208, 0, 1) |

Indices `0 1 2 2 3 0`. **The client's quad is the viewport rectangle in PIXEL coordinates** — matching
`setViewport 0.0,0.0 1242.0x2208.0` in the same capture. The geometry is now a measured number, not an
inference from a unit-quad guess.

**Only `attr0` is meaningful, and that is worth stating.** For v1–v3 the other three attributes decode to
1e+27..4e+30, and in the raw dwords they are plainly ASCII (`"Fram"`, `"ewor"`, `"Core"`, `"file:///"`).
The 64-byte record's tail is unrelated buffer content, not vertex data: either the shader ignores attributes
1–3 or the client never filled them for this draw. It does not affect the geometry, which is what a draw
needs — but a later reader must not treat `fmt 29 off 16/24/32` as usable data.

**Boot health alongside:** 0 `unrecognized selector`, 1 client surface, 40 band draws — b649's shape intact,
so the new submission did not disturb the display path.

**Two things this establishes for the next step.** The quad can be built from four positions and six
indices, all of which the kernel now has. And the destination is the client's own surface 2, the same one
`present()` copies over the panel. What it does NOT settle is the fragment program: per §7.61–64 the FS is
taken once by the boot's first draw, so a quad submitted at the client's draw will run whatever was latched
then, not `ca_uber_fragment_lp0_cp0_fo1`. **Geometry and program are separate problems, and only the
geometry is solved.**

## §7.206 — b651 result: the geometry decodes exactly, and the submit is 3952 lines too early

b651's model was "b650's four vertices are in the kernel, so draw with them into the surface the
compositor last presented, and measure extent and colour." The geometry half worked on the first try. The
destination half did not, and **the reason is an ordering fact rather than a defect** — which is why this
section is worth writing down instead of moving on.

**The change.** `OP2_KMD_SUB_QUAD` now, after logging the vertices, decodes the quad's bounding rectangle
from `attr0` of each vertex (`x0,y0,w,h`), asks `op2_fb_band_target()` for the destination, and if it is
non-zero takes the draw lock, installs the rectangle with `op2_gpu8916_client_quad(w,h)`, calls
`drawSurface(tgt, 64, &d)`, and clears the globals on both exit paths. **The kernel has no FP**, so the
extent is logged as four raw dwords and decoded on the host — the same discipline as the vertices.

Two design points that were NOT free:

- **The submit struct could not grow.** It is 380 bytes and the b650 plugin is already on the device, so a
  field added kernel-side would make `structureInputSize < sizeof(in)` reject every submission. The
  destination therefore comes from the kernel (`op2_fb_band_target()`, a reader over
  `op2_fb_last_shown_id`), not from the client.
- **`op2_c3_vb_quad()` needed a precedence branch.** The band's branch is gated on `gOP2FsArm == 0`, and a
  client draw can arrive after an FS arm, so reusing it would have silently produced a 64x64 box — a null
  that reads "the client's quad is not the viewport", which is false. `gOP2ClientQuadW/H` is read
  unconditionally and first.

**The result.** The extent is exact:

```
OP2 KMD: b651 QUAD extent x0 0x00000000 y0 0x00000000 w 0x449b4000 h 0x450a0000 (float bits) from 4 verts
  -> x0 0  y0 0  w 1242  h 2208
```

`0x449b4000` and `0x450a0000` are 1242.0 and 2208.0 — the viewport rectangle, computed from the client's
own buffer, agreeing with b650's four positions and with `setViewport 0.0,0.0 1242.0x2208.0`.

**And the draw was refused, by name:**

```
OP2 KMD: b651 QUAD -- NO DRAW: nothing has been presented yet, so there is no client
surface to draw into. The geometry above is real and was discarded, not lost
```

**The ordering, measured rather than inferred.** Everything above `===== END PREVIOUS RAMOOPS =====` is
the previous boot's ring and dates nothing, so the comparison is taken after it:

| event | line |
|---|---|
| `plugin loaded (pid 46 backboardd)` | 4481 |
| **the client submits its one and only quad** | **4563** |
| `b650 QUAD -> kr 0x0 ok 1 vGot 256 iGot 12` | 4565 |
| **this boot's FIRST present** (`present #1 surf 2 … shown 2 nz~212`) | **8515** |
| `b590 M3 band into the COMPOSITOR's surface 2 at vsync 2065` | 8643 |

**3952 lines separate the submit from the first present.** The compositor does present — it presents
afterwards. So this is not the b648 chain (client dead, no surface); the client is alive, submits exactly
once, and is simply early. `op2_fb_last_shown_id`'s only writer is `:3892`, inside `present()`'s copy path,
so before the first present there is genuinely nothing to draw into.

**Boot health:** panic 0 (non-cap), 0 `unrecognized selector`, 1 client surface, 40 band draws, band into
surface 2 at vsync 2065 (4096 dwords), `present #1 … nz~212` reproducing b646's shape. The b651 draw path
cost nothing.

**What this changes about M6.3.** The geometry is now proven end-to-end: measured at the client, carried
across the user/kernel line, and decoded back to the same rectangle. What remains is not geometry but
**placement**: the quad must be drawn where a real target exists, i.e. at the present site where the band
already draws from, not at submit time. The submit should LATCH the rectangle and the draw should happen
later.

**One limit this boot cannot cross, stated so it is not rediscovered.** `drawSurface()`'s measurement
window is `box*box` dwords with `box` clamped to `A306_DRAW_BOX_MAX` (64), so `changed` is a statement
about 4096 dwords in the top-left, never about 1242x2208. The panel is the witness for extent — M3/M4's
rule, unchanged. And `drawSurface()` sets the rasteriser geometry to 64x64 unless the band's pair is set
(`:24174`), so a client draw must ALSO reach that branch or the pipe is told a 64x64 viewport while the
vertex page holds 1242x2208 — the b589 defect in the other direction.

## §7.207 — b652 was a false positive, and the panel said so before the log did

b652's model was: latch the client's rectangle at submit time, draw it from the present site where
`op2_fb_last_shown_id` is real, and measure the extent with an `nz` delta over the whole surface. The
operator looked at the device and reported **"full screen red"**. That is the outcome the model predicted,
and it is what I reported. **It was wrong**, and the capture says so in one comparison.

**The measurement, b651 vs b652 on the same boot shape:**

| boot | last band `before` |
|---|---|
| b651 | `nz 9984/43056  content x 0..1240 y 0..504` |
| b652 | `nz 43056/43056 content x 0..1240 y 0..2200` |

`y 0..504` is the band's 512 rows. `y 0..2200` is the **whole 1242x2208 surface**. The band was drawing
full-screen, and the band's own tag is red (`c0.z -> R`, §7.598). **The red the panel showed was the band,
not the client's quad.**

**Defect 1 — the latch leaked into the band's geometry (b560's shape).** `drawSurface()`'s geometry branch
was gated on `gOP2ClientQuadW > 0`, i.e. "the client's rectangle is armed". But the latch is armed from the
submit, which precedes **every** band draw, and it is only cleared after all `OP2_FB_GPU_REPS` (8) reps
have run. So for the entire sweep the band inherited 1242x2208. This is exactly what §7.560 warns about — a
flag with no writer still set is how one draw's geometry leaks into the next — and I built it anyway while
quoting the rule. The repair is b599's pattern: `gOP2ClientGeomOn`, one writer and one reader, set
immediately before `drawSurface()` inside `op2_gpu8916_client_quad_draw()` and cleared on both exit paths.

**Defect 2 — the extent witness could not fail.** The probe filled 64 rows with `0xa5a5a5a5` and read `nz`
before and after. `nz` counts **nonzero** samples and the sentinel is nonzero, so on a surface already at
43056/43056 the reading was saturated and the delta was **0** — which is what b652 reported. That zero is
produced equally by a full-screen quad and by a draw that wrote nothing. A criterion whose failure mode is
indistinguishable from its success is not a criterion, and this one had been written one boot earlier.

There was a second, independent defect in the same block: `nz0` was sampled **before** the fill, so even on
an unsaturated surface the delta would have described the pre-existing content rather than this draw. The
order is the instrument.

**What b652 does establish, narrowly.** The deferred draw fires: `F4b-2c: b652 CLIENT QUAD -> surface 2
ok 1 fences 4/4 changed 4096/4096 first 0xff800000 outside 1`. So the latch survives the refusal, the
present-site block runs after the 8 reps, and the draw lands with all four fences retired. Its extent
remains unmeasured, and `outside 1` is unexplained — possibly an edge rounding, and not to be read as
agreement until the extent is real.

**Boot 2 never reached the draw** — one rep of 8 inside its 60 s cap, so the client-draw evidence in that
capture is boot 1's, replayed.

## §7.208 — b653: isolate the geometry, and make the witness able to fail

Two changes, both aimed at the instruments rather than at the draw:

1. **`gOP2ClientGeomOn`** replaces `gOP2ClientQuadW > 0` as the geometry branch's guard, so the band keeps
   its own rectangle for the whole sweep. **The regression criterion is positive**: b651's numbers must
   return (`y 0..504`, `nz 9984`). If the band reads `y 0..2200` the latch is still leaking, and the
   verdict refuses before it looks at the client's numbers — because a client draw into a surface this boot
   already ruined is not a measurement of the client.
2. **The witness blanks the whole surface to ZERO** before drawing. The latched program writes
   `0xff800000`, so zero is a value the draw cannot produce: `nz` after the draw becomes a count of exactly
   the samples the quad wrote. Full screen ≈ 43056, a 64x64 corner ≤ 64. `nz0` is sampled **after** the
   fill and is a positive control — it must read near 0, or the fill did not land and the witness is
   measuring the old content (which is b652's defect, caught explicitly as `exit 13`).

The cost is one 11 MB fill and a panel that blanks for one present. That is acceptable on a measurement
boot and on no other path.

**Both defects are now refusals in `tools/b653-verdict.sh`, not comments**: `exit 15` for a hijacked band,
`exit 13` for a fill that did not land.

## §7.209 — b653 result: the client's quad covers the surface, and the band is back to its own rectangle

Three criteria, all positive, all with their own controls. This is the first boot in M6.3 where a wrong
answer would have been visible as a wrong number rather than as an absent line.

**1. The band kept its own geometry — 8 of 8 reps, exactly b651's shape.**

```
band 'after' lines: 8   max content y: 504   b651-shape pairs: 8
    before: surface 2 1242x2208 bpr 5120 nz 9984/43056 content x 0..1240 y 0..504
```

`gOP2ClientGeomOn` isolates the client's rectangle, so the leak of §7.207 is gone. The gate is deliberately
over the **whole population** of band lines, not one: the last `before` in a capture can be boot 2's first
rep, taken before the client's UI rendered (`nz 212`, `y 0..56`), and comparing that against b651's
`9984/504` would compare two different moments. `max y` over every band line is the leak test; at least one
pair at `nz 9984 / y 0..504` is the positive control that the band still draws its own rectangle.

**2. The zero fill landed — the witness's own control.**

```
extent witness nz 0 -> 43056 of 43056 (delta 43056) after a ZERO fill
```

`nz0 = 0` is the part that matters first: it proves the 11 MB fill actually zeroed the surface, so `nz1`
is a count of samples **this draw wrote** and not of pre-existing content. That is exactly what §7.207's
instrument could not say, and it is why the fill is sampled *after* the write.

**3. The quad wrote every sample.**

`nz1 = 43056 of 43056`, delta `43056`. A corner would have moved at most 64 samples. So the client's
rectangle — the four vertices b650 carried — covers the entire 1242x2208 surface, and the rasteriser
geometry followed the vertex page. **b589's rule holds for this draw**, which is what b651 could not
establish because its pipe was told 64x64.

**The draw itself:**

```
F4b-2c: b652 CLIENT QUAD -> surface 2 ok 1 fences 4/4 changed 4096/4096 first 0xff800000 outside 1 r0-63 c0-63 tail 0/0/0
```

4/4 fences retired, window 4096/4096, `first 0xff800000` — the latched program's output, dark red in this
surface's BGRA. Boot health: panic 0, 0 `unrecognized selector`, 2 cap resets (both boots reached their
caps, which is the normal path here).

**Two things this does not settle, stated so they are not read as settled.**

- **`outside 1` is unexplained.** One dword outside the quad's region, unchanged from b652. With coverage at
  43056/43056 it is almost certainly an edge sample at the last row or column, but "almost certainly" is not
  a measurement and it is not to be read as agreement.
- **The program is still the latched one.** `0xff800000` is what the boot's first draw latched
  (§7.61-62, §7.197-201), not `ca_uber_fragment_lp0_cp0_fo1`. The red is the band's tag colour reaching
  `c0.z -> R`. **Geometry and extent are closed; the client's shader is not, and its only known lever
  remains the load-time declare of §7.63-64.**

**What the panel should show, and why the failure modes are now distinguishable.** The witness blanks the
whole surface to zero before drawing, so: full red means the fill landed *and* the quad covered the screen;
a black panel means the fill landed and the draw did not; a 512-row strip means the band drew and the client
did not. Before b653 all three looked the same, because a nonzero sentinel left a failed draw invisible.

## §7.210 — b654: the declare selects a program the pipe does not execute

b654 asked whether the fragment coordinate reaches the shader. Both halves landed and both are witnessed:

```
b654 GRAS_CL_CLIP_CNTL 0x01bb0000 (was 0x003b0000; bits 23/24 = ZCOORD|WCOORD added)
b554 DECLARE "ca_uber_fragment_lp0_cp0_fo4" -> prog 4, 0 draw(s) before this name
```

The first is printed by the stream that carries the value, so it is a measurement of the ring rather than of
the binary — which mattered, because `0x01bb0000` appears **zero times** in the kernel image even though the
object file holds it five times (the compiler materialises it as a `MOVZ/LSL` pair, not a pool entry).

**The result is `0xff800000` × 4096, one distinct dword** — and `kIr3FragCoordTex`'s own source states what
each dword means, one branch apart:

| dword | meaning |
|---|---|
| `0xff800330` | fo4 ran, `r0 = (1,1)` — u 0.75, v 1.0 → texel (48,3) |
| `0xff80033f` | fo4 ran, `r0` is the coordinate, clamped → texel (63,3) |
| **`0xff800000`** | **the `mov` program ran — fo1 — u,v = c0.xy = (1/1242, 1/512) → (0,0)** |

So fo4 did not execute. The DECLARE did set `gOP2FsProg` to 4, and the band's line does read
`prog ca_uber_fragment_lp0_cp0_fo4` — **but that line is a lookup in `kOp2FsProgs[gOP2FsProg]`, and
`gOP2FsProg` is the value the declare wrote. It reports the selection, never the execution.** That is
§7.197's b635 `program_absent` defect, in a new place: a kernel-side label agreeing with a kernel-side
variable.

**The program lever is now closed from five directions, one outcome:**

| boot | lever | result |
|---|---|---|
| b643 | new BYTES at the same address | (0,0) |
| b644 | new BYTES at a new, declared address | (0,0) |
| b645 | the address inside the draw's own stream | (0,0) |
| b646 | `CP_LOAD_STATE` of program **and** constants | (0,0) |
| b654 | the **DECLARE** selecting a different table entry | (0,0) |

Five independent levers. The FS executes fo1 and **no kernel-side selection reaches the pipe**, which is
the strongest evidence yet that the program is taken before any of this driver's code runs. The clip bits
landed and changed nothing for the same reason: fo1 never reads `r0`, so completing the coordinate mask is
inert while fo1 is what executes.

**A defect in my own verdict, caught by the same arithmetic.** b654's first verdict parsed the distinct
count with a `^` anchor against the whole log line, matched nothing, defaulted the empty result to 0, and
printed `distinct: 0` — producing the right conclusion for the wrong reason. **A parse that fails must
refuse, not fall back to a plausible number**; that is the saturated-`nz` defect of §7.207 in a different
instrument. Fixed: the count is stripped of its prefix before anchoring, and an unparseable line is
`exit 17`. The criterion was then moved from the COUNT to the DWORD, because a count of 1 is consistent with
all three branches above and therefore cannot decide between them.

**What this costs the coordinate question.** It was never asked: the program that would answer it did not
run. The next lever is not in the FS at all — it is whatever decides which program the SP holds before our
code runs, and the only route left to that is the load-time path rather than any per-draw state.

## §7.211 — b654 reread: the client's quad never drew, and the dwords were the band's

**§7.210 is retracted.** It reported that the DECLARE selecting another table entry still produced `(0,0)`
and counted that as a fifth closed direction on the program. Three things in b654's own capture, all
findable without a boot, say that reading is not available.

**1. The client's quad was never drawn.** The one-shot's witness reads

```
OP2 FB: b653 client quad into surface 2 (1242x2208 bpr 5120) -- extent witness
        nz 0 -> 0 of 43056 (delta 0) after a ZERO fill
```

`nz0 = 0` is the fill's control and it passed. `nz1 = 0` says the quad wrote **nothing**. And there is no
`b652 CLIENT QUAD ->` line anywhere in the capture — 1,142,562 bytes, counted, not sampled. b653 has one at
line 2432.

The cause is an ordering inversion, and the client's own line names it:

```
line 1643   the one-shot fires: `nz 0 -> 0`
line 4689   OP2 KMD: b652 QUAD -- NO DRAW YET: nothing has been presented ...
```

b651, b652 and b653 all had the submit **before** the boot's first present (b651: 4563 vs 8515). b654 had it
**after** (4689 vs 1643). `op2_gpu8916_client_quad_draw()` refused on an empty latch — correctly — and the
caller had already executed

```c
op2_fb_client_quad_n = 1;                 /* before the draw's result is known */
```

so the boot's single chance was spent on a present that arrived before the geometry. **The one-shot was
armed on a PRESENT rather than on a LATCH.**

**2. The dwords the verdict read belong to the band.** `control histogram` is emitted by the band's draws,
and the band does not use `gOP2FsProg` at all:

```c
gOP2BandProg = A306_BAND_PROG_FRAGCOORD;   /* = kOp2FsProgs[4], every band draw */
```

b654 changed `OP2_DECLARE_NAME`, i.e. `gOP2FsProg`. **Those are two different variables and no draw in that
boot sampled the one b654 moved.** The verdict keyed on a histogram produced by a program that was already
fo4 in b653.

**3. The capture cannot be told from a no-op.** All 60 sampled arms carry the same dwords as b653's, arm for
arm, with no exception:

```
b653  arm 22 0xff800332   b654  arm 22 0xff800332
b653  arm 52 0xff800332   b654  arm 52 0xff800332
... 60 of 60 identical
```

**A boot whose output is identical to the previous boot's is not a measurement of the thing that changed.**
This is §7.207's shape a third time: a criterion whose two worlds print the same thing.

**And the discriminator itself was blind, which is the deeper defect.** fo4 is

```
mul.f32 r1.x, r0.x, c2.x      c2.x = 1/1242
mul.f32 r1.y, r0.y, c2.y      c2.y = 1/512
sam.f32 r0.xyzw, r1.xy, s#0, t#0
```

so with `r0 = (0,0)` its UV is `(0,0)` and it samples texel `(0,0)` — **bit for bit what fo1's constant UV
produces.** `0xff800000` therefore has *two* explanations, "fo1 ran" and "fo4 ran with a zero coordinate",
and the zero coordinate is precisely the hypothesis under test. §7.210's table lists the second as
`0xff800330`/`0xff80033f` only, i.e. it silently assumed `r0 ≠ 0`. **The criterion could not fail.**

**What stands.** The program question is closed from **four** directions, not five — b643 (new bytes), b644
(new declared address), b645 (address inside the draw's own stream), b646 (`CP_LOAD_STATE`) — and every one
of those four read the band's draws, which run fo4 by override. b654 contributes nothing to it.

**What this changes about the next step.** The load-time path I proposed at the end of §7.210 was the wrong
inference from the wrong result. The load-time declare is *already measured working*: §7.64's b554 declared
fo1 at `+load`, `0 draw(s) before this name`, and the box moved to `0x80808080` — the declared program's own
constant. So the declare reaches the pipe. What has never been measured is whether the **client's own draw**
runs the declared program, because that draw has fired in exactly two boots (b652, b653) and both of those
declared fo1, the same program the per-draw path already writes.

**b655, therefore, changes two things and only two.** The one-shot is armed on the latch
(`op2_gpu8916_client_quad_pending()`) and marked done only by the draw's own return value, so a late submit
can no longer consume it; and the declared program becomes **fo3** (`kIr3FsTelltale`, constant `0xffbf8040`)
— a program that reads no register at all, so no missing input can flatten it. `0xffbf8040` on the client's
surface means the declare selects what the pipe executes and the program was never closed; `0xff800000` means
it does not, and §7.64 needs a new cause. Neither value can be reached by accident, and the verdict refuses
(`exit 11`) when the quad line is absent rather than reading a band histogram in its place.

## §7.212 b655 — the declare was overridden before the pipe saw it

**b655 answered nothing, and the reason is in its own capture.** The capture is also a PREFIX (no
`=== captured`; the runner was cut at 595 s of an 810 s cycle), so by §7.198's rule it is not a closed
measurement either way. But the ordering defect below is independent of the truncation.

**What the capture says.** `b554 DECLARE "ca_uber_fragment_lp0_cp0_fo3" -> prog 3` — the system flash
landed and the declare names fo3. The client's quad then reports

```
b652 CLIENT QUAD -> surface 2 ok 1 fences 4/4 changed 0/4096 first 0xff800000 outside 0 r0-0 c0-0 tail 0/0/0
b653 client quad into surface 2 ... nz 0 -> 64 of 43056 (delta 64) ... drew 1
```

`nz0 = 0` is the fill's control and it passed, `nz1 = 64` is the quad's own 64x64 corner — the extent
witness is sound and the quad DID draw. But `first` is `0xff800000`, not fo3's `0xffbf8040`.

**Why that dword cannot be attributed to the declare.** Count the draws ahead of the quad:

```
grep -a "F4b: draw id" | head  ->  line 435: draw id 2 ... geom 1242x512/5120 ... first 0xff800000
                                   nine draws precede the quad, the first at line 435
```

The boot's **first** draw is a BAND draw (`geom 1242x512`), and it already wrote `0xff800000`. §7.61-62
established that the FS program is taken once, by the boot's first draw; nothing afterwards reaches it. So
the quad — draw nine — executes whatever program the band installed, and its dword is that program's output.

**And the band's program is not the declared one.** `OP2GPU8916.cpp:8802` writes

```c
kOp2FsProgs[(gOP2BandProg != 0U) ? gOP2BandProg : gOP2FsProg].prog
```

and `draw_band()` sets `gOP2BandProg = A306_BAND_PROG_FRAGCOORD` (line 25335). Every band draw therefore
runs fo4 **by override**, and `gOP2FsProg = 3` never reaches the page for those draws. The declare was
overridden before the pipe saw it.

**This is b654's defect in a new form.** b654 changed `gOP2FsProg` and read a histogram the band produced.
b655 changed the declared program and read a dword the band's program produced. In both cases the variable
that moved was not the variable that ran. The comment above the quad's block had already said so in plain
words — *"THE CLIENT'S QUAD, DRAWN ONCE, AFTER THE BAND'S REPS ARE DONE"*, gated on
`op2_fb_gputest_n >= OP2_FB_GPU_REPS` — which is a statement that this draw is the ninth, written by me, two
boots before I tried to read a once-per-boot latch through it.

**Instrument defect, from the same three numbers.** `changed 0/4096` and `first 0xff800000` are
inconsistent with `nz1 = 64` if the before-image were the post-fill surface: a zeroed box that the quad then
writes would report `changed 4096/4096`. The most likely explanation is that `gOP2DrawBefore` is gathered
before the zero fill has retired, so `changed`, `outside` and the `r0-0 c0-0` extent are all comparisons
against a stale surface and carry no information on this path. `first` and the `nz` witness do not depend on
the before-image and remain valid. Marked as the leading explanation, not as measured.

**b656 — the quad must be the boot's first draw.** The only condition under which a declare can be read is
the one §7.61-62 names: the draw that takes the program. So the band now yields one present: while client
geometry is latched and undrawn the band's rep block is skipped, and the quad's block no longer waits for
`gOP2_FB_GPU_REPS`. If the client never submits, `pending()` is 0 and the band runs exactly as before. The
quad line gains `seq %u->%u` (`gOP2DrawSeen` on both sides of the call) so "it was the first draw" is a
reading: `seq 0->2` is this draw's control plus its surface and nothing before it. No plugin change, so no
3.0 GB system flash.

## §7.213 b662 — THE CPU CAN PAINT THE PANEL. M4's display no longer needs the GPU.

**Result: eight colour bars on the panel, confirmed by the operator's photograph** (red, green, blue,
white, yellow, cyan, magenta, black across the full width of the top 60%), and by the log:

```
OP2 FB: b662 CPU BARS painted 9000 time(s) -- 8 columns x rows 0..511 of 480x854 at bpr 1920, in scanout
```

**Why this was the right question.** `OP2GPU8916.cpp:3950-3980` (b555's own result) had already closed the
FS program question structurally and I re-derived it the hard way over nine boots:

> "three addresses after the first fetch and not one dword moved: **the address does not reach the SP.
> The latch is per BOOT, a property of the part.** What is left is structural -- a second pipe or context,
> or a re-init -- not another register."

Three OBJ_START addresses, each carrying a different program, declared inside the drawing submission, and
the output never moved. **The FS program is taken once per BOOT and no register selects it.** Every boot
from b643 to b661 moved a variable on the writer's side of that latch. b657's single `0xffbf8040` is the
garbage line already flagged in §7.212 (`changed 0/4096`, `0 distinct in 0 changed dwords`, target page
appearing nowhere before it) and not a reprogram effect; b660's ringStart priming was still after the fetch.

**What b662 did instead.** `fSurface` is `op2_surface_create_physical(fPhys, ...)` — LK's framebuffer, the
memory the pipe scans out. `op2_fb_band_fill()` has written into it from the CPU since b590, but every
previous CPU write was immediately overwritten by the GPU's own draw, and every read-back went through a
`civac` that cannot distinguish "RAM holds this" from "the panel shows this". **A CPU-only write had never
been shown to be visible.** b662 paints 8 saturated bars, rows 0..511, at the END of `vsyncFired` so that
nothing in that callback can overwrite them afterwards.

**The panel is 480x854 at pitch 1920, and it is the scanout buffer** — `fPhys != 0`, so the paint is
displayed and not discarded into the heap fallback. That is a smaller mode than the 1242x2208 surface the
GPU band draws into, which is why the bars cover 60% of the screen rather than all of it.

**Consequences.**

1. **The display path is solved independently of the shader pipeline.** Any CPU-rendered content can be
   shown: a console, a logo, a status screen, a framebuffer mirror of the kernel log.
2. **The uniform red screen is now only a GPU-diagnostic artefact**, not a display limitation. It was
   never the reason the UI was absent.
3. **The console is glyph blitting.** No font file is needed — `/System/Library/Fonts` is absent anyway
   (staging 7 of 93 dirs) — so a built-in bitmap font drawn into this same buffer is the whole remaining
   work.

**Format, for anything that paints here:** BGRA in memory. The marker `0xff800000` is A=ff, B=00, G=00,
R=80, so R is bits 16:23, G 8:15, B 0:7, A 24:31.

## §7.214 b663 — "A RE-INIT" IS ELIMINATED, AND THE ELIMINATION NEEDS A RESET PROOF

b555 left two candidates: a second pipe/context, or a re-init. b663 builds the re-init.

**The instrument.** `reinitProbe()` reads `GCC_OXILI_GDSCR` (`0x5901c`), sets `GDSC_SW_COLLAPSE` (bit 0),
polls up to 20 ms for `GDSC_PWR_ON` (bit 31) to drop, clears the bit, polls for it to return, then calls
`op2_c3_ring_reprogram()` — because the collapse took `RB_CNTL`/`RB_BASE` with it and `ringStart()` will not
run a second time (`gOP2C2.ran` is already true). The program override is a NEW single-writer static,
`gOP2FsForceProg`, set to 3 (fo3 = `kIr3FsTelltale`, exclusive `0xffbf8040`). It cannot be `gOP2FsProg`:
that has two writers (`op2_c3_fs_select` is called by both the plugin's declare and the per-arm sweep) and
they fight, which is exactly b658's 1↔2 oscillation.

**The measurement.** `GDSCR 0xa0222000 → 0x68222001 → 0xa0222000`, collapse acknowledged in 0 µs, power
back in 10 µs. The GPU lost 4 draws across the transition and then recovered. With fo3 forced into the page,
**53 post-re-init draws still read `0xff800000`/`0xff800332`, and zero read `0xffbf8040`.**

**So a power cycle of the domain does not reload the SP's instruction buffer.** Of b555's two candidates,
only a second pipe or context is left — or the program is read from a source this driver has never pointed
at.

**The caveat that keeps this honest, and why it is not a formality.** `GDSC_PWR_ON` dropping is the power
REQUEST being acknowledged. It is not proof that the rail fell: a retention state — rail held, registers
kept — produces the same two transitions and the same `GDSCR` values. The restore returned the register to
exactly the value it had before, which is equally consistent with retention. **The conclusion above is only
as good as the reset underneath it**, so it is written here as provisional until b664 proves the state
actually left.

**One line in b663 is garbage and is explained rather than mysterious.** The lone `0xffbf8040` at line 5085
is PRE-re-init, and it reads `changed 0/4096` — nothing was written to the target page, so the value cannot
be that draw's output. Same defect as b657's line: a sample taken from a page that was never populated.

**Method note, because this is the third boot to need it.** A reprogram attempted from inside
`drawPrepare()` — b658 and b659 — WEDGES the submission that follows it, even when armed as a one-shot. That
route is closed; the re-init has to happen between submissions, which is where b663 puts it.

## §7.215 b664 — THE RESET IS REAL, SO §7.214 STANDS

§7.214 ended on a caveat that had to be discharged before anything could be built on it: `GDSC_PWR_ON`
dropping is the power REQUEST, and a retention state — rail held, registers kept — produces the same two
transitions and the same `GDSCR` values. b664 discharges it.

**The instrument, and why it is three writes.** `CP_SCRATCH_REG0` (`0x15e0`) is a full-width R/W register
already used as a control by b295 (`:22113-22121`), so this reuses a measured fact instead of asserting a new
one. The probe does:

- **A** — write `0xa5a5c3c3`, read back. Result: **landed**. If it had not, the register is not R/W and the
  probe is a broken instrument, not a negative result.
- **B** — collapse, restore, read again. Result: **`0x00000000`** — cleared.
- **C** — write a DIFFERENT pattern `0x3c3ca5a5`, read back. Result: **took**.

**C is the part that makes B readable.** "Reads 0 after restore" is also exactly what a dead block returns, so
a cleared register proves nothing on its own. Only because C shows the block writable afterwards can B be
read as a reset rather than a corpse. Without C the test cannot tell "absent" from "never got there", and
this is the same defect that made b654 and b661 unreadable.

**Verdict: `real_reset`.** The oxili domain really goes down and comes back. §7.214's conclusion therefore
stands: **a power cycle of the domain does not reload the SP's instruction buffer.** 722 post-re-init draws
still read page C's marker with fo3 forced. Of b555's two candidates only **a second pipe or context** is
left, or the program is read from a source never pointed at.

**A CORRECTION TO b655's DISCRIMINATOR, FOUND ON THE WAY.** b655 used `0xffbf8040` as "fo3 executed" and
relied on it being a constant with no register read. It is not exclusive: b663 carries `0xffbf8040` at line
5085, **before anything forced prog 3**, with `changed 4096/4096` — a fully written page. So that dword is
also the band's own output, and `first 0xffbf8040` cannot be read as "kIr3FsTelltale executed". b664 counts
the five such lines and explicitly does not count them as fo3. **Any verdict that used this dword as a
positive fo3 witness is ambiguous and should be re-read.**

**Boot health, noted and not caused by this probe.** b664 panics once with
`vm_purgeable.c:1581 purgeable_nonvolatile_count > 0`, after SpringBoard takes a `USER_BREAKPOINT` and exits
with sig 5. b663 carried the same panic twice and 36 `NO SURFACE VERDICT` pipe hangs against b664's 5, so the
probe is not the cause and b664 is the cleaner boot of the two. The panic lands at line 2508, after the
probe's C read at 1682, which is why the harness classifies a panic by POSITION rather than refusing
outright — a panic between A and C would leave a prefix and every reading from it would be void.

## §7.216 b665 — THE ONE-SHOT IS GONE, AND THE CLIENT DRAWS TWICE

Gate (1) of the wallpaper work was: `op2_submit_quad` (`OP2Metal.m:1168`) was gated on `gQuadTried`, so
exactly one client draw per boot reached the kernel and every later one returned immediately. A driver that
forwards one draw per boot renders one frame, forever.

**The change.** The one-shot became a bounded cap, `OP2_QUAD_MAX 16`, plus two counters with different jobs:
`gDrawsSeen` (every draw the plugin is asked to perform) and `gQuadsSent` (how many went on the wire). Every
draw is logged for the first `OP2_DRAW_LOG` (48) and summarised every `OP2_DRAW_SUMMARY` (256) after that,
independently of the `gArgLogs` cap — a count suppressed by a log cap is how b654 measured nothing while
looking healthy. The non-indexed `drawPrimitives:` path is counted too, and is still not forwarded: a draw
with no index buffer needs a submission shape that has never been tested.

**Result — `draws_plural`, with the cap NOT binding.**

```
DRAW #1 indexed type=3 count=6 itype=0 off=320 vb present stride 64 sent 0
DRAW #2 indexed type=3 count=6 itype=0 off=640 vb present stride 64 sent 1
b650 QUAD -> kr 0x0 ok 1 vGot 256 iGot 12 | vBytes 256 iBytes 12 stride 64 count 6 itype 0
b650 QUAD -> kr 0x0 ok 1 vGot 256 iGot 12 | vBytes 256 iBytes 12 stride 64 count 6 itype 0
```

Two draws, both forwarded, both accepted by the kernel (`ok 1`, 256 vertex bytes, 12 index bytes, stride 64).
The second one is the draw the one-shot was throwing away — so **the cap was the limit for exactly one draw,
and raising it proved that rather than assuming it.**

**But the cap did not bind: 2 of 16 submissions were used.** A cap can only be called the limit if it was
reached, and it was not. So the client produced **two draws in the whole boot** — one frame's worth, two
layers at two index offsets (320 and 640) — and then stopped. Nothing draw-related appears after them for the
remaining half of the capture. **The next limit is upstream of the plugin: the present path or the runloop,
not the submission cap.** Raising the cap further would change nothing.

**A second gate is now visible and it is arithmetic, not hardware.** The client-quad witness
(`op2_gpu8916_client_quad_draw`, `OP2Framebuffer.cpp:2596`) requires
`op2_fb_gputest_n >= OP2_FB_GPU_REPS` (8), but the rep loop fires every `OP2_FB_GPU_PERIOD` (1800) vsync
ticks. This boot reached only **`b592 rep 1 of 8`** — one rep, at vsync 2037. Eight reps at 1800 ticks each is
960 s at 15 Hz against a 300 s boot cap, so **`n >= 8` cannot be satisfied in a boot this short**, and the
witness can never fire. That is why there is no `b652 CLIENT QUAD ->` line and no `NOT ARMED` line: the outer
guard was never entered, so neither branch ran. Lowering the gate to the reps that actually happen (or
`OP2_FB_GPU_REPS` to 1) is the next change, and it is one line.

**Also measured, and relevant to wallpaper:** the client's fragment texture binding is still a MISS
(`setFragmentTexture:atIndex:` resolves to a `zero` stub), and of the three textures the client carries, only
one has a surface — `pf=80 1242x2208 surface=0x100a2c2d0 id=2`. The other two are `surface=0x0 id=0`
(`1242x2208` and `194x237`). So even with draws flowing, the fragment stage has no client texture to sample.

## §7.217 b666 — THE WITNESS FIRES; THE DRAW IT MAKES DOES NOT RETIRE

§7.216 found that the client-quad witness could never run, for an arithmetic reason: it was gated on
`op2_fb_gputest_n >= OP2_FB_GPU_REPS` (8), and rep k fires at vsync `1810 + k*1800`, so rep 8 needs 14,410
vsync ticks. b665's capture reached `b592 rep 1 of 8`. The gate was unreachable, and it failed **silently** —
the outer `if` was never entered, so there was neither a `b652 CLIENT QUAD ->` line nor a
`b655 client quad NOT ARMED` line. "The draw did not happen" and "the draw was never asked for" were the same
capture.

**The change.** The witness now waits for `OP2_FB_CLIENT_QUAD_AFTER` (1) rather than the full rep count. What
it needs is "the band has drawn once, so there is a target and the pipe is alive" — tying that to all eight
capture-robustness reps made a capture-length assumption into a correctness condition. The rep loop is
untouched at 8.

**The image now identifies itself.** `b666 gate: the client-quad witness waits for rep >= 1 (b665 and earlier:
8), rep period 1800 ticks` is printed at arming time. The change has no other visible effect, so without this
line a b665 capture would read as a plausible b666 one — b655's defect (an old bundle still on the device
while the log looked healthy). The verdict refuses with `wrong_image` when the line is absent.

**Result: the witness fires.** `b652 CLIENT QUAD -> surface 2 ok 1 fences 0/4 changed 0/0 first 0x00000000
outside 0 r0-0 c0-0 tail 0/0/0 seq 245->246`. The gate arithmetic was the only thing blocking this path.

**But the draw does not retire: `fences 0/4`, `changed 0/0`, extent `r0-0 c0-0`, `tail 0/0/0`.** The pipe
accepted the submission and never completed it. `changed 0/0` is a second, independent reading: the TOTAL is
0, not merely the delta, while the framebuffer's own witness on the same surface reports `of 43056` — so
`drawSurface()` returned an empty result rather than a small one. **The client-quad draw's submission is now
the question, not the gate.**

**A harness defect caught in the act.** The first version of `b666-verdict.sh` treated `ok 1` as "the draw
retires" and printed `witness_fired` over a `fences 0/4` line. `ok` is the call's return value; the fences are
the pipe's own answer. The verdict now requires `fences 4/4` before it will call anything retired, and refuses
with `witness_fired_no_retire` otherwise. This is the "a success flag is not a completion" rule, and it would
have entered the record as a result if the fence check had not been written.

**One boot was unread and was not counted.** b666's first attempt (and its replay) produced no presents and no
reps at all — `b592 M3 armed` fired but no rep did, because the rep loop also requires
`op2_fb_last_shown_id != 0` and nothing presented. Both boots initialised the display identically
(`scanout ON`, `AppleCLCD ... client-ui on`), so the vsync callback simply never ran. That boot says nothing
about the gate, and the verdict refuses on it with `gate_unreachable` rather than reading the absence.

## §7.218 b667/b668 — THE CLIENT-QUAD DRAW WEDGES THE CP, DETERMINISTICALLY

§7.217 left the witness firing into `fences 0/4 changed 0/0 r0-0 c0-0`. Two changes turned that into a
diagnosis.

**b667 — a success flag that was a lie.** `drawSurface()` memsets its `DrawResult`, and when the control draw
does not retire it logged `NO SURFACE VERDICT` and then **`return true`**. So `ok 1` beside an all-zero result
meant "did not crash", not "drew". `op2_fb_client_quad_n` is set from that return value (the b655 repair), so
the one-shot marked itself DONE on a draw that did nothing. It now returns false. b667's capture reads
`ok 0` where b666 read `ok 1`, with the same `fences 0/4`.

**b668 — a failed attempt must not eat the geometry.** The latch was cleared unconditionally after the attempt
("one draw: cleared on both paths"), so the next present found `pending() == 0`, logged NOT ARMED once, and
there was never a second try — the retry the b655 repair was built around could not happen. The latch now
survives a failure, **bounded at 3 attempts** so a draw that always wedges cannot become a per-present wedge
loop (the b560 "flag that never advances" shape). Success still clears immediately.

**Result — `every_attempt_wedged`.** Three attempts, three `fences 0/4`, zero retirements, and each one
`rbbm 0x00000001 busy HI` parked at `CP_WAIT_FOR_IDLE` with the fence memory still holding its `0xdeadbeef`
prefill. **The wedge is deterministic, not a transient early-boot state.** The retry machinery is now correct;
it is the draw that is wrong.

**The cause, read from the source rather than inferred from the symptom.** `gOP2C3Geom` is a SINGLE global
(`:10138`, default `&kGeom64`) that both submissions read while their packets are built (`:12653`, `:12678`,
`:12721`, `:12818`, `:12881`). `drawSurface()` points it at `gOP2DrawGeom`, and under `gOP2ClientGeomOn` that
struct holds the client's **1242x2208**. So the CONTROL draw — whose target is the driver's own 4096-dword
page — is told to rasterise 1242x2208 fragments at pitch 5120 into a 16 KB buffer. The surface draw should use
the client's rectangle; the control draw must stay 64x64. One global cannot serve both.

**This also explains why b653 worked and b666 does not.** b653 measured the client quad through the same
geometry window, but its control draw was not the failing one; the difference since is the ordering of the
witness against the band's own draws. The lesson is the one already in RULES.md: a reading taken from the
writer's side of a shared global is not a reading of the reader's intent.

**Next change, and it is structural:** switch `gOP2C3Geom` to `&kGeom64` before the control submission and
back to `&gOP2DrawGeom` before the surface submission, so each draw is built with its own rectangle. Until
that is done, every client-quad attempt is a 2.7-million-fragment draw into a 16 KB page.

## §7.219 b669/b670 — THE CLIENT'S QUAD NOW RETIRES

**b669 tested the hypothesis and FALSIFIED it.** §7.218 blamed the shared `gOP2C3Geom`: one global serving
both submissions, so the control draw was told 1242x2208 while its target is a 16 KB page. The fix was applied
— `gOP2C3Geom = &kGeom64` before the control `drawInto`, back to `&gOP2DrawGeom` before the surface draw. The
control line came back **byte-identical**: `fences 0/4 changed 0/4096 first 0xcdcdcdcd`. The rectangle was not
the cause.

The change is kept, because it is still correct — the control's stride was already its own (b559) and its
rectangle should be too — but it is recorded here as a fix that did not fix the thing it was written for.

**The timing found it instead.** In b669 all three client-quad attempts sit at lines 8671, 8704 and 8734,
**within 128 lines of `b663 REINIT -- DONE` at 8543.** Every other control draw in that boot retires 4/4. The
first draw after a GDSC collapse/restore is the casualty — and the re-init probe was still running on every
boot, long after b664 had answered the question it exists to ask.

**b670 gates the probe behind `op2reinit=1`,** default off. A diagnostic that has answered its question should
not keep taking a payment out of every boot, and deleting it would throw away the ability to ask again on a
later build. The b666/b667/b668/b669/b670 marker lines print the gate state, so a boot says which of them ran.

**Result — `retired_first_attempt`.**

```
b652 CLIENT QUAD -> surface 2 ok 1 fences 4/4 changed 4096/4096
                    first 0xff800000 outside 1 r0-63 c0-63 seq 246->248
```

- **`fences 4/4`** — the draw retires. This is the first time a client draw has completed in this port.
- **`changed 4096/4096`** — the whole 64x64 window was written, not a corner.
- **`r0-63 c0-63`** — the extent is the full box.
- **`outside 1`** — expected: the measurement window is 64x64 and the quad covers the target.
- **`first 0xff800000`** — page C's texel (0,0), i.e. the boot's latched FS program ran.

**What this closes and what it does not.** The geometry path is now end-to-end: CoreAnimation's own vertex
data, submitted by the plugin, drawn by the kernel, retiring with a full-window write. What it does *not* show
is colour, and that is the known remaining gate — the FS program is taken once per boot (b554/b555, confirmed
by b664), so the fragment stage produces page C's marker whatever the client's shader says. Wallpaper needs
per-pipeline shaders, and after b664 the only candidate left for that is a second pipe or context.

**Method note.** b669's hypothesis was wrong and is recorded as wrong rather than quietly replaced. The
falsification cost one boot and was worth it: the identical control line is what redirected the search to
timing, and timing is what found the real cause.

## §7.220 b671 — THE "LATCHED PER BOOT" PREMISE IS FALSIFIED BY b670's OWN CAPTURE

**The finding, before the experiment.** Re-reading the b670 capture for the wallpaper question turned up two
facts that were in the log and in no conclusion:

1. `b660 FS PAGE PRIMED at ring start -- prog 2 (ca_uber_fragment_lp0_cp0_fo2), expect 40404040` (line 3243)
   wrote fo2 into the FS page before the CP was pointed at the ring, and **no draw in that boot ever produced
   `0x40404040`**. So b660's premise — "the buffer's first load reads this" — is false as written.
2. A 64x64 surface draw at **16454 us** produced `0xffbf8040 x4096` — fo3's constant, uniformly, all six
   spatial samples (`b541`'s histogram, line 4904). **A program this port selects DID reach the pipe.**

(2) is the one measured-positive program event in the port, and it sits in the same boot as 11 control draws
that read `ARM where 99 prog 2` and produced `0xff800000`. Two programs, one boot, same geometry, same target,
same `draw id`. **"The FS program is taken once, by the boot's first draw" (§7.61-62) is therefore not a
description of the hardware; it is a description of every experiment that wrote to the page drawPrepare()
writes.** b554/b555's "the latch is per BOOT, a property of the part" is retracted as an over-generalisation.

**Why the earlier boots could not see it.** b541 wrote the histogram for exactly this question and gated it on
`gOP2DrawSeen < 10`. The client's quad is draw ~242 (b656 `seq 242->244`, b670 `seq 246->248`), so the one draw
whose content decides wallpaper has never had a histogram. Every "the client's quad writes one colour" in this
port is an inference from `first`, not a measurement of the box — the precise defect b541's own comment names.

**b671 — one variable, two values.** The band's own-page mechanism (`op2_band_fs_own()` + `gOP2BandFsDecl`,
honoured by the bind at `:23864` for ANY submission, not only band draws) is what produced (2). b671 offers it
to the client's quad with a **different program in each page**, so the dword identifies which page was read:

| page | program | constant |
|---|---|---|
| `gOP2ShaderFsVirt` (drawPrepare's, always written) | fo3 `kIr3FsTelltale` | `0xffbf8040` |
| `gOP2BandFsVirt` (the page the bind now NAMES) | fo2 `kIr3MovQuarter` | `0x40404040` |

Both are set immediately around the client's `drawSurface()` and cleared after it. Putting the same program in
both pages would have answered nothing — that is the b654/b661 shape, a change to a value the reader may never
consult; distinct programs make the page itself the measurement.

Readings, all distinct:
- `0x40404040` — the SP read the page the bind NAMED. **The program is selectable per draw.** Wallpaper needs a
  real texture-mapping program there, not a second pipe or context.
- `0xffbf8040` — the SP read drawPrepare's page; the DECLARE decided nothing for this submission. The client's
  program is already controllable per draw and the fault is only which index `op2_fs_selected_prog()` returns.
- `0xff800000` — neither. The client's submission is bound by something this boot does not reach, and the fault
  is local to the client path. **Not** "the latch, as expected" — that reading is what this boot removes.

Also changed: the histogram gate now includes the client's quad (`gOP2ClientQuadW > 0`), bounded at two extra
lines per boot. Read-only for the GPU — it changes what the log says, not what the GPU does.

**Verdict harness:** `tools/b671-verdict.sh` — `wrong_image` / `no_attempt` / `no_retire` / `no_histogram` /
`own_page` / `page_a` / `neither` / `unexpected`. It refuses unless the capture is closed and requires
`fences 4/4` before reading any dword, and it reports the top bucket's COUNT as well as its value: a partially
covered box is not a whole-box result.

## §7.221 b671 — RESULT `own_page`: THE FRAGMENT PROGRAM IS SELECTABLE PER DRAW

**The result.** The client's quad, on its first attempt:

```
b652 CLIENT QUAD -> surface 2 ok 1 fences 4/4 changed 4096/4096 first 0x40404040
                    outside 1 r0-63 c0-63 seq 246->248
surface histogram: 1 distinct in 4096 changed dwords -- 0x40404040 x4096
                   r0 0x40404040 0x40404040 0x40404040 rm 0x40404040 0x40404040 0x40404040
control histogram: 1 distinct in 4096 changed dwords -- 0x40404040 x4096
```

`0x40404040` is **fo2 `kIr3MovQuarter`**, the program b671 wrote into the band's private page and named through
`gOP2BandFsDecl`. It is **not** `0xffbf8040`, fo3's constant, which is the program `drawPrepare()` wrote into
`gOP2ShaderFsVirt` for this same draw.

**The confound, and why it is excluded.** If `gOP2FsForceProg = 3` had not taken effect, `drawPrepare()` would
have written fo2 into page A as well (the per-arm sweep leaves `gOP2FsProg = 2`), both pages would have held
`0x40404040`, and the dword would have proved nothing. The control line immediately before the quad settles it:

```
control into the driver's own page 0x91bc2000: fences 4/4 changed 4096/4096
        outside 0 first 0x40404040 (prefill 0xcdcdcdcd) ARM where 99 prog 3 banddecl 1
```

`prog 3` is `op2_fs_selected_prog()`'s own answer, printed by the same draw that produced `0x40404040`. **The two
pages held different programs and the SP read the one the bind named.**

**What this closes.**
- **§7.61-62 is retracted.** "The FS program is taken once, by the boot's first draw" is not a property of the
  MSM8916 SP. It describes every experiment up to b670, all of which wrote only the page `drawPrepare()` writes
  and never named a different address in the same submission.
- **b554/b555's "the latch is per BOOT, a property of the part" is retracted** as an over-generalisation of the
  same set of experiments.
- **"A second pipe or context" is no longer required for wallpaper.** b663 eliminated a re-init; b671 shows the
  address named in the bind is the lever, and it is per draw.

**What it does NOT close.** The box is uniform: `1 distinct`, all six spatial samples identical. A uniform
`0x40404040` is fo2's whole output — a `mov` immediate — so this boot says the program is selectable, not that a
sampling program varies across the quad. Wallpaper still needs (a) a texture-mapping program in the named page,
(b) the client's surface as its `mip[0]`, and (c) a **RAMP** in the histogram, which is the reading that has never
been taken. The band's own draws in this same boot still show both behaviours (`0xffbf8040 x4096` once,
`0xff800000 x4096` 171 times), so the sweep is still writing its own page for its own arms — unchanged and
correct.

**Method note.** Two boots' worth of "the program is latched" collapsed because a capture already on disk
contradicted it: b670's own log has `0xffbf8040 x4096` at 16454 us beside `0xff800000` at 20073 us, same
`draw id`, same geometry, same target. The prior conclusion was not re-tested because it had been reached by
inference from `first` — the exact defect b541's histogram was written to remove, and then gated off for the one
draw that mattered.

## §7.222 b672 — the sampler was never re-checked, and the subject test disagreed with itself

**A task brief arrived asserting that the texture path "selects synthetic texture page C rather than the actual
client IOSurface", and that the missing step was pointing the descriptor at the client's surface. Checking that
against the source and the record, two of its premises are wrong and one is right for a different reason.**

### Premise 1 — "a minimal known-pattern texture test has not been done" — FALSE, done at b633

§7.181 (`pitch_5120`) measured exactly the requested test: three probes at uv 0.15/0.55/0.85 producing texels
(9,0)/(35,2)/(54,3), observed as `0xff800009` / `0xff800223` / `0xff800336`, with the attribution checked
per-row rather than as a set. `TEX_CONST_1.WIDTH`, `.HEIGHT` and `TEX_CONST_2.PITCH` are each decoded at two
distinct values and PITCH is separated from `4 × WIDTH`.

**Page C is a better instrument than the checkerboard/gradient the brief asks for**, and the reason is exactness:
texel (x,y) is the encoding `0xff80yyxx`, so a reading identifies the texel that produced it and a wrong stride
or coordinate is recoverable from the dword. A checkerboard says "wrong"; page C says "you read texel 54,3 when
you asked for 35,2". There is nothing a colour-block pattern can add.

### Premise 2 — "the client IOSurface has never been sampled" — FALSE, b634 did it and got black

b634 pointed the descriptor at surface 2 (1242×2208 at bpr 5120) and the CPU read all three probe pixels
**before** any colour existed:

```
b634 SURF id 2 0x95a65000+0x0 1242x2208 bpr 5120 seg 0xac8000 kaddr 0xfffffff00468b000 read 3/3
     predict by CPU read: (u 0.40 -> texel 496,883) 0x00000000,
                          (0.62 -> 770,1368)        0x00000000,
                          (0.85 -> ...)             0x00000000
```

All three are **zero**. So the surface is GPU-addressable and its physical address is known, but it is black at
every row the band does not itself overwrite. That is not a defect — a home screen with no wallpaper *is* icons
on black — it means sampling the client surface today returns `0x00000000`, which is indistinguishable from "no
sample". A test whose two outcomes print the same dword is not a test. That is why b635 reverted to page C, and
it is still the right call.

### The real blocker, and it is not the texture

Every histogram in b671: **248 of 310 are `1 distinct`; zero have ever shown more than one.** The sampler is
proven (b633), the descriptor is proven, the mip table is proven. What has never happened is a draw whose
sampled coordinate **differs between fragments**:

| route to a per-fragment UV | state |
|---|---|
| fo1 `kIr3SamTex` — UV = `c0.xy` | a constant by construction; one texel per draw |
| fo4 `kIr3FragCoordTex` — UV = `r0 × c2` | needs the fragment coordinate; b643's own discriminator (`0xff80033f` = "r0 IS the coordinate") has never been observed |
| varying (`kIr3FsPosTex` / `kIr3FsVarCol` / `kIr3FsVarTex`) | **wedges the SP** — b605, b608, and b623's *complete* set (§7.163) |

And the register route is **exhausted, not unexplored**: b641 set `HLSQ_CONTROL_1.FRAGCOORDXYREGID` to
`regid(0,0)` = `r0.xy` and `ZWREGID` to `regid(0,2)` = `r0.zw`, which is correct, and `r0` still does not vary.
So the brief's Phase 4 instruction — "prioritize the FRAGCOORD-based path until varying linkage is independently
fixed" — asks to prioritise a path whose only lever is already set correctly and whose target register does not
move. **The most likely remaining root cause is that no per-fragment input reaches the fragment shader on this
port at all**, by either route; the texture is not implicated.

### The defect this boot actually fixes

`b634` wrote the subject test inline and used it for the **descriptor**. The probe constant's own table was
chosen by a **different** test, `gOP2TexSurfPhys != 0`. Those disagree whenever the surface lookup succeeds while
`A306_BAND_SUBJECT_SURF` is 0 — which is **every boot since b635**: the descriptor describes page C (64×4 at
pitch 5120) while `c0.xy` carries the *surface* probes (0.40/0.62/0.85), tuned for 1242×2208.

It has been invisible only because the band runs fo4, which reads `r0` and `c0.z` and never reads `c0.xy`. That
is the b634 comment's own rule being violated by the code beneath it: *the coordinate and the prediction must
come from the same table*. A boot that selects a program reading `c0.xy` would have paired page C's geometry
with surface UVs and produced a `mixed` verdict on a correct descriptor.

`op2_tex_subject_is_surf()` now holds the test once and all four readers call it.

### b672 pre-registered

One variable: the band runs **fo1** (`kIr3SamTex`, UV = `c0.xy`) instead of fo4, so the existing three-probe
rotation reaches the sampler for the first time since b635 — **38 boots in which the sampler was never
exercised**. This is a precondition check, not new ground: every colour conclusion since b635 rests on the
sampler still working, and none of them tested it (b671's `own_page` used fo2 and fo3, which are `mov`
immediates, so it proves the *program* is selectable and says nothing about a fetch).

Prediction, unchanged from b633 and pre-registered before the boot:

| probe | uv | texel | must read |
|---|---|---|---|
| 1 | 0.15 | (9,0) | `0xff800009` |
| 2 | 0.55 | (35,2) | `0xff800223` |
| 3 | 0.85 | (54,3) | `0xff800336` |

Verdict (`tools/b672-verdict.sh`): `wrong_image` / `no_capture` / `no_band` / `no_retire` /
`sampler_partial` / `sampler_wrong` / `sampler_set`. It requires `fences 4/4`, at least 3 band draws (the
rotation cannot visit every probe in fewer), and the `b672:` marker — a b671 capture carries the same band
dwords with fo4, so without the marker the two boots are indistinguishable.

**If `sampler_set`:** the instrument survives 38 boots of driver change and the wallpaper work has a verified
precondition. **If `sampler_wrong`:** every colour conclusion since b635 is built on a broken fetch and the
wallpaper chain restarts from b633.

### b672 result — `sampler_confirmed`: the sampler returns the predicted texel at two distinct UVs

Capture 931,165 B, closed, `fences 4/4` ×132, `fences 0/4` ×0, 10 band draws, one `OP2 PANIC: hard boot cap
300 s` — the software deadline ending boot 1 as designed, not a crash.

The prediction was pre-registered and two of the three probes were observed **exactly**:

| probe | uv | predicted | observed | where |
|---|---|---|---|---|
| 1 | 0.15 | `0xff800009` = (9,0) | **`0xff800009` x4096** | one control histogram **and one surface histogram** |
| 2 | 0.55 | `0xff800223` = (35,2) | **`0xff800223` x4096** | two control histograms |
| 3 | 0.85 | `0xff800336` = (54,3) | not observed | — |

Two distinct texels, differing in **both** x and y, each uniform over all 4096 dwords with all six spatial
samples identical. `0xff800223` in particular cannot arise by accident: page C encodes (x,y) as `0xff80yyxx`, so
y=2 requires `HEIGHT` to be decoded and x=35 requires uv 0.55 to have reached the fetch. **b633's instrument
survives 38 boots of driver change**, and every colour conclusion since b635 has a working precondition.

Probe 3's absence is a harness property, not a fault: the rotation advances on **band** draws while the
4096-dword histograms come from **control** draws inside `drawSurface()`, whose program is `gOP2FsProg` — known
to oscillate 1↔2 through one shared writer. A control draw samples `c0.xy` only when it happens to be fo1, so a
complete set is unreachable by construction on this boot. The verdict reports `sampler_confirmed` with its
coverage rather than a set result with the gaps hidden.

**The first harness run refused this boot as `no_capture`** on a capture the runner had already reported as
931,165 bytes: `=== captured` is written to the runner's **stdout**, never into the ring, and the check looked
only at the ring file. b671's harness had already learned this and checks three places; b672's now does too.

### What this changes about the plan

The wallpaper blocker is **not** the texture path and was never the client IOSurface. It is that no per-fragment
input reaches the fragment shader: `r0` does not carry the coordinate even with `XYREGID` correctly at `r0.xy`
(b641), and the varying path wedges the SP at every configuration tried including the complete set (b623 §7.163).
Pointing the descriptor at the client's surface — the brief's Phase 2 and 3 — would sample one black texel of a
wallpaper-less home screen, which is what b634 already measured.

**The next boot must therefore attack coordinate delivery, not texture sampling.** The cheapest untried lever is
the one register family never read: every program since b639 reads `r0`, and `XYREGID`/`ZWREGID` were set to
`r0.xy`/`r0.zw` on the assumption that the coordinate lands there. A program that writes `r1` to the colour would
show whether the coordinate is delivered to a register no program reads — one instruction, no varying, no state
change.

## §7.223 b673 — the r1 proposal was circular; the instrument that replaces it is a register scan

§7.222 closed with a proposal: "a program that writes `r1` to the colour would show whether the coordinate is
delivered to a register no program reads — one instruction." **That proposal is withdrawn, and the reason
matters more than the retraction.**

`r1` is `kIr3FragCoordTex`'s own `mul` destination (`mul r1.x, r0.x, c0.z`). A program that reads `r1` after
writing it measures its own previous instruction, not the input state. The proposal also shared the defect it
was meant to fix: b639 solved `r0 ≈ (1.0, 1.0..1.5)` through a **sampler**, and a sampler returns one texel, so
`floor(u·W)` cannot separate "the register holds the coordinate" from "the register holds a constant". b643 then
moved the multiplier to `c0.zw`, which changed the scale and not the quantiser — so the "`r0` does not vary"
conclusion of §7.163-7.175 rests on a **quantised** instrument, and no rearrangement of that instrument can
repair it.

**The instrument is the output, not a fetch.** b673 adds `kIr3RegScan` (fo5), which reads `r1.x`, `r2.x`, `r3.x`
and writes them straight to the colour, scaled by `c0.x` = 1/1242, with `mov r0.w, 1.00` as the last
instruction. No sampler, no texel, no floor: the value in the register *is* the byte in the dword.

The channel map is measured, not assumed (b542, b598, `kFsConst`'s own comment): the FS output reaches the dword
as `r0.x → B`, `r0.y → G`, `r0.z → R`, `r0.w → A` — which is why `kFsConst` (0.25, 0.5, 0.75, 1.0) reads back
`0xffbf8040`. So the three probes land in **three different bytes**, and the dword's nonzero-byte pattern names
the register with no decoding:

| dword | reading |
| --- | --- |
| `0xff000000` | `r1.x = r2.x = r3.x = 0` — the coordinate is in none of them |
| `0xff0000xx` | `r1.x` live (B byte); a sweeping `xx` is the coordinate |
| `0xff00xx00` | `r2.x` live (G byte) |
| `0xffxx0000` | `r3.x` live (R byte) |
| `0xff000034` | that register is exactly 1.0 — a default-filled register |
| A ≠ `0xff` | this program did not execute; the page or the bind is wrong |

`A = 0xff` is the program-identity witness, and `0xff000000` appears in no other table entry (fo0 `0xffffffff`,
fo2 `0x40404040`, fo3 `0xffbf8040`, fo1/fo4 page-C texels `0xff800yyxx`), so "the program ran and every probed
register is zero" is a different dword from "the program did not run".

**Every dword is a measured instruction with at most two fields moved.** The base is `mul.f32 r1.x, r0.x, c0.z`
= `0x10120000 0x40C00004` (b643); the moved fields are SRC1 (bits 0:15 — `r1.x` 0x0004, `r2.x` 0x0008,
`r3.x` 0x000c, the same `reg*4 + comp` encoding `mov.f32f32 r0.x, r1.x` uses) and DST (low byte of dword 2 —
`r0.x` 0x00, `r0.y` 0x01, `r0.z` 0x02). SRC2 stays `0x1010`, which b639 **measured** to wrap onto
`kFsConst[0]` = `0x3a5310e7` = 1/1242 — the wrap is the route to the dword this program wants, not an obstacle.
Five instructions, ten dwords: `A306_INSTRLEN` unchanged, the shape §7.149 says the panics in this area are
about.

**The precondition the verdict enforces.** A uniform reading is evidence only if the readback box is wider than
one dword; a 1×1 box makes every program look uniform. The harness refuses `box_too_small` rather than
interpreting it.

**What a negative would mean, and why it is worth a boot.** If all three probed registers read zero, then with
b639's `r0 ≈ 1.0` the fragment coordinate is in **no GPR at all**. That is a far stronger negative than "`r0`
does not vary": it moves the fault from the *register id* to the *generation* of the coordinate, i.e. to
`RB_RENDER_CONTROL.COORD_MASK` and the rasteriser, which is a different part of the pipe with different
levers.

Harness: `tools/b673-verdict.sh`, pre-registered before the flash and validated against a 13-log synthetic
coverage set — which caught two defects in the harness itself (`-le 1` classified "no histograms" as a
too-small box; `sed 's/ distinct//'` left a non-numeric string so a 13-distinct ramp would have reported as
`r1_constant`). Both are fixed; a real boot would have hidden the second behind a plausible answer.

**Status: built, images made (`out/vivo-xnu-b1.img`, `-b2.img`, cmdline 258 B), not yet flashed** — the device
was running XNU and not in fastboot, and this project never power-cycles the operator's phone.

## §7.224 b673/b674 — RESULT: the fragment coordinate is in NO probed GPR

**b673 refused itself, correctly.** Its band ran fo5, the page provably held it (`b637 PAGE 0x91b36000 prog 5
first 0x10100004 0x40c00000 prev 0x00000000 0x20244004`), COORD_MASK was 15 on the band's own stream
(`b637 RBRC 0x0003c260 coord 15 w 1242`), the draws retired `fences 4/4`, and b672's four probe-texel
histograms went **4 → 0** — so the sampler really did leave the band's program. But the output was
`0xff800000`, and that dword is two things at once: page C's texel (0,0), and fo5's own output when
`r3.x` is 621..626 (`R = r3.x/1242`; `0x80/255 × 1242 = 623`). **`R = 0x80` is exactly `A306_TEX_C_MARK`** —
the marker collided with the subject's own encoding, which is a design error in the instrument, not a property
of the part. `tools/b673-verdict.sh` returned `ambiguous_marker` and did not pick the flattering reading.

**b674 resolved it with one field.** `mov r0.w, 1.00` → `mov r0.w, 0.25`, so `A = 0x40`, the one byte page C
cannot forge (every page C texel is `0xff80yyxx`). Everything else is fo5's dword for dword. First run
(`b674a`) captured only 260 KB with `b592 M3 armed` absent, 8 draws and **0 histograms** — a short boot, not a
regression; the tail showed `lsd`/`mstreamd` SIGSEGV, the known rising userspace failure. The re-run (`b674b`)
booted fully: 940,125 B, 253 draws, 310 histograms, `b592` armed, `fences 4/4`.

**THE MEASUREMENT.** Four histograms read `0x40800000`, `1 distinct in 4096 changed dwords`, both from
`control` and `surface` draws:

```
A = 0x40   fo6 executed -- page C cannot produce this byte
R = 0x80   r0.z = r3.x / 1242 = 0.502  ->  r3.x = 621..626, CONSTANT
G = 0x00   r0.y = r2.x / 1242 = 0.00   ->  r2.x < 0.5
B = 0x00   r0.x = r1.x / 1242 = 0.00   ->  r1.x < 0.5
```

**So: `r1.x` and `r2.x` are ZERO, `r3.x` holds a constant near 623, and there is no ramp anywhere.**
`tools/b674-verdict.sh` → `R3_constant`.

**What that closes and what it opens.** With b639's `r0 ≈ (1.0, 1.0..1.5)` from two independent scales, the
fragment coordinate is now measured to be in **no probed GPR**: not `r0` (b639), not `r1`, `r2`, `r3` (b674).
That is a far stronger statement than "`r0` does not vary", and it **moves the fault off the register id and
onto the coordinate's GENERATION**. The register id is not the lever: `HLSQ_CONTROL_1` reports `XY 0->r0.x
ZW 2->r0.z LANDED` (b640) and `COORD_MASK` is 15 on the band's own stream. All three of fd3's conditions are
in place and the coordinate still is not in the register file, so the remaining candidates are the
rasteriser's coordinate path itself and the a306-vs-a3xx difference from the fd3 reference.

`r3.x ≈ 623` is worth a line because it is suspiciously `1242/2`: it is a live, constant register in the FS
register file that no program in this series writes. It is recorded as an observation, not an explanation.

**Harness defects this round cost, and were caught before being believed:**
- b673's classifier swept `0xff800000` into FOREIGN and printed `program_not_run` — a criterion firing on the
  normal path. Now `ambiguous_marker`.
- b674's `A = 0x40` is also fo2's alpha (`0x40404040`), so fo2 passed the identity test and produced a
  spurious `multi_register`. fo2 is now excluded by value. **`A = 0x40` is unique only among the dwords this
  program can produce, not globally** — the lesson is that a marker must be checked against every other
  program's output, not just against the subject.
- `-le 1` classified "no histograms" as a too-small box; `sed 's/ distinct//'` left `"histogram: 13"` so a
  13-distinct ramp would have reported `R3_constant`. Both were caught by the synthetic coverage set, not by a
  boot.

### §7.224a b672–b674: measurement, interpretation, hypothesis — kept apart

Three kinds of statement are made in this area and they must not be conflated.

**MEASURED (b674b, 940,125 B capture, one full boot):**
253 draws, 310 histograms, `fences 4/4` on every judged control draw, four
histograms reading `0x40800000` with `1 distinct in 4096 changed dwords`, and
`b592 M3 armed` present. Decoded through the measured channel map (`r0.x → B`,
`r0.y → G`, `r0.z → R`, `r0.w → A`): `A = 0x40` (the program's own marker,
unforgeable by page C), `R = 0x80` → `r3.x / 1242 = 0.502`, `G = B = 0x00` →
`r2.x < 0.5` and `r1.x < 0.5`. `r3.x` is therefore 621..626 and **constant**.

**MEASURED (b672):** with fo1 (constant UV) the band produced `0xff800009`
(UV 0.15 → texel 9,0) and `0xff800223` (UV 0.55 → texel 35,2) exactly,
`4096/4096` uniform each, `fences 4/4` ×132. Page C's texel `(x,y)` is
`0xff80yyxx`, so a reading is exact and a wrong coordinate is recoverable from
the dword itself.

**INTERPRETATION (follows from the measurements, not beyond them):** the
texture-fetch path works when the UV is a constant. Per-fragment coordinate
values were **not found in the examined registers** — `r0` (b639), `r1`, `r2`,
`r3` (b674). No ramp has ever been observed in any histogram.

**HYPOTHESIS (unproven, and labelled as such):** the coordinate is not being
*generated* into the register file. `COORD_MASK` is 15 on the band's own stream
and `HLSQ_CONTROL_1` reports `XY 0->r0.x ZW 2->r0.z LANDED`, so the two
configuration levers this driver knows about are already set. The remaining
candidates are the rasteriser's coordinate path itself and an a306-vs-a3xx
divergence from the fd3 reference.

**WHAT IS NOT CLAIMED.** The rasteriser is not "broken". Draws retire, coverage
is correct (`changed 4096/4096` over the 64 × 64 box), and fragments are shaded —
a constant colour is produced by every program. What is absent is the
coordinate's arrival in a readable register, which is a much narrower statement
than a dead pipeline, and b675 is designed to narrow it further rather than to
confirm it.

## §7.225 b675 — RESULT `mask_inert`: COORD_MASK has no observable effect

**The experiment.** b674 left one question standing. The coordinate is in no probed GPR, and the driver's only
lever over its *production* is `RB_RENDER_CONTROL.COORD_MASK` — which **every boot ever run has had ON**. So
"the mask is honoured and the coordinate is routed elsewhere" and "the mask does nothing on a306" had never been
distinguishable. b675 alternated the mask across the band's own draws: even band draws keep `X|Y|Z|W`
(`0x3c000`), odd draws clear all four. One variable, same program (fo6, untouched from b674), same geometry,
both groups in one capture. Arm and sweep draws keep the full mask.

**THE MEASUREMENT.** Capture 935,005 B, 9,354 lines, `b592 M3 armed`, 253 draws, 309 histograms, `fences 4/4`,
20 `MASKTOGGLE` lines (10 SET, 10 CLEARED). fo6's own dword — `0x40800000`, the one with `A = 0x40` that page C
cannot forge — appears **exactly twice in each group, and it is the same dword in both**:

| group | fo6 dwords observed |
|---|---|
| `COORD_MASK` SET | `0x40800000` × 2 |
| `COORD_MASK` CLEARED | `0x40800000` × 2 |

**`r3.x` is 621..626 with the mask on and 621..626 with it off. `r1.x` and `r2.x` are zero either way.**
`tools/b675-verdict.sh` → `mask_inert`.

**What that means, and what it does not.** It does **not** prove the bit is ignored by the hardware. It proves
the bit does not reach the registers fo6 reads. The consequence is still sharp: **"turn `COORD_MASK` on" has
never been evidence of anything in this project**, and §7.156–§7.175's reasoning that leans on the mask being
the enable is weaker than it reads. The enable — if there is one — must be sought in `HLSQ`, in PA/SU primitive
setup, or in the a306 divergence from the fd3 reference.

**A HARNESS FALSE POSITIVE, CAUGHT AND KEPT.** The first run of `tools/b675-verdict.sh` returned
`mask_honoured`, and it was wrong. The two sets differed — but only because the CLEARED window had swallowed
223 × `0xff800000`, 62 empty histograms, 16 × `0xff800332`, 2 × `0x40404040` and 2 × `0xffbf8040`: ordinary
control, arm and sweep draws that happened to fall between two CLEARED toggles. The band's own dword was
identical in both groups all along.

The cause is the positional attribution the harness itself documents as its fragile part, and the defect is one
of the project's own named traps: **a criterion that a difference in the *number* of unrelated draws can satisfy
is not a criterion.** The filter now admits only the fo6 family (`0x40` prefix, `0x40404040` excluded because
fo2 is also `0x40…`), and the exact log shape that fooled it is now a regression fixture in the coverage set,
where it correctly returns `mask_inert`.

**Consequence for b676.** Not another mask value, and not another register probe in the same place. The register
file has now been excluded four ways (`r0` by b639, `r1`–`r3` by b674) and the mask has been shown to change
nothing observable. The next experiment has to attack **primitive setup** — PA/SU/GRAS — or find the enable in
`HLSQ` that fd3 sets and this driver does not.

## §7.226 b676 — source analysis: the coordinate that arrives is the TARGET'S CENTRE

**Why there is no boot in this section.** Part 7 of the brief requires source-level analysis before the next
device change. This one produced a result without touching the phone, and it changes what b676 should be. Every
claim below is either quoted from a file in this repo or from a capture already on disk; the one hypothesis is
labelled as a hypothesis.

**THE REGISTER DATABASE IS EXHAUSTED.** `grep -i coord ref/mesa-22.3.6/a3xx.xml` returns **four** fields and no
more: `GRAS_CL_CLIP_CNTL.ZCOORD` (bit 23), `.WCOORD` (24), `RB_RENDER_CONTROL.COORD_MASK` (14:17), and
`UNNORM_COORDS` (31, a texture flag, `a3xx.xml:1677`). There is **no fourth control for fragment x/y**. Three
consequences:

- §7.225's "find the enable in `HLSQ`" branch is closed *by the reference itself*. `HLSQ_CONTROL_1`
  (`a3xx.xml:1116-1121`) carries `FRAGCOORDXYREGID` (16:23) and `FRAGCOORDZWREGID` (24:31) and nothing else
  coordinate-related; `HLSQ_FS_CONTROL` (0x2205) is `CONSTLENGTH | CONSTSTARTOFFSET | INSTRLENGTH` only
  (`a3xx.xml:1090-1094`), with **no fragcoord bit**. There is no hidden enable to find.
- **b654's change could never have delivered x or y.** `a3xx.xml:794` annotates ZCOORD as *"set when
  gl_FragCoord.**z** is enabled in frag shader"*. ZCOORD and WCOORD gate **z and w**. The band sets both; x and
  y are not theirs to gate. b654 was a correct and necessary completion of fd3's three registers, and it was
  never going to produce an x.
- `COORD_MASK` is the only other candidate, and b675 showed it inert.

**THE NUMBER 623 IS NOT A COORDINATE, AND "HALF OF 1242" IS THE INSTRUMENT.** b674 read `0x40800000`, i.e.
`R = 0x80`, i.e. `r0.z ≈ 0.5` from `mul r0.z, r3.x, c0.x`. Three facts that were recorded separately now
combine:

| fact | source |
|---|---|
| the band's target is **1242x256**, the readback window is `box` 64 | capture: `b623 band 1242x512`, `b674 BAND 1242x256`, `box 64` |
| the quad is built spanning `(0,0)..(w,h)` with `w = gOP2M3BandW` | `op2_c3_vb_tri` calls at `:7186-7187` |
| the FS scale constant is `1/w`, **derived from that same width** | `:7191`, `const float w = (float)gOP2M3BandW` |

So `r0.z = r3.x / 1242`, and `R = 0x80` means `r3.x = 621 = w/2` — **the centre of the band's own render
target**, not the centre of the 64-px readback window. And `1 distinct in 4096` says every fragment in that
window reports the *same* value. A per-fragment coordinate inside a 64-px window cannot do that.

**INTERPRETATION (measured, not hypothesised).** The value the fragment program receives is constant across the
primitive and equals the **centre of the render target**. It is a per-primitive position being handed to a
per-fragment stage. That is why no probe of `r0`–`r3` ever found a ramp: there was never a ramp to find, and
`r3.x ≈ 623` was never evidence about the coordinate's *routing* — it is evidence about its *content*.

**A second instrument defect, recorded so it is not repeated.** Because the probe divides by the band width
(1242) while the readback window is 64 px wide, a genuine per-fragment x inside that window would map to
`R = 0..12` — at most 13 of 256 levels. That is not why the current reading is `1 distinct` (13 distinct would
still be 13), but any future coordinate probe must scale by the **readback window**, not the band width.

**HYPOTHESIS (not measured, and the reason b676 exists).** The band's draws run with `VP_XFORM_DISABLE` and
`PERSP_DIVISION_DISABLE` **set**. `A306_D4_CLIP_COORD` is `0x01bb0000`, which contains `0x003b0000` = bits
16, 17, 19, **20, 21**, and the capture confirms the stream carries it: `b654 GRAS_CL_CLIP_CNTL 0x01bb0000`.
fd3 never does this — it writes a real viewport (`fd3_emit.c:665-671`) and lets the transform run, and its
`GRAS_CL_CLIP_CNTL` carries no `VP_XFORM_DISABLE` (`fd3_emit.c:570-582`). The bypass is what lets this driver's
vertex shader write **window** coordinates directly, which is why geometry works. It is plausibly also what
leaves the rasteriser with no per-fragment window position to report, in which case the centre is what is left.

**b676, as designed.** One conceptual change — give the band a real viewport transform instead of the bypass:

1. per-draw clip value `0x01bb0000` → `0x018b0000` (clear bits 20/21 only; ZCOORD|WCOORD and the rest stay);
2. `GRAS_CL_VPORT` (`0x2048`) → `XSCALE w/2, XOFFSET w/2, YSCALE -h/2, YOFFSET h/2, Z 0/1`;
3. build the quad in NDC `(-1,-1)..(1,1)` instead of `(0,0)..(w,h)`.

Pass criteria, **in this order**, because geometry is the closed stage and must not be traded for a coordinate:
`fences 4/4`; then `changed 4096/4096` with the same box; only then the histogram. If geometry survives and the
histogram still reads `1 distinct`, the bypass is **exonerated** and the a306-vs-a3xx divergence becomes the only
remaining explanation — which is a result, not a failure.

## §7.227 b676 RUN 1 — INVALID, and the harness was wrong twice

**This run answered nothing, and the reason is worth more than the run.** It is recorded first, before any
result, because the failure is of a kind this document has already named twice and it recurred anyway.

**What was built.** Three changes, all meant to be one experiment: the band's per-draw clip value
`0x01bb0000` → `0x018b0000` (clear `VP_XFORM_DISABLE | PERSP_DIVISION_DISABLE`), `GRAS_CL_VPORT` → scale
`±w/2`, translate `(w/2, h/2)`, and the band's quad emitted in NDC.

**What actually reached the silicon.** Two of the three. The marker proves the viewport landed —

    b676 VIEWPORT ON band 1242x512 clip 0x018b0000 vp 1142636544 1142636544 1132462080 1132462080 0 1065353216

`1142636544 = 0x441B4000 = 621.0f` and `1132462080 = 0x43800000 = 256.0f`, i.e. `w/2` and `h/2` for 1242x512.
**The vertices did not change.** The band draw lands on surface 2, so it is built by the *client-quad* branch
(`:7173`), which returns unconditionally — the band branch the edit was made in (`:7194`) is dead for this
draw. So the transform was applied to vertices already in window coordinates: `0..1242` read as NDC. The
signature is exact and was in the capture:

    b590 row 128 x 621..1241 ours 0 zero 0 other 621 sent 621 left 0xffab12cd mid 0x40800000 right 0x40800000

`left 0xffab12cd` is b590's own sentinel, still untouched, while `mid`/`right` hold the drawn value: the quad
covered only the **right half** of the row. Window x from 0 to 1242 mapped as NDC lands at
`x·621 + 621`, i.e. 621..∞, clipped to 621..1241. One change had been made in two places and only one took.

**THE HARNESS WAS WRONG TWICE, and both are the project's own named traps.**

1. *The subject was never measured.* `0x40800000` — fo6's dword — appears in **zero histograms** this boot.
   The surface histograms present were `0x40404040` (fo2), `0xff800000` (page C) and `0xffbf8040` (fo3).
   The first harness took every `surface histogram:` line and reported the widest, so it read **fo3's** dword
   and printed `centre_survives`. That is "**a marker must be checked against every other program's output,
   not just the subject**" — b673 and b674 died of it, and it was written into `RULES.md` afterwards.
2. *A criterion a change in the number of unrelated draws can satisfy.* The first version of §7.226's
   instrument note said a ramp inside the 64-px window would show as 13 levels. True, and irrelevant here:
   the harness never checked that the dword it read could have come from the program under test.

**FIXES, both in the tree before the next boot.**

- `tools/b676-verdict.sh` now requires the reading to be in **fo6's family** (`0x40` prefix, `0x40404040`
  excluded by value) and returns `no_subject_histogram` otherwise. Re-run against this log it refuses, and
  names the dwords it saw.
- The vertex branch now carries the **same predicate** as the viewport (`gOP2FsArm == 0 && band requested`),
  copied rather than factored so the two sites cannot drift, and it logs `b676 NDCVERTS` **once** — so the
  capture states which path the vertices came from, which is what was missing.
- `b676 VIEWPORT ON` no longer embeds the phrase `changed 4096/4096`; a marker that contains a criterion's
  literal is a trap for the next harness that greps for it unscoped.

**The rule this run adds.** *A change that must be made in two places is not one change until a log line proves
both took.* The viewport said it had landed; nothing said the vertices had not.

## §7.228 b676 RUN 2 — RESULT `centre_survives`: the bypass is exonerated

**What changed from run 1.** Exactly one thing: the band's vertices. The client-quad branch now carries the
same predicate as the viewport (`gOP2FsArm == 0 && band requested`) and emits NDC, and it logs `b676 NDCVERTS`
once so the capture states which path the vertices came from. Nothing else moved — same program (fo6), same
box, same readback window, same target, same 90 s capture.

**THE PRECONDITIONS, all four, before any number was read.**

| check | evidence |
|---|---|
| the image is b676 | `b676 VIEWPORT ON band 1242x512 clip 0x018b0000 vp 621.0 621.0 256.0 256.0 0 1.0` |
| the **vertices** took the NDC branch | `b676 NDCVERTS band 1242x512 -- client-quad branch emitted NDC (-1..1)` |
| geometry survived, and this time it genuinely did | 40 `b590 row` scans, every one `x 0..1241 … sent 0`, **zero** rows with `left 0xffab12cd`; `b587 M3 … changed 4096/4096` |
| the subject was measured | `surface histogram: 1 distinct in 4096 changed dwords -- 0x40800000 x4096`, twice |

Run 1 had failed three of those four. The geometry check is the one that matters most: run 1's capture still
contained `left 0xffab12cd` with the sentinel alive, and this run contains none.

**THE MEASUREMENT.** With a real viewport transform (`VP_XFORM_DISABLE` and `PERSP_DIVISION_DISABLE` cleared,
`GRAS_CL_VPORT` mapping NDC -1..1 onto 1242x512) and vertices in NDC, fo6 still writes **`0x40800000`**,
**1 distinct in 4096**, in both readings. `tools/b676-verdict.sh b676r2` → `centre_survives`.

`0x40800000` is the **same dword b674 measured** with the bypass in place. The FS scale is still `1/w` with
`w = 1242`, so this is still `r0.z ≈ 0.5`, i.e. `r3.x ≈ 621 = w/2` — the centre of the render target, unchanged
by a change to the entire window-coordinate pipeline.

**What that means.** The `VP_XFORM_DISABLE` bypass is **exonerated**: it is not what deprives the fragment
stage of a per-fragment position. That is a real result — it removes the last mechanism this driver could vary
through the registers, and it was the hypothesis §7.226 named as the one worth a boot.

**What it does not mean.** It is not evidence that a306 has no fragment coordinate. It says that through this
instrument — fo6, three `mul`s against `c0.x`, a 64x64 readback window inside a 1242x512 draw — the value is
constant. Two candidate readings remain, and they are now the only ones:

1. **the coordinate is not being generated** for this primitive at all, because of something outside the
   register set this driver writes (the a306-vs-a3xx divergence); or
2. **the instrument cannot see it** — `0x40800000` is a `mul` of `r3.x` by `1/1242`, and if the value were
   delivered to a *different* register than `r3`, the program would not show it. `r4`–`r15` have **never been
   probed**; b639 closed `r0` and b674 closed `r1`–`r3`.

**The distinction that decides b677.** Those two readings differ in one testable way: if the value is being
written anywhere, a program that reads `r4`–`r15` will show it; if nothing is written anywhere, every one of
them will return the same constant. That is a register scan — but of registers that have never been scanned,
which is not the thing §7.225 ruled out.

**A pattern worth naming.** b675 and b676 are the same result in different clothing: a configuration change
that the documentation says must matter, producing a byte-identical output. When two independent levers both
produce `0x40800000`, the prior should shift from "the next lever" to "the value is not coming from where the
lever acts".

## §7.229 b677 RUN 2 — harness REFUSES (`partial_measurement`); the capture still contains a result and two instrument defects

**Build and preconditions.** Build 3, `BUILD_EXIT=0`, `MK_EXIT=0`; the image identifies itself with
`b677 SCAN r4-r12 + DISCRIM -- fo7/fo8/fo9 scan r4-r6/r7-r9/r10-r12, fo10 reorders r1-r3 to test the regid`.
`tools/cycle.sh 90 out/b677-cycle.log` → `CYCLE_EXIT=0`, `=== captured 959901 bytes`, a full-size capture
(9,628 lines) comparable to b674b's 940,125 B. The verdict's first five gates all passed: image, closed
capture, 1,024 `control:` lines with `fences 4/4`, band draws, `changed 4096/4096`, and **all four** programs
(`fo7` ×3, `fo8` ×3, `fo9` ×2, `fo10` ×2) with explicit `b674 BAND … src1` lines naming every register read.

**THE VERDICT IS A REFUSAL, NOT A FINDING.** `tools/b677-verdict.sh b677` →
`partial_measurement -- 2 of 4 marker families produced a histogram ( 60:1 70:1 )`. Only **five**
`surface histogram:` lines were emitted in the whole 90 s capture: `0xffbf8040`, `0xff800000`,
`0x60800000`, `0x70800000`, `0x40404040`. `fo9` and `fo10` retired, filled the box, and were never
histogrammed. Under the rule "a missing histogram is not a constant reading", the harness is right to
refuse, and `r10`-`r12` cannot be called measured *by that instrument*.

**WHAT THE CAPTURE NEVERTHELESS CONTAINS.** Every band draw's readback is logged independently of the
histogram emitter, and the full-surface `b590` scan prints the distinct dword set over the whole
1242x512 surface. Each of the five presents reports **exactly two dwords, 317,952 dwords each** — the
two band heights — so every one of the four programs produced a **uniform** colour over its entire band:

| program | registers named by its `src1` dwords | `b587 … first` across the boot | full-surface scan |
|---|---|---|---|
| fo7 | r4, r5, r6 (`0x10100010/14/18`) | `0x60400000` ×2, then `0x60800000` | `60400000/317952` ×2, then `60800000/317952` |
| fo8 | r7, r8, r9 (`0x1010001c/20/24`) | `0x70400000` ×2, then `0x70800000` | `70400000/317952` ×2, then `70800000/317952` |
| fo9 | r10, r11, r12 (`0x10100028/2c/30`) | `0x80400000` ×2 | `80400000/317952` ×2 |
| fo10 | r1, r3, r2 (`0x10100004/0c/08`) | `0x90400000` ×2 | `90400000/317952` ×2 |

The `A` byte in each case is that program's unique marker, so attribution is by value, not by position.
**No reading in any program, in any cycle, shows more than one dword inside its band.** There is still no
per-fragment ramp — not in r4-r6, r7-r9, r10-r12, nor in the r1/r2/r3 reorder.

**A live value did change, but between draws, not across fragments.** Cycles 1 and 2 give `R = 0x40`
for *all four* programs; cycle 3 gives `R = 0x80` for fo7 and fo8 (the two histograms confirm
`0x60800000 x4096` and `0x70800000 x4096`). With the FS scale `1/1242`, that is a change from ≈311 to
≈621 in the register read by the third `mul`. It is a real change in a register that was never probed
before this boot, but it is **constant within each draw** — a per-draw value, not a fragment coordinate.

**INSTRUMENT DEFECT 1 — histogram emission is not a precondition a draw controls.** Four programs ran
and retired; only two were histogrammed. A verdict that requires four histograms is correct to refuse,
but it cannot serve this experiment until the emitter is made to cover each attributed draw. The fix is
not to weaken the criterion after seeing the data: `b587 first` alone is exactly the reading b655 showed
to be ambiguous, so any successor harness must pair it with the full-surface distinct-dword count that
is already in the same capture. That change must be made and fixture-validated **before** another boot.

**INSTRUMENT DEFECT 2 — the discriminator was mis-specified, and its premise was unstable.** The
`kIr3ScanDEF` comments claim `0x10100004` reads r3 and `0x1010000c` reads r1. Under the measured encoding
`regid = 4*reg`, they read **r1 and r3 respectively**; the program actually reorders fo6's (r1,r2,r3)
into (r1,r3,r2). Consequently the two outcomes written into `tools/b677-verdict.sh` — `0x90000080` for
"honoured" and `0x90800000` for "ignored" — were both wrong (the correct pair, at b674's values, is
`0x90008000` and `0x90000080`). The observed dword, `0x90400000`, is neither. It is also not a fair test:
b674's r1/r2/r3 values were measured in **earlier draws**, and this capture itself shows the third `mul`'s
source changing between cycles. A discriminator must carry its own simultaneous reference from the same
draw; comparing against a value from another draw or another boot is not a comparison. **Whether SRC1's
regid selects a register remains an open question**, and every scan conclusion that depends on it is
still provisional.

**Net result.** b677 does not close the register scan. It adds three things: r4-r12 have now been read for
the first time; all four readings are uniform over 1242x512 with no ramp; and a live per-draw value is
visible in the registers the third `mul` reads. It also names the next instrument requirement — a
simultaneous in-draw reference and full-surface attribution — before any further verdict is trusted.
