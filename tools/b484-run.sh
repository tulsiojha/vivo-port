#!/bin/bash
#
# b484: WHAT DOES AGXMetalA8 ASK THE KERNEL FOR?
#
# The question
# ------------
# Display works. The home screen composites. The one thing still dead is the
# wallpaper, and it dies in sbf_imageWithIOSurface:scale:orientation: because
# CARenderer returns nil -- there is no Metal device. Metal has no device
# because nothing ever published an AGXAccelerator service.
#
# So this boot publishes one: a stub (OP2AGX.cpp) that names the REAL plugin
# (MetalPluginName=AGXMetalA8, MetalPluginClassName=AGXPrincipalDevice), and
# then answers every struct method with success and zeros -- except the one
# field AGXMetalA8 actually tests, which was decoded from its own code:
#
#   mov w8, #0x1c8        ; 456-byte reply
#   str x8, [sp, #0x38]
#   add x4, sp, #0x50     ; output buffer
#   add x5, sp, #0x38
#   mov w1, #0xb          ; selector 11
#   bl  IOConnectCallStructMethod
#   cbnz w0, <"*** Could not query driver information from the KMD">
#   ldrb w8, [sp, #0x134] ; 0x134-0x50 = 0xE4
#   cbz  w8, <checkDeviceConnectionSanity line 70>
#
# so byte 0xE4 of the reply must be non-zero or the driver gives up at once.
# The stub sets exactly that byte and leaves the other 455 zero, so the next
# complaint still names a real field.
#
# What success looks like
# -----------------------
#   OP2 AGX: SpringBoard sel 11 in=0 out=456 ...   <- the driver talked to us
#   OP2 AGX:  getDriverInfo -> out[0xE4]=1 (456)
# and then a further selector, or a named failure, or SpringBoard surviving
# longer than it did with no accelerator at all.
#
# What failure looks like
# -----------------------
#   no "OP2 AGX: AGXAccelerator published"  -> the stub was never instantiated
#   the published line but no "sel" line    -> Metal never opened a client
# Those are different defects and the log distinguishes them.
#
# Usage: tools/b484-run.sh [TAG] [LIVE_SECS] [RING_SECS]
#   The home screen needs ~10-12 min, so LIVE_SECS must be >= 700.
#   SKIP_ROOTFS=1 (the default here) leaves the system partition alone: the
#   device is in the b482clean state, which is what this boot wants -- a
#   healthy SpringBoard with no wallpaper, so the Metal path is what fails.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b484}"
LIVE_SECS="${2:-760}"
RING_SECS="${3:-120}"
RECOVERY="out/recovery-b1.img"
IMG="out/b484-b1.img"
fb() { perl -e 'alarm 120; exec @ARGV' "$@" 2>&1; }

wait_fastboot() {
    local i
    for i in $(seq 1 "${1:-400}"); do
        fb fastboot devices 2>/dev/null | grep -q . && return 0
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
            if fb fastboot flash boot "$RECOVERY" >/tmp/flash-rec.log 2>&1; then
                fb fastboot reboot >/dev/null 2>&1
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
        if fb fastboot flash boot "$img" > /tmp/flash.log 2>&1; then
            tail -2 /tmp/flash.log
            return 0
        fi
        echo "    flash attempt ${attempt} FAILED:"
        grep -a "FAILED\|error" /tmp/flash.log | sed 's/^/      /'
        fb fastboot reboot-bootloader >/dev/null 2>&1
        sleep 14
        wait_fastboot 90 || return 1
        sleep 2
    done
    return 1
}

# Every alternative is a substring of RENDERED text, not a format string.
SHOW='OP2 AGX:\|OP2 FB: metal\|OP2 FB:\|AGXAccelerator\|MetalPlugin\|metal disabled\|SIGDELIV\|PROC_EXIT\|USER_BREAKPOINT\|CFRelease\|now showing\|OP2 TASK: pid=4[0-9] \|AppleCLCD 480x854\|panic\|Panic'

preflight() {
    local img="$1" bad=0 dump=/tmp/b484-preflight.strings

    strings -a "$img" > "$dump" 2>/dev/null
    if [[ ! -s "$dump" ]]; then
        echo "!! could not read $img"; return 1
    fi

    # The cmdline. Without metal=1 the framebuffer never publishes an
    # accelerator, and without an accelerator nothing can ask for a client.
    if ! grep -q "metal=1" "$dump"; then
        echo "!! $img does NOT carry metal=1 -- no accelerator would be"
        echo "   published and this boot would repeat b483's zero clients."
        bad=1
    fi
    # b483 published from the platform expert, which could never match. That
    # path is gone; this boot must NOT be carrying it.
    if grep -q "op2_agx=1" "$dump"; then
        echo "!! $img still carries op2_agx=1 -- the platform-expert stub that"
        echo "   can never match was supposed to be deleted."
        bad=1
    fi
    # The publish line: proof the framebuffer's accelerator is in the binary.
    if ! grep -q "naming AGXMetalA8/AGXPrincipalDevice" "$dump"; then
        echo "!! $img is missing the metal publish line -- OP2Framebuffer.cpp"
        echo "   did not compile in (mkimages repackages; it does not compile)."
        bad=1
    fi
    # The client. b483's whole result was that the client never opened, so a
    # boot without this line cannot distinguish the two defects.
    if ! grep -q "OP2 AGX: user client opened" "$dump"; then
        echo "!! $img is missing the user-client-open line -- a client that"
        echo "   opens and calls nothing looks identical to one that never opens."
        bad=1
    fi
    # The input dump. Without it we learn the selector but not the ABI.
    if ! grep -q "OP2 AGX:  %s len=%u" "$dump"; then
        echo "!! $img is missing the input dump -- a selector number with no"
        echo "   payload cannot tell us what the next stub must answer."
        bad=1
    fi
    # The one answer this boot is built on.
    if ! grep -q "getDriverInfo -> out\[0xE4\]=1" "$dump"; then
        echo "!! $img does not set out[0xE4] -- AGXMetalA8 tests that byte and"
        echo "   gives up if it is zero, so the driver would never get past it."
        bad=1
    fi
    # The negative assertion: op2fb_hz=15 was dropped to make room, and its
    # in-code default is 15, so its absence must not change the refresh rate.
    if grep -q "op2fb_hz=" "$dump"; then
        echo "!! $img still carries op2fb_hz= -- the cmdline was not the one"
        echo "   this script measured (it should be 244/255 bytes)."
        bad=1
    fi
    return $bad
}

echo "=== b484: does AGXMetalA8 talk to the stub? ==="
if ! preflight "$IMG"; then
    echo "!! preflight failed -- not flashing a known-wrong image"; exit 2
fi
echo "    preflight: op2_agx=1, the publish line, the input dump, out[0xE4]=1,"

echo "=== waiting for fastboot (up to ${WAIT_SECS:-900}s) ==="
if ! wait_fastboot "${WAIT_SECS:-900}"; then
    echo "!! no fastboot after ${WAIT_SECS:-900}s -- nothing flashed, nothing captured"
    exit 2
fi
echo "    fastboot is up"

if [[ "${SKIP_ROOTFS:-1}" != "1" ]]; then
    echo "=== flashing the system partition ==="
    if ! ~/Downloads/vivo_fastboot/fastboot flash system out/ios12-root.hfs -S150M \
            > /tmp/b484-system.log 2>&1; then
        echo "!! system flash FAILED:"; tail -6 /tmp/b484-system.log | sed 's/^/      /'
        exit 2
    fi
    wait_fastboot 120 || { echo "!! lost fastboot after the system flash"; exit 2; }
fi

echo "=== boot: flash b484, live capture ${LIVE_SECS}s ==="
if ! flash_boot "$IMG"; then
    echo "!! could not flash - NOT capturing (a stale log would lie)"; exit 2
fi
FLASHED=1
fb fastboot reboot >/dev/null 2>&1
rm -f "/tmp/${TAG}-live.log"
python3 tools/m2-capture.py "$LIVE_SECS" "/tmp/${TAG}-live.log" >/dev/null 2>&1
echo "    /tmp/${TAG}-live.log: $(wc -c < "/tmp/${TAG}-live.log") bytes"
if [[ -s "/tmp/${TAG}-live.log" ]]; then GOTLOG=1; fi

echo "    --- the accelerator ---"
grep -a "$SHOW" "/tmp/${TAG}-live.log" 2>/dev/null | tr -d '\r' | sed 's/^/    /' | head -60

echo "    --- did SpringBoard survive? ---"
printf '      publish:   %s\n' "$(grep -ac 'naming AGXMetalA8' "/tmp/${TAG}-live.log" 2>/dev/null || echo 0)"
printf '      clients:   %s\n' "$(grep -ac 'OP2 AGX: user client opened' "/tmp/${TAG}-live.log" 2>/dev/null || echo 0)"
printf '      selectors: %s\n' "$(grep -ac 'OP2 AGX: .* sel ' "/tmp/${TAG}-live.log" 2>/dev/null || echo 0)"
printf '      SIGDELIV:  %s\n' "$(grep -ac 'SIGDELIV' "/tmp/${TAG}-live.log" 2>/dev/null || echo 0)"
printf '      PROC_EXIT: %s\n' "$(grep -ac 'PROC_EXIT' "/tmp/${TAG}-live.log" 2>/dev/null || echo 0)"

echo "=== the same boot, a later window: capture ${RING_SECS}s ==="
rm -f "/tmp/${TAG}-ring.log"
python3 tools/m2-capture.py "$RING_SECS" "/tmp/${TAG}-ring.log" >/dev/null 2>&1
echo "    /tmp/${TAG}-ring.log: $(wc -c < "/tmp/${TAG}-ring.log") bytes"
grep -a "$SHOW" "/tmp/${TAG}-ring.log" 2>/dev/null | tr -d '\r' | sed 's/^/    /' | head -40

echo "done"
