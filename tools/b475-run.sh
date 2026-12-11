# b475: PRESENT SOMETHING. The panel has shown the boot logo on every boot of this
# project, and b474 finally measured why.
#
# b474 was an instrument and wrote no register. What it read, from one boot:
#
#   OP2 FB SW: swap=2 begin=2 end_ok=2 bad=0 desc=0 wait=2 wait_to=1 nsent=1830
#   OP2 FB: b474 swap 1 layers mask 0x80000007 id44=2 id48=0 id4c=0 id54=0 id58=1242 id5c=2208
#   OP2 FB: b474 L0 en=1 id 2 1242x2208 bpr 5120 nz~456 bbox x 528..712 y 936..1160
#   OP2 FB: b474 pipes rgb0=1 vig0=1 dma0=1 active=RGB0 scaler=0 flush=0x8
#
# Three corrections, and the first one is the whole display problem:
#
#   NOTHING IS SUBMITTED.  Userland called SwapBegin twice and SwapEnd twice, in a
#   boot that reaches SpringBoard, launches Settings and delivers 1830 vsync
#   notifications. b439 -- the oldest full log still on disk -- reads the same two.
#   present() runs only when a swap arrives, so the GPU-less "show the fullest
#   client surface" policy in present() has never executed once. The 456-pixel
#   logo in that L0 line is what the panel has been showing: the ProgressUI boot
#   splash, frozen, from second two.
#
#   mask 0x80000007 IS NOT THREE LAYERS.  0x54/0x58/0x5c read 0, 1242, 2208 -- the
#   layer-0 source rect (sx, sy, w, h), exactly as the comment at the top of the
#   file says. So present()'s `get32(rec, 0x54 + 4*l)` fallback reads a WIDTH and a
#   HEIGHT as surface ids for layers 1 and 2; it does not fire only because layer 0
#   resolves first. There was never a second surface to compose, and the earlier
#   reading that three layers arrive was wrong.
#
#   RGB0 is the only pipe, and it has no scaler.  VIG0, which does, is idle with
#   SRC0 = 0. The zero-copy downscale is not off by default, it is unreachable --
#   and irrelevant while nothing is submitted.
#
# So b475 changes exactly one thing: every 10 s, if no swap has arrived for 5 s, run
# the client-surface scan and present what it finds. The 5 s floor is far above any
# frame interval this device can run, so a real swap is never pre-empted.
#
# PRE-REGISTERED
#
#   census      `b475 census id ...` for every full-screen surface that exists, with
#               its content count. Surface 2 with nz~456 is the logo and will be
#               there. The question is whether a SECOND surface has thousands of
#               pixels in it: that would be a UI that exists in memory and has never
#               reached the glass.
#   scan        `b475 no swap for N s -- scan shows S, was P` from about 15 s, then
#               every 10 s. presents goes past 2 for the first time in this port.
#   pixels      if the scan shows a different surface, `now showing surface N` and
#               the panel change with it. If it shows 2 every time, nothing on this
#               device has more content than the boot logo and the renderer, not the
#               display, is the blocker.
#   gpu         the whole b474 GPU control, unchanged -- this boot touches no GPU
#               code, so ALL TWELVE, TWO DRAWS, the fills and the compositor must
#               read exactly as they did.
#
#   UI EXISTS   a surface over nz~1000: the UI was in memory all along and the
#               driver never showed it. That is the display bug, found.
#   ONLY LOGO   nothing rasterises: the blocker is the renderer, and no amount of
#               display work reaches it.
#   NO SCAN     the synthetic present never fired -- fClientUI off or the timer
#               never reached its tick, which the TL lines would show.
#   PANIC       b474's boot ended in a kernel data abort inside the send-ring
#               printer (after `dst wq=0x0 implausible port 0x0`), 70 s past where
#               b473's capture stopped, so whether it is new is unknown. If it
#               recurs here it is a real late-boot failure and not an instrument's.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b475}"
LIVE_SECS="${2:-30}"
RING_SECS="${3:-140}"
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
    echo "    (device left as-is; b475 submits twice, so a wedge is possible)"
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

SHOW='b475 ALL TWELVE\|b475 vb\|b475 geom64\|b475 geompan\|b475 before:\|b475 after:\|b475 later:\|b475 probes:\|b475 panel draw\|b475 extended wait\|b475 fences\|b475 samples\|b475 NO VERDICT\|b475 NOTHING DREW\|b475 ALL TWELVE SOLID\|b475 ELSEWHERE\|will not map\|b475 sub2\|b475 after2:\|b475 probes bar1\|b475 TWO DRAWS\|b475 FENCES BUT NO PIXELS\|b475 SECOND WEDGED\|b475 PARTIAL\|b475 anim:\|b475 frame\|b475 after3:\|b475 MOTION\|b475 TRAIL\|b475 STALLED\|b475 wrap:\|b475 wrap \|b475 parts\|b475 scissor\|b475 fill\|b475 fit\|b475 CLIPPED\|b475 compose:\|b475 room:\|b475 rect:\|b475 background:\|b475 rate: \|b475 raw: \|b475 cost: \|b475 cadence: \|b475 damage: \|b475 ladder \|b475 submit: \|b475 batch: \|b475 loop:\|b475 sustain:\|b475 SUSTAINED\|b475 TRAILED\|b475 NOT LONG ENOUGH\|b475 SMEARED\|b475 SPILLED\|b475 FRAMES FAILED\|b475 NO BACKGROUND\|b475 cp:\|b475 walk:\|b475 pk\|b475 revive\|b475 IGNORED\|b475 primitives\|b475 rate anim\|b475 rate wrap\|b475 after4:\|b475 WRAPPED\|b475 NO WRAP\|b475 STALE\|VFD_INDEX_MAX\|C3D: groups\|C3D: stopped\|C3D: rewind\|b475 mdp \|b475 pipes rgb0\|b475 rgb0 +\|b475 vig0 +\|b475 dma0 +\|b475 ctl0 +\|b475 lm0 +\|b475 pp0 +\|b475 swap \|b475 L%u\|b475 rec +\|b475 record swap\|b475 hwscale refused\|b475 census id\|b475 no swap for\|msm8916 pipe\|msm8916 active pipe\|msm8916 scanout ON\|OP2 FB: swap \|OP2 FB: present #\|now showing\|DISPLAY SWITCHED\|HAND-OFF\|userland content bbox\|preserving display\|HALF-BLACK\|AppleCLCD 480x854\|double buffering'

preflight() {
    local img="$1" bad=0 dump=/tmp/b475-preflight.strings

    strings -a "$img" > "$dump" 2>/dev/null
    if [[ ! -s "$dump" ]]; then
        echo "!! could not read $img"; return 1
    fi

    if ! grep -q "op2_gpu=6143" "$dump"; then
        echo "!! $img does NOT carry op2_gpu=6143."
        echo "   Stage 2e (drawSysmem) only runs in the wide-draw configuration."
        bad=1
    fi
    # b475's whole reason for existing: the rewind's before/after. Without it
    # the boot cannot say whether the CP ever saw RPTR=0, and the 16,416 is
    # unattributable.
    if ! grep -q "C3D: rewind %u -> %u, cntl 0x%08x, wptr %u" "$dump"; then
        echo "!! $img does NOT print the C3D rewind pair -- the one number"
        echo "   this boot exists to produce did not compile in."
        bad=1
    fi
    if ! grep -q "b475 ALL TWELVE" "$dump"; then
        echo "!! $img does NOT carry the b475 banner -- stale package."
        echo "   mkimages.sh repackages; it does not compile."
        bad=1
    fi
    if ! grep -q "b475 geom64" "$dump"; then
        echo "!! $img carries the banner but NOT the geometry control line --"
        echo "   the indirection did not compile in, so the 64x64 path is not"
        echo "   proved unchanged and no reading below is comparable."
        bad=1
    fi
    if ! grep -q "b475 ALL TWELVE SOLID" "$dump"; then
        echo "!! $img is missing the positive verdict -- the box check did"
        echo "   not compile in."
        bad=1
    fi
    if ! grep -q "b475 ELEVEN AND A RING" "$dump"; then
        echo "!! $img is missing the negative verdict -- a boot that left the"
        echo "   vertex at dw 0 could not be told from one whose verdict"
        echo "   never printed."
        bad=1
    fi
    if ! grep -q "b475 vb" "$dump"; then
        echo "!! $img is missing the vertex-page line -- the buffer this boot"
        echo "   fetches from never compiled in, so nothing below is a test of"
        echo "   the fetch."
        bad=1
    fi
    if ! grep -q "b475 probes:" "$dump"; then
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
    if ! grep -q "b475 after:" "$dump"; then
        echo "!! $img is missing the bounding-box line -- the scan that makes"
        echo "   'where' answerable did not compile in."
        bad=1
    fi
    if ! grep -q "b475 sub2 predicted" "$dump"; then
        echo "!! $img does NOT carry the sub-2 prediction line -- the second"
        echo "   submission did not compile in, so the image is b433 with a new"
        echo "   name and this boot would re-answer a settled question."
        bad=1
    fi
    if ! grep -q "b475 TWO DRAWS" "$dump"; then
        echo "!! $img is missing the positive verdict for the second draw."
        bad=1
    fi
    if ! grep -q "b475 SECOND WEDGED" "$dump"; then
        echo "!! $img is missing the negative verdict -- a second submission"
        echo "   that hangs could not be told from one that never ran."
        bad=1
    fi
    if ! grep -q "b475 after2:" "$dump"; then
        echo "!! $img is missing the second scan line -- the measurement the"
        echo "   second submission exists to produce."
        bad=1
    fi
    if ! grep -q "b475 anim:" "$dump"; then
        echo "!! $img does NOT carry the animation banner -- the loop did not"
        echo "   compile in, so the image is b438 renamed."
        bad=1
    fi
    if ! grep -q "b475 MOTION" "$dump"; then
        echo "!! $img is missing the positive verdict for the animation."
        bad=1
    fi
    if ! grep -q "b475 TRAIL" "$dump"; then
        echo "!! $img is missing the trail verdict -- an erase that failed"
        echo "   inside the loop could not be told from one that worked."
        bad=1
    fi
    if ! grep -q "b475 after3:" "$dump"; then
        echo "!! $img is missing the post-loop scan."
        bad=1
    fi
    if ! grep -q "b475 wrap:" "$dump"; then
        echo "!! $img does NOT carry the wrap banner -- the wrap block did not"
        echo "   compile in, so the image is b439 renamed."
        bad=1
    fi
    # b475's own pre-registration, as text. This is the ONE pattern that ties
    # the image to this boot's prediction rather than to b465's: b465 predicted
    # 5196 then 7088, and an image carrying those numbers would run, print a
    # plausible log, and measure the wrong thing. The ring size is in the line
    # for the same reason -- it is read from A306_RB_CP_DWORDS, so a package
    # where the two constants disagree prints 8192 here and 13388 nowhere.
    if ! grep -q "Predicted pad 13388 then 15280" "$dump"; then
        echo "!! $img does NOT carry b475's prediction (13388 / 15280)."
        echo "   Either the package is stale or the ring constants disagree;"
        echo "   either way the pads this boot measures are not the ones it"
        echo "   pre-registered."
        bad=1
    fi
    # b475's own line. The format, not a value: the value is the measurement,
    # and grepping the image for a timing would be grepping for a conclusion.
    # The five parts. Without them the boot cannot say which of them the
    # thousands of microseconds are, and naming it is the whole point.
    if ! grep -q "b475 parts %u: flush %u idle %u me %u wptr %u poll %u" "$dump"; then
        echo "!! $img does NOT carry the five-part breakdown -- the wrap would"
        echo "   be timed as one number again and the cost would stay"
        echo "   unnamed."
        bad=1
    fi
    if ! grep -q "b475 wrap %u: wptr %u pad %u rptr %u took %u us hdr %08x" "$dump"; then
        echo "!! $img does not print the wrap's cost and its pad header --"
        echo "   b457 lost exactly this number when the CP died at the first"
        echo "   pad, and without it a fatal pad costs a boot and says nothing."
        bad=1
    fi
    if ! grep -q "b475 WRAPPED" "$dump"; then
        echo "!! $img is missing the positive wrap verdict."
        bad=1
    fi
    if ! grep -q "b475 NO WRAP" "$dump"; then
        echo "!! $img is missing the RPTR-monotonic verdict -- a wrap that was"
        echo "   refused could not be told from one that never ran."
        bad=1
    fi
    if ! grep -q "b475 STALE" "$dump"; then
        echo "!! $img is missing the stale-walk verdict -- the b316 failure"
        echo "   mode would have no name in the log."
        bad=1
    fi
    if ! grep -q "b475 after4:" "$dump"; then
        echo "!! $img is missing the post-wrap scan."
        bad=1
    fi
    if ! grep -q "b475 rate anim" "$dump"; then
        echo "!! $img is missing the animation rate line -- the timing did"
        echo "   not compile in, so this boot measures nothing."
        bad=1
    fi
    if ! grep -q "b475 rate wrap" "$dump"; then
        echo "!! $img is missing the wrap rate line -- lap 2's cost cannot be"
        echo "   compared with lap 1's."
        bad=1
    fi
    if ! grep -q "b475 primitives" "$dump"; then
        echo "!! $img is missing the primitives line -- this boot would"
        echo "   measure the pixels again and learn nothing about the 2 ms."
        bad=1
    fi
    if ! grep -q "b475 fill" "$dump"; then
        echo "!! $img is missing the fill lines -- the fill block did not"
        echo "   compile in, so this boot measures only what b446 did."
        bad=1
    fi
    if ! grep -q "b475 CLIPPED" "$dump"; then
        echo "!! $img is missing the CLIPPED verdict."
        bad=1
    fi
    if ! grep -q "b475 IGNORED" "$dump"; then
        echo "!! $img is missing the IGNORED verdict -- a scissor that does"
        echo "   not clip could not be told from one that never ran."
        bad=1
    fi
    if ! grep -q "b475 ELSEWHERE" "$dump"; then
        echo "!! $img is missing the ELSEWHERE verdict -- a clip that landed"
        echo "   in the wrong place would have no name."
        bad=1
    fi
    if ! grep -q "b475 cp:" "$dump"; then
        echo "!! $img is missing the CP register line -- the wptr_delay"
        echo "   reading that answers the race question did not compile in,"
        echo "   so this boot would repeat b449 and settle nothing."
        bad=1
    fi
    if ! grep -q "b475 walk:" "$dump"; then
        echo "!! $img is missing the WALKER verdict -- the wedge instrument"
        echo "   did not compile in, so a hang would cost a boot and say"
        echo "   nothing again."
        bad=1
    fi
    if ! grep -q "b475 pk%u off" "$dump"; then
        echo "!! $img is missing the per-packet lines -- the walker would"
        echo "   print a verdict with no boundaries to back it."
        bad=1
    fi
    if ! grep -q "b475 revive 1:" "$dump"; then
        echo "!! $img is missing revive stage 1 -- a wedge could not be"
        echo "   told from an unrecoverable wedge."
        bad=1
    fi
    if ! grep -q "b475 revive 2:" "$dump"; then
        echo "!! $img is missing revive stage 2 -- the halt/unhalt retry"
        echo "   did not compile in."
        bad=1
    fi
    if ! grep -q "TRUNCATED at offset %u before rptr" "$dump"; then
        echo "!! $img is missing the TRUNCATED verdict -- a capped walk would"
        echo "   print INSIDE A PACKET and be read as a fetch fault."
        bad=1
    fi
    if ! grep -q "b475 fill 3" "$dump"; then
        echo "!! $img is missing the third fill -- without it this boot has"
        echo "   two points again and cannot separate a fixed cost from a"
        echo "   poll artifact."
        bad=1
    fi
    if ! grep -q "b475 fit:" "$dump"; then
        echo "!! $img is missing the fit line -- the slope and intercept the"
        echo "   boot exists to produce."
        bad=1
    fi
    if ! grep -q "b475 SUSTAINED" "$dump"; then
        echo "!! $img is missing the SUSTAINED verdict -- the compositor block"
        echo "   did not compile in, or the loop change did not."
        bad=1
    fi
    # b475's own two lines. The loop banner carries the arena layout as text,
    # so an image whose allocation and whose base disagree is refused here
    # rather than producing a plausible log about the wrong memory.
    if ! grep -q "b475 loop: background once" "$dump"; then
        echo "!! $img does NOT carry the sustained-loop banner -- the frame"
        echo "   count, the arena base and the quad count are unstated, so a"
        echo "   run of four frames would read like a run of forty-eight."
        bad=1
    fi
    if ! grep -q "b475 sustain: %u frames in %u us, %u fps held" "$dump"; then
        echo "!! $img does NOT carry the sustained rate line -- the one number"
        echo "   this boot exists to produce did not compile in."
        bad=1
    fi
    # b475's own two lines, and they are the boot. `raw` is the loop timed with
    # the counts removed and `cost` is the difference measured inside one loop;
    # without them the image is b467 renamed and would re-derive the number it
    # was built to check.
    if ! grep -q "b475 raw: %u of %u frames uncounted" "$dump"; then
        echo "!! $img does NOT carry the uncounted-frame line -- the loop was"
        echo "   not timed with the instrument removed, so this boot would"
        echo "   repeat b467 and answer nothing."
        bad=1
    fi
    if ! grep -q "b475 cost: %u counted frames paid %u us more" "$dump"; then
        echo "!! $img does NOT carry the instrument-cost line -- the whole"
        echo "   difference this boot exists to measure is unobservable."
        bad=1
    fi
    if ! grep -q "b475 cadence: panel counts on 1 frame in %u" "$dump"; then
        echo "!! $img does NOT say how often the panel is counted -- the"
        echo "   sample rate is then unstated and '0 trails' would have no"
        echo "   denominator, which is the b440 WRAPPED mistake. (b468 put"
        echo "   this on the loop banner and the banner was cut mid-word.)"
        bad=1
    fi
    # b475's own two lines. `damage:` is the denominator for the verdict -- the
    # case counts -- and UNEXERCISED is the verdict that refuses to pass when a
    # case never ran. Without them a green run would say nothing about the
    # overlap this boot exists to test.
    if ! grep -q "b475 damage: %u disjoint, %u overlapping, %u teleport" "$dump"; then
        echo "!! $img does NOT carry the damage-case line -- the verdict would"
        echo "   have no way to say which moves it actually tested."
        bad=1
    fi
    # b475's own two lines: the four ladder points and the slope they fit.
    # Without them the image is b469 renamed and would re-measure the frame
    # instead of isolating the submission.
    # b475's own line, and its format changed: it now names the number of
    # BATCHES and prints the fence base and the poll target. Grepping for the
    # old wording is the b440 mistake -- a pattern that can never match says
    # "missing" about a line that is there.
    if ! grep -q "b475 batch: %u batches in %u frames" "$dump"; then
        echo "!! $img does NOT carry the batching line -- the one claim this"
        echo "   boot exists to make did not compile in."
        bad=1
    fi
    # b475's instrument check. `fragBad` going to zero is what proves the
    # fence was stale in b471; without this line the boot cannot separate
    # "the drain saved nothing" from "the instrument is still lying".
    if ! grep -q "b475 drain: %u us a batch against a %u us floor" "$dump"; then
        echo "!! $img does NOT carry the drain line -- the batch number would"
        echo "   be unverifiable, which is exactly b471's failure."
        bad=1
    fi
    if ! grep -q "THE FENCE IS STILL STALE" "$dump"; then
        echo "!! $img is missing the stale-fence verdict -- a batch that did"
        echo "   not wait for the pipe would read as a fast one."
        bad=1
    fi
    # b475: the reservation is 256 a rectangle, and a stream that outgrew it
    # must refuse rather than write into the ring.
    if ! grep -q "b475 batch: %u dwords for %u" "$dump"; then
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
    if ! grep -q "b475 ladder %u: %u submissions, %u fragments, %u us, %u wraps" "$dump"; then
        echo "!! $img does NOT carry the submission ladder -- the one"
        echo "   measurement this boot exists to produce did not compile in."
        bad=1
    fi
    if ! grep -q "b475 submit: %u us per submission" "$dump"; then
        echo "!! $img does NOT carry the slope line -- the ladder would print"
        echo "   four numbers with nothing that fits them."
        bad=1
    fi
    if ! grep -q "b475 UNEXERCISED" "$dump"; then
        echo "!! $img is missing UNEXERCISED -- a run where every move was"
        echo "   disjoint would pass as SUSTAINED and test nothing."
        bad=1
    fi
    if ! grep -q "b475 TRAILED" "$dump"; then
        echo "!! $img is missing TRAILED -- the failure this boot was built to"
        echo "   name would have no name, and a trail makes the frame time go"
        echo "   DOWN, so it reads as success."
        bad=1
    fi
    if ! grep -q "b475 SMEARED" "$dump"; then
        echo "!! $img is missing SMEARED -- an erase that failed would have"
        echo "   no name."
        bad=1
    fi
    if ! grep -q "b475 SPILLED" "$dump"; then
        echo "!! $img is missing SPILLED -- white outside the rectangle would"
        echo "   have no name."
        bad=1
    fi
    if ! grep -q "b475 background:" "$dump"; then
        echo "!! $img is missing the background line -- the once-only fill"
        echo "   did not compile in."
        bad=1
    fi
    if ! grep -q "b475 rate: " "$dump"; then
        echo "!! $img is missing the frame rate line -- the number this boot"
        echo "   exists to produce."
        bad=1
    fi
    if ! grep -q "b475 room:" "$dump"; then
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
    if ! grep -q "b475 rect: no room" "$dump"; then
        echo "!! $img is missing the named refusal -- a rectangle that never"
        echo "   ran would look like one that drew nothing."
        bad=1
    fi
    if ! grep -q "b475 NOT LONG ENOUGH" "$dump"; then
        echo "!! $img is missing NOT LONG ENOUGH -- a run that never wrapped"
        echo "   could not be told from one that wrapped and did not say so."
        bad=1
    fi
    if ! grep -q "b475 frame %u block %u" "$dump"; then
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
    # ---- b475: the display instrument. Every one of these is a line the boot
    # cannot be read without; a missing one is a stale package, and mkimages.sh
    # repackages without compiling.
    if ! grep -q "b475 pipes rgb0=%d vig0=%d dma0=%d active=%s scaler=%d flush=0x%x" "$dump"; then
        echo "!! $img is missing the pipe-selection line -- which pipe is active"
        echo "   and whether it has the scaler is the whole first question."
        bad=1
    fi
    if ! grep -q "b475 %s +%03x %08x %08x %08x %08x %08x %08x %08x %08x" "$dump"; then
        echo "!! $img is missing the register-block dump -- nothing about the MDP5"
        echo "   template compiled in, and the boot would answer nothing."
        bad=1
    fi
    if ! grep -q "b475 mdp %s active=%s scaler=%d flush=0x%x" "$dump"; then
        echo "!! $img is missing the inventory header -- the 'lk' and 'again'"
        echo "   copies could not be told apart."
        bad=1
    fi
    if ! grep -q "b475 swap %llu layers mask 0x%x" "$dump"; then
        echo "!! $img is missing the layer line -- does a second surface exist"
        echo "   is the question this boot exists to answer."
        bad=1
    fi
    if ! grep -q "b475 L%u en=%u id %u %ux%u bpr %u nz~%u" "$dump"; then
        echo "!! $img is missing the per-layer content line -- a layer id with no"
        echo "   count cannot tell a wallpaper from an empty surface."
        bad=1
    fi
    if ! grep -q "b475 rec +%03x" "$dump"; then
        echo "!! $img is missing the one-shot record dump -- the destination rects"
        echo "   of layers 1 and 2 are unknown and cannot be composed without them."
        bad=1
    fi
    if ! grep -q "b475 census id %u %ux%u bpr %u nz~%u" "$dump"; then
        echo "!! $img is missing the surface census -- 'does anything have pixels"
        echo "   in it' is the question the synthetic present exists to answer."
        bad=1
    fi
    if ! grep -q "b475 no swap for %llu s" "$dump"; then
        echo "!! $img is missing the synthetic-present line -- the present itself"
        echo "   would be invisible in the log."
        bad=1
    fi
    if ! grep -q "b475 hwscale refused (%s)" "$dump"; then
        echo "!! $img is missing the named refusal -- a scaler that was never asked"
        echo "   and one that refused for a reason are different findings."
        bad=1
    fi
    if ! grep -q "op2fb_hwscale=1" "$dump"; then
        echo "!! $img does NOT carry op2fb_hwscale=1 -- the refusal path returns"
        echo "   before it looks at anything, so the boot would report silence."
        bad=1
    fi
    if ! grep -q "op2_maxboot=300" "$dump"; then
        echo "!! $img does NOT carry op2_maxboot=300 -- the cycle will not finish"
        echo "   inside the host's fastboot wait (b336's lesson, one layer out)."
        bad=1
    fi
    return $bad
}

if ! preflight out/b475-b1.img; then
    echo "!! preflight failed -- not flashing a known-wrong image"; exit 2
fi
echo "    preflight: the display instrument (pipe line, register dump, inventory"
echo "    header, layer line, per-layer content, record dump, named scaler refusal,"
echo "    op2fb_hwscale=1) and the whole b473 GPU control relabelled -- banner, bar"
echo "    geometry, probes, both sub-2 verdicts, the loop, the animation and its"
echo "    verdicts, the wrap and its per-lap timing, the compositor, the pad header,"
echo "    the damage cases, the submission ladder and the drain floor"

echo "=== waiting for fastboot (up to ${WAIT_SECS:-900}s) ==="
if ! wait_fastboot "${WAIT_SECS:-900}"; then
    echo "!! no fastboot after ${WAIT_SECS:-900}s -- nothing flashed, nothing captured"
    exit 2
fi
echo "    fastboot is up"

echo "=== boot 1: flash b475, live capture ${LIVE_SECS}s ==="
if ! flash_boot out/b475-b1.img; then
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
