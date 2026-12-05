#!/bin/bash
#
# b606 -- THE LAST STEP OF THE BISECT. Not a round.
#
# THE THREE-WAY SPLIT SO FAR
#
#   b603  pv select + four state words + SCALE BLOCK + gate term   -> PANIC
#   b605  pv select + four state words                             -> BOOTS
#   b604  (none of the above)                                      -> BOOTS
#
#   All three were checked with their own capture: b603 panicked twice with
#   identical registers (x0 0xfffffff007005490, x2 0xfffffff00760cc1c) at arm 3;
#   b604 and b605 both booted with PANIC 0 and `b584 C arm 3` x11.
#
#   So exactly TWO candidates remain, and b606 carries ONE of them.
#
# WHAT b606 CHANGES -- ONE THING: THE SCALE BLOCK IS BACK
#
#   RESTORED: the c0.x/c0.y block, which writes `c[0]`/`c[1]` and owns a
#   function-local `static saidScale`.
#   STILL ABSENT: b603's second term in the tex-state gate, which reads
#   `gOP2FsTex || gOP2BandVar != 0U` in the tex-state emission -- a DIFFERENT
#   function from drawPrepare().
#
# THE PREDICTION, WRITTEN BEFORE THE FLASH
#
#   b606 PANICS at arm 3 with the same x0/x2
#     -> the SCALE BLOCK is causal. It is the one piece that writes into the
#        constant array and owns a static, so the fix is to re-implement it
#        without either and re-run.
#
#   b606 BOOTS
#     -> the GATE TERM is causal: a one-line condition, in a function that
#        never sees `gOP2BandVar` nonzero during the sweep. That would be the
#        most surprising outcome of the four and would mean the fault is not
#        about the varying at all.
#
#   A third outcome -- a different panic point, a shim-only capture -- is
#   recorded as a third outcome, not folded into either branch.
#
# THE IDENTIFICATION PROBLEM, STATED BECAUSE IT IS REAL
#
#   b606 differs from b603 by ONE CONDITION and emits NO new string. Its image
#   therefore carries the SAME three markers as b603 -- "b603 VAR", "b603 LINK"
#   AND "b603 SCALE" -- so no string check can tell the two apart. This is the
#   b596 case: **the sha256 IS the identity**, and it is the only thing standing
#   between this runner and flashing the image that panics.
#     b606 = ab7592c6bb3c745a01ae34a34f4ee70a0dc6d4f331b49b8b2b49050c6a64917f
#     b603 = 3d916b6fdc13a9aa8c1c1d8ba3360780e7148d82375e1911cffdb737765bbc1c
#
# WHY VERDICT (K) IS STILL NOT RUN
#
#   If b606 boots, the scale is present and the varying path is COMPLETE for
#   the first time -- but the band round would then be the first genuine test,
#   and (K) must be run deliberately, with the prediction re-stated, not as a
#   side effect of a bisect runner. If b606 panics there is no band round to
#   judge. Either way this runner reports facts and stops.
#
# ---------------------------------------------------------------------------
# POST-RUN NOTE, ADDED AFTER THE BOOT. Not part of the prediction above.
#
#   RESULT: b606 PANICKED, third occurrence of b603's exact registers
#   (x0 0xfffffff007005490, x2 0xfffffff00760cc1c). The first branch above is
#   the one that fired. Its second sentence is WRONG and must not be followed:
#
#     "It is the one piece that writes into the constant array and owns a
#      static, so the fix is to re-implement it without either."
#
#   b606's log shows the block NEVER RAN. `b584 C arm %u` is printed by
#   drawPrepare() at :6546 and the block is at :6624; b606 died before that
#   line, and before any band draw -- in b605 the sweep ends at log line 5022
#   and the first `b603 VAR` (the only writer of gOP2BandVar, :22241) is at
#   5203. So gOP2BandVar was 0, the gate was false, and the block was skipped.
#
#   What is fatal is the block's PRESENCE in drawPrepare(), not its arithmetic.
#   Re-implementing the body would put a body back in the same function and
#   would test nothing. The next build moves it into a noinline helper, so
#   drawPrepare() gains a call instead of a body.
#
#   And the bisect itself is not yet safe: b604 and b605 each booted ONCE.
#   tools/b605b-run.sh re-boots b605 unchanged to make the boot side n=2.
#   See docs/11 §7.142 and the 2026-12-05 log.
# ---------------------------------------------------------------------------
#
TAG="${1:-b606}"
LIVE_SECS="${2:-240}"
IMG="out/b606-b1.img"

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

preflight() {
    local img="$1" bad=0 dump=/tmp/b606-preflight.strings
    # THE HASH IS THE IDENTITY. See the note above: every string b606 carries,
    # b603 carries too, so the string checks below can only prove the image is
    # a MEMBER of the family -- never that it is this build.
    local want_sha="ab7592c6bb3c745a01ae34a34f4ee70a0dc6d4f331b49b8b2b49050c6a64917f"
    local got_sha
    got_sha=$(shasum -a 256 "$img" 2>/dev/null | cut -d' ' -f1)
    if [[ "$got_sha" != "$want_sha" ]]; then
        echo "!! $img is not the image this runner was written for."
        echo "   want $want_sha   (b606)"
        echo "   got  ${got_sha:-<unreadable>}"
        if [[ "$got_sha" == "3d916b6fdc13a9aa8c1c1d8ba3360780e7148d82375e1911cffdb737765bbc1c" ]]; then
            echo "   ...and that is b603, THE IMAGE THAT PANICS. Do not flash it."
        fi
        return 1
    fi

    strings -a "$img" > "$dump" 2>/dev/null
    if [[ ! -s "$dump" ]]; then
        echo "!! could not read $img"; return 1
    fi

    if ! grep -q "metal=2" "$dump"; then echo "!! no metal=2"; bad=1; fi
    if ! grep -q "cpus=2" "$dump"; then
        echo "!! no cpus=2 -- the phone will boot-loop at ~6 s"; bad=1; fi
    if grep -q "op2fb_bands=1" "$dump"; then
        echo "!! op2fb_bands=1 would paint over the band"; bad=1; fi
    local gpuarg
    gpuarg=$(grep -ao "op2_gpu=[0-9]*" "$dump" | head -1 | cut -d= -f2)
    if [[ "$gpuarg" != "2047" ]]; then echo "!! op2_gpu=${gpuarg:-none}, want 2047"; bad=1; fi

    # All three markers must be present -- the scale is back, so SCALE returns.
    local t
    for t in "b603 VAR %ux%u -- the FS reads the varying" \
             "b603 LINK VS_OUT0 0x%08x PARAM 0x%08x VPC_DST0 %u FLAT %u" \
             "b603 SCALE c0x 0x%08x c0y 0x%08x" \
             "b600 map legend . sentinel # ours X other 0 zero" \
             "b592 rep %u of %u at vsync %u tick %llu" \
             "b594 BAND PLAIN geom %ux%u pitch %u" \
             "b592 M3 armed: %u GPU draws" \
             "b590 sentinel 0x%08x into rows 0..%u of %u columns" \
             "b590 written x %u..%u y %u..%u" \
             "b590 other first %08x/%u" \
             "b590 map r%u|%s|" \
             "b587 M3 surface %u box %u phys 0x%llx" \
             "b588 DRAW LOCK %s -- one draw at a time" \
             "band %ux%u" \
             "op2gt=1"; do
        if ! grep -qF "$t" "$dump"; then
            echo "!! missing required string \"$t\" -- the build did not take"
            bad=1
        fi
    done

    if (( bad )); then return 1; fi
    echo "    preflight: sha256 matches b606. NOTE the string checks below can"
    echo "               only prove family membership: b606 and b603 carry the"
    echo "               SAME markers, so the hash above is the whole identity."
    echo "               cpus=2 metal=2 op2_gpu=2047 op2gt=1"
    return 0
}

echo "=== b606: the bisect, last step (scale back, gate term still out) ==="
[[ -f "$IMG" ]] || { echo "!! $IMG missing"; exit 2; }
preflight "$IMG" || { echo "!! preflight REFUSED -- nothing flashed"; exit 2; }

echo "=== waiting for fastboot (up to ${WAIT_SECS:-900}s) ==="
wait_fastboot "${WAIT_SECS:-900}" || {
    echo "!! no fastboot -- nothing flashed, nothing captured"; exit 2; }

echo "=== boot: flash ${TAG}, live capture ${LIVE_SECS}s ==="
if [[ "${SKIP_FLASH:-0}" == "1" ]]; then
    echo "    SKIP_FLASH=1 -- rebooting the image already flashed"
else
    if ! fb "$FB" flash boot "$IMG" > /tmp/flash-b606.log 2>&1; then
        echo "!! could not flash -- NOT capturing (a stale log would lie)"
        grep -a 'FAILED\|error' /tmp/flash-b606.log | sed 's/^/      /'
        exit 2
    fi
    tail -2 /tmp/flash-b606.log
fi
fb "$FB" reboot >/dev/null 2>&1
rm -f "/tmp/${TAG}-live.log"
python3 tools/m2-capture.py "$LIVE_SECS" "/tmp/${TAG}-live.log" >/dev/null 2>&1

L=/tmp/${TAG}-live.log
echo
echo "=== the facts, measured from the log ==="
echo "    bytes                : $(wc -c < "$L")"
echo "    console up           : $(grep -ac 'live USB console up' "$L")"
echo "    XNU handoff          : $(grep -ac 'Initiating Darwin/XNU' "$L")"
echo "    PANIC                : $(grep -ac 'OP2 PANIC' "$L")"
echo "    'b584 C arm 3'       : $(grep -ac 'b584 C arm 3' "$L")"
echo "    band round (b592 rep): $(grep -ac 'b592 rep' "$L")"
echo "    VAR / LINK / SCALE   : $(grep -ac 'b603 VAR' "$L") / $(grep -ac 'b603 LINK' "$L") / $(grep -ac 'b603 SCALE' "$L")"
if grep -aq 'OP2 PANIC' "$L"; then
    echo "    panic registers      :"
    grep -a -A2 'OP2 PANIC' "$L" | tail -2 | cut -c1-150 | sed 's/^/      /'
fi
echo
echo "=== reading it ==="
if (( $(grep -ac 'OP2 PANIC' "$L") > 0 )); then
    echo "    PANICKED -> the SCALE BLOCK is causal. Compare x0/x2 with b603's"
    echo "    0xfffffff007005490 / 0xfffffff00760cc1c. Fix: re-implement the"
    echo "    scale without the c[] write and without the function-local static."
elif (( $(grep -ac 'b584 C arm 3' "$L") > 0 )); then
    echo "    BOOTED -> the GATE TERM is causal, and the varying path is now"
    echo "    COMPLETE for the first time. This runner does not judge it:"
    echo "    run verdict (K) deliberately, with the prediction re-stated."
    echo "    Layer B rows for the record:"
    grep -a 'b590 row 0 \|b590 row 128 \|written x' "$L" | tail -3 | cut -c1-130 | sed 's/^/      /'
else
    echo "    NEITHER -> a third outcome. Read the log before concluding"
    echo "    anything; a shim-only capture is a null about the boot."
fi
echo
echo "=== b606 done. /tmp/${TAG}-live.log is the evidence ==="
