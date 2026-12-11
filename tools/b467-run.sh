# b467: SUSTAINED. The compositor becomes a loop, and a loop needs an arena.
#
# Four frames is a demonstration, not a UI. This boot runs FORTY-EIGHT, and the
# frame count is the smallest part of it.
#
# The fetch is cached per ADDRESS (b453: same address, new contents, old
# vertices), so every quad needs its own 64-byte line. 48 frames x 3 blocks x 2
# submissions is 288 quads = 18,432 bytes. The vertex buffer was ONE PAGE and
# held 64. So the page becomes an eight-page arena (32 KiB) and the compositor
# moves from 1,280 to 4,096, above the animation's slots, the old compositor's
# and the fill block's quad.
#
# THE FLUSH WAS A LATENT BUG, NOT AN OPTIMISATION. Every vertex writer cleaned
# all of PAGE_SIZE for a 48-byte quad. At a base of 4,096 that flush covers
# [0, 4096) and NONE of the compositor's quads -- the GPU would fetch whatever
# the cache held and no line in the log would have said so. `op2_c3_vb_flush`
# now cleans the quad's own cache line: correct at any offset, and one line
# instead of sixty-four.
#
# THE ASSERTION THIS BOOT EXISTS FOR IS THE VACATED RECTANGLE. The four-frame
# script checked that the new rectangle was full and left the old one to a
# single band scan at the end. Over 48 frames that is not enough, because a
# block that stops erasing leaves a TRAIL, and a trail makes the frame time go
# DOWN while every other number stays correct. So each frame now counts the
# rectangle it just vacated and requires zero white there.
#
# PRE-REGISTERED
#
#   arena       `sustain:` prints 289 quads from 4096 to 22528 in a 32768-byte
#               arena. Those four numbers are the whole layout claim.
#   motion      the blocks stay on the panel. At four frames the old arithmetic
#               peaked at x=270; at forty-eight it would reach 2,000 and the
#               last thirty-five frames would draw off-screen, which looks
#               exactly like success. `span` wraps the phase inside 410.
#   trail       0 of 48 frames. Every frame's vacated rectangle is empty.
#   wraps       2 or more. 48 frames x 828 dwords = 39,744 through a
#               16,384-dword ring, so a run with no wrap did not do the work.
#   rate        a frame is still ~2,100-2,150 us, 6 submissions. The arena and
#               the narrower flush should not move it much; if it drops
#               materially, the flush was costing more than the +16 us b466
#               could not resolve.
#   fills       unchanged: 409920 in ~21,600, fit 52 us per 1000 frag, 139-143
#               intercept, blocks 3960 of 3960.
#   pixels      ALL TWELVE, TWO DRAWS, MOTION, CLIPPED, WRAPPED all unchanged.
#               The arena must not have disturbed any earlier block.
#
#   SUSTAINED  48 of 48 clean, 0 trails, 2+ wraps, band exact, outside black.
#              That is a loop, and the milestone is met.
#   TRAILED    white in a vacated rectangle. Name it: the erase stopped landing
#              under sustained load, which four frames could not show.
#   FRAMES     4/4 fences with a short rectangle is the per-address fetch
#   FAILED     cache: a quad drawn from a line that held something else. The
#              arena layout is the first thing to check.
#   NOT LONG   0 wraps. The run was shorter than it claims.
#   WEDGED     a wedge or short fences. The new exposure is 32 KiB of
#              contiguous vertex memory where 4 KiB was asked for before.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b467}"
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
    echo "    (device left as-is; b467 submits twice, so a wedge is possible)"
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

SHOW='b467 ALL TWELVE\|b467 vb\|b467 geom64\|b467 geompan\|b467 before:\|b467 after:\|b467 later:\|b467 probes:\|b467 panel draw\|b467 extended wait\|b467 fences\|b467 samples\|b467 NO VERDICT\|b467 NOTHING DREW\|b467 ALL TWELVE SOLID\|b467 ELSEWHERE\|will not map\|b467 sub2\|b467 after2:\|b467 probes bar1\|b467 TWO DRAWS\|b467 FENCES BUT NO PIXELS\|b467 SECOND WEDGED\|b467 PARTIAL\|b467 anim:\|b467 frame\|b467 after3:\|b467 MOTION\|b467 TRAIL\|b467 STALLED\|b467 wrap:\|b467 wrap \|b467 parts\|b467 scissor\|b467 fill\|b467 fit\|b467 CLIPPED\|b467 compose:\|b467 room:\|b467 rect:\|b467 background:\|b467 rate: \|b467 loop:\|b467 sustain:\|b467 SUSTAINED\|b467 TRAILED\|b467 NOT LONG ENOUGH\|b467 SMEARED\|b467 SPILLED\|b467 FRAMES FAILED\|b467 NO BACKGROUND\|b467 cp:\|b467 walk:\|b467 pk\|b467 revive\|b467 IGNORED\|b467 primitives\|b467 rate anim\|b467 rate wrap\|b467 after4:\|b467 WRAPPED\|b467 NO WRAP\|b467 STALE\|VFD_INDEX_MAX\|C3D: groups\|C3D: stopped\|C3D: rewind'

preflight() {
    local img="$1" bad=0 dump=/tmp/b467-preflight.strings

    strings -a "$img" > "$dump" 2>/dev/null
    if [[ ! -s "$dump" ]]; then
        echo "!! could not read $img"; return 1
    fi

    if ! grep -q "op2_gpu=6143" "$dump"; then
        echo "!! $img does NOT carry op2_gpu=6143."
        echo "   Stage 2e (drawSysmem) only runs in the wide-draw configuration."
        bad=1
    fi
    # b467's whole reason for existing: the rewind's before/after. Without it
    # the boot cannot say whether the CP ever saw RPTR=0, and the 16,416 is
    # unattributable.
    if ! grep -q "C3D: rewind %u -> %u, cntl 0x%08x, wptr %u" "$dump"; then
        echo "!! $img does NOT print the C3D rewind pair -- the one number"
        echo "   this boot exists to produce did not compile in."
        bad=1
    fi
    if ! grep -q "b467 ALL TWELVE" "$dump"; then
        echo "!! $img does NOT carry the b467 banner -- stale package."
        echo "   mkimages.sh repackages; it does not compile."
        bad=1
    fi
    if ! grep -q "b467 geom64" "$dump"; then
        echo "!! $img carries the banner but NOT the geometry control line --"
        echo "   the indirection did not compile in, so the 64x64 path is not"
        echo "   proved unchanged and no reading below is comparable."
        bad=1
    fi
    if ! grep -q "b467 ALL TWELVE SOLID" "$dump"; then
        echo "!! $img is missing the positive verdict -- the box check did"
        echo "   not compile in."
        bad=1
    fi
    if ! grep -q "b467 ELEVEN AND A RING" "$dump"; then
        echo "!! $img is missing the negative verdict -- a boot that left the"
        echo "   vertex at dw 0 could not be told from one whose verdict"
        echo "   never printed."
        bad=1
    fi
    if ! grep -q "b467 vb" "$dump"; then
        echo "!! $img is missing the vertex-page line -- the buffer this boot"
        echo "   fetches from never compiled in, so nothing below is a test of"
        echo "   the fetch."
        bad=1
    fi
    if ! grep -q "b467 probes:" "$dump"; then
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
    if ! grep -q "b467 after:" "$dump"; then
        echo "!! $img is missing the bounding-box line -- the scan that makes"
        echo "   'where' answerable did not compile in."
        bad=1
    fi
    if ! grep -q "b467 sub2 predicted" "$dump"; then
        echo "!! $img does NOT carry the sub-2 prediction line -- the second"
        echo "   submission did not compile in, so the image is b433 with a new"
        echo "   name and this boot would re-answer a settled question."
        bad=1
    fi
    if ! grep -q "b467 TWO DRAWS" "$dump"; then
        echo "!! $img is missing the positive verdict for the second draw."
        bad=1
    fi
    if ! grep -q "b467 SECOND WEDGED" "$dump"; then
        echo "!! $img is missing the negative verdict -- a second submission"
        echo "   that hangs could not be told from one that never ran."
        bad=1
    fi
    if ! grep -q "b467 after2:" "$dump"; then
        echo "!! $img is missing the second scan line -- the measurement the"
        echo "   second submission exists to produce."
        bad=1
    fi
    if ! grep -q "b467 anim:" "$dump"; then
        echo "!! $img does NOT carry the animation banner -- the loop did not"
        echo "   compile in, so the image is b438 renamed."
        bad=1
    fi
    if ! grep -q "b467 MOTION" "$dump"; then
        echo "!! $img is missing the positive verdict for the animation."
        bad=1
    fi
    if ! grep -q "b467 TRAIL" "$dump"; then
        echo "!! $img is missing the trail verdict -- an erase that failed"
        echo "   inside the loop could not be told from one that worked."
        bad=1
    fi
    if ! grep -q "b467 after3:" "$dump"; then
        echo "!! $img is missing the post-loop scan."
        bad=1
    fi
    if ! grep -q "b467 wrap:" "$dump"; then
        echo "!! $img does NOT carry the wrap banner -- the wrap block did not"
        echo "   compile in, so the image is b439 renamed."
        bad=1
    fi
    # b467's own pre-registration, as text. This is the ONE pattern that ties
    # the image to this boot's prediction rather than to b465's: b465 predicted
    # 5196 then 7088, and an image carrying those numbers would run, print a
    # plausible log, and measure the wrong thing. The ring size is in the line
    # for the same reason -- it is read from A306_RB_CP_DWORDS, so a package
    # where the two constants disagree prints 8192 here and 13388 nowhere.
    if ! grep -q "Predicted pad 13388 then 15280" "$dump"; then
        echo "!! $img does NOT carry b467's prediction (13388 / 15280)."
        echo "   Either the package is stale or the ring constants disagree;"
        echo "   either way the pads this boot measures are not the ones it"
        echo "   pre-registered."
        bad=1
    fi
    # b467's own line. The format, not a value: the value is the measurement,
    # and grepping the image for a timing would be grepping for a conclusion.
    # The five parts. Without them the boot cannot say which of them the
    # thousands of microseconds are, and naming it is the whole point.
    if ! grep -q "b467 parts %u: flush %u idle %u me %u wptr %u poll %u" "$dump"; then
        echo "!! $img does NOT carry the five-part breakdown -- the wrap would"
        echo "   be timed as one number again and the cost would stay"
        echo "   unnamed."
        bad=1
    fi
    if ! grep -q "b467 wrap %u: wptr %u pad %u rptr %u took %u us hdr %08x" "$dump"; then
        echo "!! $img does not print the wrap's cost and its pad header --"
        echo "   b457 lost exactly this number when the CP died at the first"
        echo "   pad, and without it a fatal pad costs a boot and says nothing."
        bad=1
    fi
    if ! grep -q "b467 WRAPPED" "$dump"; then
        echo "!! $img is missing the positive wrap verdict."
        bad=1
    fi
    if ! grep -q "b467 NO WRAP" "$dump"; then
        echo "!! $img is missing the RPTR-monotonic verdict -- a wrap that was"
        echo "   refused could not be told from one that never ran."
        bad=1
    fi
    if ! grep -q "b467 STALE" "$dump"; then
        echo "!! $img is missing the stale-walk verdict -- the b316 failure"
        echo "   mode would have no name in the log."
        bad=1
    fi
    if ! grep -q "b467 after4:" "$dump"; then
        echo "!! $img is missing the post-wrap scan."
        bad=1
    fi
    if ! grep -q "b467 rate anim" "$dump"; then
        echo "!! $img is missing the animation rate line -- the timing did"
        echo "   not compile in, so this boot measures nothing."
        bad=1
    fi
    if ! grep -q "b467 rate wrap" "$dump"; then
        echo "!! $img is missing the wrap rate line -- lap 2's cost cannot be"
        echo "   compared with lap 1's."
        bad=1
    fi
    if ! grep -q "b467 primitives" "$dump"; then
        echo "!! $img is missing the primitives line -- this boot would"
        echo "   measure the pixels again and learn nothing about the 2 ms."
        bad=1
    fi
    if ! grep -q "b467 fill" "$dump"; then
        echo "!! $img is missing the fill lines -- the fill block did not"
        echo "   compile in, so this boot measures only what b446 did."
        bad=1
    fi
    if ! grep -q "b467 CLIPPED" "$dump"; then
        echo "!! $img is missing the CLIPPED verdict."
        bad=1
    fi
    if ! grep -q "b467 IGNORED" "$dump"; then
        echo "!! $img is missing the IGNORED verdict -- a scissor that does"
        echo "   not clip could not be told from one that never ran."
        bad=1
    fi
    if ! grep -q "b467 ELSEWHERE" "$dump"; then
        echo "!! $img is missing the ELSEWHERE verdict -- a clip that landed"
        echo "   in the wrong place would have no name."
        bad=1
    fi
    if ! grep -q "b467 cp:" "$dump"; then
        echo "!! $img is missing the CP register line -- the wptr_delay"
        echo "   reading that answers the race question did not compile in,"
        echo "   so this boot would repeat b449 and settle nothing."
        bad=1
    fi
    if ! grep -q "b467 walk:" "$dump"; then
        echo "!! $img is missing the WALKER verdict -- the wedge instrument"
        echo "   did not compile in, so a hang would cost a boot and say"
        echo "   nothing again."
        bad=1
    fi
    if ! grep -q "b467 pk%u off" "$dump"; then
        echo "!! $img is missing the per-packet lines -- the walker would"
        echo "   print a verdict with no boundaries to back it."
        bad=1
    fi
    if ! grep -q "b467 revive 1:" "$dump"; then
        echo "!! $img is missing revive stage 1 -- a wedge could not be"
        echo "   told from an unrecoverable wedge."
        bad=1
    fi
    if ! grep -q "b467 revive 2:" "$dump"; then
        echo "!! $img is missing revive stage 2 -- the halt/unhalt retry"
        echo "   did not compile in."
        bad=1
    fi
    if ! grep -q "TRUNCATED at offset %u before rptr" "$dump"; then
        echo "!! $img is missing the TRUNCATED verdict -- a capped walk would"
        echo "   print INSIDE A PACKET and be read as a fetch fault."
        bad=1
    fi
    if ! grep -q "b467 fill 3" "$dump"; then
        echo "!! $img is missing the third fill -- without it this boot has"
        echo "   two points again and cannot separate a fixed cost from a"
        echo "   poll artifact."
        bad=1
    fi
    if ! grep -q "b467 fit:" "$dump"; then
        echo "!! $img is missing the fit line -- the slope and intercept the"
        echo "   boot exists to produce."
        bad=1
    fi
    if ! grep -q "b467 SUSTAINED" "$dump"; then
        echo "!! $img is missing the SUSTAINED verdict -- the compositor block"
        echo "   did not compile in, or the loop change did not."
        bad=1
    fi
    # b467's own two lines. The loop banner carries the arena layout as text,
    # so an image whose allocation and whose base disagree is refused here
    # rather than producing a plausible log about the wrong memory.
    if ! grep -q "b467 loop: background once" "$dump"; then
        echo "!! $img does NOT carry the sustained-loop banner -- the frame"
        echo "   count, the arena base and the quad count are unstated, so a"
        echo "   run of four frames would read like a run of forty-eight."
        bad=1
    fi
    if ! grep -q "b467 sustain: %u frames in %u us, %u fps held" "$dump"; then
        echo "!! $img does NOT carry the sustained rate line -- the one number"
        echo "   this boot exists to produce did not compile in."
        bad=1
    fi
    if ! grep -q "b467 TRAILED" "$dump"; then
        echo "!! $img is missing TRAILED -- the failure this boot was built to"
        echo "   name would have no name, and a trail makes the frame time go"
        echo "   DOWN, so it reads as success."
        bad=1
    fi
    if ! grep -q "b467 SMEARED" "$dump"; then
        echo "!! $img is missing SMEARED -- an erase that failed would have"
        echo "   no name."
        bad=1
    fi
    if ! grep -q "b467 SPILLED" "$dump"; then
        echo "!! $img is missing SPILLED -- white outside the rectangle would"
        echo "   have no name."
        bad=1
    fi
    if ! grep -q "b467 background:" "$dump"; then
        echo "!! $img is missing the background line -- the once-only fill"
        echo "   did not compile in."
        bad=1
    fi
    if ! grep -q "b467 rate: " "$dump"; then
        echo "!! $img is missing the frame rate line -- the number this boot"
        echo "   exists to produce."
        bad=1
    fi
    if ! grep -q "b467 room:" "$dump"; then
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
    if ! grep -q "b467 rect: no room" "$dump"; then
        echo "!! $img is missing the named refusal -- a rectangle that never"
        echo "   ran would look like one that drew nothing."
        bad=1
    fi
    if ! grep -q "b467 NOT LONG ENOUGH" "$dump"; then
        echo "!! $img is missing NOT LONG ENOUGH -- a run that never wrapped"
        echo "   could not be told from one that wrapped and did not say so."
        bad=1
    fi
    if ! grep -q "b467 frame %u block %u" "$dump"; then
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

if ! preflight out/b467-b1.img; then
    echo "!! preflight failed -- not flashing a known-wrong image"; exit 2
fi
echo "    preflight: op2_gpu=6143, op2_maxboot=300, b467 banner, bar geometry,"
echo "    probes, the sub-2 prediction and both verdicts, the loop banner, the"
echo "    animation banner and its verdicts, the wrap banner and its timed"
echo "    per-lap line, all three wrap verdicts, the compositor, the pad header"

echo "=== waiting for fastboot (up to ${WAIT_SECS:-900}s) ==="
if ! wait_fastboot "${WAIT_SECS:-900}"; then
    echo "!! no fastboot after ${WAIT_SECS:-900}s -- nothing flashed, nothing captured"
    exit 2
fi
echo "    fastboot is up"

echo "=== boot 1: flash b467, live capture ${LIVE_SECS}s ==="
if ! flash_boot out/b467-b1.img; then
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
