# b476: STOP PULSING HOME, AND COUNT EVERY SURFACE.
#
# b475 answered its question and the answer was not the one it was built for.
#
#   OP2 FB: b475 census id 2 1242x2208 bpr 5120 nz~456   (three samples, identical)
#   OP2 FB: b475 no swap for 13 s -- scan shows 2, was 2 (nz~456)   ... every 10 s to 129 s
#   OP2 FB SW: swap=2 begin=2 end_ok=2 ... nsent=9012
#   OP2 FB TL min2: presents=10 ...
#
# The synthetic present works -- presents went past 2 for the first time in this
# port -- and it found nothing to show but the boot logo, twelve times running.
# No panic this boot, so b474's data abort is intermittent, not the instrument.
#
# Two things are wrong with that reading, and this boot fixes both.
#
#   THE CENSUS HAD A FILTER ON THE ANSWER.  b475 scanned ids 2..255 and only
#   surfaces >= 1000x1000 -- the heuristic present() already used. That hides the
#   status bar (1242x64: width passes, height fails) and any layer that is not
#   full-screen, and 2..255 was a guess about how many surfaces a boot creates.
#   b476 scans 2..OP2_SURFACE_MAX_ID with no geometry filter, lists a full-screen
#   surface even when it is EMPTY (the "allocated but never drawn" case), and
#   prints a summary: how many surfaces exist, how many are full-screen, and which
#   one holds the most pixels.
#
#   THE KERNEL HAS BEEN PRESSING HOME EVERY SIX SECONDS.  The digitizer's default
#   mode is op2_autoinput=1, "wake-only": pulse Home until op2_lock_screen_lit()
#   says the Lock Screen is up, then stop forever. That heuristic reads the
#   framebuffer, and this framebuffer only ever holds the 456-pixel logo, so it
#   never trips and the harness never stops. b476 runs op2_autoinput=4 instead --
#   the unlock hunter, which is the mode the source records as having driven
#   SpringBoard off the boot logo and onto the Home Screen (photo 19:01:49, B203).
#   It verifies instead of asserting: it photographs the panel as ASCII, presses,
#   waits, photographs again, and escalates across three delivery paths and two
#   gesture styles. So the log will contain PICTURES of the panel either way.
#
# cmdline: op2fb_hwscale=1 is dropped to pay for op2_autoinput=4 (244/255 bytes);
# its finding -- RGB0 carries no scaler, so no hardware scale is reachable -- is
# already recorded and its code path stays.
#
# PRE-REGISTERED
#
#   census      `b476 census #N M surfaces, F full-screen, fullest ...`. b475 found
#               exactly one full-screen surface with content. The question is M:
#               if the system holds a status bar or an app surface at all, M is
#               well above 1 and the detail lines name its geometry and its pixels.
#   hunt        `OP2 Hunt: armed, 6 attempts planned` then one attempt per ~7 s,
#               each with an ASCII photograph of the panel before and after.
#               `HID: btn_map` must be non-zero or the presses go nowhere.
#   pixels      if a surface with thousands of pixels appears, presentClientScan
#               shows it within 10 s and the panel changes. `now showing surface N`.
#   gpu         the whole b474 GPU control unchanged -- this boot touches no GPU
#               code.
#
#   UI EXISTS   M > 1 with content somewhere: the UI was in memory and the driver
#               never showed it. Name it, then compose it.
#   STILL ONE   M == 1: the system holds one surface, the logo. Nothing is being
#               rasterised at all and the renderer, not the display, is the blocker.
#   NO HUNT     the harness never armed -- mode 4 did not take, which the
#               `synthetic input mode 4` line at probe time would show.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b476}"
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
    echo "    (device left as-is; b476 submits twice, so a wedge is possible)"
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

SHOW='b476 ALL TWELVE\|b476 vb\|b476 geom64\|b476 geompan\|b476 before:\|b476 after:\|b476 later:\|b476 probes:\|b476 panel draw\|b476 extended wait\|b476 fences\|b476 samples\|b476 NO VERDICT\|b476 NOTHING DREW\|b476 ALL TWELVE SOLID\|b476 ELSEWHERE\|will not map\|b476 sub2\|b476 after2:\|b476 probes bar1\|b476 TWO DRAWS\|b476 FENCES BUT NO PIXELS\|b476 SECOND WEDGED\|b476 PARTIAL\|b476 anim:\|b476 frame\|b476 after3:\|b476 MOTION\|b476 TRAIL\|b476 STALLED\|b476 wrap:\|b476 wrap \|b476 parts\|b476 scissor\|b476 fill\|b476 fit\|b476 CLIPPED\|b476 compose:\|b476 room:\|b476 rect:\|b476 background:\|b476 rate: \|b476 raw: \|b476 cost: \|b476 cadence: \|b476 damage: \|b476 ladder \|b476 submit: \|b476 batch: \|b476 loop:\|b476 sustain:\|b476 SUSTAINED\|b476 TRAILED\|b476 NOT LONG ENOUGH\|b476 SMEARED\|b476 SPILLED\|b476 FRAMES FAILED\|b476 NO BACKGROUND\|b476 cp:\|b476 walk:\|b476 pk\|b476 revive\|b476 IGNORED\|b476 primitives\|b476 rate anim\|b476 rate wrap\|b476 after4:\|b476 WRAPPED\|b476 NO WRAP\|b476 STALE\|VFD_INDEX_MAX\|C3D: groups\|C3D: stopped\|C3D: rewind\|b476 mdp \|b476 pipes rgb0\|b476 rgb0 +\|b476 vig0 +\|b476 dma0 +\|b476 ctl0 +\|b476 lm0 +\|b476 pp0 +\|b476 swap \|b476 L%u\|b476 rec +\|b476 record swap\|b476 census #\|b476 surf \|b476 no swap for\|OP2 Hunt:\|OP2 Digitizer:\|OP2 HID:\|OP2 TASK:\|op2_autoinput\|msm8916 pipe\|msm8916 active pipe\|msm8916 scanout ON\|OP2 FB: swap \|OP2 FB: present #\|now showing\|DISPLAY SWITCHED\|HAND-OFF\|userland content bbox\|preserving display\|HALF-BLACK\|AppleCLCD 480x854\|double buffering'

preflight() {
    local img="$1" bad=0 dump=/tmp/b476-preflight.strings

    strings -a "$img" > "$dump" 2>/dev/null
    if [[ ! -s "$dump" ]]; then
        echo "!! could not read $img"; return 1
    fi

    if ! grep -q "op2_gpu=6143" "$dump"; then
        echo "!! $img does NOT carry op2_gpu=6143."
        echo "   Stage 2e (drawSysmem) only runs in the wide-draw configuration."
        bad=1
    fi
    # b476's whole reason for existing: the rewind's before/after. Without it
    # the boot cannot say whether the CP ever saw RPTR=0, and the 16,416 is
    # unattributable.
    if ! grep -q "C3D: rewind %u -> %u, cntl 0x%08x, wptr %u" "$dump"; then
        echo "!! $img does NOT print the C3D rewind pair -- the one number"
        echo "   this boot exists to produce did not compile in."
        bad=1
    fi
    if ! grep -q "b476 ALL TWELVE" "$dump"; then
        echo "!! $img does NOT carry the b476 banner -- stale package."
        echo "   mkimages.sh repackages; it does not compile."
        bad=1
    fi
    if ! grep -q "b476 geom64" "$dump"; then
        echo "!! $img carries the banner but NOT the geometry control line --"
        echo "   the indirection did not compile in, so the 64x64 path is not"
        echo "   proved unchanged and no reading below is comparable."
        bad=1
    fi
    if ! grep -q "b476 ALL TWELVE SOLID" "$dump"; then
        echo "!! $img is missing the positive verdict -- the box check did"
        echo "   not compile in."
        bad=1
    fi
    if ! grep -q "b476 ELEVEN AND A RING" "$dump"; then
        echo "!! $img is missing the negative verdict -- a boot that left the"
        echo "   vertex at dw 0 could not be told from one whose verdict"
        echo "   never printed."
        bad=1
    fi
    if ! grep -q "b476 vb" "$dump"; then
        echo "!! $img is missing the vertex-page line -- the buffer this boot"
        echo "   fetches from never compiled in, so nothing below is a test of"
        echo "   the fetch."
        bad=1
    fi
    if ! grep -q "b476 probes:" "$dump"; then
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
    if ! grep -q "b476 after:" "$dump"; then
        echo "!! $img is missing the bounding-box line -- the scan that makes"
        echo "   'where' answerable did not compile in."
        bad=1
    fi
    if ! grep -q "b476 sub2 predicted" "$dump"; then
        echo "!! $img does NOT carry the sub-2 prediction line -- the second"
        echo "   submission did not compile in, so the image is b433 with a new"
        echo "   name and this boot would re-answer a settled question."
        bad=1
    fi
    if ! grep -q "b476 TWO DRAWS" "$dump"; then
        echo "!! $img is missing the positive verdict for the second draw."
        bad=1
    fi
    if ! grep -q "b476 SECOND WEDGED" "$dump"; then
        echo "!! $img is missing the negative verdict -- a second submission"
        echo "   that hangs could not be told from one that never ran."
        bad=1
    fi
    if ! grep -q "b476 after2:" "$dump"; then
        echo "!! $img is missing the second scan line -- the measurement the"
        echo "   second submission exists to produce."
        bad=1
    fi
    if ! grep -q "b476 anim:" "$dump"; then
        echo "!! $img does NOT carry the animation banner -- the loop did not"
        echo "   compile in, so the image is b438 renamed."
        bad=1
    fi
    if ! grep -q "b476 MOTION" "$dump"; then
        echo "!! $img is missing the positive verdict for the animation."
        bad=1
    fi
    if ! grep -q "b476 TRAIL" "$dump"; then
        echo "!! $img is missing the trail verdict -- an erase that failed"
        echo "   inside the loop could not be told from one that worked."
        bad=1
    fi
    if ! grep -q "b476 after3:" "$dump"; then
        echo "!! $img is missing the post-loop scan."
        bad=1
    fi
    if ! grep -q "b476 wrap:" "$dump"; then
        echo "!! $img does NOT carry the wrap banner -- the wrap block did not"
        echo "   compile in, so the image is b439 renamed."
        bad=1
    fi
    # b476's own pre-registration, as text. This is the ONE pattern that ties
    # the image to this boot's prediction rather than to b465's: b465 predicted
    # 5196 then 7088, and an image carrying those numbers would run, print a
    # plausible log, and measure the wrong thing. The ring size is in the line
    # for the same reason -- it is read from A306_RB_CP_DWORDS, so a package
    # where the two constants disagree prints 8192 here and 13388 nowhere.
    if ! grep -q "Predicted pad 13388 then 15280" "$dump"; then
        echo "!! $img does NOT carry b476's prediction (13388 / 15280)."
        echo "   Either the package is stale or the ring constants disagree;"
        echo "   either way the pads this boot measures are not the ones it"
        echo "   pre-registered."
        bad=1
    fi
    # b476's own line. The format, not a value: the value is the measurement,
    # and grepping the image for a timing would be grepping for a conclusion.
    # The five parts. Without them the boot cannot say which of them the
    # thousands of microseconds are, and naming it is the whole point.
    if ! grep -q "b476 parts %u: flush %u idle %u me %u wptr %u poll %u" "$dump"; then
        echo "!! $img does NOT carry the five-part breakdown -- the wrap would"
        echo "   be timed as one number again and the cost would stay"
        echo "   unnamed."
        bad=1
    fi
    if ! grep -q "b476 wrap %u: wptr %u pad %u rptr %u took %u us hdr %08x" "$dump"; then
        echo "!! $img does not print the wrap's cost and its pad header --"
        echo "   b457 lost exactly this number when the CP died at the first"
        echo "   pad, and without it a fatal pad costs a boot and says nothing."
        bad=1
    fi
    if ! grep -q "b476 WRAPPED" "$dump"; then
        echo "!! $img is missing the positive wrap verdict."
        bad=1
    fi
    if ! grep -q "b476 NO WRAP" "$dump"; then
        echo "!! $img is missing the RPTR-monotonic verdict -- a wrap that was"
        echo "   refused could not be told from one that never ran."
        bad=1
    fi
    if ! grep -q "b476 STALE" "$dump"; then
        echo "!! $img is missing the stale-walk verdict -- the b316 failure"
        echo "   mode would have no name in the log."
        bad=1
    fi
    if ! grep -q "b476 after4:" "$dump"; then
        echo "!! $img is missing the post-wrap scan."
        bad=1
    fi
    if ! grep -q "b476 rate anim" "$dump"; then
        echo "!! $img is missing the animation rate line -- the timing did"
        echo "   not compile in, so this boot measures nothing."
        bad=1
    fi
    if ! grep -q "b476 rate wrap" "$dump"; then
        echo "!! $img is missing the wrap rate line -- lap 2's cost cannot be"
        echo "   compared with lap 1's."
        bad=1
    fi
    if ! grep -q "b476 primitives" "$dump"; then
        echo "!! $img is missing the primitives line -- this boot would"
        echo "   measure the pixels again and learn nothing about the 2 ms."
        bad=1
    fi
    if ! grep -q "b476 fill" "$dump"; then
        echo "!! $img is missing the fill lines -- the fill block did not"
        echo "   compile in, so this boot measures only what b446 did."
        bad=1
    fi
    if ! grep -q "b476 CLIPPED" "$dump"; then
        echo "!! $img is missing the CLIPPED verdict."
        bad=1
    fi
    if ! grep -q "b476 IGNORED" "$dump"; then
        echo "!! $img is missing the IGNORED verdict -- a scissor that does"
        echo "   not clip could not be told from one that never ran."
        bad=1
    fi
    if ! grep -q "b476 ELSEWHERE" "$dump"; then
        echo "!! $img is missing the ELSEWHERE verdict -- a clip that landed"
        echo "   in the wrong place would have no name."
        bad=1
    fi
    if ! grep -q "b476 cp:" "$dump"; then
        echo "!! $img is missing the CP register line -- the wptr_delay"
        echo "   reading that answers the race question did not compile in,"
        echo "   so this boot would repeat b449 and settle nothing."
        bad=1
    fi
    if ! grep -q "b476 walk:" "$dump"; then
        echo "!! $img is missing the WALKER verdict -- the wedge instrument"
        echo "   did not compile in, so a hang would cost a boot and say"
        echo "   nothing again."
        bad=1
    fi
    if ! grep -q "b476 pk%u off" "$dump"; then
        echo "!! $img is missing the per-packet lines -- the walker would"
        echo "   print a verdict with no boundaries to back it."
        bad=1
    fi
    if ! grep -q "b476 revive 1:" "$dump"; then
        echo "!! $img is missing revive stage 1 -- a wedge could not be"
        echo "   told from an unrecoverable wedge."
        bad=1
    fi
    if ! grep -q "b476 revive 2:" "$dump"; then
        echo "!! $img is missing revive stage 2 -- the halt/unhalt retry"
        echo "   did not compile in."
        bad=1
    fi
    if ! grep -q "TRUNCATED at offset %u before rptr" "$dump"; then
        echo "!! $img is missing the TRUNCATED verdict -- a capped walk would"
        echo "   print INSIDE A PACKET and be read as a fetch fault."
        bad=1
    fi
    if ! grep -q "b476 fill 3" "$dump"; then
        echo "!! $img is missing the third fill -- without it this boot has"
        echo "   two points again and cannot separate a fixed cost from a"
        echo "   poll artifact."
        bad=1
    fi
    if ! grep -q "b476 fit:" "$dump"; then
        echo "!! $img is missing the fit line -- the slope and intercept the"
        echo "   boot exists to produce."
        bad=1
    fi
    if ! grep -q "b476 SUSTAINED" "$dump"; then
        echo "!! $img is missing the SUSTAINED verdict -- the compositor block"
        echo "   did not compile in, or the loop change did not."
        bad=1
    fi
    # b476's own two lines. The loop banner carries the arena layout as text,
    # so an image whose allocation and whose base disagree is refused here
    # rather than producing a plausible log about the wrong memory.
    if ! grep -q "b476 loop: background once" "$dump"; then
        echo "!! $img does NOT carry the sustained-loop banner -- the frame"
        echo "   count, the arena base and the quad count are unstated, so a"
        echo "   run of four frames would read like a run of forty-eight."
        bad=1
    fi
    if ! grep -q "b476 sustain: %u frames in %u us, %u fps held" "$dump"; then
        echo "!! $img does NOT carry the sustained rate line -- the one number"
        echo "   this boot exists to produce did not compile in."
        bad=1
    fi
    # b476's own two lines, and they are the boot. `raw` is the loop timed with
    # the counts removed and `cost` is the difference measured inside one loop;
    # without them the image is b467 renamed and would re-derive the number it
    # was built to check.
    if ! grep -q "b476 raw: %u of %u frames uncounted" "$dump"; then
        echo "!! $img does NOT carry the uncounted-frame line -- the loop was"
        echo "   not timed with the instrument removed, so this boot would"
        echo "   repeat b467 and answer nothing."
        bad=1
    fi
    if ! grep -q "b476 cost: %u counted frames paid %u us more" "$dump"; then
        echo "!! $img does NOT carry the instrument-cost line -- the whole"
        echo "   difference this boot exists to measure is unobservable."
        bad=1
    fi
    if ! grep -q "b476 cadence: panel counts on 1 frame in %u" "$dump"; then
        echo "!! $img does NOT say how often the panel is counted -- the"
        echo "   sample rate is then unstated and '0 trails' would have no"
        echo "   denominator, which is the b440 WRAPPED mistake. (b468 put"
        echo "   this on the loop banner and the banner was cut mid-word.)"
        bad=1
    fi
    # b476's own two lines. `damage:` is the denominator for the verdict -- the
    # case counts -- and UNEXERCISED is the verdict that refuses to pass when a
    # case never ran. Without them a green run would say nothing about the
    # overlap this boot exists to test.
    if ! grep -q "b476 damage: %u disjoint, %u overlapping, %u teleport" "$dump"; then
        echo "!! $img does NOT carry the damage-case line -- the verdict would"
        echo "   have no way to say which moves it actually tested."
        bad=1
    fi
    # b476's own two lines: the four ladder points and the slope they fit.
    # Without them the image is b469 renamed and would re-measure the frame
    # instead of isolating the submission.
    # b476's own line, and its format changed: it now names the number of
    # BATCHES and prints the fence base and the poll target. Grepping for the
    # old wording is the b440 mistake -- a pattern that can never match says
    # "missing" about a line that is there.
    if ! grep -q "b476 batch: %u batches in %u frames" "$dump"; then
        echo "!! $img does NOT carry the batching line -- the one claim this"
        echo "   boot exists to make did not compile in."
        bad=1
    fi
    # b476's instrument check. `fragBad` going to zero is what proves the
    # fence was stale in b471; without this line the boot cannot separate
    # "the drain saved nothing" from "the instrument is still lying".
    if ! grep -q "b476 drain: %u us a batch against a %u us floor" "$dump"; then
        echo "!! $img does NOT carry the drain line -- the batch number would"
        echo "   be unverifiable, which is exactly b471's failure."
        bad=1
    fi
    if ! grep -q "THE FENCE IS STILL STALE" "$dump"; then
        echo "!! $img is missing the stale-fence verdict -- a batch that did"
        echo "   not wait for the pipe would read as a fast one."
        bad=1
    fi
    # b476: the reservation is 256 a rectangle, and a stream that outgrew it
    # must refuse rather than write into the ring.
    if ! grep -q "b476 batch: %u dwords for %u" "$dump"; then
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
    if ! grep -q "b476 ladder %u: %u submissions, %u fragments, %u us, %u wraps" "$dump"; then
        echo "!! $img does NOT carry the submission ladder -- the one"
        echo "   measurement this boot exists to produce did not compile in."
        bad=1
    fi
    if ! grep -q "b476 submit: %u us per submission" "$dump"; then
        echo "!! $img does NOT carry the slope line -- the ladder would print"
        echo "   four numbers with nothing that fits them."
        bad=1
    fi
    if ! grep -q "b476 UNEXERCISED" "$dump"; then
        echo "!! $img is missing UNEXERCISED -- a run where every move was"
        echo "   disjoint would pass as SUSTAINED and test nothing."
        bad=1
    fi
    if ! grep -q "b476 TRAILED" "$dump"; then
        echo "!! $img is missing TRAILED -- the failure this boot was built to"
        echo "   name would have no name, and a trail makes the frame time go"
        echo "   DOWN, so it reads as success."
        bad=1
    fi
    if ! grep -q "b476 SMEARED" "$dump"; then
        echo "!! $img is missing SMEARED -- an erase that failed would have"
        echo "   no name."
        bad=1
    fi
    if ! grep -q "b476 SPILLED" "$dump"; then
        echo "!! $img is missing SPILLED -- white outside the rectangle would"
        echo "   have no name."
        bad=1
    fi
    if ! grep -q "b476 background:" "$dump"; then
        echo "!! $img is missing the background line -- the once-only fill"
        echo "   did not compile in."
        bad=1
    fi
    if ! grep -q "b476 rate: " "$dump"; then
        echo "!! $img is missing the frame rate line -- the number this boot"
        echo "   exists to produce."
        bad=1
    fi
    if ! grep -q "b476 room:" "$dump"; then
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
    if ! grep -q "b476 rect: no room" "$dump"; then
        echo "!! $img is missing the named refusal -- a rectangle that never"
        echo "   ran would look like one that drew nothing."
        bad=1
    fi
    if ! grep -q "b476 NOT LONG ENOUGH" "$dump"; then
        echo "!! $img is missing NOT LONG ENOUGH -- a run that never wrapped"
        echo "   could not be told from one that wrapped and did not say so."
        bad=1
    fi
    if ! grep -q "b476 frame %u block %u" "$dump"; then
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
    # ---- b476: the display instrument. Every one of these is a line the boot
    # cannot be read without; a missing one is a stale package, and mkimages.sh
    # repackages without compiling.
    if ! grep -q "b476 pipes rgb0=%d vig0=%d dma0=%d active=%s scaler=%d flush=0x%x" "$dump"; then
        echo "!! $img is missing the pipe-selection line -- which pipe is active"
        echo "   and whether it has the scaler is the whole first question."
        bad=1
    fi
    if ! grep -q "b476 %s +%03x %08x %08x %08x %08x %08x %08x %08x %08x" "$dump"; then
        echo "!! $img is missing the register-block dump -- nothing about the MDP5"
        echo "   template compiled in, and the boot would answer nothing."
        bad=1
    fi
    if ! grep -q "b476 mdp %s active=%s scaler=%d flush=0x%x" "$dump"; then
        echo "!! $img is missing the inventory header -- the 'lk' and 'again'"
        echo "   copies could not be told apart."
        bad=1
    fi
    if ! grep -q "b476 swap %llu layers mask 0x%x" "$dump"; then
        echo "!! $img is missing the layer line -- does a second surface exist"
        echo "   is the question this boot exists to answer."
        bad=1
    fi
    if ! grep -q "b476 L%u en=%u id %u %ux%u bpr %u nz~%u" "$dump"; then
        echo "!! $img is missing the per-layer content line -- a layer id with no"
        echo "   count cannot tell a wallpaper from an empty surface."
        bad=1
    fi
    if ! grep -q "b476 rec +%03x" "$dump"; then
        echo "!! $img is missing the one-shot record dump -- the destination rects"
        echo "   of layers 1 and 2 are unknown and cannot be composed without them."
        bad=1
    fi
    if ! grep -q "b476 census #%u %u surfaces" "$dump"; then
        echo "!! $img is missing the census summary -- 'how many surfaces exist'"
        echo "   is the question this boot exists to answer."
        bad=1
    fi
    if ! grep -q "b476 surf %u %ux%u bpr %u nz~%u" "$dump"; then
        echo "!! $img is missing the per-surface census line -- a count with no"
        echo "   geometry cannot tell a status bar from a wallpaper."
        bad=1
    fi
    if grep -q "op2_autoinput=4" "$dump"; then
        echo "!! $img carries op2_autoinput=4 -- this boot reproduces the DEFAULT"
        echo "   (mode 1), which is the configuration the 10-12 minute Home Screen"
        echo "   boot used. Mode 4 finishes its six attempts in 40 s and stops."
        bad=1
    fi
    if ! grep -q "op2_maxboot=900" "$dump"; then
        echo "!! $img does NOT carry op2_maxboot=900. Every b474-b476 run so far"
        echo "   forced 300 and the device rebooted at FIVE MINUTES -- before the"
        echo "   Home Screen the user says takes 10-12 minutes."
        bad=1
    fi
    if ! grep -q "b476 no swap for %llu s" "$dump"; then
        echo "!! $img is missing the synthetic-present line -- the present itself"
        echo "   would be invisible in the log."
        bad=1
    fi
    if ! grep -q "b476 hwscale refused (%s)" "$dump"; then
        echo "!! $img is missing the named refusal -- it is still the code that"
        echo "   explains why no hardware scale can happen on RGB0."
        bad=1
    fi
    if ! grep -q "op2fb_hwscale=1" "$dump"; then
        echo "!! $img is missing op2fb_hwscale=1 -- the refusal path returns before"
        echo "   it looks at anything, so the boot would report silence."
        bad=1
    fi
    return $bad
}

if ! preflight out/b476-b1.img; then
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

echo "=== boot 1: flash b476, live capture ${LIVE_SECS}s ==="
if ! flash_boot out/b476-b1.img; then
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
