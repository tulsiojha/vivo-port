#!/bin/bash
#
# b681 -- DOES THE IJ INTERPOLATOR DELIVER THE FRAGMENT COORDINATE?
#
# WHY THIS BOOT
#
#   b680 measured every box `1 distinct` with b678's cycle restored, and the
#   b680 value is the target centre (621 = w/2 or 311 ~ w/4), constant over the
#   4096 fragments. A zero-boot audit of the driver against fd3 (docs/11 7.237)
#   found the one coordinate field this driver has never written: the IJ
#   (interpolated position) path.
#
#     GRAS_CL_CLIP_CNTL bits 12..15   IJ_PERSP_CENTER .. IJ_NON_PERSP_CENTROID
#                                     driver writes 0x01bb0000: all four CLEAR
#     HLSQ_CONTROL_3_REG (0x2203)     the four destination regids
#                                     driver writes 0x3f3f3f3f: all 63 = NONE
#
#   b654 added ZCOORD|WCOORD (bits 23/24, the z/w half) from fd3_emit.c:576;
#   the x/y half is this pair, which fd3 sets (fd3_gmem.c:595,
#   fd3_program.c:245) and this driver never has.
#
# THE CHANGE -- ONE MECHANISM, TWO FIELDS, BAND-ONLY
#
#   1. GRAS_CL_CLIP_CNTL for the band: 0x01bb0000 -> 0x01bb1000
#      (bit 12 = IJ_PERSP_CENTER; a3xx.xml:782).
#   2. HLSQ_CONTROL_3_REG: 0x3f3f3f3f -> 0x3f3f3f04
#      = IJPERSPCENTERREGID(regid(1,0)) with the other three left at 63 --
#      naming r1.x, the first input register the scan programs read.
#      regid(1,0) = 4 (regid = 4*reg + comp, tools/ir3.py); fd3's literal
#      regid(0,0) is NOT copied because in this driver r0 is the FS output.
#
#   Both values are re-derived from a3xx.xml by `tools/ir3.py verify-ij`, and
#   the same script prints the pair the witness line must carry (`ir3.py ij
#   b681`). Band-only on the b676 predicate shape: every other draw still
#   writes the 1:1 viewport and the bypass.
#
#   Nothing else moves: same cycle as b680 (fo6/fo7/fo8/fo11), same geometry,
#   same marker machinery, no GPU init, no firmware, no ring submission, no
#   texture sampler.
#
# THE PREDICTION, WRITTEN BEFORE ANY FLASH
#
#   fo6 (and fo11) box no longer `1 distinct`,  pass_ij_ramp. B = r1.x/1242
#   a second value in a PROPER sub-rectangle  steps with the column: the
#                                             fragment's position reaches the
#                                             shader and the IJ interpolator
#                                             is the coordinate mechanism.
#
#   every box still `1 distinct`              pass_ij_flat. The IJ enable is
#                                             not the lever; the a306-vs-a3xx
#                                             divergence moves to the VS-side
#                                             position export.
#
#   a second value spanning the whole box     partial_ij_unplaced. REFUSE to
#                                             place it; the next measurement
#                                             needs a per-row histogram.
#
# USAGE
#
#   tools/b681-run.sh [capture_seconds]        (default 90)
#
set -uo pipefail
cd "$(dirname "$0")/.."

SECS="${1:-90}"
L="out/b681-cycle.log"
B1="out/b681-b1.img"
B2="out/b681-b2.img"
FB="$HOME/Downloads/vivo_fastboot/fastboot"

echo "=== b681 -- the IJ interpolator: does the coordinate ramp?"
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
NMARK=$(strings -a "$B1" | grep -cF 'b681 IJ PERSP')
if [ "$NMARK" -eq 0 ]; then
	echo "REFUSING: $B1 does not carry the b681 identity string."
	exit 2
fi
# THE WITNESS FORMAT STRING MUST BE IN THE IMAGE. An image without it could
# never print the line the verdict requires, and every capture would be
# refused as invalid_no_ij_witness -- after a wasted cycle.
NWIT=$(strings -a "$B1" | grep -cF 'b681 IJ PERSP band %ux%u clip 0x%08x hlsq3 0x%08x')
if [ "$NWIT" -eq 0 ]; then
	echo "REFUSING: $B1 carries no b681 witness format string, so this image"
	echo "          could not prove its stream carried the change."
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
echo "identity present ($NMARK), witness format ($NWIT), op2gt=1 present ($NGT), bbox format ($NBBOX)"

# A previous build's images must not be flashed by accident. 76f9b892 and
# b1c85b33 are the FIRST b681 pair, whose witness printed once per boot and
# fell outside the ring's retained window -- the ring dump then carried no
# identity line. The current pair prints it on every band draw.
for h in 126c86a3 375f1b26 129c2335 4b64a59e 8034c4f5 7919653b 76f9b892 b1c85b33; do
	if shasum -a 256 "$B1" | cut -d' ' -f1 | grep -q "^$h"; then
		echo "REFUSING: $B1 is a b678/b679/b680 image or the first b681 pair."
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
tools/b681-verdict.sh b681
V=$?

echo
echo "=== the witness"
grep -a 'b681 IJ PERSP' "$L" | head -2 | cut -c1-320
echo
echo "=== the lines the verdict rests on"
grep -a ': surface histogram:' "$L" | head -4 | cut -c1-320
grep -a 'bbox seq ' "$L" | head -4 | cut -c1-320
echo
echo "=== the band draws"
grep -a 'b587 M3 surface 2 box 64' "$L" | sed 's/.*seq /seq /' | cut -c1-120
exit $V
