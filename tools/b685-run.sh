#!/bin/bash
#
# b685 -- THE IJ PAIR ON TOP OF b684's FRAGCOORD DESTINATION
#
# WHY THIS BOOT
#
#   b684 moved HLSQ_CONTROL_1.FRAGCOORDXYREGID from r0.x to r1.x (the first
#   input register the band programs read) and turned the IJ pair off. The
#   reading MOVED -- all three read slots became 0x40 (~311 = w/4) -- but the
#   box was still `1 distinct in 4096` (docs/11 7.243): the destination is
#   honoured and no per-fragment coordinate arrives.
#   b681/b682/b683 ran the IJ pair with FRAGCOORD still at r0.x (the register
#   the shader overwrites) and the third slot read 0.00 flat.
#
# THE CHANGE -- b681's IJ pair on top of b684 (one mechanism, two fields)
#
#   clip   0x018b0000 -> 0x018b1000   bit 12 IJ_PERSP_CENTER (b681's clip)
#   hlsq3  0x3f3f3f3f -> 0x3f3f3f04   IJPERSPCENTERREGID = regid(1,0) = r1.x
#   hlsq1  0x02040100                 unchanged from b684 (XY 4 -> r1.x)
#
#   Everything else byte-identical to b684: same cycle (fo6/fo7/fo8/fo11),
#   same viewport transform (gOP2B676 = 1), same geometry, same marker
#   machinery, witness on every band draw. The literals are re-derived from
#   a3xx.xml by `tools/ir3.py verify-ij`; `ir3.py hlsq1 b685` prints the
#   HLSQ_CONTROL_1 value.
#
# THE PREDICTION, WRITTEN BEFORE ANY FLASH (docs/11 7.244)
#
#   the interpolator delivers   pass_fragcoord_ramp. The first read slot (B)
#   the interpolated position   becomes a column ramp over the 64-px window
#   to r1.x                      (x 0..63 -> 0..13, ~13 distinct values).
#   the enable only zeroes the  pass_fragcoord_flat_moved. Every box is
#   slot, as in b682/b683        1 distinct at 0x40000000 / 0x60000000 /
#                                0x70000000 / 0xa0000000 (B=G=R=0x00).
#   b684's dword 0x40404040     the pair did nothing at all.
#   a second value spanning     partial_fragcoord_unplaced. REFUSE to place it.
#   the whole box
#
# USAGE
#
#   tools/b685-run.sh [capture_seconds]        (default 90)
#
set -uo pipefail
cd "$(dirname "$0")/.."

SECS="${1:-90}"
L="out/b685-cycle.log"
B1="out/b685-b1.img"
B2="out/b685-b2.img"
FB="$HOME/Downloads/vivo_fastboot/fastboot"

# THE RUNNER PERSISTS ITS OWN STDOUT. The closure marker `=== captured N
# bytes` is printed by cycle.sh to stdout only; b684's invocation piped the
# output through `tail` and the marker was lost (docs/11 7.243). Re-exec
# through tee once so the marker is always on disk.
if [ -z "${OP2_B685_TEE:-}" ]; then
	OP2_B685_TEE=1 exec "$0" "$@" 2>&1 | tee "out/b685-run.log"
	exit ${PIPESTATUS[0]}
fi

echo "=== b685 -- FRAGCOORD r1.x + b681 IJ pair: does the interpolated position ramp?"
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
NMARK=$(strings -a "$B1" | grep -cF 'b685 FRAGCOORD R1X+IJ')
if [ "$NMARK" -eq 0 ]; then
	echo "REFUSING: $B1 does not carry the b685 identity string."
	exit 2
fi
# THE WITNESS FORMAT STRING MUST BE IN THE IMAGE. An image without it could
# never print the line the verdict requires, and every capture would be
# refused as invalid_no_fragcoord_witness -- after a wasted cycle.
NWIT=$(strings -a "$B1" | grep -cF 'b685 FRAGCOORD R1X+IJ band %ux%u hlsq1 0x%08x XY 4->r1.x ZW 2->r0.z clip 0x%08x hlsq3 0x%08x')
if [ "$NWIT" -eq 0 ]; then
	echo "REFUSING: $B1 carries no b685 witness format string, so this image"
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

# A previous build's images must not be flashed by accident. dfe13869 and
# eaf5c388 are the b683 pair.
for h in 126c86a3 375f1b26 129c2335 4b64a59e 8034c4f5 7919653b 76f9b892 b1c85b33 a579abcd c2c0a34e a1310740 f62974b8 dfe13869 eaf5c388 564c2b9d d3b92c82; do
	if shasum -a 256 "$B1" | cut -d' ' -f1 | grep -q "^$h"; then
		echo "REFUSING: $B1 is a b678..b683 image."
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
tools/b685-verdict.sh b685
V=$?

echo
echo "=== the witness"
grep -a 'b685 FRAGCOORD R1X+IJ band' "$L" | head -2 | cut -c1-320
echo
echo "=== the lines the verdict rests on"
grep -a ': surface histogram:' "$L" | head -4 | cut -c1-320
grep -a 'bbox seq ' "$L" | head -4 | cut -c1-320
echo
echo "=== the band draws"
grep -a 'b587 M3 surface 2 box 64' "$L" | sed 's/.*seq /seq /' | cut -c1-120
exit $V
