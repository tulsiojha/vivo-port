#!/usr/bin/env bash
# Temporarily boot a test image on the vivo Y21L. Never flashes a partition.
#
#   tools/boot.sh out/vivo-m0.img
#
# The phone must already be in fastboot (Power + VolDown). On boot the shim
# paints diagnostics on the panel; log data is written to 0xbff00000.
set -euo pipefail
cd "$(dirname "$0")/.."

img=${1:?usage: tools/boot.sh IMAGE}
if [ ! -f "$img" ]; then
	echo "ERROR: no such image: $img" >&2
	exit 1
fi

dev=$(fastboot devices 2>/dev/null | head -n1)
if [ -z "$dev" ]; then
	echo "ERROR: no fastboot device. Hold Power+VolDown and retry." >&2
	exit 1
fi
echo "device: $dev"
echo "image:  $img ($(stat -f%z "$img") bytes)"
echo "shasum: $(shasum -a 256 "$img" | awk '{print $1}')"

echo "*** temporary boot only: no fastboot flash ***"
fastboot getvar product 2>&1 | head -n3
exec fastboot boot "$img"
