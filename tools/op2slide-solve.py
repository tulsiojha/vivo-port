#!/usr/bin/env python3
"""Solve the dyld-cache slide from a set of runtime PCs, then symbolicate.

    tools/op2slide-solve.py <cache> <pc> [<pc> ...]

Why this exists: op2task-sym.py and op2sym.py both need the slide, which they
read from an "OP2 SHARED_REGION: slide=0x..." log line. Some builds do not emit
that line, and then every PC in the dump is unusable -- which is exactly when
you most want them.

The trick: the slide is uniform, so *every* runtime PC must land inside some
cache image. Given several PCs from one boot, almost no slide satisfies all of
them at once. We brute-force page-aligned candidates and keep the ones that put
every PC inside a mapped image, then report image+offset for each.

A single PC is not enough to pin a slide (hundreds of candidates survive), so
pass as many as you have -- the thread dumps give you a dozen for free.
"""
import struct
import sys

MAGIC = 0x646c7964  # 'dyld'


def parse(cache):
    """Return [(load_address, basename)] sorted by address.

    images[] entries are 32 bytes: vmaddr at +0, path file-offset at +24.
    (imagesText is empty in this cache generation -- do not use it.)
    """
    f = open(cache, "rb")
    hdr = f.read(0x20)
    magic = struct.unpack_from("<I", hdr, 0)[0]
    if magic != MAGIC:
        sys.exit("not a dyld shared cache (magic 0x%08x)" % magic)

    img_off, img_cnt = struct.unpack_from("<II", hdr, 0x18)

    f.seek(img_off)
    raw = f.read(img_cnt * 32)
    out = []
    for i in range(img_cnt):
        addr = struct.unpack_from("<Q", raw, i * 32)[0]
        path_off = struct.unpack_from("<I", raw, i * 32 + 24)[0]
        f.seek(path_off)
        path = f.read(300).split(b"\0")[0].decode("utf-8", "replace")
        out.append((addr, path.split("/")[-1] or path))

    out.sort()
    return out


def image_for(images, addrs, va):
    i = __import__("bisect").bisect_right(addrs, va) - 1
    if i < 0:
        return None
    return images[i]


def main():
    if len(sys.argv) < 3:
        sys.exit(__doc__)
    cache = sys.argv[1]
    pcs = [int(x, 16) for x in sys.argv[2:]]

    images = parse(cache)
    addrs = [a for a, _ in images]
    lo = addrs[0]
    hi = addrs[-1]

    # Candidate slides: make the lowest PC land at/after the first image base.
    # Step by 0x1000 (page) -- the slide is always page-aligned.
    base = min(pcs)
    cands = []
    start = base - hi
    start -= start % 0x1000
    end = base - lo
    for s in range(start, end + 0x1000, 0x1000):
        if s < 0:
            continue
        ok = True
        for pc in pcs:
            va = pc - s
            if va < lo or va > hi:
                ok = False
                break
            img = image_for(images, addrs, va)
            if img is None:
                ok = False
                break
        if ok:
            cands.append(s)

    if not cands:
        sys.exit("no slide satisfies all %d PCs" % len(pcs))

    if len(cands) > 1:
        print("warning: %d candidate slides survive; pass more PCs to pin it"
              % len(cands))
        print("         candidates: %s" % ", ".join("0x%x" % c for c in cands[:8]))

    slide = cands[0]
    print("slide = 0x%x  (%d candidate%s)"
          % (slide, len(cands), "" if len(cands) == 1 else "s"))
    print()
    for pc in pcs:
        va = pc - slide
        img = image_for(images, addrs, va)
        name = img[1]
        off = va - img[0]
        print("  0x%016x  ->  %-58s + 0x%x" % (pc, name, off))


if __name__ == "__main__":
    main()
