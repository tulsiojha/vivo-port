# b474: THE DISPLAY, NOT THE GPU. What actually arrives at SwapEnd, and why the
# hardware scaler never runs.
#
# "Fix display first" is the instruction this boot serves. The GPU compositor is at
# 665 fps against a 60 Hz frame, so nothing about its speed changes what the glass
# shows; what the glass shows is decided in OP2Framebuffer.cpp, and three of its
# facts came out of b473's log rather than from any code:
#
#   OP2 FB: msm8916 pipe RGB0 src0=0x83200000 size=0x035601e0 stride=1440
#   OP2 FB: msm8916 pipe VIG0 src0=0x00000000 size=0x00000000 stride=0
#   OP2 FB: msm8916 pipe DMA0 src0=0x00000000 size=0x00000000 stride=0
#   OP2 FB: fPixels=0xfffffff0035b3000 fPhys=0x83200000 480x854 stride=1920
#
# Three things follow, and all three are load-bearing:
#
#   RGB0 is the active pipe.  It is the one pipe of the three with NO phase-step
#   scaler, so op2_fb_try_hwscale() cannot ever succeed however it is configured --
#   it refuses on fPipeHasScaler before it looks at anything else. VIG0, which does
#   carry the scaler, is idle with SRC0 = 0: LK never started it. The zero-copy
#   downscale is not "off by default", it is unreachable.
#
#   MDP5 reads general DRAM on this board.  0x83200000 is the physmap of DRAM base
#   0x80000000 + 50 MB, and RGB0 fetches it every frame this device has drawn. The
#   "carveout only" rule that guards the scaler is an MSM8994 lesson, unverified
#   here and contradicted by this board's own operation.
#
#   Only one of three layers reaches the glass.  present() takes the first enabled
#   layer with a usable id and drops the rest, and userland sends mask 0x80000007.
#   No wallpaper under the UI and no status bar over it are the same defect.
#
# So this boot is an instrument and writes no register: it reads the MDP5 blocks,
# prints every layer the swap record names, and names the scaler's refusal.
#
# PRE-REGISTERED
#
#   pipes       `b474 mdp lk active=RGB0 scaler=0 flush=0x8`. Exact, not a guess:
#               the pipe table sets scaler=false for RGB0 and its flush bit is 1<<3.
#               `b474 mdp again` must also appear, at swap 1 -- it is the second
#               copy of the inventory, printed there because start()'s copy does
#               not survive the ramoops ring (the comment at the top of the file
#               says so, and the ring is 256 KB).
#   rgb0        +030 and +034 read 000236ff and 03020001: those two are OURS, written
#               by the reconfigure, so they are a working value rather than LK's.
#               +018 +01c +020 +028 +02c +038 +03c are LK's and are the template a
#               second pipe needs -- at least DST_FORMAT and the unpack pattern must
#               be non-zero there, or RGB0 is not configured the way it looks.
#   vig0        SRC0 = 0 and CTL (+040) = 0. An idle pipe, as the boot line says.
#   ctl0        CTL_LAYER_0..3 say which LM0 stages are occupied. RGB0 must appear in
#               one of them; if all four are zero the mixer is not being told to
#               blend anything and a second pipe has nowhere to go.
#   hwscale     `refused (the active pipe carries no scaler)` on full frames, first
#               3 then every 60th. Any OTHER reason means the pipe has a scaler and
#               the 8994 carveout rule is what is blocking it -- a different finding.
#   layers      mask 0x80000007 at swap 1 with L0 id 2 (measured). The question is
#               L1 and L2: a non-zero id with nz~ over 100 means a second surface
#               really is being submitted and composition has something to compose.
#               Both zero means 0x80000007 is not a layer map and composition cannot
#               help -- the mask would be a coincidence, not a menu.
#   pixels      48 of 48 clean, compose 3960 of 3960, the ladder's counts and the
#               fill ladder unchanged. This boot writes no register, so anything else
#               is the instrument costing something it must not.
#
#   TWO LAYERS   a second surface is submitted: compose it in the CPU path.
#   ONE LAYER    nothing to compose: the levers are the panel identity and the rate.
#   NO AGAIN     swap() never ran -- userland never swapped, which is a different
#                failure and not a display one.
#   FRAMES       a frame short of 4/4, or a wedge.
#   FAILED
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b474}"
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
    echo "    (device left as-is; b474 submits twice, so a wedge is possible)"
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

SHOW='b474 ALL TWELVE\|b474 vb\|b474 geom64\|b474 geompan\|b474 before:\|b474 after:\|b474 later:\|b474 probes:\|b474 panel draw\|b474 extended wait\|b474 fences\|b474 samples\|b474 NO VERDICT\|b474 NOTHING DREW\|b474 ALL TWELVE SOLID\|b474 ELSEWHERE\|will not map\|b474 sub2\|b474 after2:\|b474 probes bar1\|b474 TWO DRAWS\|b474 FENCES BUT NO PIXELS\|b474 SECOND WEDGED\|b474 PARTIAL\|b474 anim:\|b474 frame\|b474 after3:\|b474 MOTION\|b474 TRAIL\|b474 STALLED\|b474 wrap:\|b474 wrap \|b474 parts\|b474 scissor\|b474 fill\|b474 fit\|b474 CLIPPED\|b474 compose:\|b474 room:\|b474 rect:\|b474 background:\|b474 rate: \|b474 raw: \|b474 cost: \|b474 cadence: \|b474 damage: \|b474 ladder \|b474 submit: \|b474 batch: \|b474 loop:\|b474 sustain:\|b474 SUSTAINED\|b474 TRAILED\|b474 NOT LONG ENOUGH\|b474 SMEARED\|b474 SPILLED\|b474 FRAMES FAILED\|b474 NO BACKGROUND\|b474 cp:\|b474 walk:\|b474 pk\|b474 revive\|b474 IGNORED\|b474 primitives\|b474 rate anim\|b474 rate wrap\|b474 after4:\|b474 WRAPPED\|b474 NO WRAP\|b474 STALE\|VFD_INDEX_MAX\|C3D: groups\|C3D: stopped\|C3D: rewind\|b474 mdp \|b474 pipes rgb0\|b474 rgb0 +\|b474 vig0 +\|b474 dma0 +\|b474 ctl0 +\|b474 lm0 +\|b474 pp0 +\|b474 swap \|b474 L%u\|b474 rec +\|b474 record swap\|b474 hwscale refused\|msm8916 pipe\|msm8916 active pipe\|msm8916 scanout ON\|OP2 FB: swap \|OP2 FB: present #\|now showing\|DISPLAY SWITCHED\|HAND-OFF\|userland content bbox\|preserving display\|HALF-BLACK\|AppleCLCD 480x854\|double buffering'

preflight() {
    local img="$1" bad=0 dump=/tmp/b474-preflight.strings

    strings -a "$img" > "$dump" 2>/dev/null
    if [[ ! -s "$dump" ]]; then
        echo "!! could not read $img"; return 1
    fi

    if ! grep -q "op2_gpu=6143" "$dump"; then
        echo "!! $img does NOT carry op2_gpu=6143."
        echo "   Stage 2e (drawSysmem) only runs in the wide-draw configuration."
        bad=1
    fi
    # b474's whole reason for existing: the rewind's before/after. Without it
    # the boot cannot say whether the CP ever saw RPTR=0, and the 16,416 is
    # unattributable.
    if ! grep -q "C3D: rewind %u -> %u, cntl 0x%08x, wptr %u" "$dump"; then
        echo "!! $img does NOT print the C3D rewind pair -- the one number"
        echo "   this boot exists to produce did not compile in."
        bad=1
    fi
    if ! grep -q "b474 ALL TWELVE" "$dump"; then
        echo "!! $img does NOT carry the b474 banner -- stale package."
        echo "   mkimages.sh repackages; it does not compile."
        bad=1
    fi
    if ! grep -q "b474 geom64" "$dump"; then
        echo "!! $img carries the banner but NOT the geometry control line --"
        echo "   the indirection did not compile in, so the 64x64 path is not"
        echo "   proved unchanged and no reading below is comparable."
        bad=1
    fi
    if ! grep -q "b474 ALL TWELVE SOLID" "$dump"; then
        echo "!! $img is missing the positive verdict -- the box check did"
        echo "   not compile in."
        bad=1
    fi
    if ! grep -q "b474 ELEVEN AND A RING" "$dump"; then
        echo "!! $img is missing the negative verdict -- a boot that left the"
        echo "   vertex at dw 0 could not be told from one whose verdict"
        echo "   never printed."
        bad=1
    fi
    if ! grep -q "b474 vb" "$dump"; then
        echo "!! $img is missing the vertex-page line -- the buffer this boot"
        echo "   fetches from never compiled in, so nothing below is a test of"
        echo "   the fetch."
        bad=1
    fi
    if ! grep -q "b474 probes:" "$dump"; then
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
    if ! grep -q "b474 after:" "$dump"; then
        echo "!! $img is missing the bounding-box line -- the scan that makes"
        echo "   'where' answerable did not compile in."
        bad=1
    fi
    if ! grep -q "b474 sub2 predicted" "$dump"; then
        echo "!! $img does NOT carry the sub-2 prediction line -- the second"
        echo "   submission did not compile in, so the image is b433 with a new"
        echo "   name and this boot would re-answer a settled question."
        bad=1
    fi
    if ! grep -q "b474 TWO DRAWS" "$dump"; then
        echo "!! $img is missing the positive verdict for the second draw."
        bad=1
    fi
    if ! grep -q "b474 SECOND WEDGED" "$dump"; then
        echo "!! $img is missing the negative verdict -- a second submission"
        echo "   that hangs could not be told from one that never ran."
        bad=1
    fi
    if ! grep -q "b474 after2:" "$dump"; then
        echo "!! $img is missing the second scan line -- the measurement the"
        echo "   second submission exists to produce."
        bad=1
    fi
    if ! grep -q "b474 anim:" "$dump"; then
        echo "!! $img does NOT carry the animation banner -- the loop did not"
        echo "   compile in, so the image is b438 renamed."
        bad=1
    fi
    if ! grep -q "b474 MOTION" "$dump"; then
        echo "!! $img is missing the positive verdict for the animation."
        bad=1
    fi
    if ! grep -q "b474 TRAIL" "$dump"; then
        echo "!! $img is missing the trail verdict -- an erase that failed"
        echo "   inside the loop could not be told from one that worked."
        bad=1
    fi
    if ! grep -q "b474 after3:" "$dump"; then
        echo "!! $img is missing the post-loop scan."
        bad=1
    fi
    if ! grep -q "b474 wrap:" "$dump"; then
        echo "!! $img does NOT carry the wrap banner -- the wrap block did not"
        echo "   compile in, so the image is b439 renamed."
        bad=1
    fi
    # b474's own pre-registration, as text. This is the ONE pattern that ties
    # the image to this boot's prediction rather than to b465's: b465 predicted
    # 5196 then 7088, and an image carrying those numbers would run, print a
    # plausible log, and measure the wrong thing. The ring size is in the line
    # for the same reason -- it is read from A306_RB_CP_DWORDS, so a package
    # where the two constants disagree prints 8192 here and 13388 nowhere.
    if ! grep -q "Predicted pad 13388 then 15280" "$dump"; then
        echo "!! $img does NOT carry b474's prediction (13388 / 15280)."
        echo "   Either the package is stale or the ring constants disagree;"
        echo "   either way the pads this boot measures are not the ones it"
        echo "   pre-registered."
        bad=1
    fi
    # b474's own line. The format, not a value: the value is the measurement,
    # and grepping the image for a timing would be grepping for a conclusion.
    # The five parts. Without them the boot cannot say which of them the
    # thousands of microseconds are, and naming it is the whole point.
    if ! grep -q "b474 parts %u: flush %u idle %u me %u wptr %u poll %u" "$dump"; then
        echo "!! $img does NOT carry the five-part breakdown -- the wrap would"
        echo "   be timed as one number again and the cost would stay"
        echo "   unnamed."
        bad=1
    fi
    if ! grep -q "b474 wrap %u: wptr %u pad %u rptr %u took %u us hdr %08x" "$dump"; then
        echo "!! $img does not print the wrap's cost and its pad header --"
        echo "   b457 lost exactly this number when the CP died at the first"
        echo "   pad, and without it a fatal pad costs a boot and says nothing."
        bad=1
    fi
    if ! grep -q "b474 WRAPPED" "$dump"; then
        echo "!! $img is missing the positive wrap verdict."
        bad=1
    fi
    if ! grep -q "b474 NO WRAP" "$dump"; then
        echo "!! $img is missing the RPTR-monotonic verdict -- a wrap that was"
        echo "   refused could not be told from one that never ran."
        bad=1
    fi
    if ! grep -q "b474 STALE" "$dump"; then
        echo "!! $img is missing the stale-walk verdict -- the b316 failure"
        echo "   mode would have no name in the log."
        bad=1
    fi
    if ! grep -q "b474 after4:" "$dump"; then
        echo "!! $img is missing the post-wrap scan."
        bad=1
    fi
    if ! grep -q "b474 rate anim" "$dump"; then
        echo "!! $img is missing the animation rate line -- the timing did"
        echo "   not compile in, so this boot measures nothing."
        bad=1
    fi
    if ! grep -q "b474 rate wrap" "$dump"; then
        echo "!! $img is missing the wrap rate line -- lap 2's cost cannot be"
        echo "   compared with lap 1's."
        bad=1
    fi
    if ! grep -q "b474 primitives" "$dump"; then
        echo "!! $img is missing the primitives line -- this boot would"
        echo "   measure the pixels again and learn nothing about the 2 ms."
        bad=1
    fi
    if ! grep -q "b474 fill" "$dump"; then
        echo "!! $img is missing the fill lines -- the fill block did not"
        echo "   compile in, so this boot measures only what b446 did."
        bad=1
    fi
    if ! grep -q "b474 CLIPPED" "$dump"; then
        echo "!! $img is missing the CLIPPED verdict."
        bad=1
    fi
    if ! grep -q "b474 IGNORED" "$dump"; then
        echo "!! $img is missing the IGNORED verdict -- a scissor that does"
        echo "   not clip could not be told from one that never ran."
        bad=1
    fi
    if ! grep -q "b474 ELSEWHERE" "$dump"; then
        echo "!! $img is missing the ELSEWHERE verdict -- a clip that landed"
        echo "   in the wrong place would have no name."
        bad=1
    fi
    if ! grep -q "b474 cp:" "$dump"; then
        echo "!! $img is missing the CP register line -- the wptr_delay"
        echo "   reading that answers the race question did not compile in,"
        echo "   so this boot would repeat b449 and settle nothing."
        bad=1
    fi
    if ! grep -q "b474 walk:" "$dump"; then
        echo "!! $img is missing the WALKER verdict -- the wedge instrument"
        echo "   did not compile in, so a hang would cost a boot and say"
        echo "   nothing again."
        bad=1
    fi
    if ! grep -q "b474 pk%u off" "$dump"; then
        echo "!! $img is missing the per-packet lines -- the walker would"
        echo "   print a verdict with no boundaries to back it."
        bad=1
    fi
    if ! grep -q "b474 revive 1:" "$dump"; then
        echo "!! $img is missing revive stage 1 -- a wedge could not be"
        echo "   told from an unrecoverable wedge."
        bad=1
    fi
    if ! grep -q "b474 revive 2:" "$dump"; then
        echo "!! $img is missing revive stage 2 -- the halt/unhalt retry"
        echo "   did not compile in."
        bad=1
    fi
    if ! grep -q "TRUNCATED at offset %u before rptr" "$dump"; then
        echo "!! $img is missing the TRUNCATED verdict -- a capped walk would"
        echo "   print INSIDE A PACKET and be read as a fetch fault."
        bad=1
    fi
    if ! grep -q "b474 fill 3" "$dump"; then
        echo "!! $img is missing the third fill -- without it this boot has"
        echo "   two points again and cannot separate a fixed cost from a"
        echo "   poll artifact."
        bad=1
    fi
    if ! grep -q "b474 fit:" "$dump"; then
        echo "!! $img is missing the fit line -- the slope and intercept the"
        echo "   boot exists to produce."
        bad=1
    fi
    if ! grep -q "b474 SUSTAINED" "$dump"; then
        echo "!! $img is missing the SUSTAINED verdict -- the compositor block"
        echo "   did not compile in, or the loop change did not."
        bad=1
    fi
    # b474's own two lines. The loop banner carries the arena layout as text,
    # so an image whose allocation and whose base disagree is refused here
    # rather than producing a plausible log about the wrong memory.
    if ! grep -q "b474 loop: background once" "$dump"; then
        echo "!! $img does NOT carry the sustained-loop banner -- the frame"
        echo "   count, the arena base and the quad count are unstated, so a"
        echo "   run of four frames would read like a run of forty-eight."
        bad=1
    fi
    if ! grep -q "b474 sustain: %u frames in %u us, %u fps held" "$dump"; then
        echo "!! $img does NOT carry the sustained rate line -- the one number"
        echo "   this boot exists to produce did not compile in."
        bad=1
    fi
    # b474's own two lines, and they are the boot. `raw` is the loop timed with
    # the counts removed and `cost` is the difference measured inside one loop;
    # without them the image is b467 renamed and would re-derive the number it
    # was built to check.
    if ! grep -q "b474 raw: %u of %u frames uncounted" "$dump"; then
        echo "!! $img does NOT carry the uncounted-frame line -- the loop was"
        echo "   not timed with the instrument removed, so this boot would"
        echo "   repeat b467 and answer nothing."
        bad=1
    fi
    if ! grep -q "b474 cost: %u counted frames paid %u us more" "$dump"; then
        echo "!! $img does NOT carry the instrument-cost line -- the whole"
        echo "   difference this boot exists to measure is unobservable."
        bad=1
    fi
    if ! grep -q "b474 cadence: panel counts on 1 frame in %u" "$dump"; then
        echo "!! $img does NOT say how often the panel is counted -- the"
        echo "   sample rate is then unstated and '0 trails' would have no"
        echo "   denominator, which is the b440 WRAPPED mistake. (b468 put"
        echo "   this on the loop banner and the banner was cut mid-word.)"
        bad=1
    fi
    # b474's own two lines. `damage:` is the denominator for the verdict -- the
    # case counts -- and UNEXERCISED is the verdict that refuses to pass when a
    # case never ran. Without them a green run would say nothing about the
    # overlap this boot exists to test.
    if ! grep -q "b474 damage: %u disjoint, %u overlapping, %u teleport" "$dump"; then
        echo "!! $img does NOT carry the damage-case line -- the verdict would"
        echo "   have no way to say which moves it actually tested."
        bad=1
    fi
    # b474's own two lines: the four ladder points and the slope they fit.
    # Without them the image is b469 renamed and would re-measure the frame
    # instead of isolating the submission.
    # b474's own line, and its format changed: it now names the number of
    # BATCHES and prints the fence base and the poll target. Grepping for the
    # old wording is the b440 mistake -- a pattern that can never match says
    # "missing" about a line that is there.
    if ! grep -q "b474 batch: %u batches in %u frames" "$dump"; then
        echo "!! $img does NOT carry the batching line -- the one claim this"
        echo "   boot exists to make did not compile in."
        bad=1
    fi
    # b474's instrument check. `fragBad` going to zero is what proves the
    # fence was stale in b471; without this line the boot cannot separate
    # "the drain saved nothing" from "the instrument is still lying".
    if ! grep -q "b474 drain: %u us a batch against a %u us floor" "$dump"; then
        echo "!! $img does NOT carry the drain line -- the batch number would"
        echo "   be unverifiable, which is exactly b471's failure."
        bad=1
    fi
    if ! grep -q "THE FENCE IS STILL STALE" "$dump"; then
        echo "!! $img is missing the stale-fence verdict -- a batch that did"
        echo "   not wait for the pipe would read as a fast one."
        bad=1
    fi
    # b474: the reservation is 256 a rectangle, and a stream that outgrew it
    # must refuse rather than write into the ring.
    if ! grep -q "b474 batch: %u dwords for %u" "$dump"; then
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
    if ! grep -q "b474 ladder %u: %u submissions, %u fragments, %u us, %u wraps" "$dump"; then
        echo "!! $img does NOT carry the submission ladder -- the one"
        echo "   measurement this boot exists to produce did not compile in."
        bad=1
    fi
    if ! grep -q "b474 submit: %u us per submission" "$dump"; then
        echo "!! $img does NOT carry the slope line -- the ladder would print"
        echo "   four numbers with nothing that fits them."
        bad=1
    fi
    if ! grep -q "b474 UNEXERCISED" "$dump"; then
        echo "!! $img is missing UNEXERCISED -- a run where every move was"
        echo "   disjoint would pass as SUSTAINED and test nothing."
        bad=1
    fi
    if ! grep -q "b474 TRAILED" "$dump"; then
        echo "!! $img is missing TRAILED -- the failure this boot was built to"
        echo "   name would have no name, and a trail makes the frame time go"
        echo "   DOWN, so it reads as success."
        bad=1
    fi
    if ! grep -q "b474 SMEARED" "$dump"; then
        echo "!! $img is missing SMEARED -- an erase that failed would have"
        echo "   no name."
        bad=1
    fi
    if ! grep -q "b474 SPILLED" "$dump"; then
        echo "!! $img is missing SPILLED -- white outside the rectangle would"
        echo "   have no name."
        bad=1
    fi
    if ! grep -q "b474 background:" "$dump"; then
        echo "!! $img is missing the background line -- the once-only fill"
        echo "   did not compile in."
        bad=1
    fi
    if ! grep -q "b474 rate: " "$dump"; then
        echo "!! $img is missing the frame rate line -- the number this boot"
        echo "   exists to produce."
        bad=1
    fi
    if ! grep -q "b474 room:" "$dump"; then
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
    if ! grep -q "b474 rect: no room" "$dump"; then
        echo "!! $img is missing the named refusal -- a rectangle that never"
        echo "   ran would look like one that drew nothing."
        bad=1
    fi
    if ! grep -q "b474 NOT LONG ENOUGH" "$dump"; then
        echo "!! $img is missing NOT LONG ENOUGH -- a run that never wrapped"
        echo "   could not be told from one that wrapped and did not say so."
        bad=1
    fi
    if ! grep -q "b474 frame %u block %u" "$dump"; then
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
    # ---- b474: the display instrument. Every one of these is a line the boot
    # cannot be read without; a missing one is a stale package, and mkimages.sh
    # repackages without compiling.
    if ! grep -q "b474 pipes rgb0=%d vig0=%d dma0=%d active=%s scaler=%d flush=0x%x" "$dump"; then
        echo "!! $img is missing the pipe-selection line -- which pipe is active"
        echo "   and whether it has the scaler is the whole first question."
        bad=1
    fi
    if ! grep -q "b474 %s +%03x %08x %08x %08x %08x %08x %08x %08x %08x" "$dump"; then
        echo "!! $img is missing the register-block dump -- nothing about the MDP5"
        echo "   template compiled in, and the boot would answer nothing."
        bad=1
    fi
    if ! grep -q "b474 mdp %s active=%s scaler=%d flush=0x%x" "$dump"; then
        echo "!! $img is missing the inventory header -- the 'lk' and 'again'"
        echo "   copies could not be told apart."
        bad=1
    fi
    if ! grep -q "b474 swap %llu layers mask 0x%x" "$dump"; then
        echo "!! $img is missing the layer line -- does a second surface exist"
        echo "   is the question this boot exists to answer."
        bad=1
    fi
    if ! grep -q "b474 L%u en=%u id %u %ux%u bpr %u nz~%u" "$dump"; then
        echo "!! $img is missing the per-layer content line -- a layer id with no"
        echo "   count cannot tell a wallpaper from an empty surface."
        bad=1
    fi
    if ! grep -q "b474 rec +%03x" "$dump"; then
        echo "!! $img is missing the one-shot record dump -- the destination rects"
        echo "   of layers 1 and 2 are unknown and cannot be composed without them."
        bad=1
    fi
    if ! grep -q "b474 hwscale refused (%s)" "$dump"; then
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

if ! preflight out/b474-b1.img; then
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

echo "=== boot 1: flash b474, live capture ${LIVE_SECS}s ==="
if ! flash_boot out/b474-b1.img; then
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
