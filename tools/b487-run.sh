#!/bin/bash
#
# b487: WHICH CLASS LOOKUP IS LYING?
#
# b486 answered its question and the answer was not the one asked for. The
# bundle loaded into backboardd (pid 46), +load ran to completion, both
# protocols were found, conformance to MTLDevice and MTLDeviceSPI was
# established -- and then the loader asked the class for -bundleForClass, got
# nil, and stopped. -initWithAcceleratorPort: was never called. One CALL line,
# zero devices.
#
# That is consistent with exactly one reading of the loader:
#
#   cls = [bundle classNamed:<MetalPluginClassName>]
#   if (!cls) cls = [bundle principalClass]
#   if (![cls isSubclassOfClass:[NSObject class]]) return
#   dev = [[cls alloc] initWithAcceleratorPort:svc]     <- never reached
#
# because the alloc/init at 0x182fd862c is only reached when cls is non-nil.
# So BOTH lookups returned nil, even though +load proved the image was loaded
# and NSPrincipalClass names a class that exists.
#
# This boot removes one of the two lookups: metal=2 now publishes NO
# MetalPluginClassName, so the loader skips classNamed: entirely and goes
# straight to -principalClass. metal=3 keeps both, so the paths can be
# compared without rebuilding the rootfs.
#
# The plugin was also rebuilt to answer the question directly: it implements
# +bundleForClass (the hook Foundation consults, which b486's stub answered
# with nil) and, on the main queue after the load has finished, it asks its own
# bundle for infoDictionary, NSPrincipalClass, classNamed: and principalClass,
# and logs all four. Those four lines say which lookup fails and why, whichever
# path this boot takes.
#
# What success looks like
#   OP2 METAL: -initWithAcceleratorPort:0x...
#   OP2 METAL:   device ready, MTLDevice=1 MTLDeviceSPI=1
#   OP2 METAL: CALL   OP2MetalDevice <selector>
#
# What failure looks like, and it is still informative
#   probe: classNamed: -> nil        the class is not considered part of the bundle
#   probe: principalClass -> nil     Foundation will not resolve NSPrincipalClass
#   probe: NSPrincipalClass = NIL    the plist was not parsed
#
# Usage: tools/b487-run.sh [TAG] [LIVE_SECS] [RING_SECS]
#
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b487}"
LIVE_SECS="${2:-760}"
RING_SECS="${3:-120}"
RECOVERY="out/recovery-b1.img"
IMG="out/b487-b1.img"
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
    local i
    for i in $(seq 1 "${1:-400}"); do
        fb "$FB" devices 2>/dev/null | grep -q . && return 0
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
trap recover EXIT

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
SHOW='OP2 METAL:\|OP2 AGX:\|OP2 FB: metal\|MetalPlugin\|metal disabled\|SIGDELIV\|PROC_EXIT\|USER_BREAKPOINT\|CFRelease\|now showing\|panic\|Panic'

preflight() {
    local img="$1" bad=0 dump=/tmp/b487-preflight.strings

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

echo "=== b487: does Metal load OP2Metal.bundle, and what does it ask for? ==="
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
if ! LC_ALL=C grep -qa "probe: principalClass" out/ios12-root.hfs; then
    echo "!! out/ios12-root.hfs does not contain the REBUILT OP2Metal.bundle"
    echo "   (no \"probe: principalClass\" string). The old bundle answers a"
    echo "   different question -- run tools/op2metal/install-rootfs.sh."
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
    echo "=== flashing the system partition ($(du -h out/ios12-root.hfs | cut -f1)) ==="
    # 3.0 GB over USB and it fails late. The tell is the total time: a failure
    # in milliseconds never touched the device (stale handle), a failure after
    # a few seconds hit a USB stall, and e000404f means the bootloader wedged.
    # Every retry therefore re-establishes the device first.
    ok=0
    for attempt in 1 2 3 4 5; do
        sleep 8
        echo "    attempt ${attempt}: flashing 3.0 GB, this takes ~3 min"
        if fbsys "$FB" flash system out/ios12-root.hfs -S150M \
                > /tmp/b487-system.log 2>&1; then
            ok=1
            break
        fi
        echo "    attempt ${attempt} FAILED:"
        tail -4 /tmp/b487-system.log | sed 's/^/      /'
        if grep -qa "e000404f" /tmp/b487-system.log; then
            echo "    e000404f -> reboot-bootloader before retrying"
            fb "$FB" reboot-bootloader >/dev/null 2>&1
            sleep 6
        elif grep -qa "e00002d8" /tmp/b487-system.log; then
            # e00002d8 is "no device": the phone fell off the bus mid-transfer
            # (b487 attempt 1 died at 400 s this way). It then reboots into
            # whatever rootfs is on the eMMC and runs for op2_maxboot before
            # coming back to fastboot, so the wait has to cover a whole boot.
            echo "    e00002d8 -> device dropped off the bus; waiting for it to"
            echo "    reboot and reach fastboot (up to 1000 s)"
        elif grep -qa "e00002ed\|e00002c0" /tmp/b487-system.log; then
            echo "    e00002ed/e00002c0 -> transient; waiting 8 s and retrying"
            sleep 8
        fi
        # 120 s was not enough: after a dropped transfer the device has to boot
        # and hit its own cap first. This wait is the difference between a retry
        # and a run that ends with a half-written system partition.
        wait_fastboot 1000 || { echo "!! no fastboot after a failed flash"; exit 2; }
    done
    if [[ "$ok" != "1" ]]; then
        echo "!! system flash failed 5 times -- OP2Metal.bundle would not be on"
        echo "   the device, so this boot could not answer its question."
        exit 2
    fi
    # A success exit is not a complete image. Assert the tail of the log, so a
    # truncated transfer cannot be mistaken for a finished one -- a half-written
    # system partition boots to nothing and would look like a plugin failure.
    if tr '\r' '\n' < /tmp/b487-system.log | grep -qa "FAILED\|error:"; then
        echo "!! the flash log contains a failure despite a zero exit:"
        tr '\r' '\n' < /tmp/b487-system.log | grep -a "FAILED\|error:" | sed 's/^/      /'
        exit 2
    fi
    if ! tr '\r' '\n' < /tmp/b487-system.log | tail -3 | grep -q OKAY; then
        echo "!! the flash log does not end in OKAY -- the last chunk may be short"
        tr '\r' '\n' < /tmp/b487-system.log | tail -4 | sed 's/^/      /'
        exit 2
    fi
    grep -c "OKAY" /tmp/b487-system.log | sed 's/^/    chunks OKAY: /'
    wait_fastboot 120 || { echo "!! lost fastboot after the system flash"; exit 2; }
fi

echo "=== boot: flash b487, live capture ${LIVE_SECS}s ==="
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
