# b473: THE DRAIN GOES BACK. The two wins stay, and the batch number finally means
# something.
#
# b472 asked for the drain on the last stream only. The batch drew NOTHING -- 0 of
# 3,960 block pixels -- and every submission after it, including the ladder's single
# draws which never changed, timed out at 306 ms with 0 fragments. So the drain is
# not optional overhead: it is what makes a stream's own state apply to its own draw
# and what lets the pipe reach idle again.
#
# Two readings survive and b472 could not separate them, because every pixel check
# counts WHITE only: (a) stream i+1's state applies to stream i's in-flight draw,
# since each stream re-uploads the whole state; (b) the CP desyncs on the batch's
# WPTR. (a) is the one the reference supports from the other side -- an IB in
# OP2GPU.cpp holds many draws that SHARE ONE STATE GROUP, where this batch uploads
# state six times. The reference's shape and this batch's shape are not the same
# experiment.
#
# So this boot is not a retry. It restores the drain and keeps the two changes that
# are independently justified:
#
#   the fence cursor   a bug fix, established by arithmetic: b471's base advanced 8 a
#                      frame while a batch of n consumes 4n, so frames overlapped and
#                      the poll found the previous frame's value. UNPROVEN -- b472's
#                      fragBad went 18 -> 36 only because the batch never completed.
#   the reservation    768 -> 256 dwords a rectangle, CONFIRMED in b472: predicted
#                      first wrap ~14,500 with a pad of ~1,700, measured 14,687 / 1,697.
#
# PRE-REGISTERED
#
#   frag        0 of 48 frames did not total 7920 fragments. This is the first boot
#               where the fence fix can be tested at all: the batch completes, so the
#               counter is read after a fence that waited for the pipe. 18 -> 0 is the
#               whole claim, and 18 again means the fence was never the problem.
#   batch       850-1,100 us a batch. Six drains plus ONE submission. b470's six
#               submissions cost 6 x 144 = 864 with six round trips; this has one
#               round trip and six drains, so it should land near the same place --
#               and unlike b471's 51 us this number is now bounded below by the work.
#   raw         ~1,500-1,560 us, ~640-665 fps. b471's frame, restored. Below 1,450
#               with the drains back would mean the frame timer is absorbing work it
#               should not, which is a finding about the timer.
#   room        first wrap ~14,500, pad ~1,700, last took ~500 us. Confirmed in b472;
#               it must not move, and if it does the reservation is not what did it.
#   pixels      back to 48 of 48 clean, 0 trails, 138 overlapping, 6 teleport of 144,
#               compose 3960 of 3960, band exact, first slots empty. The regression
#               must be fully gone, not partly -- a partly-restored frame is a second
#               bug wearing the first one's clothes.
#   earlier     ALL TWELVE, TWO DRAWS, MOTION, CLIPPED, WRAPPED, fills all unchanged.
#
#   SUSTAINED   clean, 0 trails, both damage cases exercised.
#   FRAMES      fences short of 4/4. With the drain back this can only be a real
#   FAILED      failure, not the b472 state.
#   NOT LONG    0 wraps.
#   WEDGED      a wedge.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b473}"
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
    echo "    (device left as-is; b473 submits twice, so a wedge is possible)"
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

SHOW='b473 ALL TWELVE\|b473 vb\|b473 geom64\|b473 geompan\|b473 before:\|b473 after:\|b473 later:\|b473 probes:\|b473 panel draw\|b473 extended wait\|b473 fences\|b473 samples\|b473 NO VERDICT\|b473 NOTHING DREW\|b473 ALL TWELVE SOLID\|b473 ELSEWHERE\|will not map\|b473 sub2\|b473 after2:\|b473 probes bar1\|b473 TWO DRAWS\|b473 FENCES BUT NO PIXELS\|b473 SECOND WEDGED\|b473 PARTIAL\|b473 anim:\|b473 frame\|b473 after3:\|b473 MOTION\|b473 TRAIL\|b473 STALLED\|b473 wrap:\|b473 wrap \|b473 parts\|b473 scissor\|b473 fill\|b473 fit\|b473 CLIPPED\|b473 compose:\|b473 room:\|b473 rect:\|b473 background:\|b473 rate: \|b473 raw: \|b473 cost: \|b473 cadence: \|b473 damage: \|b473 ladder \|b473 submit: \|b473 batch: \|b473 loop:\|b473 sustain:\|b473 SUSTAINED\|b473 TRAILED\|b473 NOT LONG ENOUGH\|b473 SMEARED\|b473 SPILLED\|b473 FRAMES FAILED\|b473 NO BACKGROUND\|b473 cp:\|b473 walk:\|b473 pk\|b473 revive\|b473 IGNORED\|b473 primitives\|b473 rate anim\|b473 rate wrap\|b473 after4:\|b473 WRAPPED\|b473 NO WRAP\|b473 STALE\|VFD_INDEX_MAX\|C3D: groups\|C3D: stopped\|C3D: rewind'

preflight() {
    local img="$1" bad=0 dump=/tmp/b473-preflight.strings

    strings -a "$img" > "$dump" 2>/dev/null
    if [[ ! -s "$dump" ]]; then
        echo "!! could not read $img"; return 1
    fi

    if ! grep -q "op2_gpu=6143" "$dump"; then
        echo "!! $img does NOT carry op2_gpu=6143."
        echo "   Stage 2e (drawSysmem) only runs in the wide-draw configuration."
        bad=1
    fi
    # b473's whole reason for existing: the rewind's before/after. Without it
    # the boot cannot say whether the CP ever saw RPTR=0, and the 16,416 is
    # unattributable.
    if ! grep -q "C3D: rewind %u -> %u, cntl 0x%08x, wptr %u" "$dump"; then
        echo "!! $img does NOT print the C3D rewind pair -- the one number"
        echo "   this boot exists to produce did not compile in."
        bad=1
    fi
    if ! grep -q "b473 ALL TWELVE" "$dump"; then
        echo "!! $img does NOT carry the b473 banner -- stale package."
        echo "   mkimages.sh repackages; it does not compile."
        bad=1
    fi
    if ! grep -q "b473 geom64" "$dump"; then
        echo "!! $img carries the banner but NOT the geometry control line --"
        echo "   the indirection did not compile in, so the 64x64 path is not"
        echo "   proved unchanged and no reading below is comparable."
        bad=1
    fi
    if ! grep -q "b473 ALL TWELVE SOLID" "$dump"; then
        echo "!! $img is missing the positive verdict -- the box check did"
        echo "   not compile in."
        bad=1
    fi
    if ! grep -q "b473 ELEVEN AND A RING" "$dump"; then
        echo "!! $img is missing the negative verdict -- a boot that left the"
        echo "   vertex at dw 0 could not be told from one whose verdict"
        echo "   never printed."
        bad=1
    fi
    if ! grep -q "b473 vb" "$dump"; then
        echo "!! $img is missing the vertex-page line -- the buffer this boot"
        echo "   fetches from never compiled in, so nothing below is a test of"
        echo "   the fetch."
        bad=1
    fi
    if ! grep -q "b473 probes:" "$dump"; then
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
    if ! grep -q "b473 after:" "$dump"; then
        echo "!! $img is missing the bounding-box line -- the scan that makes"
        echo "   'where' answerable did not compile in."
        bad=1
    fi
    if ! grep -q "b473 sub2 predicted" "$dump"; then
        echo "!! $img does NOT carry the sub-2 prediction line -- the second"
        echo "   submission did not compile in, so the image is b433 with a new"
        echo "   name and this boot would re-answer a settled question."
        bad=1
    fi
    if ! grep -q "b473 TWO DRAWS" "$dump"; then
        echo "!! $img is missing the positive verdict for the second draw."
        bad=1
    fi
    if ! grep -q "b473 SECOND WEDGED" "$dump"; then
        echo "!! $img is missing the negative verdict -- a second submission"
        echo "   that hangs could not be told from one that never ran."
        bad=1
    fi
    if ! grep -q "b473 after2:" "$dump"; then
        echo "!! $img is missing the second scan line -- the measurement the"
        echo "   second submission exists to produce."
        bad=1
    fi
    if ! grep -q "b473 anim:" "$dump"; then
        echo "!! $img does NOT carry the animation banner -- the loop did not"
        echo "   compile in, so the image is b438 renamed."
        bad=1
    fi
    if ! grep -q "b473 MOTION" "$dump"; then
        echo "!! $img is missing the positive verdict for the animation."
        bad=1
    fi
    if ! grep -q "b473 TRAIL" "$dump"; then
        echo "!! $img is missing the trail verdict -- an erase that failed"
        echo "   inside the loop could not be told from one that worked."
        bad=1
    fi
    if ! grep -q "b473 after3:" "$dump"; then
        echo "!! $img is missing the post-loop scan."
        bad=1
    fi
    if ! grep -q "b473 wrap:" "$dump"; then
        echo "!! $img does NOT carry the wrap banner -- the wrap block did not"
        echo "   compile in, so the image is b439 renamed."
        bad=1
    fi
    # b473's own pre-registration, as text. This is the ONE pattern that ties
    # the image to this boot's prediction rather than to b465's: b465 predicted
    # 5196 then 7088, and an image carrying those numbers would run, print a
    # plausible log, and measure the wrong thing. The ring size is in the line
    # for the same reason -- it is read from A306_RB_CP_DWORDS, so a package
    # where the two constants disagree prints 8192 here and 13388 nowhere.
    if ! grep -q "Predicted pad 13388 then 15280" "$dump"; then
        echo "!! $img does NOT carry b473's prediction (13388 / 15280)."
        echo "   Either the package is stale or the ring constants disagree;"
        echo "   either way the pads this boot measures are not the ones it"
        echo "   pre-registered."
        bad=1
    fi
    # b473's own line. The format, not a value: the value is the measurement,
    # and grepping the image for a timing would be grepping for a conclusion.
    # The five parts. Without them the boot cannot say which of them the
    # thousands of microseconds are, and naming it is the whole point.
    if ! grep -q "b473 parts %u: flush %u idle %u me %u wptr %u poll %u" "$dump"; then
        echo "!! $img does NOT carry the five-part breakdown -- the wrap would"
        echo "   be timed as one number again and the cost would stay"
        echo "   unnamed."
        bad=1
    fi
    if ! grep -q "b473 wrap %u: wptr %u pad %u rptr %u took %u us hdr %08x" "$dump"; then
        echo "!! $img does not print the wrap's cost and its pad header --"
        echo "   b457 lost exactly this number when the CP died at the first"
        echo "   pad, and without it a fatal pad costs a boot and says nothing."
        bad=1
    fi
    if ! grep -q "b473 WRAPPED" "$dump"; then
        echo "!! $img is missing the positive wrap verdict."
        bad=1
    fi
    if ! grep -q "b473 NO WRAP" "$dump"; then
        echo "!! $img is missing the RPTR-monotonic verdict -- a wrap that was"
        echo "   refused could not be told from one that never ran."
        bad=1
    fi
    if ! grep -q "b473 STALE" "$dump"; then
        echo "!! $img is missing the stale-walk verdict -- the b316 failure"
        echo "   mode would have no name in the log."
        bad=1
    fi
    if ! grep -q "b473 after4:" "$dump"; then
        echo "!! $img is missing the post-wrap scan."
        bad=1
    fi
    if ! grep -q "b473 rate anim" "$dump"; then
        echo "!! $img is missing the animation rate line -- the timing did"
        echo "   not compile in, so this boot measures nothing."
        bad=1
    fi
    if ! grep -q "b473 rate wrap" "$dump"; then
        echo "!! $img is missing the wrap rate line -- lap 2's cost cannot be"
        echo "   compared with lap 1's."
        bad=1
    fi
    if ! grep -q "b473 primitives" "$dump"; then
        echo "!! $img is missing the primitives line -- this boot would"
        echo "   measure the pixels again and learn nothing about the 2 ms."
        bad=1
    fi
    if ! grep -q "b473 fill" "$dump"; then
        echo "!! $img is missing the fill lines -- the fill block did not"
        echo "   compile in, so this boot measures only what b446 did."
        bad=1
    fi
    if ! grep -q "b473 CLIPPED" "$dump"; then
        echo "!! $img is missing the CLIPPED verdict."
        bad=1
    fi
    if ! grep -q "b473 IGNORED" "$dump"; then
        echo "!! $img is missing the IGNORED verdict -- a scissor that does"
        echo "   not clip could not be told from one that never ran."
        bad=1
    fi
    if ! grep -q "b473 ELSEWHERE" "$dump"; then
        echo "!! $img is missing the ELSEWHERE verdict -- a clip that landed"
        echo "   in the wrong place would have no name."
        bad=1
    fi
    if ! grep -q "b473 cp:" "$dump"; then
        echo "!! $img is missing the CP register line -- the wptr_delay"
        echo "   reading that answers the race question did not compile in,"
        echo "   so this boot would repeat b449 and settle nothing."
        bad=1
    fi
    if ! grep -q "b473 walk:" "$dump"; then
        echo "!! $img is missing the WALKER verdict -- the wedge instrument"
        echo "   did not compile in, so a hang would cost a boot and say"
        echo "   nothing again."
        bad=1
    fi
    if ! grep -q "b473 pk%u off" "$dump"; then
        echo "!! $img is missing the per-packet lines -- the walker would"
        echo "   print a verdict with no boundaries to back it."
        bad=1
    fi
    if ! grep -q "b473 revive 1:" "$dump"; then
        echo "!! $img is missing revive stage 1 -- a wedge could not be"
        echo "   told from an unrecoverable wedge."
        bad=1
    fi
    if ! grep -q "b473 revive 2:" "$dump"; then
        echo "!! $img is missing revive stage 2 -- the halt/unhalt retry"
        echo "   did not compile in."
        bad=1
    fi
    if ! grep -q "TRUNCATED at offset %u before rptr" "$dump"; then
        echo "!! $img is missing the TRUNCATED verdict -- a capped walk would"
        echo "   print INSIDE A PACKET and be read as a fetch fault."
        bad=1
    fi
    if ! grep -q "b473 fill 3" "$dump"; then
        echo "!! $img is missing the third fill -- without it this boot has"
        echo "   two points again and cannot separate a fixed cost from a"
        echo "   poll artifact."
        bad=1
    fi
    if ! grep -q "b473 fit:" "$dump"; then
        echo "!! $img is missing the fit line -- the slope and intercept the"
        echo "   boot exists to produce."
        bad=1
    fi
    if ! grep -q "b473 SUSTAINED" "$dump"; then
        echo "!! $img is missing the SUSTAINED verdict -- the compositor block"
        echo "   did not compile in, or the loop change did not."
        bad=1
    fi
    # b473's own two lines. The loop banner carries the arena layout as text,
    # so an image whose allocation and whose base disagree is refused here
    # rather than producing a plausible log about the wrong memory.
    if ! grep -q "b473 loop: background once" "$dump"; then
        echo "!! $img does NOT carry the sustained-loop banner -- the frame"
        echo "   count, the arena base and the quad count are unstated, so a"
        echo "   run of four frames would read like a run of forty-eight."
        bad=1
    fi
    if ! grep -q "b473 sustain: %u frames in %u us, %u fps held" "$dump"; then
        echo "!! $img does NOT carry the sustained rate line -- the one number"
        echo "   this boot exists to produce did not compile in."
        bad=1
    fi
    # b473's own two lines, and they are the boot. `raw` is the loop timed with
    # the counts removed and `cost` is the difference measured inside one loop;
    # without them the image is b467 renamed and would re-derive the number it
    # was built to check.
    if ! grep -q "b473 raw: %u of %u frames uncounted" "$dump"; then
        echo "!! $img does NOT carry the uncounted-frame line -- the loop was"
        echo "   not timed with the instrument removed, so this boot would"
        echo "   repeat b467 and answer nothing."
        bad=1
    fi
    if ! grep -q "b473 cost: %u counted frames paid %u us more" "$dump"; then
        echo "!! $img does NOT carry the instrument-cost line -- the whole"
        echo "   difference this boot exists to measure is unobservable."
        bad=1
    fi
    if ! grep -q "b473 cadence: panel counts on 1 frame in %u" "$dump"; then
        echo "!! $img does NOT say how often the panel is counted -- the"
        echo "   sample rate is then unstated and '0 trails' would have no"
        echo "   denominator, which is the b440 WRAPPED mistake. (b468 put"
        echo "   this on the loop banner and the banner was cut mid-word.)"
        bad=1
    fi
    # b473's own two lines. `damage:` is the denominator for the verdict -- the
    # case counts -- and UNEXERCISED is the verdict that refuses to pass when a
    # case never ran. Without them a green run would say nothing about the
    # overlap this boot exists to test.
    if ! grep -q "b473 damage: %u disjoint, %u overlapping, %u teleport" "$dump"; then
        echo "!! $img does NOT carry the damage-case line -- the verdict would"
        echo "   have no way to say which moves it actually tested."
        bad=1
    fi
    # b473's own two lines: the four ladder points and the slope they fit.
    # Without them the image is b469 renamed and would re-measure the frame
    # instead of isolating the submission.
    # b473's own line, and its format changed: it now names the number of
    # BATCHES and prints the fence base and the poll target. Grepping for the
    # old wording is the b440 mistake -- a pattern that can never match says
    # "missing" about a line that is there.
    if ! grep -q "b473 batch: %u batches in %u frames" "$dump"; then
        echo "!! $img does NOT carry the batching line -- the one claim this"
        echo "   boot exists to make did not compile in."
        bad=1
    fi
    # b473's instrument check. `fragBad` going to zero is what proves the
    # fence was stale in b471; without this line the boot cannot separate
    # "the drain saved nothing" from "the instrument is still lying".
    if ! grep -q "b473 drain: %u us a batch against a %u us floor" "$dump"; then
        echo "!! $img does NOT carry the drain line -- the batch number would"
        echo "   be unverifiable, which is exactly b471's failure."
        bad=1
    fi
    if ! grep -q "THE FENCE IS STILL STALE" "$dump"; then
        echo "!! $img is missing the stale-fence verdict -- a batch that did"
        echo "   not wait for the pipe would read as a fast one."
        bad=1
    fi
    # b473: the reservation is 256 a rectangle, and a stream that outgrew it
    # must refuse rather than write into the ring.
    if ! grep -q "b473 batch: %u dwords for %u" "$dump"; then
        echo "!! $img is missing the overflow refusal -- a stream longer than"
        echo "   the new 256-dword reservation would be submitted over someone"
        echo "   else's bytes."
        bad=1
    fi
    if ! grep -q "then ONE submission a frame of %u rectangles" "$dump"; then
        echo "!! $img's loop banner still promises several submissions a"
        echo "   frame -- the batch path did not compile in and this boot"
        echo "   would re-run b470."
        bad=1
    fi
    if ! grep -q "b473 ladder %u: %u submissions, %u fragments, %u us, %u wraps" "$dump"; then
        echo "!! $img does NOT carry the submission ladder -- the one"
        echo "   measurement this boot exists to produce did not compile in."
        bad=1
    fi
    if ! grep -q "b473 submit: %u us per submission" "$dump"; then
        echo "!! $img does NOT carry the slope line -- the ladder would print"
        echo "   four numbers with nothing that fits them."
        bad=1
    fi
    if ! grep -q "b473 UNEXERCISED" "$dump"; then
        echo "!! $img is missing UNEXERCISED -- a run where every move was"
        echo "   disjoint would pass as SUSTAINED and test nothing."
        bad=1
    fi
    if ! grep -q "b473 TRAILED" "$dump"; then
        echo "!! $img is missing TRAILED -- the failure this boot was built to"
        echo "   name would have no name, and a trail makes the frame time go"
        echo "   DOWN, so it reads as success."
        bad=1
    fi
    if ! grep -q "b473 SMEARED" "$dump"; then
        echo "!! $img is missing SMEARED -- an erase that failed would have"
        echo "   no name."
        bad=1
    fi
    if ! grep -q "b473 SPILLED" "$dump"; then
        echo "!! $img is missing SPILLED -- white outside the rectangle would"
        echo "   have no name."
        bad=1
    fi
    if ! grep -q "b473 background:" "$dump"; then
        echo "!! $img is missing the background line -- the once-only fill"
        echo "   did not compile in."
        bad=1
    fi
    if ! grep -q "b473 rate: " "$dump"; then
        echo "!! $img is missing the frame rate line -- the number this boot"
        echo "   exists to produce."
        bad=1
    fi
    if ! grep -q "b473 room:" "$dump"; then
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
    if ! grep -q "b473 rect: no room" "$dump"; then
        echo "!! $img is missing the named refusal -- a rectangle that never"
        echo "   ran would look like one that drew nothing."
        bad=1
    fi
    if ! grep -q "b473 NOT LONG ENOUGH" "$dump"; then
        echo "!! $img is missing NOT LONG ENOUGH -- a run that never wrapped"
        echo "   could not be told from one that wrapped and did not say so."
        bad=1
    fi
    if ! grep -q "b473 frame %u block %u" "$dump"; then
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

if ! preflight out/b473-b1.img; then
    echo "!! preflight failed -- not flashing a known-wrong image"; exit 2
fi
echo "    preflight: op2_gpu=6143, op2_maxboot=300, b473 banner, bar geometry,"
echo "    probes, the sub-2 prediction and both verdicts, the loop banner, the"
echo "    animation banner and its verdicts, the wrap banner and its timed"
echo "    per-lap line, all three wrap verdicts, the compositor, the pad header,"
echo "    the uncounted-frame line, the instrument-cost line, the sample cadence,"
echo "    the damage-case line, the UNEXERCISED verdict, the submission ladder,"
echo "    the slope it fits, the batching line with its fence base, the drain"
echo "    floor and the stale-fence verdict"

echo "=== waiting for fastboot (up to ${WAIT_SECS:-900}s) ==="
if ! wait_fastboot "${WAIT_SECS:-900}"; then
    echo "!! no fastboot after ${WAIT_SECS:-900}s -- nothing flashed, nothing captured"
    exit 2
fi
echo "    fastboot is up"

echo "=== boot 1: flash b473, live capture ${LIVE_SECS}s ==="
if ! flash_boot out/b473-b1.img; then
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
