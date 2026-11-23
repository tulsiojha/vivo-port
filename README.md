# iOS 12 on vivo Y21L (MSM8916) — clean port

Goal: boot Apple's open-source XNU (`xnu-4903.270.47`, iOS 12.5.7 generation,
from the iPhone 6 Plus IPSW in this directory) on the **vivo Y21L / PD1309F_EX**
using [Veerhooda/iOS](https://github.com/Veerhooda/iOS) as the reference
implementation. The reference runs the same iOS build on a OnePlus 2 (MSM8994);
this port re-targets it to the MSM8916.

This is a fresh tree. Only these inputs are used:

- `device-info/` — `vivo-y21l-profile.md`, `getprop.txt`, stock `boot.img`,
  `emmc_appsboot.mbn`, OEM zips
- `vivo.dtb` — device tree extracted from the device
- `iPhone_5.5_12.5.7_16H81_Restore.ipsw` — the exact IPSW the reference uses
- `shim/`, `tools/`, `xnu/` — copies of the reference trees, adapted here
  (`xnu/` is on a new `msm8916` branch; do not push it to Apple's OSS remote)

## Scope (current)

Foundation first:

1. **M0** — prove AArch64 entry from the stock 32-bit LK and get a boot shim
   printing diagnostics to a visible channel.
2. **M1** — load the XNU Mach-O, build ADT + `boot_args`, jump to XNU, get a
   live kernel log (ramoops / USB serial / framebuffer).
3. **M2** — MSM8916 board config, GICv2 + arch timer, platform expert.
4. **M3** — eMMC/SDHCI driver, HFS+ root on `userdata`, launchd.
5. Later: framebuffer console, touch/buttons, Battery, GPU (Adreno 306),
   Wi-Fi, etc.

See [`docs/01-port-plan.md`](docs/01-port-plan.md) for details and
[`docs/02-aarch64-entry.md`](docs/02-aarch64-entry.md) for the M0 gate.

## Hardware at a glance

| | Reference (OnePlus 2) | This device (vivo Y21L) |
|---|---|---|
| SoC | MSM8994, 4×A53 + 4×A57 | MSM8916, 4×A53 |
| RAM | ~4 GiB, physBase `0x10200000` | ~1 GiB @ `0x80000000`, plan physBase `0x90000000` |
| Boot | 64-bit LK, x0=DTB | **32-bit ARM LK**, SMC state switch needed |
| Boot.img | v0, kernel @ `0x00080000`, page 4096 | v0, kernel @ `0x80008000`, page **2048** |
| eMMC | SDHCI @ `0xf9824900` | SDHCI @ `0x7824900` |
| Display | MDP5 1080×1920, fb @ `0x03401000` | MDSS NT35510S 480×854, fb @ `0x83000000` |
| GPU | Adreno 430 (A4xx) | Adreno 306 (A3xx) |
| Touch | Synaptics S3320, I²C-4 `0x20` | Synaptics RMI4/3202, I²C-5 `0x20` |
| UART | PL011 (ramoops console) | msm-lsuart `0x78b0000` (no connector?) |
| USB | DWC3 | ChipIdea HSUSB @ `0x78d9000` |

Full constants: [`docs/00-device-analysis.md`](docs/00-device-analysis.md).

## Safety

- TWRP is installed; keep a recovery cookie armed and a software deadline in
  every test image.
- Prefer `fastboot boot` (temporary) over flashing. If a given LK requires
  flashing the `boot` partition, back it up first and restore from TWRP.
- Never touch modem/persist/frp partitions.

## Current status

**M0 PASSED (2026-11-19).** A/B timing on hardware proved the AArch64 shim
executes (12 s programmed → ~13 s logo; ARM32 stub 4 s → ~5 s logo). Stock LK
handles the state switch; no custom bootloader needed. The command-mode panel
never repaints, so colour-based readouts are invalid — use timing or the USB
serial console.

**M1 PASSED (2026-11-19).** A fake arm64 Mach-O payload (6 s timer → PS_HOLD)
was loaded through the full handoff: payload detection, segment relocation to
PA `0x90000000`, ADT/boot_args construction, and jump. The progress ladder
produced the predicted ~20 s logo duration on hardware.

**M2 and M3 PASSED.** MSM8916 platform bring-up (GICv2, arch timer, two-core
SMP via `qcom,arm-cortex-acc`) reaches BSD init, and an HFS+ root on the eMMC
`system` partition brings up `/sbin/launchd` as PID 1 with SpringBoard and
backboardd exec'd.

**M4 in progress.** The display path works end to end — SpringBoard allocates
and presents a 1242×2208 surface and our driver scales it to the 480×854 panel
— but userland draws only the boot logo and then stops. The open question is
which call SpringBoard is parked in; see `docs/01-port-plan.md`, "Where M4
stands".

### Capturing an early XNU log

The XNU serial sink writes `kprintf` output to the persistent 260,000-byte
ramoops ring at `0xbff00000`. Build the next test image with
`VIVO_DUMP_RAMOOPS=1`; on the following boot the shim exposes a temporary
CDC-ACM device, copies the *previous* boot's ring to it, then proceeds with
the usual payload handoff.

Run this before booting the image, then keep the phone connected by USB:

```
python3 tools/capture-ramoops.py out/ramoops-dump.log
VIVO_DUMP_RAMOOPS=1 python3 shim/build.py --payload out/vivo-xnu-payload.bin \
  --output out/vivo-xnu-ramoops.img
```

The capture tool records up to four USB re-enumerations. Each log is delimited
by `===== PREVIOUS RAMOOPS =====` and `===== END PREVIOUS RAMOOPS =====`, and
the banner carries two diagnostics:

```
phy 04241234 host=up
```

`phy` is the ULPI vendor/product ID read back from the PHY (`0x00000000` or
`0xffffffff` means the PHY is unpowered or unclocked). `host=` reports whether
the configuration was actually selected.

### USB console: how it actually works

**The shim must not touch the PHY or the clock tree.** LK/XBL hand over a fully
configured HSUSB block; the shim only takes over the ChipIdea *core*:

```c
wr(CI_PORTSC1, PORTSC_PTS_ULPI);
wr(CI_ENDPTLISTADDR, QH_BASE);
wr(CI_USBMODE, USBMODE_DEVICE);
wr(CI_ENDPTFLUSH, 0xffffffff);
delay 20 ms; wr(CI_USBSTS, read);
qh_init(EP0 OUT/IN); ep_enable(EP0 both dirs);
wr(CI_USBINTR, 0);
usb_phy_attach();              /* USBCMD |= RUN | ATTACH */
```

That is the whole bring-up. The host enumerates `/dev/cu.usbmodemV001M1` in
about a second and the shim streams its console.

This is the reference project's "LK leaves USB alive" rule, and it is load
bearing: a PHY power-on reset wipes the vendor registers XBL programmed, and
the shim has no SPMI driver to re-enable `HSUSB_1p8`/`HSUSB_3p3`, so the PHY
never recovers. ULPI then reads `0x0000` forever and the host sees no connect
at all. Enabling the GCC clock tree and forcing the VBUS mimic
(`ULPI_MISC_A`, `GENCONFIG_2`, `USBCMD.SESS_VLD_CTRL`) were each measured to
make things worse, not better. That path is preserved behind
`VIVO_USB_FULL_PHY_INIT` for reference only.

`vivo.dtb` explains why the PHY side is a trap: `qcom,hsusb-otg-otg-control`
is `<2>` (`OTG_PMIC_CONTROL`), so VBUS validity comes from the PMIC over SPMI,
not from the PHY comparator.

#### Gadget-side requirements (these are real and were each broken once)

1. **EP0 control transfers complete their status stage** — the status stage
   runs in the opposite direction to the data stage and has to be primed
   explicitly; a missing status stage makes macOS time out and never publish
   `/dev/cu.*`.
2. **The data endpoints are enabled** — EP1 (interrupt IN), EP2 (bulk OUT)
   and EP3 (bulk IN) need `ENDPTCTRL` RXE/TXE set after `SET_CONFIGURATION`,
   otherwise `AppleUSBCDCACMData` fails to start.
3. **dTDs carry IOC (token bit 15)** — without it `ENDPTCOMPLETE` is never
   raised and the bulk ring stalls after the first 64-byte packet.
4. **The wait loop must poll** — `poweroff_after()` calls `usb_console_poll()`
   while it spins. A bare spin loop never services EP0, so enumeration stalls
   even though the pull-up is up.

### Reading the log

The host only opens the port after enumeration, so anything printed earlier is
gone. The ring still holds it: write `D` to the port and the shim replays the
whole ramoops log.

```
python3 tools/shim-console.py D        # dump the log
python3 tools/shim-console.py R        # reboot the phone into fastboot
```

`R` drops PS_HOLD, which is what makes host-side iteration possible with no
physical access to the phone.

Build flags:

| flag | effect |
|---|---|
| `VIVO_USB_REMOTE_RESET=1` | adds the `D`/`R` command channel on EP2 OUT |
| `VIVO_USB_HOLD=1` | never power off; service USB indefinitely |
| `VIVO_USB_PROBE=1` | 3-bit timing-channel probe (`usb_probe_mimic()`) |
| `VIVO_USB_FULL_PHY_INIT=1` | the old PHY bring-up, known not to work |

### Channels that do not work on this device

- **Framebuffer text** — the panel is frozen at handoff (LK stops MDP/DSI).
  `0x83000000` is the right address (`splash_region@83000000`, size
  `0x1400000`) but nothing repaints; only the vivo logo shows.
- **ramoops/pstore via Android** — the DTB has no ramoops/pstore node, so
  `/proc/last_kmsg` on the stock ROM is not backed by `0xbff00000`.
- **`log stream` on the host** — blocked by the sandbox.
- **`ioreg` alone** — macOS creates no `IOUSBHostDevice` on failed
  enumeration, so it cannot distinguish "no connect" from "bad descriptors".
