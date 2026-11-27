#!/bin/bash
# b350: the drain probe, pointed at INITIALOUTSTANDING.
#
# b349 gave the project its first instrument that can say yes: a second draw is
# a pipe-drain probe. Its F2 lands => the first draw drained; it blocks => the
# first draw is still in the pipe. Two boots agreed, and the vertex count was
# swapped between them (65,536 then 1, and 1 then 65,536) with the same result,
# so what blocks is the second draw, always.
#
# That makes "fences 4/4" mean "accepted and never retired", and it means every
# `changed 0` in this project is downstream of a hung pipe rather than evidence
# about the RB, the target or the format.
#
# b350 applies the probe to the one defect found by comparing registers that
# must agree:
#
#   SP_VS_CTRL_REG1.INITIALOUTSTANDING   was 0   (bits 24:30)
#   VFD_CONTROL_0.TOTALATTRTOVS          was 1   (0x08480001, since 2c)
#
# fd3 sets the first from the same count as the second (fd3_program.c:226,
# fd3_emit.c:434/472): the number of input components the VS reads. The fetch
# had one component to deliver; the shader processor was told zero were
# outstanding. Fixed with A306_VS_TOTAL_IN = 1 at both writers.
#
# Two submissions, both 1 vertex, identical state. Run 0 is the draw, run 1 is
# the probe.
#
# Read it as:
#
#   run 1 lands 4/4    the pipe drained draw 0 -- the input handshake was the
#                      hang. The next question is why no fragment reaches the
#                      RB, asked with a pipe that completes for the first time.
#   run 1 stops at F2  the handshake was not it; the probe reproduces b349's
#                      2/4. The witness line then says whether anything except
#                      the CP's own busy bits moved.
#   run 0 not 4/4      the register write broke a submission that used to
#                      retire -- read the fence count before the probe's.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b350}"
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
