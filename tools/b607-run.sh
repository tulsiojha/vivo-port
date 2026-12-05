#!/bin/bash
#
# b607 -- THE MILESTONE BUILD. Not a bisect step: the scale is back, delivered
# from a different frame.
#
# WHERE THIS COMES FROM
#
#   b603  pv + state + scale INLINE in drawPrepare() + gate term   PANIC x2
#   b606  pv + state + scale INLINE in drawPrepare()              PANIC x1
#   b605  pv + state                                              BOOT x2
#   b604  none of it                                              BOOT x1
#
#   b605's repeat (tools/b605b-run.sh, out/b605b-live.log) made the boot side
#   n=2, so the table stands.
#
# WHAT b606 PROVED, WHICH IS NOT WHAT IT LOOKED LIKE
#
#   The inline block is fatal WITHOUT EVER RUNNING. Its gate is
#   `gOP2BandVar != 0U`; that flag is assigned only in draw_band (:22241); and
#   the band is drawn after the whole arm sweep (b605's sweep ends at log line
#   5022, the first `b603 VAR` is at 5203). During the arms the gate was false.
#   b606 still died, at arm 1, BEFORE the `b584 C arm` line at :6546 -- which
#   sits EARLIER in drawPrepare() than the block did. The faulting code's
#   source is identical in b605, which boots, so only the compiled function
#   differs. Frame size or register allocation, not logic.
#
#   Therefore "re-implement the body without the c[] write and without the
#   static" was the wrong fix, and b606's runner says so in a post-run note.
#   Rewriting a body that never executed tests nothing.
#
# WHAT b607 CHANGES -- ONE THING: WHERE THE BLOCK LIVES
#
#   The block is now `op2_c3_band_scale(uint32_t *)`, a static function marked
#   `__attribute__((noinline))`, defined above drawPrepare(). drawPrepare()
#   contributes a compare and a call. The float divides, the function-local
#   `saidScale` and the vararg IOLog are in that function's own frame.
#
#   Verified in the build, not assumed: the kernel carries the helper as a
#   DISTINCT symbol `__ZL17op2_c3_band_scalePj` at 0xfffffff00773d5e8, and
#   `saidScale` moved with it to `__ZZL17op2_c3_band_scalePjE9saidScale`. If
#   the compiler had folded it back, that symbol would not exist and this
#   would be b606 with a different source layout.
#
# THE IDENTIFICATION PROBLEM, STATED BECAUSE IT IS REAL
#
#   b607 emits NO new string. It carries the SAME three markers as b603 and
#   b606 -- "b603 VAR", "b603 LINK" AND "b603 SCALE" -- so no string check can
#   tell them apart, and the helper's name is not in the image's strings
#   either. **The sha256 IS the identity.**
#     b607 = 15cbf2c4526562e2cf0610e0b2aba842ec61dd790804c6d65209de0ec4e39f3e
#     b606 = ab7592c6bb3c745a01ae34a34f4ee70a0dc6d4f331b49b8b2b49050c6a64917f
#     b603 = 3d916b6fdc13a9aa8c1c1d8ba3360780e7148d82375e1911cffdb737765bbc1c
#   b603 and b606 both PANIC. Flashing either instead of b607 would produce a
#   panic that looks like a b607 result, which is the worst possible outcome.
#
# THE PREDICTION, WRITTEN BEFORE THE FLASH
#
#   b607 BOOTS
#     -> presence in drawPrepare() was the whole problem. The varying path is
#        COMPLETE for the first time: the FS reads r1, scales by c0.x/c0.y and
#        samples. Then the band round runs and (K) is run on this capture,
#        against its ORIGINAL numbers: other 158976 (white, cols 0..620) +
#        zero 158976 (black, 621..1241) + ours 317952 = 635904, with
#        c0x 0x3a5310e7 and c0y 0x3b800000.
#   b607 PANICS with x0 0xfffffff007005490 / x2 0xfffffff00760cc1c
#     -> even a CALL to new code from this function is fatal. Then the fault is
#        not the block's arithmetic and not its frame: it is the function, or
#        gOP2BandVar itself. That is a different question in kind, and the next
#        build would have to answer it rather than continue the ladder.
#   A DIFFERENT panic point, or a shim-only capture
#     -> a third outcome, recorded as one. A shim-only capture is a null about
#        the boot and is classified by SESSION COUNT, never by its size.
#
# WHEN (K) RUNS, AND WHEN IT REFUSES
#
#   (K) runs only if this boot reached the band round AND printed a SCALE line
#   AND drew something into the sentinel. Otherwise the runner says which
#   precondition failed and does not run it -- (K) predicting a split from a
#   capture with no band in it would be an absence reported as a result.
#
TAG="${1:-b607}"
LIVE_SECS="${2:-240}"
RECOVERY="out/recovery-b1.img"
IMG="out/b607-b1.img"

FB="./tools/platform-tools/fastboot"
[[ -x "$FB" ]] || FB="/opt/homebrew/bin/fastboot"
[[ -x "$FB" ]] || FB="fastboot"

fb() { perl -e 'alarm 120; exec @ARGV' "$@" 2>&1; }

wait_fastboot() {
    local i out
    for i in $(seq 1 "${1:-400}"); do
        if out=$(fb "$FB" devices 2>/dev/null); then
            case "$out" in
            *fastboot*) return 0 ;;
            esac
        fi
        sleep 1
    done
    return 1
}

recover() {
    echo
    echo "!! INTERRUPTED -- flashing the known-good image"
    if [[ -f "$RECOVERY" ]]; then
        fb "$FB" flash boot "$RECOVERY" >/dev/null 2>&1
        fb "$FB" reboot >/dev/null 2>&1
        echo "   recovery flashed and rebooted"
    else
        echo "   !! $RECOVERY missing -- the phone is on the experiment image"
    fi
    exit 130
}
trap recover INT TERM

preflight() {
    local img="$1" bad=0 dump=/tmp/b607-preflight.strings
    local want_sha="15cbf2c4526562e2cf0610e0b2aba842ec61dd790804c6d65209de0ec4e39f3e"
    local got_sha
    got_sha=$(shasum -a 256 "$img" 2>/dev/null | cut -d' ' -f1)
    if [[ "$got_sha" != "$want_sha" ]]; then
        echo "!! $img is not the image this runner was written for."
        echo "   want $want_sha  (b607)"
        echo "   got  ${got_sha:-<unreadable>}"
        case "$got_sha" in
        ab7592c6*) echo "   that is b606 -- IT PANICS. Refusing." ;;
        3d916b6f*) echo "   that is b603 -- IT PANICS. Refusing." ;;
        5254d514*) echo "   that is b605 -- no scale at all, not this build." ;;
        esac
        return 1
    fi

    strings -a "$img" > "$dump" 2>/dev/null
    if [[ ! -s "$dump" ]]; then
        echo "!! could not read $img"; return 1
    fi

    if ! grep -q "metal=2" "$dump"; then
        echo "!! no metal=2"; bad=1
    fi
    if ! grep -q "cpus=2" "$dump"; then
        echo "!! no cpus=2 -- the phone will boot-loop at ~6 s"; bad=1
    fi
    if grep -q "op2fb_bands=1" "$dump"; then
        echo "!! op2fb_bands=1 would paint over the band"; bad=1
    fi
    local gpuarg
    gpuarg=$(grep -ao "op2_gpu=[0-9]*" "$dump" | head -1 | cut -d= -f2)
    if [[ "$gpuarg" != "2047" ]]; then
        echo "!! op2_gpu=${gpuarg:-none}, want 2047"; bad=1
    fi
    # op2gt is load-bearing: without it the image passes every other check and
    # boots with NO BAND AT ALL. mkimages.sh's default cmdline lacks it, so
    # this is the check that catches a build packaged without CMDLINE=.
    if ! grep -qF "op2gt=1" "$dump"; then
        echo "!! no op2gt=1 -- this image would boot with no band. Refusing."
        bad=1
    fi

    # ALL THREE markers: this is the build where the scale is back.
    local t
    for t in "b603 VAR %ux%u -- the FS reads the varying" \
             "b603 LINK VS_OUT0" \
             "b603 SCALE c0x"; do
        if ! grep -qF "$t" "$dump"; then
            echo "!! missing \"$t\" -- not b607"; bad=1
        fi
    done
    for t in "b602 CLIP %ux%u scissor %u tl 0x%08x br 0x%08x" \
             "b592 rep %u of %u at vsync %u tick %llu" \
             "b590 sentinel 0x%08x into rows 0..%u of %u columns" \
             "b588 DRAW LOCK %s -- one draw at a time"; do
        if ! grep -qF "$t" "$dump"; then
            echo "!! missing required string \"$t\""; bad=1
        fi
    done

    if (( bad )); then return 1; fi
    echo "    preflight: sha256 is b607's; VAR+LINK+SCALE all IN;"
    echo "               cpus=2 metal=2 op2_gpu=2047 op2gt=1"
    echo "               NOTE: the strings cannot separate b607 from b603/b606."
    echo "               The hash above is the whole identity."
    return 0
}

echo "=== b607: the scale, delivered from its own frame ==="
[[ -f "$IMG" ]] || { echo "!! $IMG missing"; exit 2; }
preflight "$IMG" || { echo "!! preflight REFUSED -- nothing flashed"; exit 2; }

echo "=== waiting for fastboot (up to ${WAIT_SECS:-900}s) ==="
wait_fastboot "${WAIT_SECS:-900}" || {
    echo "!! no fastboot -- nothing flashed, nothing captured"; exit 2; }

echo "=== boot: flash ${TAG}, live capture ${LIVE_SECS}s ==="
if [[ "${SKIP_FLASH:-0}" == "1" ]]; then
    echo "    SKIP_FLASH=1 -- rebooting the image already flashed"
else
    if ! fb "$FB" flash boot "$IMG" > /tmp/flash-b607.log 2>&1; then
        echo "!! could not flash -- NOT capturing (a stale log would lie)"
        grep -a 'FAILED\|error' /tmp/flash-b607.log | sed 's/^/      /'
        exit 2
    fi
    tail -2 /tmp/flash-b607.log
fi
fb "$FB" reboot >/dev/null 2>&1
# Never share a capture path: the rm below unlinks a file another capture may
# still hold, and the earlier evidence dies silently. That happened to b603.
L="/tmp/${TAG}-live.log"
rm -f "$L"
python3 tools/m2-capture.py "$LIVE_SECS" "$L" >/dev/null 2>&1

echo
echo "=== the facts, measured from the log ==="
SZ=$(wc -c < "$L")
P=$(grep -ac 'OP2 PANIC' "$L")
A=$(grep -ac 'b584 C arm 3' "$L")
V=$(grep -ac 'b603 VAR' "$L")
K=$(grep -ac 'b603 SCALE' "$L")
R=$(grep -ac 'b592 rep' "$L")
S=$(grep -ac 'SESSION' "$L")
echo "    bytes                : $SZ"
echo "    sessions             : $S   (2+ = the link re-enumerated)"
echo "    console up           : $(grep -ac 'live USB console up' "$L")"
echo "    XNU handoff          : $(grep -ac 'Initiating Darwin/XNU' "$L")"
echo "    PANIC                : $P"
echo "    'b584 C arm 3'       : $A"
echo "    b603 VAR / SCALE     : $V / $K"
echo "    band round (b592 rep): $R"
if (( P > 0 )); then
    echo "    panic registers      :"
    grep -a -A2 'OP2 PANIC' "$L" | tail -2 | cut -c1-150 | sed 's/^/      /'
fi
echo
echo "=== reading it ==="
if (( P > 0 )) && grep -aq '0xfffffff007005490' "$L"; then
    echo "    PANICKED, SAME REGISTERS AS b603/b606."
    echo "    Even a CALL into new code from drawPrepare() is fatal. So the fault"
    echo "    is NOT the block's arithmetic and NOT its frame -- it is the"
    echo "    function, or gOP2BandVar itself. That is a different question in"
    echo "    kind, and continuing the ladder would answer the wrong one."
    echo "    -> next: stop adding to drawPrepare() at all. Write c0.x/c0.y from"
    echo "       the band path through a page the copy does not overwrite, or"
    echo "       prove the fault is gOP2BandVar by setting it with the block"
    echo "       absent."
elif (( P > 0 )); then
    echo "    PANICKED, DIFFERENT REGISTERS -- a third outcome. Do not fold it"
    echo "    into either branch; read where it stopped before concluding."
elif (( A > 0 )); then
    echo "    BOOTED -> PRESENCE IN drawPrepare() WAS THE WHOLE PROBLEM."
    echo "    The varying path is complete: the FS reads r1, scales by"
    echo "    c0.x/c0.y, and samples."
    if (( R > 0 )) && (( K > 0 )); then
        echo
        echo "=== (K): the preconditions hold -- VAR, LINK, SCALE and a band round ==="
        python3 tools/b590-verdict.py "$L"
    else
        echo
        echo "    (K) NOT RUN -- a precondition failed:"
        (( R > 0 )) || echo "      * no band round ('b592 rep' 0): the band never drew."
        (( K > 0 )) || echo "      * no SCALE line: the scale never executed."
        echo "    A split predicted from a capture with no band in it would be an"
        echo "    absence reported as a result."
    fi
else
    echo "    NEITHER -- no panic, no arm 3. A null about the boot, classified"
    echo "    by SESSION COUNT: 1 session + resets = the link died; 2+ sessions"
    echo "    = the console stalled."
fi
echo
echo "=== b607 done. $L is the evidence ==="
