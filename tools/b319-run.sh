#!/bin/bash
# b319: the ladder, finally submitted correctly -- append at the write pointer.
#
# WHAT WAS WRONG. b316, b317 and b318 all failed the same way, and none of them
# was about the 3D pipe. b318's capture is the proof:
#
#   C3D: RPTR=93 WPTR=93 ...            <- 2c drained its stream, ring empty
#   C3Y: rewind A: 93 | WPTR=0 -> 112   <- writing WPTR=0 did not rewind it
#
# On a ring that has already been used, CP_RB_WPTR=0 is not a rewind. The CP
# compares WPTR against RPTR, sees 0 < 93, and reads the difference as a wrap of
# almost the whole ring. It then walks ring[93..4095] and ring[0..93]. The
# "112" is that walk in progress: RPTR had advanced 19 dwords by the time the
# 200 us delay let us sample it. So the ladder's stream, written at 112, was
# behind a fetcher that had already passed it -- and "fences 0/3" is exactly
# what that looks like. 2b and 2c survived the same write only because their
# ring tail was zero-filled and a zero dword is a harmless one-dword no-op.
#
# Second finding, from the same line: CNTL=0x0800000c. Bit 27 is NO_UPDATE,
# which says the read pointer lives in the register and not in memory. b318's
# "rewind B" cleared it, which points the hardware's read-pointer writeback at
# CP_RB_RPTR_ADDR -- a register this driver has never programmed, so it is 0.
# That experiment asked the CP to write its read pointer into physical address
# 0. It must never be repeated; the constant is gone from the source.
#
# Third: 0x0c is RB_BUFSZ = 12, so the CP addresses 2^12 = 4096 dwords of the
# 32 KiB ring. The old bound check used 8192 and was twice too generous.
#
# WHAT b319 DOES. No rewind anywhere. Each step appends at CP_RB_WPTR (our own
# last write, read back, so it needs no driver state), advances it by the
# stream length, and writes it back. WPTR therefore never goes backwards and
# the stream is always exactly where the fetcher resumes. With no rewind there
# is no prefetched dead line, so the head is the type-0 primer itself -- which
# is what b313 actually wanted all along.
#
# Two new instruments on every step line, because "0 fences" was ambiguous for
# three boots:
#
#   rptr a->b    b == a+w means the CP fetched the entire stream, so a missing
#                fence is the fence write's fault, not the pipe's. b short of
#                it means the CP never got there.
#   fault/int0/ahb/rbbm/me
#                read after every step, so a wedge names itself instead of
#                leaving us to infer it. AHB_ERR=0x9c is pre-existing (2b and
#                2c print it too) and is not a result.
#
# And a CANARY before the ladder: primer + one fence, appended exactly the way
# every step appends, and nothing else. It costs five dwords and it is the
# difference between "the ladder says nothing" and "the ring says nothing".
#
#   C3Y: canary (primer + 1 fence at 93): ... fence=LANDED
#       The mechanism works and appends twice in a row. Every later 0-fence
#       is now a statement about the stream's contents.
#
#   C3Y: canary ... fence=MISSING
#       The ring still will not take a submission. The ladder does not run,
#       because it would measure the ring rather than the 3D pipe -- and the
#       next experiment is another look at the CP, not another register.
#
# The seven rungs and the six outcomes are unchanged from b316 -- see its
# header. What changed is only whether the CP runs them at all.
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b319}"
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
        # e000404f (write) and e00002ed (read) both clear with a bootloader
        # restart; a plain retry does not.
        fb fastboot reboot-bootloader >/dev/null 2>&1
        sleep 6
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
grep -a "GPU8916" "/tmp/${TAG}-live.log" 2>/dev/null | sed 's/^/    /' | tail -40

if wait_fastboot 400; then
    echo "    back in fastboot"
else
    echo "!! never returned to fastboot"; exit 2
fi

echo "=== boot 2: ring replay, capture 70 s ==="
start_boot out/vivo-xnu-b2.img "/tmp/${TAG}-ring.log" 70 || exit 2
echo "    --- GPU lines from the ring ---"
grep -a "GPU8916" "/tmp/${TAG}-ring.log" 2>/dev/null | sed 's/^/    /' | tail -40
echo "done"
