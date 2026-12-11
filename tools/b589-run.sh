#!/bin/bash
#
# b584: FALSIFICATION -- THE TAG GOES WHERE THE LOAD POINTS.
#
# WHERE b583 LEFT IT (docs/11 §7.116)
#
#   The anomaly is gone. b583 named the block each draw's FS constant load
#   declares and found it two-valued: 112 arms at page+0, 8 arms at page+128,
#   base == phys + off on 120/120. The eight at 128 are 7, 22, 37, 52, 67, 82,
#   97, 112 -- the same eight every boot since b578 -- and they are SLOT 6 OF
#   THE USERSPACE SWEEP:
#
#     OP2Metal.m:1854   in.fsWhere = kWhere[i]
#     OP2Metal.m:1690   kWhere[6] = 6
#     OP2Metal.m:1717   kArm[6]  = "CONST@128    predict BLACK"
#
#   Slot 14 is the guard, refused by name, so a pass is 15 draws and slot 6 of
#   pass p is arm 15p+7. Eight passes -> 120 arms -> the eight, gaps 15, and
#   seq == 2*arm + 2 because a frame is two submissions. The "period of exactly
#   30 submissions" was kWhere's length minus the guard, times two.
#
#   kFsConstZero is (0.78125, 0.78125, 0, 0) in c0 with c1 zero. Under the
#   probe r0 = (1.0, 1.0, c0.z, c1.x) that predicts 0x0000ffff -- which is what
#   b582 measured and read as a lost load, and what the sampler reads as
#   0x00000000, i.e. "predict BLACK", in the arm's own name.
#
# WHAT THIS BOOT CHANGES -- ONE LINE
#
#   b582 wrote the arm tag at page+0 on every arm, so the eight read
#   kFsConstZero's zeros instead of the tag. b584 writes it at the offset the
#   load names, computed locally as (gOP2FsWhere == 6U) ? 128U : 0U because
#   gOP2C3FsConstOff is assigned at :6411, BELOW the write -- reading that
#   global there would hand this arm the PREVIOUS arm's offset.
#
#     tag at +0   (b582)   the eight read 0x0000ffff
#     tag at +off (b584)   the eight should read 0x00<arm>ffff
#
#   A is c1.x and kFsConstZero's c1.x is 0, so the alpha byte on those eight is
#   0x00 and not 0xff. That is predicted here, before the flash.
#
#   The b583 duplicate load is REVERTED (measured inert: width +3 dwords,
#   colour unchanged on 120 arms, period unmoved), so this is b582 plus one
#   line and not two variables.
#
# THE TWO ANSWERS
#
#   all 120 name themselves     -> the tag follows the load; §7.114's stale
#                                  load is excluded; THERE IS NO PERIODIC FAULT
#   the eight stay 0x0000ffff   -> the state those draws read does not come
#                                  from the block the packet declares, and the
#                                  thread re-opens with a sharper question
#
# THE FRAME (unchanged since b582): 60 frames of two arms. The odd arm draws
# the whole 64x64 box, the even one draws x < 32, so the left half carries the
# even arm's colour and the right half the odd one. REGIONS labels its own arm,
# which is why the verdict spliced below (tools/b589-verdict.py) reads the colour
# from there and not from the per-arm `fs` read-back: b583 lost one of 120 of
# those lines, and pairing them by order would shift every later arm by one and
# look exactly
#
TAG="${1:-b589}"
LIVE_SECS="${2:-600}"
RECOVERY="out/recovery-b1.img"
IMG="out/b589-b1.img"

FB="./tools/platform-tools/fastboot"
[[ -x "$FB" ]] || FB="/opt/homebrew/bin/fastboot"
[[ -x "$FB" ]] || FB="fastboot"

fb() { perl -e 'alarm 120; exec @ARGV' "$@" 2>&1; }

# b543: `[ -n "$out" ]` called host noise a device. Require the mode word the
# format actually carries, and print what was rejected.
wait_fastboot() {
    local i out lastnoise=""
    for i in $(seq 1 "${1:-400}"); do
        if out=$(fb "$FB" devices 2>/dev/null); then
            case "$out" in
            *fastboot*) return 0 ;;
            esac
            [ -n "$out" ] && lastnoise="$out"
        fi
        sleep 1
    done
    if [ -n "$lastnoise" ]; then
        echo "    (no device; last non-device output was: $(printf '%s' "$lastnoise" | head -1))" >&2
    fi
    return 1
}

recover() {
    local attempt
    if [[ "${FLASHED:-0}" != "1" || "${GOTLOG:-0}" == "1" ]]; then
        echo "    (run reached its capture; leaving the phone as it is)"
        return 0
    fi
    echo "=== recovery: flashed but captured nothing -- flashing the safe image ==="
    for attempt in 1 2 3; do
        if wait_fastboot 40; then
            if fb "$FB" flash boot "$RECOVERY" >/tmp/flash-rec.log 2>&1; then
                fb "$FB" reboot >/dev/null 2>&1
                echo "    RECOVERED - safe image (op2_gpu=0) flashed and booted"
                return 0
            fi
        fi
        echo "    recovery attempt ${attempt}: no fastboot"
        sleep 3
    done
    echo "    (device left as-is)"
    return 0
}
trap 'rc=$?; recover; exit $rc' EXIT

flash_boot() {
    local img="$1" attempt
    for attempt in 1 2 3; do
        if fb "$FB" flash boot "$img" > /tmp/flash.log 2>&1; then
            tail -2 /tmp/flash.log
            return 0
        fi
        echo "    flash attempt ${attempt} FAILED:"
        grep -a "FAILED\|error" /tmp/flash.log | sed 's/^/      /'
        fb "$FB" reboot-bootloader >/dev/null 2>&1
        sleep 14
        wait_fastboot 90 || return 1
        sleep 2
    done
    return 1
}

preflight() {
    local img="$1" bad=0 dump=/tmp/b589-preflight.strings

    strings -a "$img" > "$dump" 2>/dev/null
    if [[ ! -s "$dump" ]]; then
        echo "!! could not read $img"; return 1
    fi

    if ! grep -q "metal=2" "$dump"; then
        echo "!! $img does NOT carry metal=2 -- our bundle would never be loaded"
        bad=1
    fi
    if grep -q "op2fb_bands=1" "$dump"; then
        echo "!! $img carries op2fb_bands=1 -- the test bands would paint over"
        bad=1
    fi
    if ! grep -q "cpus=2" "$dump"; then
        echo "!! $img does NOT carry cpus=2 -- the phone will boot-loop at ~6 s"
        bad=1
    fi

    local want=$(( (1<<0) | (1<<1) | (1<<2) | (1<<3) | (1<<4) | (1<<5) | \
                  (1<<6) | (1<<7) | (1<<8) | (1<<9) | (1<<10) ))
    local gpuarg
    gpuarg=$(grep -ao "op2_gpu=[0-9]*" "$dump" | head -1 | cut -d= -f2)
    if [[ -z "$gpuarg" ]]; then
        echo "!! $img carries no op2_gpu= at all."; bad=1
    else
        if (( gpuarg != want )); then
            echo "!! op2_gpu=$gpuarg but b513 ran $want"; bad=1
        fi
        if (( gpuarg & (1<<12) )); then
            echo "!! op2_gpu=$gpuarg sets SYSMEM -- that kills the boot at ~4.5 s"
            bad=1
        fi
    fi

    # REQUIRED -- every string below is one THIS build prints, diffed against
    # b581's own code and against `strings -a out/b581-b1.img`. The b565 defect
    # was a required string inherited from the previous boot that the new one
    # had replaced; the b566 defect was a check for a symbol -O2 does not emit.
    #
    # b581 adds ONE line and removes nothing, so the list keeps every b580
    # string and adds "b581 T". That is what makes this check a test that the
    # flash is the image just built: b580-b1.img does not carry it.
    local t
    for t in "b589 BAND at (0,0) %ux%u" \
             "b589 M3 band into the COMPOSITOR's surface %u" \
             "b589 M3 source nz %u -> %u of %u" \
             "band %ux%u" \
             "b588 DRAW LOCK %s -- one draw at a time" \
             "b588 drawSurface(%u) entered WITHOUT the draw lock" \
             "lock %u waited %u" \
             "b587 M3 surface %u box %u phys 0x%llx" \
             "b587 M3 armed" \
             "op2gt=1" \
             "b586 F arm %u flush %u off %u c0z 0x%08x" \
             "b584 L arm %u base 0x%08x phys 0x%08x off %u num 8 loads 1" \
             "b584 C arm %u off %u c0z 0x%08x expect 0x%02x%02xffff" \
             "b581 T arm %u pair %u seq %u gap %u us dur %u us fv 0x%08x subs %u" \
             "b580 ARM arm %u pair %u seq %u" \
             "b579 REGIONS arm %u pair 1" \
             "b579 PROG at arm draw %u" \
             "b578 OVERLAP ON at arm draw %u" \
             "b578 FS SAMPLER at arm draw %u" \
             "IDENTITY" "DESC-MOVED" \
             "b558 FLIP BIND at arm draw %u" \
             "b561 TEX page 0x%08x" \
             "b556 CTRL0 readback 0x%08x" \
             "b559 WINDOW %ux%u at stride %u" \
             "too small for a %u box at stride %u" \
             "histogram: %u distinct in %u changed" \
             "b540 INIT-BIND: %u dwords at %u, fences %u/4" \
             "msm8916 scanout ON %ux%u stride=%u"; do
        if ! grep -qF "$t" "$dump"; then
            echo "!! $img is missing the required string \"$t\" -- the build"
            echo "   did not take. Do NOT flash it."
            bad=1
        fi
    done

    # ABSENT -- ONLY the lines b579 renamed or removed. "b574 TEXEL A" and
    # "b574 REFUSED" are still in this build; requiring those absent would
    # reject a CORRECT image, which is the b565 defect in the other direction.
    for t in "b588 M3 scanout nz %u -> %u of %u" \
             "b587 M3 draw into scanout surface %u" \
             "b585 F arm %u flush %u off %u c0z 0x%08x" \
             "b583 L arm %u base 0x%08x phys 0x%08x off %u num 8 loads 2" \
             "b582 C arm %u c0z 0x%08x expect 0xff%02xffff" \
             "b578 REGIONS arm %u pair 1" \
             "b578 PAIR BLEND ON at arm draw %u" \
             "mipb0 0x%08x" \
             "b577 REGIONS arm %u blend %u" \
             "b577 OVERLAP ON at arm draw %u" \
             "b577 FS SAMPLER at arm draw %u" \
             "b577 BLEND ON at arm draw %u"; do
        if grep -qF "$t" "$dump"; then
            echo "!! $img still carries \"$t\" -- this is not b579's code."
            bad=1
        fi
    done

    if (( bad )); then
        return 1
    fi
    echo "    preflight: b589's band line, its COMPOSITOR line and its source"
    echo "               nz pair are IN, and b588's scanout pair, b585's flush"
    echo "               skip and b583's duplicate load are OUT -- both"
    echo "               directions, so a stale image cannot pass and a correct"
    echo "               one cannot fail. cpus=2 + metal=2, op2_gpu=2047"
    return 0
}

echo "=== b589: THE BAND -- draw into the surface the compositor copies ==="
if [[ ! -f "$IMG" ]]; then
    echo "!! $IMG does not exist. Build first."; exit 2
fi
preflight "$IMG" || { echo "!! preflight REFUSED -- nothing flashed"; exit 2; }

# SKIP_ROOTFS: this round changes the KERNEL only. The plugin bundle is the one
# b554 installed and nothing here needs a new rootfs.
for f in tools/op2metal/build.sh; do
    if [[ ! -x "$f" ]]; then
        echo "!! $f is missing"
        echo "   Run tools/op2metal/build.sh then tools/op2metal/install-rootfs.sh."
        exit 2
    fi
done
echo "    rootfs: the b554 bundle is present (the plugin that declares + sweeps)"

echo "=== waiting for fastboot (up to ${WAIT_SECS:-900}s) ==="
if ! wait_fastboot "${WAIT_SECS:-900}"; then
    echo "!! no fastboot after ${WAIT_SECS}s -- nothing flashed, nothing captured"
    exit 2
fi
echo "    fastboot is up"

echo "=== boot: flash b589, live capture ${LIVE_SECS}s ==="
if ! flash_boot "$IMG"; then
    echo "!! could not flash - NOT capturing (a stale log would lie)"; exit 2
fi
FLASHED=1
fb "$FB" reboot >/dev/null 2>&1
rm -f "/tmp/${TAG}-live.log"
python3 tools/m2-capture.py "$LIVE_SECS" "/tmp/${TAG}-live.log" >/dev/null 2>&1
echo "    /tmp/${TAG}-live.log: $(wc -c < "/tmp/${TAG}-live.log") bytes"
if [[ -s "/tmp/${TAG}-live.log" ]]; then GOTLOG=1; fi
L="/tmp/${TAG}-live.log"

python3 - "$L" <<'PY'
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
PY

echo
echo "=== b589 done. /tmp/${TAG}-live.log is the evidence; docs/11 §7.123 is the record ==="
