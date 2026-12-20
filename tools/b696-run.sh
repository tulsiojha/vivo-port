#!/bin/bash
#
# b696 -- THE READ-ORDER PROBE (fo14) AND THE PER-ROW HISTOGRAM OF THE MINORITY
#
# WHY THIS BOOT
#
#   b695 measured every judged box flat-with-a-minority: a modal 0x?0404040
#   plus two rail minorities of 112..162 fragments whose bounding boxes span
#   almost the whole 64x64 box, and refused (`partial_fragcoord_unplaced`).
#   b696 answers both halves of that refusal:
#
#     1. the driver prints, for every non-modal slot, the 64 row bins and 64
#        column bins (two hex digits each) and the four parity counts -- the
#        shape of the minority (lattice / rowband / colband / uniform);
#     2. fo14 replaces fo11 in the cycle: slot 0 writes R <- r1.x, slot 1
#        G <- r3.x, slot 2 B <- r1.x.  If the rail follows the INSTRUCTION
#        SLOT it moves to R; if it follows the CHANNEL it stays on B.
#
# THE PREDICTION, WRITTEN BEFORE ANY FLASH (docs/11 7.264)
#
#   fo14 minority R rails, B/G at    -> order_slot
#   majority (the mirror of fo11)
#   fo14 minority B rails, R/G at    -> order_channel
#   majority
#   both B and R rail                -> order_both
#   fo14 flat                        -> order_none
#   minority concentrated in both    -> shape_lattice
#   dimensions
#   rows only / cols only / neither  -> rowband / colband / uniform
#   verdict token                    -> pass_order_<order>_shape_<shape>
#
#   Predicted: pass_order_slot_shape_lattice
#
# USAGE
#
#   tools/b696-run.sh [capture_seconds]        (default 90)
#
set -uo pipefail
cd "$(dirname "$0")/.."

SECS="${1:-90}"
L="out/b696-cycle.log"
B1="out/b696-b1.img"
B2="out/b696-b2.img"
FB="$HOME/Downloads/vivo_fastboot/fastboot"

# THE RUNNER PERSISTS ITS OWN STDOUT. The closure marker `=== captured N
# bytes` is printed by cycle.sh to stdout only; a piped invocation lost it
# once (docs/11 7.243). Re-exec through tee once so the marker is always on
# disk.
if [ -z "${OP2_B696_TEE:-}" ]; then
	OP2_B696_TEE=1 exec "$0" "$@" 2>&1 | tee "out/b696-run.log"
	exit ${PIPESTATUS[0]}
fi

echo "=== b696 -- the read-order probe (fo14) and the per-row histogram"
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
NMARK=$(strings -a "$B1" | grep -cF 'b696 ORDER -- the')
if [ "$NMARK" -eq 0 ]; then
	echo "REFUSING: $B1 does not carry the b696 identity string."
	exit 2
fi
# THE WITNESS FORMAT STRING MUST BE IN THE IMAGE. An image without it could
# never print the line the verdict requires, and every capture would be
# refused as invalid_no_order_witness -- after a wasted cycle.
NWIT=$(strings -a "$B1" | grep -cF 'b696 ORDER band %ux%u prog %s hlsq1 0x%08x XY 4->r1.x ZW 2->r0.z clip 0x%08x hlsq3 0x%08x fsfp %u vsfp %u')
if [ "$NWIT" -eq 0 ]; then
	echo "REFUSING: $B1 carries no b696 witness format string, so this image"
	echo "          could not prove its stream carried the read-order probe."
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
echo "identity present ($NMARK), witness format ($NWIT), rows format ($NRH), op2gt=1 present ($NGT), bbox format ($NBBOX)"

# A previous build's images must not be flashed by accident. c2baec3d and
# 12fca911 are the b695 pair; the rest are b678..b694.
for h in 126c86a3 375f1b26 129c2335 4b64a59e 8034c4f5 7919653b 76f9b892 b1c85b33 a579abcd c2c0a34e a1310740 f62974b8 dfe13869 eaf5c388 564c2b9d d3b92c82 7dfbdc2f 784c600e 2942ed82 2594e075 8975a1f2 ea7b9415 2850d82d 711e6551 5ef494ad 6f838d70 40f87fb6 a6011b6e 187873d5 25ab6be7 82914149 46a50176 e860e4f9 e748bdc0 fe1fb65d d4a068dc ffe4a9a7 ed249067 c2baec3d 12fca911; do
	if shasum -a 256 "$B1" | cut -d' ' -f1 | grep -q "^$h"; then
		echo "REFUSING: $B1 is a b678..b695 image."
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
tools/b696-verdict.sh b696
V=$?

echo
echo "=== the witness"
grep -a 'b696 ORDER band ' "$L" | head -4 | cut -c1-320
echo
echo "=== the row map"
grep -a ': surface rows seq ' "$L" | head -4 | cut -c1-220
grep -a ': surface cols seq ' "$L" | head -4 | cut -c1-220
grep -a ': surface par seq ' "$L" | head -4 | cut -c1-220
echo
echo "=== the lines the verdict rests on"
grep -a ': surface histogram:' "$L" | head -4 | cut -c1-320
grep -a 'bbox seq ' "$L" | head -4 | cut -c1-320
echo
echo "=== the band draws"
grep -a 'b587 M3 surface 2 box 64' "$L" | sed 's/.*seq /seq /' | cut -c1-120
exit $V
