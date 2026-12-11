import re, sys

text = open(sys.argv[1], "r", errors="replace").read()
lines = text.splitlines()

def hx(v):
    return "0x%08x" % v

def u(s):
    return int(s, 16)

# b587 M3 surface %u box %u phys 0x%llx landed %u changed %u/%u first 0x%08x
#      rows %u..%u cols %u..%u outside %u us %u lock %u waited %u
G = []
for ln in lines:
    m = re.search(r"b587 M3 surface (\d+) box (\d+) phys (0x[0-9a-f]+) "
                  r"landed (\d+) changed (\d+)/(\d+) first (0x[0-9a-f]+) "
                  r"rows (\d+)\.\.(\d+) cols (\d+)\.\.(\d+) outside (\d+) "
                  r"us (\d+) lock (\d+) waited (\d+)", ln)
    if m:
        G.append(dict(surf=int(m.group(1)), box=int(m.group(2)),
                      phys=u(m.group(3)), landed=int(m.group(4)),
                      changed=int(m.group(5)), total=int(m.group(6)),
                      first=u(m.group(7)), r0=int(m.group(8)), r1=int(m.group(9)),
                      c0=int(m.group(10)), c1=int(m.group(11)),
                      outside=int(m.group(12)), us=int(m.group(13)),
                      lock=int(m.group(14)), waited=int(m.group(15))))
FB = []
for ln in lines:
    m = re.search(r"b587 M3 draw into scanout surface (\d+) at vsync (\d+) "
                  r"-> (-?\d+) dword", ln)
    if m:
        FB.append(dict(surf=int(m.group(1)), vsync=int(m.group(2)),
                       wrote=int(m.group(3))))
# b588 M3 scanout nz %u -> %u of %u (delta %d), bbox x %u..%u y %u..%u
NZ = []
for ln in lines:
    m = re.search(r"b588 M3 scanout nz (\d+) -> (\d+) of (\d+) "
                  r"\(delta (-?\d+)\), bbox x (\d+)\.\.(\d+) y (\d+)\.\.(\d+)", ln)
    if m:
        NZ.append(dict(before=int(m.group(1)), after=int(m.group(2)),
                       total=int(m.group(3)), delta=int(m.group(4)),
                       x0=int(m.group(5)), x1=int(m.group(6)),
                       y0=int(m.group(7)), y1=int(m.group(8))))
PANEL = []
for ln in lines:
    m = re.search(r"no swap for (\d+) s -- scan shows (\d+), was (\d+) "
                  r"\(nz~(\d+)\)", ln)
    if m:
        PANEL.append(dict(secs=int(m.group(1)), scan=int(m.group(2)),
                          was=int(m.group(3)), nz=int(m.group(4))))
# Every control draw's `changed` -- the instrument's own integrity check.
CTL = []
for ln in lines:
    m = re.search(r"control into the driver's own page 0x[0-9a-f]+: fences "
                  r"(\d+)/4 changed (\d+)/(\d+)", ln)
    if m:
        CTL.append(dict(landed=int(m.group(1)), changed=int(m.group(2)),
                        total=int(m.group(3))))

print()
print("    --- (0) is this capture an INSTRUMENT at all? ---")
# A b588 boot is the only one that prints the lock line and the nz pair.
lockline = [ln for ln in lines if "b588 DRAW LOCK" in ln]
if not lockline:
    print("      NO b588 DRAW LOCK LINE. This capture is not a b588 boot --")
    print("      b587 and earlier have no such line. Refusing: nothing in a")
    print("      capture without the lock can be attributed to the lock.")
    sys.exit(1)
for ln in lockline[:2]:
    print("      %s" % ln.strip()[:110])
unlocked = [ln for ln in lines if "b588 drawSurface(" in ln and "WITHOUT" in ln]
if unlocked:
    print("      ** %d drawSurface() call(s) were REFUSED for arriving without"
          % len(unlocked))
    print("         the lock:")
    for ln in unlocked[:3]:
        print("         %s" % ln.strip()[:110])
    print("      That is the guard working -- and it is also a caller this build")
    print("      did not convert. b588's whole claim is that NO draw runs")
    print("      unserialised, so a boot where the guard fired is a boot where")
    print("      the claim is false, whatever else it measured.")
    print()
    print("    VERDICT  REFUSED -- A DRAW ARRIVED WITHOUT THE LOCK. The guard")
    print("             caught it, which is why this is a refusal and not a")
    print("             panic; the next build has to convert that caller.")
    sys.exit(1)
# THE RACE FINGERPRINT. In eight boots of captures before b587 every control
# draw reads 4096 (odd arm), 2048 (even arm, left half) or 0 (before the first
# draw). b587's first session read 256 exactly once -- two threads pre-filling
# and drawing the same 16 KB control page -- and that session panicked.
ALLOWED = {0, 2048, 4096}
bad = [c for c in CTL if c["changed"] not in ALLOWED]
if not CTL:
    print("      NO CONTROL DRAW PARSED. Every arm makes one, so a capture with")
    print("      none did not run the sweep. Refusing.")
    sys.exit(1)
print("      control draws: %d, readings %s"
      % (len(CTL), sorted({c["changed"] for c in CTL})))
if bad:
    print()
    print("      ** RACE FINGERPRINT: %d control draw(s) read a `changed` value"
          % len(bad))
    print("         outside %s -- %s." % (sorted(ALLOWED),
                                          sorted({c["changed"] for c in bad})))
    print("         Two threads were inside drawInto() at once: both pre-fill the")
    print("         same 16 KB control page, so one thread's pre-fill lands between")
    print("         the other's draw and its read-back. b587's first session read")
    print("         256 once and then panicked in _cache_lookup_path with two of")
    print("         arm 19's pixels where a namecache pointer belongs.")
    print()
    print("    VERDICT  REFUSED -- THE INSTRUMENT FAILED, so this boot cannot")
    print("             answer M3 whatever else it says. The lock did not hold.")
    sys.exit(1)

# The panic is matched by the SHAPE the kernel prints, not by the word: b588's
# own guard line contains "b587's panic came from exactly that", and a bare
# case-insensitive `PANIC` search counts it (this verdict did, on its first
# fixture run). b587's verdict had the opposite defect -- `"OP2 panic"` against
# a log that prints `OP2 PANIC` -- and reported 0 on a capture with one.
panics = [ln for ln in lines
          if re.search(r"OP2 PANIC:|panic\(cpu|Kernel data abort", ln)]
print()
print("    --- (A) the call, and the surface it named ---")
if not FB:
    print("      NO b587 M3 LINE PARSED. The framebuffer never asked for the")
    print("      draw, so this boot did not test M3. Refusing.")
    sys.exit(1)
for f in FB:
    print("      framebuffer: surface %u, at vsync %u, %d dword(s) changed"
          % (f["surf"], f["vsync"], f["wrote"]))
armed = [ln for ln in lines if "b587 M3 armed" in ln]
print("      armed: %s" % ("yes" if armed else "** NO -- the flag did not reach the boot **"))
if not armed:
    print("      The draw line exists but the arming line does not: not a coherent")
    print("      boot. Refusing.")
    sys.exit(1)

print()
print("    --- (B) what the GPU reports ---")
if not G:
    print("      NO GPU-SIDE LINE PARSED. drawSurface refused or the service was")
    print("      not up -- read from the REFUSED line, not from an absence.")
    for ln in [l for l in lines if "b587 M3" in l and "REFUSED" in l][:3]:
        print("      %s" % ln.strip()[:120])
    print()
    print("    VERDICT  THE DRAW DID NOT REACH THE GPU.")
    sys.exit(0)
for g in G:
    print("      surface %u  box %u  phys 0x%08x" % (g["surf"], g["box"], g["phys"]))
    print("      landed %u/4   changed %u/%u   first %s   outside %u   us %u"
          % (g["landed"], g["changed"], g["total"], hx(g["first"]),
             g["outside"], g["us"]))
    print("      rows %u..%u  cols %u..%u   lock %u   waited %u"
          % (g["r0"], g["r1"], g["c0"], g["c1"], g["lock"], g["waited"]))

print()
print("    --- (C) is the box in the surface the pipe reads? ---")
expect = ((G[0]["box"] + 7) // 8) * ((G[0]["box"] + 7) // 8)
if not NZ:
    print("      NO nz PAIR PARSED. b588 samples the scanout either side of the")
    print("      draw; without that pair this capture has no surface measurement")
    print("      at all and cannot answer M3. Refusing.")
    sys.exit(1)
for n in NZ:
    print("      scanout nz %u -> %u of %u  (delta %d, box contributes at most %d)"
          % (n["before"], n["after"], n["total"], n["delta"], expect))
    print("      bbox after x %u..%u y %u..%u" % (n["x0"], n["x1"], n["y0"], n["y1"]))
print("      the sampler strides 8 in x and y, so a %ux%u box at (0,0) is %d"
      % (G[0]["box"], G[0]["box"], expect))
print("      of the %u samples this surface has" % NZ[0]["total"])

print()
print("    --- (D) the panel readout, if this boot reached one ---")
if PANEL:
    for p in PANEL[-4:]:
        print("      %3u s  scan shows %u, was %u  nz~%u"
              % (p["secs"], p["scan"], p["was"], p["nz"]))
else:
    print("      none. The readout is gated on (count %% 600) == 0 && !flush and")
    print("      600 is a multiple of fFlushTicks, so it needs a CLEAN framebuffer;")
    print("      that is why no boot prints it while a client is drawing. The nz")
    print("      pair above is this boot's surface measurement instead.")

print()
print("    --- (E) health ---")
print("      abort()            %d" % sum(1 for ln in lines if "abort()" in ln))
print("      panic (any case)   %d" % len(panics))
print("      sessions           %d" % sum(1 for ln in lines if "##### SESSION" in ln))
print()

nz = NZ[0]
if panics:
    print("    VERDICT  PANIC. %d panic line(s) in this capture, so whatever the"
          % len(panics))
    print("             numbers below say, this boot did not finish. The first is:")
    print("             %s" % panics[0].strip()[:110])
    print("             A boot that dies is a boot whose measurement is incomplete,")
    print("             and the draw is the only thing this build added.")
    sys.exit(1)
if G[0]["changed"] == 0:
    print("    VERDICT  THE DRAW WROTE NOTHING (`changed` 0) -- the b514 failure:")
    print("             the surface was addressed and no fragment landed in it.")
    sys.exit(0)
if G[0]["landed"] != 4:
    print("    VERDICT  THE DRAW DID NOT RETIRE (%u/4 fences). Nothing about the"
          % G[0]["landed"])
    print("             box is measurable; the pipe never finished the stream.")
    sys.exit(0)
if nz["delta"] > 0:
    print("    VERDICT  THE BOX IS IN THE SURFACE THE PIPE READS.")
    print("             %d dword(s) changed at phys 0x%08x (rows %u..%u, cols"
          % (G[0]["changed"], G[0]["phys"], G[0]["r0"], G[0]["r1"]))
    print("             %u..%u), first dword %s, and the same surface's sampled"
          % (G[0]["c0"], G[0]["c1"], hx(G[0]["first"])))
    print("             content rose %u -> %u -- %d of the %d samples the box can"
          % (nz["before"], nz["after"], nz["delta"], expect))
    print("             reach. The draw, the surface id and the pipe's buffer are")
    print("             the same object; M3's memory half is met with the lock held")
    print("             (waited %u)." % G[0]["waited"])
    if PANEL:
        print("             The panel readout exists this boot: nz~%d." % PANEL[-1]["nz"])
    else:
        print("             The panel itself is still unmeasured -- the readout needs")
        print("             a clean framebuffer. That is the next boot's question, and")
        print("             it is a DISPLAY question, not a draw one.")
else:
    print("    VERDICT  THE BOX IS NOT IN THE SAMPLED SURFACE.")
    print("             `changed` says %d dword(s) were written at phys 0x%08x, and"
          % (G[0]["changed"], G[0]["phys"]))
    print("             the sampled content of that same surface did not move")
    print("             (%u -> %u). A draw that wrote and a sample that cannot see"
          % (nz["before"], nz["after"]))
    print("             it are two different surfaces or two different readers --")
    print("             that contradiction is the finding, not the delta.")
print()
