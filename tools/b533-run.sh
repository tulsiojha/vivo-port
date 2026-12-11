#!/bin/bash
#
# b532: DRIVE THE RING TO THE EDGE, THEN LET THE WRAP HAPPEN
#
# WHAT b531 PROVED, AND IT IS ONLY THIS (docs/11 7.38)
#
#   Nothing. b531 was built to call op2_c3_ring_resync() from the wrap and was
#   never asked: the 14-arm sweep advanced WPTR 6333 -> 10635 and stopped 5,749
#   dwords short of 16384, so "b531 WRAP" never printed. Every wrap string was
#   in the image (strings -a verified), so the path was never REACHED, not lost.
#
#   That is the third boot in a row to fail to test its own fix, for three
#   unrelated reasons: b529's drain predicate could never pass, b530's pointer
#   never left the ring, b531's ring never filled. The common cause is not a
#   mechanism, it is a premise nobody measured: the sweep does NOT start at
#   wptr 0. It starts wherever the boot's earlier draws left it -- 6333 here --
#   so reaching the wrap costs (16384 - start)/148 draw-pairs, not a constant.
#
# THE CHANGE, AND IT IS ONE
#
#   Stop waiting for the ring to fill and FILL IT. On the first draw of the
#   boot, before anything else, the driver repeats the draw that is already
#   running -- same target, same program, same stream, same fence, only an 8x8
#   box -- until wptr + need is past the end. Nothing new is submitted: these
#   draws have retired 4/4 in every boot since b524, so a fill failure cannot be
#   blamed on a packet nobody has run before.
#
#   It stops one draw SHORT on purpose, so the wrap is taken by the NEXT draw,
#   which is arm 0 -- the stream whose fate the experiment is actually asking
#   about. b531's resync is untouched and is what will run.
#
# WHAT EACH ANSWER MEANS
#
#   b532 EDGE says "the NEXT draw takes the wrap", b531 WRAP prints, rptr moved,
#   and arm 0 retires 4/4
#       -> THE RING CYCLES. A wrap is not a pad: it is the boot sequence,
#          applied mid-boot. F4b-2a then has a live pipe for the whole sweep.
#   the EDGE line says "the NEXT draw takes the wrap" but NO b531 WRAP follows
#       -> ensure_room saw room we did not. The two disagree about the same
#          register, which is a finding about the accounting, not the wrap.
#   b531 WRAP prints but rptr DID NOT MOVE
#       -> RB_BASE does not reset the read pointer on this hardware. A wrap
#          needs a second buffer, not a second pointer.
#   b531 WRAP prints, rptr moved, but arm 0 retires 0/4
#       -> the CP reset but the stream at offset 0 is not fetched. Neither the
#          pad nor the pointer is the fault.
#   the EDGE line says "the fill ran out before the edge"
#       -> the fill hit its 160-draw cap without reaching the end. Then the
#          headroom in that same line says how far off the arithmetic was, and
#          the boot tests nothing.
#   no EDGE line at all
#       -> the fill never ran. Read why, do not read the wrap.
#
# KERNEL-ONLY, SO NO SYSTEM FLASH
#
#   SKIP_ROOTFS defaults to 1, legitimate because the full system flash
#   completed (40 OKAY, 183.6 s). The plugin bundle is unchanged this round.
#
# THE CMDLINE IS b520's, BYTE FOR BYTE (247 B)
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b533}"
LIVE_SECS="${2:-480}"
RECOVERY="out/recovery-b1.img"
IMG="out/b533-b1.img"
FB=~/Downloads/vivo_fastboot/fastboot
fb() { perl -e 'alarm 120; exec @ARGV' "$@" 2>&1; }

wait_fastboot() {
    local i out
    for i in $(seq 1 "${1:-400}"); do
        # NOT `fb devices | grep -q .`: grep -q exits at the first match,
        # closing the pipe, fastboot takes SIGPIPE, and under `set -o pipefail`
        # the pipeline reports failure while the device is right there.
        if out=$(fb "$FB" devices 2>/dev/null) && [ -n "$out" ]; then
            return 0
        fi
        sleep 1
    done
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

SHOW='b533 REPROGRAM\\|RB_BASE \\|b532 EDGE\\|b532 fill\\|b531 WRAP\\|b530 RING RESYNC\\|b530 DRIFT\\|control into the driver\\|ring full\\|did not catch up\\|b529 WRAP PIPE\\|b528 PUBLISH.*OUT-OF-RANGE\\|OP2 FB: b512\\|OP2 FB: msm8916 scanout\\|panic\\|Panic\\|OP2 METAL: plugin loaded'

preflight() {
    local img="$1" bad=0 dump=/tmp/b527-preflight.strings

    strings -a "$img" > "$dump" 2>/dev/null
    if [[ ! -s "$dump" ]]; then
        echo "!! could not read $img"; return 1
    fi

    # metal=2 must stay: without it the accelerator names AGXMetalA8 and our
    # bundle is never looked at.
    if ! grep -q "metal=2" "$dump"; then
        echo "!! $img does NOT carry metal=2 -- our bundle would never be loaded"
        bad=1
    fi
    # The bands must stay ABSENT: they paint over every composited frame.
    if grep -q "op2fb_bands=1" "$dump"; then
        echo "!! $img carries op2fb_bands=1 -- the test bands would paint over"
        bad=1
    fi
    # cpus=2 is LOAD-BEARING, not a budget line: without it the kernel brings up
    # CPUs 2 and 3, and `arm_cpu_init(): cpu 3 online` is followed within the
    # same second by a hard reset with no panic and the serial cut mid-word.
    if ! grep -q "cpus=2" "$dump"; then
        echo "!! $img does NOT carry cpus=2 -- CPUs 2 and 3 will come up and the"
        echo "   phone will boot-loop at ~6 s with no panic line to read."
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
            echo "!! op2_gpu=$gpuarg but b513 ran $want"
            echo "   = ON|TUNE|VBIF|TZ|SEC|CB|RING|IB|PIPE|STATE|DRAW."
            bad=1
        fi
        local -a bitname=( "ON:0" "TUNE:1" "VBIF:2" "TZ:3" "SEC:4" "CB:5" \
                           "RING:6" "IB:7" "PIPE:8" "STATE:9" "DRAW:10" )
        local b n
        for b in "${bitname[@]}"; do
            n=${b##*:}
            if (( ! (gpuarg >> n & 1) )); then
                echo "!! op2_gpu=$gpuarg is missing ${b%%:*} (bit $n)."
                bad=1
            fi
        done
        if (( gpuarg & (1<<12) )); then
            echo "!! op2_gpu=$gpuarg sets SYSMEM -- that kills the boot at ~4.5 s"
            bad=1
        fi
    fi

    # THIS ROUND'S DELIVERABLES. The first four are b532's own: if they are not
    # in the image the fill did not compile in and the boot would test nothing
    # while looking exactly like a boot that reached the edge and failed.
    for t in "b533 REPROGRAM %u: RB_CNTL 0x%08x RB_BASE 0x%08x" \
             "RB_BASE DOES reset the read pointer" \
             "RB_BASE does NOT reset the read pointer" \
             "b532 EDGE: wptr %u -> %u in %u fill" \
             "b532 fill %u wptr %u rptr %u headroom %u" \
             "b532 EDGE: a wrap was taken DURING the fill" \
             "the NEXT draw takes the wrap" \
             "b531 WRAP at %u (%u dwords of" \
             "b530 RING RESYNC %u: wptr %u rptr %u" \
             "b530 DRIFT %s wrote %u read %u" \
             "b528 PUBLISH %s w %u rptr %u" \
             "b524 surface" \
             "ARM where %u prog %u" \
             "ca_uber_fragment_lp0_cp0_fo2"; do
        if ! grep -qF "$t" "$dump"; then
            echo "!! $img is missing the required string \"$t\" -- the build"
            echo "   did not take. Do NOT flash it."
            bad=1
        fi
    done
    # The wrap line and the ring line survive this round untouched; if either
    # vanished the log would lose the pairing the verdict depends on.
    for t in "b526 WRAP draw" "b526 ring draw"; do
        if ! grep -qF "$t" "$dump"; then
            echo "!! $img lost the instrumentation string \"$t\"."; bad=1
        fi
    done

    for t in "b512 CTL_FLUSH=0x%08x (all blocks" \
             "msm8916 scanout ON %ux%u stride=%u"; do
        if ! grep -qF "$t" "$dump"; then
            echo "!! $img is missing the display string \"$t\"."
            bad=1
        fi
    done
    return $bad
}

echo "=== b533: reach the RB_BASE step that has never run ==="
if ! preflight "$IMG"; then
    echo "!! preflight failed -- not flashing a known-wrong image"; exit 2
fi
echo "    preflight: cpus=2 + metal=2 present, bands ABSENT, op2_gpu=2047 bit"
echo "               by bit by name, SYSMEM clear, b533 REPROGRAM + both"
echo "               RB_BASE verdicts, b532 EDGE + fill, b531 wrap, b530 drift"

if [[ -n "$(diskutil info /dev/disk8 2>/dev/null | awk -F': *' '/Mount Point/ {print $2}')" ]]; then
    echo "!! out/ios12-root.hfs is still mounted -- unmount it first:"
    echo "     diskutil unmount /Volumes/root"
    exit 2
fi

SKIP_ROOTFS="${SKIP_ROOTFS:-1}"
for s in "F4b-2a: arm %u" "REFUSED BY NAME (correct)" "ca_uber_fragment_lp0_cp0_fo2"; do
    if ! LC_ALL=C grep -qaF "$s" out/ios12-root.hfs; then
        echo "!! out/ios12-root.hfs does not contain the b520 bundle (no \"$s\")."
        echo "   Run tools/op2metal/build.sh then tools/op2metal/install-rootfs.sh."
        exit 2
    fi
done
echo "    rootfs: bundle present (b533 does not change it) -- system flash will be SKIPPED"

echo "=== waiting for fastboot (up to ${WAIT_SECS:-900}s) ==="
if ! wait_fastboot "${WAIT_SECS:-900}"; then
    echo "!! no fastboot after ${WAIT_SECS:-900}s -- nothing flashed, nothing captured"
    exit 2
fi
echo "    fastboot is up"

if [[ "$SKIP_ROOTFS" == "1" ]]; then
    echo "=== system partition: SKIPPED (kernel-only round; bundle verified above) ==="
else
    echo "=== flashing the system partition ($(du -h out/ios12-root.hfs | cut -f1)) ==="
    if ! bash tools/flash-system-robust.sh out/ios12-root.hfs --log /tmp/b533-system.log; then
        echo "!! system flash failed."; exit 2
    fi
    wait_fastboot 180 || { echo "!! lost fastboot after the system flash"; exit 2; }
fi

echo "=== boot: flash b533, live capture ${LIVE_SECS}s ==="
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

echo
echo "    --- did the ring reach the edge, and did the wrap then happen? ---"
python3 - "$L" <<'PY'
import re, sys

EDGE = re.compile(r"b532 EDGE: wptr (\d+) -> (\d+) in (\d+) fill draws, "
                  r"headroom (\d+) need (\d+) wraps (\d+) - (the NEXT draw takes "
                  r"the wrap|the fill ran out before the edge)")
FILL = re.compile(r"b532 fill (\d+) wptr (\d+) rptr (\d+) headroom (\d+)")
WRAP = re.compile(r"b531 WRAP at (\d+) \((\d+) dwords of pad NOT written\): "
                  r"re-established the ring, rptr (\d+) -> (\d+) wptr (\d+)"
                  r"( - the CP (?:took|DID NOT take) it)?")
CTL  = re.compile(r"control into the driver's own page.*?fences (\d+)/4")
RESY = re.compile(r"b530 RING RESYNC (\d+): wptr (\d+) rptr (\d+)")
# b532 -- WHICH STEP OF THE RESYNC RAN, which is the difference between "RB_BASE
# does not reset the read pointer" and "RB_BASE was never written". b532's own
# boot needed exactly that distinction and the first version of this decoder got
# it wrong, so it is now a first-class measurement rather than an inference.
STEP1_TOOK = re.compile(r"b530 RING RESYNC (\d+): wrote rptr (\d+), read back (\d+) - TOOK")
STEP1_REF  = re.compile(r"b530 RING RESYNC (\d+): wrote rptr (\d+), read back (\d+) - REFUSED")
STEP2      = re.compile(r"b530 RING RESYNC (\d+): RB_CNTL 0x([0-9a-f]+) RB_BASE 0x([0-9a-f]+)")
# b533 -- the reprogram reports its own verdict, and this decoder reads it rather
# than inferring it. b532's first decoder inferred "RB_BASE does not reset the
# pointer" from "rptr did not move" while RB_BASE had never been written; the
# fix is to parse the sentence the driver actually printed.
REPROG     = re.compile(r"b533 REPROGRAM (\d+): RB_CNTL 0x([0-9a-f]+) RB_BASE "
                        r"0x([0-9a-f]+) wptr (\d+), rptr (\d+) -> (\d+) after "
                        r"(\d+) us - RB_BASE (DOES|does NOT) reset")
DRIFT= re.compile(r"b530 DRIFT (\S+) wrote (\d+) read (\d+)")
EARLY= re.compile(r"b532 EDGE: a wrap was taken DURING the fill")

edge, fills, wraps, ctl, resy, drift = [], [], [], [], [], []
s1_took, s1_ref, s2, reprog = [], [], [], []
early = 0
pending = None
for line in open(sys.argv[1], "r", errors="replace"):
    line = line.rstrip("\r\n")
    if EARLY.search(line):
        early += 1; continue
    m = EDGE.search(line)
    if m:
        g = m.groups()
        edge.append({"w0": int(g[0]), "w1": int(g[1]), "n": int(g[2]),
                     "head": int(g[3]), "need": int(g[4]), "wr": int(g[5]),
                     "next": g[6].startswith("the NEXT")})
        continue
    m = FILL.search(line)
    if m:
        fills.append(tuple(int(x) for x in m.groups())); continue
    m = WRAP.search(line)
    if m:
        g = m.groups()
        pending = {"at": int(g[0]), "pad": int(g[1]), "rp0": int(g[2]),
                   "rp1": int(g[3]), "wp": int(g[4]), "ctl": None}
        wraps.append(pending)
        continue
    m = CTL.search(line)
    if m:
        ctl.append(m.group(1))
        if pending is not None and pending["ctl"] is None:
            pending["ctl"] = m.group(1)
        continue
    m = STEP1_TOOK.search(line)
    if m:
        s1_took.append(tuple(int(x) for x in m.groups())); continue
    m = STEP1_REF.search(line)
    if m:
        s1_ref.append(tuple(int(x) for x in m.groups())); continue
    m = REPROG.search(line)
    if m:
        g = m.groups()
        reprog.append({"n": int(g[0]), "cntl": g[1], "base": g[2],
                       "wp": int(g[3]), "rp0": int(g[4]), "rp1": int(g[5]),
                       "us": int(g[6]), "reset": g[7] == "DOES"})
        continue
    m = STEP2.search(line)
    if m:
        s2.append(m.groups()); continue
    m = RESY.search(line)
    if m:
        resy.append(m.groups()); continue
    m = DRIFT.search(line)
    if m:
        drift.append(m.groups()); continue

if not edge:
    print("      NO b532 EDGE LINE. The fill never ran, so the ring was never")
    print("      driven to the end and nothing below can be read as a result.")
    print("      Look for why: the fill is gated on measDwords >= 64 on the")
    print("      FIRST drawInto of the boot, and on the draw reaching the ring")
    print("      at all.")
    raise SystemExit(0)

print("      --- the fill ---")
print("      #   wptr before -> after   draws  headroom  need  wraps")
for e in edge:
    print("      %-3d %-13d -> %-6d %-6d %-9d %-5d %d"
          % (1, e["w0"], e["w1"], e["n"], e["head"], e["need"], e["wr"]))
print()
print("      fill progress lines: %d (one per 10 draws)" % len(fills))
for n, w, r, h in fills:
    print("        after %-3d draws: wptr %-6d rptr %-6d headroom %d" % (n, w, r, h))
if early:
    print("      A WRAP WAS TAKEN DURING THE FILL (%d) -- the fill's own draws" % early)
    print("      crossed the end, so the edge was never handed to arm 0.")

at_edge = edge[0]["next"]
print()
print("      --- the wrap ---")
if not wraps:
    print("      NO b531 WRAP LINE.")
else:
    print("      #   at      pad     rptr before -> after   wptr   draw after")
    for i, w in enumerate(wraps, 1):
        v = "rptr MOVED" if w["rp1"] != w["rp0"] else "rptr DID NOT MOVE"
        print("      %-2d  %-7d %-7d %-11d -> %-8d %-6d %s  (%s)"
              % (i, w["at"], w["pad"], w["rp0"], w["rp1"], w["wp"],
                 ("fences %s/4" % w["ctl"]) if w["ctl"] else "no line", v))
    print()
    print("      wraps taken:               %d" % len(wraps))
    print("      ... rptr moved:            %d" % len([w for w in wraps if w["rp1"] != w["rp0"]]))
    print("      ... draw after retired 4/4: %d" % len([w for w in wraps if w["ctl"] == "4"]))
if resy:
    print("      resync attempts (step 1 only): %d" % len(resy))
if reprog:
    print()
    print("      --- b533: the RB_CNTL/RB_BASE reprogram, the step never reached ---")
    print("      #   wptr   rptr before -> after   waited   verdict")
    for r in reprog:
        print("      %-3d %-6d %-11d -> %-8d %-8s %s"
              % (r["n"], r["wp"], r["rp0"], r["rp1"],
                 ("%d us" % r["us"]),
                 "RESET" if r["reset"] else "did NOT reset"))
if drift:
    print("      DRIFT lines: %d (must be 0)" % len(drift))

print()
print("      --- THE READING ---")
good = [w for w in wraps if w["ctl"] == "4"]
moved = [w for w in wraps if w["rp1"] != w["rp0"]]
if early:
    # The guard fired, so the reading must not fall through to "the fill did
    # not reach the edge": a wrap DID happen, it just happened inside the fill
    # rather than being handed to arm 0. Reporting the guard's own consequence
    # as "nothing was tested" would be the same mistake as b531's silent path.
    print("      A WRAP WAS TAKEN DURING THE FILL, NOT BY ARM 0. The guard that")
    print("      exists to stop the fill looping after a reset is what fired, so")
    print("      the edge was never handed to the sweep. What it does still say:")
    if moved and good:
        print("        the ring WAS re-established (rptr moved) and the draw after")
        print("        it retired 4/4 -- the mechanism works, the witness is the")
        print("        fill's next draw instead of arm 0.")
    elif moved:
        print("        the ring WAS re-established (rptr moved) but the draw after")
        print("        it did not retire 4/4 -- the first fetch after a reset fails.")
    else:
        print("        rptr did NOT move -- RB_BASE does not reset the read pointer.")
    print("      The fill's edge test should make this impossible; that it fired")
    print("      means the loop and ensure_room disagree about the same register.")
elif not at_edge:
    print("      THE FILL DID NOT REACH THE EDGE. It stopped at wptr %d with"
          % edge[0]["w1"])
    print("      %d dwords of headroom against a need of %d, so op2_c3_ensure_room"
          % (edge[0]["head"], edge[0]["need"]))
    print("      would not have wrapped. Nothing below is a test of b531.")
    print("      The arithmetic that was wrong is the draw's ADVANCE per")
    print("      submission, not the cap -- check the fill progress lines.")
elif not wraps:
    print("      THE EDGE WAS REACHED AND THE WRAP STILL DID NOT HAPPEN.")
    print("      The fill's own test said wptr %d + need %d is past %d, and"
          % (edge[0]["w1"], edge[0]["need"], edge[0]["w1"] + edge[0]["need"]))
    print("      ensure_room uses the same comparison on the same register.")
    print("      Two instruments disagreeing about one register is the finding:")
    print("      read whether arm 0 drew at all before blaming the wrap.")
else:
    if good and len(good) == len(wraps):
        print("      FIXED. The fill put the ring at the edge, the wrap")
        print("      re-established it, and the draw after retired 4/4. A wrap is")
        print("      the boot sequence applied mid-boot, not a pad.")
    elif reprog and any(r["reset"] for r in reprog):
        print("      THE READ POINTER RESET, BUT THE DRAW AFTER IT STILL FAILS.")
        print("      RB_BASE DOES reset the read pointer -- the ring was")
        print("      re-established at offset 0 -- and the stream that follows it")
        print("      still does not retire. So the wrap is not the fault and")
        print("      neither is the pointer: what fails is the first fetch after")
        print("      a reset, which is a different problem from the one b531 and")
        print("      b532 were chasing.")
    elif reprog:
        print("      RB_BASE DOES NOT RESET THE READ POINTER, AND NOW IT HAS BEEN")
        print("      MEASURED RATHER THAN INFERRED. The reprogram ran (%d times),"
              % len(reprog))
        print("      wrote RB_CNTL, RB_BASE and WPTR=0, and rptr stayed where it")
        print("      was (%d -> %d)."
              % (reprog[0]["rp0"], reprog[0]["rp1"]))
        print("      Both mechanisms for moving the read pointer are therefore")
        print("      closed by measurement: CP_RB_RPTR_WR is ignored as a pointer")
        print("      write (b462), and RB_BASE does not reset it (b533). A wrap on")
        print("      this hardware needs a SECOND RING BUFFER -- write the next")
        print("      stream into the other one and flip RB_BASE to it -- not a")
        print("      pointer reset.")
    elif s1_took and not s2:
        # THE CASE b532 ACTUALLY HIT. Step 1 writes RPTR into WPTR; at a wrap
        # WPTR already EQUALS RPTR, so the write changes nothing and the
        # read-back "confirms" it. The function then returns before RB_BASE.
        # Concluding "RB_BASE does not reset the read pointer" from this log
        # would be a conclusion about code that never ran.
        print("      THE RESYNC NEVER GOT PAST ITS FIRST STEP, so nothing about")
        print("      RB_BASE was tested. Step 1 writes RPTR into WPTR and reads it")
        print("      back -- and at a wrap WPTR already EQUALS RPTR (%d here), so"
              % (s1_took[0][2] if s1_took else 0))
        print("      the write changes nothing and the read-back confirms it. That")
        print("      is a tautology, not a test, and it returns before the")
        print("      RB_CNTL/RB_BASE reprogramming that b531 existed to measure.")
        print("      RB_BASE writes in this log: %d.  Step 1 'TOOK': %d, REFUSED: %d."
              % (len(s2), len(s1_took), len(s1_ref)))
        print("      The ring stays at its old WPTR, so every append after it says")
        print("      'ring full' and the sweep dies -- which is what the counters")
        print("      above show.")
    elif s1_ref and not s2:
        print("      STEP 1 WAS REFUSED and step 2 did not run either. The register")
        print("      would not hold RPTR, which is a different fault from a no-op")
        print("      and needs the RB_BASE path even more.")
    elif moved:
        print("      THE CP TOOK THE NEW RING BUT THE STREAM AFTER IT STILL FAILS.")
        print("      Neither the pad nor the pointer is the fault: what fails is")
        print("      the first fetch after a reset.")
    else:
        print("      RB_BASE RAN AND DID NOT RESET THE READ POINTER. Step 2 was")
        print("      reached (RB_CNTL/RB_BASE reprogrammed) and rptr still did not")
        print("      move, so a mid-boot re-establish is not a wrap on this")
        print("      hardware and the ring needs a second buffer, not a pointer.")
PY

echo
echo "    --- the draws, in the driver's words ---"
grep -a 'control into the driver' "$L" 2>/dev/null | tr -d '\r' | sed 's/^/    /' | tail -4
grep -a 'did not catch up' "$L" 2>/dev/null | tr -d '\r' | sed 's/^/    /' | head -2

echo
echo "    --- the display path, unchanged ---"
grep -a 'b512 CTL_FLUSH\|msm8916 scanout ON' "$L" 2>/dev/null | tr -d '\r' | sed 's/^/    /' | head -3

echo "    --- verdict ---"
printf '      panic lines:            %s   (MUST be 0)\n' \
    "$(grep -ac 'OP2 PANIC\|Kernel data abort' "$L" 2>/dev/null || true)"
printf '      b532 EDGE lines:        %s   (MUST be 1: the fill is one-shot)\n' \
    "$(grep -ac 'b532 EDGE: wptr' "$L" 2>/dev/null || true)"
printf '      ... said NEXT draw:     %s   (MUST be 1 for the wrap to be tested)\n' \
    "$(grep -ac 'b532 EDGE: wptr.*the NEXT draw takes the wrap' "$L" 2>/dev/null || true)"
printf '      ... said fill ran out:  %s   (b531: this was the whole failure)\n' \
    "$(grep -ac 'b532 EDGE: wptr.*the fill ran out before the edge' "$L" 2>/dev/null || true)"
printf '      fill progress lines:    %s   (one per 10 fill draws, not a count)\n' \
    "$(grep -ac 'b532 fill [0-9]* wptr' "$L" 2>/dev/null || true)"
printf '      b533 REPROGRAM lines:   %s   (0 means the RB_BASE step never ran)\n' \
    "$(grep -ac 'b533 REPROGRAM [0-9]*: RB_CNTL 0x' "$L" 2>/dev/null || true)"
printf '      ... rptr DID reset:     %s\n' \
    "$(grep -ac 'RB_BASE DOES reset the read pointer' "$L" 2>/dev/null || true)"
printf '      ... rptr did NOT reset: %s\n' \
    "$(grep -ac 'RB_BASE does NOT reset the read pointer' "$L" 2>/dev/null || true)"
printf '      ring inconsistent:      %s   (the append catching a failed reprogram)\n' \
    "$(grep -ac 'ring inconsistent' "$L" 2>/dev/null || true)"
printf '      resync step 1 TOOK:     %s   (a no-op when wptr == rptr, which is every wrap)\n' \
    "$(grep -ac 'RING RESYNC [0-9]*: wrote rptr [0-9]*, read back [0-9]* - TOOK' "$L" 2>/dev/null || true)"
printf '      resync step 1 REFUSED:  %s\n' \
    "$(grep -ac 'RING RESYNC [0-9]*: wrote rptr [0-9]*, read back [0-9]* - REFUSED' "$L" 2>/dev/null || true)"
printf '      wraps taken:            %s   (b531: 0 -- the ring never filled)\n' \
    "$(grep -ac 'b531 WRAP at' "$L" 2>/dev/null || true)"
printf '      ... CP took the ring:   %s\n' \
    "$(grep -ac 'b531 WRAP at.*the CP took it' "$L" 2>/dev/null || true)"
printf '      ... CP did NOT take it: %s\n' \
    "$(grep -ac 'b531 WRAP at.*DID NOT take' "$L" 2>/dev/null || true)"
printf '      RING RESYNC attempts:   %s\n' \
    "$(grep -ac 'b530 RING RESYNC [0-9]*: wptr' "$L" 2>/dev/null || true)"
printf '      DRIFT lines:            %s   (b530: 0 -- the register is truthful)\n' \
    "$(grep -ac 'b530 DRIFT' "$L" 2>/dev/null || true)"
printf '      control draws:          %s   (b531: 15)\n' \
    "$(grep -ac 'control into the driver' "$L" 2>/dev/null || true)"
printf '      ... of those 4/4:       %s   (b531: 15)\n' \
    "$(grep -ac 'control into the driver.*fences 4/4' "$L" 2>/dev/null || true)"
printf '      ring full:              %s   (must be 0 -- the wrap should absorb it)\n' \
    "$(grep -ac 'ring full' "$L" 2>/dev/null || true)"
printf '      did not catch up:       %s   (b531: 0)\n' \
    "$(grep -ac 'did not catch up' "$L" 2>/dev/null || true)"
echo
echo "    THE QUESTION, AND IT IS ONE: with the ring actually at its end, does"
echo "    the wrap re-establish it, and does the stream after it execute?"
echo
echo "    (screen: flash b533, bands OFF, LIVE ${LIVE_SECS}s)"
