#!/bin/sh
#
# b651 -- M6.3, second half: does the client's carried quad actually DRAW?
#
# b650 proved the geometry crosses the user/kernel line. b651 hands those same
# four vertices to op2_gpu8916_client_quad(), draws into the surface the
# compositor last presented, and reads the result back. So this verdict is
# about a DRAW, not about bytes -- which makes every failure mode here a
# different question from b650's.
#
# WHAT THIS BOOT CAN AND CANNOT SAY -- read before using the numbers:
#
#   can    the extent decoded from the client's own vertex buffer
#          (`extent x0 y0 w h`, float bits -- the kernel has no FP)
#   can    whether a destination surface existed at all (tgt != 0)
#   can    whether drawSurface() submitted and what it landed in the window
#   CANNOT the full 1242x2208 extent from the readback. drawSurface()'s
#          measurement window is box*box dwords with box clamped to
#          A306_DRAW_BOX_MAX (64), so `changed` is a statement about 4096
#          dwords in the top-left, not about the whole surface. The PANEL is
#          the witness for extent (M3/M4: "PANEL witnesses presence and
#          extent, NOT level").
#
# The pass condition is POSITIVE: a `b651 QUAD ->` line cannot print without
# drawSurface() having been entered with a non-zero target and returning, so
# its presence is a measurement rather than an absence read as one.
#
# Usage: tools/b651-verdict.sh <tag>
#
set -u

TAG=${1:?usage: b651-verdict.sh <tag>}
L="out/$TAG-cycle.log"
O="out/$TAG-cycle.out"

[ -f "$L" ] || { echo "REFUSE: no capture at $L"; exit 2; }

SZ=$(wc -c < "$L" | tr -d ' ')
echo "capture: $L  $SZ bytes"

# ---------------------------------------------------------------- preconditions
#
# Two legitimate closures: cycle.sh's `=== captured N bytes`, or the capture
# tool's own SILENCE marker (this device goes silent with no panic -- a
# standing OPEN item -- so the second case is normal here). A file that stops
# mid-line with neither is a killed runner and its tail cannot be trusted.
LAST=$(grep -av '^[[:space:]]*$' "$L" | tail -1)
if grep -qa '=== captured ' "$O" 2>/dev/null; then
    CLOSED=$(grep -a '=== captured ' "$O" | tail -1 | sed 's/.*captured \([0-9]*\) bytes.*/\1/')
    [ "$CLOSED" = "$SZ" ] || {
        echo "REFUSE: closed size $CLOSED != on-disk $SZ"; exit 3; }
    echo "closed:  yes (=== captured, size agrees)"
elif printf '%s' "$LAST" | grep -q 'SILENCE: the port went away'; then
    echo "closed:  yes (capture tool's SILENCE marker -- its own last write)"
else
    echo "REFUSE: capture not closed -- no '=== captured' and no SILENCE marker"
    echo "        last line: $(printf '%s' "$LAST" | cut -c1-70)"
    exit 3
fi

# `OP2 PANIC: "hard boot cap N s reached"` fires on EVERY capped boot, so
# counting it as a panic makes a green boot and a crash read alike.
PANIC=$(grep -a 'OP2 PANIC' "$L" | grep -avc 'hard boot cap'); PANIC=${PANIC:-0}
CAPS=$(grep -ac 'hard boot cap' "$L"); CAPS=${CAPS:-0}
echo "health:  panic(non-cap) $PANIC   cap resets $CAPS"
[ "$PANIC" -eq 0 ] || { echo "REFUSE: a real panic -- read it before this verdict"; exit 5; }

# The b648 defect, kept as a standing gate: a probe that kills its subject
# measures nothing, and the symptom is identical to a client that declined.
NSEL=$(grep -ac 'unrecognized selector' "$L"); NSEL=${NSEL:-0}
echo "objc:    unrecognized selector x$NSEL"
[ "$NSEL" -eq 0 ] || {
    echo "VERDICT: FAIL -- a probe is still killing the client."
    grep -a 'unrecognized selector' "$L" | sed 's/^.*|backboardd| *//' |
        sort | uniq -c | head -4
    exit 6; }

# The image must be the one that was built. b650's strings prove the submit
# path; these prove the DRAW path, and they are absent from every earlier
# kernel, so their presence dates the image.
NEXT=$(grep -ac 'b651 QUAD extent' "$L"); NEXT=${NEXT:-0}
NDRAW=$(grep -ac 'b651 QUAD ->' "$L"); NDRAW=${NDRAW:-0}
NREF=$(grep -ac 'b651 QUAD -- NO DRAW' "$L"); NREF=${NREF:-0}
echo "image:   b651 lines -- extent $NEXT  draw $NDRAW  refusal $NREF"
if [ "$NEXT" -eq 0 ] && [ "$NDRAW" -eq 0 ] && [ "$NREF" -eq 0 ]; then
    echo
    echo "VERDICT: NOT THE b651 KERNEL. No b651 line of any kind is in this"
    echo "         capture, so nothing here is evidence about the draw. Check"
    echo "         the boot image actually flashed (out/b651-flash.log) before"
    echo "         reading anything else in this log."
    exit 7
fi

# ------------------------------------------------------------ 1. the extent
#
# The kernel logs four raw dwords because it has no FP. Decoding happens here,
# on the host, and the decode is printed so a wrong number is visible rather
# than summarised away.
EXT=$(grep -a 'b651 QUAD extent' "$L" | tail -1)
echo
echo "=== extent, decoded from the client's own vertices ==="
echo "    $(printf '%s' "$EXT" | sed 's/^.*OP2 KMD: //')"

X0=$(printf '%s' "$EXT" | sed -n 's/.*x0 0x\([0-9a-fA-F]*\).*/\1/p')
Y0=$(printf '%s' "$EXT" | sed -n 's/.*y0 0x\([0-9a-fA-F]*\).*/\1/p')
WW=$(printf '%s' "$EXT" | sed -n 's/.*w 0x\([0-9a-fA-F]*\).*/\1/p')
HH=$(printf '%s' "$EXT" | sed -n 's/.*h 0x\([0-9a-fA-F]*\).*/\1/p')
NV=$(printf '%s' "$EXT" | sed -n 's/.*from \([0-9]*\) verts.*/\1/p')
NV=${NV:-0}

if [ -n "${WW:-}" ] && [ -n "${HH:-}" ]; then
    DEC=$(python3 -c "
import struct,sys
try:
    # The log prints the dword in NUMERIC order (0x449b4000 for 1242.0), so
    # the four hex bytes are already most-significant-first: big-endian.
    w=struct.unpack('>f',bytes.fromhex(sys.argv[1].zfill(8)))[0]
    h=struct.unpack('>f',bytes.fromhex(sys.argv[2].zfill(8)))[0]
    x=struct.unpack('>f',bytes.fromhex(sys.argv[3].zfill(8)))[0]
    y=struct.unpack('>f',bytes.fromhex(sys.argv[4].zfill(8)))[0]
except Exception:
    print('nan nan nan nan'); raise SystemExit
print('%g %g %g %g'%(x,y,w,h))
" "$WW" "$HH" "${X0:-0}" "${Y0:-0}" 2>/dev/null)
    RX=$(echo "$DEC" | cut -d' ' -f1)
    RY=$(echo "$DEC" | cut -d' ' -f2)
    RW=$(echo "$DEC" | cut -d' ' -f3)
    RH=$(echo "$DEC" | cut -d' ' -f4)
    echo "    -> x0 $RX  y0 $RY  w $RW  h $RH   (from $NV verts)"

    # The client's viewport is 1242x2208 and b650 measured exactly those
    # positions, so an exact match is a confirmation, not a coincidence.
    if [ "$RW" = "1242" ] && [ "$RH" = "2208" ]; then
        echo "    EXTENT MATCHES THE CLIENT'S VIEWPORT (1242x2208) exactly."
    else
        echo "    !! extent is $RW x $RH, not the 1242x2208 b650 measured."
        echo "       A 64x64 here means the band's geometry branch answered"
        echo "       instead of the client's -- op2_c3_vb_quad's precedence."
    fi

    # The band default is 64x64. Drawing that and calling it the client's
    # quad would be the b510 defect: layout and target disagreeing.
    if [ "$RW" = "64" ] && [ "$RH" = "64" ]; then
        echo
        echo "VERDICT: FAIL -- the vertex page is the BAND's 64x64 box, not the"
        echo "         client's quad. The precedence branch in op2_c3_vb_quad()"
        echo "         did not take. Nothing else in this log is about the client."
        exit 8
    fi
else
    echo "    !! could not parse the extent line -- decode it by hand."
fi

# ---------------------------------------------------- 2. destination + draw
#
# A refusal is a RESULT here, not a missing line: the two refusals mean
# different things and conflating them would hide which one happened.
if [ "$NDRAW" -eq 0 ]; then
    echo
    echo "=== the refusal, verbatim ==="
    grep -a 'b651 QUAD -- NO DRAW' "$L" | sed 's/^.*OP2 KMD: //' | sort -u | head -4
    echo
    if grep -qa 'nothing has been presented yet' "$L"; then
        echo "VERDICT: NO DESTINATION. op2_fb_last_shown_id was 0 when the client"
        echo "         submitted, so there was no surface to draw into. The"
        echo "         geometry above is real and was discarded, not lost."
        echo
        # ORDERING, MEASURED -- not inferred. The replay boundary is the only
        # way to date a line in this capture: everything above it is the
        # previous boot's ring and says nothing about this one.
        BND=$(grep -an 'END PREVIOUS RAMOOPS' "$L" | tail -1 | cut -d: -f1)
        BND=${BND:-0}
        SUB=$(grep -an 'b651 QUAD extent' "$L" | tail -1 | cut -d: -f1); SUB=${SUB:-0}
        PRE=$(awk -v b="$BND" 'NR>b && /OP2 FB: present #[0-9]/ {print NR; exit}' "$L")
        if [ -n "${PRE:-}" ]; then
            echo "         ORDERING: the client submitted at line $SUB; this"
            echo "         boot's FIRST present is line $PRE ($((${PRE} - ${SUB})) lines later)."
            echo "         So the compositor does present -- it presents AFTER the"
            echo "         client's one and only quad. This is a TIMING fact, not a"
            echo "         client failure: the submit is simply too early."
            echo
            echo "         The fix is therefore not in the geometry. The quad has to"
            echo "         be drawn where a real target exists -- the present site"
            echo "         (:3892 is the only writer of op2_fb_last_shown_id), which"
            echo "         is where the band already draws from."
        else
            echo "         No present appears anywhere after the replay boundary, so"
            echo "         the compositor never presented at all. THAT is a client"
            echo "         problem, and it is the b648 chain: check the surface"
            echo "         census for 0 surfaces."
        fi
        exit 9
    fi
    if grep -qa 'vertices give no area' "$L"; then
        echo "VERDICT: NO AREA. Fewer than three usable vertices arrived, so the"
        echo "         quad is degenerate. Compare the b650 v0..v3 lines: if they"
        echo "         are present and sane, the fault is in this boot's clamp or"
        echo "         stride, not in the client."
        exit 10
    fi
    echo "VERDICT: refused for a reason this script does not recognise. Read"
    echo "         the verbatim line above before drawing any conclusion."
    exit 11
fi

SURF=$(grep -a 'b651 QUAD ->' "$L" | tail -1)
echo
echo "=== the draw ==="
echo "    $(printf '%s' "$SURF" | sed 's/^.*OP2 KMD: //')"

TS=$(printf '%s' "$SURF" | sed -n 's/.*surface \([0-9]*\).*/\1/p')
CH=$(printf '%s' "$SURF" | sed -n 's/.*changed \([0-9]*\)\/\([0-9]*\).*/\1/p')
TOT=$(printf '%s' "$SURF" | sed -n 's/.*changed [0-9]*\/\([0-9]*\).*/\1/p')
LAND=$(printf '%s' "$SURF" | sed -n 's/.*fences \([0-9]*\)\/4.*/\1/p')
FIRST=$(printf '%s' "$SURF" | sed -n 's/.*first 0x\([0-9a-fA-F]*\).*/\1/p')
OUTS=$(printf '%s' "$SURF" | sed -n 's/.*outside \([0-9]*\).*/\1/p')
TGT=$(printf '%s' "$SURF" | sed -n 's/.*surface \([0-9]*\).*/\1/p')

echo "    target surface : ${TGT:-?}"
echo "    fences retired : ${LAND:-?}/4"
echo "    window changed : ${CH:-?}/${TOT:-?} dwords"
echo "    first dword    : 0x${FIRST:-?}"
echo "    outside quad   : ${OUTS:-?}"

# `first` is the value the pipe produced. 0xff800000 is the latched program's
# own output and was measured in b643-b646; anything else is new information.
case "${FIRST:-}" in
    00000000) echo "    -> 0x00000000: the window reads ZERO. A draw that landed"
              echo "       zero is a fragment that ran and wrote nothing, or a"
              echo "       sentinel that was never replaced. Check 'changed'." ;;
    ff800000) echo "    -> 0xff800000: the value the LATCHED program produces"
              echo "       (b643-b646). Expected, and it is not the client's"
              echo "       ca_uber_fragment_lp0_cp0_fo1 -- that is the separate"
              echo "       problem whose only lever is the load-time declare." ;;
esac

if [ "${CH:-0}" = "0" ]; then
    echo
    echo "VERDICT: SUBMITTED BUT NOTHING LANDED. drawSurface() ran against a"
    echo "         real surface and the window is unchanged. That is a pipe"
    echo "         problem, not a wire problem -- and the sentinel fill is NOT"
    echo "         optional (b588), so 'changed 0' here means no fragment wrote."
    exit 12
fi

echo
echo "VERDICT: THE CLIENT'S QUAD DREW. The vertices b650 carried are in the"
echo "         vertex page, the draw submitted against surface ${TGT:-?}, and"
echo "         ${CH:-?} of ${TOT:-?} dwords in the 64x64 measurement window"
echo "         changed from the sentinel."
echo
echo "         What this does NOT say: the window is 4096 dwords, so the"
echo "         1242x2208 extent is witnessed by the panel and by the decoded"
echo "         float bits above, not by 'changed'. And the program that ran is"
echo "         the one latched at the boot's first draw (M6.3's program half"
echo "         is closed), so the colour is not ca_uber_fragment_lp0_cp0_fo1."
exit 0
