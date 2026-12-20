#!/bin/bash
#
# b694 -- THE STRIP SAMPLER WITH THE ROTATED CONSTANT BLOCK
#
# WHY THIS BOOT
#
#   b689/b690 placed four 16-column scissor strips exactly, but strips 2 and
#   3 returned strip 1's texel (0xc3c3c3c3) instead of their own. b691's echo
#   showed the FS read strip 1's constant block for draws 3 and 4; b692 showed
#   the CPU page held each strip's own UV; b693 rotated the block address
#   (slot 512 + 128*strip) and measured rot_own: every strip read its own
#   block. The stale was keyed by ADDRESS.
#
# THE CHANGE
#
#   b690's stream byte for byte -- fo1 (kIr3SamTex), the client's surface as
#   mip[0], the PERMUTED strip table, the 16-column scissor, the markers --
#   with b693's per-strip block slot. One variable: the block offset.
#   witness: `b694 ROTATE band WxH prog ... surf ... strip K off O scx X
#   scw 16 texel TX,TY uv 0x.. 0x.. pred 0x..`; off = 512 + 128*K.
#
# THE PREDICTION, WRITTEN BEFORE ANY FLASH (docs/11 7.260)
#
#   every draw: changed 1024/4096, one distinct dword == its strip's pred,
#   bbox r0-63 / c=16k..16k+15
#     all four strips == their pred                           -> strip_ramp
#     strips 0,1 right, strips 2,3 == 0xc3c3c3c3 (strip 1's)  -> strip_permute_positional
#     strips 2,3 right, strips 0,1 wrong                      -> strip_permute_texel
#     anything else                                           -> strip_wrong
#   a witness whose off is not 512 + 128*strip                -> invalid_block_offset
#
# USAGE
#
#   tools/b694-run.sh [capture_seconds]        (default 90)
#
set -uo pipefail
cd "$(dirname "$0")/.."

SECS="${1:-90}"
L="out/b694-cycle.log"
B1="out/b694-b1.img"
B2="out/b694-b2.img"
FB="$HOME/Downloads/vivo_fastboot/fastboot"

# THE RUNNER PERSISTS ITS OWN STDOUT. The closure marker `=== captured N
# bytes` is printed by cycle.sh to stdout only; b684's invocation piped the
# output through `tail` and the marker was lost (docs/11 7.243). Re-exec
# through tee once so the marker is always on disk.
if [ -z "${OP2_B694_TEE:-}" ]; then
	OP2_B694_TEE=1 exec "$0" "$@" 2>&1 | tee "out/b694-run.log"
	exit ${PIPESTATUS[0]}
fi

echo "=== b694 -- the strip sampler with the rotated constant block (slot 512 + 128*strip)"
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
NMARK=$(strings -a "$B1" | grep -cF 'b694 ROTATE -- the band')
if [ "$NMARK" -eq 0 ]; then
	echo "REFUSING: $B1 does not carry the b694 identity string."
	exit 2
fi
# THE WITNESS FORMAT STRING MUST BE IN THE IMAGE. An image without it could
# never print the line the verdict requires, and every capture would be
# refused as invalid_no_sampler_witness -- after a wasted cycle.
NWIT=$(strings -a "$B1" | grep -cF 'b694 ROTATE band %ux%u prog %s op 0x%08x 0x%08x surf 0x%08x strip %u off %u scx %u scw %u texel %u,%u uv 0x%08x 0x%08x pred 0x%08x')
if [ "$NWIT" -eq 0 ]; then
	echo "REFUSING: $B1 carries no b694 witness format string, so this image"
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
NMK0=$(strings -a "$B1" | grep -cF 'b690 PERMUTE wrote mark0 texel %u,%u')
if [ "$NMK0" -eq 0 ]; then
	echo "REFUSING: $B1 carries no b690 mark0-write log string, so this image"
	echo "          never wrote MARK0 and every strip's prediction would be"
	echo "          untested."
	exit 2
fi
NMK3=$(strings -a "$B1" | grep -cF 'b690 PERMUTE wrote mark3 texel %u,%u')
if [ "$NMK3" -eq 0 ]; then
	echo "REFUSING: $B1 carries no b690 mark3-write log string, so this image"
	echo "          never wrote MARK3 and strip 1 would be untested."
	exit 2
fi
echo "identity present ($NMARK), witness format ($NWIT), op2gt=1 present ($NGT), bbox format ($NBBOX), mark0 write ($NMK0), mark3 write ($NMK3)"

# A previous build's images must not be flashed by accident. 5ef494ad and
# 6f838d70 are the b689 pair; the rest are b678..b688.
for h in 126c86a3 375f1b26 129c2335 4b64a59e 8034c4f5 7919653b 76f9b892 b1c85b33 a579abcd c2c0a34e a1310740 f62974b8 dfe13869 eaf5c388 564c2b9d d3b92c82 7dfbdc2f 784c600e 2942ed82 2594e075 8975a1f2 ea7b9415 2850d82d 711e6551 5ef494ad 6f838d70 40f87fb6 a6011b6e 187873d5 25ab6be7 82914149 46a50176 e860e4f9 e748bdc0 fe1fb65d d4a068dc; do
	if shasum -a 256 "$B1" | cut -d' ' -f1 | grep -q "^$h"; then
		echo "REFUSING: $B1 is a b678..b693 image."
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
tools/b694-verdict.sh b694
V=$?

echo
echo "=== the witness"
grep -a 'b694 ROTATE band ' "$L" | head -4 | cut -c1-320
echo
echo "=== the page readback"
grep -a 'b692 PAGE band ' "$L" | head -4 | cut -c1-320
echo
echo "=== the lines the verdict rests on"
grep -a ': surface histogram:' "$L" | head -4 | cut -c1-320
grep -a 'bbox seq ' "$L" | head -4 | cut -c1-320
echo
echo "=== the band draws"
grep -a 'b587 M3 surface 2 box 64' "$L" | sed 's/.*seq /seq /' | cut -c1-120
exit $V
