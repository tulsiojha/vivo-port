#!/bin/bash
#
# b691 -- THE ECHO: IS THE STALE READ IN THE CONSTANT BLOCK THE FS READ?
#
# WHY THIS BOOT
#
#   b690 (docs/11 7.252) placed its four scissored 16-column strips exactly
#   and read back: strips 0 and 1 their own texels (0xa5a5a5a5, 0xc3c3c3c3),
#   strips 2 and 3 both 0xc3c3c3c3 -- strip 1's texel -- in both passes.
#   Two worlds predict that picture:
#     STALE BLOCK -- the constant block the FS read for draws 3 and 4 of a
#                    pass was UV[1]'s (the c0.xy write did not reach the FS)
#     STALE FETCH -- the block was fresh (the strip's own UV) and the
#                    sampler/TP read the texel of an older coordinate
#   b690's sampler program cannot tell them apart: both end in the same
#   texel. b691 reads the constant block itself.
#
# THE CHANGE (one variable: the fragment program, fo1 -> fo13)
#
#   fo13 IS kIr3CopyConst: `mov r0.{x,y,z,w}, c0.{x,y,z,w}` -- no fetch at
#   all. The colour IS the c0 block the FS read, so with r0.x->B, r0.y->G,
#   r0.z->R, r0.w->A and the RB's round-to-nearest UNORM8 conversion
#   (b387/b542: 0.25->0x40, 0.5->0x80, 0.75->0xbf, 1.0->0xff):
#
#     echo = 0xff000000 | round(c0.z*255)<<16 | round(c0.y*255)<<8
#                       | round(c0.x*255)
#
#   c0.xy is the strip's UV (same table as b690), c0.z is the arm tag
#   (op2_b582_arm_const(128) = 0x3f010000 -> 0x80). The four strips, the
#   scissor (scx = 16*strip, scw = 16) and the UV write in drawPrepare()
#   are b690's, unchanged:
#
#     strip 0  uv 0x3e77c157 0x3f6ccfc5  -> 0xff80ec3e
#     strip 1  uv 0x3ef78c93 0x3e6dae60  -> 0xff803b7b
#     strip 2  uv 0x39d310e7 0x3e6dae60  -> 0xff803b00
#     strip 3  uv 0x3e77c157 0x3f2b4dea  -> 0xff80ab3e
#   and the static kFsConst block (0.25, 0.5, 0.75, 1.0) echoes 0xffbf8040.
#   All four strip dwords are distinct and none equals 0xffbf8040, so "its
#   own block", "strip 1's block", "the static block" and "some other
#   dword" are four different observations.
#   witness `b691 ECHO band WxH prog ... op 0x.. 0x.. strip K scx X scw 16
#   uv 0x.. 0x.. c0z 0x.. pred 0x..`; identity folded into the witness.
#
# THE PREDICTION, WRITTEN BEFORE ANY FLASH (docs/11 7.253)
#
#   every draw: changed 1024/4096, one distinct dword == its strip's echo,
#   bbox r0-63 / c=16k..16k+15
#     all four strips == their own echo, both passes     -> echo_ramp
#     strips 0,1 own; strips 2,3 == 0xff803b7b (strip 1) -> echo_stale_positional
#     strips 0,1 own; strip 2 == strip 1's echo and
#       strip 3 == strip 2's echo (one behind)           -> echo_stale_prev
#     every strip == 0xffbf8040 (static kFsConst block)  -> echo_kfsconst
#     anything else                                      -> echo_wrong
#   a draw painted all 4096 fragments (scissor unclipped)-> echo_unclipped
#   clipped, right value, wrong columns                  -> echo_bbox_shifted
#   a strip never drawn                                  -> partial_strip_incomplete
#   the control draw's echo is reported beside the band's (CTL=own|strip1|
#   kfsconst|other) and changes no branch.
#
# USAGE
#
#   tools/b691-run.sh [capture_seconds]        (default 90)
#
set -uo pipefail
cd "$(dirname "$0")/.."

SECS="${1:-90}"
L="out/b691-cycle.log"
B1="out/b691-b1.img"
B2="out/b691-b2.img"
FB="$HOME/Downloads/vivo_fastboot/fastboot"

# THE RUNNER PERSISTS ITS OWN STDOUT. The closure marker `=== captured N
# bytes` is printed by cycle.sh to stdout only; b684's invocation piped the
# output through `tail` and the marker was lost (docs/11 7.243). Re-exec
# through tee once so the marker is always on disk.
if [ -z "${OP2_B691_TEE:-}" ]; then
	OP2_B691_TEE=1 exec "$0" "$@" 2>&1 | tee "out/b691-run.log"
	exit ${PIPESTATUS[0]}
fi

echo "=== b691 -- the echo: is the stale read in the constant block the FS read"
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
NMARK=$(strings -a "$B1" | grep -cF 'b691 ECHO -- the band runs')
if [ "$NMARK" -eq 0 ]; then
	echo "REFUSING: $B1 does not carry the b691 identity string."
	exit 2
fi
# THE WITNESS FORMAT STRING MUST BE IN THE IMAGE. An image without it could
# never print the line the verdict requires, and every capture would be
# refused as invalid_no_echo_witness -- after a wasted cycle.
NWIT=$(strings -a "$B1" | grep -cF 'b691 ECHO band %ux%u prog %s op 0x%08x 0x%08x strip %u scx %u scw %u uv 0x%08x 0x%08x c0z 0x%08x pred 0x%08x')
if [ "$NWIT" -eq 0 ]; then
	echo "REFUSING: $B1 carries no b691 witness format string, so this image"
	echo "          could not prove its stream carried the echo program."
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

# A previous build's images must not be flashed by accident. 40f87fb6 and
# a6011b6e are the b690 pair; the rest are b678..b689.
for h in 126c86a3 375f1b26 129c2335 4b64a59e 8034c4f5 7919653b 76f9b892 b1c85b33 a579abcd c2c0a34e a1310740 f62974b8 dfe13869 eaf5c388 564c2b9d d3b92c82 7dfbdc2f 784c600e 2942ed82 2594e075 8975a1f2 ea7b9415 2850d82d 711e6551 5ef494ad 6f838d70 40f87fb6 a6011b6e; do
	if shasum -a 256 "$B1" | cut -d' ' -f1 | grep -q "^$h"; then
		echo "REFUSING: $B1 is a b678..b690 image."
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
tools/b691-verdict.sh b691
V=$?

echo
echo "=== the witness"
grep -a 'b691 ECHO band ' "$L" | head -4 | cut -c1-320
echo
echo "=== the lines the verdict rests on"
grep -a ': surface histogram:' "$L" | head -4 | cut -c1-320
grep -a ': control histogram:' "$L" | head -4 | cut -c1-320
grep -a 'bbox seq ' "$L" | head -4 | cut -c1-320
echo
echo "=== the band draws"
grep -a 'b587 M3 surface 2 box 64' "$L" | sed 's/.*seq /seq /' | cut -c1-120
exit $V
