#!/usr/bin/env python3
"""Attribute user PCs in an OP2 TASK dump to dyld-cache images.

The dyld shared cache is mapped at a per-boot randomised slide, so a raw pc in
the log is useless until you subtract it.  We recover the slide without a
reference address: every user pc must land inside the cache (or in the app's
own __TEXT, which we ignore), and the slide is 16 KiB aligned, so the set of
slides consistent with *all* sampled pcs is an intersection of intervals.

Usage:
    dsc_attr.py <log> [--slide HEX] [--pid N] [--sym]

Prints one line per dumped thread:
    pid comm Tn  pc=image+0xoff  lr=image+0xoff
"""
import re
import struct
import sys
import os

CACHE = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                     '..', 'out', 'ios12-root', 'System', 'Library',
                     'Caches', 'com.apple.dyld',
                     'dyld_shared_cache_arm64')
PAGE = 0x4000


def load_images(cache):
    f = open(cache, 'rb')
    hdr = f.read(0x100)
    img_off, img_cnt = struct.unpack_from('<II', hdr, 0x18)
    imgs = []
    for i in range(img_cnt):
        f.seek(img_off + i * 32)
        e = f.read(32)
        va = struct.unpack_from('<Q', e, 0)[0]
        poff = struct.unpack_from('<I', e, 24)[0]
        f.seek(poff)
        path = f.read(256).split(b'\0')[0].decode('utf8', 'replace')
        imgs.append((va, path))
    f.close()
    imgs.sort()
    return imgs


TASK_RE = re.compile(
    r'OP2 TASK: pid=(\d+) (\S+) n=(\d+) T(\d+) '
    r'pc=(0x[0-9a-f]+) lr=(0x[0-9a-f]+)')


def parse(log):
    out = []
    for line in open(log, 'r', errors='replace'):
        m = TASK_RE.search(line)
        if m:
            out.append((int(m.group(1)), m.group(2), int(m.group(3)),
                        int(m.group(4)), int(m.group(5), 16),
                        int(m.group(6), 16)))
    return out


# mach_msg_trap() is the one address we can predict exactly: every idle daemon
# in the system sits on it, so it dominates the sample, and its unslid VA is
# stable in this cache (libsystem_kernel + 0x180f4).
MACH_MSG_TRAP_UNSLID = 0x180a580f4


def _score(slide, rows, imgs):
    base, top = imgs[0][0], imgs[-1][0] + 0x4000000
    hits = 0
    for _, _, _, _, pc, lr in rows:
        for a in (pc, lr):
            u = a - slide
            if base <= u < top:
                hits += 1
    return hits


def find_slide(rows, imgs):
    """Recover the per-boot cache slide by anchoring on mach_msg_trap.

    Every pc that ends in the same low bits as mach_msg_trap is a candidate
    anchor; the true slide is the one that makes the *whole* sample land in
    the cache, so we score candidates and take the best.
    """
    cands = set()
    for _, _, _, _, pc, lr in rows:
        for a in (pc, lr):
            if (a & 0xfff) == (MACH_MSG_TRAP_UNSLID & 0xfff):
                s = a - MACH_MSG_TRAP_UNSLID
                if s >= 0 and s % PAGE == 0:
                    cands.add(s)
    if not cands:
        return None
    best = max(cands, key=lambda s: _score(s, rows, imgs))
    return best


def attr(a, imgs, slide):
    if slide is None:
        return '?'
    u = a - slide
    lo, hi = 0, len(imgs) - 1
    while lo <= hi:
        mid = (lo + hi) // 2
        if imgs[mid][0] <= u:
            lo = mid + 1
        else:
            hi = mid - 1
    if hi < 0:
        return 'below-cache'
    va, path = imgs[hi]
    if u - va > 0x4000000:
        return 'past-cache'
    return '%s+0x%x' % (os.path.basename(path), u - va)


def main():
    args = sys.argv[1:]
    if not args:
        print(__doc__)
        return 1
    log = args[0]
    only_pid = None
    if '--pid' in args:
        only_pid = int(args[args.index('--pid') + 1])
    imgs = load_images(CACHE)
    rows = parse(log)
    if not rows:
        print('no OP2 TASK lines in', log)
        return 1
    slide = None
    if '--slide' in args:
        slide = int(args[args.index('--slide') + 1], 16)
    else:
        slide = find_slide(rows, imgs)
    print('pcs=%d  cache_base=0x%x  slide=%s' %
          (len(rows), imgs[0][0], hex(slide) if slide else 'UNRESOLVED'))
    if slide is None:
        return 1
    seen = set()
    for pid, comm, n, tn, pc, lr in rows:
        if only_pid is not None and pid != only_pid:
            continue
        key = (pid, comm, tn, pc, lr)
        if key in seen:
            continue
        seen.add(key)
        print('%5d %-26s T%-2d n=%-2d pc=%-34s lr=%s' %
              (pid, comm, tn, n, attr(pc, imgs, slide),
               attr(lr, imgs, slide)))
    return 0


if __name__ == '__main__':
    sys.exit(main())
