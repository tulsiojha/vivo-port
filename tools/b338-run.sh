#!/bin/bash
# b338: the point size, as a rung.
#
# b337 removed every timestamp and the draw RETIRED -- 4/4, me=0x00000000, on
# both boots, with the identical state that had been wedging the CP since
# b331. So the hang was never the draw and never the pipe: it was a
# CP_EVENT_WRITE timestamp packet in the same submission as a real draw.
# b329/b334/b335/b336 all read that wedge as a property of the pipe.
#
# What is left is the original 2c signature, now measurable without the pipe
# wedging: the draw retires, nothing appears in the target.
#
# This boot makes the point size a rung instead of a silent fix, because both
# draws retire now.
#
#   GRAS_SU_POINT_SIZE is `fixed radix=4` (a3xx.xml:2069), so 0x10 = 1.0 px
#   and 0x08 = 0.5 px. This file sends 0x08, and it came from
#   fd3_emit_restore() (fd3_emit.c:928) -- the *init* value, written before
#   any rasterizer state exists. The per-draw value is
#   A3XX_GRAS_SU_POINT_SIZE(cso->point_size) (fd3_rasterizer.c:51) with
#   point_size defaulting to 1.0, i.e. 0x10.
#
#   step 0   no draw                          (structure control)
#   step 1   1 vertex, POINT_SIZE 0x10        (fd3's per-draw value)
#   step 2   1 vertex, POINT_SIZE 0x08        (what we had)
#
# If a pixel appears at step 1 and not at step 2, the point was too small to
# cover a pixel and the search is over. If neither, the point size is dead and
# the page draw -- which renders into a region the GPU provably writes -- is
# the next thing to read.
#
# b335 is also retro-invalidated here: its zero-vertex draw gives 2/4 with
# me=0 and rptr == wptr, i.e. the CP consumed the whole stream and skipped the
# fences. A CP_DRAW_INDX with NumIndices 0 desyncs the stream, so "vertex
# production is not the owner" was read from a desynchronised stream.
#
# Fence dwords: steps 48..59 (4 each), confirmation 60..63, canary 72,
# page draw 73..76.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b338}"
LIVE_SECS="${2:-30}"
fb() { perl -e 'alarm 120; exec @ARGV' "$@" 2>&1; }

wait_fastboot() {
    local i
    for i in $(seq 1 "${1:-400}"); do
        fb fastboot devices 2>/dev/null | grep -q . && return 0
        sleep 1
    done
    return 1
}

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

start_boot() {
    local img="$1" out="$2" secs="$3"
    rm -f "$out"
    if ! flash_boot "$img"; then
        echo "!! could not flash $img - NOT capturing (a stale ring would lie)"
        return 1
    fi
    fb fastboot reboot >/dev/null 2>&1
    python3 tools/m2-capture.py "$secs" "$out" >/dev/null 2>&1
    echo "    $out: $(wc -c < "$out" 2>/dev/null) bytes"
}

echo "=== boot 1 (cap 300), live capture ${LIVE_SECS}s ==="
start_boot out/vivo-xnu-b1.img "/tmp/${TAG}-live.log" "$LIVE_SECS" || exit 2

echo "    --- GPU lines seen live ---"
grep -a "GPU8916" "/tmp/${TAG}-live.log" 2>/dev/null | sed 's/^/    /' | tail -45

if wait_fastboot 400; then
    echo "    back in fastboot"
else
    echo "!! never returned to fastboot"; exit 2
fi

echo "=== boot 2: ring replay, capture 70 s ==="
start_boot out/vivo-xnu-b2.img "/tmp/${TAG}-ring.log" 70 || exit 2
echo "    --- GPU lines from the ring ---"
grep -a "GPU8916" "/tmp/${TAG}-ring.log" 2>/dev/null | sed 's/^/    /' | tail -45
echo "done"
