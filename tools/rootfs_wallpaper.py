#!/usr/bin/env python3
"""Seed a wallpaper into ~/Library/SpringBoard on a mounted iOS rootfs.

Usage:
  sudo tools/rootfs_wallpaper.py /Volumes/root
  tools/rootfs_wallpaper.py /Volumes/root --dry-run
  tools/rootfs_wallpaper.py /Volumes/root --source /path/to/other.jpg

Why this exists
---------------
tools/mkop2root.py already contained tweak_wallpaper(), written to do exactly
this, and it NEVER RAN. Its source path was
/Library/Wallpaper/iPhone/500.WWDC2018-414w-736h@3x~iphone.jpg, /Library was
never staged into the rootfs, and the guard

    if os.path.exists(wp_src):
        ...

has no else. So the step reported success having copied nothing, and left
behind the one thing it did do: the empty ~/Library/SpringBoard directory that
b477 found on the device. A path reachable only from an event that never fires
has never run, and a guard with no else cannot tell you it did not fire.

This is the SECOND of the two wallpaper mechanisms:

  1. SBFWallpaperDefaultConfigurationSet -- the system default. Reads
     /Library/Wallpaper/DefaultWallpapers.plist, falls back to the size-derived
     name `default-%@` (i.e. default-414w-736h@3x.jpg for this panel). Needs
     only the assets restored, no per-user state. b477 tests this one first.

  2. SBFWallpaperConfigurationManager -- what a user "sets" a wallpaper
     through. Reads ~/Library/SpringBoard/{Home,Lock}Background.jpg plus the
     options plists. This script seeds that.

It deliberately does NOT write the .cpbitmap caches. Those are rendered caches
SpringBoard can regenerate from the JPEG; mkop2root.py's hand-built one
(2592x2592 BGRA + a 28-byte trailer) has never executed once, and an untested
format placed in front of the code that would otherwise just work is a way to
turn "no wallpaper" into "corrupt wallpaper".
"""

import argparse
import os
import plistlib
import shutil
import sys

MOBILE_UID = 501
MOBILE_GID = 501

# The stills are named <n>.<name>-<W>w-<H>h@<S>x~iphone.jpg. 414w-736h@3x is
# 1242x2208 -- this port's panel exactly (OP2PlatformExpert reports iPhone7,1).
DEFAULT_STILL = '500.WWDC2018-414w-736h@3x~iphone.jpg'
DEFAULT_THUMB = '500.WWDC2018.thumbnail-414w-736h@3x~iphone.jpg'

# Every variant SpringBoard may look for. Portrait/Landscape are separate files
# on iOS 12; the phone never rotates here but a missing variant is a load
# failure, not a fallback.
JPEG_TARGETS = [
    'HomeBackground.jpg',
    'LockBackground.jpg',
    'HomeBackgroundPortrait.jpg',
    'HomeBackgroundLandscape.jpg',
]
THUMB_TARGETS = [
    'HomeBackgroundThumbnail.jpg',
    'LockBackgroundThumbnail.jpg',
]

# Mirrors mkop2root.py's dictionary so the two mechanisms describe the same
# image if both are ever present.
OPTIONS = {
    'wallpaperScale': 1.0,
    'parallaxFactor': 0.0,
    'zoomScale': 1.0,
    'cropRect': '{{0, 0}, {1242, 2208}}',
    'portrait': True,
    'supportsCropping': True,
    'hasVideo': False,
    'stillTimeInVideo': 0.0,
    'name': 'WWDC2018',
}


def own(path, mode):
    try:
        os.chown(path, MOBILE_UID, MOBILE_GID)
    except (PermissionError, OSError):
        # A noowners mount cannot change ownership. The file still ends up
        # readable by mobile if it is owned by the mounting user, which is
        # uid 501 on the target volume -- so say so rather than fail.
        pass
    os.chmod(path, mode)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('root', help='mountpoint of the iOS rootfs image')
    ap.add_argument('--source', help='override the still to copy')
    ap.add_argument('--dry-run', action='store_true')
    args = ap.parse_args()

    root = args.root
    sb_dir = os.path.join(root, 'private/var/mobile/Library/SpringBoard')
    wp_dir = os.path.join(root, 'Library/Wallpaper/iPhone')

    src = args.source or os.path.join(wp_dir, DEFAULT_STILL)
    thumb = os.path.join(wp_dir, DEFAULT_THUMB)

    if not os.path.isdir(root):
        sys.exit('no such mountpoint: %s' % root)
    # The guard that mkop2root.py did not have.
    if not os.path.exists(src):
        sys.exit('missing source still: %s\n'
                 '  /Library/Wallpaper is not in this image -- restore it first\n'
                 '  (b477 did: 39 MB from the 12.5.7 rootfs, default-414w-736h@3x.jpg\n'
                 '   -> 500.WWDC2018-414w-736h@3x~iphone.jpg).' % src)

    print('source  %s (%d bytes)' % (src, os.path.getsize(src)))
    if not os.path.exists(thumb):
        print('thumb   MISSING (%s) -- the .jpg variants will still be written' % thumb)
    if args.dry_run:
        print('dry run: would write %d files into %s' %
              (len(JPEG_TARGETS) + len(THUMB_TARGETS) + 2, sb_dir))
        return 0

    os.makedirs(sb_dir, exist_ok=True)
    own(sb_dir, 0o755)

    for name in JPEG_TARGETS:
        dst = os.path.join(sb_dir, name)
        shutil.copyfile(src, dst)
        own(dst, 0o644)
        print('  jpg   %-32s %d bytes' % (name, os.path.getsize(dst)))

    if os.path.exists(thumb):
        for name in THUMB_TARGETS:
            dst = os.path.join(sb_dir, name)
            shutil.copyfile(thumb, dst)
            own(dst, 0o644)
            print('  thumb %-32s %d bytes' % (name, os.path.getsize(dst)))

    for name in ['HomeWallpaperOptions.plist', 'LockWallpaperOptions.plist']:
        dst = os.path.join(sb_dir, name)
        with open(dst, 'wb') as f:
            plistlib.dump(OPTIONS, f, fmt=plistlib.FMT_BINARY)
        own(dst, 0o644)
        print('  plist %-32s %d bytes' % (name, os.path.getsize(dst)))

    print('\n%s now holds:' % sb_dir)
    for name in sorted(os.listdir(sb_dir)):
        p = os.path.join(sb_dir, name)
        print('  %-34s %10d' % (name, os.path.getsize(p)))
    return 0


if __name__ == '__main__':
    sys.exit(main())
