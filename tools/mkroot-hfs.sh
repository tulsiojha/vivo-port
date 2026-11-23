#!/bin/bash
# Build out/ios12-root.hfs from the staged tree in out/ios12-root.
#
# Usage: tools/mkroot-hfs.sh [size_mib]
#        default 1792 MiB
#
# Why 1792 by default: Google's platform-tools fastboot refuses any image over
# 2 GiB. It does not fail partway through -- it dies in the same second, before
# transferring anything, with "fastboot: error: Failed reading from system".
# Measured on fastboot 37.0.1 (homebrew) and 37.0.0 (Android SDK), 2.9 GB image:
#
#   fastboot flash system <img>          -> instant failure
#   fastboot -S 200M flash system <img>  -> instant failure
#   fastboot -S 150M flash system <img>  -> instant failure
#
# The chunk size is NOT the variable. The binary is.
#
# USE THE VIVO FASTBOOT INSTEAD for anything over 2 GiB:
#
#   ~/Downloads/vivo_fastboot/fastboot flash system out/ios12-root.hfs -S150M
#
# That is a 112 KB custom AOSP build (sources live beside the binary) with no
# size check. It flashed a 2,831,155,200-byte image in 166 s, 150 MB chunks,
# every chunk OKAY. So the practical limit is the `system` partition (p23,
# 3 GiB), not the host -- leave slack for /private/var writes, since the root
# is mounted read-write (emmcrw=1).
#
# HFS+ is created WITH journaling (see the enableJournal step at the end).
# The root is mounted READ-WRITE (emmcrw=1) and every test cycle ends in a hard
# reset, so the journal is what keeps the volume consistent across cycles.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$HERE/.."
SRC="$ROOT/out/ios12-root"
IMG="$ROOT/out/ios12-root.hfs"
SIZE_MIB="${1:-1792}"

[[ -d "$SRC" ]] || { echo "missing staging tree $SRC" >&2; exit 1; }

# Guard against the `system` partition (p23, 3 GiB).
if (( SIZE_MIB > 3000 )); then
    echo "refusing: ${SIZE_MIB} MiB exceeds the 3 GiB system partition" >&2
    exit 1
fi
if (( SIZE_MIB >= 2048 )); then
    echo "note: ${SIZE_MIB} MiB is over 2 GiB -- Google's fastboot will refuse it." >&2
    echo "      flash with: ~/Downloads/vivo_fastboot/fastboot \\" >&2
    echo "                    flash system out/ios12-root.hfs -S150M" >&2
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

# --- the /private/var skeleton is REQUIRED --------------------------------
# On a real device /var is a separate DATA partition, so the system partition's
# /private/var is just an empty mount point. Building the root from the system
# image alone therefore ships an EMPTY /var, and every daemon that keeps state
# there fails:
#
#   lsd  -> SIGSEGV in libsystem_c _flockfile+0x18 (f->_extra == NULL) while
#           doing LaunchServices database work, 130 times per boot, because
#           /var/mobile/Library/Caches does not exist;
#   logd -> SIGSEGV in libdispatch;
#   MKB_INIT -> "Could not open /private/var//keybags/usersession.kb";
#   SpringBoard -> stalls with 2 threads before it ever queries the keybag
#           (zero "OP2 AKS: SpringBoard" lines, where the OP2's working boot
#           has sel 35 as SpringBoard's first logged action).
#
# The OP2 port never hit this because it mounts emmcroot=userdata, which has a
# real /var. We mount emmcroot=system, so the skeleton has to be created here.
# Fail loudly rather than booting a system whose /var is empty.
for d in mobile mobile/Library mobile/Library/Caches mobile/Library/Preferences \
         mobile/Library/Logs keybags db log run tmp; do
    if [[ ! -d "/Volumes/root/private/var/$d" ]]; then
        echo "refusing: /private/var/$d is missing from the root image." >&2
        echo "          /var is the data partition on a real device; staging it" >&2
        echo "          from the system image alone leaves it empty. See the" >&2
        echo "          comment above and repopulate $SRC/private/var." >&2
        exit 1
    fi
done
echo "   /private/var skeleton verified"

# ditto does not recreate symlinks that point outside the tree unless they
# already exist in SRC; verify the two the boot path needs.
for l in etc private/etc var private/var; do :; done
ln -sfn private/etc  /Volumes/root/etc
ln -sfn private/var  /Volumes/root/var

# --- daemons we deliberately do not run -------------------------------------
# cloudd aborts every boot with an uncaught exception in CloudKitDaemon
# (+0x2bd858) -- it throws inside a dispatch_once block, so nothing catches it
# and it dies via std::terminate. It is not on any milestone's critical path,
# and OP2's docs/NEXT-PLAN.md is explicit that a daemon aborting on absent
# hardware should be fixed or disabled rather than chased. Renaming the plist
# is enough: launchd only loads files ending in .plist. Revert by renaming it
# back. Do NOT also remove cloudd's binary -- other daemons dlopen
# CloudKitDaemon.framework.
if [[ -f /Volumes/root/System/Library/LaunchDaemons/com.apple.cloudd.plist ]]; then
    mv /Volumes/root/System/Library/LaunchDaemons/com.apple.cloudd.plist \
       /Volumes/root/System/Library/LaunchDaemons/com.apple.cloudd.plist.disabled
    echo "   disabled com.apple.cloudd"
fi

# --- mobileactivationd: make the data-migration failure non-fatal ------------
# This is the patch from tools/mkop2root.py's patch_mobileactivationd(), but
# that script is the OnePlus 2 pipeline and never touches this tree -- which is
# how the vivo image ran for weeks with the daemon dying on a branch the port
# had already decided to nop.
#
# mobileactivationd's startup does, in order: serial queue, data ark, data
# migration, XPC server, lockdown server. The migration copies the UIK out of
# the keychain, and the keychain returns errSecNotAvailable (-25291) on this
# port, so migration fails and the daemon exits (sig 5, 8-22x per boot). Every
# one of those deaths was an anonymous SIGTRAP at 0x37af0, which is what made
# the M4 "dead XPC peer" so hard to name.
#
# There is exactly ONE branch into that failure block:
#
#     0x10003718c   tbz w20, #0x0, 0x100037a88   ; bit0 == 0 -> os_crash -> brk
#
# so nop'ing it lets startup continue. Verified on hardware: the daemon then
# stays up for the whole capture (0 exits, 0 traps) instead of respawning.
#
# Idempotent: if the nop is already there it says so and moves on.
MAD=/Volumes/root/usr/libexec/mobileactivationd
if [[ -f "$MAD" ]]; then
    python3 - "$MAD" <<'PY'
import sys
p = sys.argv[1]
d = bytearray(open(p, 'rb').read())
off = 0x3718c
tbz = bytes.fromhex('f4470036')   # tbz w20, #0x0, 0x100037a88
nop = bytes.fromhex('1f2003d5')
if d[off:off + 4] == nop:
    print("   mobileactivationd: migration branch already nop'd")
elif d[off:off + 4] == tbz:
    d[off:off + 4] = nop
    open(p, 'wb').write(d)
    print("   mobileactivationd: nop'd tbz at 0x3718c (migration failure non-fatal)")
else:
    sys.exit("   mobileactivationd: unexpected bytes at 0x3718c: %s -- refusing"
             % d[off:off + 4].hex())
PY
fi

sync
echo "== used =="
df -h /Volumes/root | tail -1

# --- staged M4 userland patches (opt-in) -----------------------------------
# The four steps above are the only reference tweaks this image has ever had.
# The rest of the reference's bring-up set lives in tools/mkop2root.py, which
# is the OnePlus 2 pipeline and has never run against this tree -- see
# tools/mkroot-patch.py for why it is ported in stages instead of wholesale.
#
# Off by default so an ordinary rebuild keeps reproducing the image that
# B159-B163 ran. Turn one stage on per boot:
#
#   M4_STAGES="activation" tools/mkroot-hfs.sh
#   M4_STAGES="activation logs" tools/mkroot-hfs.sh
#
# Byte guards and idempotency live in the python script, not here.
if [[ -n "${M4_STAGES:-}" ]]; then
    echo "== m4 stages: ${M4_STAGES} =="
    # shellcheck disable=SC2086  # deliberate word splitting: space-separated stages
    python3 "$HERE/mkroot-patch.py" /Volumes/root \
        $(for s in ${M4_STAGES}; do printf -- '--stage %s ' "$s"; done)
else
    echo "== m4 stages: none (set M4_STAGES to apply; see tools/mkroot-patch.py) =="
fi

sync

# --- HFS+ journaling --------------------------------------------------------
# The root is mounted READ-WRITE (emmcrw=1) and every test cycle ends with a
# hard reset at the op2_maxboot cap, which calls panic() with no sync() and no
# unmount. Without a journal there is nothing to replay, so each cycle leaves
# metadata damage behind; after a few boots the volume's catalog no longer
# matches its bitmap and the *phone's* fsck_hfs (hfs-407.200.4, stricter than
# macOS's hfs-753) reports "the volume root was found corrupt". launchd then
# fails the fsck-safe boot task and shuts the system down before SpringBoard
# runs. B94 died exactly this way.
#
# The kernel has the full Apple HFS+ driver, so replay works:
# _hfs_journal_replay / _hfs_early_journal_init / _do_journal_io are all
# linked in. This is what the OnePlus 2 port does in
# ~/Documents/ios-reference/tools/rootfs-journal.sh ("enabling HFS+
# journaling" -> diskutil enableJournal).
#
# Note the earlier comment here claimed the volume had to stay non-journaled
# because the root was mounted read-only. That was wrong on both counts: the
# cmdline sets emmcrw=1, and a journaled volume mounts read-write fine.
echo "== enabling HFS+ journaling =="
diskutil enableJournal /Volumes/root
diskutil info /Volumes/root | grep -i -E "journal|File System Personality" || true
sync

cleanup
trap - EXIT

echo "== done =="
ls -la "$IMG"
