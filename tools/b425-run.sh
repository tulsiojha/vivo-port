# b425: the panel again -- a corrected fence budget and a colour that
# cannot be mistaken for anything else.
#
# b424 ANSWERED THE QUESTION IT WAS BUILT TO ASK. It pointed the render
# target at LK's framebuffer and wrote 0x80bfffff to 409,920 of 409,920
# dwords, and the user saw it without being told where to look: "the
# progress bar background was not black, some lighter tint of green/blue".
# 0x80bfffff as BGRA is R191 G255 B255 -- that tint, byte for byte. The RB's
# write path reaches scanout memory, and the last unknown between the port
# and a screen that changes is closed.
#
# TWO THINGS WERE STILL WRONG WITH THAT BOOT, AND NEITHER IS A HYPOTHESIS.
#
# 1. THE FENCE BUDGET. b424 printed `fences 3/4` and `NO VERDICT`. F3 sits
#    behind CP_WAIT_FOR_IDLE, which waits for the pipe, and
#    op2_c3_sysmem_run gives it 300 samples x 1 ms. The draw needed 2.6 s:
#
#      the RB clips each point to the TARGET, so cost is per target pixel
#      512 points x 4096 px  = 2.1 M fragments on 64x64   (~26 ms)
#      512 points x 410K px  = 210 M fragments on the panel (~2.6 s)
#      measured rate, b373: 1024 pts x 4096 px / 52 ms = ~81 M fragments/s
#
#    The count was still correct -- the `after` scan already read the whole
#    panel at 300 ms -- but the verdict line was silenced, and a boot that
#    cannot state its own verdict has to be argued about later. The wait is
#    extended to 8 s INSIDE the panel block, not in the shared helper:
#    changing the helper would move the budget under eight other callers.
#
# 2. THE COLOUR. 0x80bfffff is (1, 1, 0.75, 0.5) -- the probe values b387
#    and b421 chose so four DIFFERENT channels would prove the constant
#    file. Those probes are closed. This boot sets c0.z and c1.x to 1.0, so
#    the FS produces (1,1,1,1) = 0xffffffff = pure white, fully opaque.
#
#    Alpha 1.0 is the part that matters. A 50% alpha over an unknown
#    background is a blend, and a blend that comes out looking like the
#    background is a false negative. White at full alpha cannot be that.
#
# PRE-REGISTERED
#
#   geom64    fdim=0x00100040 info=0x00100008 binw=0x00000020 sc=0x003f003f
#       unchanged from b424 -- the indirection still reproduces the four
#       constants the file hardcoded, so the panel's four are still
#       trustworthy. If this line moved, nothing below is comparable.
#   geompan   fdim=0x00d581e0 info=0x00780008 binw=0x000000f0 sc=0x035501df
#
#   before    count of 0xffffffff. LK's image is dark, so this should be
#             small; if it is not, the before/after comparison weakens and
#             the boot says so rather than reading a large number as a fill.
#   extended wait N ms -> fences 4/4
#       the draw finished inside the new budget. N is the measurement: it
#       should land near 2,600 ms. A much smaller N means b373's rate was
#       pessimistic; N pinned at 8,000 means the draw is wedged and the
#       difference from b424 is that b424 gave up at 300.
#   after     409,920 of 409,920 dwords are 0xffffffff
#       the panel is the shader's colour, and the verdict fires this time.
#   later     still ~409,920 after 400 ms
#       nothing repaints inside the window. b424 read 409,726 here, the
#       194-dword difference being the draw still finishing -- with the
#       corrected budget that gap should close.
#
# THE SCREEN. b424's splash composited over the fill without clearing the
# background, which is why the progress bar's backdrop was cyan. The same
# compositing should now put the progress bar over WHITE. That is a visible
# prediction, and it is the check that the colour really came from the
# shader rather than from anything the boot drew itself.
#
# No control dword, no ladder, no wide draw, no confirmation. One submission
# per boot (b328, b339, b367).
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b425}"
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

SHOW='b425 TRACK A\|b425 geom64\|b425 geompan\|b425 before:\|b425 after:\|b425 later:\|b425 panel draw\|b425 fences\|b425 samples\|b425 THE PANEL\|b425 PARTIAL\|b425 AND IT\|b425 BUT IT\|b425 NO VERDICT\|b425 will not map\|C3D: groups\|C3D: stopped\|CB0 after draws'

preflight() {
    local img="$1" bad=0 dump=/tmp/b425-preflight.strings

    strings -a "$img" > "$dump" 2>/dev/null
    if [[ ! -s "$dump" ]]; then
        echo "!! could not read $img"; return 1
    fi

    if ! grep -q "op2_gpu=6143" "$dump"; then
        echo "!! $img does NOT carry op2_gpu=6143."
        echo "   Stage 2e (drawSysmem) only runs in the wide-draw configuration."
        bad=1
    fi
    if ! grep -q "b425 TRACK A" "$dump"; then
        echo "!! $img does NOT carry the b425 banner -- stale package."
        echo "   mkimages.sh repackages; it does not compile. Rebuild with"
        echo "   ./tools/build-xnu-msm8916.sh, then ./tools/mkimages.sh."
        bad=1
    fi
    if ! grep -q "b425 geom64" "$dump"; then
        echo "!! $img carries the banner but NOT the geometry control line --"
        echo "   the indirection did not compile in, so the 64x64 path is not"
        echo "   proved unchanged and no reading below is comparable to b424."
        bad=1
    fi
    if ! grep -q "b425 THE PANEL ACCEPTED THE DRAW" "$dump"; then
        echo "!! $img carries the banner but NOT the verdict strings."
        bad=1
    fi
    if ! grep -q "b425 THE PANEL DID NOT CHANGE" "$dump"; then
        echo "!! $img is missing the negative verdict -- the else branch did"
        echo "   not compile in, so a silent boot could not be told from one"
        echo "   whose verdict never printed."
        bad=1
    fi
    if ! grep -q "b425 later:" "$dump"; then
        echo "!! $img is missing the repaint reading -- the 400 ms re-scan did"
        echo "   not compile in, and the repaint question would go unanswered."
        bad=1
    fi
    if ! grep -q "b425 extended wait" "$dump"; then
        echo "!! $img is missing the extended-wait line -- the fence budget"
        echo "   fix did not compile in, and 4/4 would mean nothing."
        bad=1
    fi
    if ! grep -q "op2_maxboot=300" "$dump"; then
        echo "!! $img does NOT carry op2_maxboot=300 -- the cycle will not finish"
        echo "   inside the host's fastboot wait (b336's lesson, one layer out)."
        bad=1
    fi
    return $bad
}

if ! preflight out/b425-b1.img; then
    echo "!! preflight failed -- not flashing a known-wrong image"; exit 2
fi
echo "    preflight: op2_gpu=6143, op2_maxboot=300, b425 banner, geometry"
echo "    control, all four verdicts and the repaint reading all present"

echo "=== waiting for fastboot (up to ${WAIT_SECS:-900}s) ==="
if ! wait_fastboot "${WAIT_SECS:-900}"; then
    echo "!! no fastboot after ${WAIT_SECS:-900}s -- nothing flashed, nothing captured"
    exit 2
fi
echo "    fastboot is up"

echo "=== boot 1: flash b425, live capture ${LIVE_SECS}s ==="
if ! flash_boot out/b425-b1.img; then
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
