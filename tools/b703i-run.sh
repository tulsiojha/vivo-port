#!/bin/bash
#
# b703i -- THE VS-ONLY (NO-FS) DRAW IN A SUBMISSION OF ITS OWN WITH ONLY THE
# TWO SP REGISTERS THE BAND'S STREAM DOES NOT WRITE RESTORED
#
# WHY THIS BOOT (docs/11 7.299)
#
#   b703h (7.298) removed the whole 46-dw restore from the "vso" submission:
#   it retired 4/4 in every band draw (the restore was the b703g wedge), and
#   the band's draw after it retired 4/4 and wrote 4096/4096 -- but the slot
#   read was a NEW 3-class parity pattern (fo21 0x69bf8000 x2080 + 0x6900ff00
#   x1260 + 0x69000000 x756; fo7 0x60bf8000 x2080 + 0x6000ff00 x1260 +
#   0x60000000 x756; fo18 0x50bf8000 x2080 + 0x5000ff00 x1260 + 0x50000000
#   x728 + 0x50000098 x20; fo20 flat 0x58bf8000), not the b703a..f reading
#   (fo21 0x69bf8000 x3952 + 0x69bf80ff x144, fo7 0x60bf8000 x3943 +
#   0x60bf80ff x153, fo18 0x50bf8099 x4096, fo20 0x58bf8000 x4096).  The
#   band's stream does NOT write SP_SP_CTRL (0x22c0) or SP_FS_LENGTH (0x22ff)
#   -- only stateProbe() and the VSO block do -- so that band's draw ran with
#   the VSO block's SP_SP_CTRL 0x00180000 and SP_FS_LENGTH 0, where every
#   earlier boot ran it with 0x00100000 and 5 (b703g's RST witness).
#   b703i moves ONE variable against b703h: after the block's (d)
#   CP_WAIT_FOR_IDLE the "vso" stream writes back ONLY those two registers --
#   SP_SP_CTRL <- 0x00100000 (stateProbe's SLEEPMODE 1) and SP_FS_LENGTH <- 5
#   (A306_FS_LEN_NOW) -- 4 dwords; the "vso" stream becomes 208 dw.  Nothing
#   else is restored (the band's own stream re-writes FS_CTRL_REG0/1,
#   FS_OBJ_OFFSET/START, the FS loads, GRAS_SC_CONTROL and RB_RENDER_CONTROL).
#   The 46-dw restore and its RST witness stay compiled out; a capture with a
#   b703i RST prog line is refused INVALID_TEST [invalid_rst_present].
#   The driver prints, per band submission, inside the "vso" stream:
#
#     b703i RST2 prog <name> dw 4 spc 0x00100000 len 5
#
#   and after the "vso" submission returns:
#
#     b703i VSO sub fences <n>/4 changed <c>/<t> tail <w><z><f> -- the
#     VS-only draw was its own submission
#
#   Everything else is b703a's: fo21 (slot 0, surface 2, @512): r1,r2,r3
#   reads, marker 0x69; fo7 (slot 1, surface 2, @256): r4,r5,r6 reads,
#   marker 0x60; fo18 (slot 2, surface 2, @512): B <- 0.6 (0x99), marker
#   0x50; fo20 (slot 3, surface 1, @256): B 0x00 G 0x80 R 0xbf, marker 0x58.
#
# THE PREDICTION, WRITTEN BEFORE ANY FLASH (docs/11 7.299)
#
#   STATE_PERSISTED [vso_rst2_persist_map_na]   the "vso" submission retires
#                              4/4, the band draws retire 4/4 changed
#                              4096/4096, and the read is the b703a..f one:
#                              fo21 0x69bf8000 x3952 + 0x69bf80ff x144, fo7
#                              0x60bf8000 x3943 + 0x60bf80ff x153, fo18
#                              0x50bf8099 x4096, fo20 0x58bf8000 x4096
#   INCONCLUSIVE [vso_unexpected]   the 3-class pattern persists (or any state
#                              that is neither flat nor a single-channel rail)
#   STAGE_TRANSITION_RESET [vso_rst2_reset_map_na]   uniform zero reading
#   GPU_FAILURE [gpu_vso_no_retire]   the "vso" submission does not retire 4/4
#   GPU_FAILURE [gpu_band_refused]    the "vso" retires 4/4, the band hangs
#   INVALID_TEST [invalid_rst_present]   a b703i RST prog line is in the capture
#   INVALID_TEST [invalid_rst2_missing]  no b703i RST2 prog witness
#   INVALID_TEST [invalid_rst2_reg]      RST2 fields not dw 4 spc 0x00100000 len 5
#   INVALID_TEST [invalid_no_vso_sub_witness]  no "vso" fence report
#
#   The first branch is the expected outcome: the two words are the band's
#   own SP state, so the band's read should return to the b703a..f pattern and
#   a VS-only draw in a submission of its own does NOT clear the persistent
#   slot read.  If the 3-class pattern persists, the VS-only draw's own
#   execution writes the registers the FS reads.
#
#   verdict line  VERDICT: <CATEGORY> [<detail>] -- <message>
#
# USAGE
#
#   tools/b703i-run.sh [capture_seconds]        (default 90)
#
set -uo pipefail
cd "$(dirname "$0")/.."

SECS="${1:-90}"
L="out/b703i-cycle.log"
B1="out/b703i-b1.img"
B2="out/b703i-b2.img"
FB="$HOME/Downloads/vivo_fastboot/fastboot"

# THE RUNNER PERSISTS ITS OWN STDOUT. The closure marker `=== captured N
# bytes` is printed by cycle.sh to stdout only; a piped invocation lost it
# once (docs/11 7.243). Re-exec through tee once so the marker is always on
# disk.
if [ -z "${OP2_B703I_TEE:-}" ]; then
	OP2_B703I_TEE=1 exec "$0" "$@" 2>&1 | tee "out/b703i-run.log"
	exit ${PIPESTATUS[0]}
fi

echo "=== b703i -- the VS-only (no-FS) draw in a submission of its own with ONLY SP_SP_CTRL 0x00100000 and SP_FS_LENGTH 5 restored after the block's wait, before each band draw; the band runs fo21/fo7/fo18/fo20 with fo20 redirected to surface 1; does the band's slot read return to the b703a..f pattern (STATE_PERSISTED) or does the b703h 3-class read persist?"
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
NMARK=$(strings -a "$B1" | grep -cF 'b703i VSO -- the')
if [ "$NMARK" -eq 0 ]; then
	echo "REFUSING: $B1 does not carry the b703i identity string."
	exit 2
fi
# THE WITNESS FORMAT STRING MUST BE IN THE IMAGE. An image without it could
# never print the line the verdict requires, and every capture would be
# refused as invalid_no_isolate_witness -- after a wasted cycle.
NWIT=$(strings -a "$B1" | grep -cF 'b703i VSO band %ux%u prog %s hlsq1 0x%08x XY 4->r1.x ZW 2->r0.z clip 0x%08x hlsq3 0x%08x fsfp %u vsfp %u swap %u mrt0 %u')
if [ "$NWIT" -eq 0 ]; then
	echo "REFUSING: $B1 carries no b703i band witness format string, so this image"
	echo "          could not prove its stream carried the probes."
	exit 2
fi
# THE CONSTANT-RESET DECODE STRING MUST BE IN THE IMAGE TOO: the verdict
# checks fo20's instruction words through it, and without it the boot would
# be refused as partial_no_encoding_evidence.
NCC=$(strings -a "$B1" | grep -cF 'b703i VSO %ux%u prog %s B 0x%08x/0x%08x G 0x%08x/0x%08x R 0x%08x/0x%08x')
if [ "$NCC" -eq 0 ]; then
	echo "REFUSING: $B1 carries no b703i VSO decode format string, so the"
	echo "          distinct-channel instruction could not be tied to its words."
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
# THE VSO WITNESS FORMAT MUST BE IN THE IMAGE TOO: it is the line that
# proves the VS-only draw is in the "vso" stream, and without it the verdict
# would refuse every capture as invalid_no_vso_witness.
ND2=$(strings -a "$B1" | grep -cF 'b703i VSO prog %s dw %u spc 0x%08x len %u c0 0x%08x c1 0x%08x off 0x%08x sc 0x%08x rc 0x%08x -- VS-only draw')
if [ "$ND2" -eq 0 ]; then
	echo "REFUSING: $B1 carries no b703i VSO witness format string ($ND2),"
	echo "          so this image could not prove its stream carried the draw."
	exit 2
fi
# THE RST WITNESS FORMAT MUST BE ABSENT FROM THE IMAGE: b703i compiles the
# restore out (A306_B703I_NORST 1), so a build that still carries the RST
# IOLog is not this build; the verdict refuses such a capture as
# invalid_rst_present.
ND3=$(strings -a "$B1" | grep -cF 'b703i RST prog %s dw %u spc 0x%08x len %u c0 0x%08x c1 0x%08x off 0x%08x fs %u sc 0x%08x rc 0x%08x')
if [ "$ND3" -ne 0 ]; then
	echo "REFUSING: $B1 carries the b703i RST witness format string ($ND3), so the"
	echo "          restore was NOT compiled out and this is not a b703i build."
	exit 2
fi
# THE RST2 WITNESS FORMAT MUST BE IN THE IMAGE: it is the line that proves
# the two SP registers the band's stream does not write were written back in
# the "vso" stream, and the verdict refuses a capture without it as
# invalid_rst2_missing.
NR2=$(strings -a "$B1" | grep -cF 'b703i RST2 prog %s dw %u spc 0x%08x len %u')
if [ "$NR2" -eq 0 ]; then
	echo "REFUSING: $B1 carries no b703i RST2 witness format string ($NR2), so this"
	echo "          image could not prove its stream carried the two-word restore."
	exit 2
fi
# THE "VSO SUB" FENCE REPORT FORMAT MUST BE IN THE IMAGE TOO: it is the one
# line that says whether the VS-only submission retired on its own, and the
# verdict refuses a capture without it as invalid_no_vso_sub_witness.
NSB=$(strings -a "$B1" | grep -cF 'b703i VSO sub fences %u/4 changed %u/%u tail %u%u%u -- the VS-only draw was its own submission')
if [ "$NSB" -eq 0 ]; then
	echo "REFUSING: $B1 carries no b703i VSO sub fences format string, so this"
	echo "          image could not report whether the VS-only submission retired."
	exit 2
fi
# THE PREVIOUS BUILDS' MARKERS MUST BE GONE: b703h's, b703g's, b703f's, b703e's, b703d's,
# b703c's, b703b's and b703a's identity and witness strings must not survive
# in this image (a marker that matches two builds cannot identify either).
NOLD=$(strings -a "$B1" | grep -cF 'b703f FP')
NOLD2=$(strings -a "$B1" | grep -cF 'b703e INV')
NOLD3=$(strings -a "$B1" | grep -cF 'b703d VS')
NOLD4=$(strings -a "$B1" | grep -cF 'b703c HLSQ')
NOLD5=$(strings -a "$B1" | grep -cF 'b703b DECL2')
NOLD6=$(strings -a "$B1" | grep -cF 'b703 SWITCH')
NOLD7=$(strings -a "$B1" | grep -cF 'b703d2 VSO')
NOLD8=$(strings -a "$B1" | grep -cF 'b703g VSO')
NOLD9=$(strings -a "$B1" | grep -cF 'b703g RST')
NOLD10=$(strings -a "$B1" | grep -cF 'b703h VSO')
NOLD11=$(strings -a "$B1" | grep -cF 'b703h RST')
NOLD=$((NOLD + NOLD2 + NOLD3 + NOLD4 + NOLD5 + NOLD6 + NOLD7 + NOLD8 + NOLD9 + NOLD10 + NOLD11))
if [ "$NOLD" -ne 0 ]; then
	echo "REFUSING: $B1 still carries $NOLD b703a..b703h/b703d2 string(s) from"
	echo "          the previous builds, so the image is not a clean b703i."
	exit 2
fi
echo "identity present ($NMARK), witness format ($NWIT), decode format ($NCC), rows format ($NRH), op2gt=1 present ($NGT), bbox format ($NBBOX), VSO format ($ND2), RST format absent ($ND3), RST2 format ($NR2), VSO sub format ($NSB), old markers absent ($NOLD)"

# A previous build's images must not be flashed by accident. 03cc3eb2 and
# dc0a5b4e are the b696 pair, aa067dcf/0a4c5e8e the b697 pair, 0e35f44c and
# 28989b85 the b698 pair, 2293edc3/6f13985b the b699 pair, afccc5d3/c2dfdc7c
# the b701 pair, a682b4ce/2d152e33 the b702 pair, 53789c81/53850208 the
# b703c pair, e1b23c52/574362ca the b703d pair, ee5a2e5f/2cee6a28 the b703e
# pair, be5b443d/5059e5e4 the b703f pair, 31c0b4eb/af967cd5 the b703d2
# attempt-1/2 pair (the control-stream hang / the wedged baseline), and
# a6710e9a/07bd2e11 the b703d2 attempt-3 pair (the band's draw hung after
# the in-stream VS-only block), 3cbef55d/daba3420 the b703g pair (the "vso"
# submission's tail parked after the restore), and 8e2fffa3/f1316c0c the b703h
# pair (no restore: the "vso" retired 4/4, the band read a 3-class pattern);
# the rest are b678..b703h.
for h in 126c86a3 375f1b26 129c2335 4b64a59e 8034c4f5 7919653b 76f9b892 b1c85b33 a579abcd c2c0a34e a1310740 f62974b8 dfe13869 eaf5c388 564c2b9d d3b92c82 7dfbdc2f 784c600e 2942ed82 2594e075 8975a1f2 ea7b9415 2850d82d 711e6551 5ef494ad 6f838d70 40f87fb6 a6011b6e 187873d5 25ab6be7 82914149 46a50176 e860e4f9 e748bdc0 fe1fb65d d4a068dc ffe4a9a7 ed249067 c2baec3d 12fca911 03cc3eb2 dc0a5b4e aa067dcf 0a4c5e8e 0e35f44c 28989b85 2293edc3 6f13985b afccc5d3 c2dfdc7c a682b4ce 2d152e33 144427c4 2566ac97 1dddddf3 c7fed3ae 53789c81 53850208 e1b23c52 574362ca ee5a2e5f 2cee6a28 be5b443d 5059e5e4 31c0b4eb af967cd5 a6710e9a 07bd2e11 3cbef55d daba3420 8e2fffa3 f1316c0c; do
	if shasum -a 256 "$B1" | cut -d' ' -f1 | grep -q "^$h"; then
		echo "REFUSING: $B1 is a b678..b703h or b703d2 image."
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
tools/b703i-verdict.sh b703i
V=$?

echo
echo "=== the witness"
grep -a 'b703i VSO band ' "$L" | head -8 | cut -c1-340
echo
echo "=== the fo20 decode"
grep -a 'b703i VSO ' "$L" | grep -v 'VSO band ' | grep -v 'VSO prog ' | grep -v 'VSO -- the ' | grep -v 'VSO sub ' | head -4 | cut -c1-340
echo
echo "=== the VSO witness (there must be NO b703i RST prog line)"
grep -a 'b703i VSO prog ' "$L" | head -4 | cut -c1-340
grep -ac 'b703i RST prog ' "$L" | sed 's/^/RST prog lines: /'
echo
echo "=== the two-word restore witness"
grep -a 'b703i RST2 prog ' "$L" | head -4 | cut -c1-340
echo
echo "=== the VS-only submission's own fences"
grep -a 'b703i VSO sub fences ' "$L" | head -4 | cut -c1-340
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
