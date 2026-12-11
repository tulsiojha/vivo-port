import re, sys

text = open(sys.argv[1], "r", errors="replace").read()
lines = text.splitlines()

def hx(v):
    return "0x%08x" % v

def u(s):
    return int(s, 16)

# b587 M3 surface %u box %u phys 0x%llx landed %u changed %u/%u first 0x%08x
#      rows %u..%u cols %u..%u outside %u us %u
G = []
for ln in lines:
    m = re.search(r"b587 M3 surface (\d+) box (\d+) phys (0x[0-9a-f]+) "
                  r"landed (\d+) changed (\d+)/(\d+) first (0x[0-9a-f]+) "
                  r"rows (\d+)\.\.(\d+) cols (\d+)\.\.(\d+) outside (\d+) "
                  r"us (\d+)", ln)
    if m:
        G.append(dict(surf=int(m.group(1)), box=int(m.group(2)),
                      phys=u(m.group(3)), landed=int(m.group(4)),
                      changed=int(m.group(5)), total=int(m.group(6)),
                      first=u(m.group(7)), r0=int(m.group(8)), r1=int(m.group(9)),
                      c0=int(m.group(10)), c1=int(m.group(11)),
                      outside=int(m.group(12)), us=int(m.group(13))))
# The framebuffer's own line, which says the call was made and what it returned.
FB = []
for ln in lines:
    m = re.search(r"b587 M3 draw into scanout surface (\d+) at vsync (\d+) "
                  r"-> (-?\d+) dword", ln)
    if m:
        FB.append(dict(surf=int(m.group(1)), vsync=int(m.group(2)),
                       wrote=int(m.group(3))))
# The panel readout: `scan shows %u, was %u (nz~%u)`.
PANEL = []
for ln in lines:
    m = re.search(r"no swap for (\d+) s -- scan shows (\d+), was (\d+) "
                  r"\(nz~(\d+)\)", ln)
    if m:
        PANEL.append(dict(secs=int(m.group(1)), scan=int(m.group(2)),
                          was=int(m.group(3)), nz=int(m.group(4))))

print()
print("    --- (A) the call, and the surface it named ---")
if not FB:
    print("      NO b587 M3 LINE PARSED. This capture did not draw into the")
    print("      scanout, so it is not this boot's log -- b586 and earlier have")
    print("      no such line at all. Refusing rather than reading a blank panel")
    print("      as a failed draw.")
    sys.exit(1)
for f in FB:
    print("      framebuffer: surface %u, at vsync %u, %d dword(s) changed"
          % (f["surf"], f["vsync"], f["wrote"]))
armed = [ln for ln in lines if "b587 M3 armed" in ln]
print("      armed: %s" % ("yes" if armed else "** NO -- the flag did not reach the boot **"))
if not armed:
    print("      The draw line exists but the arming line does not, which means")
    print("      this log is not a coherent b587 boot. Refusing.")
    sys.exit(1)

print()
print("    --- (B) what the GPU reports ---")
if not G:
    print("      NO GPU-SIDE LINE PARSED. The framebuffer asked for a draw and")
    print("      the GPU driver did not return one -- so drawSurface refused or")
    print("      the service was not up. That is a real result and it is read")
    print("      from the REFUSED line below, not from an absence.")
    ref = [ln for ln in lines if "b587 M3" in ln and "REFUSED" in ln]
    for ln in ref[:3]:
        print("      %s" % ln.strip()[:120])
    print()
    print("    VERDICT  THE DRAW DID NOT REACH THE GPU. Nothing below is")
    print("             measurable until drawSurface accepts the surface id.")
    sys.exit(0)
for g in G:
    print("      surface %u  box %u  phys 0x%08x" % (g["surf"], g["box"], g["phys"]))
    print("      landed %u/4   changed %u/%u dword(s)   first %s"
          % (g["landed"], g["changed"], g["total"], hx(g["first"])))
    print("      rows %u..%u  cols %u..%u  outside %u  us %u"
          % (g["r0"], g["r1"], g["c0"], g["c1"], g["outside"], g["us"]))

print()
print("    --- (C) did the PANEL change? ---")
if not PANEL:
    print("      NO PANEL READOUT PARSED. The panel_nz line is the only thing")
    print("      that can say whether the draw reached the screen, and without")
    print("      it this capture cannot answer M3. Refusing.")
    sys.exit(1)
after = [p for p in PANEL if p["secs"] >= FB[0]["vsync"] / 15]
before = [p for p in PANEL if p["secs"] < FB[0]["vsync"] / 15]
nb = max([p["nz"] for p in before], default=0)
na = max([p["nz"] for p in after], default=0)
print("      readouts: %d before the draw, %d after" % (len(before), len(after)))
print("      nz before (max): %d        nz after (max): %d" % (nb, na))
print("      the box is %u px, so a draw that reached the panel adds about that"
      % (G[0]["box"] * G[0]["box"]))
if after:
    print("      first readout after the draw: %s" % after[0])

print()
wrote = G[0]["changed"]
jump = na - nb
if wrote == 0:
    print("    VERDICT  THE DRAW WROTE NOTHING. `changed` is 0, so the surface")
    print("             was addressed and no fragment landed in it. This is the")
    print("             b514 failure -- a colour that is right for reasons other")
    print("             than a write -- and it is reported before the panel is")
    print("             looked at, because the panel cannot be right if nothing")
    print("             was written.")
elif jump >= (G[0]["box"] * G[0]["box"]) // 2:
    print("    VERDICT  THE GPU'S OUTPUT REACHES THE PANEL.")
    print("             %d dword(s) changed in the scanout surface and the panel"
          % wrote)
    print("             readout rose %d -> %d, which is the box. M3's test is met:"
          % (nb, na))
    print("             a draw this driver made is visible on the screen.")
elif jump > 0:
    print("    VERDICT  PARTLY: the draw landed and the panel moved, but by %d"
          % jump)
    print("             against a box of %d px. The surface and the panel are"
          % (G[0]["box"] * G[0]["box"]))
    print("             related but not identical -- the pipe may be scaling, or")
    print("             reading a different region. The next step is the scaler,")
    print("             not the draw.")
else:
    print("    VERDICT  THE DRAW LANDED AND THE PANEL DID NOT CHANGE.")
    print("             %d dword(s) changed in surface %u and nz stayed %d -> %d."
          % (wrote, G[0]["surf"], nb, na))
    print("             So the memory the GPU wrote is not what the pipe scans")
    print("             out. That is a DISPLAY question, not a GPU one: either the")
    print("             pipe's address differs from the surface's, or the readout")
    print("             samples a different buffer. It names the next boot exactly.")
print()
print("    --- (D) health ---")
print("      abort()      %d" % sum(1 for ln in lines if "abort()" in ln))
print("      OP2 panic    %d" % sum(1 for ln in lines if "OP2 panic" in ln))
print("      sessions     %d" % sum(1 for ln in lines if "##### SESSION" in ln))
print()
