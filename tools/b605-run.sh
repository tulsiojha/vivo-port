#!/bin/bash
#
# b605 -- THE SECOND HALF OF THE BISECT. Not a round.
#
# WHAT b604 SETTLED
#
#   b603 panicked twice at arm 3 with identical registers (x0 0xfffffff007005490,
#   x2 0xfffffff00760cc1c) while its own code never executed. b604 kept b603's
#   SYMBOLS and removed its INSTRUCTIONS -- and BOOTED: PANIC 0, `b584 C arm 3`
#   x11, band round reached, `b603 VAR` x2. So `kIr3FsVarTex`, `gOP2BandVar`
#   and the layout they cause are EXONERATED, and the added CODE, or the codegen
#   it forces, is causal.
#
#   b604's band painted ONE flat colour (`ours 1242` on every row), which is the
#   predicted diagnostic and not a varying result: with the state words and the
#   scale removed, `ldlv` reads an unset VPC slot and `mul` uses unset c0.x/c0.y.
#
# WHAT b605 CHANGES -- ONE THING: THE STATE WORDS COME BACK
#
#   RESTORED: the `pv` select (0x240 -> 0x241 when gOP2BandVar is set) and the
#   four state words -- SP_VS_OUT[0] 0x608, SP_VS_PARAM 0x00100000, VPC_DST[0] 8,
#   FLAT_SHAD_MODE_0 0.
#   STILL ABSENT: the c0.x/c0.y scale block and the tex-state gate's second term.
#
#   The image proves its own diff: it CARRIES "b603 VAR" and "b603 LINK" and
#   LACKS "b603 SCALE". That asymmetry is the preflight, and it is what
#   separates b605 from b604 (which lacked LINK as well).
#
# THE PREDICTION, WRITTEN BEFORE THE FLASH
#
#   b605 BOOTS  -> the SCALE BLOCK is causal. It is the one piece that writes
#                  `c[0]`/`c[1]` and owns a function-local `static saidScale`,
#                  so the next build re-implements it without either.
#   b605 PANICS at arm 3 with the same x0/x2 -> the FOUR STATE WORDS are causal
#                  (they take the addresses of four constants, forcing them
#                  into memory), and the scale is exonerated.
#   A different panic point, or any other symptom, is a third outcome and gets
#   recorded as one rather than folded into either branch.
#
# WHY VERDICT (K) IS STILL NOT RUN
#
#   The scale is still missing, so the fragment stage feeds the sampler a UV in
#   PIXELS rather than 0..1. It will paint one texel, and (K) would report that
#   as "the varying was flat" -- a misreading of a build that removed the scale
#   on purpose. The band output here is a DIAGNOSTIC.
#
TAG="${1:-b605}"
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

preflight() {
    local img="$1" bad=0 dump=/tmp/b605-preflight.strings
    local want_sha="5254d514f4cb8f8346d4ee1a330cbb063c1a26184ed61e3ffeeee1a833aa3071"
    local got_sha
    got_sha=$(shasum -a 256 "$img" 2>/dev/null | cut -d' ' -f1)
    if [[ "$got_sha" != "$want_sha" ]]; then
        echo "!! $img is not the image this runner was written for."
        echo "   want $want_sha"
        echo "   got  ${got_sha:-<unreadable>}"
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

    # PRESENT -- "b603 VAR" is in the band entry point, which no bisect
    # touches; the rest are the band round's own lines and must not be lost.
    local t
    for t in "b603 VAR %ux%u -- the FS reads the varying" \
             "b602 CLIP %ux%u scissor %u tl 0x%08x br 0x%08x" \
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

    # PRESENT -- b605 restores the four state words, so "b603 LINK" must be
    # back in. Its presence is what separates b605 from b604.
    if ! grep -qF "b603 LINK VS_OUT0" "$dump"; then
        echo "!! no \"b603 LINK VS_OUT0\" -- this is not b605"; bad=1
    fi

    # ABSENT -- the scale block is still removed; that is the remaining half.
    for t in "b603 SCALE c0x"; do
        if grep -qF "$t" "$dump"; then
            echo "!! $img still carries \"$t\" -- this is b603, not b605."
            bad=1
        fi
    done

    if (( bad )); then return 1; fi
    echo "    preflight: sha256 matches the b605 build; \"b603 VAR\" and"
    echo "               \"b603 LINK\" are IN, \"b603 SCALE\" is ABSENT --"
    echo "               the state words are back, the scale is not."
    echo "               cpus=2 metal=2 op2_gpu=2047 op2gt=1"
    return 0
}

echo "=== b605: the bisect, second half (state words back, scale out) ==="
[[ -f "$IMG" ]] || { echo "!! $IMG missing"; exit 2; }
preflight "$IMG" || { echo "!! preflight REFUSED -- nothing flashed"; exit 2; }

echo "=== waiting for fastboot (up to ${WAIT_SECS:-900}s) ==="
wait_fastboot "${WAIT_SECS:-900}" || {
    echo "!! no fastboot -- nothing flashed, nothing captured"; exit 2; }

echo "=== boot: flash ${TAG}, live capture ${LIVE_SECS}s ==="
if [[ "${SKIP_FLASH:-0}" == "1" ]]; then
    echo "    SKIP_FLASH=1 -- rebooting the image already flashed"
else
    if ! fb "$FB" flash boot "$IMG" > /tmp/flash-b605.log 2>&1; then
        echo "!! could not flash -- NOT capturing (a stale log would lie)"
        grep -a 'FAILED\|error' /tmp/flash-b605.log | sed 's/^/      /'
        exit 2
    fi
    tail -2 /tmp/flash-b605.log
fi
fb "$FB" reboot >/dev/null 2>&1
rm -f "/tmp/${TAG}-live.log"
python3 tools/m2-capture.py "$LIVE_SECS" "/tmp/${TAG}-live.log" >/dev/null 2>&1

L=/tmp/${TAG}-live.log
echo
echo "=== the three facts, measured from the log ==="
SZ=$(wc -c < "$L")
echo "    bytes                : $SZ"
echo "    console up           : $(grep -ac 'live USB console up' "$L")"
echo "    XNU handoff          : $(grep -ac 'Initiating Darwin/XNU' "$L")"
echo "    PANIC                : $(grep -ac 'OP2 PANIC' "$L")"
echo "    'b584 C arm 3'       : $(grep -ac 'b584 C arm 3' "$L")"
echo "    band round (b592 rep): $(grep -ac 'b592 rep' "$L")"
echo "    b603 VAR lines       : $(grep -ac 'b603 VAR' "$L")"
if grep -aq 'OP2 PANIC' "$L"; then
    echo "    panic registers      :"
    grep -a -A2 'OP2 PANIC' "$L" | tail -2 | cut -c1-150 | sed 's/^/      /'
fi
echo
echo "=== reading it ==="
if (( $(grep -ac 'OP2 PANIC' "$L") > 0 )); then
    echo "    PANICKED -> the FOUR STATE WORDS are causal; the scale block is"
    echo "    exonerated. Compare x0/x2 against b603's 0xfffffff007005490 /"
    echo "    0xfffffff00760cc1c: identical means the same fault."
elif (( $(grep -ac 'b584 C arm 3' "$L") > 0 )); then
    echo "    BOOTED -> the STATE WORDS are exonerated. The causal piece is"
    echo "    whatever b605 still lacks against b603: the SCALE BLOCK *or*"
    echo "    the GATE TERM. Two candidates, not one -- this runner named"
    echo "    only the scale in its first draft and that was an overclaim."
    echo "    The band output below is a DIAGNOSTIC: the scale is absent."
    echo "    Verdict section (K) is deliberately NOT run."
    grep -a 'written x\|ours ' "$L" | tail -3 | cut -c1-130 | sed 's/^/      /'
else
    echo "    NEITHER -> a third outcome. Read the log before concluding"
    echo "    anything; a shim-only capture is a null about the boot."
fi
echo
echo "=== b605 done. /tmp/${TAG}-live.log is the evidence ==="
