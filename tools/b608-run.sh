#!/bin/bash
#
# b608 -- SPLIT THE WEDGE IN HALF: the varying program out, the varying wiring in.
#
# THE FAULT THIS IS ABOUT
#
#   b605's capture shows the GPU WEDGING, and names the moment exactly. The
#   1242x512 band draw -- the one with gOP2BandVar CLEAR -- retires 4/4 and
#   writes 4096/4096. The very next draw, 1242x256, prints `b603 VAR` (so the
#   flag is SET) and gets:
#
#       control: fences 3/4 changed 2048/4096 first 0xff78ffff
#       control: fences 3/4 rbbm 0xe1484003 busy HI,CP_ME,CP_NRT,PC_DCALL,VPC,SP,HLSQ,GPU_NOHC,GPU
#
#   After that the ring's READ POINTER IS FROZEN at 8400 while wptr climbs
#   8479 -> 9914, and eleven further band draws report `fences 0/4` and
#   `first 0xcdcdcdcd` -- the prefill, untouched. Nothing is drawn again for
#   the rest of the boot.
#
#   `busy` naming VPC and SP is the interpolator and the shader processor. So
#   one of two things wedges it:
#
#       the PROGRAM   kIr3FsVarTex, whose `ldlv` reads l[8] -- the FS side
#       the WIRING    the four state words + PRIMVTX 0x241 -- the VPC side
#
# WHAT b608 CHANGES -- ONE THING: THE PROGRAM
#
#   The FS page gets kOp2FsProgs[gOP2FsProg].prog again, i.e. the named
#   program, NOT kIr3FsVarTex. The four state words, `PRIMVTX 0x241`, the
#   `b603 LINK` line and the pv select all stay exactly as b605 had them.
#
#   The scale is NOT here, deliberately. b607 delivered it from a noinline
#   helper and panicked with b603/b606's registers at arm 1, before the block
#   could run; a build carrying both the helper and this change would answer
#   neither question. c0.x/c0.y hold kFsConst's 0.25/0.5 on this boot, so the
#   band paints one colour and (K) must not be run on this capture.
#
# THE IDENTIFICATION PROBLEM
#
#   b608 is STRING-IDENTICAL TO b605: both carry "b603 VAR" and "b603 LINK",
#   both lack "b603 SCALE", and the FS program is not a string. No string
#   check can separate them. **The sha256 is the whole identity.**
#     b608 = 304ae4ffbd1904caba2a6cb4f6539f7dbcd3a2e292913e4ffb308ead5d21f014
#     b605 = 5254d514f4cb8f8346d4ee1a330cbb063c1a26184ed61e3ffeeee1a833aa3071
#   Flashing b605 by mistake would reproduce the known wedge and look like a
#   b608 result, which is the worst outcome available here.
#
# THE PREDICTION, WRITTEN BEFORE THE FLASH
#
#   b608 DRAWS -- both band draws retire (`landed 4`, `fences 4/4`), rptr
#   advances past 8400, and no `fences 0/4` appears
#     -> the WIRING IS FINE and kIr3FsVarTex is what wedges the SP. `ldlv`
#        reading l[8] is then the suspect, and the next build moves the read
#        (or its SIZE/OFF) rather than the declaration.
#
#   b608 STILL WEDGES -- `fences 3/4`, rptr frozen, `fences 0/4` repeating
#     -> the WIRING wedges the VPC and the program is exonerated. Then one of
#        the five dwords is wrong; the first to doubt is TOTALVSOUTVAR in
#        SP_VS_PARAM_REG (0x00100000), because it is the count the VPC uses to
#        decide how many varying slots to fill, and a count that disagrees with
#        SP_VS_OUT[0] is a request the VPC can wait on forever.
#
#   A PANIC, or a shim-only capture
#     -> a third outcome, recorded as one. b608 carries no new kernel code, so
#        a panic would mean the b603/b606/b607 fault is not about the scale at
#        all -- which would be a large finding in itself.
#
# HOW TO READ IT WITHOUT TRUSTING A VERDICT
#
#   The three numbers that decide it are `landed`, the `fences` count on the
#   control, and whether rptr moves. `changed` is NOT the measurement here:
#   with the named program the band paints a flat colour, and a flat colour is
#   the expected reading on a build that removed the varying on purpose.
#
TAG="${1:-b608}"
LIVE_SECS="${2:-240}"
RECOVERY="out/recovery-b1.img"
IMG="out/b608-b1.img"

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
    local img="$1" bad=0 dump=/tmp/b608-preflight.strings
    local want_sha="304ae4ffbd1904caba2a6cb4f6539f7dbcd3a2e292913e4ffb308ead5d21f014"
    local got_sha
    got_sha=$(shasum -a 256 "$img" 2>/dev/null | cut -d' ' -f1)
    if [[ "$got_sha" != "$want_sha" ]]; then
        echo "!! $img is not the image this runner was written for."
        echo "   want $want_sha  (b608)"
        echo "   got  ${got_sha:-<unreadable>}"
        case "$got_sha" in
        5254d514*) echo "   that is b605 -- it WEDGES, and it looks identical to" \
                        "b608 by every string. Refusing." ;;
        ab7592c6*|3d916b6f*|15cbf2c4*) echo "   that build PANICS. Refusing." ;;
        esac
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
    if [[ "$gpuarg" != "2047" ]]; then
        echo "!! op2_gpu=${gpuarg:-none}, want 2047"; bad=1; fi
    if ! grep -qF "op2gt=1" "$dump"; then
        echo "!! no op2gt=1 -- this image would boot with no band. Refusing."
        bad=1; fi

    # VAR and LINK IN -- the wiring must be there, that is the half under test.
    local t
    for t in "b603 VAR %ux%u -- the FS reads the varying" "b603 LINK VS_OUT0"; do
        if ! grep -qF "$t" "$dump"; then
            echo "!! missing \"$t\" -- the WIRING is not in this build"; bad=1; fi
    done
    # SCALE ABSENT -- the scale must NOT be here, or this answers neither.
    if grep -qF "b603 SCALE c0x" "$dump"; then
        echo "!! carries \"b603 SCALE c0x\" -- the scale is in. b608 is meant"
        echo "   to have it OUT; a build with both answers neither question."
        bad=1
    fi
    for t in "b592 rep %u of %u at vsync %u tick %llu" \
             "b590 sentinel 0x%08x into rows 0..%u of %u columns" \
             "b588 DRAW LOCK %s -- one draw at a time"; do
        if ! grep -qF "$t" "$dump"; then
            echo "!! missing required string \"$t\""; bad=1; fi
    done

    if (( bad )); then return 1; fi
    echo "    preflight: sha256 is b608's; VAR+LINK IN, SCALE OUT;"
    echo "               cpus=2 metal=2 op2_gpu=2047 op2gt=1"
    echo "               NOTE: b608 is string-identical to b605. The hash is"
    echo "               the whole identity."
    return 0
}

echo "=== b608: the varying program out, the varying wiring in ==="
[[ -f "$IMG" ]] || { echo "!! $IMG missing"; exit 2; }
preflight "$IMG" || { echo "!! preflight REFUSED -- nothing flashed"; exit 2; }

echo "=== waiting for fastboot (up to ${WAIT_SECS:-900}s) ==="
wait_fastboot "${WAIT_SECS:-900}" || {
    echo "!! no fastboot -- nothing flashed, nothing captured"; exit 2; }

echo "=== boot: flash ${TAG}, live capture ${LIVE_SECS}s ==="
if [[ "${SKIP_FLASH:-0}" == "1" ]]; then
    echo "    SKIP_FLASH=1 -- rebooting the image already flashed"
else
    if ! fb "$FB" flash boot "$IMG" > /tmp/flash-b608.log 2>&1; then
        echo "!! could not flash -- NOT capturing (a stale log would lie)"
        grep -a 'FAILED\|error' /tmp/flash-b608.log | sed 's/^/      /'
        exit 2
    fi
    tail -2 /tmp/flash-b608.log
fi
fb "$FB" reboot >/dev/null 2>&1
L="/tmp/${TAG}-live.log"
rm -f "$L"
python3 tools/m2-capture.py "$LIVE_SECS" "$L" >/dev/null 2>&1

echo
echo "=== the facts, measured from the log ==="
SZ=$(wc -c < "$L")
P=$(grep -ac 'OP2 PANIC' "$L")
A=$(grep -ac 'b584 C arm 3' "$L")
V=$(grep -ac 'b603 VAR' "$L")
L2=$(grep -ac 'b603 LINK' "$L")
LAND4=$(grep -ac 'b587 M3 surface.*landed 4' "$L")
LAND0=$(grep -ac 'b587 M3 surface.*landed 0' "$L")
F04=$(grep -ac 'fences 0/4' "$L")
F34=$(grep -ac 'control: fences 3/4' "$L")
FROZEN=$(grep -a 'control: fences' "$L" | grep -ac 'rptr 8400')
echo "    bytes                : $SZ"
echo "    sessions             : $(grep -ac 'SESSION' "$L")"
echo "    PANIC                : $P"
echo "    'b584 C arm 3'       : $A"
echo "    b603 VAR / LINK      : $V / $L2"
echo "    band draws landed 4  : $LAND4   (a draw that retired)"
echo "    band draws landed 0  : $LAND0   (drawSurface returned true, empty)"
echo "    control fences 0/4   : $F04"
echo "    control fences 3/4   : $F34   (the wedge's own signature)"
echo "    'rptr 8400' (frozen) : $FROZEN"
echo
echo "=== the ring: does the read pointer move? ==="
grep -a 'control: fences' "$L" | sed 's/.*rbbm \([^ ]*\) busy.*rptr \([0-9]*\) wptr \([0-9]*\)/rbbm \1 rptr \2 wptr \3/' | tail -6 | sed 's/^/      /'
echo
echo "=== reading it ==="
if (( P > 0 )); then
    echo "    PANICKED. b608 carries no new kernel code beyond removing a"
    echo "    ternary, so this would mean the b603/b606/b607 fault is NOT about"
    echo "    the scale. Record it as a third outcome and read where it stopped."
elif (( LAND4 >= 2 )) && (( F04 == 0 )); then
    echo "    DREW -- both band draws retired and nothing wedged."
    echo "    -> THE WIRING IS FINE. kIr3FsVarTex is what wedges the SP, and"
    echo "       'ldlv reading l[8]' is the suspect: the OFF/SIZE/TYPE fields of"
    echo "       the cat6 word, not the declaration of the varying."
    echo "    -> the next build moves the READ. The five state dwords are"
    echo "       exonerated by this boot and must not be touched again."
elif (( F34 > 0 )) || (( FROZEN > 0 )); then
    echo "    STILL WEDGED -- fences 3/4 and/or rptr frozen, exactly as b605."
    echo "    -> the PROGRAM is exonerated; THE WIRING wedges the VPC."
    echo "    -> one of the five dwords is wrong. Doubt TOTALVSOUTVAR first"
    echo "       (SP_VS_PARAM_REG 0x00100000): it is the count the VPC fills,"
    echo "       and a count that disagrees with SP_VS_OUT[0] is a request the"
    echo "       VPC can wait on forever. Then PRIMVTX 0x241 (STRIDE_IN_VPC)."
else
    echo "    NEITHER -- no panic, no wedge, and the band did not land either."
    echo "    A null about the boot: classify it by SESSION COUNT before"
    echo "    concluding anything."
fi
echo
echo "=== b608 done. $L is the evidence; b605's baseline is out/b605b-live.log ==="
