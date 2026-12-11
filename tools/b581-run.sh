#!/bin/bash
#
# b579: F5 TEST 4 -- TWO NAMES, ONE FRAME. The program is the variable.
#
# WHERE b576 LEFT IT
#
#   The texture DESCRIPTOR (TEX_CONST_0..3) is a latched register file. INDX
#   (b573), SWIZ_X (b575) and the transport (b576) all fail to reach a second
#   draw, and drawInto() kicks and waits per draw, so the latch is not the
#   submission boundary. Meanwhile b565 moved mip[0] from page A to page B at
#   draw 91 of the same boot and the colour followed white -> magenta.
#
#   A MEMORY STRUCTURE IS LIVE. A LATCHED REGISTER IS NOT.
#
# WHAT b578 CHANGES -- ONE THING
#
#   The page moves onto the mip table, and the descriptor is PINNED so that it
#   cannot be a variable:
#
#     TEX_CONST_2.INDX   14 on both draws (b576 moved it; it did not land)
#     TEX_CONST_0.SWIZ_X identity on both draws (the probe is REMOVED -- b576
#                        could not separate "does not reach" from "inert", and
#                        an unmeasured field is a liability, not a probe)
#     slot 14's mip[0]   page B on draw 1, page A on draw 2  <- the variable
#
#   The descriptor is byte-identical on both draws of every arm. If the left
#   half changes colour, the only thing that can have changed it is the table
#   content.
#
# THE FRAME
#
#   Draw 1 paints the WHOLE box from page B (magenta, opaque). Draw 2 paints
#   x < 32 from PAGE A (green at alpha 0x80). The right half is therefore
#   draw 1 alone -- the control -- and the left half is draw 2 composited over
#   draw 1, which is the overlap F5 test 3b is named for. b570-b576 clipped
#   draw 1 to x >= 32; that was right for "does the descriptor reach draw 2"
#   and wrong for this, because a blend needs draw 1's output underneath.
#
# THE RUNGS
#
#   arms  1.. 60   one draw, whole box, page B        0xffff00ff
#   arms 61.. 90   two draws, page A on draw 2, NO blend
#                  left 0x8000ff00 if the table is live, magenta if latched
#   arms 91..120   the same two draws WITH blend
#                  left 0x7f807f if live (THE MIX -- F5 test 3b passes)
#
#   Rung 61..90 exists so the blend is not confounded with the page: a mix
#   proves nothing if the two draws never sampled different pages.
#
TAG="${1:-b581}"
LIVE_SECS="${2:-600}"
RECOVERY="out/recovery-b1.img"
IMG="out/b581-b1.img"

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
    local img="$1" bad=0 dump=/tmp/b581-preflight.strings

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
    for t in "b581 T arm %u pair %u seq %u gap %u us dur %u us fv 0x%08x subs %u" \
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
    for t in "b578 REGIONS arm %u pair 1" \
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
    echo "    preflight: b581's T line and b580's ARM line are IN (gap/dur/fv/"
    echo "               subs per arm, ring position, REGIONS, PROG, IDENTITY)"
    echo "               b578 REGIONS, PAIR BLEND ON and mipb0 are ABSENT"
    echo "               cpus=2 + metal=2, op2_gpu=2047 with SYSMEM clear"
    return 0
}

echo "=== b581: WHEN -- does an anomalous arm stall, or just read wrong? ==="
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

echo "=== boot: flash b581, live capture ${LIVE_SECS}s ==="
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

SAMPLE  = 0xffff00ff
PROBE   = 0xffbfffff
ZEROCONST = 0x0000ffff
PREFILL = 0xa5a5a5a5
BLANK   = 0x00000000
RING    = 16384                # A306_RB_CP_DWORDS: 1 << (13 + 1)
SWAP_ARM = 60

def hx(v):
    return "0x%08x" % v

def u(s):
    return int(s, 16)

# ---- (A) transitions -----------------------------------------------------
fired = {}
for ln in lines:
    for pat, key in ((r"b578 FS SAMPLER at arm draw (\d+)", "FS SAMPLER"),
                     (r"b578 OVERLAP ON at arm draw (\d+)", "OVERLAP ON")):
        m = re.search(pat, ln)
        if m: fired.setdefault(key, []).append(int(m.group(1)))
prog = [int(m.group(1)) for m in
        (re.search(r"b579 PROG at arm draw (\d+)", ln) for ln in lines) if m]
binds = [int(m.group(1)) for m in
         (re.search(r"b558 FLIP BIND at arm draw (\d+)", ln) for ln in lines) if m]

print()
print("    --- (A) the transitions, as fired ---")
for k in ("FS SAMPLER", "OVERLAP ON"):
    v = fired.get(k, [])
    print("      %-13s %s" % (k, ("fired at arm draw %s" % v) if v else "** NEVER FIRED **"))
print("      %-13s %d write(s), first %s last %s" %
      ("PROG", len(prog), prog[0] if prog else "-", prog[-1] if prog else "-"))
print("      %-13s %d bind(s)" % ("FLIP BIND", len(binds)))

# ---- (B) the writer ------------------------------------------------------
RE_REG = re.compile(
    r"b579 REGIONS arm (\d+) pair 1 prog (SAMPLE|PROBE) box (\d+) "
    r"c0=0x([0-9a-fA-F]+) c(\d+)=0x([0-9a-fA-F]+) c(\d+)=0x([0-9a-fA-F]+) "
    r"desc 0x([0-9a-fA-F]+) (\S+)")
colour = {}
for ln in lines:
    m = RE_REG.search(ln)
    if m:
        colour[int(m.group(1))] = dict(
            prog=m.group(2), c0=u(m.group(4)), ca=u(m.group(6)),
            cb=u(m.group(8)), calab=int(m.group(5)), desc=u(m.group(9)),
            flag=m.group(10))

# ---- (C) the ring, per arm ----------------------------------------------
RE_ARM = re.compile(
    r"b580 ARM arm (\d+) pair (\d+) seq (\d+) start (\d+) w (\d+) "
    r"need (\d+) wrap (\d+) landed (\d+) wp (\d+)->(\d+) rp (\d+)")
ring = {}
for ln in lines:
    m = RE_ARM.search(ln)
    if m:
        ring[int(m.group(1))] = dict(
            pair=int(m.group(2)), seq=int(m.group(3)), start=int(m.group(4)),
            w=int(m.group(5)), need=int(m.group(6)), wrap=int(m.group(7)),
            landed=int(m.group(8)), wp0=int(m.group(9)), wp1=int(m.group(10)),
            rp=int(m.group(11)))

print()
print("    --- (B) the writer ---")
if not colour:
    print("      NO REGIONS line parsed -- nothing below is a result")
    print()
    print("    VERDICT  NO VERDICT. The arm never reported a frame.")
    sys.exit(3)
if not ring:
    print("      NO b580 ARM line parsed -- the instrument did not run.")
    print("      NOT a null about the ring: the ring was never reported.")
    print()
    print("    VERDICT  NO VERDICT. b580's own line is absent.")
    sys.exit(3)
ident = [a for a, r in colour.items() if r["flag"] == "IDENTITY"]
print("      %d REGIONS, %d ARM line(s)" % (len(colour), len(ring)))
print("      desc IDENTITY on %d/%d line(s)" % (len(ident), len(colour)))
print("      PROG %d, FLIP BIND %d" % (len(prog), len(binds)))

# ---- (D) classify every pair arm ----------------------------------------
def classify(arm):
    r = colour.get(arm)
    if r is None:
        return "no colour line"
    if r["c0"] == BLANK or r["cb"] == BLANK:
        side = []
        if r["c0"] == BLANK: side.append("left")
        if r["cb"] == BLANK: side.append("right")
        return "damaged (%s blank)" % "+".join(side)
    if arm <= SWAP_ARM:
        return "ok" if (r["c0"] == SAMPLE and r["cb"] == SAMPLE) else "rung0-off"
    if r["c0"] == PROBE and r["cb"] == SAMPLE:
        return "ok"
    if r["c0"] == ZEROCONST and r["cb"] == SAMPLE:
        return "probe-zero-const"
    if r["c0"] == SAMPLE and r["cb"] == SAMPLE:
        return "still-sampling"
    return "other"

arms = sorted(colour)
verdicts = {a: classify(a) for a in arms}
bad = [a for a in arms if verdicts[a] not in ("ok", "rung0-off")]
good = [a for a in arms if verdicts[a] in ("ok", "rung0-off")]

print()
print("    --- (D) every pair arm, classified ---")
print("      %d ok, %d anomalous" % (len(good), len(bad)))
if not bad:
    # A boot that does NOT reproduce the eight arms is a finding, not an
    # empty result: b578 and b579 both had them on different variables, so
    # their absence here would make the anomaly variable-dependent after all.
    print()
    print("    VERDICT  THE ANOMALY DID NOT REPRODUCE. Every one of the %d pair"
          % len(arms))
    print("             arms reads its predicted colour, so there is no")
    print("             anomalous arm to look up in the ring. That is itself")
    print("             the result: b578 and b579 both carried the eight on")
    print("             different variables, and this boot carries none.")
    print("             The ring table below is still printed, for the record.")
    print()
    sys.exit(0)
for a in bad:
    print("      arm %3d  %-22s  %s" % (a, verdicts[a],
          "left %s right %s" % (hx(colour[a]["c0"]), hx(colour[a]["cb"]))))

# ---- (E) THE TEST: is the anomaly the ring? -----------------------------
print()
print("    --- (E) the anomalous arms against the ring ---")
print("      ring %d dwords, need %d per draw, so a wrap every ~%d draws"
      % (RING, 1024, RING // 1024))

hdr = ("      %3s %5s %6s %5s %4s %6s  %-16s %6s  %s"
       % ("arm", "seq", "start", "w", "wrap", "landed", "wp0->wp1", "rp", "what"))
print(hdr)

def row(a, note=""):
    r = ring.get(a)
    if r is None:
        print("      %3d %s" % (a, "(no ARM line)"))
        return
    print("      %3d %5d %6d %5d %4d %6d  %-16s %6d  %s"
          % (a, r["seq"], r["start"], r["w"], r["wrap"], r["landed"],
             "%d->%d" % (r["wp0"], r["wp1"]), r["rp"],
             (verdicts.get(a, "-") if not note else note)))

for a in bad:
    row(a - 1, "odd partner of %d" % a)
    row(a)
    print()

if good:
    gs = [ring[a]["start"] for a in good if a in ring]
    gq = [ring[a]["seq"] for a in good if a in ring]
    print("      %d normal arm(s): start %d..%d, seq %d..%d"
          % (len(gs), min(gs), max(gs), min(gq), max(gq)) if gs else "      no normal arm")
else:
    gs = []

bs = [ring[a]["start"] for a in bad if a in ring]
bq = [ring[a]["seq"] for a in bad if a in ring]
if bs:
    print("      %d anomalous arm(s): start %d..%d, seq %d..%d"
          % (len(bs), min(bs), max(bs), min(bq), max(bq)))

# the three candidate signatures
landed_bad = [a for a in bad if a in ring and ring[a]["landed"] < 4]
landed_good = [a for a in good if a in ring and ring[a]["landed"] < 4]
wraps_bad = [a for a in bad if a in ring and ring[a]["wrap"] != 0]
wraps_good = [a for a in good if a in ring and ring[a]["wrap"] != 0]
# a draw whose stream runs past the end, or starts past the last wrap pad
near_end_bad = [a for a in bad if a in ring and ring[a]["start"] + ring[a]["w"] > RING]
near_end_good = [a for a in good if a in ring and ring[a]["start"] + ring[a]["w"] > RING]

print()
print("      landed < 4     : %d/%d anomalous, %d/%d normal"
      % (len(landed_bad), len(bs), len(landed_good), len(gs)))
print("      wrap != 0      : %d/%d anomalous, %d/%d normal"
      % (len(wraps_bad), len(bs), len(wraps_good), len(gs)))
print("      start+w > ring : %d/%d anomalous, %d/%d normal"
      % (len(near_end_bad), len(bs), len(near_end_good), len(gs)))

# ---- the verdict ---------------------------------------------------------
print()
if len(landed_bad) == len(bs) and len(bs) > 0:
    print("    VERDICT  THE FENCES FAILED ON THE ANOMALOUS ARMS. Every one of")
    print("             them retired fewer than four fences, so the submission")
    print("             itself did not complete and the colour is downstream of")
    print("             that, not a program or texture finding.")
elif len(near_end_bad) == len(bs) and len(bs) > 0:
    print("    VERDICT  THE ANOMALOUS ARMS ARE THE ONES AT THE END OF THE RING.")
    print("             Their streams run past the buffer's last dword, so the")
    print("             next boot is about the wrap and the pad.")
elif len(wraps_bad) == len(bs) and len(bs) > 0:
    print("    VERDICT  THE ANOMALOUS ARMS ARE THE ONES THAT WRAPPED.")
elif bs and gs and min(bs) >= min(gs) and max(bs) <= max(gs) and \
     not landed_bad and not wraps_bad and not near_end_bad:
    print("    VERDICT  THE RING IS EXCLUDED. The eight arms sit inside the")
    print("             normal range of starts, every one of them retired four")
    print("             fences, none wrapped and none ran past the end. So the")
    print("             anomaly is neither the ring position nor the submission:")
    print("             the draw arrived and the frame is wrong anyway.")
    print("             The next instrument goes UPSTREAM of the ring -- the")
    print("             vertex buffer, the constant page and the texture tables")
    print("             are the three things an arm writes that the draw reads.")
else:
    print("    VERDICT  NO VERDICT. The eight arms do not separate cleanly on")
    print("             any single ring field, and a mixed answer is not a")
    print("             finding -- it is the absence of one. Reported as such.")


# ---- (G) timing: does an anomalous arm stall? ----------------------------
#
# WHICH arm to time is not the arm whose line named the fault. A right-half
# blank means the ODD arm's draw is absent, so the suspect is arm-1; a left
# blank or a zero-constant probe means the EVEN arm's own draw is the suspect.
# Reading the even arm's timing for the first family would time the arm that
# worked -- a measurement of the writer, not of the reader.
suspects = {}
for a in bad:
    v = verdicts[a]
    suspects[a - 1 if "right blank" in v else a] = a

timing = {}
for ln in lines:
    m = re.search(r"b581 T arm (\d+) pair (\d+) seq (\d+) gap (\d+) us "
                  r"dur (\d+) us fv (0x[0-9a-fA-F]+) subs (\d+)", ln)
    if m:
        timing[int(m.group(1))] = {
            "pair": int(m.group(2)), "seq": int(m.group(3)),
            "gap": int(m.group(4)), "dur": int(m.group(5)),
            "fv": u(m.group(6)), "subs": int(m.group(7)),
        }

print()
print("    --- (G) timing: does an anomalous arm stall? ---")
if not timing:
    print("      NO b581 T LINE PARSED. This capture cannot answer the timing")
    print("      question, so it is NOT a null about time -- the instrument")
    print("      never reported. Refusing to read a colour as a clock.")
else:
    print("      %d timing line(s)" % len(timing))
    first = min(timing)
    if timing[first]["gap"] == 0:
        print("      arm %d carries gap 0: it is the first line, so there is"
              % first)
        print("      no previous line to measure from. Exempted, not averaged in.")

    def med(v):
        v = sorted(v)
        n = len(v)
        if not n:
            return None
        return v[n // 2] if n % 2 else (v[n // 2 - 1] + v[n // 2]) // 2

    # The baseline comes from every arm that is neither a suspect nor a named
    # anomaly -- NOT from `good`, which only ever holds the arms that print a
    # colour (the even ones), so a pair-0 baseline would not exist at all.
    base = [a for a in timing
            if a not in suspects and a not in bad]
    gd = [timing[a]["dur"] for a in base]
    bypair = {}
    for a in base:
        bypair.setdefault(timing[a]["pair"], []).append(timing[a]["subs"])
    modal = {p: max(set(v), key=v.count) for p, v in bypair.items()}

    if gd:
        print("      baseline: %d arm(s), dur median %u us (min %u, max %u)"
              % (len(gd), med(gd), min(gd), max(gd)))
    for p in sorted(modal):
        print("      pair %d makes %d submission(s) per arm on the baseline"
              % (p, modal[p]))

    print()
    print("      %-6s %-4s %-4s %-8s %-7s %-5s %s"
          % ("timed", "for", "seq", "gap", "dur", "subs", "fv"))
    for s in sorted(suspects):
        if s not in timing:
            print("      %-6d %-4d ** no timing line **" % (s, suspects[s]))
            continue
        t = timing[s]
        print("      %-6d %-4d %-4d %-8u %-7u %-5u 0x%08x"
              % (s, suspects[s], t["seq"], t["gap"], t["dur"], t["subs"], t["fv"]))

    short = [s for s in suspects
             if s in timing and
             timing[s]["subs"] != modal.get(timing[s]["pair"])]
    bd = [timing[s]["dur"] for s in suspects if s in timing]
    m = med(gd) if gd else None

    print()
    if short:
        print("      %d suspect arm(s) made FEWER submissions than their pair"
              % len(short))
        print("      normally makes: %s" % ", ".join(map(str, sorted(short))))
        print("      VERDICT  A DRAW NEVER HAPPENED on those arms. The colour is")
        print("               downstream of a missing submission, not of a bad")
        print("               one, and that is not a timing finding at all.")
    elif bd and m is not None:
        if min(bd) >= 2 * max(m, 1):
            print("      every suspect arm waited at least twice the baseline")
            print("      median (%u us against %u us)." % (min(bd), m))
            print("      VERDICT  THE SUSPECT ARMS STALLED. Something outside the")
            print("               draw held the submission, which is the wall-")
            print("               clock reading: the next boot is about what")
            print("               fires, not about what state is read.")
        elif max(bd) <= (5 * max(m, 1)) // 4:
            print("      every suspect arm's fence wait is within 25% of the")
            print("      baseline median (%u..%u us against %u us)."
                  % (min(bd), max(bd), m))
            print("      VERDICT  NO STALL. The submission took its usual time and")
            print("               produced the wrong frame, so the state was already")
            print("               wrong when the draw ran -- a count-based loss, not")
            print("               a clock. `gap` cannot separate those on its own")
            print("               (7.111); a second boot at a different draw rate")
            print("               can, and this verdict says to build it.")
        else:
            print("      the suspect fence waits span %u..%u us against a baseline"
                  % (min(bd), max(bd)))
            print("      median of %u us: some stalled, some did not." % m)
            print("      VERDICT  NO VERDICT. A mixed answer is the absence of a")
            print("               finding, and it is reported as one.")
    else:
        print("      NO VERDICT  no suspect arm and no baseline arm both carry a")
        print("                  timing line, so nothing can be compared.")

# ---- (F) health ----------------------------------------------------------
print()
print("    --- (F) the boot's own health ---")
print("      abort()      %d" % sum(1 for ln in lines if "abort()" in ln))
print("      OP2 panic    %d" % sum(1 for ln in lines if "OP2 panic" in ln))
print("      a refusal    %d" % sum(1 for ln in lines if "REFUSED at arm" in ln))
print()
PY

echo
echo "=== b578 done. /tmp/${TAG}-live.log is the evidence; docs/11 §7.105 is the record ==="
