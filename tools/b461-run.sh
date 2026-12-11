# b461: FOUR TIMES FEWER WRAPS, BECAUSE THE WRAP CANNOT BE MADE CHEAPER.
#
# b460 named the 1,276 us. It is not CP_ME_CNTL (0 us), not CP_RB_WPTR (0 us),
# not the 16 KiB flush (4 us) and not the idle wait (0 us). It is the RPTR
# drain poll, all of it:
#
#   parts 0: flush 4 idle 0 me 0 wptr 0 poll 1615     pad 1100, took 1627
#   parts 1: flush 5 idle 0 me 0 wptr 0 poll 2217     pad 2992, took 2231
#
# So the CP sees a forwards WPTR within a submission -- 281 us for a whole one
# -- but a backwards one, 2996 -> 0, only after ~1.28 ms. That is a re-sync in
# the hardware and no edit to the wrap removes it. What is left is how often it
# happens.
#
# The pad does NOT grow with the ring. op2_c3_ensure_room wraps whenever
# `wptr + 768 > ring`, so pads stay 0..767 dwords at any ring size -- a bigger
# ring keeps them short and makes them rare. 4,096 -> 16,384 dwords is one
# register field (RB_BUFSZ 12 -> 14) and a 64 KiB allocation, for four times
# fewer wraps.
#
# PRE-REGISTERED
#
#   cntl        CP_RB_CNTL reads 0x0800000e. If it still reads ...0c the
#               constant did not take and nothing below means anything.
#   wrap block  `wrap 0` still fires, but the pad is now 16384 - 2996 = 13,388
#               dwords -- 4.5x the largest pad ever measured. Predicted cost
#               1281 + 0.317 x 13388 = 5,525 us if the slope holds out there,
#               and `parts` must put all of it in `poll` again. This is a real
#               extrapolation test of b459's line, at a point 4.5x beyond it.
#               `wrap 1` pads 16384 - 1104 = 15,280, predicted 6,124 us.
#   compositor  4 frames x 828 dwords = 3,312 dwords does NOT reach 16,384, so
#               it will print UNWRAPPED. That is the verdict b455 wrote for
#               exactly this case and it is the correct answer here -- the
#               amortised win is NOT measured by this boot. b462 raises the
#               frame count for that.
#   everything  unchanged: fills 409,920 in ~21,600, fit 52 us per 1000 frag
#               with a 139 us intercept, blocks 3960 of 3960, 4 of 4 clean.
#
#   SLOPE     5,500 and 6,120 us, poll-dominated, everything else unchanged.
#             The line holds at 4.5x and the ring change is free. b462 then
#             measures the amortised win with enough frames to wrap.
#   FLAT      the big pads cost about the same as the small ones. Then the
#             pad term is not linear either and b459's slope was an artifact
#             of the range; the wrap is pure latency and only frequency helps.
#   CAP       the CP refuses a 16,384-dword ring -- fences short, or the pad
#             never drains, or RB_BUFSZ is not a dword count after all. Then
#             the ring cannot grow and the wrap has to be avoided some other
#             way: a second ring, or a stream budget that never exceeds one lap.
#   WEDGED    the CP dies. A 13,388-dword pad is 13,388 executable zero dwords
#             -- a packet type b457 showed is fatal in the skipped form and
#             safe in the executed form -- so this would be new information
#             about the executed form at scale.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b461}"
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

    # b456 -- ONLY RECOVER WHEN THE BOOT PRODUCED NOTHING.
    # (written in b456, carried unchanged; the failure it prevents is not
    # specific to any one boot.)
    #
    # This trap fired at the end of b455's run, found fastboot, flashed
    # out/recovery-b1.img and rebooted into it -- and the host has not seen
    # the phone since. That image has op2_gpu=0, so the driver this whole
    # project exists to test never runs, and a phone running it is not
    # reachable to flash again.
    #
    # The trap was written for a wedged GPU: a boot whose log never arrives.
    # It should not fire when the boot completed and simply reset into
    # fastboot on its own -- which is the ordinary end of every run, and
    # exactly when the phone is already in the state the next run wants.
    #
    # So: recover only if we flashed and got no log at all.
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
    echo "    (device left as-is; b461 submits twice, so a wedge is possible)"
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

SHOW='b461 ALL TWELVE\|b461 vb\|b461 geom64\|b461 geompan\|b461 before:\|b461 after:\|b461 later:\|b461 probes:\|b461 panel draw\|b461 extended wait\|b461 fences\|b461 samples\|b461 NO VERDICT\|b461 NOTHING DREW\|b461 ALL TWELVE SOLID\|b461 ELSEWHERE\|will not map\|b461 sub2\|b461 after2:\|b461 probes bar1\|b461 TWO DRAWS\|b461 FENCES BUT NO PIXELS\|b461 SECOND WEDGED\|b461 PARTIAL\|b461 anim:\|b461 frame\|b461 after3:\|b461 MOTION\|b461 TRAIL\|b461 STALLED\|b461 wrap:\|b461 wrap \|b461 parts\|b461 scissor\|b461 fill\|b461 fit\|b461 CLIPPED\|b461 compose:\|b461 room:\|b461 rect:\|b461 background:\|b461 rate: \|b461 COMPOSED\|b461 UNWRAPPED\|b461 SMEARED\|b461 SPILLED\|b461 FRAMES FAILED\|b461 NO BACKGROUND\|b461 cp:\|b461 walk:\|b461 pk\|b461 revive\|b461 IGNORED\|b461 primitives\|b461 rate anim\|b461 rate wrap\|b461 after4:\|b461 WRAPPED\|b461 NO WRAP\|b461 STALE\|VFD_INDEX_MAX\|C3D: groups\|C3D: stopped'

preflight() {
    local img="$1" bad=0 dump=/tmp/b461-preflight.strings

    strings -a "$img" > "$dump" 2>/dev/null
    if [[ ! -s "$dump" ]]; then
        echo "!! could not read $img"; return 1
    fi

    if ! grep -q "op2_gpu=6143" "$dump"; then
        echo "!! $img does NOT carry op2_gpu=6143."
        echo "   Stage 2e (drawSysmem) only runs in the wide-draw configuration."
        bad=1
    fi
    if ! grep -q "b461 ALL TWELVE" "$dump"; then
        echo "!! $img does NOT carry the b461 banner -- stale package."
        echo "   mkimages.sh repackages; it does not compile."
        bad=1
    fi
    if ! grep -q "b461 geom64" "$dump"; then
        echo "!! $img carries the banner but NOT the geometry control line --"
        echo "   the indirection did not compile in, so the 64x64 path is not"
        echo "   proved unchanged and no reading below is comparable."
        bad=1
    fi
    if ! grep -q "b461 ALL TWELVE SOLID" "$dump"; then
        echo "!! $img is missing the positive verdict -- the box check did"
        echo "   not compile in."
        bad=1
    fi
    if ! grep -q "b461 ELEVEN AND A RING" "$dump"; then
        echo "!! $img is missing the negative verdict -- a boot that left the"
        echo "   vertex at dw 0 could not be told from one whose verdict"
        echo "   never printed."
        bad=1
    fi
    if ! grep -q "b461 vb" "$dump"; then
        echo "!! $img is missing the vertex-page line -- the buffer this boot"
        echo "   fetches from never compiled in, so nothing below is a test of"
        echo "   the fetch."
        bad=1
    fi
    if ! grep -q "b461 probes:" "$dump"; then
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
    if ! grep -q "b461 after:" "$dump"; then
        echo "!! $img is missing the bounding-box line -- the scan that makes"
        echo "   'where' answerable did not compile in."
        bad=1
    fi
    if ! grep -q "b461 sub2 predicted" "$dump"; then
        echo "!! $img does NOT carry the sub-2 prediction line -- the second"
        echo "   submission did not compile in, so the image is b433 with a new"
        echo "   name and this boot would re-answer a settled question."
        bad=1
    fi
    if ! grep -q "b461 TWO DRAWS" "$dump"; then
        echo "!! $img is missing the positive verdict for the second draw."
        bad=1
    fi
    if ! grep -q "b461 SECOND WEDGED" "$dump"; then
        echo "!! $img is missing the negative verdict -- a second submission"
        echo "   that hangs could not be told from one that never ran."
        bad=1
    fi
    if ! grep -q "b461 after2:" "$dump"; then
        echo "!! $img is missing the second scan line -- the measurement the"
        echo "   second submission exists to produce."
        bad=1
    fi
    if ! grep -q "b461 anim:" "$dump"; then
        echo "!! $img does NOT carry the animation banner -- the loop did not"
        echo "   compile in, so the image is b438 renamed."
        bad=1
    fi
    if ! grep -q "b461 MOTION" "$dump"; then
        echo "!! $img is missing the positive verdict for the animation."
        bad=1
    fi
    if ! grep -q "b461 TRAIL" "$dump"; then
        echo "!! $img is missing the trail verdict -- an erase that failed"
        echo "   inside the loop could not be told from one that worked."
        bad=1
    fi
    if ! grep -q "b461 after3:" "$dump"; then
        echo "!! $img is missing the post-loop scan."
        bad=1
    fi
    if ! grep -q "b461 wrap:" "$dump"; then
        echo "!! $img does NOT carry the wrap banner -- the wrap block did not"
        echo "   compile in, so the image is b439 renamed."
        bad=1
    fi
    # b461's own line. The format, not a value: the value is the measurement,
    # and grepping the image for 8000044b would be grepping for a conclusion.
    # b461's own line: the five parts. Without it the boot cannot say which
    # of them is the 1,276 us, and the whole point of the boot is that name.
    if ! grep -q "b461 parts %u: flush %u idle %u me %u wptr %u poll %u" "$dump"; then
        echo "!! $img does NOT carry the five-part breakdown -- the wrap would"
        echo "   be timed as one number again and the 1,276 us would stay"
        echo "   unnamed."
        bad=1
    fi
    if ! grep -q "b461 wrap %u: wptr %u pad %u rptr %u took %u us hdr %08x" "$dump"; then
        echo "!! $img does not print the wrap's cost and its pad header --"
        echo "   b457 lost exactly this number when the CP died at the first"
        echo "   pad, and without it a fatal pad costs a boot and says nothing."
        bad=1
    fi
    if ! grep -q "b461 WRAPPED" "$dump"; then
        echo "!! $img is missing the positive wrap verdict."
        bad=1
    fi
    if ! grep -q "b461 NO WRAP" "$dump"; then
        echo "!! $img is missing the RPTR-monotonic verdict -- a wrap that was"
        echo "   refused could not be told from one that never ran."
        bad=1
    fi
    if ! grep -q "b461 STALE" "$dump"; then
        echo "!! $img is missing the stale-walk verdict -- the b316 failure"
        echo "   mode would have no name in the log."
        bad=1
    fi
    if ! grep -q "b461 after4:" "$dump"; then
        echo "!! $img is missing the post-wrap scan."
        bad=1
    fi
    if ! grep -q "b461 rate anim" "$dump"; then
        echo "!! $img is missing the animation rate line -- the timing did"
        echo "   not compile in, so this boot measures nothing."
        bad=1
    fi
    if ! grep -q "b461 rate wrap" "$dump"; then
        echo "!! $img is missing the wrap rate line -- lap 2's cost cannot be"
        echo "   compared with lap 1's."
        bad=1
    fi
    if ! grep -q "b461 primitives" "$dump"; then
        echo "!! $img is missing the primitives line -- this boot would"
        echo "   measure the pixels again and learn nothing about the 2 ms."
        bad=1
    fi
    if ! grep -q "b461 fill" "$dump"; then
        echo "!! $img is missing the fill lines -- the fill block did not"
        echo "   compile in, so this boot measures only what b446 did."
        bad=1
    fi
    if ! grep -q "b461 CLIPPED" "$dump"; then
        echo "!! $img is missing the CLIPPED verdict."
        bad=1
    fi
    if ! grep -q "b461 IGNORED" "$dump"; then
        echo "!! $img is missing the IGNORED verdict -- a scissor that does"
        echo "   not clip could not be told from one that never ran."
        bad=1
    fi
    if ! grep -q "b461 ELSEWHERE" "$dump"; then
        echo "!! $img is missing the ELSEWHERE verdict -- a clip that landed"
        echo "   in the wrong place would have no name."
        bad=1
    fi
    if ! grep -q "b461 cp:" "$dump"; then
        echo "!! $img is missing the CP register line -- the wptr_delay"
        echo "   reading that answers the race question did not compile in,"
        echo "   so this boot would repeat b449 and settle nothing."
        bad=1
    fi
    if ! grep -q "b461 walk:" "$dump"; then
        echo "!! $img is missing the WALKER verdict -- the wedge instrument"
        echo "   did not compile in, so a hang would cost a boot and say"
        echo "   nothing again."
        bad=1
    fi
    if ! grep -q "b461 pk%u off" "$dump"; then
        echo "!! $img is missing the per-packet lines -- the walker would"
        echo "   print a verdict with no boundaries to back it."
        bad=1
    fi
    if ! grep -q "b461 revive 1:" "$dump"; then
        echo "!! $img is missing revive stage 1 -- a wedge could not be"
        echo "   told from an unrecoverable wedge."
        bad=1
    fi
    if ! grep -q "b461 revive 2:" "$dump"; then
        echo "!! $img is missing revive stage 2 -- the halt/unhalt retry"
        echo "   did not compile in."
        bad=1
    fi
    if ! grep -q "TRUNCATED at offset %u before rptr" "$dump"; then
        echo "!! $img is missing the TRUNCATED verdict -- a capped walk would"
        echo "   print INSIDE A PACKET and be read as a fetch fault."
        bad=1
    fi
    if ! grep -q "b461 fill 3" "$dump"; then
        echo "!! $img is missing the third fill -- without it this boot has"
        echo "   two points again and cannot separate a fixed cost from a"
        echo "   poll artifact."
        bad=1
    fi
    if ! grep -q "b461 fit:" "$dump"; then
        echo "!! $img is missing the fit line -- the slope and intercept the"
        echo "   boot exists to produce."
        bad=1
    fi
    if ! grep -q "b461 COMPOSED" "$dump"; then
        echo "!! $img is missing the COMPOSED verdict -- the compositor block"
        echo "   did not compile in."
        bad=1
    fi
    if ! grep -q "b461 SMEARED" "$dump"; then
        echo "!! $img is missing SMEARED -- an erase that failed would have"
        echo "   no name."
        bad=1
    fi
    if ! grep -q "b461 SPILLED" "$dump"; then
        echo "!! $img is missing SPILLED -- white outside the rectangle would"
        echo "   have no name."
        bad=1
    fi
    if ! grep -q "b461 background:" "$dump"; then
        echo "!! $img is missing the background line -- the once-only fill"
        echo "   did not compile in."
        bad=1
    fi
    if ! grep -q "b461 rate: " "$dump"; then
        echo "!! $img is missing the frame rate line -- the number this boot"
        echo "   exists to produce."
        bad=1
    fi
    if ! grep -q "b461 room:" "$dump"; then
        echo "!! $img is missing the room line -- the ring wrap that keeps"
        echo "   the block from exhausting the ring did not compile in."
        bad=1
    fi
    if ! grep -q "pad hdr %08x" "$dump"; then
        echo "!! $img does NOT print the pad's first dword -- the mechanism"
        echo "   this boot changes is unobservable, and a wrap that fell could"
        echo "   not be attributed to the skip rather than to a shorter pad."
        bad=1
    fi
    if ! grep -q "b461 rect: no room" "$dump"; then
        echo "!! $img is missing the named refusal -- a rectangle that never"
        echo "   ran would look like one that drew nothing."
        bad=1
    fi
    if ! grep -q "b461 UNWRAPPED" "$dump"; then
        echo "!! $img is missing UNWRAPPED -- a boot that never wrapped could"
        echo "   not be told from one that wrapped and did not say so."
        bad=1
    fi
    if ! grep -q "b461 frame %u block %u" "$dump"; then
        echo "!! $img is missing the per-block frame line -- a failure in one"
        echo "   of three blocks would have no name."
        bad=1
    fi
    if ! grep -q "wraps" "$dump"; then
        echo "!! $img is missing the wrap count in the rate line."
        bad=1
    fi
    if ! grep -q "last took %u us" "$dump"; then
        echo "!! $img is missing the wrap timing in the room line."
        bad=1
    fi
    if ! grep -q "op2_maxboot=300" "$dump"; then
        echo "!! $img does NOT carry op2_maxboot=300 -- the cycle will not finish"
        echo "   inside the host's fastboot wait (b336's lesson, one layer out)."
        bad=1
    fi
    return $bad
}

if ! preflight out/b461-b1.img; then
    echo "!! preflight failed -- not flashing a known-wrong image"; exit 2
fi
echo "    preflight: op2_gpu=6143, op2_maxboot=300, b461 banner, bar geometry,"
echo "    probes, the sub-2 prediction and both verdicts, the loop banner, the"
echo "    animation banner and its verdicts, the wrap banner and its timed"
echo "    per-lap line, all three wrap verdicts, the compositor, the pad header"

echo "=== waiting for fastboot (up to ${WAIT_SECS:-900}s) ==="
if ! wait_fastboot "${WAIT_SECS:-900}"; then
    echo "!! no fastboot after ${WAIT_SECS:-900}s -- nothing flashed, nothing captured"
    exit 2
fi
echo "    fastboot is up"

echo "=== boot 1: flash b461, live capture ${LIVE_SECS}s ==="
if ! flash_boot out/b461-b1.img; then
    echo "!! could not flash - NOT capturing (a stale ring would lie)"; exit 2
fi
FLASHED=1
fb fastboot reboot >/dev/null 2>&1
rm -f "/tmp/${TAG}-live.log"
python3 tools/m2-capture.py "$LIVE_SECS" "/tmp/${TAG}-live.log" >/dev/null 2>&1
echo "    /tmp/${TAG}-live.log: $(wc -c < "/tmp/${TAG}-live.log") bytes"
if [[ -s "/tmp/${TAG}-live.log" ]]; then GOTLOG=1; fi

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
