#!/bin/bash
#
# b494: RUNG F2 -- RECORD THE DISPLAY LIST, DO NOT DISCARD IT.
#
# b493 closed the "pointer where a number was expected" class. With
# -pixelFormat/-width/-height/-length carried on the dummy and every Metal
# protocol searched for a type encoding, the trace ran past the texture and
# reached a DRAW CALL, then died one call later:
#
#   MISS V contents types=^v16@0:8 -> 0
#   USER_FATAL_ABORT: pc=0x1d3a5ae04 far=0x0 esr=0x92000045
#   REGS: x0=0x0 x1=0x104000f40 x2=0x20 x3=0x20
#
# -contents is not a question about identity: it is memory the framework
# writes THROUGH. Metal's -newBufferWithBytes:length:options: is implemented
# on _MTLDevice as newBufferWithLength: + a memcpy into -contents, which is
# exactly the two calls the log shows, and is why the bytes variant has no
# MISS line of its own.
#
# What changed in the plugin
# --------------------------
#   - op2_dummy_buffer(len): a buffer dummy with its own allocation, so
#     -contents returns `len` writable bytes. Budgeted at 32 MB, then one
#     grown scratch block, because nothing here ever frees.
#   - newBufferWithLength:options: overridden on the device, so the length is
#     carried into the dummy.
#   - The F2 payload: the ARGUMENTS of the calls that describe the work.
#       setVertexBuffer:offset:atIndex:        dumps the vertex floats
#       drawIndexedPrimitives:...              dumps the index values
#       setViewport:                           the target rectangle
#       newFunctionWithName:constantValues:error:  the shader NAME, once per
#                                              distinct name -- that set is
#                                              the ir3 list rung F4 needs
#   - commit invokes the registered completed handler, and status reports
#     Completed (4). A handler that never runs turns a render into a HANG, and
#     a hang leaves no crash line to read -- the one outcome a boot cannot
#     diagnose.
#
# What success looks like
#   OP2 METAL:   buffer len=... options=0x...
#   OP2 METAL: FUNCTION <name> (1 so far)
#   OP2 METAL:   setVertexBuffer idx=0 off=0 len=...
#   OP2 METAL:   vertex bytes [.. B] -0.50 0.50 ...
#   OP2 METAL:   DRAW indexed type=.. count=.. itype=0 off=0
#   OP2 METAL:   index bytes [.. B] 0 1 2 3
#   OP2 METAL:   setViewport 0.0,0.0 1242.0x2208.0 z=0.00..1.00
#   OP2 METAL: CALL   dummy commit
#
# What failure looks like, and each line names its own cause
#   `contents` still -> 0     the override did not take: check the image
#   no FUNCTION line          CA never asked for a shader by name
#   no commit line            the encoder path stopped before the submit
#
# Usage: tools/b494-run.sh [TAG] [LIVE_SECS] [RING_SECS]
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b494}"
LIVE_SECS="${2:-760}"
RING_SECS="${3:-120}"
RECOVERY="out/recovery-b1.img"
IMG="out/b494-b1.img"
FB=~/Downloads/vivo_fastboot/fastboot
fb() { perl -e 'alarm 120; exec @ARGV' "$@" 2>&1; }

wait_fastboot() {
    local i out
    for i in $(seq 1 "${1:-400}"); do
        # NOT `fb devices | grep -q .`: grep -q exits at the first match,
        # closing the pipe, fastboot takes SIGPIPE, and under `set -o pipefail`
        # the pipeline reports failure while the device is right there.
        if out=$(fb "$FB" devices 2>/dev/null) && [ -n "$out" ]; then
            return 0
        fi
        sleep 1
    done
    return 1
}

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
# An EXIT trap that only returns swallows the script's exit status.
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
SHOW='OP2 METAL:\|OP2 AGX:\|newUserClient requested\|OP2 FB: metal\|MetalPlugin\|metal disabled\|SIGDELIV\|PROC_EXIT\|USER_BREAKPOINT\|CFRelease\|now showing\|booted to homescreen\|panic\|Panic\|cannot have null\|assertion failed\|OP2 METAL: FUNCTION\|OP2 METAL:   DRAW\|vertex bytes\|index bytes\|setViewport\|buffer len='

preflight() {
    local img="$1" bad=0 dump=/tmp/b494-preflight.strings

    strings -a "$img" > "$dump" 2>/dev/null
    if [[ ! -s "$dump" ]]; then
        echo "!! could not read $img"; return 1
    fi

    if ! grep -q "metal=2" "$dump"; then
        echo "!! $img does NOT carry metal=2 -- the accelerator would still"
        echo "   name AGXMetalA8 and our bundle would never be looked at."
        bad=1
    fi
    if ! grep -q "naming %s/%s" "$dump"; then
        echo "!! $img is missing \"naming %s/%s\" -- OP2Framebuffer.cpp did"
        echo "   not compile in (mkimages repackages; it does not compile)."
        bad=1
    fi
    for s in OP2Metal OP2MetalDevice; do
        if ! grep -qx "$s" "$dump"; then
            echo "!! $img is missing the literal \"$s\"."
            bad=1
        fi
    done
    if ! grep -q "(principalClass)" "$dump"; then
        echo "!! $img is missing the \"(principalClass)\" publish path."
        bad=1
    fi
    for t in "newUserClient requested type" "T%u %s sel=%u" "rc=0x%x sel=%u"; do
        if ! grep -qF "$t" "$dump"; then
            echo "!! $img is missing the ordered trace string \"$t\"."
            bad=1
        fi
    done
    if ! grep -q "OP2 METAL: %s" "$dump"; then
        echo "!! $img is missing the \"OP2 METAL: %s\" relay in OP2AGX.cpp."
        bad=1
    fi
    if ! grep -q "OP2 AGX: user client opened" "$dump"; then
        echo "!! $img is missing the user-client-open line."
        bad=1
    fi
    return $bad
}

echo "=== b494: rung F2 -- the display list, and buffers with storage ==="
if ! preflight "$IMG"; then
    echo "!! preflight failed -- not flashing a known-wrong image"; exit 2
fi
echo "    preflight: metal=2, \"naming %s/%s\", OP2Metal, OP2MetalDevice,"
echo "               \"OP2 METAL: %s\", user-client-open, ordered trace"

# The system image must be a clean file on disk, not a mounted volume whose
# writes may still be in flight -- fastboot reads the raw bytes.
if [[ -n "$(diskutil info /dev/disk8 2>/dev/null | awk -F': *' '/Mount Point/ {print $2}')" ]]; then
    echo "!! out/ios12-root.hfs is still mounted -- unmount it first:"
    echo "     diskutil unmount /Volumes/root"
    exit 2
fi

# The rootfs must carry THIS build. b489's check looked for
# "guard isSubclassOfClass", which is in every build since b489, so it would
# happily flash the previous plugin. These three strings exist only in b494:
# the stub-route log line, the dummy class, and the MISS format.
for s in "DRAW indexed type" "vertex bytes" "buffer len=" "FUNCTION %s"; do
    if ! LC_ALL=C grep -qaF "$s" out/ios12-root.hfs; then
        echo "!! out/ios12-root.hfs does not contain the b494 bundle"
        echo "   (no \"$s\"). Run tools/op2metal/install-rootfs.sh -- the"
        echo "   previous bundle repeats b489."
        exit 2
    fi
done
echo "    rootfs: b494 bundle present (F2: display-list logging, buffer storage), unmounted"

echo "=== waiting for fastboot (up to ${WAIT_SECS:-900}s) ==="
if ! wait_fastboot "${WAIT_SECS:-900}"; then
    echo "!! no fastboot after ${WAIT_SECS:-900}s -- nothing flashed, nothing captured"
    exit 2
fi
echo "    fastboot is up"

if [[ "${SKIP_ROOTFS:-0}" != "1" ]]; then
    echo "=== flashing the system partition ($(du -h out/ios12-root.hfs | cut -f1)) ==="
    if ! bash tools/flash-system-robust.sh out/ios12-root.hfs --log /tmp/b494-system.log; then
        echo "!! system flash failed -- OP2Metal.bundle would not be on the"
        echo "   device, so this boot could not answer its question."
        exit 2
    fi
    wait_fastboot 180 || { echo "!! lost fastboot after the system flash"; exit 2; }
fi

echo "=== boot: flash b494, live capture ${LIVE_SECS}s ==="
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
grep -a "OP2 METAL:" "/tmp/${TAG}-live.log" 2>/dev/null | tr -d '\r' | sed 's/^/    /' | head -120

echo "    --- everything else ---"
grep -a "$SHOW" "/tmp/${TAG}-live.log" 2>/dev/null | tr -d '\r' | sed 's/^/    /' | head -40

echo "    --- verdict ---"
printf '      published:      %s\n' "$(grep -ac 'published AGXAccelerator' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      plugin loaded:  %s\n' "$(grep -ac 'OP2 METAL: plugin loaded' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      init calls:     %s\n' "$(grep -ac 'stub route, super init only' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      super init ok:  %s\n' "$(grep -ac '\[super init\] -> non-nil' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      device ready:   %s\n' "$(grep -ac 'device ready' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      refused:        %s\n' "$(grep -ac 'REFUSING device' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      guard pass:     %s\n' "$(grep -ac 'guard isSubclassOfClass:MTLIOAccelDevice -> 1' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      MISS lines:     %s\n' "$(grep -ac 'OP2 METAL: MISS' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      CALL lines:     %s\n' "$(grep -ac 'OP2 METAL: CALL' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      null-assert:    %s\n' "$(grep -ac 'cannot have null' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      clients opened: %s\n' "$(grep -ac 'OP2 AGX: user client opened' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      SIGDELIV:       %s\n' "$(grep -ac 'SIGDELIV' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      PROC_EXIT:      %s\n' "$(grep -ac 'PROC_EXIT' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
# b490 and b492 both registered the device and lost the display, so the two
# numbers that say whether that is still true have to be in the verdict, not
# only in the tail of the SHOW dump.
printf '      now showing:    %s\n' "$(grep -ac 'now showing' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      homescreen:     %s\n' "$(grep -ac 'booted to homescreen' "/tmp/${TAG}-live.log" 2>/dev/null || true)"

echo "=== the same boot, a later window: capture ${RING_SECS}s ==="
rm -f "/tmp/${TAG}-ring.log"
python3 tools/m2-capture.py "$RING_SECS" "/tmp/${TAG}-ring.log" >/dev/null 2>&1
echo "    /tmp/${TAG}-ring.log: $(wc -c < "/tmp/${TAG}-ring.log") bytes"
grep -a "$SHOW" "/tmp/${TAG}-ring.log" 2>/dev/null | tr -d '\r' | sed 's/^/    /' | head -40

echo "done"
