#!/usr/bin/env python3
"""
b590 -- WHAT THE BAND ACTUALLY WROTE, IN PIXELS.

WHERE b589 LEFT IT (docs/11 §7.123)

  The band reached the panel: `first 0xff78ffff`, `source nz 212 -> 308`, the
  copy's destination rose 1 -> 4, and the user saw a cyan P -- a square with a
  stem half its width below it. But the stem is narrow and the geometry asked
  for 1242 px, and every number in that capture fits MORE THAN ONE (width,
  height) pair:

      +96 samples = 4 sample columns x 32 rows   (32 px wide, 256 tall)
                  = 8 sample columns x 20 rows   (64 px wide, 160 tall)
                  = 12 x 16, 16 x 14, ...

  so "the rasteriser gives it a sixteenth of the width" was an inference, not
  a measurement. And there was a second, worse ambiguity in the same number:
  `+96` counts NON-ZERO samples, so a band that drew 1242 px of BLACK and a
  band that drew 32 px of cyan read identically.

WHAT b590 DOES ABOUT IT

  Nothing to the draw. The band's rows are filled with 0xffab12cd -- a value no
  program in this driver produces -- before the draw, and every pixel of the
  rectangle is classified after it:

      ours        the fragment colour (opaque cyan, R 0x60..0x90)
      zero        a black write
      other       a blend or a third writer; its value is printed
      untouched   the sentinel: the draw never reached that pixel

  The extent is the bbox of everything that is NOT the sentinel, so it does not
  depend on the colour at all.

THE THREE PREDICTIONS, WRITTEN BEFORE THE FLASH

  P1  clipped to 32 px, cyan           ours 8192, zero 0, untouched 309760,
                                       written x 0..31, changed 2048/4096
  P2  full width, cyan                 ours 317952, zero 0, untouched 0,
                                       written x 0..1241, changed 4096/4096
  P3  full width, black past 32        ours 8192, zero 309760, untouched 0,
                                       written x 0..1241, changed 4096/4096

  P1 is what b589's arithmetic and the user's eye both point at. P3 is the one
  b589 could not have excluded. P2 would mean b589's +96 was something else
  entirely and the width was never wrong.

  The panel is a fourth witness and this boot arms it: 1242 rows of the
  sentinel are copied down to 480, so P1 shows a full-width magenta band with a
  12-px cyan strip inside it, P2 shows an all-cyan band and no magenta at all,
  and P3 shows a black band with a cyan strip.

READ THIS VERDICT AS: refusals first (is the capture an instrument?), then the
extent, then the cross-checks against the GPU's own `changed` and the map.
"""

import re
import struct
import struct
import sys


def u(s):
    return int(s, 16) if s.startswith("0x") else int(s)


def fb(v):
    """
    The dword a float32 occupies, so a predicted constant can be COMPARED
    with the one the kernel printed rather than eyeballed.

    b566's rule: a predicted register word must be computed field by field,
    never typed. 1/1242 and 1/256 are both written by the kernel from the
    geometry it was given, so the prediction recomputes them from the same
    numbers the capture prints.
    """
    return struct.unpack("<I", struct.pack("<f", v))[0]


def is_ours(v):
    """
    The fragment colour, in the byte order this driver actually stores.

    b590's kernel predicate tested R in bits 0..7 and B in bits 16..23, i.e.
    it read the dword as RGBA. The fragments are BGRA in memory: byte 0 is B,
    byte 1 G, byte 2 R, byte 3 A (RULES, from b554: "0xffff0000 is RED, byte
    2"). So 0xff78ffff -- the colour the panel shows as cyan -- was counted as
    `other` and printed as `other first ff78ffff/8192`, which is the fragment
    colour to the byte.

    This is a LABEL, not a measurement: the extent, the untouched count and
    `changed` were all correct on that boot. The verdict relabels from the
    printed value rather than refusing, because the question the boot was
    asked -- how wide is the band -- is answered by the extent.
    """
    b = v & 0xff
    g = (v >> 8) & 0xff
    r = (v >> 16) & 0xff
    return (v >> 24) == 0xff and b >= 0xf0 and g >= 0xf0 and 0x60 <= r <= 0x90


def parse(text):
    lines = text.splitlines()
    d = dict(
        before=[], sent=[], after=[], written=[], nothing=[], other=[],
        rows=[], map=[], gpu=[], ctl=[], copy=[], tl=[], scissor=[],
        unlocked=[], panics=[], sessions=0, rep=[],
        decl=[], emit=[], page=[], plain=[],
    )
    for i, ln in enumerate(lines):
        m = re.search(r"OP2 FB: b590 before: surface (\d+) (\d+)x(\d+) bpr "
                      r"(\d+) nz (\d+)/(\d+) content x (\d+)\.\.(\d+) y "
                      r"(\d+)\.\.(\d+)", ln)
        if m:
            d["before"].append(dict(surf=u(m.group(1)), w=u(m.group(2)),
                                    h=u(m.group(3)), bpr=u(m.group(4)),
                                    nz=u(m.group(5)), tot=u(m.group(6)),
                                    cx0=u(m.group(7)), cx1=u(m.group(8)),
                                    cy0=u(m.group(9)), cy1=u(m.group(10))))
        m = re.search(r"OP2 FB: b590 sentinel (0x[0-9a-f]+) into rows 0\.\.(\d+) "
                      r"of (\d+) columns, bpr (\d+)", ln)
        if m:
            d["sent"].append(dict(val=u(m.group(1)), row1=u(m.group(2)),
                                  cols=u(m.group(3)), bpr=u(m.group(4))))
        m = re.search(r"OP2 FB: b590 after: nz (\d+)/(\d+) content x (\d+)\.\.(\d+) "
                      r"y (\d+)\.\.(\d+)", ln)
        if m:
            d["after"].append(dict(nz=u(m.group(1)), tot=u(m.group(2)),
                                   cx0=u(m.group(3)), cx1=u(m.group(4)),
                                   cy0=u(m.group(5)), cy1=u(m.group(6))))
        m = re.search(r"OP2 FB: b590 written x (\d+)\.\.(\d+) y (\d+)\.\.(\d+) "
                      r"\((\d+)x(\d+)\) -- ours (\d+) zero (\d+) other (\d+) "
                      r"untouched (\d+)", ln)
        if m:
            d["written"].append(dict(x0=u(m.group(1)), x1=u(m.group(2)),
                                     y0=u(m.group(3)), y1=u(m.group(4)),
                                     w=u(m.group(5)), h=u(m.group(6)),
                                     ours=u(m.group(7)), zero=u(m.group(8)),
                                     other=u(m.group(9)), sent=u(m.group(10))))
        m = re.search(r"OP2 FB: b590 written NOTHING in (\d+)x(\d+) -- all (\d+) "
                      r"px are still the sentinel", ln)
        if m:
            d["nothing"].append(dict(w=u(m.group(1)), h=u(m.group(2)),
                                     sent=u(m.group(3))))
        m = re.search(r"OP2 FB: b590 other first ([0-9a-f]{8})/(\d+) "
                      r"([0-9a-f]{8})/(\d+) ([0-9a-f]{8})/(\d+) "
                      r"([0-9a-f]{8})/(\d+)", ln)
        if m:
            d["other"].append([(m.group(1 + 2 * k), u(m.group(2 + 2 * k)))
                               for k in range(4)])
        m = re.search(r"OP2 FB: b590 row (\d+) x (\d+)\.\.(\d+) ours (\d+) "
                      r"zero (\d+)(?: other (\d+))? sent (\d+)", ln)
        if m:
            d["rows"].append(dict(r=u(m.group(1)), x0=u(m.group(2)),
                                  x1=u(m.group(3)), ours=u(m.group(4)),
                                  zero=u(m.group(5)),
                                  other=None if m.group(6) is None
                                  else u(m.group(6)),
                                  sent=u(m.group(7))))
        m = re.search(r"OP2 FB: b590 row (\d+) all sentinel", ln)
        if m:
            d["rows"].append(dict(r=u(m.group(1)), x0=None, x1=None, ours=0,
                                  zero=0, other=None, sent=None))
        m = re.search(r"OP2 FB: b590 map r(\d+)\|(.*)\|", ln)
        if m:
            d["map"].append((u(m.group(1)), m.group(2)))
        m = re.search(r"b587 M3 surface (\d+) box (\d+) phys (0x[0-9a-f]+) "
                      r"landed (\d+) changed (\d+)/(\d+) first (0x[0-9a-f]+) "
                      r"rows (\d+)\.\.(\d+) cols (\d+)\.\.(\d+) outside (\d+) "
                      r"us (\d+) lock (\d+) waited (\d+) band (\d+)x(\d+)", ln)
        if m:
            d["gpu"].append(dict(idx=i, surf=u(m.group(1)), box=u(m.group(2)),
                                 phys=u(m.group(3)), landed=u(m.group(4)),
                                 changed=u(m.group(5)), total=u(m.group(6)),
                                 first=u(m.group(7)), outside=u(m.group(12)),
                                 us=u(m.group(13)), lock=u(m.group(14)),
                                 waited=u(m.group(15)), bw=u(m.group(16)),
                                 bh=u(m.group(17))))
        m = re.search(r"control into the driver's own page 0x[0-9a-f]+: fences "
                      r"(\d+)/4 changed (\d+)/(\d+)", ln)
        if m:
            d["ctl"].append((i, u(m.group(2))))
        m = re.search(r"OP2 FB: copy \d+x\d+ -> \d+x\d+ stride \d+ dst_nz=(\d+)/(\d+)", ln)
        if m:
            d["copy"].append((i, u(m.group(1)), u(m.group(2))))
        m = re.search(r"OP2 FB TL min1: .*?panel_nz=(\d+)/\d+ surface_nz=(\d+)/\d+", ln)
        if m:
            d["tl"].append((i, u(m.group(1)), u(m.group(2))))
        m = re.search(r"b591 BAND SCISSOR x (\d+) w (\d+) h (\d+)", ln)
        if m:
            d["scissor"].append((u(m.group(1)), u(m.group(2)), u(m.group(3))))
        m = re.search(r"b592 rep (\d+) of (\d+) at vsync (\d+)", ln)
        if m:
            d["rep"].append((u(m.group(1)), u(m.group(2)), u(m.group(3))))
        # b593 -- what the submission DECLARED, and what the page held. Kept as
        # ordered groups so the table pairs a DECL with its own EMIT rather than
        # pairing by index across the capture (b578's shape of error).
        m = re.search(r"b593 DECL #(\d+) geom (\d+)x(\d+) pitch (\d+)", ln)
        if m:
            d["decl"].append(dict(n=u(m.group(1)), w=u(m.group(2)),
                                  h=u(m.group(3)), pitch=u(m.group(4))))
        m = re.search(r"b593 EMIT #(\d+) fbdim (0x[0-9a-f]+) scr (0x[0-9a-f]+) "
                      r"win (0x[0-9a-f]+) rbrc (0x[0-9a-f]+) buf (0x[0-9a-f]+)", ln)
        if m:
            d["emit"].append(dict(n=u(m.group(1)), fbdim=u(m.group(2)),
                                  scr=u(m.group(3)), win=u(m.group(4)),
                                  rbrc=u(m.group(5)), buf=u(m.group(6))))
        m = re.search(r"b593 PAGE #(\d+) phys (0x[0-9a-f]+) d0-5 "
                      r"([0-9a-f]{8}) ([0-9a-f]{8}) ([0-9a-f]{8}) "
                      r"([0-9a-f]{8}) ([0-9a-f]{8}) ([0-9a-f]{8})", ln)
        if m:
            d["page"].append(dict(n=u(m.group(1)), phys=m.group(2),
                                  d=[m.group(k) for k in range(3, 9)]))
        m = re.search(r"b594 BAND PLAIN geom (\d+)x(\d+) pitch (\d+)", ln)
        if m:
            d["plain"].append(dict(w=u(m.group(1)), h=u(m.group(2)),
                                   pitch=u(m.group(3))))
        if "b588 drawSurface(" in ln and "WITHOUT" in ln:
            d["unlocked"].append(ln)
        if re.search(r"OP2 PANIC:|panic\(cpu|Kernel data abort", ln):
            d["panics"].append(ln)
        if "##### SESSION" in ln:
            d["sessions"] += 1
    return d


def main():
    if len(sys.argv) < 2:
        print("usage: b590-verdict.py <capture.log>")
        return 2
    text = open(sys.argv[1], "r", errors="replace").read()
    d = parse(text)
    out = []
    w = out.append

    w("")
    w("    --- (0) is this capture an INSTRUMENT at all? ---")

    # The gate that has to come first: b589's capture has none of these lines
    # and must never be read as "the band drew nothing".
    if not d["sent"]:
        w("      NO b590 SENTINEL LINE. This is not a b590 boot -- b589 prints")
        w("      `b589 M3 band into the COMPOSITOR's surface`, not this, and its")
        w("      capture cannot answer the question this verdict asks. Refusing")
        w("      rather than reporting an absence as a measurement.")
        w("")
        w("    VERDICT  REFUSED -- NOT A b590 CAPTURE.")
        print("\n".join(out))
        return 1
    for s in d["sent"]:
        w("      sentinel 0x%08x over rows 0..%u of %u columns, bpr %u"
          % (s["val"], s["row1"], s["cols"], s["bpr"]))
    if any("sentinel NOT written" in ln for ln in text.splitlines()):
        w("")
        w("      ** the sentinel was REFUSED by its own bounds check. Every")
        w("         classification below would be against a value that is not in")
        w("         the surface, so 'untouched' would mean nothing.")
        w("")
        w("    VERDICT  REFUSED -- THE INSTRUMENT FAILED.")
        print("\n".join(out))
        return 1
    if any("probe NOT run" in ln for ln in text.splitlines()):
        w("")
        w("    VERDICT  REFUSED -- THE PROBE DID NOT RUN.")
        print("\n".join(out))
        return 1
    if d["unlocked"]:
        w("")
        w("      ** %d drawSurface() call(s) arrived WITHOUT the lock (b588)."
          % len(d["unlocked"]))
        w("")
        w("    VERDICT  REFUSED -- A DRAW ARRIVED WITHOUT THE LOCK.")
        print("\n".join(out))
        return 1
    ALLOWED = {0, 2048, 4096}
    bad = [c for _i, c in d["ctl"] if c not in ALLOWED]
    if not d["ctl"]:
        w("      NO CONTROL DRAW PARSED -- the sweep did not run. Refusing.")
        w("")
        w("    VERDICT  REFUSED -- THE INSTRUMENT FAILED.")
        print("\n".join(out))
        return 1
    w("      control draws: %d, readings %s" % (len(d["ctl"]),
                                                sorted({c for _i, c in d["ctl"]})))
    if bad:
        w("")
        w("      ** RACE FINGERPRINT: %s. Two threads were inside drawInto() at"
          % sorted(set(bad)))
        w("         once; b587's session with this reading died in the namecache.")
        w("")
        w("    VERDICT  REFUSED -- THE INSTRUMENT FAILED.")
        print("\n".join(out))
        return 1

    if d["scissor"]:
        for x, ww, hh in d["scissor"]:
            w("      b591 scissor override at the band: x %u w %u h %u" % (x, ww, hh))
            if x or ww or hh:
                w("      ** THE OVERRIDE IS NOT CLEAR. b591 clears")
                w("         gOP2C3ScissorW where the overlap test leaks it, so a")
                w("         non-zero value here means the fix did not take and any")
                w("         width below is still the leak, not the rasteriser.")
                w("")
                w("    VERDICT  REFUSED -- THE FIX DID NOT TAKE.")
                print("\n".join(out))
                return 1
            w("      the override is clear, so GRAS_SC_SCREEN_SCISSOR is the")
            w("      target's own %u x %u: this boot predicts x 0..%u."
              % (d["gpu"][0]["bw"] if d["gpu"] else 0,
                 d["gpu"][0]["bh"] if d["gpu"] else 0,
                 (d["gpu"][0]["bw"] - 1) if d["gpu"] else 0))

    w("")
    w("    --- (A) the surface, before and after ---")
    if d["before"]:
        b = d["before"][0]
        w("      surface %u  %ux%u  bpr %u" % (b["surf"], b["w"], b["h"], b["bpr"]))
        w("      before: nz %u/%u   content x %u..%u y %u..%u"
          % (b["nz"], b["tot"], b["cx0"], b["cx1"], b["cy0"], b["cy1"]))
        if b["cy1"] <= b["h"] // 16:
            w("      the client's own content sits in the TOP %u ROWS across the"
              % (b["cy1"] + 1))
            w("      whole width -- which is why `changed` alone could not be read")
            w("      as 'the draw wrote nothing' on b589.")
    if d["after"]:
        a = d["after"][0]
        w("      after:  nz %u/%u   content x %u..%u y %u..%u"
          % (a["nz"], a["tot"], a["cx0"], a["cx1"], a["cy0"], a["cy1"]))
        if d["before"]:
            w("      NOTE: nz AFTER is dominated by the sentinel, not by the draw")
            w("      (%u rows of it are non-zero by construction). It is printed"
              % (d["sent"][0]["row1"] + 1))
            w("      and NOT used as the band's measure -- that is what the probe")
            w("      below is for.")

    w("")
    w("    --- (A2) the reps: one measurement, several witnesses ---")
    if not d["rep"]:
        w("      NO REP LINE. This is a b590/b591 capture: ONE band draw, so")
        w("      nothing here separates a stable measurement from a lucky one --")
        w("      which is the shape both of those boots lost their result to.")
    else:
        w("      reps %s at vsync %s"
          % (",".join(str(n) for n, _, _ in d["rep"]),
             "/".join(str(t) for _, _, t in d["rep"])))
        # Pairing a rep with the k-th extent would misalign the moment one rep
        # printed NOTHING instead of an extent -- b578's shape of defect. So the
        # agreement test is over the SET of what was printed, and the counts are
        # checked separately rather than assumed equal.
        exts = set((x["x0"], x["x1"], x["y0"], x["y1"]) for x in d["written"])
        chg = set((g["changed"], g["total"]) for g in d["gpu"])
        for e in sorted(exts):
            w("      written x %u..%u y %u..%u" % e)
        for c in sorted(chg):
            w("      changed %u/%u" % c)
        if len(d["written"]) != len(d["rep"]) or len(d["gpu"]) != len(d["rep"]):
            w("")
            w("      ** BOOKKEEPING: %u rep line(s), %u extent line(s), %u GPU"
              % (len(d["rep"]), len(d["written"]), len(d["gpu"])))
            w("         line(s). A rep that printed NOTHING is a real outcome, but")
            w("         the reps are then not one population and the agreement")
            w("         below is not evidence.")
        elif not exts or not chg:
            w("      ** no extent/GPU line on any rep -- (B) below says which rep")
            w("         failed to print one. Agreement is not claimed.")
        elif len(exts) > 1 or len(chg) > 1:
            w("")
            w("    VERDICT  REFUSED -- THE REPS DISAGREE. The same draw, the same"
              )
            w("             stream, the same surface, %u times, and not twice the"
              % len(d["rep"]))
            w("             same answer. A single draw's extent cannot be read from")
            w("             a population that does not reproduce itself.")
            print("\n".join(out))
            return 1
        else:
            w("      %u/%u reps agree on BOTH the extent and `changed`: the band"
              % (len(d["written"]), len(d["rep"])))
            w("      is not a one-off, it is what this driver does every time.")

    w("")
    w("    --- (A3) ASKED FOR vs WRITTEN: the declaration, checked ---")
    # b595 -- (G) is retired with the DECL/EMIT layer, and this is what
    # replaces it. The two lines that survive carry the same two facts:
    # `band WxH` in the GPU line is what drawSurface was ASKED for (it is
    # gOP2M3BandW/H, read at the draw), and the probe's extent is what was
    # actually written. A clip is exactly those two disagreeing, which is
    # b592's signature: declared 1242, written 32.
    #
    # (C) cannot catch it and never could: (C) predicts `changed` from the
    # MEASURED extent, so a clipped draw agrees with itself. The declaration
    # is the only second opinion, which is why (G) had to exist and why its
    # replacement has to be this comparison rather than a stricter (C).
    #
    # Reported, not refused: a clipped draw is a TRUE measurement of a clipped
    # draw, and b592's P1 was a correct reading of one. What the refusal would
    # destroy is the ability to read the historical captures that established
    # the mechanism. A regression is still caught, by P2: it requires
    # b["w"] >= want, so a clipped band can never reach it.
    declw = sorted(set(g["bw"] for g in d["gpu"] if g["bw"] > 0))
    measw = sorted(set(x["x1"] - x["x0"] + 1 for x in d["written"]))
    if not declw or not measw:
        w("      one side is missing (%s declared, %s measured), so no comparison"
          % ("no" if not declw else "a", "no" if not measw else "a"))
        w("      is made -- an absent line is not agreement.")
    elif declw == measw:
        w("      drawSurface was asked for width %s and wrote width %s: the"
          % ("/".join(str(v) for v in declw),
             "/".join(str(v) for v in measw)))
        w("      declaration and the pixels agree, so nothing clipped this draw.")
    else:
        w("      CLIPPED: asked for width %s, wrote width %s."
          % ("/".join(str(v) for v in declw),
             "/".join(str(v) for v in measw)))
        w("      The draw did not get the geometry it declared. This is b592's")
        w("      signature exactly, and the reason (G) existed: a measurement of")
        w("      a clipped draw says nothing about the quad that was asked for.")
        w("      The verdict below still reports what was WRITTEN, which is true,")
        w("      and cannot reach P2, which requires the full declared width.")

    w("")
    w("    --- (B) WHAT THE DRAW WROTE, in pixels ---")
    if not d["gpu"]:
        w("      NO GPU-SIDE LINE. drawSurface refused or the service was not up;")
        w("      the reason is the line above it in the capture:")
        for ln in [l for l in text.splitlines() if "b587 M3" in l and
                   ("REFUSED" in l or "not up" in l)][:3]:
            w("      %s" % ln.strip()[:118])
        w("")
        w("    VERDICT  THE DRAW DID NOT REACH THE GPU.")
        print("\n".join(out))
        return 0
    g = d["gpu"][0]
    w("      surface %u  phys 0x%08x  band %ux%u  landed %u/4  changed %u/%u"
      % (g["surf"], g["phys"], g["bw"], g["bh"], g["landed"], g["changed"],
         g["total"]))
    w("      first 0x%08x  outside %u  us %u  lock %u  waited %u"
      % (g["first"], g["outside"], g["us"], g["lock"], g["waited"]))

    if g["landed"] != 4:
        w("")
        w("    VERDICT  THE BAND DID NOT RETIRE (%u/4). Nothing about its" % g["landed"])
        w("             geometry is measurable from this capture.")
        print("\n".join(out))
        return 0
    if d["nothing"]:
        n = d["nothing"][0]
        w("")
        w("      written NOTHING: all %u px of the %ux%u rectangle are still the"
          % (n["sent"], n["w"], n["h"]))
        w("      sentinel, so no fragment of this draw reached any of them --")
        w("      including the ones b589 read as +96 samples.")
        w("")
        w("    VERDICT  THE BAND DID NOT LAND IN THE SENTINEL.")
        print("\n".join(out))
        return 0
    if not d["written"]:
        w("")
        w("      the probe printed neither an extent nor a NOTHING line.")
        w("")
        w("    VERDICT  REFUSED -- THE PROBE PRINTED NO ANSWER.")
        print("\n".join(out))
        return 1
    b = d["written"][0]
    want = g["bw"]
    w("      written x %u..%u y %u..%u  (%ux%u)   of a %ux%u request"
      % (b["x0"], b["x1"], b["y0"], b["y1"], b["w"], b["h"], want, g["bh"]))
    # Relabel `other` values that ARE the fragment colour: b590's predicate had
    # the channel order backwards, and the value it printed proves it.
    ours, zero, other = b["ours"], b["zero"], b["other"]
    relabelled = 0
    if other and d["other"]:
        for v, c in d["other"][0]:
            if c and is_ours(int(v, 16)):
                relabelled += c
    w("      ours %u   zero %u   other %u   untouched %u"
      % (ours, zero, other, b["sent"]))
    if relabelled:
        ours += relabelled
        other -= relabelled
        w("      ** the kernel counted %u px as `other` and printed them as"
          % relabelled)
        w("         0x%s -- that IS the fragment colour, in BGRA. b590's"
          % d["other"][0][0][0])
        w("         predicate had R and B swapped (byte 0 is B, byte 2 is R).")
        w("         A label, not a measurement: corrected here -> ours %u,"
          % ours)
        w("         zero %u, other %u. The extent and the untouched count were"
          % (zero, other))
        w("         never affected.")
    if other:
        w("      other: %s" % ", ".join("0x%s x%u" % (v, c)
                                        for v, c in d["other"][0] if c))
    w("      a full %ux%u band is %u px; this covers %u (%.1f%%)"
      % (want, g["bh"], want * g["bh"], b["w"] * b["h"],
         100.0 * (b["w"] * b["h"]) / float(want * g["bh"])))

    # The cross-check that does not share a code path with the probe: the GPU's
    # own `changed` counts the strided 64x64 footprint at the surface's base.
    pred = min(b["w"], g["box"]) * min(b["h"], g["box"])
    w("")
    w("    --- (C) the same question asked by the OTHER reader ---")
    w("      `changed` counts the %ux%u footprint at the base; a band %ux%u over"
      % (g["box"], g["box"], b["w"], b["h"]))
    w("      it predicts %u, and the GPU reported %u -- %s"
      % (pred, g["changed"], "AGREES" if pred == g["changed"] else "DISAGREES"))
    # The control draw is a second target -- 64x64 at pitch 256 -- drawn by the
    # same stream in the same submission. If it is clipped the same way, the
    # clip is in the shared STATE and not in the target's geometry, and every
    # geometry theory (pitch, width, bin width, viewport) dies on it.
    before = [c for i, c in d["ctl"] if i < g["idx"]]
    ctl = before[-1] if before else None
    if ctl is not None:
        w("      the control in the SAME submission (the driver's own page) "
          "read %u/%u" % (ctl, g["box"] * g["box"]))
    if ctl is not None and b["w"] < g["box"]:
        if ctl == pred:
            w("      THE CONTROL IS THE FALSIFIER: its target is %ux%u at pitch"
              % (g["box"], g["box"]))
            w("      256, a different surface with a different width, and it read")
            w("      the SAME %u/%u. The same clip on two targets of different"
              % (ctl, g["box"] * g["box"]))
            w("      widths cannot be a property of either target: it is the")
            w("      shared state, and the only per-draw state that limits x to")
            w("      32 here is GRAS_SC_SCREEN_SCISSOR (0x2074).")
        else:
            w("      the control read %u/%u where this predicts %u -- the two"
              % (ctl, g["box"] * g["box"], pred))
            w("      targets were clipped DIFFERENTLY, so the clip is not one")
            w("      shared value. That is a narrower finding, not a wider one.")
    if pred != g["changed"]:
        w("      ** Two readers of the same draw disagree. That is the b589 shape")
        w("         of defect: the probe and the GPU are looking at different")
        w("         pixels, or one of them is looking at a stale line.")
        w("")
        w("    VERDICT  REFUSED -- THE TWO READERS DISAGREE.")
        print("\n".join(out))
        return 1

    w("")
    w("    --- (D) the map (48 columns, 8 rows; . sentinel  # ours  + part  "
      "0 zero  X other  x part) ---")
    for r, line in d["map"]:
        w("      r%u|%s|" % (r, line))

    if d["rows"]:
        w("")
        w("    --- (E) the rows, run by run ---")
        for r in d["rows"]:
            if r["x0"] is None:
                w("      row %-3u all sentinel" % r["r"])
            elif r["other"] is None:
                w("      row %-3u x %u..%u  ours %u zero %u sent %u  "
                  "(pre-b600: no `other` field, so a row of it reads as 0 0 0)"
                  % (r["r"], r["x0"], r["x1"], r["ours"], r["zero"], r["sent"]))
            else:
                w("      row %-3u x %u..%u  ours %u zero %u other %u sent %u"
                  % (r["r"], r["x0"], r["x1"], r["ours"], r["zero"],
                     r["other"], r["sent"]))

    w("")
    w("    --- (F) health ---")
    w("      abort()            %d" % text.count("abort() called"))
    w("      panic (any case)   %d" % len(d["panics"]))
    w("      sessions           %d" % d["sessions"])
    w("      copy lines         %d" % len(d["copy"]))
    w("")

    if d["panics"]:
        w("    VERDICT  PANIC -- %s" % d["panics"][0].strip()[:90])
        w("             A boot that dies has an incomplete measurement.")
        print("\n".join(out))
        return 1

    if d["decl"] or d["emit"]:
        w("    --- (G) what each submission DECLARED, and what its page held ---")
        w("      A DECL is paired with the EMIT that follows it in the capture, not")
        w("      with the same index across the file: the counter restarts per rep.")
        for de, em in zip(d["decl"], d["emit"]):
            sx = (em["scr"] & 0xffff) + 1
            wx = (em["win"] & 0xffff) + 1
            note = ""
            if sx < de["w"] and wx >= de["w"]:
                note = "   <- SCREEN SCISSOR CLIPS THE DECLARED GEOMETRY"
            w("      #%u geom %ux%u pitch %u" % (de["n"], de["w"], de["h"],
                                               de["pitch"]))
            w("         fbdim 0x%08x  scr 0x%08x (x<%u)  win 0x%08x (x<%u)  "
              "rbrc 0x%08x%s"
              % (em["fbdim"], em["scr"], sx, em["win"], wx, em["rbrc"], note))
        for pg in d["page"]:
            v = []
            for h in (pg["d"][2], pg["d"][3]):
                try:
                    v.append("%.1f" % struct.unpack("<f", bytes.fromhex(h))[0])
                except Exception:
                    v.append("?")
            w("      page #%u phys %s  vertex1 = (%s, %s)  d0 %s d1 %s"
              % (pg["n"], pg["phys"], v[0], v[1], pg["d"][0], pg["d"][1]))
        if d["plain"]:
            for p in d["plain"]:
                w("      b594 BAND PLAIN %ux%u pitch %u -- the band took the"
                  % (p["w"], p["h"], p["pitch"]))
                w("         surface path, not the F5 pair block")
        else:
            w("      no `b594 BAND PLAIN` line: this boot predates b594's gate, so")
            w("      the band may have been drawn as the overlap test's second quad")
        w("")

        # The refusal this section exists for: a submission that declares 1242
        # and clips to 32 is not measuring its own geometry. b593 is that boot,
        # and reading its extent as a property of the band is the error b594
        # was built to end.
        clipped = [(de, em) for de, em in zip(d["decl"], d["emit"])
                   if (em["scr"] & 0xffff) + 1 < de["w"]
                   and (em["win"] & 0xffff) + 1 >= de["w"]]
        if clipped:
            de, em = clipped[0]
            w("    REFUSED -- THIS SUBMISSION DECLARES %u px AND CLIPS TO %u."
              % (de["w"], (em["scr"] & 0xffff) + 1))
            w("             fbdim and the window scissor both say %u, and the"
              % de["w"])
            w("             screen scissor says %u, so the width measured below is"
              % ((em["scr"] & 0xffff) + 1))
            w("             a property of the DECLARATION, not of the geometry. The")
            w("             override is gOP2C3ScissorW set inside `if (gOP2Overlap)`")
            w("             by the F5 pair block; b594 gates that block on")
            w("             gOP2FsArm so the band gets its own draw.")
            print("\n".join(out))
            return 1

    elif d["plain"]:
        w("    --- (G) the declaration check, retired at b595 ---")
        w("      b593's DECL/EMIT/PAGE layer is gone from this build. It answered a")
        w("      question that is closed -- which of five fields said 32 -- and")
        w("      §7.116's lesson is that a diagnostic which outlives its question")
        w("      becomes the next reader's false lead.")
        w("      The check it existed for did NOT go with it. It moved to (A3)")
        w("      below, which compares the width drawSurface was ASKED for -- the")
        w("      `band WxH` field of the GPU line, which survives -- against the")
        w("      width the probe found written. That pair is the whole of (G)'s")
        w("      finding; only the five-field breakdown is lost, and that is worth")
        w("      one boot when a clip appears, not a line per draw on every boot.")
        w("")

    # ------------------------------------------------------------------
    # (H) b599 -- TWO LAYERS, TOLD APART BY THEIR CONSTANT.
    #
    # This section exists only for a capture that carries a b599 TAG line, so
    # b590..b598 regress unchanged. It replaces the single-layer conclusion
    # rather than adding to it: every branch below assumes one colour, and
    # `other > ours and ours == 0` / `full and zero == 0 and other == 0` would
    # both read a correct two-layer frame as a defect (the first as a blend,
    # the second as "no second layer"), which is the b577 shape -- a verdict
    # answering a question the boot did not ask.
    #
    # What is checked, and why each is arithmetic rather than opinion:
    #   layer B is rows 0..255 of the band, tag 255 -> c0z 0x3f800000 -> R 0xff
    #     -> 0xffffffff, which the kernel's `ours` test rejects (R must be
    #     0x60..0x90), so it MUST appear in `other` by name;
    #   layer A is rows 256..511, tag 0 (no override) -> the sweep's tag ->
    #     the same cyan every boot since b594 measured, so it MUST be `ours`;
    #   both are 1242 x 256, and 317952 + 317952 = 635904 = b596's extent.
    # ------------------------------------------------------------------
    # ------------------------------------------------------------------
    # (K) b603 -- THE VARYING IS INTERPOLATED, AND THE MIDPOINT IS IT.
    #
    # M6.1. Everything before this boot drew a COLOUR: a constant, chosen by
    # an arm number or a tag. `kIr3SamTex` read its UV from c0.x/c0.y, which
    # are constants, so every fragment in a draw sampled the same texel and
    # no image could composite no matter what the texture address held
    # (§7.138). This boot's fragment program reads a VARYING instead.
    #
    # THE INSTRUMENT IS A SPATIAL SPLIT, and that is what makes it one
    # number instead of a value that could be a coincidence:
    #
    #   the texture page is 16x16, WHITE for texel x < 8 and BLACK above;
    #   the varying is the vertex position in PIXELS, scaled by 1/w, 1/h;
    #   so u runs 0..1 across the 1242 columns and texel 8 begins at
    #   column ceil(1242 * 8/16) = 621.
    #
    # Layer B is the top 256 rows. So, with the sampler NEAREST on both
    # filters (A306_TEXSAMP0, no bilinear blend), the prediction is exact:
    #
    #   other   0xffffffff  white, columns   0..620  621 x 256 = 158,976
    #   zero    0x00000000  black, columns 621..1241 621 x 256 = 158,976
    #   ours                layer A, untouched       1242 x 256 = 317,952
    #   untouched                                   1242 x 512 = 0
    #                                                ---------
    #                                                 635,904 = b596's extent
    #
    # WHY THE THREE M4 LEVERS ARE AT ZERO ON THIS BOOT, AND WHY THAT IS NOT
    # THREE MORE VARIABLES. None is under test and each would confound:
    #   clip 0   b602 clipped at 621 of 1242 -- THE SAME COLUMN this boot
    #            predicts the split at. A scissor there would produce the
    #            identical `other 158976 / zero 158976`, and `untouched`
    #            would be reading the scissor rather than the varying.
    #   alpha 0  a blend would turn a two-valued test into a continuum.
    #   tag 0    kIr3FsVarTex never reads c0.z, so a tag would be a lever
    #            connected to nothing while its line claimed the colour.
    # Layer A keeps b602's byte stream and is the control in the same boot.
    # ------------------------------------------------------------------
    vlines = [ln for ln in text.splitlines() if "b603 VAR" in ln]
    if vlines:
        w("")
        w("    --- (K) the varying is interpolated, and the midpoint is it ---")
        for ln in vlines[:2]:
            w("      %s" % ln.strip())
        if len(vlines) > 2:
            w("      ... %d VAR lines in all" % len(vlines))

        m = re.search(r"VAR (\d+)x(\d+)", vlines[0])
        if not m:
            w("")
            w("    VERDICT  REFUSED -- a VAR line with no geometry in it.")
            print("\n".join(out))
            return 1
        vw, vh = u(m.group(1)), u(m.group(2))

        llines = [ln for ln in text.splitlines() if "b603 LINK" in ln]
        slines = [ln for ln in text.splitlines() if "b603 SCALE" in ln]
        if not llines:
            w("")
            w("      ** the VAR line printed but the LINK line did not. The state")
            w("         that makes the varying exist was never emitted, so every")
            w("         count below would be measuring a draw that could not have")
            w("         had a varying at all -- an absence reported as a result.")
            w("")
            w("    VERDICT  REFUSED -- THE LINKAGE WAS NEVER EMITTED.")
            print("\n".join(out))
            return 1
        if not slines:
            w("")
            w("      ** the VAR and LINK lines printed but the SCALE did not. The")
            w("         varying would then be read in PIXELS and the UV would run")
            w("         0..1242, which samples texel 15 for all but the first")
            w("         column -- a flat colour from a correct varying.")
            w("")
            w("    VERDICT  REFUSED -- THE SCALE WAS NEVER WRITTEN.")
            print("\n".join(out))
            return 1

        w("      %s" % llines[0].strip())
        w("      %s" % slines[0].strip())

        # The five state dwords, COMPUTED rather than typed (b566's rule):
        #   SP_VS_OUT[0]    A_COMPMASK 0x6 at 0:3, A_REGID 4 at 8:15
        #                   -> 0x6 | (4 << 8) = 0x608
        #   SP_VS_PARAM_REG TOTALVSOUTVAR 1 at 20:24 -> 1 << 20 = 0x00100000
        #   SP_VS_VPC_DST[0] 8 -- r0 is 0..3, the clip position is 4..7
        #   FLAT_SHAD_MODE_0 0 -- smooth
        #   PC_PRIM_VTX_CNTL 0x240 | STRIDE_IN_VPC 1 = 0x241
        want = {"out": 0x608, "param": 0x00100000, "dst": 8, "flat": 0,
                "pv": 0x241}
        lm = re.search(r"VS_OUT0 (0x[0-9a-f]+) PARAM (0x[0-9a-f]+) "
                       r"VPC_DST0 (\d+) FLAT (\d+) PRIMVTX (0x[0-9a-f]+)",
                       llines[0])
        if not lm:
            w("")
            w("    VERDICT  REFUSED -- a LINK line with no fields in it.")
            print("\n".join(out))
            return 1
        got = {"out": u(lm.group(1)), "param": u(lm.group(2)),
               "dst": u(lm.group(3)), "flat": u(lm.group(4)),
               "pv": u(lm.group(5))}
        link_ok = all(got[k] == want[k] for k in want)
        for k, label in (("out", "SP_VS_OUT[0]"), ("param", "SP_VS_PARAM_REG"),
                         ("dst", "SP_VS_VPC_DST[0]"),
                         ("flat", "FLAT_SHAD_MODE_0"),
                         ("pv", "PC_PRIM_VTX_CNTL")):
            w("      %-18s predicted 0x%08x, printed 0x%08x -- %s"
              % (label, want[k], got[k],
                 "AGREES" if got[k] == want[k] else "DISAGREES"))

        # The scale, recomputed from the geometry the capture prints.
        sm = re.search(r"c0x (0x[0-9a-f]+) c0y (0x[0-9a-f]+)", slines[0])
        if not sm:
            w("")
            w("    VERDICT  REFUSED -- a SCALE line with no constants in it.")
            print("\n".join(out))
            return 1
        got_sx, got_sy = u(sm.group(1)), u(sm.group(2))
        # `fb()` divides in DOUBLE and rounds to float32; the driver divides in
        # FLOAT. Double rounding can differ from single rounding, which would
        # make this check report DISAGREES on a correct build -- an instrument
        # fault read as a result. It was checked exhaustively rather than
        # assumed: for every w in 1..8192 the two agree, so no geometry this
        # framebuffer can present (max 1242x2208) is affected, and a DISAGREES
        # here is the driver's, not the checker's.
        want_sx, want_sy = fb(1.0 / vw), fb(1.0 / vh)
        w("      c0.x (1/%u)        predicted 0x%08x, printed 0x%08x -- %s"
          % (vw, want_sx, got_sx,
             "AGREES" if want_sx == got_sx else "DISAGREES"))
        w("      c0.y (1/%u)         predicted 0x%08x, printed 0x%08x -- %s"
          % (vh, want_sy, got_sy,
             "AGREES" if want_sy == got_sy else "DISAGREES"))
        scale_ok = (want_sx == got_sx and want_sy == got_sy)

        half = b["h"] // 2
        split = vw // 2                 # ceil(w * 8/16); exact for w = 1242
        want_white = split * half
        want_black = (vw - split) * half
        want_ours = vw * (b["h"] - half)

        w("")
        w("      the page splits at texel 8/16, so column %u of %u" % (split, vw))
        w("      predicted: other %u (white) + zero %u (black) + ours %u"
          % (want_white, want_black, want_ours))
        w("                 (layer A) + untouched 0 = %u"
          % (want_white + want_black + want_ours))
        w("      measured:  other %u, zero %u, ours %u, untouched %u"
          % (other, zero, ours, b["sent"]))

        if other:
            w("      other: %s" % ", ".join("0x%s x%u" % (v, c)
                                            for v, c in d["other"][0] if c))

        exact = (ours == want_ours and other == want_white
                 and zero == want_black and b["sent"] == 0)
        if exact and link_ok and scale_ok:
            w("")
            w("    VERDICT  P10 -- THE VARYING IS INTERPOLATED, AND THE SPLIT")
            w("             IS AT THE MIDPOINT.")
            w("             %u px of white left of column %u and %u px of black"
              % (want_white, split, want_black))
            w("             right of it, in the SAME draw, from ONE texture page")
            w("             sampled by ONE program -- so the coordinate reached the")
            w("             fragment stage as a per-fragment value and not as a")
            w("             constant. Layer A's %u px of cyan is the control." % want_ours)
            w("             M6.1 is closed: this driver has an interpolated value.")
            print("\n".join(out))
            return 0

        w("")
        w("    VERDICT  P11 -- THE VARYING DID NOT LAND AS THE GEOMETRY SAYS.")
        if not link_ok:
            w("             The LINKAGE words disagree, so the varying was never")
            w("             declared -- the counts below describe a draw whose")
            w("             fragment stage had nothing to interpolate.")
        elif not scale_ok:
            w("             The SCALE words disagree, so the UV is not 0..1 and")
            w("             the split cannot be at the midpoint whatever the")
            w("             varying did.")
        elif b["sent"] == want_white + want_black and other == 0 and zero == 0:
            w("             Layer B's whole rectangle is still the SENTINEL: the")
            w("             draw did not land. Check the b587 line above -- a")
            w("             refused drawSurface() prints REFUSED and returns -2.")
        elif other + zero == 0:
            w("             Layer B wrote nothing and is not the sentinel either:")
            w("             read its own `changed`/`first` line.")
        elif zero == 0 and other >= want_white + want_black:
            w("             Layer B wrote, but it is ONE COLOUR across the whole")
            w("             width -- %u px, not %u + %u. A correct varying split"
              % (other, want_white, want_black))
            w("             cannot produce one colour, so the varying was FLAT:")
            w("             every fragment read the same value. That is §7.138's")
            w("             symptom arriving through a different program, and it")
            w("             points at VPC_DST/ldlv reading the wrong slot rather")
            w("             than at the sampler.")
        elif want_white and other and abs(other - want_white) > want_white // 4:
            w("             The split is at %u of %u px, not at the midpoint %u."
              % (other // half if half else 0, vw, split))
            w("             A split near 1/16 of the width means the UV is")
            w("             UNSCALED -- the mul.f did not happen or c0.x is not")
            w("             1/w -- so the varying is being read in pixels.")
        elif ours != want_ours:
            w("             Layer A moved (%u, not %u) and layer A passes no" % (ours, want_ours))
            w("             varying, so the b603 state is leaking past its draw.")
        else:
            w("             The counts are near the prediction but not exact; the")
            w("             differences are above and the map below shows where.")
        print("\n".join(out))
        return 1

    # ------------------------------------------------------------------
    # (J) b602 -- THE CLIP IS THE SCISSOR, AND THE SENTINEL COUNTS WHAT IT
    # EXCLUDES.
    #
    # b590's band was clipped to 32 px by a leaked `gOP2C3ScissorW`, and b593
    # found it by printing the band's own submission. This round sets the same
    # register on purpose, to half the width, and the measurement is the
    # `untouched` bucket -- which has been 0 on every boot since b594.
    #
    # Three numbers, all arithmetic, all from the geometry the capture prints:
    #
    #   ours      layer A, no scissor      w * (h - half)
    #   other     layer B, inside the clip clipW * half
    #   untouched layer B, outside it      (w - clipW) * half
    #
    # and they must sum to the extent b596 measured. A scissor that does not
    # take puts everything in `other` and leaves `untouched` at 0 -- which is
    # b601's result exactly, so the two outcomes are one number apart.
    #
    # The BR word is CHECKED FIELD BY FIELD against the printed one, because a
    # typed register word is b566's defect: the kernel was right and the
    # prediction was wrong, and only the comparison said so.
    # ------------------------------------------------------------------
    clines = [ln for ln in text.splitlines() if "b602 CLIP" in ln]
    if clines:
        w("")
        w("    --- (J) the clip is the scissor, and the sentinel counts it ---")
        for ln in clines[:3]:
            w("      %s" % ln.strip())
        if len(clines) > 3:
            w("      ... %d CLIP lines in all" % len(clines))

        m = re.search(r"scissor (\d+) tl (0x[0-9a-f]+) br (0x[0-9a-f]+)",
                      clines[0])
        if not m:
            w("")
            w("    VERDICT  REFUSED -- a CLIP line with no scissor in it.")
            print("\n".join(out))
            return 1
        clip_w = u(m.group(1))
        tl_got = u(m.group(2))
        br_got = u(m.group(3))

        half = b["h"] // 2
        want_a = b["w"] * (b["h"] - half)
        want_b = clip_w * half
        want_s = (b["w"] - clip_w) * half
        br_want = (clip_w - 1) | ((half - 1) << 16)

        w("      scissor %u of %u columns; predicted BR 0x%08x, printed 0x%08x -- %s"
          % (clip_w, b["w"], br_want, br_got,
             "AGREES" if br_want == br_got else "DISAGREES"))
        w("      predicted: ours %u (layer A) + other %u (inside the clip) +"
          % (want_a, want_b))
        w("                 untouched %u (outside it) = %u" % (want_s, want_a + want_b + want_s))
        w("      measured:  ours %u, other %u, untouched %u"
          % (ours, other, b["sent"]))

        if tl_got != 0:
            w("      ** the TL is 0x%08x, not 0: the clip does not start at x 0,"
              % tl_got)
            w("         so the columns it excludes are not the ones predicted.")

        ok_all = (ours == want_a and other == want_b and b["sent"] == want_s
                  and br_want == br_got)
        if ok_all:
            w("")
            w("    VERDICT  P8 -- THE CLIP IS THE SCISSOR, AND IT IS EXACT.")
            w("             %u px of layer A, %u px of layer B inside a %u-column"
              % (want_a, want_b, clip_w))
            w("             scissor, and %u px of SENTINEL where the clip cut it"
              % want_s)
            w("             away -- the bucket that has been 0 on every boot since")
            w("             b594. The same register that clipped this band to 32 px")
            w("             for five boots now clips it to a number we chose, and")
            w("             the exclusion is counted rather than inferred.")
            print("\n".join(out))
            return 0

        w("")
        w("    VERDICT  P9 -- THE CLIP DID NOT LAND AS THE GEOMETRY SAYS.")
        if b["sent"] == 0 and other == want_b + want_s:
            w("             untouched is 0 and `other` holds the whole of layer")
            w("             B: the scissor did not take at all. That is b601's")
            w("             frame, so the register write is the variable.")
        elif ours != want_a:
            w("             layer A moved (%u, not %u) -- and layer A passes no"
              % (ours, want_a))
            w("             scissor, so the clip is leaking past its own draw.")
        elif other != want_b:
            w("             the clipped layer wrote %u px, not %u: the scissor"
              % (other, want_b))
            w("             took, but not at the width the line declares.")
        else:
            w("             the three counts agree and the BR word does not, so")
            w("             the register is not built the way the emitter builds")
            w("             it -- a comparison defect, not a draw defect.")
        print("\n".join(out))
        return 1

    # ------------------------------------------------------------------
    # (I) b601 -- THE SECOND LAYER IS TRANSLUCENT, AND THE VALUE IS THE
    # MEASUREMENT.
    #
    # The round moves ONE field: c1.x, which kIr3FsProbe puts in r0.w and the
    # format's mapping sends to ALPHA. Layer B is drawn at 0.5 over a
    # destination that b598's re-fill has set to the SENTINEL -- so the
    # expected colour is arithmetic on two values the capture itself printed:
    #
    #   dst = the sentinel, src = white (0xffffffff), a = 0x80/255
    #   out = src*a + dst*(1-a)      SRC_ALPHA / ONE_MINUS_SRC_ALPHA, ADD
    #
    # A value strictly between the fragment's colour and the destination's is
    # one NO single-writer path can produce, which is what makes "the RB read
    # the destination" a measurement rather than an inference. Note that the
    # COUNTS do not change: ours stays 317952 and other stays 317952. If the
    # value did not move, the counts would still agree -- which is exactly the
    # shape of defect that made b594's acceptance criterion wrong, so the test
    # here is the VALUE and the count is only its witness.
    #
    # The expected set is computed per channel with a 1-LSB tolerance at each
    # end, because the RB's rounding at a .5 boundary is not something this
    # port has measured. Claiming to know which way it rounds would be a
    # prediction that cannot fail.
    # ------------------------------------------------------------------
    alines = [ln for ln in text.splitlines() if "b601 DRAW" in ln]
    if alines:
        w("")
        w("    --- (I) the second layer is TRANSLUCENT: c1.x is the alpha ---")
        for ln in alines[:4]:
            w("      %s" % ln.strip())
        if len(alines) > 4:
            w("      ... %d DRAW lines in all" % len(alines))

        a_val = None
        a_blend = None
        for ln in alines:
            m = re.search(r"alpha (0x[0-9a-f]+) blend (\d+)", ln)
            if m and u(m.group(1)) != 0:
                a_val, a_blend = u(m.group(1)), u(m.group(2))
                break

        if a_val is None:
            w("")
            w("    VERDICT  REFUSED -- the capture has DRAW lines but not one")
            w("             with a non-zero alpha, so no draw asked for this.")
            print("\n".join(out))
            return 1

        half = b["h"] // 2
        want_b = b["w"] * half
        if not d["sent"]:
            w("")
            w("    VERDICT  REFUSED -- no sentinel line, so the destination")
            w("             the blend must mix with is unknown.")
            print("\n".join(out))
            return 1
        sent = d["sent"][0]["val"]
        # 0x3f000000 is a FLOAT BIT PATTERN, not a byte: decode it rather than
        # dividing it. b601's alpha is 0.5, i.e. 0x80 once the shader's output
        # is quantised to eight bits, and the two are not interchangeable.
        af = struct.unpack("<f", struct.pack("<I", a_val & 0xffffffff))[0]
        a8 = af * 255.0
        lo = hi = 0
        for sh in (0, 8, 16, 24):
            dv = (sent >> sh) & 0xff
            # The ALPHA channel is not a third colour: SRC_ALPHA multiplies the
            # source's own alpha, so the value blended there is a8 and not 0xff.
            # Getting this wrong makes the expected alpha 0xff and rejects a
            # correct frame -- a prediction that fails on the right answer.
            sv = a8 if sh == 24 else 255.0
            e = sv * af + dv * (1.0 - af)
            l = int(e)
            hh = l if e == l else l + 1
            lo |= (l & 0xff) << sh
            hi |= (hh & 0xff) << sh

        # The LAST probe line, not the sum of them: every rep prints its own
        # `other first`, so summing counts across reps doubles the extent and
        # reads a correct frame as "the extent moved". The reps agreeing is
        # (A2)'s job, not this section's.
        pairs = {}
        for v, c in (d["other"][-1] if d["other"] else []):
            if c:
                pairs[v.lower()] = c
        w("      destination: the sentinel 0x%08x (b598 re-fills between layers)"
          % sent)
        w("      alpha 0x%08x = %.4f, blend %u; expected in 0x%08x .. 0x%08x"
          % (a_val, af, a_blend, lo, hi))
        w("      observed other: %s"
          % (", ".join("%s/%d" % (k, v) for k, v in sorted(pairs.items()))
             or "none"))

        ok_one = (len(pairs) == 1)
        ok_cnt = ok_one and (list(pairs.values())[0] == want_b)
        got = int(list(pairs.keys())[0], 16) if ok_one else None

        def in_box(g):
            # PER CHANNEL, not `lo <= g <= hi` on the dword: the two ends are
            # a bounding BOX, and a dword comparison accepts everything
            # numerically between them, including values outside the box.
            for sh in (0, 8, 16, 24):
                gv = (g >> sh) & 0xff
                if not (((lo >> sh) & 0xff) <= gv <= ((hi >> sh) & 0xff)):
                    return False
            return True

        ok_rng = ok_one and in_box(got)

        if ok_one and ok_cnt and ok_rng:
            w("")
            w("    VERDICT  P6 -- THE SECOND LAYER IS TRANSLUCENT, AND THE RB")
            w("             READ THE DESTINATION. %d px of 0x%08x: not the"
              % (want_b, got))
            w("             fragment's white, not the sentinel, but the two")
            w("             mixed at the alpha the program was given. The counts")
            w("             are unchanged from b600 (ours %u, other %u) -- the"
              % (ours, want_b))
            w("             value is the whole of the measurement, which is why")
            w("             this section tests the value and only uses the count")
            w("             as its witness.")
            w("             c1.x -> r0.w -> ALPHA is the second field of this")
            w("             program that reaches the surface, and it is a")
            w("             DIFFERENT constant file from the colour's c0.z.")
            print("\n".join(out))
            return 0

        w("")
        w("    VERDICT  P7 -- ALPHA DID NOT REACH THE BLEND, AND WHICH HALF")
        w("             FAILED IS NAMED:")
        if not ok_one:
            w("             more than one `other` value (%d), so the frame is"
              % len(pairs))
            w("             not one colour and the split is not a layer.")
        elif not ok_cnt:
            w("             one value but %d px, not %u -- the extent moved."
              % (list(pairs.values())[0], want_b))
        elif got == 0xffffffff:
            w("             the second layer is still OPAQUE WHITE: the alpha")
            w("             byte did not take, so c1.x is not reaching r0.w.")
        elif (got & 0x00ffffff) == 0x00ffffff:
            w("             the alpha byte ARRIVED (A = 0x%02x) but the colour"
              % ((got >> 24) & 0xff))
            w("             is the fragment's own white: the RB wrote it and")
            w("             never read the destination, i.e. the blend is off.")
        else:
            w("             the value is neither the blend, nor white, nor the")
            w("             alpha byte alone -- so the destination is not the")
            w("             sentinel, and the fill between the layers did not")
            w("             run.")
        print("\n".join(out))
        return 1

    tags = [ln for ln in text.splitlines() if "b599 TAG" in ln]
    if tags:
        w("")
        w("    --- (H) two layers, and the split is the measurement ---")
        for ln in tags[:4]:
            w("      %s" % ln.strip())
        if len(tags) > 4:
            w("      ... %d TAG lines in all" % len(tags))

        half = b["h"] // 2
        want_b = b["w"] * half          # layer B's rectangle: white
        want_a = b["w"] * (b["h"] - half)   # layer A's remainder: cyan
        white = 0
        for v, c in (d["other"][0] if d["other"] else []):
            if c and v.lower() == "ffffffff":
                white = c
        w("      predicted: ours %u (layer A, %u rows), other ffffffff %u "
          "(layer B, %u rows)," % (want_a, b["h"] - half, want_b, half))
        w("                 untouched 0, zero 0, and %u px written in all"
          % (want_a + want_b))
        w("      measured:  ours %u, other ffffffff %u, untouched %u, zero %u"
          % (ours, white, b["sent"], zero))

        # b600 -- THE MAP MUST BE ABLE TO SEE THE POPULATION IT MAPS.
        # On b599's own capture `other` was 317,952 px and every cell printed
        # '#': three buckets, four populations, and the fourth fell through to
        # the first. A verdict that passes on a map which cannot render the
        # second layer is a verdict whose own instrument is blind -- so this
        # REFUSES instead of noting, and the numbers above it survive the
        # refusal (that is the difference between refusing and discarding).
        glyph_other = sum(line.count("X") + line.count("x")
                          for _, line in d["map"])
        legend = "b600 map legend" in text
        if white > 0 and glyph_other == 0:
            w("")
            w("      ** THE MAP CANNOT SEE `other`: %u px of it in the numbers," % white)
            w("         %d glyph(s) for it in the map. A three-bucket map over a" % glyph_other)
            w("         four-bucket population prints '#' for anything it cannot")
            w("         name, so this map is a solid cyan map of a half-white band.")
            w("         b600 adds the glyph; a capture with no b600 legend is a")
            w("         capture from the blind build.")
            w("")
            w("    VERDICT  REFUSED -- THE MAP'S OWN PRECONDITION FAILED.")
            w("             legend line present: %s"
              % ("yes" if legend else "no"))
            print("\n".join(out))
            return 1
        if legend:
            w("      map: %u `other` glyph(s), legend present -- the map can see"
              % glyph_other)
            w("           the second layer, so (D) is readable this time.")

        ok_a = (ours == want_a)
        ok_b = (white == want_b)
        ok_n = (b["sent"] == 0 and zero == 0)
        if ok_a and ok_b and ok_n:
            w("")
            w("    VERDICT  P4 -- TWO LAYERS, ONE FRAME, AND THE SECOND ONE IS")
            w("             WHITE. %u px of cyan (layer A, rows %u..%u) and %u px"
              % (want_a, half, b["h"] - 1, want_b))
            w("             of 0xffffffff (layer B, rows 0..%u), summing to %u --"
              % (half - 1, want_a + want_b))
            w("             exactly the extent b596 measured for one layer, and")
            w("             exactly the half-and-half the two geometries ask for.")
            w("             The colour followed a CONSTANT, not a texture: b598")
            w("             named c0.z as the only field that reaches a channel,")
            w("             and arm 255's tag computes out to 0x3f800000 = 1.0 =")
            w("             RED 0xff. That is M4's 'two layers that can be told")
            w("             apart' measured, not argued.")
            w("             The panel must show the top ~99 rows WHITE and the next")
            w("             ~99 CYAN, full width (1242 -> 480): 512 rows of a 2208")
            w("             row surface is 198 rows of 854.")
            w("             Not a defect: two layers are two submissions (§7.106's")
            w("             per-arm latch). Correct and slower, by design.")
            print("\n".join(out))
            return 0
        w("")
        w("    VERDICT  P5 -- THE SPLIT IS NOT THE GEOMETRY.")
        total = want_a + want_b
        if not ok_a:
            if ours == total and white == 0:
                w("             ours %u of %u and no white at all: the override"
                  % (ours, total))
                w("             never reached the fragment stage, so BOTH draws")
                w("             rendered the sweep's tag. The b584 line decides")
                w("             which -- 'from the sweep' means the global was not")
                w("             set or was cleared before drawPrepare ran; 'from the")
                w("             b599 override' with c0z 0x3f800000 means the")
                w("             constant does not reach the pixel and b598's")
                w("             inference is wrong. Do not guess between them.")
            elif white == total:
                w("             white %u of %u and no cyan: the override applied to"
                  % (white, total))
                w("             BOTH draws, so it outlived layer B's draw -- the")
                w("             b560 shape, a global that is not cleared. Check")
                w("             that both exit paths of op2_gpu8916_draw_band")
                w("             clear gOP2BandTag.")
            else:
                w("             ours %u of %u: layer A is not the area the"
                  % (ours, want_a))
                w("             geometry asks for (%u), so the two rectangles do"
                  % want_a)
                w("             not tile the band.")
        if not ok_b:
            if white == 0 and ok_a:
                w("             layer B wrote NO white at all, and layer A's")
                w("             count is right: the override failed for the")
                w("             second draw only, which points at the tag being")
                w("             set after drawPrepare rather than before it.")
            elif white == 0:
                w("             and layer B wrote no white either: the split is")
                w("             absent entirely, so read the layer-A paragraph")
                w("             above rather than this one.")
            else:
                w("             layer B wrote %u px of white, predicted %u: the"
                  % (white, want_b))
                w("             layer's extent is not `bhB`, so its height and its")
                w("             colour are not both following the geometry.")
        if not ok_n:
            w("             untouched %u / zero %u -- a region the draw never"
              % (b["sent"], zero))
            w("             reached, or one it wrote black.")
        print("\n".join(out))
        return 0

    full = (b["w"] >= want)
    if full and zero == 0 and other == 0:
        # b594 -- this branch fired for the first time, and the text it carried
        # was a hypothesis written when a full band was still the prediction:
        # "b589's width was never wrong". It was wrong -- 32 px of 1242 -- and
        # b594 is the boot that fixed it. A verdict that reaches a branch for
        # the first time must say what THIS capture shows, not what the branch
        # was named after.
        w("    VERDICT  P2 -- THE BAND IS FULL WIDTH. %u px of cyan across"
          % ours)
        w("             x 0..%u y 0..%u, and NOT ONE PIXEL left at the sentinel:"
          % (b["x1"], b["y1"]))
        w("             the 1242-wide quad is rasterised whole and `changed`")
        w("             agrees. The 32 px b589..b593 measured was the F5 pair")
        w("             block's scissor applied to the band's own draw; b594's")
        w("             arm gate removed it (see (A3): asked 1242, wrote 1242).")
        w("             The panel this boot must show is an ALL-CYAN top band")
        w("             and NO violet anywhere in it.")
        print("\n".join(out))
        return 0
    if full and zero > ours:
        cyan_w = ours // b["h"] if b["h"] else 0
        w("    VERDICT  P3 -- THE BAND IS FULL WIDTH AND BLACK PAST x %u."
          % max(cyan_w - 1, 0))
        w("             %u px cyan, %u px BLACK, %u untouched. The quad reached the"
          % (ours, zero, b["sent"]))
        w("             whole width and the fragments beyond the strip were")
        w("             written, with a colour of zero -- so the clip is not in")
        w("             the rasteriser and not in the RB. Look at the fragment")
        w("             stage: alpha, or the sampled texel, varying with x. The")
        w("             panel must show a BLACK band with a cyan strip in it.")
        print("\n".join(out))
        return 0
    if other > ours and ours == 0:
        w("    VERDICT  THE BAND LANDED IN A COLOUR THAT IS NEITHER THE")
        w("             FRAGMENT'S NOR BLACK -- %u px of it (%s). That is a blend"
          % (other, ", ".join("0x%s x%u" % (v, c)
                              for v, c in d["other"][0] if c)))
        w("             against the sentinel: the RB read the destination and")
        w("             mixed. The extent is still valid; the colour question")
        w("             belongs to the blend, not to the geometry.")
        print("\n".join(out))
        return 0
    # The clipped case: the extent is the answer, whatever the colour.
    w("    VERDICT  P1 -- THE BAND IS CLIPPED TO %u PX OF THE %u REQUESTED."
      % (b["w"], want))
    w("             %u px cyan in x %u..%u y %u..%u, %u untouched and %u zero:"
      % (ours, b["x0"], b["x1"], b["y0"], b["y1"], b["sent"], zero))
    w("             the draw covered that strip and NOTHING beyond it, so the")
    w("             fragments were never generated there -- this is a clip, not")
    w("             a colour. The height is %u of %u, so the clip is on x alone."
      % (b["h"], g["bh"]))
    if ctl is not None and ctl == pred:
        w("             And the control, on a %ux%u target, was clipped by the"
          % (g["box"], g["box"]))
        w("             SAME amount: the limit is shared state, not this target.")
        w("             The only per-draw state that bounds x to 32 is")
        w("             GRAS_SC_SCREEN_SCISSOR, written from gOP2C3ScissorW --")
        w("             which the overlap test sets to 32 on its second draw and")
        w("             never clears on the success path. b591 clears it there.")
    elif ctl is not None:
        # b592 -- THE FALSIFIER INVERTED. b590's control was clipped exactly
        # like the band, which proved the clip was shared state. This capture
        # has the control FULL and the band still narrow. The same instrument,
        # pointing the other way: the shared clip is gone, so the band's own
        # geometry is the only thing left that can bound x.
        w("             AND THE CONTROL IS NOT CLIPPED: it wrote all %u of %u px"
          % (ctl, g["box"] * g["box"]))
        w("             on a %ux%u target. b590 read 2048 there, so b591's clear"
          % (g["box"], g["box"]))
        w("             DID change the control -- and did not change the band.")
        w("             That dissociation excludes the shared scissor: the band's")
        w("             %u px is a property of the band's OWN draw. The candidates"
          % b["w"])
        w("             are the vertex page the rasteriser was given, and the")
        w("             WINDOW scissor (0x2079/0x207a), which this file writes from")
        w("             gOP2C3Geom and which no instrument has ever read back.")
        w("             The next boot must PRINT those values, not argue about them.")
    if b["h"] >= g["bh"]:
        w("             The panel must show the full-width magenta band with a")
        w("             %u-px cyan strip at its left -- 1242 rows of sentinel are"
          % max(1, int(round(b["w"] * 480.0 / want))))
        w("             copied down to 480, so the band is the ruler and the strip")
        w("             is the draw.")
    print("\n".join(out))
    return 0


if __name__ == "__main__":
    sys.exit(main())
