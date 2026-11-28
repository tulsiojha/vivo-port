# b424: TRACK A -- the panel is the render target.
#
# Every draw this project has ever submitted rendered into a buffer it owns.
# The chain on that buffer is complete: the constant block arrives (b420), the
# fragment shader runs (b396), the RB stores per pixel at the right address
# (b391), and the value is the shader's own (b421/b423). What has never been
# tested is the step after that -- whether the memory the RB writes is memory
# the display pipe reads.
#
# That is not answerable by comparing registers, and it is the last unknown
# between here and a screen that changes. It is also cheap, because the
# address is already known from OP2Framebuffer's own log line:
#
#   OP2 FB: msm8916 scanout ON 480x854 stride=1920 at 0x83200000
#   OP2 FB: fPixels=0xfffffff003629000 fPhys=0x83200000
#
# So this boot points RB_MRT[0].BUF_BASE at 0x83200000, sets the pitch to 1920
# and the target to 480x854, and keeps the oversized point. The display is not
# re-pointed -- the pipe stays exactly as OP2Framebuffer configured it -- so
# "the panel changed" has one possible author: the draw.
#
# WHY THE OVERSIZED POINT COMES BACK
# b422 set 1.0 px to make the vertex position observable, and it worked: one
# dword, at dw 0, i.e. the target's top-left corner. That is the measurement
# this boot does not want. 4092 px from that same corner covers x 0..4091 and
# y 0..4091, clipped to 480x854, which is the whole panel. Coverage is the
# reason (b361 used it for the same reason); the corner position is b422's
# measurement; together they fill the panel with no viewport change at all.
#
# ONE INDIRECTION, AND ITS OWN CONTROL
# The stream described its target in five places (FBDIM, BUF_INFO's pitch,
# RENDER_CONTROL's BIN_WIDTH, and both scissors), all compile-time constants
# for 64x64. Retargeting by editing those macros would also move the ladder,
# the wide scan, the row dump and A306_TGT_CENTRE_DW -- i.e. change the
# control to measure the subject. So they are computed from a struct now, and
# the boot prints both geometries before it draws:
#
#   geom64   fdim=0x00100040 info=0x00100008 binw=0x00000020 sc=0x003f003f
#   geompan  fdim=0x00d581e0 info=0x00780008 binw=0x000000f0 sc=0x035501df
#
# The first line is the control. Those four numbers are what this file
# hardcoded until b424, so if they still read that way the indirection is
# identity-preserving and the panel's four are trustworthy. If they do not,
# the indirection broke and nothing below is comparable to b423.
#
# PRE-REGISTERED, four readings of the same 1.6 MB
#
#   before          count of dwords equal to 0x80bfffff. LK's image is the
#                   baseline, so a count near zero is the control.
#   after           the same count, immediately after the draw.
#   after 400 ms    the same count again. Six vsync periods at 15 Hz.
#
#   ~all 409,920 dwords are 0x80bfffff, up from ~0
#       THE PANEL ACCEPTED THE DRAW. The RB's write path reaches scanout
#       memory, Track A is closed, and the screen has changed.
#   the same, and 400 ms later still the same
#       nothing repaints the panel in this window, so a one-shot fill is
#       visible. present() is not in the path yet.
#   the same, and 400 ms later fallen back
#       something writes the panel after the draw. The fill is real and
#       cannot be seen, and the next boot has to re-issue it per frame.
#   partial, with the changed region 480 wide
#       the RB wrote, and the pitch or the scissor is wrong. The row dump
#       names which.
#   count does not move, fences 4/4, me=0
#       the RB does not reach 0x83200000. Every fragment conclusion above
#       stands and the fault is the ADDRESS, not the pipeline: either the
#       VBIF aperture does not cover the bootloader's framebuffer, or that
#       memory is not where the pipe says it is.
#   fences <4/4
#       no verdict. The stream stopped; the fence count says where.
#
# WHAT IS DELIBERATELY NOT HERE
# No control dword. Every wide draw since b377 wrote one by CP_MEM_WRITE
# ahead of the draw, but a fill that covers the panel overwrites it, and a
# fill that does not cover the panel would then leave a surviving control
# dword as a second thing that changed. The submission's four fences are the
# control instead: they prove the CP executed this stream, and the RB's store
# is the only remaining author of a change in the panel.
#
# No ladder, no wide draw, no confirmation. One submission per boot (b328,
# b339, b367). drawSysmem() returns immediately after the panel verdict.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b424}"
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
    echo "    (device left as-is; there is one submission this boot, not two)"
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

SHOW='b424 TRACK A\|b424 geom64\|b424 geompan\|b424 before:\|b424 after:\|b424 later:\|b424 panel draw\|b424 fences\|b424 samples\|b424 THE PANEL\|b424 PARTIAL\|b424 AND IT\|b424 BUT IT\|b424 NO VERDICT\|b424 will not map\|C3D: groups\|C3D: stopped\|CB0 after draws'

preflight() {
    local img="$1" bad=0 dump=/tmp/b424-preflight.strings

    strings -a "$img" > "$dump" 2>/dev/null
    if [[ ! -s "$dump" ]]; then
        echo "!! could not read $img"; return 1
    fi

    if ! grep -q "op2_gpu=6143" "$dump"; then
        echo "!! $img does NOT carry op2_gpu=6143."
        echo "   Stage 2e (drawSysmem) only runs in the wide-draw configuration."
        bad=1
    fi
    if ! grep -q "b424 TRACK A" "$dump"; then
        echo "!! $img does NOT carry the b424 banner -- stale package."
        echo "   mkimages.sh repackages; it does not compile. Rebuild with"
        echo "   ./tools/build-xnu-msm8916.sh, then ./tools/mkimages.sh."
        bad=1
    fi
    if ! grep -q "b424 geom64" "$dump"; then
        echo "!! $img carries the banner but NOT the geometry control line --"
        echo "   the indirection did not compile in, so the 64x64 path is not"
        echo "   proved unchanged and no reading below is comparable to b423."
        bad=1
    fi
    if ! grep -q "b424 THE PANEL ACCEPTED THE DRAW" "$dump"; then
        echo "!! $img carries the banner but NOT the verdict strings."
        bad=1
    fi
    if ! grep -q "b424 THE PANEL DID NOT CHANGE" "$dump"; then
        echo "!! $img is missing the negative verdict -- the else branch did"
        echo "   not compile in, so a silent boot could not be told from one"
        echo "   whose verdict never printed."
        bad=1
    fi
    if ! grep -q "b424 later:" "$dump"; then
        echo "!! $img is missing the repaint reading -- the 400 ms re-scan did"
        echo "   not compile in, and the repaint question would go unanswered."
        bad=1
    fi
    if ! grep -q "op2_maxboot=300" "$dump"; then
        echo "!! $img does NOT carry op2_maxboot=300 -- the cycle will not finish"
        echo "   inside the host's fastboot wait (b336's lesson, one layer out)."
        bad=1
    fi
    return $bad
}

if ! preflight out/b424-b1.img; then
    echo "!! preflight failed -- not flashing a known-wrong image"; exit 2
fi
echo "    preflight: op2_gpu=6143, op2_maxboot=300, b424 banner, geometry"
echo "    control, all four verdicts and the repaint reading all present"

echo "=== waiting for fastboot (up to ${WAIT_SECS:-900}s) ==="
if ! wait_fastboot "${WAIT_SECS:-900}"; then
    echo "!! no fastboot after ${WAIT_SECS:-900}s -- nothing flashed, nothing captured"
    exit 2
fi
echo "    fastboot is up"

echo "=== boot 1: flash b424, live capture ${LIVE_SECS}s ==="
if ! flash_boot out/b424-b1.img; then
    echo "!! could not flash - NOT capturing (a stale ring would lie)"; exit 2
fi
fb fastboot reboot >/dev/null 2>&1
rm -f "/tmp/${TAG}-live.log"
python3 tools/m2-capture.py "$LIVE_SECS" "/tmp/${TAG}-live.log" >/dev/null 2>&1
echo "    /tmp/${TAG}-live.log: $(wc -c < "/tmp/${TAG}-live.log") bytes"

echo "    --- boot 1: geometry control, then the four readings ---"
grep -a "$SHOW" "/tmp/${TAG}-live.log" 2>/dev/null | tr -d '\r' | sed 's/^/    /'

echo "=== boot 2: ring replay, capture ${RING_SECS}s from the same port ==="
rm -f "/tmp/${TAG}-ring.log"
python3 tools/m2-capture.py "$RING_SECS" "/tmp/${TAG}-ring.log" >/dev/null 2>&1
echo "    /tmp/${TAG}-ring.log: $(wc -c < "/tmp/${TAG}-ring.log") bytes"

echo "    --- boot 2: the same lines, from the replay ---"
grep -a "$SHOW" "/tmp/${TAG}-ring.log" 2>/dev/null | tr -d '\r' | sed 's/^/    /' | head -40

echo "done"
