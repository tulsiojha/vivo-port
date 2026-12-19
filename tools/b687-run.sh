#!/bin/bash
#
# b687 -- THE BAND'S SAMPLER AGAINST THE CLIENT'S SURFACE (the wallpaper path)
#
# WHY THIS BOOT
#
#   Geometry is closed (b670) and the FS program is choosable per draw (b671
#   `own_page`); b554/b555's "latched per boot" is retracted. The band has
#   only ever sampled PAGE C (A306_BAND_SUBJECT_SURF 0 since b635), and the
#   client's quad has only ever run a `mov` immediate -- hence a uniform box.
#   The wallpaper needs three things: a texture-mapping program in the named
#   page, the CLIENT'S SURFACE as the descriptor's mip[0], and a ramp. The
#   ramp is blocked: b681-b685 spent both coordinate levers and every box is
#   still `1 distinct in 4096` (docs/11 7.241-7.245). (a)+(b) were never
#   combined until now.
#
# THE CHANGE
#
#   A306_BAND_SUBJECT_SURF   0 -> 1   the band's descriptor subject is the
#                                     client's surface (drawPrepare builds
#                                     d[1]=W|H<<14, d[2]=Pitch|INDX,
#                                     mb[0]=gOP2TexSurfPhys when surfOk)
#   band program             -> A306_BAND_PROG_SAMPLER (fo1, kIr3SamTex,
#                                     UV = c0.xy)
#   probes                   the three fixed probes read 0x00000000 on this
#                            surface (b634: icons on black), so each probe's
#                            third of the rows below row 512 is SCANNED for
#                            the first non-zero dword; the UV becomes that
#                            texel's centre. Fallback: the fixed UV table.
#   histogram gate           extended with gOP2BandTex != 0U: the sampler
#                            writes the texel, not a marker, so the marker
#                            gate would drop the box
#
#   Everything else unchanged: same geometry, same viewport transform, same
#   marker machinery, witness on every band draw with the identity folded in.
#
# THE PREDICTION, WRITTEN BEFORE ANY FLASH (docs/11 7.246)
#
#   every joined band box is  surf_sampled. One dword over all 4096
#   `1 distinct in 4096` at    fragments, equal to the CPU-read dword at the
#   the predicted CPU-read     scanned texel: the descriptor, the mip table
#   dword                      and the UV all name the same texel
#   the box is one dword of    surf_wrong (0xff80yyyy = page C is named in
#   another value              the message)
#   some draws match, some     partial_surf_partial. REFUSE to call it one
#   do not                     answer
#   no probe found a non-zero  surf_degenerate. REFUSE to read zeros: a zero
#   texel                      prediction is what a black texel AND a fetch
#                              that never happened both return
#
# USAGE
#
#   tools/b687-run.sh [capture_seconds]        (default 90)
#
set -uo pipefail
cd "$(dirname "$0")/.."

SECS="${1:-90}"
L="out/b687-cycle.log"
B1="out/b687-b1.img"
B2="out/b687-b2.img"
FB="$HOME/Downloads/vivo_fastboot/fastboot"

# THE RUNNER PERSISTS ITS OWN STDOUT. The closure marker `=== captured N
# bytes` is printed by cycle.sh to stdout only; b684's invocation piped the
# output through `tail` and the marker was lost (docs/11 7.243). Re-exec
# through tee once so the marker is always on disk.
if [ -z "${OP2_B686_TEE:-}" ]; then
	OP2_B686_TEE=1 exec "$0" "$@" 2>&1 | tee "out/b687-run.log"
	exit ${PIPESTATUS[0]}
fi

echo "=== b687 -- the band samples the CLIENT'S SURFACE at a scanned non-zero texel"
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
NMARK=$(strings -a "$B1" | grep -cF 'b687 UVDISTINCT -- the band runs fo1')
if [ "$NMARK" -eq 0 ]; then
	echo "REFUSING: $B1 does not carry the b687 identity string."
	exit 2
fi
# THE WITNESS FORMAT STRING MUST BE IN THE IMAGE. An image without it could
# never print the line the verdict requires, and every capture would be
# refused as invalid_no_sampler_witness -- after a wasted cycle.
NWIT=$(strings -a "$B1" | grep -cF 'b687 UVDISTINCT band %ux%u prog %s op 0x%08x 0x%08x surf 0x%08x probe %u texel %u,%u uv 0x%08x 0x%08x pred 0x%08x scan %u distinct %u')
if [ "$NWIT" -eq 0 ]; then
	echo "REFUSING: $B1 carries no b687 witness format string, so this image"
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
echo "identity present ($NMARK), witness format ($NWIT), op2gt=1 present ($NGT), bbox format ($NBBOX)"

# A previous build's images must not be flashed by accident. 7dfbdc2f and
# 784c600e are the b685 pair; the rest are b678..b684.
for h in 126c86a3 375f1b26 129c2335 4b64a59e 8034c4f5 7919653b 76f9b892 b1c85b33 a579abcd c2c0a34e a1310740 f62974b8 dfe13869 eaf5c388 564c2b9d d3b92c82 7dfbdc2f 784c600e 2942ed82 2594e075; do
	if shasum -a 256 "$B1" | cut -d' ' -f1 | grep -q "^$h"; then
		echo "REFUSING: $B1 is a b678..b686 image."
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
tools/b687-verdict.sh b687
V=$?

echo
echo "=== the witness"
grep -a 'b687 UVDISTINCT band ' "$L" | head -2 | cut -c1-320
echo
echo "=== the lines the verdict rests on"
grep -a ': surface histogram:' "$L" | head -4 | cut -c1-320
grep -a 'bbox seq ' "$L" | head -4 | cut -c1-320
echo
echo "=== the band draws"
grep -a 'b587 M3 surface 2 box 64' "$L" | sed 's/.*seq /seq /' | cut -c1-120
exit $V
