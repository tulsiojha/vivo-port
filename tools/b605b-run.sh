#!/bin/bash
#
# b605b -- A REPEAT CONTROL, NOT A BUILD. The image is b605, unchanged.
#
# WHY THIS EXISTS
#
#   The three-way table that closed the M6.1 bisect rests on FIVE observations:
#
#     b603  PANIC x2   (two boots, identical registers)
#     b604  boots x1
#     b605  boots x1
#     b606  PANIC x1
#
#   The panic side has a repeat. The boot side does NOT: b604 and b605 each
#   booted exactly once. "b602 held 720 s -- that was luck" is already in the
#   log, so a single boot is not a property of a build in this project until it
#   has been repeated.
#
#   That matters more than it sounds, because the conclusion drawn from those
#   two single boots is large: "the scale block is causal". If b605 panics on a
#   second boot, that sentence is FALSE, the table is struck, and the fault is
#   latent -- firing at a fixed site, which is exactly what a latent fault with
#   one trigger looks like, and indistinguishable from causation by five boots.
#
# WHAT THE b606 LOG ALREADY SAYS, AND WHY IT IS NOT ENOUGH
#
#   b606 panicked at log line 1952, immediately after `arm 1 ... MISMATCH`.
#   In b605 the whole arm sweep ends at line 5022 and the FIRST `b603 VAR`
#   -- the band's entry line, which is the only place gOP2BandVar is set
#   (:22241) -- is at line 5203. Both logs carry the same text up to arm 1's
#   verdict, so those line numbers are comparable.
#
#   Therefore in b606 the band had NOT been drawn when the kernel died, so
#   gOP2BandVar was 0, so the scale block's gate (`gOP2BandVar != 0U && ...`)
#   was FALSE and the block was SKIPPED. It never executed.
#
#   So "the scale block is causal" can only mean: its PRESENCE in drawPrepare()
#   is fatal, not its behaviour. b606's own runner header says the opposite --
#   "it writes c[0]/c[1] and owns a static, so re-implement it without either"
#   -- and that advice is not supported by the measurement. Correcting it is
#   the point of this note; the runner text is wrong, not the log.
#
# THE PREDICTION, WRITTEN BEFORE THE FLASH
#
#   BOOTS again (PANIC 0, `b584 C arm 3` x11, `b603 VAR` x6, band round reached)
#     -> the boot side now has n=2 and the bisect STANDS. The next build moves
#        the scale out of drawPrepare()'s frame into a noinline helper, which
#        tests the presence hypothesis directly instead of re-implementing a
#        body that never ran.
#
#   PANICS with x0 0xfffffff007005490 / x2 0xfffffff00760cc1c
#     -> THE BISECT IS INVALID. Identical registers on a build that booted an
#        hour ago means the fault is not the scale block; it is latent, it has
#        a fixed site, and b604's and b605's single boots were luck. Everything
#        attributed to the bisect gets re-derived, and the next question is not
#        "fix the scale" but "what makes a boot survive to the band round".
#
#   ANY other panic point, or a shim-only capture
#     -> a third outcome, recorded as one. A shim-only capture is a null about
#        the boot and is classified by SESSION COUNT (RULES), not by its size.
#
# WHAT THIS RUNNER DOES NOT DO
#
#   No build, no source edit, no verdict (K). It flashes the image that already
#   exists and re-reads the same numbers. That is the whole point: the only
#   thing that changes between this boot and b605's is which boot it is.
#
TAG="${1:-b605b}"
LIVE_SECS="${2:-240}"
RECOVERY="out/recovery-b1.img"
IMG="out/b605-b1.img"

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
    local img="$1" bad=0 dump=/tmp/b605b-preflight.strings
    local want_sha="5254d514f4cb8f8346d4ee1a330cbb063c1a26184ed61e3ffeeee1a833aa3071"
    local got_sha
    got_sha=$(shasum -a 256 "$img" 2>/dev/null | cut -d' ' -f1)
    if [[ "$got_sha" != "$want_sha" ]]; then
        echo "!! $img is not the image this runner was written for."
        echo "   want $want_sha  (b605)"
        echo "   got  ${got_sha:-<unreadable>}"
        echo "   A repeat control on a different image measures nothing."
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

    # The three markers that identify this build. b605 is the ONLY build that
    # carries VAR and LINK and lacks SCALE; that asymmetry is the identity,
    # checked independently of the hash.
    if ! grep -qF "b603 VAR %ux%u -- the FS reads the varying" "$dump"; then
        echo "!! no \"b603 VAR\" -- not b605"; bad=1
    fi
    if ! grep -qF "b603 LINK VS_OUT0" "$dump"; then
        echo "!! no \"b603 LINK VS_OUT0\" -- this is b604, not b605"; bad=1
    fi
    if grep -qF "b603 SCALE c0x" "$dump"; then
        echo "!! carries \"b603 SCALE c0x\" -- this is b603 or b606, NOT b605."
        echo "   b603 and b606 both PANIC. Refusing."
        bad=1
    fi

    local t
    for t in "b602 CLIP %ux%u scissor %u tl 0x%08x br 0x%08x" \
             "b592 rep %u of %u at vsync %u tick %llu" \
             "b590 sentinel 0x%08x into rows 0..%u of %u columns" \
             "b588 DRAW LOCK %s -- one draw at a time" \
             "op2gt=1"; do
        if ! grep -qF "$t" "$dump"; then
            echo "!! missing required string \"$t\""; bad=1
        fi
    done

    if (( bad )); then return 1; fi
    echo "    preflight: sha256 is b605's; VAR+LINK IN, SCALE OUT;"
    echo "               cpus=2 metal=2 op2_gpu=2047 op2gt=1"
    return 0
}

echo "=== b605b: REPEAT CONTROL on b605 (no build, same image) ==="
[[ -f "$IMG" ]] || { echo "!! $IMG missing"; exit 2; }
preflight "$IMG" || { echo "!! preflight REFUSED -- nothing flashed"; exit 2; }

echo "=== waiting for fastboot (up to ${WAIT_SECS:-900}s) ==="
wait_fastboot "${WAIT_SECS:-900}" || {
    echo "!! no fastboot -- nothing flashed, nothing captured"; exit 2; }

echo "=== boot: flash ${TAG}, live capture ${LIVE_SECS}s ==="
if [[ "${SKIP_FLASH:-0}" == "1" ]]; then
    echo "    SKIP_FLASH=1 -- rebooting the image already flashed"
else
    if ! fb "$FB" flash boot "$IMG" > /tmp/flash-b605b.log 2>&1; then
        echo "!! could not flash -- NOT capturing (a stale log would lie)"
        grep -a 'FAILED\|error' /tmp/flash-b605b.log | sed 's/^/      /'
        exit 2
    fi
    tail -2 /tmp/flash-b605b.log
fi
fb "$FB" reboot >/dev/null 2>&1
# A capture must never share a path with an earlier one: the rm below unlinks a
# file another capture may still hold, and the earlier evidence dies silently.
# That already happened once to b603. TAG defaults to b605b for this reason.
L="/tmp/${TAG}-live.log"
rm -f "$L"
python3 tools/m2-capture.py "$LIVE_SECS" "$L" >/dev/null 2>&1

echo
echo "=== the facts, measured from the log ==="
SZ=$(wc -c < "$L")
P=$(grep -ac 'OP2 PANIC' "$L")
A=$(grep -ac 'b584 C arm 3' "$L")
V=$(grep -ac 'b603 VAR' "$L")
R=$(grep -ac 'b592 rep' "$L")
S=$(grep -ac 'SESSION' "$L")
echo "    bytes                : $SZ"
echo "    sessions             : $S   (2+ = the link re-enumerated)"
echo "    console up           : $(grep -ac 'live USB console up' "$L")"
echo "    XNU handoff          : $(grep -ac 'Initiating Darwin/XNU' "$L")"
echo "    PANIC                : $P"
echo "    'b584 C arm 3'       : $A"
echo "    b603 VAR lines       : $V"
echo "    band round (b592 rep): $R"
if (( P > 0 )); then
    echo "    panic registers      :"
    grep -a -A2 'OP2 PANIC' "$L" | tail -2 | cut -c1-150 | sed 's/^/      /'
fi
echo
echo "=== reading it -- a REPEAT, so the question is agreement, not content ==="
if (( P > 0 )) && grep -aq '0xfffffff007005490' "$L"; then
    echo "    PANICKED WITH THE SAME REGISTERS. THE BISECT IS INVALID."
    echo "    b605 booted an hour ago on this same image. Identical x0/x2 on a"
    echo "    build that booted means the fault is LATENT, not the scale block:"
    echo "    it has a fixed site and a trigger that is not the code under test."
    echo "    -> strike the b603/b604/b605/b606 table. The next question is not"
    echo "       'fix the scale' but 'what makes a boot reach the band round'."
    echo "    -> nothing attributed to the bisect may be quoted until it is"
    echo "       re-derived from repeated boots."
elif (( P > 0 )); then
    echo "    PANICKED, but at a DIFFERENT register set. A third outcome:"
    echo "    the fault moved, so it is not the one b603/b606 showed. Record it"
    echo "    as its own observation and do not fold it into either branch."
elif (( A > 0 )); then
    echo "    BOOTED. The boot side now has n=2, so the bisect STANDS:"
    echo "      b603 x2 PANIC, b606 x1 PANIC  vs  b604 x1, b605 x2 BOOT."
    echo "    And b606's line ordering stands with it: the scale block was"
    echo "    SKIPPED when it died, so what is fatal is its PRESENCE in"
    echo "    drawPrepare(), not its arithmetic."
    echo "    -> next build: move the block into a noinline helper so"
    echo "       drawPrepare() gains a call instead of a body. That tests the"
    echo "       presence hypothesis; re-implementing a body that never ran"
    echo "       would not have."
    grep -a 'b603 LINK\|written x\|ours ' "$L" | tail -3 | cut -c1-130 | sed 's/^/      /'
else
    echo "    NEITHER -- no panic, no arm 3. A null about the boot, classified"
    echo "    by SESSION COUNT: 1 session + resets = the link died; 2+ sessions"
    echo "    = the console stalled. Read the shim lines before concluding."
fi
echo
echo "=== b605b done. $L is the evidence; b605's own log is out/b605-live.log ==="
