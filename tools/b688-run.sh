#!/bin/bash
#
# b688 -- THE MARKER TEXELS: CAN DISTINCT PROBE TEXELS DISCRIMINATE THE UV?
#
# WHY THIS BOOT
#
#   b686 proved the band's fo1 (kIr3SamTex, UV = c0.20/0.62/0.85) fetches the
#   CLIENT'S SURFACE (descriptor subject + texel return). b687 proved the
#   surface below row 512 is a UNIFORM field (all 0x40404040), so all three
#   probes named the same dword and the UV could not be discriminated: a
#   fetch at any texel returns the same value. b688 makes the subject
#   non-uniform in the one way that cannot race the band: the driver WRITES
#   a distinct marker dword at a texel inside probe 2's third (0x5a5a5a5a)
#   and one inside probe 3's third (0xa5a5a5a5), rows >= 512 which the band
#   never overwrites, and flushes the lines to coherency (the same
#   op2_flush_dcache the b590 sentinel fill uses). Probe 1 keeps the
#   surface's own 0x40404040.
#
# THE CHANGE
#
#   A306_B688_MARK1   0x5a5a5a5aU   probe 2's marker (i == 1)
#   A306_B688_MARK2   0xa5a5a5a5U   probe 3's marker (i == 2)
#   A306_B688_MARK_TX 300U          column, a multiple of the scan step
#   A306_B688_MARK_DY 400U          rows below the probe's y0, multiple of 4
#   witness           b688 UVDMARK (same 12 fields, distinct kept)
#   identity          folded into the per-draw witness (b684's lesson)
#
# THE PREDICTION, WRITTEN BEFORE ANY FLASH (docs/11 7.249)
#
#   every joined band box is  uv_honoured. Probe 1 reads 0x40404040, probe 2
#   0x40404040 / 0x5a5a5a5a /    reads 0x5a5a5a5a, probe 3 reads 0xa5a5a5a5:
#   0xa5a5a5a5 (each box ==      three different UVs returned three
#   its own probe's pred, >=2     different texels.
#   distinct preds)
#   every box is ONE dword,     uv_ignored. The sampler returned one texel
#   though the preds differ     for three different UVs: the UV is not
#                               selecting the texel.
#   distinct 0 everywhere       uv_not_discriminated. REFUSE: the markers
#                               were not placed or not found; UV untested.
#   a distinct probe's pred is  invalid_marker_missing. REFUSE: the distinct
#   not its own marker dword    value is not the subject this boot wrote.
#   the box is one dword of     uv_wrong (0xff80yyyy = page C is named in
#   another value               the message)
#   some draws match, some      partial_uv_partial. REFUSE to call it one
#   do not                      answer
#
# USAGE
#
#   tools/b688-run.sh [capture_seconds]        (default 90)
#
set -uo pipefail
cd "$(dirname "$0")/.."

SECS="${1:-90}"
L="out/b688-cycle.log"
B1="out/b688-b1.img"
B2="out/b688-b2.img"
FB="$HOME/Downloads/vivo_fastboot/fastboot"

# THE RUNNER PERSISTS ITS OWN STDOUT. The closure marker `=== captured N
# bytes` is printed by cycle.sh to stdout only; b684's invocation piped the
# output through `tail` and the marker was lost (docs/11 7.243). Re-exec
# through tee once so the marker is always on disk.
if [ -z "${OP2_B688_TEE:-}" ]; then
	OP2_B688_TEE=1 exec "$0" "$@" 2>&1 | tee "out/b688-run.log"
	exit ${PIPESTATUS[0]}
fi

echo "=== b688 -- the band samples the CLIENT'S SURFACE with two driver-written marker texels"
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
NMARK=$(strings -a "$B1" | grep -cF 'b688 UVDMARK -- the band runs fo1')
if [ "$NMARK" -eq 0 ]; then
	echo "REFUSING: $B1 does not carry the b688 identity string."
	exit 2
fi
# THE WITNESS FORMAT STRING MUST BE IN THE IMAGE. An image without it could
# never print the line the verdict requires, and every capture would be
# refused as invalid_no_sampler_witness -- after a wasted cycle.
NWIT=$(strings -a "$B1" | grep -cF 'b688 UVDMARK band %ux%u prog %s op 0x%08x 0x%08x surf 0x%08x probe %u texel %u,%u uv 0x%08x 0x%08x pred 0x%08x scan %u distinct %u')
if [ "$NWIT" -eq 0 ]; then
	echo "REFUSING: $B1 carries no b688 witness format string, so this image"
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
NMK=$(strings -a "$B1" | grep -cF 'b688 UVDMARK wrote probe %u texel %u,%u')
if [ "$NMK" -eq 0 ]; then
	echo "REFUSING: $B1 carries no b688 marker-write log string, so this image"
	echo "          never wrote its marker texels and the UV would be untested."
	exit 2
fi
echo "identity present ($NMARK), witness format ($NWIT), op2gt=1 present ($NGT), bbox format ($NBBOX), marker write ($NMK)"

# A previous build's images must not be flashed by accident. 8975a1f2 and
# ea7b9415 are the b687 pair; the rest are b678..b686.
for h in 126c86a3 375f1b26 129c2335 4b64a59e 8034c4f5 7919653b 76f9b892 b1c85b33 a579abcd c2c0a34e a1310740 f62974b8 dfe13869 eaf5c388 564c2b9d d3b92c82 7dfbdc2f 784c600e 2942ed82 2594e075 8975a1f2 ea7b9415; do
	if shasum -a 256 "$B1" | cut -d' ' -f1 | grep -q "^$h"; then
		echo "REFUSING: $B1 is a b678..b687 image."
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
tools/b688-verdict.sh b688
V=$?

echo
echo "=== the witness"
grep -a 'b688 UVDMARK band ' "$L" | head -2 | cut -c1-320
echo
echo "=== the lines the verdict rests on"
grep -a ': surface histogram:' "$L" | head -4 | cut -c1-320
grep -a 'bbox seq ' "$L" | head -4 | cut -c1-320
echo
echo "=== the band draws"
grep -a 'b587 M3 surface 2 box 64' "$L" | sed 's/.*seq /seq /' | cut -c1-120
exit $V
