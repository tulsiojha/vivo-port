#!/bin/bash
#
# b679 -- DOES cat1's SOURCE FIELD SELECT A REGISTER?
#
# WHY THIS BOOT
#
#   b678 asked whether cat2's SRC1 regid selects a register, and answered no:
#   fo11 read r1, r3, r1 into B, G, R and returned 0xa0400000 -- B = 0x00,
#   R = 0x40 -- twice, in two boots. Both instructions name r1, so an honoured
#   field forces B == R; they differed, and r1 != r3 in that draw, so the
#   comparison had room to fail. fo11's RGB also equalled fo6's in the same
#   boot although fo6 names r1, r2, r3.
#
#   That leaves the ENCODING as the suspect, and cat1 is the other encoding.
#   cat2 carries its source as a 16-bit #multisrc whose bits 11:13 pick
#   GPR/const/immediate. cat1 carries a whole 32-bit SRC field and picks its
#   FORM out of the high dword instead -- ir3-cat1.xml gives `mov-gpr` bits
#   53:54 = 00, `mov-const` = 01, `mov-immed` = 10. Different field, different
#   instruction, same question.
#
# THE CHANGE -- ONE PROGRAM, THREE INSTRUCTIONS, ONE FIELD
#
#   fo12 is fo11 with its three `mul.f32 rD.c, rS.c, cN.x` replaced by
#   `mov.f32f32 rD.c, rS.c`:
#
#     B <- r1     G <- r3     R <- r1     A <- 0xb0
#
#   Every control word is the MEASURED immediate form 0x20444000 (b621:
#   `mov r0.w, 1.00` -> A = 0xff; b673/b674: `mov r0.w, 0.25` -> A = 0x40) with
#   bits 53:54 cleared. The source field is the SAME #reg-gpr cat2 used: 0x04 is
#   r1.x and 0x0c is r3.x in both categories.
#
#   Nothing else moves: same draw, same geometry, same marker machinery, same
#   full-surface measurement. fo11 stays in the cycle as the SAME-BOOT control,
#   so this boot can say whether the cat2 path still behaves as b678 measured it.
#
# THE PREDICTION, WRITTEN BEFORE ANY FLASH
#
#   fo12's dword, one draw, one instruction word per channel:
#
#     B == R and G != B   cat1's source field SELECTS the register. The
#                         register file is addressable and the coordinate
#                         search resumes with a working instrument.
#     B != R              cat1's field is ignored too. Then TWO different
#                         fields in TWO different categories both read by slot,
#                         and the fault is above the encoding -- page, length,
#                         or the ASTRIDE/INSTRLEN install -- where no operand
#                         change can reach it.
#     B == R == 0xff      REFUSE. `mov` is a bit copy where `mul` was scaled by
#                         1/1242, so anything >= 1.0 saturates. r1 >= 1.0
#                         (honoured) and slot1/slot3 both >= 1.0 (ignored) are
#                         the same observation.
#     no channel 0xff     REFUSE. A bit copy of the value the control puts at
#                         ~311 must land at 0xff somewhere; if nothing does, the
#                         mov did not execute and the dword is stale.
#
#   The control must still report B != R. If it does not, the instrument moved
#   and nothing here is comparable with b678.
#
# WHAT THIS BOOT CANNOT SAY
#
#   B == R says the file is addressable, not that any register holds a
#   coordinate -- that is b680/b681. B != R says the field is ignored, not that
#   the file is empty.
#
# USAGE
#
#   tools/b679-run.sh [capture_seconds]        (default 90)
#
set -uo pipefail
cd "$(dirname "$0")/.."

SECS="${1:-90}"
L="out/b679-cycle.log"
B1="out/b679-b1.img"
B2="out/b679-b2.img"
FB="$HOME/Downloads/vivo_fastboot/fastboot"

echo "=== b679 -- cat1 source field"
echo

for f in "$B1" "$B2"; do
	if [ ! -f "$f" ]; then
		echo "REFUSING: $f does not exist."
		exit 2
	fi
done
echo "image b1 $(shasum -a 256 "$B1" | cut -d' ' -f1)"
echo "image b2 $(shasum -a 256 "$B2" | cut -d' ' -f1)"
# NOT `strings | grep -q`. Under `set -o pipefail`, grep -q exits at the first
# match, strings is killed by SIGPIPE, and the PIPELINE's status is the failure
# -- so a correct image is refused with "does not carry the identity string".
# `grep -c` reads to the end, so nothing is killed. This cost one run of this
# script, and it is the same shape as b678's `printf | grep` filename bug: a
# check that reports on its own plumbing rather than on its subject.
NMARK=$(strings -a "$B1" | grep -cF 'b679 CAT1 SRC')
if [ "$NMARK" -eq 0 ]; then
	echo "REFUSING: $B1 does not carry the b679 identity string."
	exit 2
fi
NGT=$(strings -a "$B1" | grep -cF 'op2gt=1')
if [ "$NGT" -eq 0 ]; then
	echo "REFUSING: $B1 has no op2gt=1, so the band never runs and every"
	echo "          string check would pass on an empty boot."
	exit 2
fi
echo "identity string present ($NMARK), op2gt=1 present ($NGT)"
# b678's images must not be re-flashed by accident.
for h in 126c86a3 375f1b26; do
	if shasum -a 256 "$B1" | cut -d' ' -f1 | grep -q "^$h"; then
		echo "REFUSING: $B1 is a b678 image."
		exit 2
	fi
done

# The phone must be IN FASTBOOT. /dev/cu.usbmodem* present with no fastboot
# device means it is running XNU or the shim, and it needs a POWER CYCLE --
# which this script must never perform. Ask the operator.
if ! "$FB" devices 2>/dev/null | grep -q .; then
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
tools/b679-verdict.sh b679
V=$?

echo
echo "=== the dwords the verdict rests on"
grep -a 'b674 BAND .*prog ca_uber_fragment_lp0_cp0_fo12 ' "$L" | head -3 | cut -c1-200
grep -a 'b674 BAND .*prog ca_uber_fragment_lp0_cp0_fo11 ' "$L" | head -2 | cut -c1-200
echo
echo "=== fo12's surface histograms"
grep -a ': surface histogram:' "$L" | grep -a '0xb0' | head -5 | cut -c1-200
exit $V
