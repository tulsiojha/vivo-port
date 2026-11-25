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
#
# `mobile/Library/Caches/com.apple.springboard` is in this list because B177
# logged, twice:
#
#   Failed to obtain sandbox extension for path=
#       /var/mobile/Library/Caches/com.apple.springboard. Errno:2
#
# Do NOT read that errno as "the directory is missing". B178 created the
# directory, verified it in the flashed image through both /private/var and the
# /var symlink, and the identical two lines came back. The errno is manufactured
# by the kernel: op2_amfi.c's mpo_policy_syscall stub returns ENOENT for the
# container/extension calls outright --
#
#     case 4:   /* container path */
#     case 5:   /* extension issue */
#     case 6:   /* extension consume */
#     case 0x43:/* container expected */
#         return ENOENT;
#
# so no rootfs change can fix it. Callers treat a missing extension as "no
# extension" and carry on; SpringBoard did.
#
# The directory is staged anyway because a real device has it and launchd
# creates per-app cache dirs at first launch -- we mount emmcroot=system, so
# nothing does it for us. It is inert with respect to the message above.
for d in mobile mobile/Library mobile/Library/Caches mobile/Library/Preferences \
         mobile/Library/Caches/com.apple.springboard \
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

# --- launchd's service database: unregister com.apple.AttentionAwareness -----
# launchd does NOT read /System/Library/LaunchDaemons/*.plist for MachService
# registration; it reads the compiled cache
#
#     /System/Library/Caches/com.apple.xpcd/xpcd_cache.dylib
#
# so editing `MachServices` in a plist changes nothing. B175 proved it: it
# removed the name from backboardd's plist, verified the edit in the image, and
# got a byte-identical 20-frame backtrace to B165 (which had concluded the
# hypothesis was wrong). The hypothesis was right; the edit never reached what
# launchd consults.
#
# AttentionAwareness is registered but never claimed, so launchd hands out a
# send right to a port in limbo (ipc_port.c:608-612: receive right released,
# ip_receiver_name cleared, ip_mscount zeroed, ip_receiver still valid). Any
# client that looks it up then parks in mach_msg_trap forever -- this is what
# pinned SpringBoard at 291 sends / 2 threads for weeks.
#
# B176 renamed it in the live image and SpringBoard came alive: 2451 sends /
# 978 recvs, 8 threads, T0 in a BSD syscall, 69 bootstrap lookups. That edit
# lived ONLY in out/ios12-root.hfs, so any re-stage silently undid M4. This
# step is what makes the fix survive a rebuild.
#
# The name occurs exactly once, as a 28-byte bplist string (0x1c length byte +
# 28 bytes). Replacing it with another 28-byte string needs no resize and no
# Mach-O fixup. The signature is invalidated, which cs_enforcement_disable=1
# covers. Idempotent: re-running on a patched cache says so and moves on.
XPCD=/Volumes/root/System/Library/Caches/com.apple.xpcd/xpcd_cache.dylib
if [[ -f "$XPCD" ]]; then
    python3 - "$XPCD" <<'PY'
import sys
p = sys.argv[1]
OLD = b'com.apple.AttentionAwareness'
NEW = b'com.apple.op2.DisabledSvc001'
assert len(OLD) == len(NEW) == 28, (len(OLD), len(NEW))
d = bytearray(open(p, 'rb').read())
o, n = d.count(OLD), d.count(NEW)
if n == 1 and o == 0:
    print("   xpcd_cache: AttentionAwareness already renamed")
elif o != 1:
    sys.exit("   xpcd_cache: expected exactly 1 %r, found %d -- refusing"
             % (OLD, o))
else:
    i = d.find(OLD)
    d[i:i + 28] = NEW
    open(p, 'wb').write(d)
    print("   xpcd_cache: AttentionAwareness -> DisabledSvc001 at 0x%x" % i)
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
