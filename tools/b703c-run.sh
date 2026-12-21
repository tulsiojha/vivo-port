#!/bin/bash
#
# b703c -- THE HLSQ CONTROL-STATE RELOAD EXPERIMENT
#
# WHY THIS BOOT
#
#   b703a (docs/11 7.279) and b703b (docs/11 7.281) measured that neither a
#   fragment program switch nor a second in-stream program declaration clears
#   the persistent slot read (SRC1 of the FS mul returns the previous draw's
#   RGB).  b703c moves exactly ONE variable against b703a's stream: an extra
#   HLSQ control-state reload in the band's own draw stream -- HLSQ_CONTROL_0..3
#   (the stream's existing values) + HLSQ_VS_CONTROL/HLSQ_FS_CONTROL (the
#   bind's values) + HLSQ_FLUSH, 10 dwords, immediately after the existing
#   HLSQ_CONTROL_0..3 write.  b703b's extra declaration is OFF.  Everything
#   else is b703a's:
#
#     fo21 (slot 0, surface 2, @512): r1,r2,r3 reads, marker 0x69
#     fo7  (slot 1, surface 2, @256): r4,r5,r6 reads, marker 0x60
#     fo18 (slot 2, surface 2, @512): B <- 0.6 (0x99), marker 0x50
#     fo20 (slot 3, surface 1, @256): B 0x00 G 0x80 R 0xbf, marker 0x58
#
# THE PREDICTION, WRITTEN BEFORE ANY FLASH (docs/11 7.282)
#
#   STATE_PERSISTED        fo21 0x69bf8000 (reads fo20's 0x58bf8000),
#                          fo7 0x60bf8000, fo18 0x50bf8099, fo20 0x58bf8000
#   HLSQ_RELOAD_RESET      fo21 0x69000000 (reads cleared), fo7 0x60000000,
#                          fo18 0x50000099, fo20 0x58bf8000
#
#   verdict line  VERDICT: <CATEGORY> [<detail>] -- <message>
#
# USAGE
#
#   tools/b703-run.sh [capture_seconds]        (default 90)
#
set -uo pipefail
cd "$(dirname "$0")/.."

SECS="${1:-90}"
L="out/b703c-cycle.log"
B1="out/b703c-b1.img"
B2="out/b703c-b2.img"
FB="$HOME/Downloads/vivo_fastboot/fastboot"

# THE RUNNER PERSISTS ITS OWN STDOUT. The closure marker `=== captured N
# bytes` is printed by cycle.sh to stdout only; a piped invocation lost it
# once (docs/11 7.243). Re-exec through tee once so the marker is always on
# disk.
if [ -z "${OP2_B703C_TEE:-}" ]; then
	OP2_B703C_TEE=1 exec "$0" "$@" 2>&1 | tee "out/b703c-run.log"
	exit ${PIPESTATUS[0]}
fi

echo "=== b703c -- the HLSQ control-state reload: the band runs fo21/fo7/fo18/fo20 with fo20 redirected to surface 1 and an extra HLSQ reload in the band stream; does fo21 still read fo20's output (STATE_PERSISTED) or is it cleared (HLSQ_RELOAD_RESET)?"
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
NMARK=$(strings -a "$B1" | grep -cF 'b703c HLSQ -- the')
if [ "$NMARK" -eq 0 ]; then
	echo "REFUSING: $B1 does not carry the b703c identity string."
	exit 2
fi
# THE WITNESS FORMAT STRING MUST BE IN THE IMAGE. An image without it could
# never print the line the verdict requires, and every capture would be
# refused as invalid_no_isolate_witness -- after a wasted cycle.
NWIT=$(strings -a "$B1" | grep -cF 'b703c HLSQ band %ux%u prog %s hlsq1 0x%08x XY 4->r1.x ZW 2->r0.z clip 0x%08x hlsq3 0x%08x fsfp %u vsfp %u swap %u mrt0 %u')
if [ "$NWIT" -eq 0 ]; then
	echo "REFUSING: $B1 carries no b703c band witness format string, so this image"
	echo "          could not prove its stream carried the probes."
	exit 2
fi
# THE CONSTANT-RESET DECODE STRING MUST BE IN THE IMAGE TOO: the verdict
# checks fo19's instruction words through it, and without it the boot would
# be refused as partial_no_encoding_evidence.
NCC=$(strings -a "$B1" | grep -cF 'b703c HLSQ %ux%u prog %s B 0x%08x/0x%08x G 0x%08x/0x%08x R 0x%08x/0x%08x')
if [ "$NCC" -eq 0 ]; then
	echo "REFUSING: $B1 carries no b703c HLSQ decode format string, so the"
	echo "          constant-reset instruction could not be tied to its words."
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
# THE DECL2 WITNESS FORMAT MUST BE IN THE IMAGE TOO: it is the line that
# proves the second declaration is in the stream, and without it the verdict
# would refuse every capture as invalid_no_decl2_witness.
ND2=$(strings -a "$B1" | grep -cF 'b703c HLSQ prog %s dw %u h0 0x%08x h1 0x%08x h2 0x%08x h3 0x%08x vs 0x%08x fs 0x%08x')
if [ "$ND2" -eq 0 ]; then
	echo "REFUSING: $B1 carries no b703c HLSQ reload witness format string, so"
	echo "          this image could not prove its stream carried the reload."
	exit 2
fi
# THE PREVIOUS BUILDS' MARKERS MUST BE GONE: b703a's and b703b's identity
# and witness strings must not survive in this image (a marker that matches
# two builds cannot identify either).
NOLD=$(strings -a "$B1" | grep -cF 'b703b DECL2')
NOLD2=$(strings -a "$B1" | grep -cF 'b703 SWITCH')
NOLD=$((NOLD + NOLD2))
if [ "$NOLD" -ne 0 ]; then
	echo "REFUSING: $B1 still carries $NOLD b703a/b703b string(s) from the"
	echo "          previous builds, so the image is not a clean b703c."
	exit 2
fi
echo "identity present ($NMARK), witness format ($NWIT), distinct format ($NCC), rows format ($NRH), op2gt=1 present ($NGT), bbox format ($NBBOX), reload format ($ND2), old markers absent ($NOLD)"

# A previous build's images must not be flashed by accident. 03cc3eb2 and
# dc0a5b4e are the b696 pair, aa067dcf/0a4c5e8e the b697 pair, 0e35f44c and
# 28989b85 the b698 pair, 2293edc3/6f13985b the b699 pair, afccc5d3/c2dfdc7c
# the b701 pair, a682b4ce/2d152e33 the b702 pair; the rest are b678..b700.
for h in 126c86a3 375f1b26 129c2335 4b64a59e 8034c4f5 7919653b 76f9b892 b1c85b33 a579abcd c2c0a34e a1310740 f62974b8 dfe13869 eaf5c388 564c2b9d d3b92c82 7dfbdc2f 784c600e 2942ed82 2594e075 8975a1f2 ea7b9415 2850d82d 711e6551 5ef494ad 6f838d70 40f87fb6 a6011b6e 187873d5 25ab6be7 82914149 46a50176 e860e4f9 e748bdc0 fe1fb65d d4a068dc ffe4a9a7 ed249067 c2baec3d 12fca911 03cc3eb2 dc0a5b4e aa067dcf 0a4c5e8e 0e35f44c 28989b85 2293edc3 6f13985b afccc5d3 c2dfdc7c a682b4ce 2d152e33 144427c4 2566ac97 1dddddf3 c7fed3ae; do
	if shasum -a 256 "$B1" | cut -d' ' -f1 | grep -q "^$h"; then
		echo "REFUSING: $B1 is a b678..b703b image."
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
tools/b703c-verdict.sh b703c
V=$?

echo
echo "=== the witness"
grep -a 'b703c HLSQ band ' "$L" | head -8 | cut -c1-340
echo
echo "=== the fo20 decode"
grep -a 'b703c HLSQ ' "$L" | grep -v 'HLSQ band ' | grep -v 'HLSQ prog ' | head -4 | cut -c1-340
echo
echo "=== the HLSQ reload witness"
grep -a 'b703c HLSQ prog ' "$L" | head -6 | cut -c1-340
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
