#!/bin/bash
# b294: stage C3, first step -- an indirect buffer, and the first packet that
# requires a 3D block to answer.
#
# Two new things only, each answering one question:
#   1. CP_INDIRECT_BUFFER (op 0x3f, addr + size IN DWORDS) -- does the CP
#      follow a pointer and parse a second buffer?  Proven by memory writes
#      that exist only inside that buffer, plus a write after the IB that
#      proves the CP came back to the ring.
#   2. CP_EVENT_WRITE(CACHE_FLUSH_TS) -- the CP must flush, get an ack from
#      UCHE, then write the value.  First packet in the port that needs a 3D
#      block to respond, so this is the real C3 threshold.
#
# Deliberately not a draw: a draw is hundreds of register writes with no way
# to tell which one hung the pipe.  One new variable at a time.
#
# op2_gpu=255 = ON|TUNE|VBIF|TZ|SEC|CB|RING|IB (1+2+4+8+16+32+64+128).
# Same shape as b284-run.sh: the live console exists for a couple of seconds
# after handoff, so the reader starts immediately after "fastboot reboot" and
# reopens the port in a loop.  The live log is not authoritative (the TX buffer
# drops queued bytes on reset); the ramoops ring from boot 2 is.
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b294}"
LIVE_SECS="${2:-30}"
fb() { perl -e 'alarm 120; exec @ARGV' "$@" 2>&1; }

wait_fastboot() {
    local i
    for i in $(seq 1 "${1:-400}"); do
        fastboot devices 2>/dev/null | grep -q . && return 0
        sleep 1
    done
    return 1
}

start_boot() {
    local img="$1" out="$2" secs="$3"
    fb fastboot flash boot "$img" | tail -2
    fastboot reboot >/dev/null 2>&1
    python3 tools/m2-capture.py "$secs" "$out" >/dev/null 2>&1
    echo "    $out: $(wc -c < "$out" 2>/dev/null) bytes"
}

echo "=== boot 1 (cap 300), live capture ${LIVE_SECS}s ==="
start_boot out/vivo-xnu-b1.img "/tmp/${TAG}-live.log" "$LIVE_SECS"

echo "    --- GPU lines seen live ---"
grep -a "GPU8916" "/tmp/${TAG}-live.log" 2>/dev/null | sed 's/^/    /' | tail -40

if wait_fastboot 400; then
    echo "    back in fastboot"
else
    echo "!! never returned to fastboot"; exit 2
fi

echo "=== boot 2: ring replay, capture 70 s ==="
start_boot out/vivo-xnu-b2.img "/tmp/${TAG}-ring.log" 70
echo "    --- GPU lines from the ring ---"
grep -a "GPU8916" "/tmp/${TAG}-ring.log" 2>/dev/null | sed 's/^/    /' | tail -40
echo "done"
