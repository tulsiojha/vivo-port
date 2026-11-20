#!/bin/bash
# Build out/ios12-root.hfs from the staged tree in out/ios12-root.
#
# Usage: tools/mkroot-hfs.sh [size_mib]
#        default 1792 MiB
#
# Why not larger: fastboot on macOS fails with "Failed reading from system"
# at exactly 2 GiB (0x80000000). The image is read with a signed 32-bit file
# offset somewhere in the sparse-chunking path, so 0x80000000 wraps negative.
# 1792 MiB (0x70000000) is comfortably under that and has flashed reliably.
#
# HFS+ is created WITHOUT -J. The root is mounted read-only, and a journaled
# volume cannot be mounted ro because replay requires writes.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$HERE/.."
SRC="$ROOT/out/ios12-root"
IMG="$ROOT/out/ios12-root.hfs"
SIZE_MIB="${1:-1792}"

[[ -d "$SRC" ]] || { echo "missing staging tree $SRC" >&2; exit 1; }

# Guard against the 2 GiB fastboot boundary.
if (( SIZE_MIB >= 2048 )); then
    echo "refusing: ${SIZE_MIB} MiB is at/over the 2 GiB fastboot limit" >&2
    exit 1
fi

# Leave the image 8 MiB short of nominal so the last block is not flush
# against the end of the volume (HFS+ wants slack for the alternate VH/MDB).
BYTES=$(( (SIZE_MIB - 8) * 1024 * 1024 ))

echo "== staging tree =="
du -sh "$SRC"
echo "== target: ${SIZE_MIB} MiB (${BYTES} bytes) =="

rm -f "$IMG"
mkfile -n "${SIZE_MIB}m" "$IMG"

DEV=$(hdiutil attach -nomount -imagekey diskimage-class=CRawDiskImage "$IMG" | awk '{print $1}')
[[ -n "$DEV" ]] || { echo "hdiutil attach failed" >&2; exit 1; }
echo "== attached as $DEV =="

# Cleanup on any failure so we never leave a mounted volume behind.
cleanup() {
    diskutil unmount "$DEV" >/dev/null 2>&1 || true
    hdiutil detach "$DEV" >/dev/null 2>&1 || true
}
trap cleanup EXIT

newfs_hfs -v root "$DEV"

# newfs_hfs writes the volume but hdiutil -nomount never mounted it, so the
# tree has to be mounted explicitly before anything can be copied in.
diskutil mount "$DEV" >/dev/null
for _ in $(seq 1 50); do
    [[ -d /Volumes/root ]] && break
    sleep 0.1
done
[[ -d /Volumes/root ]] || { echo "volume did not mount" >&2; exit 1; }
echo "== mounted at /Volumes/root =="

echo "== copying tree =="
# -R preserve, -p preserve modes/times, no -H (we do not want hardlink fanout
# on the dyld cache: iOS expects distinct inodes per path).
ditto --norsrc --noextattr --noqtn "$SRC" /Volumes/root/

# ditto does not recreate symlinks that point outside the tree unless they
# already exist in SRC; verify the two the boot path needs.
for l in etc private/etc var private/var; do :; done
ln -sfn private/etc  /Volumes/root/etc
ln -sfn private/var  /Volumes/root/var

sync
echo "== used =="
df -h /Volumes/root | tail -1

cleanup
trap - EXIT

echo "== done =="
ls -la "$IMG"
