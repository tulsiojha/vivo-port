#!/usr/bin/env python3
"""
tools/mkroot-patch.py - staged userland bring-up patches for out/ios12-root.

Why this exists
---------------
tools/mkop2root.py is the OnePlus 2 rootfs pipeline: it builds a
case-sensitive HFS+ image straight from the system DMG and applies the full
reference bring-up tweak set. It has never been run against this port's tree,
so out/ios12-root only carries the four things tools/mkroot-hfs.sh does
inline: the /private/var skeleton, cloudd disabled, the mobileactivationd nop,
and journaling.

The gap that leaves is the one docs/01-port-plan.md understates. The reference
patches SpringBoard so it does not take the setup / bricked / unactivated
branches, seeds the activation ark those branches read, and disables the
daemons that only exist to report crashes. None of that is in this image.

Rather than run the OP2 pipeline wholesale -- it also applies two
mobileactivationd patches this port has never validated (0x3609c and
0x20d438), and rewrites directories, staged apps, wallpaper and media library
in ways nobody has checked on this device -- the tweaks are ported here in
independently selectable stages, so that one boot changes one thing.

Stages
------
  activation  SpringBoard's three lockdown/setup branches, plus the activation
              ark and purplebuddy prefs those branches read.
  logs        SpringBoard's stdout/stderr -> /dev/console, with
              OS_ACTIVITY_DT_MODE and CFLOG_FORCE_STDERR. Diagnostic only:
              without it SpringBoard's NSLog goes to logd and the reference's
              |SpringBoard| checklist cannot be observed at all.
  services    /var/db/com.apple.xpc.launchd/disabled.plist (crash reporters,
              fairplayd.H2, analyticsd, mediaserverd, bluetoothd, ...).
  attention   drop com.apple.AttentionAwareness from backboardd's MachServices
              so SpringBoard's blocking bootstrap lookup fails fast instead of
              hanging. Derived from B164's backtrace; see stage_attention().

Usage
-----
  python3 tools/mkroot-patch.py <root> --stage activation [--stage logs] ...
  python3 tools/mkroot-patch.py <root> --stage all
  python3 tools/mkroot-patch.py <root> --stage activation --dry-run

<root> is a mounted volume or a staging tree. Every step is idempotent and
every binary patch is guarded on the exact stock bytes, so re-running is safe
and a mismatched build is refused loudly instead of silently mis-patched.

Ownership note: this runs as the invoking user, so files are created owned by
whatever uid the host user has (501 here, which is `mobile` on the device).
Files that should be root-owned are left world-readable instead, since root
can read anything; the alternative would be requiring sudo to build the image.
"""

import argparse
import os
import plistlib
import sys

BUILD = '16H81'
VERSION = '12.5.7'
MOBILE_UID = 501
MOBILE_GID = 501

SPRINGBOARD = 'System/Library/CoreServices/SpringBoard.app/SpringBoard'

# (offset, stock bytes, patched bytes, what it does)
SPRINGBOARD_PATCHES = [
    (0x2182c, '08530090019544f9', '00008052c0035fd6',
     '-[SBSetupManager isInSetupMode] -> return NO'),
    (0x2c587c, 'fd7bbfa9fd030091', '00008052c0035fd6',
     '-[SBLockdownManager brickedDevice] -> return NO'),
    (0x2c58a0, 'f44fbea9fd7b01a9', '40008052c0035fd6',
     '-[SBLockdownManager lockdownState] -> return 2 (Activated)'),
]

# The reference disables these because they either only report crashes, or
# abort on hardware this port does not have. fairplayd.H2 is here because it
# exits cleanly and is respawned ~19x per boot (B163), re-faulting its pages
# each time over 512-byte PIO reads.
DISABLED_JOBS = [
    'com.apple.fairplayd.H2',
    'com.apple.ReportCrash',
    'com.apple.ReportCrash.Jetsam',
    'com.apple.ReportCrash.SimulateCrash',
    'com.apple.CrashHousekeeping',
    'com.apple.spindump',
    'com.apple.DumpPanic',
    'com.apple.DumpBasebandCrash',
    'com.apple.OTACrashCopier',
    'com.apple.ProxiedCrashCopier.ProxyingDevice',
    'com.apple.crash_mover',
    'com.apple.crashreportcopymobile',
    'com.apple.analyticsd',
    'com.apple.aggregated',
    'com.apple.aggregated.addaily',
    'com.apple.bluetoothd',
    'com.apple.atc',
    'com.apple.mediaserverd',
]

ARK = {
    'ActivationState': 'Activated',
    '-ActivationState': 'Activated',
    'BrickState': False,
    '-BrickState': False,
    'BuildVersion': BUILD,
    '-BuildVersion': BUILD,
    'ProductVersion': VERSION,
    '-ProductVersion': VERSION,
    'DataMigrationCompleted': True,
    '-DataMigrationCompleted': True,
    'PreSydroDataMigrationCompleted': True,
    '-PreSydroDataMigrationCompleted': True,
    'LastActivated': 0,
    '-LastActivated': 0,
    'UniqueDeviceID': '0000000000000000000000000000000000000000',
    '-UniqueDeviceID': '0000000000000000000000000000000000000000',
}

PURPLEBUDDY = {
    'SetupDone': True,
    'SetupFinishedAllSteps': True,
    'SetupVersion': 11,
    'daemonizeNeedsToRun': False,
    'deviceSetup': True,
}

_LOG_ENV = {'OS_ACTIVITY_DT_MODE': 'YES', 'CFLOG_FORCE_STDERR': '1'}

_fail = []


def note(msg):
    print('   ' + msg)


def fail(msg):
    _fail.append(msg)
    print('   !! ' + msg, file=sys.stderr)


def ensure_dir(path, mode=0o755):
    if not os.path.isdir(path):
        os.makedirs(path, exist_ok=True)
        note('mkdir %s' % path)
    os.chmod(path, mode)


def write_plist(path, data, mode=0o600):
    """Write a binary plist, replacing whatever is there.

    Always rewritten rather than merged: these are whole-state files (an
    activation ark with a stale key is worse than none), and the reference
    writes them the same way.
    """
    ensure_dir(os.path.dirname(path))
    with open(path, 'wb') as f:
        plistlib.dump(data, f, fmt=plistlib.FMT_BINARY)
    os.chmod(path, mode)


def load_plist(path):
    with open(path, 'rb') as f:
        return plistlib.load(f)


# --- activation -------------------------------------------------------------

def stage_activation(root, dry):
    sb = os.path.join(root, SPRINGBOARD)
    if not os.path.exists(sb):
        fail('no SpringBoard at %s' % sb)
        return

    with open(sb, 'rb') as f:
        data = bytearray(f.read())

    changed = False
    for off, stock, patched, desc in SPRINGBOARD_PATCHES:
        cur = bytes(data[off:off + len(stock) // 2])
        if cur == bytes.fromhex(patched):
            note('SpringBoard 0x%x already patched (%s)' % (off, desc))
        elif cur == bytes.fromhex(stock):
            data[off:off + len(stock) // 2] = bytes.fromhex(patched)
            note('SpringBoard 0x%x %s: %s'
                 % (off, 'would patch' if dry else 'patched', desc))
            changed = True
        else:
            fail('SpringBoard 0x%x has unexpected bytes %s -- refusing'
                 % (off, cur.hex()))

    if changed and not dry:
        with open(sb, 'wb') as f:
            f.write(data)
        os.chmod(sb, 0o755)

    # The ark SBLockdownManager reads. Three locations because different
    # clients look in different places: lockdownd/liblockdown use
    # /var/root/Library/Lockdown, mobileactivationd uses
    # /var/mobile/Library/{internal,mad}.
    for rel in ('private/var/root/Library/Lockdown/data_ark.plist',
                'private/var/mobile/Library/internal/data_ark.plist',
                'private/var/mobile/Library/mad/data_ark.plist'):
        p = os.path.join(root, rel)
        if dry:
            note('would seed %s' % rel)
            continue
        write_plist(p, ARK)
        note('seeded %s' % rel)

    # A valid activation record, so lockdown_get_active_record() has something
    # to return rather than falling through to "no record".
    if not dry:
        write_plist(os.path.join(
            root, 'private/var/root/Library/Lockdown/activation_records/'
                  'activation_record.plist'),
            {'ActivationState': 'Activated',
             'UniqueDeviceID': '0000000000000000000000000000000000000000'})
        note('seeded activation_record.plist')

    # Buddy must agree the device is set up, or purplebuddy re-runs setup even
    # if SpringBoard has already decided to show the lock screen.
    for rel in ('private/var/mobile/Library/Preferences/'
                'com.apple.purplebuddy.plist',
                'private/var/root/Library/Preferences/'
                'com.apple.purplebuddy.plist'):
        p = os.path.join(root, rel)
        if dry:
            note('would seed %s' % rel)
            continue
        write_plist(p, PURPLEBUDDY)
        note('seeded %s' % rel)


# --- logs -------------------------------------------------------------------

def stage_logs(root, dry):
    p = os.path.join(root, 'System/Library/LaunchDaemons/'
                           'com.apple.SpringBoard.plist')
    if not os.path.exists(p):
        fail('no SpringBoard launchd plist at %s' % p)
        return

    data = load_plist(p)
    if (data.get('StandardOutPath') == '/dev/console' and
            data.get('StandardErrorPath') == '/dev/console' and
            data.get('EnvironmentVariables', {}).get('CFLOG_FORCE_STDERR')):
        note('SpringBoard already redirects to /dev/console')
        return
    if dry:
        note('would set StandardOutPath/StandardErrorPath + CFLOG_FORCE_STDERR')
        return
    data['StandardOutPath'] = '/dev/console'
    data['StandardErrorPath'] = '/dev/console'
    env = data.setdefault('EnvironmentVariables', {})
    env.update(_LOG_ENV)
    with open(p, 'wb') as f:
        plistlib.dump(data, f, fmt=plistlib.FMT_BINARY)
    os.chmod(p, 0o644)
    note('SpringBoard stdout/stderr -> /dev/console, %s'
         % ' '.join('%s=%s' % kv for kv in _LOG_ENV.items()))


# --- attention --------------------------------------------------------------

def stage_attention(root, dry):
    """Stop launchd queueing SpringBoard's AttentionAwareness lookup forever.

    SpringBoard is parked in

        bootstrap_look_up2("com.apple.AttentionAwareness")

    and B174 established the mechanism, not just the name:

    * the lookup is a genuine bootstrap request -- its destination port
      object is literally `task->itk_bootstrap` (the probe's `BOOT` flag),
      so the service name in the body is the lookup argument and not padding;
    * it is the fifth and last of the five lookups SpringBoard makes in a
      boot, and it shares reply port 3843 with the send it parks on;
    * the port launchd returns is in **limbo** -- `active=1 q=1/6 nm=0 sr=0
      ms=0`, i.e. ipc_port.c:608-612 has cleared the receiver name and the
      mscount because the receive right was released;
    * no process ever checks the name in (zero `OP2 BSTRAP` lines carry it
      from any pid other than SpringBoard's own lookup).

    So backboardd hosts the name -- it is in this very plist -- but never
    checks it in, and launchd keeps handing out a send right to a port with
    no receiver. SpringBoard's handshake lands in that queue and its reply
    never comes.

    A missing service is a *normal* condition that every client handles: the
    lookup returns BOOTSTRAP_UNKNOWN_SERVICE immediately and libxpc reports
    an unavailable connection. A registered-but-never-checked-in service is
    the one case that blocks, so removing the registration converts an
    infinite hang into the error path the client already has.

    This is a probe, not a fix: if SpringBoard then blocks on the next
    backboard.* name, the finding is that backboardd is not checking in at
    all, which is a different (and larger) problem. B165 tried exactly this
    and saw no change, but that boot could not show whether the lookup still
    happened -- no instrument existed. `OP2 BSSB` now reports SpringBoard's
    lookups directly, so the same edit is finally readable: the fifth entry
    should disappear, or the lookup should fail without parking.
    """
    name = 'com.apple.AttentionAwareness'
    p = os.path.join(root, 'System/Library/LaunchDaemons/'
                           'com.apple.backboardd.plist')
    if not os.path.exists(p):
        fail('no backboardd plist at %s' % p)
        return

    data = load_plist(p)
    ms = data.get('MachServices', {})
    if name not in ms:
        note('backboardd no longer registers %s' % name)
        return
    if dry:
        note('would remove %s from backboardd MachServices' % name)
        return
    del ms[name]
    with open(p, 'wb') as f:
        plistlib.dump(data, f, fmt=plistlib.FMT_BINARY)
    os.chmod(p, 0o644)
    note('removed %s from backboardd MachServices (%d names left)'
         % (name, len(ms)))


# --- services ---------------------------------------------------------------

def stage_services(root, dry):
    db = os.path.join(root, 'private/var/db/com.apple.xpc.launchd')
    p = os.path.join(db, 'disabled.plist')

    existing = {}
    if os.path.exists(p):
        try:
            existing = load_plist(p)
        except Exception:
            existing = {}
    if all(existing.get(k) is True for k in DISABLED_JOBS):
        note('disabled.plist already covers all %d jobs' % len(DISABLED_JOBS))
        return
    if dry:
        note('would write disabled.plist (%d jobs)' % len(DISABLED_JOBS))
        return

    ensure_dir(db)
    merged = dict(existing)
    merged.update({k: True for k in DISABLED_JOBS})
    write_plist(p, merged, 0o644)
    # launchd migrates the plist into its database once; this marker tells it
    # the migration is already done so it does not overwrite what we wrote.
    migrated = os.path.join(db, 'disabled.migrated')
    if not os.path.exists(migrated):
        open(migrated, 'w').close()
        os.chmod(migrated, 0o644)
    note('disabled.plist written: %d jobs' % len(DISABLED_JOBS))


STAGES = {
    'activation': stage_activation,
    'logs': stage_logs,
    'services': stage_services,
    'attention': stage_attention,
}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('root')
    ap.add_argument('--stage', action='append', required=True,
                    choices=list(STAGES) + ['all'])
    ap.add_argument('--dry-run', action='store_true')
    a = ap.parse_args()

    if not os.path.isdir(a.root):
        sys.exit('not a directory: %s' % a.root)

    stages = list(STAGES) if 'all' in a.stage else a.stage
    print('== mkroot-patch: %s ==' % ', '.join(stages))
    for s in stages:
        print(' [%s]' % s)
        STAGES[s](a.root, a.dry_run)

    if _fail:
        sys.exit('%d problem(s) -- image not patched cleanly' % len(_fail))
    print('== done ==')


if __name__ == '__main__':
    main()
