# b451: THE WALKER CAN NOW REACH OFFSET 84.
#
# b450 was the first boot to carry the wedge instruments, and it came back
# clean -- 281 us, every verdict identical, and the instruments unexercised
# because nothing wedged. Two things it did settle, and one thing it got wrong.
#
# SETTLED
#
#   wptr_delay reads 0xdeafbead. That is the sentinel for a register this
#   part does not implement, so the "the CP batches pointer updates" theory
#   b449's header was built on is dead: the register cannot be read as a
#   delay, let alone set to one. The WPTR race is not the wedge.
#
#   rb_cntl reads 0x0800000c: RB_BUFSZ 12 (4,096 dwords, the ring the code
#   already assumes) with CP_RB_CNTL_NO_UPDATE set, which is why RPTR has to
#   come from the register and not from memory. Assumptions until now.
#
# WRONG
#
#   The walker capped itself at 24 packets. The shortest packet this driver
#   emits is two dwords, so a 138-dword stream can hold up to 69 of them --
#   and 24 stops the walk around offset 84, which is exactly the offset the
#   wedge is stuck at. A truncated walk would have printed INSIDE A PACKET,
#   the same text a genuine mid-payload stop prints, and the boot would have
#   been read as evidence for a fetch fault it never tested.
#
# So: cap raised to 80 (any 138-dword stream fits, since 80 x 2 > 138) and a
# TRUNCATED verdict of its own, which says "inconclusive" instead of guessing.
# Nothing else changes -- no commit-path edit, no new submission.
#
# PRE-REGISTERED
#
#   timing      281 us, unchanged. The walker is still failure-path only.
#   pixels      identical to b450, including the one number that moved
#               between builds: b448b and b449 counted 204,960 white dwords
#               in the bottom half, b450 counted 204,645, and the deficit is
#               the console repainting black inside r427-479, which is inside
#               the measured half. Any value above 200,000 is the same
#               result; the fragment counter (204,960 exact) is the evidence.
#   cp line     same four readings as b450.
#
#   CLEAN       no wedge, streak 3, instruments still unexercised.
#   WEDGED      the walk reaches RPTR and says ON A BOUNDARY or INSIDE A
#               PACKET, then the two revive stages print. This is the boot
#               b450 could not have produced.
#   TRUNCATED   the walk still ran out of packets before RPTR. Then the cap
#               is wrong again and the number to read is the offset it
#               stopped at, not the verdict.
#
# ONE BOOT CANNOT PROVE AN INTERMITTENT FAULT FIXED. Three clean boots of a
# one-in-five fault still leaves the rate somewhere under 20%.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b451}"
LIVE_SECS="${2:-30}"
RING_SECS="${3:-70}"
RECOVERY="out/recovery-b1.img"
fb() { perl -e 'alarm 120; exec @ARGV' "$@" 2>&1; }

wait_fastboot() {
    local i
    for i in $(seq 1 "${1:-400}"); do
        fb fastboot devices 2>/dev/null | grep -q . && return 0
        sleep 1
    done
    return 1
}

recover() {
    local attempt
    echo "=== recovery: if fastboot is reachable, flash the safe image ==="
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
    echo "    (device left as-is; b451 submits twice, so a wedge is possible)"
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

SHOW='b451 ALL TWELVE\|b451 vb\|b451 geom64\|b451 geompan\|b451 before:\|b451 after:\|b451 later:\|b451 probes:\|b451 panel draw\|b451 extended wait\|b451 fences\|b451 samples\|b451 NO VERDICT\|b451 NOTHING DREW\|b451 ALL TWELVE SOLID\|b451 ELSEWHERE\|will not map\|b451 sub2\|b451 after2:\|b451 probes bar1\|b451 TWO DRAWS\|b451 FENCES BUT NO PIXELS\|b451 SECOND WEDGED\|b451 PARTIAL\|b451 anim:\|b451 frame\|b451 after3:\|b451 MOTION\|b451 TRAIL\|b451 STALLED\|b451 wrap:\|b451 wrap \|b451 scissor\|b451 fill\|b451 CLIPPED\|b451 cp:\|b451 walk:\|b451 pk\|b451 revive\|b451 IGNORED\|b451 STALLED\|b451 primitives\|b451 rate anim\|b451 rate wrap\|b451 after4:\|b451 WRAPPED\|b451 NO WRAP\|b451 STALE\|VFD_INDEX_MAX\|C3D: groups\|C3D: stopped'

preflight() {
    local img="$1" bad=0 dump=/tmp/b451-preflight.strings

    strings -a "$img" > "$dump" 2>/dev/null
    if [[ ! -s "$dump" ]]; then
        echo "!! could not read $img"; return 1
    fi

    if ! grep -q "op2_gpu=6143" "$dump"; then
        echo "!! $img does NOT carry op2_gpu=6143."
        echo "   Stage 2e (drawSysmem) only runs in the wide-draw configuration."
        bad=1
    fi
    if ! grep -q "b451 ALL TWELVE" "$dump"; then
        echo "!! $img does NOT carry the b451 banner -- stale package."
        echo "   mkimages.sh repackages; it does not compile."
        bad=1
    fi
    if ! grep -q "b451 geom64" "$dump"; then
        echo "!! $img carries the banner but NOT the geometry control line --"
        echo "   the indirection did not compile in, so the 64x64 path is not"
        echo "   proved unchanged and no reading below is comparable."
        bad=1
    fi
    if ! grep -q "b451 ALL TWELVE SOLID" "$dump"; then
        echo "!! $img is missing the positive verdict -- the box check did"
        echo "   not compile in."
        bad=1
    fi
    if ! grep -q "b451 ELEVEN AND A RING" "$dump"; then
        echo "!! $img is missing the negative verdict -- a boot that left the"
        echo "   vertex at dw 0 could not be told from one whose verdict"
        echo "   never printed."
        bad=1
    fi
    if ! grep -q "b451 vb" "$dump"; then
        echo "!! $img is missing the vertex-page line -- the buffer this boot"
        echo "   fetches from never compiled in, so nothing below is a test of"
        echo "   the fetch."
        bad=1
    fi
    if ! grep -q "b451 probes:" "$dump"; then
        echo "!! $img is missing the probe line -- the shape test did not"
        echo "   compile in, and without it the count alone cannot tell a"
        echo "   triangle from a rectangle."
        bad=1
    fi
    if ! grep -q "VFD_INDEX_MAX" "$dump"; then
        echo "!! $img is missing the VFD_INDEX_MAX line -- the derived bound"
        echo "   that admits index 1 did not compile in, and a bound of 0"
        echo "   would answer 'one vertex' before the fetch is asked."
        bad=1
    fi
    if ! grep -q "b451 after:" "$dump"; then
        echo "!! $img is missing the bounding-box line -- the scan that makes"
        echo "   'where' answerable did not compile in."
        bad=1
    fi
    if ! grep -q "b451 sub2 predicted" "$dump"; then
        echo "!! $img does NOT carry the sub-2 prediction line -- the second"
        echo "   submission did not compile in, so the image is b433 with a new"
        echo "   name and this boot would re-answer a settled question."
        bad=1
    fi
    if ! grep -q "b451 TWO DRAWS" "$dump"; then
        echo "!! $img is missing the positive verdict for the second draw."
        bad=1
    fi
    if ! grep -q "b451 SECOND WEDGED" "$dump"; then
        echo "!! $img is missing the negative verdict -- a second submission"
        echo "   that hangs could not be told from one that never ran."
        bad=1
    fi
    if ! grep -q "b451 after2:" "$dump"; then
        echo "!! $img is missing the second scan line -- the measurement the"
        echo "   second submission exists to produce."
        bad=1
    fi
    if ! grep -q "b451 anim:" "$dump"; then
        echo "!! $img does NOT carry the animation banner -- the loop did not"
        echo "   compile in, so the image is b438 renamed."
        bad=1
    fi
    if ! grep -q "b451 MOTION" "$dump"; then
        echo "!! $img is missing the positive verdict for the animation."
        bad=1
    fi
    if ! grep -q "b451 TRAIL" "$dump"; then
        echo "!! $img is missing the trail verdict -- an erase that failed"
        echo "   inside the loop could not be told from one that worked."
        bad=1
    fi
    if ! grep -q "b451 after3:" "$dump"; then
        echo "!! $img is missing the post-loop scan."
        bad=1
    fi
    if ! grep -q "b451 wrap:" "$dump"; then
        echo "!! $img does NOT carry the wrap banner -- the wrap block did not"
        echo "   compile in, so the image is b439 renamed."
        bad=1
    fi
    if ! grep -q "b451 wrap %u" "$dump"; then
        echo "!! $img is missing the per-lap line. Note the pattern is"
        echo "   'wrap %u', not 'wrap 0': the lap number is an argument, so a"
        echo "   filter looking for a digit would never match and would hide"
        echo "   the one line that says what RPTR settled on."
        bad=1
    fi
    if ! grep -q "b451 WRAPPED" "$dump"; then
        echo "!! $img is missing the positive wrap verdict."
        bad=1
    fi
    if ! grep -q "b451 NO WRAP" "$dump"; then
        echo "!! $img is missing the RPTR-monotonic verdict -- a wrap that was"
        echo "   refused could not be told from one that never ran."
        bad=1
    fi
    if ! grep -q "b451 STALE" "$dump"; then
        echo "!! $img is missing the stale-walk verdict -- the b316 failure"
        echo "   mode would have no name in the log."
        bad=1
    fi
    if ! grep -q "b451 after4:" "$dump"; then
        echo "!! $img is missing the post-wrap scan."
        bad=1
    fi
    if ! grep -q "b451 rate anim" "$dump"; then
        echo "!! $img is missing the animation rate line -- the timing did"
        echo "   not compile in, so this boot measures nothing."
        bad=1
    fi
    if ! grep -q "b451 rate wrap" "$dump"; then
        echo "!! $img is missing the wrap rate line -- lap 2's cost cannot be"
        echo "   compared with lap 1's."
        bad=1
    fi
    if ! grep -q "b451 primitives" "$dump"; then
        echo "!! $img is missing the primitives line -- this boot would"
        echo "   measure the pixels again and learn nothing about the 2 ms."
        bad=1
    fi
    if ! grep -q "b451 fill" "$dump"; then
        echo "!! $img is missing the fill lines -- the fill block did not"
        echo "   compile in, so this boot measures only what b446 did."
        bad=1
    fi
    if ! grep -q "b451 CLIPPED" "$dump"; then
        echo "!! $img is missing the CLIPPED verdict."
        bad=1
    fi
    if ! grep -q "b451 IGNORED" "$dump"; then
        echo "!! $img is missing the IGNORED verdict -- a scissor that does"
        echo "   not clip could not be told from one that never ran."
        bad=1
    fi
    if ! grep -q "b451 ELSEWHERE" "$dump"; then
        echo "!! $img is missing the ELSEWHERE verdict -- a clip that landed"
        echo "   in the wrong place would have no name."
        bad=1
    fi
    if ! grep -q "b451 cp:" "$dump"; then
        echo "!! $img is missing the CP register line -- the wptr_delay"
        echo "   reading that answers the race question did not compile in,"
        echo "   so this boot would repeat b449 and settle nothing."
        bad=1
    fi
    if ! grep -q "b451 walk:" "$dump"; then
        echo "!! $img is missing the WALKER verdict -- the wedge instrument"
        echo "   did not compile in, so a hang would cost a boot and say"
        echo "   nothing again."
        bad=1
    fi
    if ! grep -q "b451 pk%u off" "$dump"; then
        echo "!! $img is missing the per-packet lines -- the walker would"
        echo "   print a verdict with no boundaries to back it."
        bad=1
    fi
    if ! grep -q "b451 revive 1:" "$dump"; then
        echo "!! $img is missing revive stage 1 -- a wedge could not be"
        echo "   told from an unrecoverable wedge."
        bad=1
    fi
    if ! grep -q "b451 revive 2:" "$dump"; then
        echo "!! $img is missing revive stage 2 -- the halt/unhalt retry"
        echo "   did not compile in."
        bad=1
    fi
    if ! grep -q "TRUNCATED at offset %u before rptr" "$dump"; then
        echo "!! $img is missing the TRUNCATED verdict -- a capped walk would"
        echo "   print INSIDE A PACKET and be read as a fetch fault."
        bad=1
    fi
    if ! grep -q "op2_maxboot=300" "$dump"; then
        echo "!! $img does NOT carry op2_maxboot=300 -- the cycle will not finish"
        echo "   inside the host's fastboot wait (b336's lesson, one layer out)."
        bad=1
    fi
    return $bad
}

if ! preflight out/b451-b1.img; then
    echo "!! preflight failed -- not flashing a known-wrong image"; exit 2
fi
echo "    preflight: op2_gpu=6143, op2_maxboot=300, b451 banner, bar geometry, probes"
echo "    the sub-2 prediction, both sub-2 verdicts, the loop banner, both"
echo "    the animation banner, both verdicts and the post-loop scan, then the"
echo "    wrap banner, the per-lap line, all three wrap verdicts and the"
echo "    post-wrap scan"

echo "=== waiting for fastboot (up to ${WAIT_SECS:-900}s) ==="
if ! wait_fastboot "${WAIT_SECS:-900}"; then
    echo "!! no fastboot after ${WAIT_SECS:-900}s -- nothing flashed, nothing captured"
    exit 2
fi
echo "    fastboot is up"

echo "=== boot 1: flash b451, live capture ${LIVE_SECS}s ==="
if ! flash_boot out/b451-b1.img; then
    echo "!! could not flash - NOT capturing (a stale ring would lie)"; exit 2
fi
fb fastboot reboot >/dev/null 2>&1
rm -f "/tmp/${TAG}-live.log"
python3 tools/m2-capture.py "$LIVE_SECS" "/tmp/${TAG}-live.log" >/dev/null 2>&1
echo "    /tmp/${TAG}-live.log: $(wc -c < "/tmp/${TAG}-live.log") bytes"

echo "    --- boot 1: sub 1 (the control), then sub 2 ---"
# The SMMU post-draw line and the ladder are NOT filtered for: with
# A306_D4_PANEL_TGT=1 the panel block ends in an unconditional return, so
# everything after it is dead code and -O2 removes it, strings included.
# They are absent from the image, not silent on the wire.
grep -a "$SHOW" "/tmp/${TAG}-live.log" 2>/dev/null | tr -d '\r' | sed 's/^/    /'

# No second boot. A replay needs op2_maxboot to be reached, and the panel probe
# returns from drawSysmem after its submissions, so the reporter never arms the
# replay -- measured in b428, b431, b432 and b433. The window below is the SAME
# boot, captured later, to catch the GPU reporter's 60 s re-log if the first
# window ended before it.
echo "=== the same boot, a later window: capture ${RING_SECS}s ==="
rm -f "/tmp/${TAG}-ring.log"
python3 tools/m2-capture.py "$RING_SECS" "/tmp/${TAG}-ring.log" >/dev/null 2>&1
echo "    /tmp/${TAG}-ring.log: $(wc -c < "/tmp/${TAG}-ring.log") bytes"

echo "    --- later window: anything the first capture missed ---"
grep -a "$SHOW" "/tmp/${TAG}-ring.log" 2>/dev/null | tr -d '\r' | sed 's/^/    /' | head -40

echo "done"
