# Touch controller bring-up — S3202 on the vivo Y21L

Recorded 2026-11-25. Everything below is measured on hardware, not inferred from
a datasheet. If this work ever has to be redone, start here.

Git: branch `msm8916`, tag **`touch-bringup`** (= `ee949da`). The tag is the
complete, working state. Built images are kept in `out/keep/`:

    out/keep/b1-touch-ee949da.img     boot 1 (no USB console, logs to ramoops)
    out/keep/b2-touch-ee949da.img     boot 2 (replays boot 1's ring)
    out/keep/kernel-touch-ee949da.bin the kernel those were built from

Rebuild from scratch: `./tools/build-xnu-msm8916.sh`, then
`CMDLINE='...' ./tools/mkimages.sh` with the argument set at the bottom.

## 1. The part

Synaptics **S3202**, RMI4, I2C address `0x20`, on the vivo's bit-banged bus.
The DT has two nodes at `0x20`; the active one is `rmi_i2c@20`
(`compatible = "synaptics_3202"`), **not** `synaptics@20`, which is
`status = "disabled"` and uses a different rail (l17 — a decoy).

Identity confirmed from the silicon: ASCII at register `0x9B` reads
`73 33 32 30 32` = `"s3202"`, inside F01's 14-byte query block. F01 query at
`0x90` reads `01 e0 00 00 …` → manufacturer `0x01` = Synaptics.

## 2. The two things that cost the most time

**Single-byte register addressing.** RMI4 over I2C on this part takes a
*one-byte* register address. The 2-byte `[page, register]` form returns all
zeros — a complete, silent null result. Measured side by side:
`MAP0[2byte] = 0/256` non-zero, `MAP0[1byte] = 136/256`. Page selection is a
separate write to register `0xFF`; the page register is **sticky**, so it must
be selected once and the sampler must otherwise stay read-only.

**The F11 record offset.** With 10 fingers the data block starts with
`DIV_ROUND_UP(10,4) = 3` finger-state bytes, so the 5-byte absolute record
begins at **byte 3**, not byte 1:

    X = (b3 << 4) | (b5 & 0x0F)
    Y = (b4 << 4) | (b5 >> 4)
    Z = b7

Reading from byte 1 gives `X_low = Y_low = 0` forever. Sensor max is
1120 x 1993 (`ts-dimension 0x460 x 0x7c9`), confirmed by corner taps:
TL (75,77), TR (1104,67), BR (1085,1880), BL (46,1880). No axis swap or
inversion; Z tracks pressure.

## 3. Power

The RPM SMD client is built for MSM8916 and votes both rails at 1.8 V:

    l16 = VDD_ANA
    l6  = VIO (vcc_i2c)

Both must be enabled *and* voted for voltage. Boot signature measured:
NACK at 3/8/15 ms, ACK from 30 ms, ATTN low by 60 ms.

### LDO6 must never be disabled — it is the DSI I/O rail

The bring-up originally power-cycled both rails before each probe:

    op2_rpm_set_enable(OP2_RPM_RSC_LDOA, 16, false);
    op2_rpm_set_enable(OP2_RPM_RSC_LDOA,  6, false);   <-- NEVER DO THIS
    IOSleep(150);
    ... re-enable both at 1.8 V

That runs four times per boot (sequences A/B/C/D) plus once in the
bring-up. **LDO6 is not a touch rail**, whatever `vcc_i2c` suggests.
Resolved from `vivo.dtb` (phandle `0x61` = `8916_l6`):

| consumer | property |
|---|---|
| `qcom,mdss-dsi-ctrl` | `vddio-supply` — DSI controller I/O |
| `qcom,mdss_dsi_pll` | `vddio-supply` — DSI PLL I/O |
| `rmi_i2c@20` | `vcc_i2c-supply` — touch |
| `TMD2771`, `lis3dh`, `yas533` | `vddio` / `vio` |

Dropping it kills the DSI link after the kernel has already initialised
the panel, and nothing restores it: **this driver is the only code in the
tree that votes LDOA 6 or 16**, so the display driver inherits the
bootloader's state and never re-establishes what we drop.

By contrast `8916_l16` has exactly one consumer in the whole tree — this
node's `vdd_ana` — so cycling it is safe, and the ATTN-with-the-rail-down
diagnostic stays valid because the chip still loses `vdd_ana`.

The failure is deceptive. B255 (unpatched) shows a *normal* handover —
`presents=2280`, `dst_nz` 2→82, 304 digitizer posts with 0 drops and
`head==tail`, sampler alive at `f01=0x81` — while the operator sees the
progress bar frozen at the end. Same software milestone as the working
pre-touch build, same panel-buffer contents, nothing on the glass. That
gap is the DSI link, and it is why every touch-era boot looked like a
handover failure.

The kernel now logs, once per boot, which policy ran:

    VivoTouch: RAILS l16=VDD_ANA(cycled) l6=DSI-IO(kept ON) -- LDO6 is never disabled

If the panel is dark and that line is absent, the wrong kernel was
flashed — do not go hunting for a new cause.

## 4. PDT map (page 0, walking down from 0xE3)

    0xE3: query=0x90 cmd=0x85 ctrl=0x51 data=0x13 intr=1   fn=0x01  F01
    0xDD: query=0xAD cmd=0x86 ctrl=0x57 data=0x15 intr=33  fn=0x11  F11 2D
    0xD7: all zero                                                 end

An all-zero PDT is *not* success: function 0 is the end-of-table marker, so
require a real function number before believing the part answered.

## 5. Delivery path — proven end to end

    F11 sampler thread -> op2_digitizer_post() -> postDigitizerEvent()
        -> IOSharedDataQueue -> backboardd

The sampler reads 16 bytes at `0x15` every 120 ms (after reading F01 data at
`0x13`, which is what clears ATTN) and posts through the digitizer service.

Proof that delivery works, rather than that we merely enqueued:
`op2_digitizer_queue_probe()` maps the queue into the kernel and prints its
head/tail. Measured (B250):

    posts=0  head=0    tail=0
    posts=2  head=480  tail=480
    posts=4  head=960  tail=960

head advances by exactly 480 bytes per two records and stays equal to tail, so
the queue is fully drained, and backboardd is the only task that ever mapped
it. **Do not re-litigate "are events delivered" — measure downstream instead.**

Note: this XNU has no `IOMemoryDescriptor::getBytesNoCopy()`; use
`md->map(kIOMapDefaultCache)` and cache the `IOMemoryMap`.

## 6. HID user-client selectors (settled by ABI shape, B247)

    sel 0   in=1 out=0            Open
    sel 1   in=1 out=0            Close (clientClose() follows immediately)
    sel 14  in=0 out=2            GetElementCount
    sel 15  in=1 out=0 sOut=96    GetElements
    sel 2   in=2 out=0, 60-byte structure both ways, scalars (3,0)

Selector 2 is **not** Close, and it is the last call backboardd makes. The
reference port's `externalMethod` is byte-identical to ours and its touch
works, so an empty answer to selector 2 is not what stops backboardd.
`op2_dig_log_shape()` prints all of this on the first four calls per selector.

## 7. Boot-arg gating (this bit made a working system look broken)

`op2_autoinput`:

    0  off
    1  wake-only
    2  full test script
    3  iPhone X gestures
    4  unlock hunter      <- drives SpringBoard off the boot logo
    5  read-only touch-bus probe
    6  setup advancer
    7  observe only

`op2_touch_probe()` is what starts the F11 sampler, and it used to be reachable
only through mode 5. So mode 4 (visible UI) and real-finger reading were
mutually exclusive. It is now a one-shot called for every non-zero mode, and
the synthetic centre tap is gated to mode 5 so it cannot fight the hunter.

Also: `op2fb_hz` now defaults to **15**, matching its own comment. It used to
default to 60, which means a full 1242x2208 → 480x854 downscale every 16.6 ms
at 800 MHz. Every boot that ever showed a usable UI passed `op2fb_hz=15`.

## 8. Warning about `panel_nz`

`panel_nz` samples `fPixels`, but with `op2fb_scanout=1` the pipe points at
`direct_phys` instead, so it reads a **stale shadow buffer**. A black
`panel_nz` is not evidence that the panel is black. The home screen takes the
VIG0 hwscale path and never writes `fPixels` at all. Use the photo, or the
ASCII dump of the *presented surface*.

## 9. Known-good cmdline

    -v debug=0x14e serial=3 cpus=2 op2_deadline=700 op2_maxboot=720 \
    op2_dump_at=700 cs_enforcement_disable=1 launchd_unsecure_cache=1 \
    op2fb_scanout=1 op2fb_keepon=1 op2fb_hz=15 op2_autoinput=4 \
    rd=emmcroot0 emmcroot=system emmcrw=1

226 bytes. `boot_args.CommandLine[256]` refuses anything over 255, so
`op2fb_double` and `op2fb_client_ui` are omitted — both already default to 1.

That is the touch-era line, where one image served both boots. Since then the two
boots carry **different** caps (boot 1 runs long enough to interact, boot 2 only long
enough to replay the ring): b1 `op2_maxboot=900 op2_deadline=880` = 238 bytes, b2
`60`/`50` = 236 bytes, `op2_dump_at` dropped. Check the byte count in the pack output
every time — a stale number here has already cost one failed pack.
