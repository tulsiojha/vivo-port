# Rootfs staging — what is on the device, and what is not

The iOS 12.5.7 (16H81) rootfs on this device is a **hand-assembled subset**, not a
copy of the IPSW. That is deliberate — the `system` partition is 3 GiB and cannot
grow — but it means every missing tree is a potential runtime failure that looks
like a kernel bug.

Measured 2026-11-25 against `out/038-87140-050.dmg`:

| | source | on device | missing |
|---|---|---|---|
| `/System/Library` top-level trees | 93 | 9 | **84** (1006 MB) |
| `/Applications` | 74 | 18 | 56 |

The nine trees that **are** present:

```
Caches  CoreServices  DuetExpertCenter  Extensions  Filesystems
Fonts   Frameworks    LaunchDaemons     PrivateFrameworks
```

`DuetExpertCenter` was added on 2026-11-25; before that it was missing too.

Free space inside the image: **201 MiB**. So the 1006 MB of missing trees cannot be
restored wholesale. Restore only what a specific failure needs, chosen from evidence
(a `PROC_EXIT` line, an assertion, a missing path in a log) — never by copying a
directory "because it looks important".

## Why this matters

A missing tree does not announce itself. The first case found cost a whole session:

`/System/Library/DuetExpertCenter/Assets/Assets.bundle/ATXAppPredictorAssetMapping.plist`
was absent, so SpringBoard threw

```
*** Assertion failure in -[ATXAppPredictorAssetMapping init]
    AppPredictionClient/ATXAppPredictorAssetMapping.m:30
*** Terminating app ... 'Could not load ATXAppPredictorAssetMapping data'
PROC_EXIT: pid=42[SpringBoard] rv=0x6 (sig 6)
```

…and launchd relaunched it. On screen that reads as a **loading spinner**, which is
easy to misattribute to whatever gesture preceded it. It fired on every boot.

## Mounting the source IPSW

```
hdiutil attach -readonly -nobrowse out/038-87140-050.dmg
# -> /Volumes/PeaceUpdate16H81.N56N66OS
```

**Do not pass `-imagekey diskimage-class=CRawDiskImage` for the IPSW.** It is zlib
compressed, not raw, and the flag fails with `image not recognized`. That flag *is*
required for `out/ios12-root.hfs`.

## Editing the image without rebuilding it

A rebuild from `out/ios12-root` would silently discard patches that exist only in the
image, so edit the image in place:

```
hdiutil attach -readwrite -nobrowse -imagekey diskimage-class=CRawDiskImage out/ios12-root.hfs
ditto "<source dir>" /Volumes/root/<dest dir>
sync
hdiutil detach /Volumes/root
```

Then **verify journaling from the volume header**, not from `diskutil` — on a
read-only mount `diskutil` reports plain `HFS+` and looks alarming:

```python
import struct
f = open('out/ios12-root.hfs','rb'); f.seek(1024); h = f.read(512)
sig, ver, attr = struct.unpack('>HHI', h[:8])
print(hex(sig), bool(attr & 0x2000), h[8:12])   # expect 0x482b True b'HFSJ'
```

Clean means: `attributes` bit `0x2000` set (journaled), bit `0x100` set (unmounted),
bit `0x200` clear (not inconsistent), `lastMountedVersion == 'HFSJ'`.

Also mirror the change into `out/ios12-root` so the staging tree does not drift from
the image in the other direction.

## Deploying

```
fastboot flash system out/ios12-root.hfs -S150M
```

Use `~/Downloads/vivo_fastboot/fastboot`; the homebrew one fails. It sends ~19 sparse
chunks of 150 MB and takes ~3 minutes.

**Failure mode to expect:** it can die mid-flash with `e000404f` on writes then
`e00002ed` on the status read. That is not retryable — `reboot-bootloader` is also
refused at that point. Only a physical power cycle clears it, and until the flash is
redone the system partition is partially written so the device will not boot. Do not
loop retries; stop and ask for the power cycle.

Rollback image: `out/ios12-root-rollback.hfs`.

## Known open gap: apps close while opening (cause identified, fix unverified)

Reported 2026-11-25: apps close while opening or navigating. It is **not** a missing
resource and **not** memory (zero jetsam kills, see B156) — it is our own input driver.

`op2_autoinput` defaults to **1**, whose contract is "pulse Home until the Lock Screen
is lit, then stop forever". The stop test is `op2_lock_screen_lit()`, the framebuffer
heuristic that is blind under `op2fb_scanout=1`. Whenever it fails — app launch,
surface change, page swipe — `case 18` returns the state machine to `case 0`, which
presses Home every ~6 s and closes the app the user just opened. Old log evidence:
`pulsing Home button to wake display (poll cycle 33)` at t=100 s.

The fix (gate both transitions on `sHandsOnUnlocked`) is compiled and packed but has
**never been booted**. Verify by looking for the absence of `pulsing Home button`
after `=== HANDS-ON MODE ===`. If apps still close after that, *then* return to this
inventory and capture a `PROC_EXIT` line.
