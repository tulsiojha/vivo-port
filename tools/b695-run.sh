#!/bin/bash
#
# b695 -- THE REGISTER FOOTPRINT: fd3's FULLREGFOOTPRINT (VS 2, FS 4)
#
# WHY THIS BOOT
#
#   b684 measured every scan slot flat with HLSQ_CONTROL_1's FRAGCOORD
#   destination at r1.x (docs/11 7.243), and b685's IJ pair did not move it
#   either. Every bind since b343 told the SP each shader uses ONE register
#   (FULLREGFOOTPRINT 1) while the programs read r1..r3. fd3 derives the
#   footprint from the program's own register count (fd3_program.c):
#   VS 2, FS 4. b695 writes fd3's values and runs b684's exact stream.
#
# THE CHANGE -- one field, two stages
#
#   SP_VS_CTRL_REG0.FULLREGFOOTPRINT  1 -> 2   (kIr3FetchVertex touches r0,r1)
#   SP_FS_CTRL_REG0.FULLREGFOOTPRINT  1 -> 4   (fo6/fo11 touch r0..r3)
#   HALFREGFOOTPRINT stays 1 (no half register is used)
#   Everything else byte-identical to b684: same cycle (fo6/fo7/fo8/fo11),
#   hlsq1 0x02040100, clip 0x018b0000, hlsq3 0x3f3f3f3f, viewport transform,
#   geometry, markers, witness on every band draw.
#   fo7/fo8 read r4..r9, outside a 4-register footprint: they run unchanged
#   and are NOT JUDGED.
#
# THE PREDICTION, WRITTEN BEFORE ANY FLASH (docs/11 7.262)
#
#   fo6's B slot becomes a           -> pass_fragcoord_ramp
#   column ramp over the 64-px
#   window (~13 distinct values)
#   a second value spanning the      -> partial_fragcoord_unplaced
#   whole box
#   flat, a different dword from     -> pass_fragcoord_flat_moved
#   b684's baseline
#   flat, every dword equal to       -> pass_fragcoord_flat_b684
#   b684's measured baseline
#   witness fsfp != 4 or vsfp != 2   -> invalid_footprint_not_carried
#
# USAGE
#
#   tools/b695-run.sh [capture_seconds]        (default 90)
#
set -uo pipefail
cd "$(dirname "$0")/.."

SECS="${1:-90}"
L="out/b695-cycle.log"
B1="out/b695-b1.img"
B2="out/b695-b2.img"
FB="$HOME/Downloads/vivo_fastboot/fastboot"

# THE RUNNER PERSISTS ITS OWN STDOUT. The closure marker `=== captured N
# bytes` is printed by cycle.sh to stdout only; b684's invocation piped the
# output through `tail` and the marker was lost (docs/11 7.243). Re-exec
# through tee once so the marker is always on disk.
if [ -z "${OP2_B695_TEE:-}" ]; then
	OP2_B695_TEE=1 exec "$0" "$@" 2>&1 | tee "out/b695-run.log"
	exit ${PIPESTATUS[0]}
fi

echo "=== b695 -- the register footprint: fd3's FULLREGFOOTPRINT (VS 2, FS 4)"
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
NMARK=$(strings -a "$B1" | grep -cF 'b695 FOOTPRINT -- the')
if [ "$NMARK" -eq 0 ]; then
	echo "REFUSING: $B1 does not carry the b695 identity string."
	exit 2
fi
# THE WITNESS FORMAT STRING MUST BE IN THE IMAGE. An image without it could
# never print the line the verdict requires, and every capture would be
# refused as invalid_no_footprint_witness -- after a wasted cycle.
NWIT=$(strings -a "$B1" | grep -cF 'b695 FOOTPRINT band %ux%u hlsq1 0x%08x XY 4->r1.x ZW 2->r0.z clip 0x%08x hlsq3 0x%08x fsfp %u vsfp %u')
if [ "$NWIT" -eq 0 ]; then
	echo "REFUSING: $B1 carries no b695 witness format string, so this image"
	echo "          could not prove its stream carried the register footprint."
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

# A previous build's images must not be flashed by accident. ffe4a9a7 and
# ed249067 are the b694 pair; the rest are b678..b693.
for h in 126c86a3 375f1b26 129c2335 4b64a59e 8034c4f5 7919653b 76f9b892 b1c85b33 a579abcd c2c0a34e a1310740 f62974b8 dfe13869 eaf5c388 564c2b9d d3b92c82 7dfbdc2f 784c600e 2942ed82 2594e075 8975a1f2 ea7b9415 2850d82d 711e6551 5ef494ad 6f838d70 40f87fb6 a6011b6e 187873d5 25ab6be7 82914149 46a50176 e860e4f9 e748bdc0 fe1fb65d d4a068dc ffe4a9a7 ed249067; do
	if shasum -a 256 "$B1" | cut -d' ' -f1 | grep -q "^$h"; then
		echo "REFUSING: $B1 is a b678..b694 image."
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
tools/b695-verdict.sh b695
V=$?

echo
echo "=== the witness"
grep -a 'b695 FOOTPRINT band ' "$L" | head -4 | cut -c1-320
echo
echo "=== the lines the verdict rests on"
grep -a ': surface histogram:' "$L" | head -4 | cut -c1-320
grep -a 'bbox seq ' "$L" | head -4 | cut -c1-320
echo
echo "=== the band draws"
grep -a 'b587 M3 surface 2 box 64' "$L" | sed 's/.*seq /seq /' | cut -c1-120
exit $V
