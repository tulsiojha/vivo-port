#!/bin/bash
#
# Install out/op2metal/OP2Metal.bundle into the rootfs HFS at
# /System/Library/Extensions/OP2Metal.bundle.
#
# Why the rootfs and not the boot image
# -------------------------------------
# Metal's loader builds the plugin path as
#
#     /System/Library/Extensions + <MetalPluginName property> + ".bundle"
#
# (verified: Metal.framework 0x182fd84d0-0x182fd8550), so the bundle has to
# exist at that absolute path in the mounted root filesystem. There is no
# hook to redirect it. Getting a file there means writing the system
# partition, which is 3.0 GB and takes ~185 s -- acceptable for a change we
# batch, which is why this is a separate script from build.sh.
#
# The image is out/ios12-root.hfs. If it is already attached the script uses
# the existing device; otherwise it attaches with the CRawDiskImage class,
# because a raw HFS refuses a plain `hdiutil attach`.
#
# Usage: tools/op2metal/install-rootfs.sh [--unmount]
#
set -euo pipefail
cd "$(dirname "$0")/../.."

HFS=out/ios12-root.hfs
SRC=out/op2metal/OP2Metal.bundle
DEST_NAME=OP2Metal.bundle
# b654 -- UNMOUNT BY DEFAULT, and this is a repair to a misleading failure.
#
# The default used to be to LEAVE the image attached, and the script's last
# line tells the reader to run tools/flash-system.sh next. But fastboot reads
# the IMAGE FILE, and a mounted image is in use: the flash dies with
#
#     fastboot: error: Failed reading from system
#
# before transferring a byte, which names the partition and not the cause. It
# cost two attempts and a detour through `file` (which reports the volume
# header's "(mounted)" flag) to find /dev/disk8 on /Volumes/root.
#
# `--keep-mounted` restores the old behaviour for inspection.
UNMOUNT=1
[ "${1:-}" = "--keep-mounted" ] && UNMOUNT=0
[ "${1:-}" = "--unmount" ] && UNMOUNT=1

if [ ! -d "$SRC" ]; then
    echo "!! $SRC missing -- run tools/op2metal/build.sh first"
    exit 2
fi
if [ ! -f "$HFS" ]; then
    echo "!! $HFS missing"
    exit 2
fi

# Resolve the volume by IMAGE, not by content.
#
# The first draft searched /Volumes for a directory that looked like an iOS
# System/Library/Extensions, and found one -- PeaceUpdate16H81.N56N66OS, a
# different, read-only iOS update image that is also attached. Guessing a
# target from what it contains is how a script writes to the wrong disk.
vol_for_dev() {
    diskutil info "$1" 2>/dev/null | awk -F': *' '/Mount Point/ {print $2; exit}'
}

VOL=""
DEV=$(hdiutil info | awk -v img="$PWD/$HFS" '
    $1=="image-path" {cur=$3}
    cur==img && $1 ~ /^\/dev\/disk/ {print $1; exit}')
if [ -z "$DEV" ]; then
    echo "=== attaching $HFS"
    DEV=$(hdiutil attach -nomount -imagekey diskimage-class=CRawDiskImage "$HFS" \
          | awk '/^\/dev\/disk/ {print $1; exit}')
    [ -n "$DEV" ] || { echo "!! could not attach $HFS"; exit 1; }
    echo "    device $DEV"
fi
if [ -z "$(vol_for_dev "$DEV")" ]; then
    diskutil mount "$DEV" >/dev/null
fi
VOL=$(vol_for_dev "$DEV")
[ -n "$VOL" ] || { echo "!! $DEV has no mount point"; exit 1; }
echo "=== rootfs $DEV at $VOL"

DEST="$VOL/System/Library/Extensions/$DEST_NAME"
rm -rf "$DEST"
mkdir -p "$DEST"
cp -R "$SRC"/. "$DEST"/
chmod 0755 "$DEST" "$DEST/OP2Metal"
chmod 0644 "$DEST/Info.plist"

# Ownership on iOS is root:wheel. This copy runs as the invoking user, so the
# files land owned by that uid. dyld and NSBundle do not consult ownership,
# and AMFI -- the only thing that would -- is off (cs_enforcement_disable=1),
# so this is recorded rather than forced: it would need sudo for no gain.
echo "    installed $(find "$DEST" -type f | wc -l | tr -d ' ') files, $(du -sh "$DEST" | cut -f1)"
echo "    owner: $(stat -f '%Su:%Sg' "$DEST")"

echo "=== verification from the volume (not from out/)"
for f in OP2Metal Info.plist; do
    if [ -f "$DEST/$f" ]; then
        echo "    present: $f ($(stat -f '%z' "$DEST/$f") bytes)"
    else
        echo "    !! missing: $f"
        exit 1
    fi
done
plutil -p "$DEST/Info.plist" | grep -E "NSPrincipalClass|CFBundleExecutable" | sed 's/^/    /'
if file "$DEST/OP2Metal" | grep -q "Mach-O 64-bit bundle arm64"; then
    echo "    arch: arm64 MH_BUNDLE"
else
    echo "    !! wrong file type: $(file "$DEST/OP2Metal")"
    exit 1
fi

# Confirm the volume now lists it next to the two Apple drivers, which is the
# state the loader needs.
echo "=== /System/Library/Extensions now:"
ls "$VOL/System/Library/Extensions" | sed 's/^/    /'

if [ "$UNMOUNT" -eq 1 ]; then
    echo "=== unmounting (the flash reads the file, not the mount)"
    diskutil unmount "$VOL" >/dev/null && echo "    unmounted"
fi

echo "OK -- now: tools/flash-system.sh"
