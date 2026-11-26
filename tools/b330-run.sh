#!/bin/bash
# b330: the event mechanism works; now make the probe agree with itself.
#
# b329 got the first pipe-side write this project has ever obtained:
#
#   step 0 ts ctrl=0x00000000 vs=0xdeadbeef ps=0x00000000 ctrl2=0xdeadbeef
#   step 1 ts ctrl=0x00000000 vs=0xdeadbeef ps=0x00000000 ctrl2=0xdeadbeef
#   step 2 ts ctrl=0x00000000 vs=0xdeadbeef ps=0x00000000 ctrl2=0xdeadbeef
#   fences 3/3 on all three, changed 0
#
# 0xdeadbeef is A306_FILL. So the pre-draw control DID write (0x0 -- a timestamp
# of zero), which means the four-dword CP_EVENT_WRITE with TIMESTAMP set is a
# working mechanism on this part. That was the open question of b327/b328 and it
# is now answered: three dwords with bit 30 clear never wrote; four dwords with
# it set does.
#
# But the rest of the line does not hang together. Stream order is
# A(ctrl) -> draw -> VS -> PS -> C(ctrl2). PS fired while VS, which the CP must
# reach first, did not -- and C, which comes after both, did not fire either.
# A CP that walks the stream in order cannot produce that, so b329's "the draw
# does not reach the SP" is not yet a measurement: something about position is
# confounded with event number.
#
# b330 separates them. Two identical controls before the draw, one after:
#
#   dw 80  control A  CACHE_FLUSH_TS  pre-draw
#   dw 82  control B  CACHE_FLUSH_TS  pre-draw, right after A
#   dw 84  VS_DONE_TS (2)             post-draw
#   dw 86  PS_DONE_TS (3)             post-draw
#   dw 88  control C  CACHE_FLUSH_TS  post-draw
#
# Read it as:
#
#   A and B disagree      the form is not repeatable; nothing below is readable.
#   A, B fire, C silent   the CP stops at CP_DRAW_INDX. Everything after the
#                         draw is unreachable, b329's dw 84 was noise, and the
#                         draw's effect on the CP is itself the finding.
#   A, B, C all fire      the form is position-independent. Then VS_DONE_TS
#                         really does not fire, and the draw is accepted by the
#                         CP and never reaches the SP -- which moves the question
#                         to what the PC dispatches on, not to what state is
#                         missing.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b330}"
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
