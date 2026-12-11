# b453: THE COMPOSITOR -- A FRAME IS TWO SMALL RECTANGLES.
#
# b452 established the cost model: 139 us + 0.0524 us per fragment, three
# points collinear to 0.12%, so a 30 x 44 rectangle is 208 us of GPU time and
# a full screen is 21,632 us. Everything before this measured ONE draw. This
# is the first block that draws a FRAME the way a UI has to.
#
#   background   one full-screen fill, black, paid ONCE
#   frames       8, each erasing the block where it was and drawing it where
#                it now is, stepping 40 px right along y = 200
#
# y = 200 is not arbitrary: it is above the console box (r360-479), so the
# three band counts below can say "untouched" and mean it. A region the
# kernel console paints into cannot make that claim -- b450 lost 315 dwords
# to exactly that.
#
# The new capability is op2_c3_panel_rect: a quad from (x0,y0) to (x1,y1)
# with no scissor in the stream. panel_fill can only draw from the origin,
# which is right for testing clipping and useless for a dirty rectangle. The
# geometry is 1:1 and the fill rule is top-left, so the fragment count is
# (x1-x0)*(y1-y0) -- a product computable before the draw.
#
# PRE-REGISTERED
#
#   background  409,920 fragments, ~21,600 us
#   each frame  2 x 1,320 = 2,640 fragments, two submissions, ~560 us
#               (the animation's 281 us per submission)
#   every frame the new rectangle holds exactly 1,320 white dwords, the old
#               one 0, and the only white in rows 100..299 is the block
#   after       rows 0..99 and 300..340 are still 0 white; the first slot is
#               0; the final block is at x = 360
#
#   COMPOSED  all of the above. The screen is a canvas: a frame costs two
#             small draws and leaves the rest of the panel alone.
#   SMEARED   the first slot is not 0 -- the erase did not land.
#   SPILLED   white outside the block's rectangle -- the quad is not the size
#             the fill rule says.
#   FRAMES FAILED  a frame's fences or fragments were short; the per-frame
#             lines name which.
#   NO BACKGROUND  the full-screen fill did not land, so nothing below is a
#             compositor test.
#
# The wedge instruments (walker, revive) and the whole b452 fill block ride
# along unchanged: this boot is also the sixth clean boot of the no-halt
# commit path if nothing wedges.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b453}"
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
    echo "    (device left as-is; b453 submits twice, so a wedge is possible)"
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

SHOW='b453 ALL TWELVE\|b453 vb\|b453 geom64\|b453 geompan\|b453 before:\|b453 after:\|b453 later:\|b453 probes:\|b453 panel draw\|b453 extended wait\|b453 fences\|b453 samples\|b453 NO VERDICT\|b453 NOTHING DREW\|b453 ALL TWELVE SOLID\|b453 ELSEWHERE\|will not map\|b453 sub2\|b453 after2:\|b453 probes bar1\|b453 TWO DRAWS\|b453 FENCES BUT NO PIXELS\|b453 SECOND WEDGED\|b453 PARTIAL\|b453 anim:\|b453 frame\|b453 after3:\|b453 MOTION\|b453 TRAIL\|b453 STALLED\|b453 wrap:\|b453 wrap \|b453 scissor\|b453 fill\|b453 fit\|b453 CLIPPED\|b453 compose:\|b453 background:\|b453 rate: \|b453 COMPOSED\|b453 SMEARED\|b453 SPILLED\|b453 FRAMES FAILED\|b453 NO BACKGROUND\|b453 cp:\|b453 walk:\|b453 pk\|b453 revive\|b453 IGNORED\|b453 STALLED\|b453 primitives\|b453 rate anim\|b453 rate wrap\|b453 after4:\|b453 WRAPPED\|b453 NO WRAP\|b453 STALE\|VFD_INDEX_MAX\|C3D: groups\|C3D: stopped'

preflight() {
    local img="$1" bad=0 dump=/tmp/b453-preflight.strings

    strings -a "$img" > "$dump" 2>/dev/null
    if [[ ! -s "$dump" ]]; then
        echo "!! could not read $img"; return 1
    fi

    if ! grep -q "op2_gpu=6143" "$dump"; then
        echo "!! $img does NOT carry op2_gpu=6143."
        echo "   Stage 2e (drawSysmem) only runs in the wide-draw configuration."
        bad=1
    fi
    if ! grep -q "b453 ALL TWELVE" "$dump"; then
        echo "!! $img does NOT carry the b453 banner -- stale package."
        echo "   mkimages.sh repackages; it does not compile."
        bad=1
    fi
    if ! grep -q "b453 geom64" "$dump"; then
        echo "!! $img carries the banner but NOT the geometry control line --"
        echo "   the indirection did not compile in, so the 64x64 path is not"
        echo "   proved unchanged and no reading below is comparable."
        bad=1
    fi
    if ! grep -q "b453 ALL TWELVE SOLID" "$dump"; then
        echo "!! $img is missing the positive verdict -- the box check did"
        echo "   not compile in."
        bad=1
    fi
    if ! grep -q "b453 ELEVEN AND A RING" "$dump"; then
        echo "!! $img is missing the negative verdict -- a boot that left the"
        echo "   vertex at dw 0 could not be told from one whose verdict"
        echo "   never printed."
        bad=1
    fi
    if ! grep -q "b453 vb" "$dump"; then
        echo "!! $img is missing the vertex-page line -- the buffer this boot"
        echo "   fetches from never compiled in, so nothing below is a test of"
        echo "   the fetch."
        bad=1
    fi
    if ! grep -q "b453 probes:" "$dump"; then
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
    if ! grep -q "b453 after:" "$dump"; then
        echo "!! $img is missing the bounding-box line -- the scan that makes"
        echo "   'where' answerable did not compile in."
        bad=1
    fi
    if ! grep -q "b453 sub2 predicted" "$dump"; then
        echo "!! $img does NOT carry the sub-2 prediction line -- the second"
        echo "   submission did not compile in, so the image is b433 with a new"
        echo "   name and this boot would re-answer a settled question."
        bad=1
    fi
    if ! grep -q "b453 TWO DRAWS" "$dump"; then
        echo "!! $img is missing the positive verdict for the second draw."
        bad=1
    fi
    if ! grep -q "b453 SECOND WEDGED" "$dump"; then
        echo "!! $img is missing the negative verdict -- a second submission"
        echo "   that hangs could not be told from one that never ran."
        bad=1
    fi
    if ! grep -q "b453 after2:" "$dump"; then
        echo "!! $img is missing the second scan line -- the measurement the"
        echo "   second submission exists to produce."
        bad=1
    fi
    if ! grep -q "b453 anim:" "$dump"; then
        echo "!! $img does NOT carry the animation banner -- the loop did not"
        echo "   compile in, so the image is b438 renamed."
        bad=1
    fi
    if ! grep -q "b453 MOTION" "$dump"; then
        echo "!! $img is missing the positive verdict for the animation."
        bad=1
    fi
    if ! grep -q "b453 TRAIL" "$dump"; then
        echo "!! $img is missing the trail verdict -- an erase that failed"
        echo "   inside the loop could not be told from one that worked."
        bad=1
    fi
    if ! grep -q "b453 after3:" "$dump"; then
        echo "!! $img is missing the post-loop scan."
        bad=1
    fi
    if ! grep -q "b453 wrap:" "$dump"; then
        echo "!! $img does NOT carry the wrap banner -- the wrap block did not"
        echo "   compile in, so the image is b439 renamed."
        bad=1
    fi
    if ! grep -q "b453 wrap %u" "$dump"; then
        echo "!! $img is missing the per-lap line. Note the pattern is"
        echo "   'wrap %u', not 'wrap 0': the lap number is an argument, so a"
        echo "   filter looking for a digit would never match and would hide"
        echo "   the one line that says what RPTR settled on."
        bad=1
    fi
    if ! grep -q "b453 WRAPPED" "$dump"; then
        echo "!! $img is missing the positive wrap verdict."
        bad=1
    fi
    if ! grep -q "b453 NO WRAP" "$dump"; then
        echo "!! $img is missing the RPTR-monotonic verdict -- a wrap that was"
        echo "   refused could not be told from one that never ran."
        bad=1
    fi
    if ! grep -q "b453 STALE" "$dump"; then
        echo "!! $img is missing the stale-walk verdict -- the b316 failure"
        echo "   mode would have no name in the log."
        bad=1
    fi
    if ! grep -q "b453 after4:" "$dump"; then
        echo "!! $img is missing the post-wrap scan."
        bad=1
    fi
    if ! grep -q "b453 rate anim" "$dump"; then
        echo "!! $img is missing the animation rate line -- the timing did"
        echo "   not compile in, so this boot measures nothing."
        bad=1
    fi
    if ! grep -q "b453 rate wrap" "$dump"; then
        echo "!! $img is missing the wrap rate line -- lap 2's cost cannot be"
        echo "   compared with lap 1's."
        bad=1
    fi
    if ! grep -q "b453 primitives" "$dump"; then
        echo "!! $img is missing the primitives line -- this boot would"
        echo "   measure the pixels again and learn nothing about the 2 ms."
        bad=1
    fi
    if ! grep -q "b453 fill" "$dump"; then
        echo "!! $img is missing the fill lines -- the fill block did not"
        echo "   compile in, so this boot measures only what b446 did."
        bad=1
    fi
    if ! grep -q "b453 CLIPPED" "$dump"; then
        echo "!! $img is missing the CLIPPED verdict."
        bad=1
    fi
    if ! grep -q "b453 IGNORED" "$dump"; then
        echo "!! $img is missing the IGNORED verdict -- a scissor that does"
        echo "   not clip could not be told from one that never ran."
        bad=1
    fi
    if ! grep -q "b453 ELSEWHERE" "$dump"; then
        echo "!! $img is missing the ELSEWHERE verdict -- a clip that landed"
        echo "   in the wrong place would have no name."
        bad=1
    fi
    if ! grep -q "b453 cp:" "$dump"; then
        echo "!! $img is missing the CP register line -- the wptr_delay"
        echo "   reading that answers the race question did not compile in,"
        echo "   so this boot would repeat b449 and settle nothing."
        bad=1
    fi
    if ! grep -q "b453 walk:" "$dump"; then
        echo "!! $img is missing the WALKER verdict -- the wedge instrument"
        echo "   did not compile in, so a hang would cost a boot and say"
        echo "   nothing again."
        bad=1
    fi
    if ! grep -q "b453 pk%u off" "$dump"; then
        echo "!! $img is missing the per-packet lines -- the walker would"
        echo "   print a verdict with no boundaries to back it."
        bad=1
    fi
    if ! grep -q "b453 revive 1:" "$dump"; then
        echo "!! $img is missing revive stage 1 -- a wedge could not be"
        echo "   told from an unrecoverable wedge."
        bad=1
    fi
    if ! grep -q "b453 revive 2:" "$dump"; then
        echo "!! $img is missing revive stage 2 -- the halt/unhalt retry"
        echo "   did not compile in."
        bad=1
    fi
    if ! grep -q "TRUNCATED at offset %u before rptr" "$dump"; then
        echo "!! $img is missing the TRUNCATED verdict -- a capped walk would"
        echo "   print INSIDE A PACKET and be read as a fetch fault."
        bad=1
    fi
    if ! grep -q "b453 fill 3" "$dump"; then
        echo "!! $img is missing the third fill -- without it this boot has"
        echo "   two points again and cannot separate a fixed cost from a"
        echo "   poll artifact."
        bad=1
    fi
    if ! grep -q "b453 fit:" "$dump"; then
        echo "!! $img is missing the fit line -- the slope and intercept the"
        echo "   boot exists to produce."
        bad=1
    fi
    if ! grep -q "b453 COMPOSED" "$dump"; then
        echo "!! $img is missing the COMPOSED verdict -- the compositor block"
        echo "   did not compile in."
        bad=1
    fi
    if ! grep -q "b453 SMEARED" "$dump"; then
        echo "!! $img is missing SMEARED -- an erase that failed would have"
        echo "   no name."
        bad=1
    fi
    if ! grep -q "b453 SPILLED" "$dump"; then
        echo "!! $img is missing SPILLED -- white outside the rectangle would"
        echo "   have no name."
        bad=1
    fi
    if ! grep -q "b453 background:" "$dump"; then
        echo "!! $img is missing the background line -- the once-only fill"
        echo "   did not compile in."
        bad=1
    fi
    if ! grep -q "b453 rate: " "$dump"; then
        echo "!! $img is missing the frame rate line -- the number this boot"
        echo "   exists to produce."
        bad=1
    fi
    if ! grep -q "op2_maxboot=300" "$dump"; then
        echo "!! $img does NOT carry op2_maxboot=300 -- the cycle will not finish"
        echo "   inside the host's fastboot wait (b336's lesson, one layer out)."
        bad=1
    fi
    return $bad
}

if ! preflight out/b453-b1.img; then
    echo "!! preflight failed -- not flashing a known-wrong image"; exit 2
fi
echo "    preflight: op2_gpu=6143, op2_maxboot=300, b453 banner, bar geometry, probes"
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

echo "=== boot 1: flash b453, live capture ${LIVE_SECS}s ==="
if ! flash_boot out/b453-b1.img; then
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
