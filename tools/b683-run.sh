#!/bin/bash
#
# b682 -- WHICH OF b681's TWO FIELDS MOVED THE THIRD SLOT? (separation boot)
#
# WHY THIS BOOT
#
#   b681 wrote one mechanism in two registers at once, band-only:
#     clip   0x01bb0000 -> 0x01bb1000   bit 12 IJ_PERSP_CENTER
#     hlsq3  0x3f3f3f3f -> 0x3f3f3f04   IJPERSPCENTERREGID = regid(1,0) = r1.x
#   and booted `pass_ij_flat_moved`: every box `1 distinct in 4096`, the
#   third slot 0x40 -> 0x00 in all four programs. Two fields moved in one
#   boot, so the boot cannot say which acted (docs/11 7.238).
#
# THE CHANGE -- ONE VARIABLE against b681
#
#   clip    0x01bb1000   IJ_PERSP_CENTER KEPT (bit 12, a3xx.xml:782)
#   hlsq3   0x3f3f3f3f   the b681 regid REVERTED to A306_HLSQ3: no IJ
#                        destination named
#
#   Everything else byte-identical to b681: same cycle (fo6/fo7/fo8/fo11),
#   same geometry, same marker machinery, witness on every band draw.
#   Both values are re-derived from a3xx.xml by `tools/ir3.py verify-ij` and
#   printed by `ir3.py ij b682`.
#
# THE PREDICTION, WRITTEN BEFORE ANY FLASH (docs/11 7.239)
#
#   third slot back at 0x40   pass_clip_only_unchanged. The REGID field is
#   (every box flat)          the actor: naming a register is what moved the
#                             slot in b681; the enable alone does nothing.
#   third slot still 0x00     pass_clip_only_moved. The ENABLE bit alone
#   (every box flat)          zeroes the slot; the regid is not the actor.
#   a second value in a       pass_clip_ramp. Unexpected; a finding.
#   PROPER sub-rectangle
#   a second value spanning   partial_clip_unplaced. REFUSE to place it.
#   the whole box
#
# USAGE
#
#   tools/b683-run.sh [capture_seconds]        (default 90)
#
set -uo pipefail
cd "$(dirname "$0")/.."

SECS="${1:-90}"
L="out/b683-cycle.log"
B1="out/b683-b1.img"
B2="out/b683-b2.img"
FB="$HOME/Downloads/vivo_fastboot/fastboot"

echo "=== b682 -- separation: which of b681's two fields moved the third slot?"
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
NMARK=$(strings -a "$B1" | grep -cF 'b683 TRANSFORM+IJ')
if [ "$NMARK" -eq 0 ]; then
	echo "REFUSING: $B1 does not carry the b682 identity string."
	exit 2
fi
# THE WITNESS FORMAT STRING MUST BE IN THE IMAGE. An image without it could
# never print the line the verdict requires, and every capture would be
# refused as invalid_no_ij_witness -- after a wasted cycle.
NWIT=$(strings -a "$B1" | grep -cF 'b683 TRANSFORM+IJ band %ux%u clip 0x%08x hlsq3 0x%08x')
if [ "$NWIT" -eq 0 ]; then
	echo "REFUSING: $B1 carries no b682 witness format string, so this image"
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
for h in 126c86a3 375f1b26 129c2335 4b64a59e 8034c4f5 7919653b 76f9b892 b1c85b33 a579abcd c2c0a34e a1310740 f62974b8; do
	if shasum -a 256 "$B1" | cut -d' ' -f1 | grep -q "^$h"; then
		echo "REFUSING: $B1 is a b678..b682 image or the first b681 pair."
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
tools/b683-verdict.sh b683
V=$?

echo
echo "=== the witness"
grep -a 'b683 TRANSFORM+IJ' "$L" | head -2 | cut -c1-320
echo
echo "=== the lines the verdict rests on"
grep -a ': surface histogram:' "$L" | head -4 | cut -c1-320
grep -a 'bbox seq ' "$L" | head -4 | cut -c1-320
echo
echo "=== the band draws"
grep -a 'b587 M3 surface 2 box 64' "$L" | sed 's/.*seq /seq /' | cut -c1-120
exit $V
