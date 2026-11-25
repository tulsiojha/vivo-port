#!/usr/bin/env python3
"""Peek inside an iOS dyld shared cache without extracting anything.

    tools/dsc-peek.py <cache> <path-substring> [--methods] [--syms] [--segs]

Why not extract: reconstructing a Mach-O from the cache means rewriting every
LC_SEGMENT_64 fileoff and every linkedit dataoff, and getting one wrong makes
otool lie. Everything needed to describe a driver's ABI -- its segments, its
ObjC class and method names, its local symbols -- is addressable in place, so
this reads it in place and prints it.

Layout references: dyld_cache_header (magic "dyld_v1"), dyld_cache_mapping_info
(32 bytes), dyld_cache_image_text_info (32 bytes), dyld_cache_local_symbols_info
(24 bytes) and dyld_cache_local_symbols_entry (12 bytes).
"""
import struct
import sys

MAGIC_PREFIX = b"dyld_v1"


class Cache:
    def __init__(self, path):
        self.f = open(path, "rb")
        self.path = path
        hdr = self.f.read(0x200)
        if not hdr.startswith(MAGIC_PREFIX):
            raise SystemExit("not a dyld shared cache: %r" % hdr[:16])
        self.mapping_off, self.mapping_cnt = struct.unpack_from("<II", hdr, 0x10)
        # imagesText (preferred, has loadAddress) then the older image list.
        self.imgtext_off, self.imgtext_cnt = struct.unpack_from("<QQ", hdr, 0x88)
        self.imgold_off, self.imgold_cnt = struct.unpack_from("<II", hdr, 0x18)
        self.localsym_off, self.localsym_size = struct.unpack_from("<QQ", hdr, 0x48)
        self.uuid = hdr[0x58:0x68].hex()
        self.mappings = []
        for i in range(self.mapping_cnt):
            base = self.mapping_off + i * 32
            self.f.seek(base)
            addr, size, foff, maxp, initp = struct.unpack("<QQQII", self.f.read(32))
            self.mappings.append((addr, size, foff))

    def read_at(self, vm, n):
        """Read n bytes at cache virtual address vm."""
        for addr, size, foff in self.mappings:
            if addr <= vm < addr + size:
                if vm + n > addr + size:
                    n = addr + size - vm
                self.f.seek(foff + (vm - addr))
                return self.f.read(n)
        raise SystemExit("vm 0x%x is not in any mapping" % vm)

    def vm_to_foff(self, vm):
        for addr, size, foff in self.mappings:
            if addr <= vm < addr + size:
                return foff + (vm - addr)
        raise SystemExit("vm 0x%x is not in any mapping" % vm)

    def images(self):
        if self.imgtext_cnt:
            for i in range(self.imgtext_cnt):
                self.f.seek(self.imgtext_off + i * 32)
                raw = self.f.read(32)
                loadaddr, textsize, pathoff = struct.unpack_from("<QII", raw, 16)
                self.f.seek(pathoff)
                p = self.f.read(4096).split(b"\0", 1)[0].decode("utf-8", "replace")
                yield p, loadaddr, textsize
        else:
            for i in range(self.imgold_cnt):
                self.f.seek(self.imgold_off + i * 32)
                raw = self.f.read(32)
                addr, _mt, _ino, pathoff = struct.unpack("<QQQI", raw[:28])
                self.f.seek(pathoff)
                p = self.f.read(4096).split(b"\0", 1)[0].decode("utf-8", "replace")
                yield p, addr, 0


def segments(cache, loadaddr):
    """Return [(segname, vmaddr, vmsize, fileoff, filesize, [(sect, addr, size)])]."""
    hdr = cache.read_at(loadaddr, 32)
    magic, _cpu, _sub, _ft, ncmds, sizeofcmds = struct.unpack_from("<IiiIII", hdr, 0)
    if magic != 0xFEEDFACF:
        raise SystemExit("bad Mach-O magic 0x%x at 0x%x" % (magic, loadaddr))
    off = loadaddr + 32
    end = off + sizeofcmds
    out = []
    while off < end:
        cmd, cmdsize = struct.unpack("<II", cache.read_at(off, 8))
        if cmd == 0x19:  # LC_SEGMENT_64
            raw = cache.read_at(off, cmdsize)
            segname = raw[8:24].split(b"\0", 1)[0].decode()
            vmaddr, vmsize, fileoff, filesize = struct.unpack_from("<QQQQ", raw, 24)
            nsects = struct.unpack_from("<I", raw, 64)[0]
            sects = []
            for s in range(nsects):
                so = 72 + s * 80
                sname = raw[so:so + 16].split(b"\0", 1)[0].decode()
                saddr, ssize = struct.unpack_from("<QQ", raw, so + 32)
                sects.append((sname, saddr, ssize))
            out.append((segname, vmaddr, vmsize, fileoff, filesize, sects))
        off += cmdsize
    return out


def cstrings(cache, addr, size, minlen=2):
    data = cache.read_at(addr, size)
    for s in data.split(b"\0"):
        if len(s) >= minlen:
            try:
                yield s.decode("utf-8")
            except UnicodeDecodeError:
                continue


def local_symbols(cache, dylib_foff):
    """Names from the cache's local-symbol table for the image at dylib_foff."""
    if not cache.localsym_size:
        return []
    cache.f.seek(cache.localsym_off)
    info = cache.f.read(24)
    nlist_off, nlist_cnt, str_off, str_size, ent_off, ent_cnt = struct.unpack("<IIIIII", info)
    base = cache.localsym_off
    names = []
    for i in range(ent_cnt):
        cache.f.seek(base + ent_off + i * 12)
        doff, start, cnt = struct.unpack("<III", cache.f.read(12))
        if doff != dylib_foff:
            continue
        strtab = (lambda: (cache.f.seek(base + str_off), cache.f.read(str_size))[1])()
        for j in range(cnt):
            cache.f.seek(base + nlist_off + (start + j) * 12)
            n = cache.f.read(12)
            strx = struct.unpack_from("<I", n, 0)[0]
            if strx == 0 or strx >= len(strtab):
                continue
            names.append(strtab[strx:].split(b"\0", 1)[0].decode("utf-8", "replace"))
    return names


def main():
    if len(sys.argv) < 3:
        raise SystemExit(__doc__)
    cache = Cache(sys.argv[1])
    needle = sys.argv[2]
    want_methods = "--methods" in sys.argv
    want_syms = "--syms" in sys.argv
    want_segs = "--segs" in sys.argv
    want_cstrings = "--cstrings" in sys.argv
    print("cache uuid %s  mappings=%d  images=%d"
          % (cache.uuid, cache.mapping_cnt, cache.imgtext_cnt or cache.imgold_cnt))

    hit = None
    for path, loadaddr, textsize in cache.images():
        if needle in path:
            hit = (path, loadaddr, textsize)
            break
    if hit is None:
        raise SystemExit("no image path containing %r" % needle)
    path, loadaddr, textsize = hit
    print("image   %s" % path)
    print("load   0x%x  textsize 0x%x  cache foff 0x%x"
          % (loadaddr, textsize, cache.vm_to_foff(loadaddr)))

    segs = segments(cache, loadaddr)
    if want_segs or not (want_methods or want_syms):
        print("\nsegments:")
        for segname, vmaddr, vmsize, fileoff, filesize, sects in segs:
            print("  %-16s vm 0x%09x size 0x%07x fileoff 0x%07x filesize 0x%07x"
                  % (segname, vmaddr, vmsize, fileoff, filesize))
            for sname, saddr, ssize in sects:
                print("      %-18s 0x%09x 0x%06x" % (sname, saddr, ssize))

    for segname, vmaddr, vmsize, fileoff, filesize, sects in segs:
        for sname, saddr, ssize in sects:
            if want_cstrings and sname in ("__cstring", "__oslogstring"):
                names = sorted(set(cstrings(cache, saddr, ssize, 4)))
                print("\n%s: %d strings" % (sname, len(names)))
                for n in names:
                    print("  %s" % n)
            if want_methods and sname in ("__objc_methname", "__objc_classname"):
                names = sorted(set(cstrings(cache, saddr, ssize, 3)))
                print("\n%s: %d strings" % (sname, len(names)))
                for n in names:
                    print("  %s" % n)

    if want_syms:
        syms = sorted(set(local_symbols(cache, cache.vm_to_foff(loadaddr))))
        print("\nlocal symbols: %d" % len(syms))
        for s in syms:
            print("  %s" % s)


if __name__ == "__main__":
    main()
