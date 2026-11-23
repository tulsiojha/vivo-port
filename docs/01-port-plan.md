# Port plan — milestones and gates

The reference port's boot chain (LK → shim → XNU → launchd → SpringBoard) is
the template. Each milestone has an exit criterion that must be observed on
hardware before the next one starts. No flashing of modem/persist/boot
partitions; use `fastboot boot` where possible.

## Status (2026-11-23)

**M0, M1, M2 closed. M3 closed. M4 in progress.**

M3's exit criterion — launchd as PID 1 with core daemons exec'ing — is observed
on hardware (B163):

```
hfs: mounted root on device b(2, 0)
load_init_program: attempting to load /sbin/launchd
OP2 TASK: pid=1   launchd      n=4
OP2 TASK: pid=46  SpringBoard  n=2
OP2 TASK: pid=50  backboardd   n=14
```

Two deviations from what M3 originally specified, both deliberate:

- Root is the **system partition (p23)**, not `userdata` (p33) — boot args
  `rd=emmcroot0 emmcroot=system emmcrw=1`. The plan proposed p33 because 3 GiB
  looked tight, but the tree fits with ~430 MiB free. p33 is still unused; see
  the disk-space note below.
- The launchd job cache is not installed; daemons run with
  `cs_enforcement_disable=1 launchd_unsecure_cache=1`.

M4 is open. The framebuffer path works end to end — SpringBoard allocates and
presents a 1242×2208 surface, our driver scales it down to 480×854 — and
userland has drawn exactly one thing into it: the Apple boot logo at its native
194×237, centred. Nothing follows it, so the panel shows a logo and never a lock
screen. Exit criterion (**visible lock screen, touch acknowledged**) is not met.
The current blocker is described at the end of M4.

Disk headroom is a live constraint: the volume burns ~4–15 MiB per boot, so the
~430 MiB free is 30–100 cycles of runway. Mounting `userdata` as `/private/var`
(the way Apple splits system/data) removes the cliff and is worth doing before
long-running M4 work.

## M0 — AArch64 entry + visible shim diagnostics ← done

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

## M3 — storage and root filesystem ← done

**Interim gate (done): ramdisk root.** Getting a filesystem mounted before any
eMMC work separates filesystem bugs from storage-driver bugs — an HFS failure
on a ramdisk would have failed identically on eMMC, and would have been
misattributed to the driver. `tools/mkpayload.py --ramdisk IMG` already
supported this: it appends the image after the kernel, extends `kernel_end`,
and adds a `RAMDisk` property to `/chosen/memory-map`, which
`IOFindBSDRoot` turns into `/dev/md0`. Because the shim sets
`topOfKernelData` above the ADT and the ramdisk sits below it, the region is
reserved from XNU's free-page range with no extra work. Boot with `rd=md0`.

Remaining for this milestone:

- Adapt `bsd/dev/op2_emmc.c` → `msm8916_emmc.c`: base `0x7824900`,
  CMD18 multi-block reads, CMD12 abort, retries.
- Build a journaled HFS+ root image from the IPSW's system DMG; write it to
  the `userdata` partition (p33), mount as `/` read-write.
- Install launchd job cache (`xpcd_cache.dylib`) for the daemons, with
  `cs_enforcement_disable=1`, `launchd_unsecure_cache=1`.

**Exit criterion:** `/sbin/launchd` runs as PID 1 and core daemons exec.

## M4 — display, input, console (first frame) ← in progress

- Framebuffer: adapt `OP2Framebuffer` to MDSS/NT35510S geometry and fb
  `0x83000000`; keep continuous splash alive with a software vsync.
- Digitizer: Synaptics RMI4 3202 on I²C-5 `0x20`, map 480×854 coordinates to
  HID digitizer events; buttons via qpnp_pon.
- USB serial (ChipIdea) as the primary log channel so no adb is needed;
  ramoops as backup.

**Exit criterion:** a visible iOS lock screen; touch input acknowledged.

### Where M4 stands (B163)

The display pipeline is proven up to the last step. SpringBoard allocates and
presents a 1242×2208 surface, backboardd notifies (types 3 and 5), and our
driver copies it down to the 480×854 panel:

```
OP2 FB CP: copy=2 skip_src=0 skip_bounds=0 surf=1242x2208 bpr=5120 off=0x0 len=0xac8000 dst_nz=4
OP2 FB: userland content bbox x 524..717 y 929..1165 in 1242x2208 (29457 px)
OP2 FB: copy 1242x2208 -> 480x854 stride 1920 dst_nz=4/412
```

The surface is genuinely open and readable (11.3 MB, `kernelAddress()` valid,
bounds check passed, zero skipped copies), and it is **not** empty. It contains
one 193×236 blob of 29457 pixels, dead centre — the Apple logo at its native
194×237. That is userland's own draw, not our splash: the splash is painted into
`fPixels` (the 480×854 panel buffer) at 74×90, while this bbox is measured on
the client surface at 1242×2208. So ProgressUI rendered the boot logo 1:1 and
then stopped, which is why the panel looks unchanged — the two logos are the
same asset at the same relative size.

SpringBoard is not hung either: it is idle in a plain `mach_msg_trap` receive
with no trapped-message block, and still exchanging messages (~40 `OP2 SBMSG`).
The system is not collapsed to three processes — `OP2 TASKDUMP: begin, 64
task(s)` — the dump just prints a hardcoded whitelist (SpringBoard, backboardd,
launchd). The open question is **what should be telling SpringBoard to leave the
boot logo**, not who failed to answer it.

That question is the successor to the long-running "dead XPC peer" hunt, which
is now closed: the peer was `mobileactivationd`, dying at a startup branch this
port already had a patch for but had never applied to the image (see
`tools/mkroot-hfs.sh`). With the patch it survives a whole capture — 0 exits,
0 traps, against 8–22 SIGTRAP deaths per boot before.

### Reference comparison (OnePlus 2, read 2026-11-23)

Our M4 corresponds to the reference's M6 → M7, not to its M4. Its lock screen
(M19) came only after Metal; we do not need Metal for a first frame, because the
reference's own blank-screen root cause was the opposite: with `metal=2` the
`AGXAccelerator` stub made CoreAnimation encode hardware command buffers and
produce black surfaces (`nz=0`). `metal=0` and the CPU rasterizer is the working
configuration, and that is what we run.

The reference fixes that could plausibly have been missing here were all checked
and are already present: `kOP2SurfaceRelease` (selector 1) really frees,
`kOP2FBSurfaceIsReplaceable` (selector 49) returns 1, `kOP2FBGetDisplaySize`
and `kOP2FBSupportedFrameInfo` both report 1242×2208, and the carveout is 12 MiB
× 3 slots for 11.3 MiB surfaces.

That check was scoped to the framebuffer IOKit selectors, and an earlier
version of this paragraph generalised it to "M4 is not a case of a known fix
that was never ported". That generalisation was wrong. The reference's *rootfs*
bring-up set in `tools/mkop2root.py` — SpringBoard's setup/bricked/lockdown
branches, the activation ark, `disabled.plist`, the FrontBoard schema — has
never been applied to this image; `tools/mkroot-hfs.sh` carries only four of
its steps. B164 showed none of that is the current blocker (see below), but the
gap is real and is now ported in selectable stages by
`tools/mkroot-patch.py`.

The one thing the reference had that this port did not is **userland logs**.
Its SpringBoard evidence is all `|SpringBoard|` lines, and its decisive sequence
is a checklist we can now compare against directly:

```
|SpringBoard| [FBSDisplaySource 1-1] initialized <FBSDisplayConfiguration: ... 414x736@3x>
|SpringBoard| Entering FBSystemAppMain()
|SpringBoard| [com.apple.springboard] Bootstrap complete with label: com.apple.SpringBoard
|SpringBoard| [BKSSystemApplication] Bootstrapping complete!
|backboardd|  System app connected: <BKSystemApplication: com.apple.springboard>
|backboardd|  Locking backlight to current value:YES
```

### What B163 says SpringBoard is doing

Three independent kernel-side facts, all from B163:

- `OP2 ULOGCNT: sb_w=0 sb_s=0` — SpringBoard has made **zero** `write()` and
  zero `sendto()` calls. It is parked before its own first log statement, which
  is why the reference's checklist above cannot be matched yet.
- `n=2` threads. The reference's SpringBoard had a full thread set.
- Its XPC traffic names exactly 16 services: notify, cfprefsd, logd,
  `com.apple.springboard`, keybagd, managedconfiguration, purplebuddy. **No
  backboardd, no FrontBoard, no CARenderServer, no iohideventsystem.** A process
  that has not connected to backboardd cannot be waiting on it.
- `OP2 PORT: rcv ... owner=[SpringBoard] q=0/5` — it is blocked *receiving* on a
  reply port it owns, i.e. waiting for an answer to something it already sent.

So the open question is now narrow and answerable: **which FrontBoard/BackBoard
call is it in when it stops**, and has it even loaded those frameworks.

### B164: the parked call, apparently named

B164 narrowed it to a synchronous `bootstrap_look_up2` issued from
AttentionAwareness during client construction:

```
OP2 SEND[4]: rmt=1799 loc=3331 id=0x10000000 sz=224 bits=0x131513 \
    name=com.apple.AttentionAwareness dstowner=[launchd] <=REPLY-WAIT
OP2 PORT: dst port=... owner=[launchd] th=5 kot=0x0 q=0/128 nm=2307
```

```
#0 libsystem_kernel.dylib + 0x180f4      mach_msg_trap
#1 libdispatch.dylib     + 0x17884
#3 libxpc.dylib          + 0xa91c
#4 Foundation            + 0x230828
#7 Foundation            + 0x236320
#8 AttentionAwareness    + 0x9a40
#12 AttentionAwareness   + 0x90fc
#15 AttentionAwareness   + 0x908c
```

The lookup went to launchd and launchd did not answer: its queue was empty
(`q=0/128`), so it consumed the message and is holding the reply, which is what
launchd does for a name that is registered but has never been checked in.
`com.apple.AttentionAwareness` is registered in
`com.apple.backboardd.plist`'s `MachServices`, which made "backboardd is the
peer that never checks in" the natural reading.

**That reading is wrong.** See B165.

### B165: the plist probe, and why the name was wrong

One system change: `M4_STAGES="attention logs"` removes
`com.apple.AttentionAwareness` from backboardd's `MachServices` (see
`tools/mkroot-patch.py`). A missing service is a normal, handled condition —
the lookup fails immediately with `BOOTSTRAP_UNKNOWN_SERVICE` — whereas a
registered-but-never-checked-in one blocks forever. `logs` is diagnostic only:
SpringBoard's stdout/stderr go to `/dev/console` with `CFLOG_FORCE_STDERR=1`,
the reference's own configuration.

The flashed plist verifiably lost the name (19 `MachServices` left, and no other
plist in `LaunchDaemons`/`LaunchAgents` registers it), and a 30 s boot cadence
confirms the fresh image was the one booted. Result:

- `grep -ci attention` over the whole 262 KiB capture: **0**.
- `grep -c "id=0x10000000"`: **0**. There is no bootstrap lookup in the ring at
  all, so the probe did not observe a *different* lookup either.
- SpringBoard is in the **same** parked state, to the byte: T0 `pc`/`lr` are the
  same offsets, `mopt=0x400400e(RCV)`, and its reply port is still `q=0/5` and
  never receives anything.
- Still 96 images loaded, still no `write()`. FB draws 52 → 51 → 38.

So the `name=` field in B164's send ring was **not** the lookup argument. The
send ring captures `name=` by scanning the message body for a `com.`-prefixed
string; a 224-byte `bootstrap_look_up2` request body is mostly padding and the
match was a string that happened to be in the buffer. Removing the registration
changed nothing because the blocked lookup was never for that name.

### What B165 does establish

**The census fix works.** B163 printed `wt=0` at every sample while T0 was
demonstrably parked on that very port; B165 prints `wt=1` at every sample:

```
B163  SpringBoard recv=12 kl=5 wt=0 backlog=1 deadend=1
B165  SpringBoard recv=12 kl=5 wt=1 backlog=1 deadend=1
```

`deadend` is still 1 because `kl=5` (knotes present) short-circuits it, but the
input is now truthful, so a future port with no knote and a real waiter will no
longer be miscounted as dead. The mechanism is documented in `op2_port_census`:
port waiters live on the receive turnstile's priority queue, not on
`imq_wait_queue`, so the census membership-tests `thread->waitq` instead.

**The parked call still cannot be named, and the instrument is why.** B165's
parked reply port is `nm=4099`. No entry in the 8-slot send ring carries
`loc=4099`, so nothing is marked `<=REPLY-WAIT`. The dedicated "last send that
carried a reply port" slot had been overwritten by notifyd traffic:

```
OP2 SBREQ: n=117 rmt=3587 loc=7939 id=0x4b49af9 sz=0 sendsz=40 st=1 dstowner=[notifyd]
OP2 SBREQP: port=... active=1 q=0/6 nm=4355 sr=0 ms=0 recv=1
```

`recv=1` and `q=0/6` mean notifyd is alive and drained the message — a healthy
round-trip, not the stall. B164 satisfied "last reply-carrying send == the
parked one" by luck (`loc=3331 == nm=3331`); B165 does not, because SpringBoard
keeps doing notifyd round-trips after parking. Absence of `<=REPLY-WAIT` now
means "the parked send predates the ring", never "the send was not to a port".

The fix is a small reply-port→destination map updated on every send that carries
a reply port, keyed by `loc`, so the parked port's `nm` can be resolved directly
instead of hoping it is still in an 8-deep ring. That is the next instrument
change; it is not yet written.

**backboardd's stuck thread is pre-existing.** In both boots exactly one
backboardd thread is in `ulock_wait` (`x16=515`) instead of a receive, at the
same static address `0x180a639d4`, reached from `0x1808a7a5c`; only its thread
index moves (T2 → T7). The other 14-15 threads are ordinary `mach_msg` RCV
threads and `MSGCNT` advances (sent 1650→1942, recv 759→911 over the run), so
backboardd is up and serving something. B164's `ulock_wait` thread was not a
B165 regression and its userland site is unchanged.

**SpringBoard ran further before parking, then fell back.** 7 threads at t=60
(B164: 2), then back to 2 by t=120. The extra `logs` stage changed how far it
got, not whether it stalls.

### Open issue, not the M4 blocker: available memory collapses late

`memorystatus_available_pages` falls to roughly 1 MB in most boots, at a time
that varies by minutes:

```
b159  t=60 91057   t=120   102    t=180   100    t=240   112
b160  t=60 147015  t=120 136729   t=180 135912   t=240 134502   <- no collapse
b162  t=60 140843  t=120 131792   t=180   295    t=240   294
b163  t=60 148406  t=120 136509   t=180 134367   t=240   307
```

In B163 the drop from 134367 to 307 pages (≈525 MB in ~40 s) coincides with an
8–12× eMMC read ramp — 18096 reads in the 20 s before t=180, then 164704 and
225640 in the next two intervals. The allocator behind that is not yet
identified.

Two traps in reading this:

- `pressure=0` in `OP2 MSPRESS` does **not** mean memory is healthy. The field is
  `memorystatus_available_pages_pressure` — the *threshold* — which the
  `/defaults` override sets to 0. So `OP2 VMPRESSURE: not killing -- memorystatus
  reports no pressure` means "the tripwire is set to zero", not "there is no
  pressure". With it zeroed, a collapsing system thrashes instead of culling.
- It is not the M4 blocker: SpringBoard's two presents happen before t=60, with
  ~580 MB available, minutes before any collapse. B156 had already tested the
  hypothesis directly by disabling jetsam outright, and the stall was identical.

## M5 — beyond (not in current scope)

Battery/PM8916 fuel gauge, GPU (Adreno 306 / A3xx — the reference's Mesa
stack is A4xx-specific), Wi-Fi (WCNSS), audio, cellular.

## Working rules

- One mechanism-level hypothesis per boot; record the binary readout.
- Back up `boot` before any flash; prefer `fastboot boot`.
- Keep boot args < 255 bytes; always carry the recovery cookie and deadline.
- Every new device constant goes into `shim/vivo.h` (or the board config
  header), never scattered as magic numbers.
