#!/bin/bash
#
# b684 -- THE FRAGMENT COORDINATE'S DESTINATION REGISTER
#
# WHY THIS BOOT
#
#   HLSQ_CONTROL_1.FRAGCOORDXYREGID has named regid(0,0) = r0.x since b641
#   (copied from fd3_program.c:242, where r0 is an INPUT). In THIS driver r0
#   is the fragment OUTPUT register: A306_D4_MRT0_REGID = 0, SP_FS_MRT[0]
#   names regid 0, every kOp2FsProgs entry writes its colour to r0.xyz/w.
#   The rasteriser has therefore been delivering the coordinate to the
#   register the shader overwrites three instructions later -- no probe of
#   r1..r9 could see it (docs/11 7.236-7.241).
#
# THE CHANGE -- ONE VARIABLE against b683
#
#   hlsq1  0x02000100 -> 0x02040100   FRAGCOORDXYREGID r0.x -> r1.x
#                                     (regid(1,0) = 4; ZW regid(0,2) kept;
#                                      VSSUPERTHREADENABLE bit 8 kept)
#   clip   0x018b1000 -> 0x018b0000   the IJ pair OFF (all four IJ bits clear)
#   hlsq3  0x3f3f3f04 -> 0x3f3f3f3f   A306_HLSQ3: no IJ destination named
#
#   Everything else byte-identical to b683: same cycle (fo6/fo7/fo8/fo11),
#   same viewport transform (gOP2B676 = 1), same geometry, same marker
#   machinery, witness on every band draw. All three literals are re-derived
#   from a3xx.xml by `tools/ir3.py verify-ij`; `ir3.py hlsq1 b684` prints the
#   HLSQ_CONTROL_1 value.
#
# THE PREDICTION, WRITTEN BEFORE ANY FLASH (docs/11 7.242)
#
#   the coordinate arrives in   pass_fragcoord_ramp. The first read slot (B)
#   r1.x: B = x/1242 over      becomes a column ramp over the 64-px window
#   the 64-px window           (x 0..63 -> 0..13, ~13 distinct values, each a
#                              column band r0-63).
#   still 1 distinct            pass_fragcoord_flat_unchanged. The
#   0x40400000 / 0x60400000 /  destination is not the lever either.
#   0x70400000 / 0xa0400000
#   (B=0, G=0, R=0x40/0x80,
#    A=marker)
#   every box flat but the     pass_fragcoord_flat_moved. Something moved
#   dword differs from above   but it is still constant over the box.
#   a second value spanning    partial_fragcoord_unplaced. REFUSE to place it.
#   the whole box
#
# USAGE
#
#   tools/b684-run.sh [capture_seconds]        (default 90)
#
set -uo pipefail
cd "$(dirname "$0")/.."

SECS="${1:-90}"
L="out/b684-cycle.log"
B1="out/b684-b1.img"
B2="out/b684-b2.img"
FB="$HOME/Downloads/vivo_fastboot/fastboot"

# THE RUNNER PERSISTS ITS OWN STDOUT. The closure marker `=== captured N
# bytes` is printed by cycle.sh to stdout, and the b684 run lost it: the
# invocation piped the output through `tail` and wrote no run log, so the
# verdict refused with gpu_no_capture although the cycle had completed
# (`out/b684-run.log` had to be recovered from the session transcript, and
# the verdict's identity gate had to learn the per-draw witness line --
# docs/11 7.243). Re-exec through tee once so the marker is on disk.
if [ -z "${OP2_B684_TEE:-}" ]; then
	OP2_B684_TEE=1 exec "$0" "$@" 2>&1 | tee "out/b684-run.log"
	exit ${PIPESTATUS[0]}
fi

echo "=== b684 -- FRAGCOORDXYREGID r0.x -> r1.x: does the coordinate reach an input?"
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
NMARK=$(strings -a "$B1" | grep -cF 'b684 FRAGCOORD R1X')
if [ "$NMARK" -eq 0 ]; then
	echo "REFUSING: $B1 does not carry the b684 identity string."
	exit 2
fi
# THE WITNESS FORMAT STRING MUST BE IN THE IMAGE. An image without it could
# never print the line the verdict requires, and every capture would be
# refused as invalid_no_fragcoord_witness -- after a wasted cycle.
NWIT=$(strings -a "$B1" | grep -cF 'b684 FRAGCOORD band %ux%u hlsq1 0x%08x XY 4->r1.x ZW 2->r0.z clip 0x%08x hlsq3 0x%08x')
if [ "$NWIT" -eq 0 ]; then
	echo "REFUSING: $B1 carries no b684 witness format string, so this image"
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
for h in 126c86a3 375f1b26 129c2335 4b64a59e 8034c4f5 7919653b 76f9b892 b1c85b33 a579abcd c2c0a34e a1310740 f62974b8 dfe13869 eaf5c388; do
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
tools/b684-verdict.sh b684
V=$?

echo
echo "=== the witness"
grep -a 'b684 FRAGCOORD band' "$L" | head -2 | cut -c1-320
echo
echo "=== the lines the verdict rests on"
grep -a ': surface histogram:' "$L" | head -4 | cut -c1-320
grep -a 'bbox seq ' "$L" | head -4 | cut -c1-320
echo
echo "=== the band draws"
grep -a 'b587 M3 surface 2 box 64' "$L" | sed 's/.*seq /seq /' | cut -c1-120
exit $V
