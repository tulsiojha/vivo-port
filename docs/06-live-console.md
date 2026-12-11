# 06 — Live USB console (eliminating boot 2)

Status: **partially working.** XNU streams live over the gadget in boot 1 for
tens of kilobytes, then the link dies and cannot come back. The cause is
structural, not a tuning problem — see "The limit" below.

## Why boot 2 exists

Boot 2 replays boot 1's ramoops ring over USB. It exists only because the
shim's console dies at handoff: `shim/loader.c` ends with

```c
((xnu_entry_t)entry_pa)(ba_pa);
```

and nothing services the gadget afterwards, while XNU prints to the ring and
nowhere else. Every capture before this work was therefore two boots: one to
produce a ring, one to read it.

## The two halves

### 1. The shim has to bring the gadget up in a normal boot

Until now `usb_console_init()` only ever ran inside `dump_prev_ramoops()`,
which is compiled for boot 2 alone (`VIVO_DUMP_PREV_RAMOOPS`). In boot 1 the
controller was left exactly as LK's boot path left it — and `fastboot reboot`
clears `USBCMD_ATTACH` on the way out, so the host saw **no device at all**.
That is why every capture had an empty `SESSION 2`.

`VIVO_USB_LIVE=1` (tools/mkimages.sh, default on) runs the init in the normal
path, before the loader, with two short bounded waits: up to 6 s for the host
to select a configuration, then 1.5 s for it to open the tty. The replay boot
needs 8 s + 5 s because it is about to push 256 KB into a possibly-closed
port; this one has the whole of XNU's boot to keep writing.

### 2. XNU appends to the live endpoint

`bsd/dev/op2_usb_ci.c`, installed from `PE_init_iokit()` — the earliest point
where `ml_io_map()` is safe, and exactly where the useful log starts (the
framebuffer, eMMC, I2C and digitizer bring-up all happen during the matching
that follows).

It does **not** re-initialise or re-enumerate. It reuses what the shim left:

* the endpoint list at `0x80050000`, untouched — EP0's queue heads must keep
  working, and `CI_ENDPTLISTADDR` is never rewritten;
* EP3 IN's queue-head **caps** (maxpacket, ZLT, type), read only, never
  rewritten. A full-speed (64-byte) enumeration keeps working as well as a
  high-speed one.

It owns, in the shim's scratch window (`0x80050000..0x80054000`, below
physBase `0x90000000` and therefore outside everything XNU manages):

| offset | use |
|---|---|
| `0x01c0` | EP3 IN queue head, `QH[3*2+1]` — the shim's, written only in the overlay |
| `0x2000` | transmit buffer 0 |
| `0x2400` | transmit buffer 1 |
| `0x2800` | dTD 0 |
| `0x2820` | dTD 1 |

The window is mapped through `ml_io_map()`, so it is Device-nGnRnE: writes
reach DRAM in order with no cache maintenance. That is the whole reason the
buffers are not in kernel BSS — a cached buffer would need `dc civac` on every
transmit, and forgetting it once produces a packet of stale bytes.

## What it measured

The driver ran and streamed. Then it stopped. Three separate faults, each
found by measurement rather than reasoning:

### Fault 1 — printing from inside the console path

The first version dumped registers from `ci_recover()`, which runs inside
`op2_usb_ci_putc()`. `kprintf` holds a **non-recursive** `kprintf_lock` with
interrupts disabled around the whole formatted output (`pe_kprintf.c`), so a
nested print is a self-deadlock. The dump never appeared anywhere — not even
in the ring. Rule: **the console path records, it never prints.** The state is
snapshotted into statics and printed later from the probe thread.

### Fault 2 — recovering at 400 ms destroyed nine tenths of the output

Measured: **301 arms, 265 reclaims, 308 KB queued, 38 KB delivered.**

Worse, the 38 KB that arrived was **spliced mid-line** — fragments of one line
inside another. That is the signature of clearing `ci_inflight` on a transfer
the controller has not finished with: the next arm flips back to the buffer
that transfer is still reading, and the CPU overwrites bytes mid-transmit. No
counter distinguishes that from healthy operation; only the text does.

The failure snapshot (recorded, then printed from the probe thread) showed:

```
USBCMD 02080001  USBSTS 00000081  PORTSC 88000205  EPCTRL3 00880000
STAT 00000000  PRIME 00080000  COMPLETE 00000000
QHcur 80052820  QHovl 00000001  TDtok 04008080
```

`PRIME` stuck at bit 19 with the dTD still ACTIVE and `STAT` clear: the
controller never fetched the descriptor, because it was primed while the
previous one was still owned. `ENDPTFLUSH` also resets the bulk data toggle to
DATA0 without telling the host, so the host discards subsequent packets while
still ACKing them.

**Policy now: wait, never recover.** A brief host stall just delays the
stream. If a transfer genuinely never retires the console stops — cleanly,
losing output but never corrupting it.

### Fault 3 — the start sequence must not flush

The shim's last transmit is still armed at handoff (its capture truncates
mid-word). Terminating the overlay does not cancel a primed descriptor, and
flushing resets the toggle. So the start now **waits up to 300 ms for
`ENDPTSTAT` to clear on its own** — the host is still polling at that moment,
so it takes a millisecond or two — and flushes only if it will not go. With
the flush, the banner was lost; with the wait, it arrives.

## The limit

After tens of kilobytes the host resets the bus, the device detaches, and it
**never comes back** — because re-enumeration needs EP0, and after handoff
nothing services EP0. The kernel itself is unharmed: in the last run the tty
died 33 s in and the boot still ran to its 300 s cap.

That is the structural constraint. A TX-only console that piggybacks on the
shim's enumeration is fine until the first bus reset, and then it is gone for
good. Making it robust means servicing EP0 in the kernel — a real device
driver, which is what `bsd/dev/op2_usb.c` already is for the MSM8994 port
(DWC3, 1341 lines) and what this ChipIdea path deliberately was not.

Options, in increasing cost:

1. **Cap transfers at 512 bytes and space them out.** The shim's proven
   `EP3_TD_MAX` is 512; ours is 1024. Cheap, may avoid whatever makes the host
   reset. Does not fix the structural problem, only delays it.
2. **Service EP0.** Handle `SETUP` from `CI_ENDPTSETUPSTAT`, answer the class
   requests macOS sends on open, and re-enumerate after a bus reset. Makes the
   console permanent and removes boot 2 for good.
3. **Keep boot 2.** It works, costs ~5 minutes per cycle, and needs no new
   code.

## How to run it

```
tools/live.sh [seconds] [outfile]      # one flash, one boot, one log
```

The tty must be opened **before handoff**, while the shim still owns EP0,
because macOS issues class requests on open and nothing answers them later.
`tools/live.sh` therefore starts `tools/live-capture.py` before the flash, and
that script opens the port exactly once and never reopens — reopening after
handoff hangs the host in `open()`. This is also why `tools/m2-capture.py` is
the wrong tool here: it reopens on every disconnect.

Boot arg `op2_usbcon=0` disables the kernel side; `LIVE=0 tools/mkimages.sh`
builds a silent boot 1 the old way.

## The silence is the CONSOLE PATH, not the kernel (b585, measured from a capture already in hand)

Four boots went silent mid-run (b556 580 s, b557 700 s, b558 400 s, b559 40 s) with no panic, and eight
boots after them did not — so the fault was known to be intermittent and unlocalised. b585 reproduced it
twice, and the capture that carried the fault also carried the evidence that localises it.

The reader reopened twice, so the boot has three `##### SESSION` markers:

```
##### SESSION 1 @ 19:54:07
##### SESSION 2 @ 19:57:01      <- first break
##### SESSION 3 @ 19:59:46      <- second break
```

The display thread prints its own wall-clock counter every ~10 s, and it runs **straight through both
breaks**:

| break | last line before | first line after | advanced |
|---|---|---|---|
| 1 | `no swap for 37 s` | `no swap for 143 s` | **106 s** |
| 2 | `no swap for 206 s` | `no swap for 302 s` | **96 s** |

A counter that keeps counting is a thread that keeps running. **The kernel was executing during the
silence; what stopped was the console path.** That excludes a stall, a deadlock and a panic as causes, and
it means the silence cannot corrupt a measurement that completes before it — b585's sweep finished inside
session 1.

It also says where to look next if it is ever worth chasing: the USB console writer, not the scheduler.
Until then the rule stands unchanged — a truncated tail names no side that cut it, and the `##### SESSION`
markers are how the two are told apart.
