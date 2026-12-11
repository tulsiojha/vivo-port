# 12 — Wi-Fi on msm8916 (the vivo port)

**Scope.** Wi-Fi for the device this port actually runs on: the vivo, msm8916, which
boots to the home screen today. The GPU work continues to be the wallpaper.

**Where the work happens.** A branch off the current head, in its own worktree, so
the GPU branch keeps its uncommitted state and its staged b520 image:

```
/Users/tulsiojha/Documents/vivo-wifi-8916    branch msm8916-wifi  (from 802a4fc)
```

**A correction this document starts with.** The plan was first written for
`msm8994` because `docs/11` records `booted to homescreen: 0` on every msm8916 boot.
Checked afterwards: **that counter has never fired at all** — not one of the 723 logs
in `out/` contains the string `homescreen`, and the line is not in the kernel source
either. So it was never an instrument. The home screen *was* seen on the panel before
the GPU work, and during GPU boots the panel is showing the test output instead,
because this port's own display path drives the scanout. See `docs/11` §7.26.

The consequence for this document is only about which device to target: the vivo is
the device that exists and boots, so the Wi-Fi work belongs on msm8916.

## 1. The hardware, from this device's own device tree

`vivo.dtb` decompiles to the numbers below. Nothing here is assumed from another
platform.

| what | value | where in the tree |
|---|---|---|
| SoC | msm8916 | — |
| Wi-Fi | **WCNSS / Pronto**, integrated, `qcom,is-pronto-vt` | `qcom,wcnss-wlan@0a000000` |
| SMEM | **0x86300000**, 1 MB (`irq-reg-base` 0xb011008) | `qcom,smem@86300000` |
| PIL node | `qcom,pronto@a21b000`, **`qcom,pil-tz-generic`** | reg 0xa21b000/0x3000, irq SPI 0x95 |
| PIL peripheral id | **`qcom,pas-id = <6>`** | same node |
| firmware state item | **`qcom,smem-id = <0x1a6>`**, `sysmon-id 6` | same node |
| firmware name | `"wcnss"` | same node |
| image region | **`peripheral_mem` 0x8bd00000, 6 MB** (phandle 0x10b) | `linux,contiguous-region` |
| WLAN mmio | 0xa000000 / 0x280000, `pronto_phy_base` 0xa21b000 | `qcom,wcnss-wlan` |
| WLAN IRQs | SPI **0x91** (tx), **0x92** (rx) | same node |
| IPC | SMD edge `"wcnss"`, SMSM, **SMP2P**, IPC Router transport | `qcom,smd-wcnss`, `qcom,smsm-wcnss`, `qcom,smp2p-wcnss`, `qcom,ipc_router_wcnss_xprt` |

Two consequences follow immediately, and both change the plan that was written for
the other branch:

**The APPS never parses the firmware.** `pil-tz-generic` means the image is handed to
the secure monitor, which authenticates and loads it. There is no ELF segment map to
compute and no entry point to place — the APPS supplies *bytes and a length*, and the
TZ does the rest. The "MBN/ELF32 parser" this document previously proposed as the
first code to write is **not needed**, and writing it would have been a week spent on
the wrong layer.

**The handshake is GPIO plus one SMEM item.** `gpio-err-ready`,
`gpio-proxy-unvote`, `gpio-stop-ack`, `gpio-force-stop` (tlmm phandle 0x109, offsets
0–3) and SMEM item **0x1a6** are the entire readiness interface. Our existing
`op2_smem_get_entry(id)` already reads items by id — 0x1a6 is one call away.

## 2. What already exists in the tree

| piece | where | state |
|---|---|---|
| SMEM heap parser (`smem_shared`, `smem_heap_entry`, `op2_smem_get_entry(id)`) | `bsd/dev/op2_rpm.c` (518 lines) | **exists** — and item 0x1a6 is exactly what it reads |
| SMD word-access half-channel (APPS→RPM, RPM→APPS) + lock group | same file | **exists** — one channel, hardcoded to the RPM |
| SCM / SMC call | `iokit/Kernel/arm/OP2GPU.cpp`, `OP2CPU.cpp` | **exists** — PIL needs the same primitive with a different command |
| any `IO80211` class | — | **none** (only a comment, `bsd/net/kpi_interface.h:3248`) |
| any `WCNSS` / `wlan` / `80211` code | — | **none** |

## 3. The iOS-facing contract, from a working reference

`square3ang/m0xnu` runs iOS 9.3.5 with a **BCM4334** and Wi-Fi working. Its
`tools/xnushim/wifi.c` (103 KB) is the only public example of presenting a non-Apple
radio to iOS. Its shape:

1. **The data path is a plain BSD interface** — `ifnet_allocate` / `ifnet_attach` /
   `ether_*` / `ifnet_input` produce **en0**. iOS needs nothing special here.
2. **`IO80211Interface` is allocated directly** via OSMetaClass, with
   `IO80211InterfaceWiFiPrimary = 1`.
3. **Conformance is faked at the vtable**: the controller's `getMetaClass` slot
   (`+0x1c`) is overwritten with `IO80211Controller::getMetaClass` so `wifid`'s
   `IOObjectConformsTo` passes. They can do that because their kernelcache contains
   `IO80211Family` and they `OSKextLoad` it.

   **This port cannot take that route.** The msm8916 tree contains no IO80211 class
   at all — `grep -rn "class IO80211\|IO80211Controller\|IO80211Interface"` over every
   `.cpp`/`.h` returns nothing. There is nothing to subclass and nothing to load, so
   W6 means **defining the objects ourselves under the names `wifid` looks for**.
4. **Apple80211 is implemented by hand**:

   ```c
   struct xnu_apple80211req {
       char     ifname[16];
       int32_t  req_type;
       int32_t  req_val;
       uint32_t req_len;
       uint32_t req_data;
   };
   ```

   numeric commands — `1` SSID, `2` AUTH_TYPE, `12` CARD_CAPABILITIES, `96`
   VIRTUAL_IF_ROLE. Two pitfalls named in their code: **command 96 must fail**, or
   `wifid` stops treating `en0` as primary; and **scan must complete asynchronously**,
   so the ioctl returns before `SCAN_DONE` is posted.
5. **WPA2-PSK runs in the kernel**, keys into AppleKeyStore.

## 4. The ladder

| rung | change | test |
|---|---|---|
| **W0** | nothing — inherited | `op2_rpm.c` parses the SMEM TOC and runs one SMD channel |
| **W1** | read SMEM item **0x1a6** and log its state word; dump the TOC with names | the item reads back a plausible state (0 = not loaded) and the TOC lists real channel names. **Fails** as: garbage names → the TOC layout or base (0x86300000) is wrong, and nothing above W1 is trustworthy |
| **W2a** | **probe `peripheral_mem`**: read 16 bytes at **0x8bd00000** | `7f 45 4c 46` → the bootloader already staged the image and only the SCM call is missing; zeros → the APPS must supply it. **A five-minute test that decides whether a firmware file is needed at all** |
| **W2b** | `scm_call` PIL with **pas-id 6** over the image in `peripheral_mem`; poll item 0x1a6 and `gpio-err-ready` with a 10 s timeout | the state advances to "running". **Fails** as: SCM returns an error code (must be logged, never swallowed) or the state stays 0 |
| **W3** | the `wcnss` SMD edge / IPC Router handshake | a reply carrying the firmware's own build string |
| **W4** | WLAN bring-up: MAC/NV calibration, host transport | the interface reports its MAC and channel list. **Long pole** — likely QMI over IPC Router |
| **W5** | data path: one frame each way | a frame we inject appears on the air, or one arrives and reaches `ifnet_input` — provable with no iOS involvement |
| **W6** | the iOS contract: en0, our own `IO80211Interface`, Apple80211 ioctls, scan/assoc/WPA2 | Settings shows networks and joins a WPA2 AP |

The order is deliberate: **W2a is free and may remove the firmware question
entirely**, W5 is testable without iOS, and W6 without hardware. If both halves work
and the product does not, the fault is in the seam — the same split F4a/F4b uses on
the GPU side.

## 5. Work that needs no device

1. **W1's instrument**: a TOC dumper that prints every SMEM heap entry with its size
   and, for channel allocation tables, its name — plus a reader for item 0x1a6.
2. **W1's refactor**: move the SMEM TOC parser and the SMD channel out of
   `op2_rpm.c` into a shared module without changing the RPM path. The RPM still
   working on the next boot is the regression test.
3. **The Apple80211 command table**, transcribed with constants named — the reference
   uses bare numbers, and a table of bare numbers is a table of guesses.
4. **W6's naming strategy on paper**: which class names, which registry parent, and
   whether a stub controller must exist before the interface.
5. **A kernelcache unwrapper, if Apple's build must be inspected.** The local IPSW's
   `kernelcache.release.iphone7` is an **IM4P** container with a compressed payload —
   167 k strings and no class names — so `strings` answers nothing.

## 6. What is built, as of the first pass

W1 and W2a are implemented and compiled. Both are log-only — they read memory and
print, they write nothing to any device.

**Where:** `bsd/dev/op2_rpm.c`, function `op2_wcnss_probe()`, called at the end of
`op2_rpm_init()`. It lives there because `op2_smem_get_entry()` is `static` in that
file and the RPM path is what proves the SMEM mapping is real; §5.2 moves it out once
it has answered something. `op2_rpm_init()` runs during the GPU's first clock request,
so the probe runs on every boot without a new driver or a new boot flag.

**Build:** `XNU_SRC=/Users/tulsiojha/Documents/vivo-wifi-8916 ./tools/build-xnu-msm8916.sh`
— exit 0, artifact `kernel.development.msm8916` 10,437,544 B, and all five format
strings verified present in the binary (`strings -a | grep -cF`), because a clean exit
is not evidence that the code was linked in.

**What the log will say, and what each answer means:**

```
OP2 WCNSS: W1 smem heap toc N/512 allocated
OP2 WCNSS: W1 channel table <bytes> B -> <n> entries
OP2 WCNSS: W1 ch<i> "<name>" cid=<n> type=<n>        (one line per named channel)
OP2 WCNSS: W1 item 0x1a6 size <n> state 0x<dw>
OP2 WCNSS: W2a peripheral_mem <16 bytes>
```

| reading | meaning | next |
|---|---|---|
| channel names are real ASCII (`rpm_requests`, `IPCRTR`, `WCNSS_CTRL`…) | the TOC and base are right | W2b — the SCM call |
| channel table absent or names are garbage | SMEM base or TOC layout is wrong for this build | fix W1 before anything else |
| `0x1a6` absent | the PIL state item is not allocated yet | expected before the firmware runs; W2b creates it |
| `peripheral_mem` starts `7f 45 4c 46` | **the bootloader already staged `wcnss.mbn`** | no firmware file needed — go straight to W2b |
| `peripheral_mem` is zeros | the APPS must supply the image | the firmware question is now open, and it needs the user's own dump |

Two things this probe deliberately does **not** do: it does not touch any WCNSS
register, and it does not write SMEM. A first boot that only reads cannot wedge the
core or the interconnect — the failure mode B213/B214 hit was a write to a region
that was not what it was assumed to be.


## 7. Risks

- **Firmware supply.** `wcnss.mbn` is proprietary and must come from the user's own
  dump. If W2a finds it already staged at 0x8bd00000, this risk disappears.
- **NV / calibration.** Without it the MAC may be invalid and TX may refuse to start —
  a failure that looks like a driver bug.
- **WCNSS is a computer.** A bad auth or a wrong image leaves a core hung with no
  panic; the only instrument is SMEM item 0x1a6 and the error GPIO. Every wait above
  W2b must be a timeout with a printed code, never an unbounded poll.
- **Two halves, one seam.** W5 and W6 can both pass and the product still not work;
  the seam is the frame format and the MAC state machine. Budget a rung for it.
- **This is larger than the GPU work.** The GPU is one rung from a named program;
  Wi-Fi is a subsystem that has never run on this kernel. Do not size it by the GPU's
  boot count.
