# b426: the point count IS the fragment budget. Eight, not 512.
#
# b425 put the whole panel white and it stayed white -- 409,920 of 409,920
# dwords 0xffffffff, twice, 400 ms apart. The screen changed and the colour
# was the shader's. But the boot still could not say so: `extended wait
# 8000 ms -> fences 3/4`, `samples 0/16`.
#
# EIGHT SECONDS WAS NOT A BUDGET PROBLEM, IT WAS AN EXPERIMENT PROBLEM.
# All 512 points land on the same corner (b422) and each covers the whole
# panel, so the FIRST point fills it. "The panel is full" proves one point
# completed and says nothing about the other 511. The draw really was still
# working:
#
#   512 points x 410K px = 210 M fragments
#   210 M / 8 s < 26 M/s, against b373's 81 M/s on a private buffer --
#   writing memory the display pipe is reading concurrently is ~3x slower
#
# 512 oversized points on a 480x854 target is 512x redundant work. The count
# is the fragment budget, and it should be the smallest value known to produce
# fragments at all:
#
#   b390: ONE index produces NO fragments -- so 1 is out
#   b422: exactly one fragment per point at 512 -- so the mechanism is per
#         point, and 8 is comfortably above the degenerate case
#   8 x 410K = 3.3 M fragments = ~41 ms at 81 M/s, ~125 ms at 26 M/s
#
# Both fit inside the 300 ms the shared helper allows, so this boot should
# not need the extended wait -- and the extended wait stays in the code so
# that "it did not need it" is a printed absence rather than an assumption.
#
# ONE VARIABLE: A306_D4_POINTS_HALF -> A306_D4_POINTS_PANEL (512 -> 8).
# The target, the geometry, the colour and the stream are b425's.
#
# PRE-REGISTERED
#
#   geom64   fdim=0x00100040 info=0x00100008 binw=0x00000020 sc=0x003f003f
#       unchanged again. If this line moves, the indirection broke and
#       nothing below is comparable to b425.
#   no "extended wait" line
#       fences landed inside 300 ms, so the 2.6 s / 8 s readings in b424 and
#       b425 were the redundant points and nothing else.
#   fences 4/4, samples NONZERO
#       the stream reached CP_WAIT_FOR_IDLE's far side, so ZPASS_DONE ran and
#       the sample counter -- dead on the panel path since b424 -- is live
#       again. Its value should be ~8 x 410K if it counts fragments, which is
#       the first independent check of the 26 M/s estimate.
#   after   409,920 of 409,920 dwords 0xffffffff
#       the panel is still the shader's colour with 64x less work.
#   later   the same
#       nothing repaints inside 400 ms.
#   THE PANEL ACCEPTED THE DRAW ... AND IT STAYED
#       the verdict fires for the first time on the panel path. This is the
#       line that makes the result self-declaring instead of argued.
#
#   still 3/4 with the extended wait
#       then the wait is NOT about fragment volume and the wedge is real --
#       a different experiment, and a more interesting one.
#
# No control dword, no ladder, no wide draw, no confirmation. One submission
# per boot (b328, b339, b367).
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b426}"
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

SHOW='b426 TRACK A\|b426 extended wait\|b426 geom64\|b426 geompan\|b426 before:\|b426 after:\|b426 later:\|b426 panel draw\|b426 fences\|b426 samples\|b426 THE PANEL\|b426 PARTIAL\|b426 AND IT\|b426 BUT IT\|b426 NO VERDICT\|b426 will not map\|C3D: groups\|C3D: stopped\|CB0 after draws'

preflight() {
    local img="$1" bad=0 dump=/tmp/b426-preflight.strings

    strings -a "$img" > "$dump" 2>/dev/null
    if [[ ! -s "$dump" ]]; then
        echo "!! could not read $img"; return 1
    fi

    if ! grep -q "op2_gpu=6143" "$dump"; then
        echo "!! $img does NOT carry op2_gpu=6143."
        echo "   Stage 2e (drawSysmem) only runs in the wide-draw configuration."
        bad=1
    fi
    if ! grep -q "b426 TRACK A" "$dump"; then
        echo "!! $img does NOT carry the b426 banner -- stale package."
        echo "   mkimages.sh repackages; it does not compile. Rebuild with"
        echo "   ./tools/build-xnu-msm8916.sh, then ./tools/mkimages.sh."
        bad=1
    fi
    if ! grep -q "b426 geom64" "$dump"; then
        echo "!! $img carries the banner but NOT the geometry control line --"
        echo "   the indirection did not compile in, so the 64x64 path is not"
        echo "   proved unchanged and no reading below is comparable to b425."
        bad=1
    fi
    if ! grep -q "b426 THE PANEL ACCEPTED THE DRAW" "$dump"; then
        echo "!! $img carries the banner but NOT the verdict strings."
        bad=1
    fi
    if ! grep -q "b426 THE PANEL DID NOT CHANGE" "$dump"; then
        echo "!! $img is missing the negative verdict -- the else branch did"
        echo "   not compile in, so a silent boot could not be told from one"
        echo "   whose verdict never printed."
        bad=1
    fi
    if ! grep -q "b426 later:" "$dump"; then
        echo "!! $img is missing the repaint reading -- the 400 ms re-scan did"
        echo "   not compile in, and the repaint question would go unanswered."
        bad=1
    fi
    if ! grep -q "b426 extended wait" "$dump"; then
        echo "!! $img is missing the extended-wait line -- the fence budget"
        echo "   fix did not compile in, and 4/4 would mean nothing."
        bad=1
    fi
    if ! grep -q "b426 extended wait" "$dump"; then
        echo "!! $img is missing the extended-wait line -- either the fence"
        echo "   budget fix is gone, or the label moved and SHOW cannot see it."
        bad=1
    fi
    if ! grep -q "op2_maxboot=300" "$dump"; then
        echo "!! $img does NOT carry op2_maxboot=300 -- the cycle will not finish"
        echo "   inside the host's fastboot wait (b336's lesson, one layer out)."
        bad=1
    fi
    return $bad
}

if ! preflight out/b426-b1.img; then
    echo "!! preflight failed -- not flashing a known-wrong image"; exit 2
fi
echo "    preflight: op2_gpu=6143, op2_maxboot=300, b426 banner, geometry"
echo "    control, all four verdicts and the repaint reading all present"

echo "=== waiting for fastboot (up to ${WAIT_SECS:-900}s) ==="
if ! wait_fastboot "${WAIT_SECS:-900}"; then
    echo "!! no fastboot after ${WAIT_SECS:-900}s -- nothing flashed, nothing captured"
    exit 2
fi
echo "    fastboot is up"

echo "=== boot 1: flash b426, live capture ${LIVE_SECS}s ==="
if ! flash_boot out/b426-b1.img; then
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
