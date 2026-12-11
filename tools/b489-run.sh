#!/bin/bash
#
# b489: THE DEVICE CLASS MUST BE AN MTLIOAccelDevice SUBCLASS
#
# b486 was not a lookup failure. It was a SHAPE failure, and the disassembly
# says so plainly. registerService: at Metal.framework 0x182fd84d4 does:
#
#   0x182fd8600  ldr  x0, [x8, #0xf48]        ; GOT slot 0x1b858c000+0xf48
#   0x182fd860c  add  x1, x8, #0xba           ; "class"
#   0x182fd8610  bl   objc_msgSend            ; [<that class> class]
#   0x182fd861c  add  x1, x8, #0x3b8          ; "isSubclassOfClass:"
#   0x182fd8620  mov  x0, x22                 ; x22 = the class from the bundle
#   0x182fd8624  bl   objc_msgSend
#   0x182fd8628  cbz  w0, 0x182fd866c         ; <-- return, no alloc, no init
#   0x182fd862c  ...  [x22 alloc] / initWithAcceleratorPort:
#
# Resolving that GOT slot in the cache gives a class whose chain is
#
#     MTLIOAccelDevice -> _MTLDevice -> NSObject
#
# so the guard is `[cls isSubclassOfClass:[MTLIOAccelDevice class]]`, NOT the
# NSObject check this project had recorded. b486 shipped an NSObject subclass,
# failed at 0x182fd8628, and returned before alloc. Both class lookups may have
# succeeded all along.
#
# b489 fixes the shape: the plugin creates OP2MetalDevice at runtime with
# objc_allocateClassPair(MTLIOAccelDevice, "OP2MetalDevice", 0), so it inherits
# Apple's generic accelerator implementation of MTLDevice -- and b486 proved
# our nub already answers that ABI (AGXGLDriver's `sel 7 in=16` then
# `sel 2 out=600` is exactly the pair -initWithAcceleratorPort: makes).
#
# metal=2 stays: no MetalPluginClassName is published, so the loader skips
# -[NSBundle classNamed:] (which matches a class by its IMAGE, and a runtime
# class has none) and goes straight to -principalClass, a plain
# NSClassFromString after CFBundle has loaded the executable.
#
# What success looks like
#   OP2 METAL: base class MTLIOAccelDevice -> found
#   OP2 METAL: created OP2MetalDevice (MTLIOAccelDevice subclass), ...
#   OP2 METAL: guard isSubclassOfClass:MTLIOAccelDevice -> 1
#   OP2 METAL: -initWithAcceleratorPort:0x...
#   OP2 METAL:   [super initWithAcceleratorPort:] -> non-nil
#   OP2 METAL:   device ready, MTLDevice=1 MTLDeviceSPI=1
#
# What failure looks like, and each line names its own cause
#   base class MTLIOAccelDevice -> MISSING     Metal not loaded in that process
#   guard isSubclassOfClass:... -> 0           the class pair did not take
#   [super initWithAcceleratorPort:] -> NIL    our ioctl ABI did not answer
#
# Usage: tools/b489-run.sh [TAG] [LIVE_SECS] [RING_SECS]
#
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b489}"
LIVE_SECS="${2:-760}"
RING_SECS="${3:-120}"
RECOVERY="out/recovery-b1.img"
IMG="out/b489-b1.img"
FB=~/Downloads/vivo_fastboot/fastboot
fb() { perl -e 'alarm 120; exec @ARGV' "$@" 2>&1; }
# The system flash is 3.0 GB and takes ~3 min on a good link and far longer on
# a slow one. It must NOT go through fb(): a 120 s alarm killed the transfer
# mid-chunk on the first attempt at this run, the log stopped at "sending
# sparse 'system'..." and the runner sat on a dead child for 15 minutes.
# b485 called the binary directly for this step; that is what this does, with
# a timeout long enough to fail honestly rather than silently.
fbsys() { perl -e 'alarm 1500; exec @ARGV' "$@" 2>&1; }

wait_fastboot() {
    local i out
    for i in $(seq 1 "${1:-400}"); do
        # NOT `fb devices | grep -q .`: grep -q exits at the first match,
        # closing the pipe, fastboot takes SIGPIPE, and under `set -o pipefail`
        # the pipeline reports failure while the device is right there. Racy,
        # so it passes sometimes -- which is worse than always failing.
        if out=$(fb "$FB" devices 2>/dev/null) && [ -n "$out" ]; then
            return 0
        fi
        sleep 1
    done
    return 1
}

# Recover only when the boot produced nothing at all -- a boot that ended in
# its own reset into fastboot is the ordinary end of a run, and flashing the
# recovery image then is how a phone becomes unreachable (b455).
recover() {
    local attempt
    if [[ "${FLASHED:-0}" != "1" || "${GOTLOG:-0}" == "1" ]]; then
        echo "    (run reached its capture; leaving the phone as it is)"
        return 0
    fi
    echo "=== recovery: flashed but captured nothing -- flashing the safe image ==="
    for attempt in 1 2 3; do
        if wait_fastboot 40; then
            if fb "$FB" flash boot "$RECOVERY" >/tmp/flash-rec.log 2>&1; then
                fb "$FB" reboot >/dev/null 2>&1
                echo "    RECOVERED - safe image (op2_gpu=0) flashed and booted"
                return 0
            fi
        fi
        echo "    recovery attempt ${attempt}: no fastboot"
        sleep 3
    done
    echo "    (device left as-is)"
    return 0
}
# An EXIT trap that only returns swallows the script's exit status: the
# preflight abort above exited 2 and the runner still reported 0, which is a
# run that flashed nothing claiming success. Capture the status and re-raise it.
trap 'rc=$?; recover; exit $rc' EXIT

flash_boot() {
    local img="$1" attempt
    for attempt in 1 2 3; do
        if fb "$FB" flash boot "$img" > /tmp/flash.log 2>&1; then
            tail -2 /tmp/flash.log
            return 0
        fi
        echo "    flash attempt ${attempt} FAILED:"
        grep -a "FAILED\|error" /tmp/flash.log | sed 's/^/      /'
        fb "$FB" reboot-bootloader >/dev/null 2>&1
        sleep 14
        wait_fastboot 90 || return 1
        sleep 2
    done
    return 1
}

# Every alternative is a substring of RENDERED text, not a format string.
SHOW='OP2 METAL:\|OP2 AGX:\|OP2 AGX: T\|newUserClient requested\|OP2 FB: metal\|MetalPlugin\|metal disabled\|SIGDELIV\|PROC_EXIT\|USER_BREAKPOINT\|CFRelease\|now showing\|panic\|Panic\|MISSING \|newCommandQueue\|newTexture'

preflight() {
    local img="$1" bad=0 dump=/tmp/b489-preflight.strings

    strings -a "$img" > "$dump" 2>/dev/null
    if [[ ! -s "$dump" ]]; then
        echo "!! could not read $img"; return 1
    fi

    # The cmdline. metal=2 is the whole experiment; without it the framebuffer
    # names AGXMetalA8 and our bundle is never looked at.
    if ! grep -q "metal=2" "$dump"; then
        echo "!! $img does NOT carry metal=2 -- the accelerator would still"
        echo "   name AGXMetalA8 and this boot would repeat b485."
        bad=1
    fi
    # The publish line must be the PARAMETERISED one, not the hardcoded pair
    # from b485: a stale binary would still print a plausible line.
    if ! grep -q "naming %s/%s" "$dump"; then
        echo "!! $img is missing \"naming %s/%s\" -- OP2Framebuffer.cpp did"
        echo "   not compile in (mkimages repackages; it does not compile)."
        bad=1
    fi
    if grep -q "naming AGXMetalA8/AGXPrincipalDevice" "$dump"; then
        echo "!! $img still carries the hardcoded b485 publish line."
        bad=1
    fi
    # The two names the loader will read off the service.
    for s in OP2Metal OP2MetalDevice; do
        if ! grep -qx "$s" "$dump"; then
            echo "!! $img is missing the literal \"$s\"."
            bad=1
        fi
    done
    # metal=2 must take the principalClass path. If this string is absent the
    # boot would repeat b486 with one variable changed for no reason.
    if ! grep -q "(principalClass)" "$dump"; then
        echo "!! $img is missing the \"(principalClass)\" publish path."
        bad=1
    fi
    # The plugin's own log prefix, in the kernel, proves the kernel side of
    # the channel exists before we ask the plugin to use it.
    for t in "newUserClient requested type" "T%u %s sel=%u" "rc=0x%x sel=%u"; do
        if ! grep -qF "$t" "$dump"; then
            echo "!! $img is missing the ordered trace string \"$t\" --"
            echo "   this boot would repeat b488's blind spot."
            bad=1
        fi
    done
    if ! grep -q "OP2 METAL: %s" "$dump"; then
        echo "!! $img is missing the \"OP2 METAL: %s\" relay in OP2AGX.cpp --"
        echo "   the plugin's only diagnostic channel would be a no-op."
        bad=1
    fi
    # The client-open line still has to be there: at metal=2 our plugin opens
    # the client, so its absence means the plugin never got as far as init.
    if ! grep -q "OP2 AGX: user client opened" "$dump"; then
        echo "!! $img is missing the user-client-open line."
        bad=1
    fi
    return $bad
}

echo "=== b489: does an MTLIOAccelDevice subclass get instantiated? ==="
if ! preflight "$IMG"; then
    echo "!! preflight failed -- not flashing a known-wrong image"; exit 2
fi
echo "    preflight: metal=2, \"naming %s/%s\", OP2Metal, OP2MetalDevice,"
echo "               \"OP2 METAL: %s\", user-client-open"

# The system image must be a clean file on disk, not a mounted volume whose
# writes may still be in flight -- fastboot reads the raw bytes.
if [[ -n "$(diskutil info /dev/disk8 2>/dev/null | awk -F': *' '/Mount Point/ {print $2}')" ]]; then
    echo "!! out/ios12-root.hfs is still mounted -- unmount it first:"
    echo "     diskutil unmount /Volumes/root"
    echo "   (the bundle was installed by tools/op2metal/install-rootfs.sh)"
    exit 2
fi
# And it must actually contain the bundle, because the flash is 3 minutes and
# a rootfs without OP2Metal.bundle answers a different question.
#
# NOTE: grep the image directly, not `strings | grep`. strings exits non-zero
# with "failed to flush output" on a 3 GB file, and under `set -o pipefail`
# that failure becomes the pipeline's status even when grep matched -- which
# is exactly how the first version of this check reported a bundle that WAS
# installed as missing.
# "guard isSubclassOfClass" exists only in the b489 plugin. Its absence means
# the rootfs still holds the NSObject-subclass build and this boot would repeat
# b486 with a different story attached to it.
if ! LC_ALL=C grep -qa "guard isSubclassOfClass" out/ios12-root.hfs; then
    echo "!! out/ios12-root.hfs does not contain the REBUILT OP2Metal.bundle"
    echo "   (no \"guard isSubclassOfClass\" string). Run"
    echo "   tools/op2metal/install-rootfs.sh -- the old bundle repeats b486."
    exit 2
fi
if ! LC_ALL=C grep -qa "MTLIOAccelDevice" out/ios12-root.hfs; then
    echo "!! the installed bundle does not name MTLIOAccelDevice -- it would"
    echo "   fail the loader's guard again."
    exit 2
fi
if ! LC_ALL=C grep -qa "org.op2.OP2Metal" out/ios12-root.hfs; then
    echo "!! out/ios12-root.hfs does not contain OP2Metal.bundle --"
    echo "   run tools/op2metal/install-rootfs.sh first."
    exit 2
fi
echo "    rootfs: OP2Metal.bundle present, image unmounted"

echo "=== waiting for fastboot (up to ${WAIT_SECS:-900}s) ==="
if ! wait_fastboot "${WAIT_SECS:-900}"; then
    echo "!! no fastboot after ${WAIT_SECS:-900}s -- nothing flashed, nothing captured"
    exit 2
fi
echo "    fastboot is up"

if [[ "${SKIP_ROOTFS:-0}" != "1" ]]; then
    # The inline loop this replaced called fastboot with stdout on a file, so
    # its progress was block-buffered and the log sat at 0 bytes for the whole
    # transfer. b489 lost 23 minutes to that: a stalled flash and a slow one
    # were indistinguishable, and only a 25-minute alarm could tell them apart.
    # tools/flash-system-robust.sh gives fastboot a pty, watches the log's
    # size, and calls 120 s of no growth a stall.
    echo "=== flashing the system partition ($(du -h out/ios12-root.hfs | cut -f1)) ==="
    if ! bash tools/flash-system-robust.sh out/ios12-root.hfs --log /tmp/b489-system.log; then
        echo "!! system flash failed -- OP2Metal.bundle would not be on the"
        echo "   device, so this boot could not answer its question."
        exit 2
    fi
    wait_fastboot 180 || { echo "!! lost fastboot after the system flash"; exit 2; }
fi

echo "=== boot: flash b489, live capture ${LIVE_SECS}s ==="
if ! flash_boot "$IMG"; then
    echo "!! could not flash - NOT capturing (a stale log would lie)"; exit 2
fi
FLASHED=1
fb "$FB" reboot >/dev/null 2>&1
rm -f "/tmp/${TAG}-live.log"
python3 tools/m2-capture.py "$LIVE_SECS" "/tmp/${TAG}-live.log" >/dev/null 2>&1
echo "    /tmp/${TAG}-live.log: $(wc -c < "/tmp/${TAG}-live.log") bytes"
if [[ -s "/tmp/${TAG}-live.log" ]]; then GOTLOG=1; fi

echo "    --- the plugin ---"
grep -a "OP2 METAL:" "/tmp/${TAG}-live.log" 2>/dev/null | tr -d '\r' | sed 's/^/    /' | head -80

echo "    --- everything else ---"
grep -a "$SHOW" "/tmp/${TAG}-live.log" 2>/dev/null | tr -d '\r' | sed 's/^/    /' | head -40

echo "    --- verdict ---"
printf '      published:      %s\n' "$(grep -ac 'published AGXAccelerator' "/tmp/${TAG}-live.log" 2>/dev/null || echo 0)"
printf '      plugin loaded:  %s\n' "$(grep -ac 'OP2 METAL: plugin loaded' "/tmp/${TAG}-live.log" 2>/dev/null || echo 0)"
printf '      init calls:     %s\n' "$(grep -ac 'initWithAcceleratorPort' "/tmp/${TAG}-live.log" 2>/dev/null || echo 0)"
printf '      device ready:   %s\n' "$(grep -ac 'device ready' "/tmp/${TAG}-live.log" 2>/dev/null || echo 0)"
printf '      refused:        %s\n' "$(grep -ac 'REFUSING device' "/tmp/${TAG}-live.log" 2>/dev/null || echo 0)"
printf '      base found:     %s\n' "$(grep -ac 'base class MTLIOAccelDevice -> found' "/tmp/${TAG}-live.log" 2>/dev/null || echo 0)"
printf '      class created:  %s\n' "$(grep -ac 'created OP2MetalDevice' "/tmp/${TAG}-live.log" 2>/dev/null || echo 0)"
printf '      guard pass:     %s\n' "$(grep -ac 'guard isSubclassOfClass:MTLIOAccelDevice -> 1' "/tmp/${TAG}-live.log" 2>/dev/null || echo 0)"
printf '      super non-nil:  %s\n' "$(grep -ac 'super initWithAcceleratorPort:\] -> non-nil' "/tmp/${TAG}-live.log" 2>/dev/null || echo 0)"
printf '      MTLAddDevice:   %s\n' "$(grep -ac 'MTLAddDevice' "/tmp/${TAG}-live.log" 2>/dev/null || echo 0)"
printf '      CALL lines:     %s\n' "$(grep -ac 'OP2 METAL: CALL' "/tmp/${TAG}-live.log" 2>/dev/null || echo 0)"
printf '      clients opened: %s\n' "$(grep -ac 'OP2 AGX: user client opened' "/tmp/${TAG}-live.log" 2>/dev/null || echo 0)"
printf '      SIGDELIV:       %s\n' "$(grep -ac 'SIGDELIV' "/tmp/${TAG}-live.log" 2>/dev/null || echo 0)"
printf '      PROC_EXIT:      %s\n' "$(grep -ac 'PROC_EXIT' "/tmp/${TAG}-live.log" 2>/dev/null || echo 0)"

echo "=== the same boot, a later window: capture ${RING_SECS}s ==="
rm -f "/tmp/${TAG}-ring.log"
python3 tools/m2-capture.py "$RING_SECS" "/tmp/${TAG}-ring.log" >/dev/null 2>&1
echo "    /tmp/${TAG}-ring.log: $(wc -c < "/tmp/${TAG}-ring.log") bytes"
grep -a "$SHOW" "/tmp/${TAG}-ring.log" 2>/dev/null | tr -d '\r' | sed 's/^/    /' | head -40

echo "done"
