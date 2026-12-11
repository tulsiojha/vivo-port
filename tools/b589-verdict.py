import re, sys

text = open(sys.argv[1], "r", errors="replace").read()
lines = text.splitlines()

def hx(v):
    return "0x%08x" % v

def u(s):
    return int(s, 16)

# b587 M3 surface %u box %u phys 0x%llx landed %u changed %u/%u first 0x%08x
#      rows .. cols .. outside %u us %u lock %u waited %u band %ux%u
G = []
for ln in lines:
    m = re.search(r"b587 M3 surface (\d+) box (\d+) phys (0x[0-9a-f]+) "
                  r"landed (\d+) changed (\d+)/(\d+) first (0x[0-9a-f]+) "
                  r"rows (\d+)\.\.(\d+) cols (\d+)\.\.(\d+) outside (\d+) "
                  r"us (\d+) lock (\d+) waited (\d+) band (\d+)x(\d+)", ln)
    if m:
        G.append(dict(surf=int(m.group(1)), box=int(m.group(2)),
                      phys=u(m.group(3)), landed=int(m.group(4)),
                      changed=int(m.group(5)), total=int(m.group(6)),
                      first=u(m.group(7)), r0=int(m.group(8)), r1=int(m.group(9)),
                      c0=int(m.group(10)), c1=int(m.group(11)),
                      outside=int(m.group(12)), us=int(m.group(13)),
                      lock=int(m.group(14)), waited=int(m.group(15)),
                      bw=int(m.group(16)), bh=int(m.group(17))))
# The framebuffer's own two lines.
CALL, SRC = [], []
for i, ln in enumerate(lines):
    m = re.search(r"b589 M3 band into the COMPOSITOR's surface (\d+) at "
                  r"vsync (\d+) -> (-?\d+) dword", ln)
    if m:
        CALL.append(dict(idx=i, surf=int(m.group(1)), vsync=int(m.group(2)),
                         wrote=int(m.group(3))))
    m = re.search(r"b589 M3 source nz (\d+) -> (\d+) of (\d+) \(delta (-?\d+)\) "
                  r"on surface (\d+)", ln)
    if m:
        SRC.append(dict(before=int(m.group(1)), after=int(m.group(2)),
                        total=int(m.group(3)), delta=int(m.group(4)),
                        surf=int(m.group(5))))
CTL = []
for ln in lines:
    m = re.search(r"control into the driver's own page 0x[0-9a-f]+: fences "
                  r"(\d+)/4 changed (\d+)/(\d+)", ln)
    if m:
        CTL.append(int(m.group(2)))
# What the compositor reports, in log order, so before/after the band is a split.
COPY = []   # (idx, dst_nz, dst_total)
for i, ln in enumerate(lines):
    m = re.search(r"OP2 FB: copy \d+x\d+ -> \d+x\d+ stride \d+ dst_nz=(\d+)/(\d+)", ln)
    if m:
        COPY.append((i, int(m.group(1)), int(m.group(2))))
TL = []     # (idx, panel_nz, surface_nz)
for i, ln in enumerate(lines):
    m = re.search(r"OP2 FB TL min1: .*?panel_nz=(\d+)/\d+ surface_nz=(\d+)/\d+", ln)
    if m:
        TL.append((i, int(m.group(1)), int(m.group(2))))
panics = [ln for ln in lines
          if re.search(r"OP2 PANIC:|panic\(cpu|Kernel data abort", ln)]

print()
print("    --- (0) is this capture an INSTRUMENT at all? ---")
if not CALL:
    print("      NO b589 BAND LINE. This is not a b589 boot -- b588 and")
    print("      earlier print `b588 M3 scanout nz`, not this. Refusing.")
    sys.exit(1)
for c in CALL:
    print("      band: surface %u at vsync %u, %d dword(s)"
          % (c["surf"], c["vsync"], c["wrote"]))
unlocked = [ln for ln in lines if "b588 drawSurface(" in ln and "WITHOUT" in ln]
if unlocked:
    print("      ** %d drawSurface() call(s) arrived WITHOUT the lock. That is"
          % len(unlocked))
    print("         the guard working and a caller this build did not convert.")
    print()
    print("    VERDICT  REFUSED -- A DRAW ARRIVED WITHOUT THE LOCK.")
    sys.exit(1)
ALLOWED = {0, 2048, 4096}
bad = [c for c in CTL if c not in ALLOWED]
if not CTL:
    print("      NO CONTROL DRAW PARSED -- the sweep did not run. Refusing.")
    sys.exit(1)
print("      control draws: %d, readings %s" % (len(CTL), sorted(set(CTL))))
if bad:
    print()
    print("      ** RACE FINGERPRINT: %s. Two threads were inside drawInto() at"
          % sorted(set(bad)))
    print("         once; b587's session with this reading panicked in the namecache.")
    print()
    print("    VERDICT  REFUSED -- THE INSTRUMENT FAILED.")
    sys.exit(1)

print()
print("    --- (A) the band, and the surface it named ---")
if not G:
    print("      NO GPU-SIDE LINE PARSED -- drawSurface refused or the service")
    print("      was not up. Read from the REFUSED line, not from an absence.")
    for ln in [l for l in lines if "b587 M3" in l and "REFUSED" in l][:3]:
        print("      %s" % ln.strip()[:120])
    print()
    print("    VERDICT  THE DRAW DID NOT REACH THE GPU.")
    sys.exit(0)
g = G[0]
print("      surface %u  phys 0x%08x  band %ux%u  (measurement window %u box)"
      % (g["surf"], g["phys"], g["bw"], g["bh"], g["box"]))
print("      landed %u/4  changed %u/%u  first %s  outside %u  us %u  "
      "lock %u  waited %u"
      % (g["landed"], g["changed"], g["total"], hx(g["first"]),
         g["outside"], g["us"], g["lock"], g["waited"]))
print("      rows %u..%u  cols %u..%u" % (g["r0"], g["r1"], g["c0"], g["c1"]))

print()
print("    --- (B) is the band in the COMPOSITOR's surface? ---")
expect = (g["bw"] // 8) * (g["bh"] // 8)
if not SRC:
    print("      NO b589 SOURCE nz PAIR. Without it this capture has no surface")
    print("      measurement and cannot answer M3. Refusing.")
    sys.exit(1)
s = SRC[0]
print("      source surface %u  nz %u -> %u of %u  (delta %d)"
      % (s["surf"], s["before"], s["after"], s["total"], s["delta"]))
print("      a %ux%u band is %d of those %u samples on the 8-pixel grid"
      % (g["bw"], g["bh"], expect, s["total"]))

print()
print("    --- (C) does the COPY carry it to the panel? ---")
idx = CALL[0]["idx"]
copy_before = [c for c in COPY if c[0] < idx]
copy_after = [c for c in COPY if c[0] > idx]
tl_before = [t for t in TL if t[0] < idx]
tl_after = [t for t in TL if t[0] > idx]
print("      copy lines: %d before the band, %d after"
      % (len(copy_before), len(copy_after)))
if not copy_before:
    print("      ** NO COPY BEFORE THE BAND. Without a baseline the only number")
    print("         this capture could report is an absolute one, and 'dst_nz=1'")
    print("         would read as an improvement on nothing. The band is gated on")
    print("         `op2_fb_last_shown_id != 0`, so at least one present must")
    print("         already have happened -- if none did, the gate is wrong.")
    print()
    print("    VERDICT  REFUSED -- NO BASELINE PRESENT BEFORE THE DRAW.")
    sys.exit(1)
if copy_after:
    print("      dst_nz before (last): %d/%d      after (last): %d/%d"
          % (copy_before[-1][1] if copy_before else -1,
             copy_before[-1][2] if copy_before else -1,
             copy_after[-1][1], copy_after[-1][2]))
    print("      dst_nz after (max):  %d" % max(c[1] for c in copy_after))
else:
    print("      no copy after the band -- the compositor never presented again")
if tl_after:
    print("      panel_nz after (max): %d    surface_nz after (max): %d"
          % (max(t[1] for t in tl_after), max(t[2] for t in tl_after)))
else:
    print("      no TL line after the band")

print()
print("    --- (D) health ---")
print("      abort()            %d" % sum(1 for ln in lines if "abort() called" in ln))
print("      panic (any case)   %d" % len(panics))
print("      sessions           %d" % sum(1 for ln in lines if "##### SESSION" in ln))
print()

if panics:
    print("    VERDICT  PANIC -- %s" % panics[0].strip()[:90])
    print("             A boot that dies has an incomplete measurement.")
    sys.exit(1)
if g["landed"] != 4:
    print("    VERDICT  THE BAND DID NOT RETIRE (%u/4). The pipe never finished"
          % g["landed"])
    print("             the stream; nothing about the geometry is measurable.")
    sys.exit(0)
if g["bw"] == 0 or g["bh"] == 0:
    print("    VERDICT  NO BAND. `band 0x0` means the M3 draw fell back to the")
    print("             64x64 quad -- the compositor's surface was never found.")
    sys.exit(0)
if s["delta"] <= 0:
    print("    VERDICT  THE BAND IS NOT IN THE COMPOSITOR'S SURFACE.")
    print("             %d dword(s) changed at phys 0x%08x and the sampled"
          % (g["changed"], g["phys"]))
    print("             content of that same surface did not move (%u -> %u)."
          % (s["before"], s["after"]))
    print("             A draw that wrote and a sample that cannot see it are two")
    print("             different surfaces or two different readers.")
    sys.exit(0)
after_max = max([c[1] for c in copy_after], default=-1)
before_last = copy_before[-1][1] if copy_before else -1
if after_max > before_last:
    print("    VERDICT  THE PANEL CARRIES A GPU DRAW.")
    print("             The band is in the compositor's surface (%u -> %u samples,"
          % (s["before"], s["after"]))
    print("             +%d of the %d it can reach), and the copy's own destination"
          % (s["delta"], expect))
    print("             rose %d -> %d. M3 is met: a draw this driver made reaches"
          % (before_last, after_max))
    print("             the screen through the compositor, not around it.")
else:
    print("    VERDICT  THE BAND IS IN THE SOURCE AND THE COPY DOES NOT CARRY IT.")
    print("             Source nz %u -> %u (+%d) on surface %u, and the copy's"
          % (s["before"], s["after"], s["delta"], s["surf"]))
    print("             destination stayed at %d of %d samples across %d present(s)."
          % (after_max, copy_after[-1][2] if copy_after else -1, len(copy_after)))
    print("             That is the downsample, not the draw: 1242 -> 480 is 2.6:1")
    print("             and the band is %u rows of %u. Next boot measures dst_nz"
          % (g["bh"], g["bw"]))
    print("             against src_nz_at_copy per present, not once.")
print()
