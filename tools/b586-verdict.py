import re, struct, sys

text = open(sys.argv[1], "r", errors="replace").read()
lines = text.splitlines()

# b585's two stale arms. Named here BEFORE the boot so the comparison is not a
# hunt through the colours after the fact.
STALE585 = (37, 39)

def hx(v):
    return "0x%08x" % v

def u(s):
    return int(s, 16)

F = []
for ln in lines:
    m = re.search(r"b586 F arm (\d+) flush (\d) off (\d+) c0z (0x[0-9a-fA-F]+)", ln)
    if m:
        F.append(dict(arm=int(m.group(1)), flush=int(m.group(2)),
                      off=int(m.group(3)), wrote=u(m.group(4))))

print()
print("    --- (A) the flush, as issued ---")
if not F:
    print("      NO b586 F LINE PARSED. This capture is not this boot's -- b585")
    print("      prints `b585 F`, and this gate will not match it. Refusing,")
    print("      because a b585 capture would answer a different question.")
    sys.exit(1)

# drawPrepare() runs twice per arm (b585: 238 lines / 120 arms), so dedupe by arm
# or every count below is doubled.
NPARSED = len(F)
byarm = {}
for f in F:
    byarm[f["arm"]] = f
F = [f for a, f in sorted(byarm.items())]
print("      %d parsed line(s) -> %d distinct arm(s) (two per arm:"
      " drawPrepare runs twice)" % (NPARSED, len(F)))

# THE REVERT GATE. If any arm still reports flush 0, the change did not take
# and this is not b586's image -- refuse rather than judge a defect as a control.
nf = [f for f in F if f["flush"] == 0]
print("      flush 0 arms: %s" % ([f["arm"] for f in nf] if nf else "none"))
if nf:
    print("      ** the skip is STILL PRESENT on %d arm(s). The revert did not"
          % len(nf))
    print("         reach this image, so this boot cannot be read as the")
    print("         reversal test. Refusing.")
    sys.exit(1)

col = {}
amb = []
for ln in lines:
    m = re.search(r"REGIONS arm (\d+) pair 1 prog \w+ box \d+ "
                  r"c0=(0x[0-9a-fA-F]+) c31=0x[0-9a-fA-F]+ "
                  r"c32=(0x[0-9a-fA-F]+) desc 0x[0-9a-fA-F]+ ([\w-]+)", ln)
    if m:
        a = int(m.group(1))
        for arm, c in ((a, u(m.group(2))), (a - 1, u(m.group(3)))):
            if arm in col and col[arm] != c:
                amb.append(arm)
            col[arm] = c
if not col:
    print("      NO REGIONS LINE PARSED -- no colour can be attributed to an arm.")
    sys.exit(1)
if amb:
    print("      ** %d arm(s) report two colours and are EXCLUDED: %s"
          % (len(set(amb)), sorted(set(amb))[:12]))

# Same conversion b584/b585 used: the probe is r0 = (1.0, 1.0, c0.z, c1.x), so
# R = unorm8(c0.z) and A is the block's c1.x -- 1.0 at +0, 0 at +128.
def expect_from_wrote(wrote, off):
    x = struct.unpack("<f", struct.pack("<I", wrote))[0]
    r = int(x * 255.0 + 0.5) & 0xff
    a = 0xff if off == 0 else 0x00
    return (a << 24) | (r << 16) | 0xffff

rows = []
for f in F:
    if f["arm"] in col and f["arm"] not in amb and f["arm"] != 1:
        rows.append(dict(f, got=col[f["arm"]],
                         exp=expect_from_wrote(f["wrote"], f["off"])))
if len(rows) < 100:
    print("      only %d arm(s) can be judged -- too few to call a population."
          % len(rows))
    print("      Refusing.")
    sys.exit(1)

ok = [r for r in rows if r["got"] == r["exp"]]
bad = [r for r in rows if r["got"] != r["exp"]]

print()
print("    --- (B) with the flush restored, does every arm name itself? ---")
print("      %d/%d judged arms name themselves" % (len(ok), len(rows)))

# The two arms b585 caught, printed whether or not they pass: the whole point of
# this boot is those two rows, and a verdict that only prints failures would let
# "they were never sampled" look like "they were fixed".
print()
print("      b585's two stale arms, this boot:")
print("      %-6s %-6s %-12s %-12s %s"
      % ("arm", "off", "got", "expected", ""))
for r in rows:
    if r["arm"] in STALE585:
        print("      %-6d %-6d %-12s %-12s%s"
              % (r["arm"], r["off"], hx(r["got"]), hx(r["exp"]),
                 "" if r["got"] == r["exp"] else "   <-- STILL STALE"))
missing = [a for a in STALE585 if a not in {r["arm"] for r in rows}]
if missing:
    print("      ** arm(s) %s were not judged at all -- absent or ambiguous."
          % missing)

if bad:
    print()
    print("      %-6s %-6s %-12s %-12s" % ("arm", "off", "got", "expected"))
    for r in bad[:16]:
        print("      %-6d %-6d %-12s %-12s"
              % (r["arm"], r["off"], hx(r["got"]), hx(r["exp"])))

print()
stale_again = [r for r in bad if r["arm"] in STALE585]
if not bad:
    print("    VERDICT  THE FLUSH IS BACK AND b585 IS CONFIRMED IN BOTH")
    print("             DIRECTIONS. All %d judged arms name themselves, and the"
          % len(rows))
    print("             two arms that read stale without the flush -- 37 and 39 --")
    print("             read correctly with it. So the staleness WAS the missing")
    print("             flush, the defect is out of the driver, and §7.118's")
    print("             reading stands: the page is only mostly coherent and the")
    print("             flush is a real safety net, not the answer to §7.106.")
elif stale_again:
    print("    VERDICT  THE STALENESS WAS NOT THE FLUSH.")
    print("             With the flush restored on every arm, arm(s) %s STILL do"
          % [r["arm"] for r in stale_again])
    print("             not name themselves. b585's attribution is therefore")
    print("             wrong: removing the flush was not what made those two")
    print("             read stale, and the cause is somewhere that this boot did")
    print("             not vary. §7.118 must be marked CORRECTED.")
else:
    print("    VERDICT  MIXED: %d of %d judged arms disagree, and none of them is"
          % (len(bad), len(rows)))
    print("             one of b585's two. So the flush restored 37 and 39 and")
    print("             something else is wrong on %s -- a different fault from"
          % [r["arm"] for r in bad[:6]])
    print("             the one this boot was built to reverse. Reported as")
    print("             such, not folded into a pass.")

print()
print("    --- (C) the boot's own health ---")
print("      abort()      %d" % sum(1 for ln in lines if "abort()" in ln))
print("      OP2 panic    %d" % sum(1 for ln in lines if "OP2 panic" in ln))
print("      sessions     %d" % sum(1 for ln in lines if "##### SESSION" in ln))
print()
