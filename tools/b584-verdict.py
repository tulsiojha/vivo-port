import re, sys

text = open(sys.argv[1], "r", errors="replace").read()
lines = text.splitlines()

PREFILL = 0xa5a5a5a5

def hx(v):
    return "0x%08x" % v

def u(s):
    return int(s, 16)

# The same integer the kernel uses (op2_b582_arm_const), so the tag is checked
# against a COMPUTATION and not a remembered value. The kernel has no FP, so it
# builds the IEEE754 bits by hand; this is that expression. b582 measured the
# conversion offset to be +0 on 111/120 halves, which is what makes an equality
# test legitimate here instead of an approximation.
def enc(arm):
    if arm == 0:
        return 0
    m = (arm * 512 + 254) // 255
    j = 0
    k = m
    while k > 1:
        k >>= 1
        j += 1
    return (((127 + j - 9) << 23) | ((m - (1 << j)) << (23 - j))) & 0xffffffff

# ---- (A) transitions -----------------------------------------------------
fired = {}
for ln in lines:
    for pat, key in ((r"b578 FS SAMPLER at arm draw (\d+)", "FS SAMPLER"),
                     (r"b578 OVERLAP ON at arm draw (\d+)", "OVERLAP ON")):
        m = re.search(pat, ln)
        if m:
            fired.setdefault(key, []).append(int(m.group(1)))
prog = [int(m.group(1)) for m in
        (re.search(r"b579 PROG at arm draw (\d+)", ln) for ln in lines) if m]
binds = [int(m.group(1)) for m in
         (re.search(r"b558 FLIP BIND at arm draw (\d+)", ln) for ln in lines) if m]

# b584 C arm %u off %u c0z 0x%08x expect 0x%02x%02xffff -- the RED byte is the arm
crec = [(int(m.group(1)), int(m.group(2)), u(m.group(3)))
        for m in (re.search(r"b584 C arm (\d+) off (\d+) c0z (0x[0-9a-fA-F]+)", ln)
                  for ln in lines) if m]
# b584 L arm %u base 0x%08x phys 0x%08x off %u num 8 loads 1
loads = [(int(m.group(1)), u(m.group(2)), u(m.group(3)), int(m.group(4)))
         for m in (re.search(r"b584 L arm (\d+) base (0x[0-9a-fA-F]+) "
                             r"phys (0x[0-9a-fA-F]+) off (\d+)", ln)
                   for ln in lines) if m]

print()
print("    --- (A) the transitions, as fired ---")
for k in ("FS SAMPLER", "OVERLAP ON"):
    v = fired.get(k, [])
    print("      %-13s %s" % (k, ("fired at arm draw %s" % v) if v else "** NEVER FIRED **"))
print("      %-13s %d write(s), first %s last %s"
      % ("PROG", len(prog), prog[0] if prog else "-", prog[-1] if prog else "-"))
print("      %-13s %d bind(s)" % ("FLIP BIND", len(binds)))

# ---- (B) the load, and the block it names --------------------------------
print()
print("    --- (B) the load, and the block it names ---")
if not loads:
    print("      NO b584 L LINE PARSED. This capture cannot say what block the")
    print("      draw named, so the comparison below is unmeasured. Refusing to")
    print("      read that as a null.")
    sys.exit(1)
print("      %d load line(s)" % len(loads))
badbase = [l for l in loads if l[1] != (l[2] + l[3]) & 0xffffffff]
zerophys = [l for l in loads if l[2] == 0]
offs = sorted({l[3] for l in loads})
print("      base == phys + off on %d/%d" % (len(loads) - len(badbase), len(loads)))
print("      phys != 0 on %d/%d" % (len(loads) - len(zerophys), len(loads)))
print("      off value(s): %s" % (offs,))
loff = {l[0]: l[3] for l in loads}
off128 = sorted(a for a, o in loff.items() if o == 128)
print("      arms with off 128: %s" % off128)
ws = [int(m.group(1)) for m in
      (re.search(r"b580 ARM arm \d+ pair \d+ seq \d+ start \d+ w (\d+)", ln)
       for ln in lines) if m]
if ws:
    print("      stream width: %d..%d dwords (b583 measured 158..175 WITH the"
          % (min(ws), max(ws)))
    print("      duplicate load; it is reverted here, so 155..172 is the")
    print("      signature that the duplicate is gone)")

# ---- (C) THE ONE TEST ----------------------------------------------------
print()
print("    --- (C) the tag, written where the load points ---")
if not crec:
    print("      NO b584 C LINE PARSED. This capture did not write the tag at the")
    print("      load's offset, so it is not this boot's log. Refusing -- b583's")
    print("      capture carries `b583 C arm %u c0z`, which this gate does not")
    print("      match, and that mismatch is the point of the gate.")
    sys.exit(1)

# The colour comes from the REGIONS line, which LABELS ITS OWN ARM: `arm N` has
# c0 = the left half = arm N, and c32 = the right half = arm N-1. Pairing the
# per-arm `fs` read-back to an arm by ORDER is not available here -- b583's
# capture lost one of 120 of those lines, and a single loss shifts every later
# arm by one and would have misaligned sixty arms while looking like a finding.
rows = []
for ln in lines:
    m = re.search(r"b579 REGIONS arm (\d+) pair 1 prog (\w+) box (\d+) "
                  r"c0=(0x[0-9a-fA-F]+) c31=(0x[0-9a-fA-F]+) "
                  r"c32=(0x[0-9a-fA-F]+) desc (0x[0-9a-fA-F]+) ([\w-]+)", ln)
    if m:
        a = int(m.group(1))
        rows.append((a, u(m.group(4))))          # left half = arm a
        rows.append((a - 1, u(m.group(6))))      # right half = arm a-1
col = {}
for a, c in rows:
    col.setdefault(a, []).append(c)

# Two readings of the same arm must agree, or the arm is excluded by name
# rather than averaged: a half that disagrees with itself is a damaged pair,
# which is not a colour (b575/b578's rule).
amb = sorted(a for a, v in col.items() if len(set(v)) > 1)
col = {a: v[0] for a, v in col.items() if len(set(v)) == 1}

judged_arms = [a for a in sorted(col) if a in loff and a != 1]
print("      %d C line(s), %d load line(s), %d arm(s) carry a colour"
      % (len(crec), len(loads), len(col)))
if amb:
    print("      ** %d arm(s) report two different colours for the same half and"
          % len(amb))
    print("         are EXCLUDED by name: %s" % amb[:12])
if len(judged_arms) < 110:
    print("      only %d arm(s) can be judged of 120 -- too few to call a"
          % len(judged_arms))
    print("      population. Refusing.")
    sys.exit(1)

# C1 -- the write and the load name the SAME block. These are two independent
# computations in the kernel: the load reads gOP2C3FsConstOff, and the write
# computes (gOP2FsWhere == 6) ? 128 : 0 locally because that global is assigned
# BELOW the write. If they disagree, the tag went somewhere the draw does not
# read and every colour below is moot.
coff = {c[0]: c[1] for c in crec}
both = sorted(set(loff) & set(coff))
mism = [a for a in both if loff[a] != coff[a]]
print("      the write and the load name the same block on %d/%d arm(s)"
      % (len(both) - len(mism), len(both)))
if mism:
    print("      ** they DISAGREE on %s (load %s / write %s)"
          % (mism[:12], [loff[a] for a in mism[:12]], [coff[a] for a in mism[:12]]))

# C2 -- the tag is the number the encoder produces. A remembered value is not a
# check; b566 typed a register word and the kernel was right.
badenc = [c for c in crec if c[2] != enc(c[0])]
print("      the tag equals the encoder's own value on %d/%d arm(s)"
      % (len(crec) - len(badenc), len(crec)))
if badenc:
    print("      ** %s" % [(c[0], hx(c[2]), hx(enc(c[0]))) for c in badenc[:8]])

# C3 -- the colour against the block that arm's load names.
#   off 0   -> the tag sits in the block the draw reads, and kFsConst's c1.x is
#              1.0, so A = 0xff:  0xff<arm>ffff
#   off 128 -> the tag sits in kFsConstZero, whose c1.x is 0, so A = 0x00:
#              0x00<arm>ffff
# The alpha byte is the ONLY difference between the two families and it is
# predicted from the BLOCK'S CONTENTS, before the flash, not after it.
def exp(arm, off):
    a = 0xff if off == 0 else 0x00
    return (a << 24) | ((arm & 0xff) << 16) | 0xffff

f0 = [a for a in judged_arms if loff[a] == 0]
f128 = [a for a in judged_arms if loff[a] == 128]
ok0 = [a for a in f0 if col[a] == exp(a, 0)]
ok128 = [a for a in f128 if col[a] == exp(a, 128)]
bad = [a for a in judged_arms if col[a] != exp(a, loff[a])]

print()
print("      %-6s %-6s %-12s %-12s %s"
      % ("arm", "off", "got", "expected", ""))
for a in f128:
    print("      %-6d %-6d %-12s %-12s%s"
          % (a, loff[a], hx(col[a]), hx(exp(a, 128)),
             "" if col[a] == exp(a, 128) else "   <-- MISMATCH"))
print("      (%d further off-0 arms are not listed; %d/%d of them match)"
      % (len(f0), len(ok0), len(f0)))
print()
print("      off 0   : %d/%d read 0xff<arm>ffff" % (len(ok0), len(f0)))
print("      off 128 : %d/%d read 0x00<arm>ffff" % (len(ok128), len(f128)))
if bad:
    print()
    print("      %-6s %-6s %-12s %-12s" % ("arm", "off", "got", "expected"))
    for a in bad[:16]:
        print("      %-6d %-6d %-12s %-12s"
              % (a, loff[a], hx(col[a]), hx(exp(a, loff[a]))))

print()
if amb:
    # A pass on a reduced population must SAY SO in the verdict, not only
    # above it: 119 of 120 is a different claim from 120 of 120, and the
    # difference is an arm whose own two halves disagree.
    print("    NOTE     %d arm(s) were excluded by name above, so the population"
          % len(amb))
    print("             is %d of 120 and not all of it." % len(judged_arms))
    print()
if not bad:
    print("    VERDICT  THE TAG FOLLOWS THE LOAD.")
    print("             All %d judged arms read the block their own `where`" % len(judged_arms))
    print("             declares and name themselves out of it -- including the")
    print("             eight that read kFsConstZero at +128, which now read")
    print("             0x00<arm>ffff instead of 0x0000ffff. The eight are slot 6")
    print("             of the userspace sweep doing what slot 6 is for.")
    print("             §7.114's 'the load did not take effect' is EXCLUDED by")
    print("             construction: the load delivered a block and the block was")
    print("             read; it simply has 0 in c0.z and c1.x.")
    print("             THERE IS NO PERIODIC FAULT. The thread is closed.")
elif len(ok0) == len(f0) and len(ok128) == 0 and \
        all(col[a] == 0x0000ffff for a in f128):
    print("    VERDICT  THE LOAD READS A BLOCK THIS WRITE DOES NOT REACH.")
    print("             All %d off-0 arms name themselves, and all %d off-128 arms"
          % (len(f0), len(f128)))
    print("             still read 0x0000ffff with the tag written at +128. So the")
    print("             state those draws read does not come from the block the")
    print("             packet declares. §7.114's stale load STANDS, and the")
    print("             question becomes where the state does come from.")
    print("             This is the outcome that re-opens the thread.")
else:
    print("    VERDICT  MIXED: %d of %d judged arms disagree with their block."
          % (len(bad), len(judged_arms)))
    print("             %d/%d off-0 and %d/%d off-128 match. A mixed answer is the"
          % (len(ok0), len(f0), len(ok128), len(f128)))
    print("             absence of one finding and is reported as such, not folded")
    print("             into whichever family is larger.")

# ---- (D) health ----------------------------------------------------------
print()
print("    --- (D) the boot's own health ---")
print("      abort()      %d" % sum(1 for ln in lines if "abort()" in ln))
print("      OP2 panic    %d" % sum(1 for ln in lines if "OP2 panic" in ln))
print("      a refusal    %d" % sum(1 for ln in lines if "REFUSED at arm" in ln))
print()
