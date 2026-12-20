#!/bin/bash
#
# b693 -- THE PAGE: WAS THE CPU CONSTANT PAGE STALE WHEN THE FS READ THE WRONG BLOCK?
#
# WHY THIS BOOT
#
#   b691 (docs/11 7.254) measured the echo: strips 0 and 1 echoed their own
#   constant blocks (0xff80ec3e, 0xff803b7b) but strips 2 and 3 -- draws 3
#   and 4 of a pass -- echoed 0xff803b7b, strip 1's block, in both passes.
#   So the FS read UV[1]'s block for the last two draws of a pass. Two
#   worlds predict that:
#     STALE WRITE    the CPU page itself held UV[1] when the surface was
#                    submitted (the write did not land)
#     STALE DELIVERY the page held the strip's own UV and the FS read the
#                    older block anyway (CP indirect load / HLSQ / SP copy)
#
# THE CHANGE (one variable: a readback print; the GPU stream is b691's)
#
#   Same fo13 (kIr3CopyConst), same four strips, scissor and UV table as
#   b691. drawSurface() now reads the CPU page at the offset the FS const
#   load names (gOP2ConstVirt + gOP2C3FsConstOff, first four dwords =
#   c0.{x,y,z,w}) after drawPrepare() and its flush and just before the
#   surface submission:
#
#     b692 PAGE band WxH strip K off O cpu 0x.. 0x.. 0x.. 0x.. want 0x.. 0x..
#
#   `cpu` is the page, `want` the strip's own UV from the table.
#
# THE PREDICTION, WRITTEN BEFORE ANY FLASH (docs/11 7.255)
#
#   every draw: changed 1024/4096, one distinct dword == its strip's echo,
#   bbox r0-63 / c=16k..16k+15
#     page own for every strip, echo own for every strip -> page_ramp
#     echo stale (positional or prev), page own for every strip
#                                                       -> page_fresh_echo_stale
#     echo stale, page own for strips 0,1 and page == strip 1's UV for
#       strips 2,3                                      -> page_stale_echo_stale
#     every strip == 0xffbf8040 (static kFsConst block) -> echo_kfsconst
#     anything else                                     -> page_wrong
#   a draw painted all 4096 fragments (scissor unclipped)-> echo_unclipped
#   clipped, right value, wrong columns                  -> echo_bbox_shifted
#   a strip never drawn                                  -> partial_strip_incomplete
#   the control draw's echo is reported beside the band's (CTL=own|strip1|
#   kfsconst|other) and changes no branch.
#
# USAGE
#
#   tools/b693-run.sh [capture_seconds]        (default 90)
#
set -uo pipefail
cd "$(dirname "$0")/.."

SECS="${1:-90}"
L="out/b693-cycle.log"
B1="out/b693-b1.img"
B2="out/b693-b2.img"
FB="$HOME/Downloads/vivo_fastboot/fastboot"

# THE RUNNER PERSISTS ITS OWN STDOUT. The closure marker `=== captured N
# bytes` is printed by cycle.sh to stdout only; b684's invocation piped the
# output through `tail` and the marker was lost (docs/11 7.243). Re-exec
# through tee once so the marker is always on disk.
if [ -z "${OP2_B692_TEE:-}" ]; then
	OP2_B692_TEE=1 exec "$0" "$@" 2>&1 | tee "out/b693-run.log"
	exit ${PIPESTATUS[0]}
fi

echo "=== b693 -- the page: was the CPU constant page stale when the FS read the wrong block"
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
NMARK=$(strings -a "$B1" | grep -cF 'b692 PAGE -- the b691 echo plus the CPU page')
if [ "$NMARK" -eq 0 ]; then
	echo "REFUSING: $B1 does not carry the b693 identity string."
	exit 2
fi
# THE WITNESS AND PAGE FORMAT STRINGS MUST BE IN THE IMAGE. An image without
# them could never print the lines the verdict requires, and every capture
# would be refused as invalid_no_echo_witness / invalid_no_page -- after a
# wasted cycle.
NWIT=$(strings -a "$B1" | grep -cF 'b691 ECHO band %ux%u prog %s op 0x%08x 0x%08x strip %u scx %u scw %u uv 0x%08x 0x%08x c0z 0x%08x pred 0x%08x')
if [ "$NWIT" -eq 0 ]; then
	echo "REFUSING: $B1 carries no b691 echo-witness format string, so this"
	echo "          image could not prove its stream carried the echo program."
	exit 2
fi
NPAGE=$(strings -a "$B1" | grep -cF 'b692 PAGE band %ux%u strip %u off %u cpu 0x%08x 0x%08x 0x%08x 0x%08x want 0x%08x 0x%08x')
if [ "$NPAGE" -eq 0 ]; then
	echo "REFUSING: $B1 carries no b692 PAGE format string, so this image"
	echo "          could not print the CPU page the verdict compares."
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
echo "identity present ($NMARK), witness format ($NWIT), page format ($NPAGE), op2gt=1 present ($NGT), bbox format ($NBBOX)"

# A previous build's images must not be flashed by accident. 187873d5 and
# 25ab6be7 are the b691 pair; the rest are b678..b690.
for h in 126c86a3 375f1b26 129c2335 4b64a59e 8034c4f5 7919653b 76f9b892 b1c85b33 a579abcd c2c0a34e a1310740 f62974b8 dfe13869 eaf5c388 564c2b9d d3b92c82 7dfbdc2f 784c600e 2942ed82 2594e075 8975a1f2 ea7b9415 2850d82d 711e6551 5ef494ad 6f838d70 40f87fb6 a6011b6e 187873d5 25ab6be7 82914149 46a50176 e860e4f9 e748bdc0; do
	if shasum -a 256 "$B1" | cut -d' ' -f1 | grep -q "^$h"; then
		echo "REFUSING: $B1 is a b678..b692 image (or the b693 run-2 pair)."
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
tools/b693-verdict.sh b693
V=$?

echo
echo "=== the witness"
grep -a 'b691 ECHO band ' "$L" | head -4 | cut -c1-320
echo
echo "=== the page readback"
grep -a 'b692 PAGE band ' "$L" | head -4 | cut -c1-320
echo
echo "=== the lines the verdict rests on"
grep -a ': surface histogram:' "$L" | head -4 | cut -c1-320
grep -a ': control histogram:' "$L" | head -4 | cut -c1-320
grep -a 'bbox seq ' "$L" | head -4 | cut -c1-320
echo
echo "=== the band draws"
grep -a 'b587 M3 surface 2 box 64' "$L" | sed 's/.*seq /seq /' | cut -c1-120
exit $V
