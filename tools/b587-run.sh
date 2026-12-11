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
# which is why the verdict reads the colour from there and not from the per-arm
# `fs` read-back: b583 lost one of 120 of those lines, and pairing them by
# order would shift every later arm by one and look exactly like a finding.
#
TAG="${1:-b587}"
LIVE_SECS="${2:-600}"
RECOVERY="out/recovery-b1.img"
IMG="out/b587-b1.img"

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
    local img="$1" bad=0 dump=/tmp/b587-preflight.strings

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
    for t in "b587 M3 surface %u box %u phys 0x%llx" \
             "b587 M3 armed" \
             "b587 M3 draw into scanout surface %u" \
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
    for t in "b585 F arm %u flush %u off %u c0z 0x%08x" \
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
    echo "    preflight: b584's tag-at-the-load's-offset line is IN, and the"
    echo "               b583 duplicate-load and b582 tag-at-zero lines are OUT"
    echo "               -- the check runs in both directions, so a stale image"
    echo "               cannot pass it and a correct one cannot fail it"
    echo "               cpus=2 + metal=2, op2_gpu=2047 with SYSMEM clear"
    return 0
}

echo "=== b587: M3 -- one GPU draw into the surface the display pipe reads ==="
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

echo "=== boot: flash b587, live capture ${LIVE_SECS}s ==="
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
PY

echo
echo "=== b587 done. /tmp/${TAG}-live.log is the evidence; docs/11 §7.120 is the record ==="
