#!/bin/bash
#
# b689 -- THE STRIP RAMP: DOES A SCISSORED CONSTANT-UV DRAW PLACE ITS TEXEL?
#
# WHY THIS BOOT
#
#   b688 proved the band's UV selects the texel on the client's surface
#   (three UVs, three texels, two of them driver-only markers). The next
#   question is placement: can the driver put a chosen texel in a chosen
#   part of the screen? The screen scissor has an origin (gOP2C3ScissorX)
#   that the band has never moved; b602 only ever clipped the band from
#   column 0. b689 moves it: each band draw paints one 16-column strip of
#   the 64x64 measurement box and samples one known texel, so four draws
#   put four different texels in four adjacent column ranges -- a
#   piecewise-constant ramp with no varying.
#
# THE CHANGE
#
#   strip k = drawN % 4; scx = 16*k; scw = 16   (screen scissor per draw)
#   UV table (texel centres, u = (tx+0.5)/1242, v = (ty+0.5)/2208):
#     strip 0  cols  0..15  texel (0,512)    0x40404040  the surface's own dword
#     strip 1  cols 16..31  texel (300,1477) 0x5a5a5a5a  b688 marker 1
#     strip 2  cols 32..47  texel (300,2042) 0xa5a5a5a5  b688 marker 2
#     strip 3  cols 48..63  texel (600,512)  0xc3c3c3c3  MARK3, written by the driver
#   MARK3 at (600,512): same row as strip 0, different column, so strip 3
#   returning 0xc3c3c3c3 isolates u as the column selector.
#   witness `b689 STRIPRAMP band WxH prog ... surf ... strip K scx X scw 16
#   texel TX,TY uv 0x.. 0x.. pred 0x..`; identity folded into the witness.
#
# THE PREDICTION, WRITTEN BEFORE ANY FLASH (docs/11 7.250)
#
#   every draw: changed 1024/4096, one distinct dword == its strip's pred,
#   bbox r0-63 / c=16k..16k+15                                  -> strip_ramp
#   a draw painted all 4096 fragments (scissor did not clip)   -> strip_unclipped
#   a draw's value is not its strip's texel                     -> strip_wrong
#   strip 3 returns 0x40404040 (strip 0's row, other column)    -> strip_u_ignored
#   clipped, right value, wrong columns                         -> strip_bbox_shifted
#   a strip never drawn                                         -> partial_strip_incomplete
#
# USAGE
#
#   tools/b689-run.sh [capture_seconds]        (default 90)
#
set -uo pipefail
cd "$(dirname "$0")/.."

SECS="${1:-90}"
L="out/b689-cycle.log"
B1="out/b689-b1.img"
B2="out/b689-b2.img"
FB="$HOME/Downloads/vivo_fastboot/fastboot"

# THE RUNNER PERSISTS ITS OWN STDOUT. The closure marker `=== captured N
# bytes` is printed by cycle.sh to stdout only; b684's invocation piped the
# output through `tail` and the marker was lost (docs/11 7.243). Re-exec
# through tee once so the marker is always on disk.
if [ -z "${OP2_B689_TEE:-}" ]; then
	OP2_B689_TEE=1 exec "$0" "$@" 2>&1 | tee "out/b689-run.log"
	exit ${PIPESTATUS[0]}
fi

echo "=== b689 -- the strip ramp: four scissored constant-UV draws place four texels in four column ranges"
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
NMARK=$(strings -a "$B1" | grep -cF 'b689 STRIPRAMP -- the band runs fo1')
if [ "$NMARK" -eq 0 ]; then
	echo "REFUSING: $B1 does not carry the b689 identity string."
	exit 2
fi
# THE WITNESS FORMAT STRING MUST BE IN THE IMAGE. An image without it could
# never print the line the verdict requires, and every capture would be
# refused as invalid_no_sampler_witness -- after a wasted cycle.
NWIT=$(strings -a "$B1" | grep -cF 'b689 STRIPRAMP band %ux%u prog %s op 0x%08x 0x%08x surf 0x%08x strip %u scx %u scw %u texel %u,%u uv 0x%08x 0x%08x pred 0x%08x')
if [ "$NWIT" -eq 0 ]; then
	echo "REFUSING: $B1 carries no b689 witness format string, so this image"
	echo "          could not prove its stream carried the sampler program."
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
NMK=$(strings -a "$B1" | grep -cF 'b689 STRIPRAMP wrote mark3 texel %u,%u')
if [ "$NMK" -eq 0 ]; then
	echo "REFUSING: $B1 carries no b689 marker-write log string, so this image"
	echo "          never wrote its third marker and strip 3 would be untested."
	exit 2
fi
echo "identity present ($NMARK), witness format ($NWIT), op2gt=1 present ($NGT), bbox format ($NBBOX), marker write ($NMK)"

# A previous build's images must not be flashed by accident. 2850d82d and
# 711e6551 are the b688 pair; the rest are b678..b687.
for h in 126c86a3 375f1b26 129c2335 4b64a59e 8034c4f5 7919653b 76f9b892 b1c85b33 a579abcd c2c0a34e a1310740 f62974b8 dfe13869 eaf5c388 564c2b9d d3b92c82 7dfbdc2f 784c600e 2942ed82 2594e075 8975a1f2 ea7b9415 2850d82d 711e6551; do
	if shasum -a 256 "$B1" | cut -d' ' -f1 | grep -q "^$h"; then
		echo "REFUSING: $B1 is a b678..b688 image."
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
tools/b689-verdict.sh b689
V=$?

echo
echo "=== the witness"
grep -a 'b689 STRIPRAMP band ' "$L" | head -4 | cut -c1-320
echo
echo "=== the lines the verdict rests on"
grep -a ': surface histogram:' "$L" | head -4 | cut -c1-320
grep -a 'bbox seq ' "$L" | head -4 | cut -c1-320
echo
echo "=== the band draws"
grep -a 'b587 M3 surface 2 box 64' "$L" | sed 's/.*seq /seq /' | cut -c1-120
exit $V
