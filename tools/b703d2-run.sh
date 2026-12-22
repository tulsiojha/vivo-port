#!/bin/bash
#
# b703d2 -- THE VS-ONLY (NO-FS) DRAW EXPERIMENT
#
# WHY THIS BOOT
#
#   b703a (docs/11 7.279), b703b (7.281), b703c (7.283), b703d (7.285),
#   b703e (7.287) and b703f (7.289) measured that a fragment program switch,
#   a second in-stream FS declaration, an extra HLSQ control-state reload, a
#   VERTEX stage declaration, CP_INVALIDATE_STATE 0x7fff at the top of the
#   band's own draw stream and SP_FS_CTRL_REG1 with fd3's word all leave the
#   persistent slot read (SRC1 of the FS mul returns the previous draw's
#   RGB) in place.  The one reading of "shader-stage transition" this driver
#   has never tried is fd3's BINNING branch: a VS-only draw with NO fragment
#   stage (fd3_program.c:326-336, fd3_gmem.c:793-830) -- SP_FS_LENGTH 0,
#   SP_FS_CTRL_REG0 = MULTI|BUFFER (0x2), SP_FS_CTRL_REG1 0, SP_FS_OBJ_OFFSET
#   = CONSTOBJECTOFFSET(128), SP_SP_CTRL with BINNING(bit 19)|SLEEPMODE(1),
#   GRAS_SC_CONTROL RENDER_MODE = RB_TILING_PASS (0x10), RB_RENDER_CONTROL
#   DISABLE_COLOR_PIPE (bit 12) -- and the same VS state the band already
#   uses.  b703d2 moves exactly ONE variable against b703a's stream: inside
#   the band's own draw submission, before the band's existing CP_DRAW_INDX,
#   the stream carries that binning-branch SP/FS state (9 dw), the GRAS/RB
#   pair (4 dw), a VS-only CP_DRAW_INDX_OP with the band's own vertices
#   (4 dw), CP_WAIT_FOR_IDLE (2 dw) and then restores the band's own FS/SP/
#   GRAS/RB state (46 dw: SP_SP_CTRL, SP_FS_LENGTH 5, SP_FS_CTRL_REG0/1 the
#   bind's words, SP_FS_OBJ_OFFSET/START, FS SHADER + FS CONSTANTS reload,
#   GRAS_SC_CONTROL 0, RB_RENDER_CONTROL rbrc) so the band's draw itself is
#   b703a's byte for byte.  b703b/c/d/e/f are OFF.  Everything else is
#   b703a's:
#
#     fo21 (slot 0, surface 2, @512): r1,r2,r3 reads, marker 0x69
#     fo7  (slot 1, surface 2, @256): r4,r5,r6 reads, marker 0x60
#     fo18 (slot 2, surface 2, @512): B <- 0.6 (0x99), marker 0x50
#     fo20 (slot 3, surface 1, @256): B 0x00 G 0x80 R 0xbf, marker 0x58
#
# THE PREDICTION, WRITTEN BEFORE ANY FLASH (docs/11 7.290)
#
#   STATE_PERSISTED            fo21 0x69bf8000 (reads fo20's 0x58bf8000),
#                              fo7 0x60bf8000, fo18 0x50bf8099,
#                              fo20 0x58bf8000
#   STAGE_TRANSITION_RESET     fo21 0x69000000 (reads cleared), fo7 0x60000000,
#                              fo18 0x50000099, fo20 0x58bf8000
#
#   verdict line  VERDICT: <CATEGORY> [<detail>] -- <message>
#
# ATTEMPT 2 (docs/11 7.292).  Attempt 1 booted GPU_FAILURE [gpu_band_refused]
# (7.291): the block was gated on the band globals only, which are still set
# while drawSurface() builds the 64x64 CONTROL draw (gOP2C3Geom = &kGeom64), so
# it landed in the control's stream (witness rc 0x0003c020 = w 64) and the
# control's draw hung the pipe.  Attempt 2 adds ONE gate term,
# gOP2C3Geom == &gOP2DrawGeom, so the block is emitted in the band's own draw
# stream only; the witness rc is then 0x0003d260 / 0x0003c260 (w 1242) and the
# control's stream is b703a's byte for byte.  Everything else is attempt 1's.
#
# USAGE
#
#   tools/b703d2-run.sh [capture_seconds]        (default 90)
#
set -uo pipefail
cd "$(dirname "$0")/.."

SECS="${1:-90}"
L="out/b703d2-cycle.log"
B1="out/b703d2-b1.img"
B2="out/b703d2-b2.img"
FB="$HOME/Downloads/vivo_fastboot/fastboot"

# THE RUNNER PERSISTS ITS OWN STDOUT. The closure marker `=== captured N
# bytes` is printed by cycle.sh to stdout only; a piped invocation lost it
# once (docs/11 7.243). Re-exec through tee once so the marker is always on
# disk.
if [ -z "${OP2_B703D2_TEE:-}" ]; then
	OP2_B703D2_TEE=1 exec "$0" "$@" 2>&1 | tee "out/b703d2-run.log"
	exit ${PIPESTATUS[0]}
fi

echo "=== b703d2 -- a VS-only (no-FS) draw before each band draw: the band runs fo21/fo7/fo18/fo20 with fo20 redirected to surface 1 and, inside its own submission, a binning-branch SP/FS state + VS-only CP_DRAW_INDX + restore; does fo21 still read fo20's output (STATE_PERSISTED) or is it cleared (STAGE_TRANSITION_RESET)?"
echo

for f in "$B1" "$B2"; do
	if [ ! -f "$f" ]; then
		echo "REFUSING: $f does not exist."
		exit 2
	fi
done
echo "image b1 $(shasum -a 256 "$B1" | cut -d' ' -f1)"
echo "image b2 $(shasum -a 256 "$B2" | cut -d' ' -f1)"

# NOT `strings | grep -q` (pipefail + SIGPIPE on the first match -- cost b679 a
# run). `grep -c` reads to the end.
NMARK=$(strings -a "$B1" | grep -cF 'b703d2 VSO -- the')
if [ "$NMARK" -eq 0 ]; then
	echo "REFUSING: $B1 does not carry the b703d2 identity string."
	exit 2
fi
# THE WITNESS FORMAT STRING MUST BE IN THE IMAGE. An image without it could
# never print the line the verdict requires, and every capture would be
# refused as invalid_no_isolate_witness -- after a wasted cycle.
NWIT=$(strings -a "$B1" | grep -cF 'b703d2 VSO band %ux%u prog %s hlsq1 0x%08x XY 4->r1.x ZW 2->r0.z clip 0x%08x hlsq3 0x%08x fsfp %u vsfp %u swap %u mrt0 %u')
if [ "$NWIT" -eq 0 ]; then
	echo "REFUSING: $B1 carries no b703d2 band witness format string, so this image"
	echo "          could not prove its stream carried the probes."
	exit 2
fi
# THE CONSTANT-RESET DECODE STRING MUST BE IN THE IMAGE TOO: the verdict
# checks fo20's instruction words through it, and without it the boot would
# be refused as partial_no_encoding_evidence.
NCC=$(strings -a "$B1" | grep -cF 'b703d2 VSO %ux%u prog %s B 0x%08x/0x%08x G 0x%08x/0x%08x R 0x%08x/0x%08x')
if [ "$NCC" -eq 0 ]; then
	echo "REFUSING: $B1 carries no b703d2 VSO decode format string, so the"
	echo "          distinct-channel instruction could not be tied to its words."
	exit 2
fi
# THE ROW-MAP FORMAT STRINGS MUST BE IN THE IMAGE TOO. The verdict requires
# rows/cols/par for every non-modal slot; an image without them could never
# produce the map and would be refused as invalid_no_rowhist.
NRH=$(strings -a "$B1" | grep -cF 'rows seq %u slot 0x%08x -- %s')
if [ "$NRH" -eq 0 ]; then
	echo "REFUSING: $B1 carries no rows format string, so this boot could not"
	echo "          print the per-row map the verdict requires."
	exit 2
fi
NGT=$(strings -a "$B1" | grep -cF 'op2gt=1')
if [ "$NGT" -eq 0 ]; then
	echo "REFUSING: $B1 has no op2gt=1, so the band never runs and every"
	echo "          string check would pass on an empty boot."
	exit 2
fi
NBBOX=$(strings -a "$B1" | grep -cF '/r%u-%u/c%u-%u')
if [ "$NBBOX" -eq 0 ]; then
	echo "REFUSING: $B1 carries no bbox format string, so this boot could not"
	echo "          answer its own question even if every draw retired."
	exit 2
fi
# THE VSO AND RST WITNESS FORMATS MUST BE IN THE IMAGE TOO: they are the
# lines that prove the VS-only draw and its restore are in the band's
# stream, and without them the verdict would refuse every capture as
# invalid_no_vso_witness.
ND2=$(strings -a "$B1" | grep -cF 'b703d2 VSO prog %s dw %u spc 0x%08x len %u c0 0x%08x c1 0x%08x off 0x%08x sc 0x%08x rc 0x%08x -- VS-only draw')
ND3=$(strings -a "$B1" | grep -cF 'b703d2 RST prog %s dw %u spc 0x%08x len %u c0 0x%08x c1 0x%08x off 0x%08x fs %u sc 0x%08x rc 0x%08x')
if [ "$ND2" -eq 0 ] || [ "$ND3" -eq 0 ]; then
	echo "REFUSING: $B1 carries no b703d2 VSO/RST witness format string ($ND2/$ND3),"
	echo "          so this image could not prove its stream carried the draw."
	exit 2
fi
# THE PREVIOUS BUILDS' MARKERS MUST BE GONE: b703f's, b703e's, b703d's,
# b703c's, b703b's and b703a's identity and witness strings must not survive
# in this image (a marker that matches two builds cannot identify either).
NOLD=$(strings -a "$B1" | grep -cF 'b703f FP')
NOLD2=$(strings -a "$B1" | grep -cF 'b703e INV')
NOLD3=$(strings -a "$B1" | grep -cF 'b703d VS')
NOLD4=$(strings -a "$B1" | grep -cF 'b703c HLSQ')
NOLD5=$(strings -a "$B1" | grep -cF 'b703b DECL2')
NOLD6=$(strings -a "$B1" | grep -cF 'b703 SWITCH')
NOLD=$((NOLD + NOLD2 + NOLD3 + NOLD4 + NOLD5 + NOLD6))
if [ "$NOLD" -ne 0 ]; then
	echo "REFUSING: $B1 still carries $NOLD b703a..b703f string(s) from the"
	echo "          previous builds, so the image is not a clean b703d2."
	exit 2
fi
echo "identity present ($NMARK), witness format ($NWIT), decode format ($NCC), rows format ($NRH), op2gt=1 present ($NGT), bbox format ($NBBOX), VSO format ($ND2), RST format ($ND3), old markers absent ($NOLD)"

# A previous build's images must not be flashed by accident. 03cc3eb2 and
# dc0a5b4e are the b696 pair, aa067dcf/0a4c5e8e the b697 pair, 0e35f44c and
# 28989b85 the b698 pair, 2293edc3/6f13985b the b699 pair, afccc5d3/c2dfdc7c
# the b701 pair, a682b4ce/2d152e33 the b702 pair, 53789c81/53850208 the
# b703c pair, e1b23c52/574362ca the b703d pair, ee5a2e5f/2cee6a28 the b703e
# pair, be5b443d/5059e5e4 the b703f pair, 31c0b4eb/af967cd5 the b703d2
# attempt-1 pair (the control-stream hang); the rest are b678..b703f.
for h in 126c86a3 375f1b26 129c2335 4b64a59e 8034c4f5 7919653b 76f9b892 b1c85b33 a579abcd c2c0a34e a1310740 f62974b8 dfe13869 eaf5c388 564c2b9d d3b92c82 7dfbdc2f 784c600e 2942ed82 2594e075 8975a1f2 ea7b9415 2850d82d 711e6551 5ef494ad 6f838d70 40f87fb6 a6011b6e 187873d5 25ab6be7 82914149 46a50176 e860e4f9 e748bdc0 fe1fb65d d4a068dc ffe4a9a7 ed249067 c2baec3d 12fca911 03cc3eb2 dc0a5b4e aa067dcf 0a4c5e8e 0e35f44c 28989b85 2293edc3 6f13985b afccc5d3 c2dfdc7c a682b4ce 2d152e33 144427c4 2566ac97 1dddddf3 c7fed3ae 53789c81 53850208 e1b23c52 574362ca ee5a2e5f 2cee6a28 be5b443d 5059e5e4 31c0b4eb af967cd5; do
	if shasum -a 256 "$B1" | cut -d' ' -f1 | grep -q "^$h"; then
		echo "REFUSING: $B1 is a b678..b703f or b703d2-attempt-1 image."
		exit 2
	fi
done

# The phone must be IN FASTBOOT. /dev/cu.usbmodem* present with no fastboot
# device means it is running XNU or the shim console, and it needs a POWER
# CYCLE -- which this script must never perform. Ask the operator.
if ! perl -e 'alarm 10; exec @ARGV' "$FB" devices 2>/dev/null | grep -q .; then
	echo "REFUSING: no fastboot device."
	if ls /dev/cu.usbmodem* >/dev/null 2>&1; then
		echo "          /dev/cu.usbmodem* is present, so the phone is running"
		echo "          XNU or the shim console, not fastboot. Ask the operator"
		echo "          to unplug and re-plug the cable -- that does not cut"
		echo "          battery power, so the ring survives -- and re-run."
	fi
	exit 4
fi

echo
echo "=== flashing and capturing (${SECS}s per boot)"
B1="$B1" B2="$B2" tools/cycle.sh "$SECS" "$L"
RC=$?
echo "cycle exit=$RC"
if [ "$RC" -eq 4 ]; then
	echo "cycle exited 4: the device left fastboot while the build ran and"
	echo "nothing was flashed. The runner is working; re-run."
	exit 4
fi

echo
echo "=== verdict"
tools/b703d2-verdict.sh b703d2
V=$?

echo
echo "=== the witness"
grep -a 'b703d2 VSO band ' "$L" | head -8 | cut -c1-340
echo
echo "=== the fo20 decode"
grep -a 'b703d2 VSO ' "$L" | grep -v 'VSO band ' | grep -v 'VSO prog ' | grep -v 'VSO -- the ' | head -4 | cut -c1-340
echo
echo "=== the VSO / RST witnesses"
grep -a 'b703d2 VSO prog ' "$L" | head -4 | cut -c1-340
grep -a 'b703d2 RST prog ' "$L" | head -4 | cut -c1-340
echo
echo "=== the row map"
grep -a ': surface rows seq ' "$L" | head -4 | cut -c1-220
grep -a ': surface cols seq ' "$L" | head -4 | cut -c1-220
grep -a ': surface par seq ' "$L" | head -4 | cut -c1-220
echo
echo "=== the lines the verdict rests on"
grep -a ': surface histogram:' "$L" | head -6 | cut -c1-320
grep -a 'bbox seq ' "$L" | head -4 | cut -c1-320
echo
echo "=== the band draws"
grep -a 'b587 M3 surface 2 box 64' "$L" | sed 's/.*seq /seq /' | cut -c1-120
exit $V
