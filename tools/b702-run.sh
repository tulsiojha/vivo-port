#!/bin/bash
#
# b702 -- THE DISTINCT-CHANNEL PROBE (fo20: B <- c0.x -> 0x00, G <- 0.5 ->
#         0x80, R <- 0.75 -> 0xbf, marker 0x58): is the slot read per-channel,
#         or do G/R follow the previous draw's B output?
#
# WHY THIS BOOT
#
#   b700 (docs/11 7.273) measured mechanism A: the slot read returns the
#   previous draw's output.  But fo19 wrote B = G = R = 0x00, so b700 cannot
#   separate "G/R follow the previous draw's G/R" from "G/R follow the
#   previous draw's B".
#
#   b702 replaces fo19 (slot 3, 1242x256) with fo20, which writes the three
#   channels DISTINCT:
#
#     fo6 (slot 0, @512): unchanged, fo6's reads, marker 0x40, swap 0
#     fo7 (slot 1, @256): unchanged, fo7's reads, marker 0x60, swap 0
#     fo18 (slot 2, @512): unchanged, B <- immediate 0.6 (0x99)
#     fo20 (slot 3, @256): B <- c0.x (0x00), G <- 0.5 (0x80),
#       R <- 0.75 (0xbf), marker 0x58
#
# THE PREDICTION, WRITTEN BEFORE ANY FLASH (docs/11 7.274)
#
#   fo20 majority 0x58bf8000, flat              -> constd_flat
#   fo20 majority 0x58bf8000, single-ch rail    -> constd_rail
#   fo6/fo7 majority 0x40bf8000 / 0x60bf8000    -> ref_same (per-channel)
#   fo6/fo7 majority 0x40000000 / 0x60000000    -> ref_prevb (G/R follow B)
#   fo18 map == fo6 map, fo20 map == fo7 map    -> map_same (else map_differs)
#   verdict token  pass_distinct_<c>_ref_<r>_map_<m>
#
#   Per-channel read:   pass_distinct_flat_ref_same_map_na
#   G/R follow prev B:  pass_distinct_flat_ref_prevb_map_na
#
# USAGE
#
#   tools/b702-run.sh [capture_seconds]        (default 90)
#
set -uo pipefail
cd "$(dirname "$0")/.."

SECS="${1:-90}"
L="out/b702-cycle.log"
B1="out/b702-b1.img"
B2="out/b702-b2.img"
FB="$HOME/Downloads/vivo_fastboot/fastboot"

# THE RUNNER PERSISTS ITS OWN STDOUT. The closure marker `=== captured N
# bytes` is printed by cycle.sh to stdout only; a piped invocation lost it
# once (docs/11 7.243). Re-exec through tee once so the marker is always on
# disk.
if [ -z "${OP2_B701_TEE:-}" ]; then
	OP2_B701_TEE=1 exec "$0" "$@" 2>&1 | tee "out/b702-run.log"
	exit ${PIPESTATUS[0]}
fi

echo "=== b702 -- the distinct-channel probe (fo20: B 0x00, G 0x80, R 0xbf, marker 0x58): is the slot read per-channel, or do G/R follow the previous B?"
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
NMARK=$(strings -a "$B1" | grep -cF 'b702 TARGET -- the')
if [ "$NMARK" -eq 0 ]; then
	echo "REFUSING: $B1 does not carry the b702 identity string."
	exit 2
fi
# THE WITNESS FORMAT STRING MUST BE IN THE IMAGE. An image without it could
# never print the line the verdict requires, and every capture would be
# refused as invalid_no_isolate_witness -- after a wasted cycle.
NWIT=$(strings -a "$B1" | grep -cF 'b702 TARGET band %ux%u prog %s hlsq1 0x%08x XY 4->r1.x ZW 2->r0.z clip 0x%08x hlsq3 0x%08x fsfp %u vsfp %u swap %u mrt0 %u')
if [ "$NWIT" -eq 0 ]; then
	echo "REFUSING: $B1 carries no b702 witness format string, so this image"
	echo "          could not prove its stream carried the probes."
	exit 2
fi
# THE CONSTANT-RESET DECODE STRING MUST BE IN THE IMAGE TOO: the verdict
# checks fo19's instruction words through it, and without it the boot would
# be refused as partial_no_encoding_evidence.
NCC=$(strings -a "$B1" | grep -cF 'b702 TARGET %ux%u prog %s B 0x%08x/0x%08x G 0x%08x/0x%08x R 0x%08x/0x%08x')
if [ "$NCC" -eq 0 ]; then
	echo "REFUSING: $B1 carries no b702 TARGET format string, so the"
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
echo "identity present ($NMARK), witness format ($NWIT), distinct format ($NCC), rows format ($NRH), op2gt=1 present ($NGT), bbox format ($NBBOX)"

# A previous build's images must not be flashed by accident. 03cc3eb2 and
# dc0a5b4e are the b696 pair, aa067dcf/0a4c5e8e the b697 pair, 0e35f44c and
# 28989b85 the b698 pair, 2293edc3/6f13985b the b699 pair; the rest are
# b678..b700.
for h in 126c86a3 375f1b26 129c2335 4b64a59e 8034c4f5 7919653b 76f9b892 b1c85b33 a579abcd c2c0a34e a1310740 f62974b8 dfe13869 eaf5c388 564c2b9d d3b92c82 7dfbdc2f 784c600e 2942ed82 2594e075 8975a1f2 ea7b9415 2850d82d 711e6551 5ef494ad 6f838d70 40f87fb6 a6011b6e 187873d5 25ab6be7 82914149 46a50176 e860e4f9 e748bdc0 fe1fb65d d4a068dc ffe4a9a7 ed249067 c2baec3d 12fca911 03cc3eb2 dc0a5b4e aa067dcf 0a4c5e8e 0e35f44c 28989b85 2293edc3 6f13985b afccc5d3 c2dfdc7c; do
	if shasum -a 256 "$B1" | cut -d' ' -f1 | grep -q "^$h"; then
		echo "REFUSING: $B1 is a b678..b700 image."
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
tools/b702-verdict.sh b702
V=$?

echo
echo "=== the witness"
grep -a 'b702 TARGET band ' "$L" | head -8 | cut -c1-340
echo
echo "=== the constant-reset decode"
grep -a 'b702 TARGET ' "$L" | head -2 | cut -c1-340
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
