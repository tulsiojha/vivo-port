#!/bin/bash
# b300: stage C3 step 2b -- does HLSQ accept CP_LOAD_STATE?
#
# One new mechanism. Four CP_LOAD_STATE packets appended to the C2 ring, each
# closed by its own CP_MEM_WRITE fence into a distinct word of the pattern-
# filled status page:
#
#   ring[4]  vertex shader      (SS_DIRECT, SB_VERT_SHADER, NUM_UNIT=5)
#   ring[5]  vertex constants   (SS_DIRECT, SB_VERT_SHADER, NUM_UNIT=8)
#   ring[6]  fragment shader    (SS_DIRECT, SB_FRAG_SHADER, NUM_UNIT=5)
#   ring[7]  fragment constants (SS_DIRECT, SB_FRAG_SHADER, NUM_UNIT=8)
#
# The programs are hand-encoded IR3 (mov r0.N, c0.N x4 + end), and both
# encodings are checked against Mesa's own test vectors rather than derived:
# "end" -> 03000000_00000000, "mov.f32f32 r0.x, c8.x" -> 20244000_00000020.
#
# Why fences and not a readback: HLSQ's instruction store is not readable from
# the CPU, so "the CP returned from the packet" plus "no HLSQ fault latched"
# is the only honest evidence available at this step. Four separate fence words
# are what keep a single landing value from hiding three dropped packets.
#
# Deliberately not a draw yet. The draw needs SP_VS_CTRL_REG0 and friends,
# which live in the pipe window (dwords 0x2200+) -- the aperture that reset the
# SoC on CPU access in b296/b297. Proving the upload path first keeps those two
# risks in separate boots.
#
# op2_gpu=1023 = ON|TUNE|VBIF|TZ|SEC|CB|RING|IB|PIPE|STATE.
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b300}"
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

start_boot() {
    local img="$1" out="$2" secs="$3"
    fb fastboot flash boot "$img" | tail -2
    fb fastboot reboot >/dev/null 2>&1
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
