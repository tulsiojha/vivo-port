#!/bin/bash
#
# b680 -- IS THE SECOND VALUE IN THE BOX PLACED, OR IS THERE NO SECOND VALUE?
#
# WHY THIS BOOT
#
#   b679 changed two things at once. It added fo12 (cat1) to the band cycle AND
#   it reordered the cycle to `fo12/fo11/fo6/fo11`, so every program's position
#   in the sweep moved and with it the arm each draw sees. The capture then
#   showed something no b678 box had shown:
#
#     b678  every box  1 distinct
#     b679  every box  4 distinct -- 0x...0000 x3923, 0x...ff0000 x163,
#                                     and two slots with a count of 1
#
#   and 163 of 4096 fragments sat at a value of 1242 or more. That is the first
#   per-fragment structure this project has seen, and nothing in the capture
#   says whether it is the cat1 program, the cycle order, or something that was
#   always there and b678's own printer could not see.
#
#   b679's verdict was `invalid_cat1_zero_rail`: every dword of fo12's box
#   pairs B == R at 0x00, and that is the same observation under "honoured"
#   (r1 < 0.002) and under "ignored" (slots 1 and 3 both < 0.002). The register
#   question is closed by arithmetic, not by a boot: no slot holds a fractional
#   value (621, 311, >= 1242), so a bit copy puts every one of them on a rail,
#   and cat1 has no scaled form -- a scale lives in cat2, whose field b678
#   already showed to be ignored. There is nothing left to ask there.
#
# THE CHANGE -- ONE VARIABLE AND ONE MEASUREMENT
#
#   1. THE CYCLE GOES BACK TO b678's, entry for entry:
#        fo6 (0x40, r1,r2,r3)  fo7 (0x60, r4,r5,r6)
#        fo8 (0x70, r7,r8,r9)  fo11 (0xa0, r1,r3,r1)
#      same programs, same words, same order as the two boots whose boxes were
#      flat. fo12 stays in the table, unselected: a program that runs is a
#      program whose arm moves, and this boot has one variable.
#
#   2. THE HISTOGRAM PRINTS WHERE. Per slot, the bounding box of the fragments
#      that carry that value, in the same compacted row-major grid the box is
#      indexed in. A count is not a shape.
#
#   Two driver defects found while reading the b679 capture ride along and are
#   NOT experimental variables: 0xb0 is now in kOp2DiagMarkers (it never was,
#   so fo12's box stopped being histogrammed after ten draws and the
#   discriminator was measured once in three draws), and the histogram stores
#   `gOP2DrawBox[b]` instead of `meas[b]` (the printed value must be the one
#   that was counted -- `meas` is strided, so for b >= box it is a pixel
#   outside the measurement window).
#
#   Nothing else moves: no GPU initialisation, no firmware, no ring submission,
#   no texture sampler, no geometry, no marker machinery.
#
# THE PREDICTION, WRITTEN BEFORE ANY FLASH
#
#   every box 1 distinct        pass_box_flat. The bimodality was a property of
#                               the cycle/arm, not of the fragment. §7.226's
#                               "the coordinate arrives as the target centre,
#                               not per fragment" stands unchanged, and the
#                               fragment coordinate is not in this register.
#
#   a second value inside a     pass_box_region. The value has a place, so it
#   PROPER sub-rectangle        is a function of the fragment's position. A row
#                               band means it depends on y, a column band on x,
#                               a corner on both -- and the axis names which
#                               coordinate the slot is carrying.
#
#   a second value spanning     partial_box_uninformative. REFUSE to place it:
#   the whole box               a bounding box cannot distinguish "everywhere"
#                               from "scattered", and the next measurement has
#                               to be a per-row histogram.
#
#   the same program flat in    partial_box_inconsistent. REFUSE: the box is
#   one draw and not another    not a property of the program, so no shape here
#                               can be attributed to a fragment.
#
# USAGE
#
#   tools/b680-run.sh [capture_seconds]        (default 90)
#
set -uo pipefail
cd "$(dirname "$0")/.."

SECS="${1:-90}"
L="out/b680-cycle.log"
B1="out/b680-b1.img"
B2="out/b680-b2.img"
FB="$HOME/Downloads/vivo_fastboot/fastboot"

echo "=== b680 -- where the second value is"
echo

for f in "$B1" "$B2"; do
	if [ ! -f "$f" ]; then
		echo "REFUSING: $f does not exist."
		exit 2
	fi
done
echo "image b1 $(shasum -a 256 "$B1" | cut -d' ' -f1)"
echo "image b2 $(shasum -a 256 "$B2" | cut -d' ' -f1)"

# NOT `strings | grep -q`. Under `set -o pipefail`, grep -q exits at the first
# match, strings is killed by SIGPIPE, and the PIPELINE's status is the failure
# -- so a correct image is refused with "does not carry the identity string".
# `grep -c` reads to the end. This cost b679 one run of its own runner.
NMARK=$(strings -a "$B1" | grep -cF 'b680 BOX SHAPE')
if [ "$NMARK" -eq 0 ]; then
	echo "REFUSING: $B1 does not carry the b680 identity string."
	exit 2
fi
NGT=$(strings -a "$B1" | grep -cF 'op2gt=1')
if [ "$NGT" -eq 0 ]; then
	echo "REFUSING: $B1 has no op2gt=1, so the band never runs and every"
	echo "          string check would pass on an empty boot."
	exit 2
fi
# THE MEASUREMENT MUST BE IN THE IMAGE. b680's whole result is the bbox field;
# an image without the format string would boot, run the band, and produce a
# capture that reads exactly like a b678 box count. Check the field, not the
# build.
NBBOX=$(strings -a "$B1" | grep -cF '/r%u-%u/c%u-%u')
if [ "$NBBOX" -eq 0 ]; then
	echo "REFUSING: $B1 carries no bbox format string, so this boot could not"
	echo "          answer its own question even if every draw retired."
	exit 2
fi
echo "identity present ($NMARK), op2gt=1 present ($NGT), bbox format ($NBBOX)"

# A previous build's images must not be flashed by accident. Each hash is the
# first 8 characters of the sha256 that build's runner printed.
for h in 126c86a3 375f1b26 129c2335 4b64a59e; do
	if shasum -a 256 "$B1" | cut -d' ' -f1 | grep -q "^$h"; then
		echo "REFUSING: $B1 is a b678 or b679 image."
		exit 2
	fi
done

# The phone must be IN FASTBOOT. /dev/cu.usbmodem* present with no fastboot
# device means it is running XNU or the shim console, and it needs a POWER
# CYCLE -- which this script must never perform. Ask the operator.
if ! "$FB" devices 2>/dev/null | grep -q .; then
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
tools/b680-verdict.sh b680
V=$?

echo
echo "=== the lines the verdict rests on"
grep -a ': surface histogram:' "$L" | head -4 | cut -c1-320
grep -a 'bbox seq ' "$L" | head -4 | cut -c1-320
echo
echo "=== the band draws"
grep -a 'b587 M3 surface 2 box 64' "$L" | sed 's/.*seq /seq /' | cut -c1-120
exit $V
