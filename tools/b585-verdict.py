import re, struct, sys

text = open(sys.argv[1], "r", errors="replace").read()
lines = text.splitlines()

NFA, NFB = 30, 59          # the arms whose flush is skipped (must match the kernel)

def hx(v):
    return "0x%08x" % v

def u(s):
    return int(s, 16)

# b585 F arm %u flush %u off %u c0z 0x%08x -- CPU wrote this, the draw must read it
F = []
for ln in lines:
    m = re.search(r"b585 F arm (\d+) flush (\d) off (\d+) c0z (0x[0-9a-fA-F]+)", ln)
    if m:
        F.append(dict(arm=int(m.group(1)), flush=int(m.group(2)),
                      off=int(m.group(3)), wrote=u(m.group(4))))

print()
print("    --- (A) the flush, as issued ---")
if not F:
    print("      NO b585 F LINE PARSED. This capture does not carry this boot's")
    print("      per-arm flush decision, so it cannot say whether a skipped")
    print("      flush changed anything. Refusing -- b584's capture has the tag")
    print("      and the colours but not the flush, and reading it as a null")
    print("      here would be the exact error this line exists to prevent.")
    sys.exit(1)
print("      %d per-arm line(s)" % len(F))
# drawPrepare() runs TWICE per arm -- b581 measured subs == 2, and this boot's
# own line count confirms it (238 lines for 120 arms). So the raw list has two
# records per arm, and counting them as a population would double every number
# and report "0/60" where the truth is "0/30". Dedupe by ARM, and keep a record
# of any arm whose two lines DISAGREE, because that would be a finding rather
# than a duplicate.
byarm = {}
disagree = []
for f in F:
    if f["arm"] in byarm:
        p = byarm[f["arm"]]
        if (p["flush"], p["off"], p["wrote"]) != (f["flush"], f["off"], f["wrote"]):
            disagree.append(f["arm"])
    byarm[f["arm"]] = f
if disagree:
    print("      ** %d arm(s) printed two DIFFERENT lines and are excluded: %s"
          % (len(set(disagree)), sorted(set(disagree))[:12]))
F = [f for a, f in sorted(byarm.items()) if a not in disagree]
print("      %d distinct arm(s) after deduping the two drawPrepare calls"
      % len(F))
fl = [f for f in F if f["flush"] == 1]
nf = [f for f in F if f["flush"] == 0]
print("      flush 1: %d arm(s)   flush 0: %d arm(s)" % (len(fl), len(nf)))
if nf:
    print("      the skipped range is %d..%d, so the arms are %s%s"
          % (NFA, NFB, [f["arm"] for f in nf][:6],
             " ..." if len(nf) > 6 else ""))
if not nf:
    print("      ** NO arm had its flush skipped -- the gate did not fire, so")
    print("         this boot cannot answer the question it was built for.")
    sys.exit(1)

# The colour, from REGIONS, which labels its own arm: `arm N` has c0 = the left
# half = arm N and c32 = the right half = arm N-1.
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
    print("      Refusing.")
    sys.exit(1)
if amb:
    print("      ** %d arm(s) report two different colours and are EXCLUDED: %s"
          % (len(set(amb)), sorted(set(amb))[:12]))

# What the GPU must read, computed from the dword the CPU says it wrote: the
# probe is r0 = (1.0, 1.0, c0.z, c1.x), so R = unorm8(c0.z) and G = B = 0xff.
# A is the block's c1.x -- 1.0 at page+0, 0 at page+128 -- which is why the two
# families differ in the top byte and nowhere else.
def expect_from_wrote(wrote, off):
    x = struct.unpack("<f", struct.pack("<I", wrote))[0]
    r = int(x * 255.0 + 0.5) & 0xff
    a = 0xff if off == 0 else 0x00
    return (a << 24) | (r << 16) | 0xffff

rows = []
for f in F:
    if f["arm"] in col and f["arm"] not in amb:
        rows.append(dict(f, got=col[f["arm"]],
                         exp=expect_from_wrote(f["wrote"], f["off"])))
# Arm 1 draws before the probe is pinned (PROG fires at arm draw 2), so it is
# the sampler. NAMED and exempt -- never folded into the control.
rows = [r for r in rows if r["arm"] != 1]
if len(rows) < 60:
    print("      only %d arm(s) can be judged -- too few to call a population."
          % len(rows))
    print("      Refusing.")
    sys.exit(1)

ok = [r for r in rows if r["got"] == r["exp"]]
bad = [r for r in rows if r["got"] != r["exp"]]
fl_ok = [r for r in rows if r["flush"] == 1 and r["got"] == r["exp"]]
fl_bad = [r for r in rows if r["flush"] == 1 and r["got"] != r["exp"]]
nf_ok = [r for r in rows if r["flush"] == 0 and r["got"] == r["exp"]]
nf_bad = [r for r in rows if r["flush"] == 0 and r["got"] != r["exp"]]

print()
print("    --- (B) did the draw read what the CPU wrote? ---")
print("      flushed   : %d/%d name themselves" % (len(fl_ok), len(fl_ok) + len(fl_bad)))
print("      UNflushed : %d/%d name themselves" % (len(nf_ok), len(nf_ok) + len(nf_bad)))

if nf_bad:
    print()
    print("      %-6s %-8s %-12s %-12s %s"
          % ("arm", "flush", "got", "expected", "c0z the CPU wrote"))
    for r in nf_bad[:16]:
        print("      %-6d %-8d %-12s %-12s %s"
              % (r["arm"], r["flush"], hx(r["got"]), hx(r["exp"]), hx(r["wrote"])))

# How stale is a wrong read? A value that names an EARLIER arm says the line was
# last fetched then, which is a mechanism; a value that is neither says the read
# is not simply one fetch behind and must not be reported as one.
dist = []
for r in nf_bad:
    rr = (r["got"] >> 16) & 0xff
    dist.append(r["arm"] - rr)
if dist:
    print()
    print("      the wrong reads name arms %s behind"
          % sorted(set(dist))[:8] if len(set(dist)) <= 8 else
          "      the wrong reads are spread over %d distances" % len(set(dist)))

print()
if fl_bad:
    print("    VERDICT  THE CONTROL FAILED, so this boot cannot answer anything.")
    print("             %d of %d FLUSHED arms did not name themselves, and the"
          % (len(fl_bad), len(fl_ok) + len(fl_bad)))
    print("             flushed arms are the ones whose behaviour is already")
    print("             measured. Refusing to read the unflushed family against a")
    print("             control that did not hold.")
elif nf_bad and not nf_ok:
    print("    VERDICT  THE FLUSH IS THE DELIVERY, and the latch is explained.")
    print("             All %d flushed arms name themselves and NONE of the %d"
          % (len(fl_ok), len(nf_ok) + len(nf_bad)))
    print("             unflushed arms do. The constant page reaches the GPU only")
    print("             because drawPrepare() pushes it, and drawPrepare() runs")
    print("             ONCE PER ARM -- so a second draw inside an arm has no")
    print("             flush between it and the rewrite, which is exactly the")
    print("             per-arm latch (§7.106) with a mechanism instead of a")
    print("             description. The fix is per-draw delivery: flush (or write")
    print("             through) between the rewrite and the draw.")
elif nf_ok and not nf_bad:
    print("    VERDICT  THE FLUSH IS NOT THE DELIVERY. This part snoops its own")
    print("             memory: all %d unflushed arms still read the dword the"
          % len(nf_ok))
    print("             CPU wrote in the same arm, so the page needs no push.")
    print("             The latch is therefore NOT a coherency problem, and the")
    print("             next boot looks at the SP/RB capture of the descriptor")
    print("             instead -- where b436's per-address fetch cache lives.")
else:
    print("    VERDICT  MIXED: %d of %d unflushed arms name themselves and %d do"
          % (len(nf_ok), len(nf_ok) + len(nf_bad), len(nf_bad)))
    print("             not. A mixed answer is the absence of one finding and is")
    print("             reported as such -- it means the read is neither pushed")
    print("             nor snooped but depends on something else that varies.")
    print("             The next instrument must separate those arms.")

print()
print("    --- (C) the boot's own health ---")
print("      abort()      %d" % sum(1 for ln in lines if "abort()" in ln))
print("      OP2 panic    %d" % sum(1 for ln in lines if "OP2 panic" in ln))
print("      a refusal    %d" % sum(1 for ln in lines if "REFUSED at arm" in ln))
print()
