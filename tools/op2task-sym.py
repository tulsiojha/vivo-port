#!/usr/bin/env python3
"""Symbolicate an OP2 TASKDUMP against the dyld shared cache.

    tools/op2task-sym.py out/m4-bNN.log [--cache PATH] [--only NAME] [--all]

Why this exists: a task dump tells you every user thread's pc, but a bare
address is useless -- 0x19e69adac could be anything. Resolving it names the
dylib and offset, which is usually enough to say what the thread is waiting
for.

THE SLIDE IS RANDOMIZED EVERY BOOT. Resolving a log with a slide taken from a
different boot produces confident, completely wrong answers (three unrelated
PCs all "mapped into PhotosUICore" that way). This reads the slide from the
log's own "OP2 SHARED_REGION: slide=0x..." line and refuses to run without it.

Thread states are the TH_* flags from osfmk/kern/thread.h:
    0x01 TH_WAIT    blocked, and waiting is the reason it is not running
    0x02 TH_SUSP    suspended
    0x04 TH_RUN     runnable or running
    0x08 TH_UNINT   waiting, but not interruptibly
    0x10 TH_TERMINATE
    0x20 TH_TERMINATE2
    0x40 TH_WAIT_REPORT  the wait uses the sched_call (NOT an abort)
    0x80 TH_IDLE
"""
import bisect
import re
import sys

DEFAULT_CACHE = ("/Volumes/PeaceUpdate16H81.N56N66OS/System/Library/Caches/"
                 "com.apple.dyld/dyld_shared_cache_arm64")

TH = [(0x01, "WAIT"), (0x02, "SUSP"), (0x04, "RUN"), (0x08, "UNINT"),
      (0x10, "TERM"), (0x20, "TERM2"), (0x40, "WAIT_REPORT"), (0x80, "IDLE")]

TASK_RE = re.compile(
    r"OP2 TASK: pid=(\d+) (\S+) n=(\d+) T(\d+) "
    r"pc=0x([0-9a-fA-F]+) lr=0x([0-9a-fA-F]+) x16=(\S+) .*?"
    r"why=(\S+) st=(\S+)")

# User backtraces and the task's own dyld image list (B164). The image list
# matters because SpringBoard is a standalone executable, not a cache member:
# without its per-boot load address, every frame inside SpringBoard resolves to
# nothing. dyld places images contiguously, so each image's extent runs to the
# next image's base.
IMG_RE = re.compile(r"OP2 IMG: T(\d+) +\d+ 0x([0-9a-fA-F]+) (\S+)")
UBT_RE = re.compile(r"OP2 UBT: T(\d+) 0x([0-9a-fA-F]+)")
USTK_RE = re.compile(
    r"OP2 USTK: T(\d+) pc=0x([0-9a-fA-F]+) lr=0x([0-9a-fA-F]+) "
    r"fp=0x([0-9a-fA-F]+) sp=0x([0-9a-fA-F]+)")


def flags_str(v):
    try:
        v = int(v, 16) if isinstance(v, str) else v
    except ValueError:
        return str(v)
    names = [n for b, n in TH if v & b]
    return "|".join(names) if names else hex(v)


def load_images(f):
    """Image table: (load address, path file offset), sorted by address."""
    hdr = f.read(32)
    _, _, img_off, img_cnt = int.from_bytes(hdr[16:20], "little"), \
        int.from_bytes(hdr[20:24], "little"), \
        int.from_bytes(hdr[24:28], "little"), \
        int.from_bytes(hdr[28:32], "little")
    f.seek(img_off)
    raw = f.read(img_cnt * 32)
    imgs = []
    for i in range(img_cnt):
        addr = int.from_bytes(raw[i * 32:i * 32 + 8], "little")
        poff = int.from_bytes(raw[i * 32 + 24:i * 32 + 28], "little")
        imgs.append((addr, poff))
    return sorted(imgs)


class Resolver:
    def __init__(self, cache, slide):
        self.f = open(cache, "rb")
        self.slide = slide
        self.imgs = load_images(self.f)
        self.addrs = [a for a, _ in self.imgs]
        self._name = {}

    def name(self, idx):
        if idx not in self._name:
            base, poff = self.imgs[idx]
            self.f.seek(poff)
            path = self.f.read(300).split(b"\0")[0].decode(errors="replace")
            self._name[idx] = (path.split("/")[-1] or path, base)
        return self._name[idx]

    def resolve(self, pc):
        static = pc - self.slide
        j = bisect.bisect_right(self.addrs, static) - 1
        if j < 0:
            return "?", 0
        nm, base = self.name(j)
        return nm, static - base


def load_task_images(text):
    """{thread index: [(load address, name)]} from OP2 IMG lines."""
    imgs = {}
    for t, base, name in IMG_RE.findall(text):
        imgs.setdefault(int(t), []).append((int(base, 16), name))
    for t in imgs:
        imgs[t].sort()
    return imgs


def resolve_in_task(imgs, addr):
    """Resolve an address against a task's own image list.

    The bound matters: a bare "nearest preceding base" answer is confidently
    wrong for any address below the first image or past the last one (a
    synthetic frame at 0x20813f5a0 resolved to "SpringBoard + 0x10413f5a0").
    Beyond 256 MiB from the base, decline and let the cache resolver try.
    """
    if not imgs:
        return None
    bases = [b for b, _ in imgs]
    j = bisect.bisect_right(bases, addr) - 1
    if j < 0:
        return None
    base, name = imgs[j]
    if addr - base > (256 << 20):
        return None
    return name, addr - base


def main():
    args = sys.argv[1:]
    cache = DEFAULT_CACHE
    only = None
    show_all = False
    if "--cache" in args:
        i = args.index("--cache")
        cache = args[i + 1]
        del args[i:i + 2]
    if "--only" in args:
        i = args.index("--only")
        only = args[i + 1].lower()
        del args[i:i + 2]
    if "--all" in args:
        show_all = True
        args.remove("--all")
    if not args:
        sys.exit(__doc__)
    log = args[0]

    text = open(log, "r", errors="replace").read()

    m = re.search(r"OP2 SHARED_REGION: slide=0x([0-9a-fA-F]+)", text)
    if not m:
        sys.exit("no 'OP2 SHARED_REGION: slide=' line in %s -- the ring "
                 "probably wrapped past it. Cannot symbolicate without the "
                 "per-boot slide." % log)
    slide = int(m.group(1), 16)
    print("slide 0x%x from %s" % (slide, log))

    tasks = TASK_RE.findall(text)
    ubt = {}
    for t, a in UBT_RE.findall(text):
        ubt.setdefault(int(t), []).append(int(a, 16))
    if not tasks and not ubt:
        sys.exit("no OP2 TASK or OP2 UBT lines found")

    res = Resolver(cache, slide)
    print("%-5s %-24s %-3s %-16s %s" % ("pid", "process", "T", "state", "pc -> symbol"))
    print("-" * 100)
    seen = {}
    for pid, name, _n, tn, pc, lr, x16, why, st in tasks:
        if only and only not in name.lower():
            continue
        # A thread waiting in a syscall is blocked; only show non-RUN threads
        # unless --all, because a running thread's pc is just where it happened
        # to be sampled.
        stv = int(st, 16) if st.startswith("0x") else int(st)
        if not show_all and (stv & 0x04) and not (stv & 0x01):
            continue
        nm, off = res.resolve(int(pc, 16))
        key = (name, nm, off)
        seen[key] = seen.get(key, 0) + 1
        print("%-5s %-24s %-3s %-16s %s + 0x%x" %
              (pid, name[:24], "T" + tn, flags_str(stv), nm, off))

    print("-" * 100)
    print("grouped:")
    for (name, nm, off), cnt in sorted(seen.items(), key=lambda kv: -kv[1]):
        print("  %3dx  %-24s %s + 0x%x" % (cnt, name[:24], nm, off))

    if ubt:
        timgs = load_task_images(text)
        heads = {int(t): (pc, lr, fp, sp)
                 for t, pc, lr, fp, sp in USTK_RE.findall(text)}
        print()
        print("user backtraces (frame 0 = pc at sample time, 1..n = callers):")
        for t in sorted(ubt):
            h = heads.get(t)
            print("  thread T%d  (%d images known)" % (t, len(timgs.get(t, []))))
            if h:
                print("    pc=0x%s lr=0x%s fp=0x%s sp=0x%s" % h)
            for i, a in enumerate(ubt[t]):
                hit = resolve_in_task(timgs.get(t), a)
                if hit:
                    nm, off = hit
                    where = "task image"
                else:
                    nm, off = res.resolve(a)
                    where = "cache"
                print("    #%-2d 0x%x  %-34s + 0x%-8x (%s)" %
                      (i, a, nm, off, where))


if __name__ == "__main__":
    main()
