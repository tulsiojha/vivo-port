# Port plan — milestones and gates

The reference port's boot chain (LK → shim → XNU → launchd → SpringBoard) is
the template. Each milestone has an exit criterion that must be observed on
hardware before the next one starts. No flashing of modem/persist/boot
partitions; use `fastboot boot` where possible.

## Status (2026-11-23, corrected 2026-12-13)

**M0, M1, M2, M3 and M4 are all closed. The port boots to the iOS home screen.
Current work is the GPU (Adreno 306) — wallpaper and animations.**

This heading said "M4 in progress" until 2026-12-13, which was wrong: the home
screen was reached at b476 and confirmed on the panel (without a wallpaper). The
"Where M4 stands (B163)" section below is kept as the record of the wrong
conclusion and is marked SUPERSEDED. Live GPU findings: `docs/11` §7.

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

**Status after B176:** the launchd/bootstrap block that stalled SpringBoard for
thirteen boots is **cleared**. SpringBoard no longer parks on a service lookup;
it runs eight threads and services its reply port. The first frame has still
not been drawn (`presents=2`, unchanged), so M4 remains open — but the thing
that was preventing SpringBoard from getting anywhere is gone. See
"B176: the cache edit unblocks SpringBoard" at the end of this section.

### Where M4 stands (B163)

> **SUPERSEDED — M4 PASSED. Read this section as the history of a wrong
> conclusion, not as the state.**
>
> This was written at B163 and concludes that userland "rendered the boot logo
> 1:1 and then stopped". That was wrong. b476 was the first capture long enough
> to see the UI and it **reached the iOS home screen** (`swap=120 begin=120
> end_ok=120`, `presents=143`, `shown=5`), confirmed on the panel — the home
> screen renders, **without a wallpaper**. The reason the earlier reading was
> wrong is in `docs/08-gpu-plan.md` b477: the only witness was a content
> bounding box, which cannot distinguish the boot logo from a home screen whose
> icons sit on pure black, and two `nz` readings were misread in opposite
> directions (one capped at 5001 on a 43,056-sample surface; the other printed
> 410 of a 412-sample cap as though it were 20% when it was 99.5%).
>
> The open question at the end of this section — "what should be telling
> SpringBoard to leave the boot logo" — was therefore never the question. The
> live question is the **wallpaper**, and it is GPU work. See `docs/11` §7.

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

B164 narrowed it to a synchronous XPC send issued from AttentionAwareness
during client construction. `msgh_id=0x10000000` is libxpc's message id, not a
MIG routine id (`bootstrap_look_up2` is 1000/0x3e8); the body of that message
starts with the `CPX@` libxpc magic, which `sleh.c` already recorded in B150.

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
- `grep -c "id=0x10000000"`: **0**. There is no XPC send in the ring at all, so
  the probe did not observe a *different* lookup either.
- SpringBoard's T0 user backtrace is **identical to B164's**, frame for frame,
  including all eight AttentionAwareness frames. It is still the XPC reply wait
  inside AttentionAwareness's client construction:

```
#0  libsystem_kernel + 0x180f4   mach_msg_trap
#1  libdispatch     + 0x17884
#2  libdispatch     + 0x17d14
#3  libxpc          + 0xa91c
#4  Foundation      + 0x230828
#5  Foundation      + 0x13910
#6  Foundation      + 0x12938
#7  Foundation      + 0x236320
#8  AttentionAwareness + 0x9a40      <- identical in B164 and B165
#9  AttentionAwareness + 0x9e9c
#10 AttentionAwareness + 0xa348
#11 AttentionAwareness + 0x9228
#12 AttentionAwareness + 0x90fc
#13 libdispatch     + 0x607d4
#14 libdispatch     + 0x3eb8
#15 AttentionAwareness + 0x908c
#16 libobjc.A       + 0x13cc
```

- Reply port still `q=0/5`, never receives. Still 96 images loaded, still no
  `write()`. Every one of the 38 framebuffer selector calls lands before t=60;
  none after.

So removing the registration did **not** move the call site. The `name=` field
in B164's send ring was read out of a message body rather than parsed from a
lookup argument, which is why it could not be trusted at the time — but static
disassembly later showed the framework really does connect to
`com.apple.AttentionAwareness` (see "Static: the service name was right"
below). The name was right; the reading of *what was blocked* was wrong.

What this leaves is narrower than before: SpringBoard is provably inside
AttentionAwareness's client setup, waiting for an XPC reply, and **removing the
service registration changed nothing** — so the block is not that lookup
failing to resolve. B166's reply-port map exists to name the peer.

Note on the evidence: B164 and B165 agree on `pc`/`lr` only because both are
inside `mach_msg_trap`, which every `mach_msg` call goes through. The identity
that matters is the user backtrace, and it has to be resolved with
`tools/op2task-sym.py` — reading those addresses by hand, with two different
slides, produced a wrong answer here once already.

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
instead of hoping it is still in an 8-deep ring. That is B166.

### B166: the map works, and exposes an unsound read

No rootfs change — the image is B165's. The only difference is the reply-port
map (`op2_rp_*` in `sleh.c`, 64 direct-mapped slots keyed by reply-port name).

It resolves the parked call on the first try, which the ring never did:

```
OP2 RPMAP: nm=3587 slot=3 total=41 coll=7 HIT seq=41 id=0x10000000 st=1 dstowner=[<gone>] body=
OP2 SEND[6]: rmt=7427 loc=3587 id=0x10000000 sz=228 bits=0x111513 dstowner=[<gone>] <=REPLY-WAIT
OP2 PORT: dst port=0xfffffff05bf58760 is=0xfffffff05b46aaa0 owner=[?] sp=NOTASK kot=0x0 q=1/6 nm=0
```

`total=41 coll=7` says the table is barely used and 64 slots are ample. `HIT`
says the parked port's own `nm` resolves to the send that used it — no recency
guess, no ring-depth luck.

**But the destination report cannot be trusted, and the same dump proves it.**
Two sends earlier, the same dump prints a *live port object* at exactly the
address that SEND[6]'s destination claims as its receiver space:

```
OP2 SEND[5]: rmt=7175 loc=0 id=0x77303074 sz=52 bits=0x80130013 dstowner=[launchd]
OP2 PORT: dst port=0xfffffff05b46aaa0 is=0xfffffff05b1c42d0 owner=[launchd] q=1/6 nm=19203
```

`0xfffffff05b46aaa0` is a port owned by launchd in SEND[5], and an `ipc_space`
in SEND[6]. An address cannot be both, so one of the two reads is of freed
memory — and since SEND[5]'s report resolves an owner and a queue consistently,
it is SEND[6]'s `port=0xfffffff05bf58760` that has been recycled. `q=1/6 nm=0`
is then not "a stranded message in a dead port", it is whatever now occupies
that chunk.

The send-once explanation the probe used to cover this case is **wrong for this
kernel**. `op2_port_report` says "for a send-once right `data` holds the target
port", but `ipc_port_make_sonce_locked()` returns *the same* `ipc_port_t` and
only bumps `ip_sorights` (`ipc_port.c:2216`); there is no separate naked
object, so `data` is always the receiver space. Consequently the guard
(`nm == MACH_PORT_NULL && ip_sorights > 0`) can never hold for the case it
describes, and the branch has produced output **zero times in four boots**,
while its `sp=NOTASK` fallback fires exactly twice in B164 and twice in B166 —
both times on the parked request.

So the honest state after B166: the parked call is `id=0x10000000, sz=228,
bits=0x111513`, reply port name 3587, and the peer is **still unnamed** because
the only pointer that could have named it is stale by dump time.

One more datum worth keeping: the send immediately before it used the *same*
reply-port name 3587 and went to launchd carrying `com.apple.AttentionAwareness`
in its body, with launchd's queue at `q=2/128` (B164: `q=0/128`). Reply-port
names are recycled, so those are almost certainly two different ports — which is
also why a name-keyed map is the right structure and a pointer-keyed one is not.

### B167: the watch counters answer it, and the answer is launchd

The destination sample (below) is a side issue. The decisive numbers were
already in the log, in `OP2 WATCH`, which reports *counters* rather than
samples — so they cannot be a coincidence of when the dump ran:

```
OP2 WATCH: t=120s sb-reply   port=0xfffffff065672dc0 snd=0(+0) rcv=0(+0) q=0/5 wt=0
OP2 WATCH: t=120s ld-nm13571 port=0xfffffff064c64100 snd=0(+0) rcv=0(+0) q=1/6 wt=0 \
    head=id=0x77303074 sz=68
OP2 WATCH: t=120s ld-nm16643 port=0xfffffff064c631e0 snd=0(+0) rcv=0(+0) q=1/6 wt=0 \
    head=id=0x77303074 sz=68
OP2 WATCH: t=120s ld-nm19971 port=0xfffffff064c64940 snd=0(+0) rcv=0(+0) q=1/6 wt=0 \
    head=id=0x77303074 sz=68
OP2 WATCH: t=120s ld-nm24067 port=0xfffffff064b9c8e0 snd=0(+0) rcv=0(+0) q=1/6 wt=0 \
    head=id=0x77303074 sz=68
```

Three things follow, none of them ambiguous:

- **`sb-reply snd=0(+0)`** — not one message was ever *sent* to SpringBoard's
  reply port, over the whole watch window. Not "the reply was stolen by another
  thread": it never existed. The peer never answered.
- **`ld-nm19971` is the port SpringBoard sent to.** It is the same address that
  B167's SEND[6] prints as its destination (`0xfffffff064c64940`, launchd,
  `nm=19971`), and its queued head is `id=0x77303074 sz=68` — `0x77303074` is
  `"w00t"`, libxpc's handshake message id, and 68 = the 52-byte send plus one
  16-byte port descriptor. So SpringBoard's request is *sitting unread* in a
  launchd port.
- **`rcv=0(+0)` and `wt=0` on all four** — launchd never receives it and no
  thread is waiting on it. Four different launchd ports, each holding one
  unserviced `w00t`, none drained over 120 s.

launchd's own census agrees and shows it is not transient:

```
t=60s   launchd recv=986 kl=691 wt=0 backlog=28 deadend=27
t=120s  launchd recv=987 kl=728 wt=0 backlog=16 deadend=16
t=180s  launchd recv=985 kl=731 wt=0 backlog=16 deadend=16
t=240s  launchd recv=921 kl=685 wt=0 backlog=20 deadend=19
```

`deadend ≈ backlog` means almost every backlogged launchd port has **no
waiter**, and `recv` does not grow — launchd stops servicing its ports early and
never resumes.

The thread states say the same thing. `x16` is negative for Mach traps
(`mach_msg_trap = -31`) and positive for BSD syscalls, and **no launchd thread
is in a Mach trap at any sample**: T0 is in `sigsuspend_nocancel` (410) and the
rest are libdispatch workers parked in `workq_kernreturn` (368).

```
OP2 TASK: pid=1 launchd n=4 T0 pc=... x16=410 x0=0x0 mopt=0xffffffffffffffff(SND+RCV)
OP2 TASK: pid=1 launchd n=4 T1 pc=... x16=368 x0=0x100 mopt=0x171603b40
```

(The `(SND+RCV)` decoration on T0 is a probe misread: `mopt` is `x4`, which is
`-1` garbage for a non-`mach_msg` syscall, and the probe expands all-ones to
every flag. It has been labelling launchd's main thread as "in mach_msg" in
every boot.)

So M4's blocker is not SpringBoard and not the kernel IPC path. It is on
launchd's side of the bootstrap protocol.

> **Correction after B169.** I originally wrote here that "launchd stops reading
> its own ports, and every Mach service lookup behind it blocks". B169 falsifies
> the "every lookup" half: `ld-nm4867` — launchd's **bootstrap** port — services
> 1062 messages in one sample and 1269 in the next (`snd=1062(+1062)
> rcv=1064(+1064) q=0/128 kl=1 wt=0`, `KL+@180 DRAIN@180`). launchd answers
> bootstrap traffic perfectly well. What is true is narrower and still
> actionable: launchd registers a per-service port for jobs that never check in,
> never wakes those ports (`kl=0 wt=0`), and the `w00t` handshakes accumulate
> there while the bootstrap port itself is healthy. The `deadend ≈ backlog`
> numbers above are those per-service ports, not the bootstrap port.

### B167: sample the destination at send time

The conclusion from B166 is that a pointer captured at send time cannot be
dereferenced minutes later. So B167 stops doing that. Everything the dump needs
is copied out of the entry while `ipc_entry_lookup` still holds it:

- `IE_BITS_TYPE(e->ie_bits)` — SEND / SEND_ONCE / DEAD_NAME / RECEIVE,
- `ip_sorights`, `ip_mscount`,
- `imq_msgcount`, `imq_qlimit`, `imq_receiver_name`.

Those six numbers classify the destination without touching it again, and the
right's type is the fact the pointer was standing in for: a `DEAD_NAME` means
the send could not have been delivered, a spent `SEND_ONCE` means the same, and
a plain `SEND` with `mscount` advanced means the peer had it and did not answer.

Result, at the parked request (reply port `nm=4611`):

```
OP2 RPMAP: nm=4611 slot=3 total=40 coll=7 HIT seq=40 id=0x10000000 st=1 dstowner=[<gone>] body=
OP2 RPMAP: HIT right=SEND(0x10000) sor=0 ms=0 q=0/6 rnm=0
```

`right=SEND` rules out the dead-name and spent-send-once explanations. `ms=0`
then says no `make_send` was ever recorded on that port. That is not
self-contradictory — `ipc_port_copy_send()` only bumps `ip_srights`
(`ipc_port.c:2057`), so a copy-send does not touch `ip_mscount` — but
`ip_mscount` is zeroed in exactly two places: `ipc_port_init()`
(`ipc_port.c:637`) and receive-right destruction (`ipc_port.c:590`). Together
with `rnm=0` (no receiver name) and `q=0` (nothing queued), the reading is a
port whose receive side is gone.

Whether it was gone *before* the send or *during* it cannot be settled from one
sample, and the difference matters: the first is a missing service, the second
is a race in port teardown. The next instrument has to separate them.

What B167 does settle is the shape of the question. It is not "which process is
slow to answer". At the moment SpringBoard sent, its destination had no receive
right in a usable state, and no reply was ever going to arrive.

### Static: the service name was right, the mechanism was not

`AttentionAwareness.framework` does create an XPC connection to
`com.apple.AttentionAwareness`. Disassembling the cache at the frame the
backtrace keeps landing on:

```
1a2ef9ac4  adrp x0, 0x1a2f09000
1a2ef9ac8  add  x0, x0, #0x159   ; "com.apple.AttentionAwareness"
1a2ef9ad0  add  x1, x1, #0x921   ; "AttentionAwareness"
1a2ef9ad4  bl   0x1a2f089fc
```

So B164's `name=` string was substantively right even though the message was a
libxpc message (`msgh_id=0x10000000`, `CPX@` body) and not a `bootstrap_look_up2`.

The name is registered by exactly one thing — `com.apple.backboardd.plist`'s
`MachServices` — and **no provider binary contains the string**:

```
$ grep -rl com.apple.AttentionAwareness \
    /Volumes/<image>/{usr/libexec,usr/sbin,bin,sbin,System/Library/...}
System/Library/PrivateFrameworks/AttentionAwareness.framework/Info.plist
System/Library/PrivateFrameworks/TelephonyUtilities.framework/callservicesd
System/Library/LaunchDaemons/com.apple.backboardd.plist
```

`strings backboardd | grep -i attentionaware` is empty. So launchd registers a
name for a job whose code never calls `bootstrap_check_in` for it — the
registered-but-never-claimed case.

Except B165 removed that `MachServices` entry, re-verified in the flashed image
(19 names left, `com.apple.AttentionAwareness` absent), and SpringBoard's
backtrace is **unchanged** — same frames, all eight AttentionAwareness frames.
So the hang is not that lookup resolving to a stale registration either. A
missing service fails fast; this does not.

Three boots (B164, B165, B167) now show the identical stack, and B165 shows the
one obvious cause removed. The next question is therefore about the reply wait
itself, not about the service: `Foundation + 0x230828` is the synchronous
`NSXPCConnection` reply wait, and it is not timing out.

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

### B168: the activation stage changes nothing

One rootfs change on top of B167's kernel: `M4_STAGES="activation logs"` — the
reference's SpringBoard setup/bricked/lockdown patches plus the activation ark.
Verified in the flashed image, so this was not a no-op boot:

```
0x02182c isInSetupMode->NO      OK   00008052c0035fd6
0x2c587c brickedDevice->NO      OK   00008052c0035fd6
0x2c58a0 lockdownState->2       OK   40008052c0035fd6
private/var/root/Library/Lockdown/data_ark.plist            present
private/var/mobile/Library/internal/data_ark.plist          present
private/var/mobile/Library/Preferences/com.apple.purplebuddy.plist  present
```

Result: **the same stack, for the fourth boot in a row.** Frames 0–16 identical
to B164/B165/B167 — SpringBoard still in AttentionAwareness client init, still
in the synchronous reply wait. `sb_w=0 sb_s=0` (no `write()`),
`sb-reply snd=0(+0)` (no reply ever sent), launchd census unchanged
(`deadend ≈ backlog`: 19/19, 17/17, 17/17, 19/19).

So the device being unactivated is **not** what puts SpringBoard on this path.
That hypothesis is dead.

B168 does sharpen the launchd picture, because two of the watched ports drained
and two did not:

```
ld-nm9267  rcv=1(+1) q=0/16 kl=1 wt=0  KL+@120 DRAIN@120
ld-nm17667 rcv=1(+1) q=0/16 kl=1 wt=0  KL+@120 DRAIN@120
ld-nm15875 rcv=0(+0) q=1/6  kl=0 wt=0  head=id=0x77303074 sz=68
ld-nm19459 rcv=0(+0) q=1/6  kl=0 wt=0  head=id=0x77303074 sz=68
```

launchd services the ports that have a **knote** (`kl=1`) and never the ones
with neither a knote nor a waiter (`kl=0 wt=0`). The `w00t` handshakes are in
the second group. So "launchd is asleep" is too strong — it is awake for
kqueue-driven ports and never woken for these.

### The churn in front of launchd

`fairplayd.H2` exits 28 times in one boot across 29 distinct pids, cleanly
(`rv=0x0 (sig 0, exit 0)` each time) — a `KeepAlive` respawn loop, not a crash:

```
28 [fairplayd.H2]
 6 [mediaserverd]
 5 [ReportCrash]
 4 [logd]
 3 [com.apple.datami]
```

The three leaders are all on the reference's `disabled.plist` list, which exists
because the reference saw the same churn. That is the `services` stage, and it
is the next thing to try.

### B169: the services stage works, and does not unblock anything

`M4_STAGES="services logs"` — 18 jobs disabled, including `fairplayd.H2`,
`mediaserverd` and the crash reporters. It demonstrably took effect, and the
system is visibly healthier:

| | B168 | B169 |
|---|---|---|
| `fairplayd.H2` mentions | 85 | **0** |
| `PROC_EXIT` lines | 53 | 11 |
| SpringBoard pid | 46 | **42** |
| SpringBoard receive ports | 12 | **110** |
| SpringBoard knotes | 5 | **45** |
| framebuffer selector calls | 38 | **52** |

So SpringBoard starts earlier, holds nine times as many ports, and touches the
framebuffer more. The churn the reference disabled was real and is gone.

And SpringBoard is still in the identical place — **fifth boot, frames 0–16
unchanged**, still AttentionAwareness client init, still the synchronous reply
wait, `sb_w=0 sb_s=0`, `sb-reply snd=0(+0)`, still 96 images loaded.

launchd is marginally better too (`backlog` 19→18→13→12, `deadend` tracking it)
but the shape is the same: no waiter on any of its ports at any sample, and the
`w00t` handshakes still sitting unread.

### The diagnosis, converged

Five boots, three rootfs configurations, and the same stack every time. The
chain is now consistent with every observation:

1. launchd holds the receive right for a Mach service port whose job has never
   called `bootstrap_check_in`. That is what launchd does for a registered name
   nobody claims: it creates the port and keeps the receive right until the job
   checks in.
2. A client's `w00t` handshake to that port therefore lands in **launchd's**
   queue and stays there — `q=1/6`, `rcv=0(+0)`, `kl=0`, `wt=0`. launchd never
   reads it because launchd services ports through kqueue knotes, and this port
   has none.
3. The client waits on a reply port that never receives (`snd=0(+0)`).

SpringBoard's client is AttentionAwareness, whose service name is
`com.apple.AttentionAwareness`, registered only by `com.apple.backboardd.plist`
— and `strings backboardd` has no such string, so backboardd cannot check in
for it. Removing the registration (B165) did not help, which means there is
more than one name in this state and SpringBoard's next call blocks the same
way. The stack being identical is consistent with that: the *code path* is the
same whether the name is A or B.

> **Superseded by B174.** The name was right and the "more than one name"
> inference was wrong. SpringBoard performs exactly five bootstrap lookups in
> the whole boot, the last of them `com.apple.AttentionAwareness` on the reply
> port it parks on, and no process ever checks that name in. B165's plist
> removal could not have shown anything: the instrument to see whether the
> lookup still happened did not exist until B174. See "B174: the blocked
> service is `com.apple.AttentionAwareness`" below.

What is still missing is the **name of the port that is actually unclaimed**.
The next instrument has to produce it, and it cannot come from the port: `nm`
is only launchd's local name number. It has to come from the `bootstrap_*`
request bodies, which do carry the service name as a `string_t`.

### B170: the hook works, and finds the port in limbo

The bootstrap hook fires and names real services — 2160 lookups, 578
handshakes, 325 name bindings, 15 distinct names:

```
OP2 BSTRAP: pid=30 id=0x10000000 loc=4867 sz=196 name=com.apple.mobile.keybagd.mach
OP2 BSNAME: nm=4611 pid=60 name=com.apple.cfprefsd.daemon
OP2 BSNAME: nm=5895 pid=50 name=com.apple.logd
```

Sixth identical stack for SpringBoard (`pid=42`, `x16=-31`, `mopt=0x400400e(RCV)`).

Three things it settles, and one it does not.

**Settled: the parked destination is a port in limbo.** The RPMAP HIT reads
`right=SEND(0x10000) sor=0 ms=0 q=0/6 rnm=0` — the same shape as B167, but
`ipc_port.c:608-612` names it:

```c
} else {
        /* make port be in limbo */
        port->ip_receiver_name = MACH_PORT_NULL;
        port->ip_destination = IP_NULL;
}
```

Releasing a receive right clears `ip_receiver_name` and `ip_mscount` (line 590)
but leaves `ip_receiver` valid, so the port still passes `st=1`. XNU's own kmsg
tracing calls the same state "in-transit" (`ipc_kmsg.c:692`). So `rnm=0` is not
a missing reading and not a stale pointer — **the service released its receive
right and the send right SpringBoard holds now points at a port nothing can
ever receive from.** My B167 guess ("a port whose receive side is gone") was
right in substance; the mechanism is limbo, and `ms=0` is a *consequence* of
it (line 590), not independent evidence.

**Settled: four launchd ports hold `w00t` handshakes that never drain**, with
`kl=0 wt=0` and `q` frozen across three samples 120 s apart:

```
ld-nm15363 q=2/6   ld-nm19459 q=1/6   ld-nm25091 q=1/6   ld-nm31491 q=3/6
```

**Not settled: their names.** None of the four is in the 325 bindings, and the
reason is instrumentation, not absence. The hook printed its *first* 200 events;
the budget ran out at log line 925 and SpringBoard's dump does not begin until
1650, so every lookup SpringBoard made was invisible — the log appears to say
SpringBoard never performed one. It also lost 184 handshakes to thread-local
keying (lookup and handshake on different threads) and 72 to `dnm == 0`, which
is the limbo case above: those handshakes arrived at ports that had *already*
lost their names, so the nm table could not record them.

B171 addresses all three: a 32-entry ring of the last lookups printed at dump
time, a port-object→name table keyed on the address so a limbo port can still
be named, and consume-once pending names with an owner re-check.

### B171: a retry loop was eating the ring

The ring and the port-identity table both work, but neither answered the
question, and the reason is instructive rather than deep.

**The ring was too small to hold anything old.** Three pids — 21, 62, 82 —
retry `com.apple.audio.AudioSession` continuously; at the t=60 sample they
accounted for 66 of the 32 slots, and by t=240 they were the entire ring:

```
OP2 BSR: seq=2174 pid=82 loc=27907 id=0x10000000 nm=0 name=com.apple.audio.AudioSession
```

`nm=0` on every one of those 66: the lookups never reach a handshake, so they
never bind. That is a live retry loop against a service that cannot be
obtained, and it is a *second* symptom alongside the four stuck `ld-nm` ports.

**SpringBoard is absent from the ring entirely** — not because it never looks
anything up, but because its lookups are early and the ring only ever holds
the tail. `com.apple.springboard.services` does appear, but from `pid=47`, not
SpringBoard.

**The parked destination is still unnamed.** The port-identity table did not
resolve it either:

```
OP2 RPMAP: SENTTO rnm=0 dstp=0xfffffff0795195a0 svc=<unresolved>
```

`dstp` matches none of the four stuck launchd ports
(`0xfffffff0789c81e0`, `…78c63080`, `…78c66e60`, `…78c6e4c0`), so SpringBoard's
blocked call is a **fifth** port, in limbo, that launchd has already released.

Counters: `lookups=2174 hand=588 attrib=295 pbind=361 limbo=0 unres=227`.
`limbo=0` says no handshake ever arrived at an already-unnamed port in this
boot; `unres=227` (39% of handshakes) is thread-local keying losing the
lookup — the lookup and the handshake ran on different threads.

B172 fixes the ring: consecutive repeats of the same `(pid, name)` bump a
counter instead of consuming a slot, and the ring is 96 deep. With only ~40
distinct `(pid, name)` pairs in a boot, it can no longer wrap, so SpringBoard's
early lookups survive to be printed.

### B172: the parked call is a two-send sequence, and the name is in the first

The dedupe was not enough — `gen=1276` distinct records at t=60 against 96
slots, because the retry loop alternates between three pids, so consecutive
entries never match. SpringBoard is still absent from the ring.

But the SpringBoard send ring answers the question anyway, and better than
the bootstrap ring would have:

```
OP2 SEND[4]: rmt=1799 loc=3843 id=0x10000000 sz=224 bits=0x131513 name=com.apple.AttentionAwareness dstowner=[launchd] <=REPLY-WAIT
OP2 SEND[6]: rmt=9223 loc=0    id=0x77303074 sz=52  bits=0x80130013 dstowner=[launchd]
OP2 SEND[7]: rmt=8707 loc=3843 id=0x10000000 sz=228 bits=0x111513 dstowner=[<gone>] <=REPLY-WAIT
```

Two sends share reply port **3843**. The first goes to a launchd-owned port and
is 224 bytes — the size of a bootstrap lookup carrying an inline 128-byte
`name_t`. The second goes to a different port, is 228 bytes, and its owner is
gone; that is the one SpringBoard is parked on:

```
OP2 SBREQ:  n=40 rmt=8707 loc=3843 id=0x10000000 sz=228 sendsz=228 st=1 dstowner=[<gone>] <=REPLY-WAIT
OP2 SBREQP: port=0xfffffff040d141e0 active=1 q=1/6 nm=0 sr=0 ms=0 recv=0
OP2 SBREQQ: id=0x10000000 sz=236 n=212 name= hx=03 19 00 00 00 00 00 10 43 50 58 40 05 ...
```

`43 50 58 40` is `CPX@`, libxpc's message magic — so the parked message is an
XPC message, **not** a lookup, and `SEND[4]`'s `name=` is a different send
entirely. That also confirms the body-scan name is padding-prone exactly as
B164 established; it is the *first* send, not the parked one, that carries the
service name.

`SBREQP` is the destination at dump time: `active=1 q=1/6 nm=0 sr=0 ms=0`. One
message queued, no name, still active — the limbo signature from B170 again.
So launchd handed SpringBoard a send right to a port whose receive right has
been released, and SpringBoard's handshake now sits in it forever.

What this does **not** yet prove is that `SEND[4]` is really a bootstrap
lookup; size and destination owner are suggestive, not decisive. B173 adds two
facts rather than another inference: `op2_sb_ring_isboot` marks a send whose
destination is literally `task->itk_bootstrap`, and `op2_bs_loc_*` records the
service name against the reply port it was looked up on — which is the port
SpringBoard is parked on.

### B173: `SEND[4]` is a bootstrap request, and the name survives the test

The `BOOT` flag settles the inference:

```
OP2 SEND[4]: rmt=1799 loc=3587 id=0x10000000 sz=224 bits=0x131513
             name=com.apple.AttentionAwareness dstowner=[launchd] BOOT <=REPLY-WAIT
OP2 SEND[7]: rmt=7427 loc=3587 id=0x10000000 sz=228 bits=0x111513
             dstowner=[<gone>] <=REPLY-WAIT
```

`BOOT` is set only when the destination port object is **the same pointer** as
`task->itk_bootstrap`. So the 224-byte message to a launchd-owned port really
is a bootstrap request, and the name in its body is the lookup argument — not
padding. That is the difference from B164, where the same string appeared on a
message with no such evidence behind it.

The parked destination is still limbo, unchanged across boots:

```
OP2 SBREQP: port=0xfffffff068ccc620 active=1 q=1/6 nm=0 sr=0 ms=0 recv=0
```

So the picture is now: SpringBoard looks `com.apple.AttentionAwareness` up on
its bootstrap port, launchd hands back a send right to a port whose receive
right has been released, SpringBoard's 228-byte handshake lands in that port's
queue and stays (`q=1/6`, no name, still active), and SpringBoard waits on
reply port 3587 forever.

**What B173 did not deliver** is the `LOOKUP` line:
`OP2 RPMAP: LOOKUP loc=3587 svc=<none>`. The record was written and then
evicted — ~2100 lookups a boot against a 64-slot direct-mapped table, and
SpringBoard looks up early. Same failure as the ring, one level down.

B174 keeps SpringBoard's lookups in a separate 16-entry table that nothing
else writes. This is not a guess about which lookups are interesting:
SpringBoard is the process that parks, so only its lookups can name the call
it parks on.

### B174: the blocked service is `com.apple.AttentionAwareness`

SpringBoard performs exactly **five** bootstrap lookups in the entire boot, and
the table survives all four samples unchanged:

```
OP2 BSSB: t=240s total=5
OP2 BSSB: seq=1 pid=42 loc=3075 sz=260 name=com.apple.system.notification_center
OP2 BSSB: seq=2 pid=42 loc=3843 sz=236 name=com.apple.logd
OP2 BSSB: seq=3 pid=42 loc=3843 sz=220 name=com.apple.cfprefsd.daemon
OP2 BSSB: seq=4 pid=42 loc=3843 sz=248 name=com.apple.CARenderServer
OP2 BSSB: seq=5 pid=42 loc=3843 sz=224 name=com.apple.AttentionAwareness
```

Four of the five use reply port **3843**, which is also the port SpringBoard is
parked on. `SEND[4]` — the send carrying `BOOT` — is byte-for-byte the fifth
lookup (`sz=224`, loc=3843), and the parked `SEND[7]` is the very next thing on
that reply port (`sz=228`, to a port whose owner is gone). The last lookup
before the park is `com.apple.AttentionAwareness`.

So the chain is:

1. SpringBoard looks up `com.apple.AttentionAwareness` on its bootstrap port
   (proved: destination object == `task->itk_bootstrap`).
2. launchd returns a send right to a port whose receive right is released —
   `active=1 q=1/6 nm=0 sr=0 ms=0`, the limbo signature from B170.
3. SpringBoard sends its 228-byte handshake there and blocks on reply port
   3843, which will never receive.
4. **No process ever checks in for that name.** Not one `OP2 BSTRAP` line in
   the boot carries `AttentionAwareness` from any pid other than SpringBoard's
   own lookup.

The name was right in B164 for the wrong reason, and B165 discarded it for a
reason that no longer holds. B164 read it from a body scan on a message with no
evidence it was a lookup; B165 removed the plist registration and saw nothing
change, but that boot could not show whether SpringBoard still performed the
lookup, because the instrument to see it did not exist yet. B174 does show it.

**The one link still inferred, not proved:** that the port launchd returned for
this lookup is the same port SpringBoard parked on (`rmt=7427`). The evidence
is the shared reply port and the ordering; the proof would be the port
descriptor in launchd's reply, which nothing captures yet.

The obvious next test is therefore the one B165 attempted, now with an
instrument that can read the result: remove `com.apple.AttentionAwareness` from
backboardd's `MachServices` and check whether SpringBoard's fifth lookup
disappears and it stops parking. If launchd creates the port from that plist
entry and backboardd never checks in — plausible, since `strings backboardd`
has no such string — then removing the entry makes the lookup fail cleanly and
SpringBoard should take its no-service path instead of blocking forever.

### B175: the plist is not where launchd gets the registration

That test was run and it failed to change anything — for a reason that
invalidates the whole approach, including B165's.

The edit was applied to the image and verified *in the image* before flashing
(19 `MachServices` left, `com.apple.AttentionAwareness` absent), and the flash
completed. SpringBoard then behaved exactly as before:

- **all 20 user-backtrace frames identical** to B174 after unsliding
  (`mach_msg_trap` → `libsystem_kernel` → … → `0x1a2ef9a40`, the
  AttentionAwareness client init);
- still parked on reply port 3079 against a limbo port
  (`right=SEND(0x10000) sor=0 ms=0 q=0/6 rnm=0`);
- the same stall after t=60 (`sent=291(+0) recv=116(+0)` for three samples).

It does get further before parking — 289 sends instead of 124, three threads
instead of two, and a sixth lookup (`com.apple.mobilegestalt.xpc`) — but that is
extra init work, not progress past the block.

**Why nothing changed:** launchd does not read `MachServices` from the plists at
boot. It reads a compiled database:

```
System/Library/Caches/com.apple.xpcd/xpcd_cache.dylib   677344 bytes, Mach-O arm64
```

1888 distinct `com.apple.` strings, and **all 19** remaining backboardd
`MachServices` appear in it — including `com.apple.AttentionAwareness`, which
our plist edit had already removed. So the registration survives because it
lives in the cache, not the plist. That is also why B165's identical edit
produced nothing: not because the hypothesis was wrong, but because the edit
never reached the thing launchd consults.

Two supporting facts from the same boot: `backboardd` (pid 46) is healthy and
never exits (`sent` 1661→1986 across the samples), and it performs **zero**
bootstrap requests — no `OP2 BSTRAP` line from pid 46 at all. It never checks
the name in, and it never talks to the bootstrap port directly; launchd must be
handing it ports at spawn.

So the next lever is the cache, not the plist: either remove the name from
`xpcd_cache.dylib` as well (it is a Mach-O data section, so the layout has to be
understood first), or delete the cache and see whether launchd rebuilds it from
the plists — which would settle whether the cache is authoritative at all.

### B176: the cache edit unblocks SpringBoard

The cache turned out to be a **binary plist embedded in a Mach-O section**, not
a compiled database:

```
section __xpcd_cache, segname __TEXT, offset 2820, size 0xa04b4
blob starts: bplist00 ...
top keys: AppExtensions, LaunchDaemons, VersionNumber,
          SystemLibraryTreeState, AppRemovalServices, SystemXPCServicesState
```

`LaunchDaemons` is a dict of 348 entries keyed by **plist path**, and each value
is a full copy of that daemon's plist — including `MachServices`. That is the
job database launchd actually uses, and the backboardd entry still carried all
20 service names after the on-disk plist had been edited to 19.

Because it is a plist, the edit can be surgical: the name occurs exactly once,
framed as a 28-byte bplist ASCII string (`0x1c` length byte + 28 bytes at file
offset `0x71f3f`). Replacing it with another 28-byte string keeps every object
offset identical — no resize, no section fixup, no Mach-O surgery:

```
com.apple.AttentionAwareness  ->  com.apple.op2.DisabledSvc001
```

The image was verified after the edit (embedded plist still parses, 20 entries,
real name absent, replacement present, section offset/size unchanged) and
flashed. The code signature over the dylib is invalidated by this, which
`cs_enforcement_disable=1` already covers.

**Result — a regime change, not variance:**

| | B174 | B175 (plist) | B176 (plist + cache) |
|---|---|---|---|
| SpringBoard `sent` at t=240 | 124 | 291 (+0) | **2451 (+1945)** |
| SpringBoard `recv` at t=240 | 39 | 116 (+0) | **978 (+808)** |
| SpringBoard threads | 2 | 2–3 | **8** |
| T0 state | `mach_msg_trap` RCV | `mach_msg_trap` RCV | **BSD syscall `x16=334`** |
| `sb-reply` | `snd=0(+0) rcv=0(+0)` | `snd=0(+0) rcv=0(+0)` | **`snd=68(+68) rcv=68(+68) KL+ DRAIN`** |
| bootstrap lookups | 5 | 6 | **69** |

SpringBoard still looks `com.apple.AttentionAwareness` up — it cannot know the
service is gone — but the lookup now **fails cleanly** instead of returning a
limbo port, and it moves on. Exactly one lookup appears, so this is not a retry
loop. It then goes on to look up bulletinboard, frontboard, mediaremoted,
coremedia, passd, analyticsd, `com.apple.springboard.statusbarservices` and
sixty more.

Two launchd ports still hold unread `w00t` handshakes at t=240
(`ld-nm34563` q=3/6, `ld-nm25347` q=1/6, both `kl=0`), but SpringBoard is not
blocked on them. One port that *was* stuck now resolves and drains:
`ld-nm38915 … svc=com.apple.distributed_notifications@1v3 KL+ DRAIN`.

**What this does and does not prove.** It proves the `attention` stage's premise
was right all along — a missing service is a normal condition clients handle,
and a registered-but-never-claimed one is the case that blocks — and that the
only reason B165 and B175 changed nothing was that neither reached launchd's
database. It does **not** fix the underlying defect: launchd still hands out
send rights to ports whose receive right has been released, and two such ports
remain. It also does not produce a frame: `presents=2 kicks=104 shown=2` is
unchanged across all three boots, so the display path is the next problem, not
the bootstrap path.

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
