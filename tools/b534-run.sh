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

TAG="${1:-b534}"
LIVE_SECS="${2:-480}"
RECOVERY="out/recovery-b1.img"
IMG="out/b534-b1.img"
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
    for t in "the wrap, b534" \
             "b533 REPROGRAM %u: RB_CNTL 0x%08x RB_BASE 0x%08x" \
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
    # b534 -- AND THE PAD MUST BE ABSENT. This is a new kind of check for this
    # project: every preflight so far proved a string was PRESENT, which cannot
    # distinguish a new kernel from the old one, because the old one has it too.
    # A failed build leaves the previous kernel and mkimages packages it, so
    # "the pad is gone" is the only cheap proof that this image is b534 and not
    # b533. These three strings existed ONLY inside the deleted pad path.
    for t in "b476 parts %u" "b527 PIPE at %u" "b529 WRAP PIPE"; do
        if grep -qF "$t" "$dump"; then
            echo "!! $img STILL CONTAINS the pad string \"$t\" -- the pad was"
            echo "   not deleted in this build, so this is the OLD kernel."
            echo "   Do NOT flash it."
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

echo "=== b534: always reprogram -- the gate and the pad are gone ==="
if ! preflight "$IMG"; then
    echo "!! preflight failed -- not flashing a known-wrong image"; exit 2
fi
echo "    preflight: cpus=2 + metal=2 present, bands ABSENT, op2_gpu=2047 bit"
echo "               by bit by name, SYSMEM clear, b533 REPROGRAM, b532 EDGE,"
echo "               b531 wrap; the PAD's instruments must be ABSENT (b534)"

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
echo "    rootfs: bundle present (b534 does not change it) -- system flash will be SKIPPED"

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
    if ! bash tools/flash-system-robust.sh out/ios12-root.hfs --log /tmp/b534-system.log; then
        echo "!! system flash failed."; exit 2
    fi
    wait_fastboot 180 || { echo "!! lost fastboot after the system flash"; exit 2; }
fi

echo "=== boot: flash b534, live capture ${LIVE_SECS}s ==="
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
echo "    --- does the ring keep cycling for the whole boot? ---"
python3 - "$L" <<'PY'
import re, sys

EDGE  = re.compile(r"b532 EDGE: wptr (\d+) -> (\d+) in (\d+) fill draws, "
                   r"headroom (\d+) need (\d+) wraps (\d+) - (the NEXT draw takes "
                   r"the wrap|the fill ran out before the edge)")
REPROG= re.compile(r"b533 REPROGRAM (\d+) \(([^)]*)\): wptr (\d+) rptr (\d+)")
RPLAB = re.compile(r"b533 REPROGRAM \d+ \(([^)]*)\)")
RPV   = re.compile(r"b533 REPROGRAM (\d+): RB_CNTL 0x([0-9a-f]+) RB_BASE "
                   r"0x([0-9a-f]+) wptr (\d+), rptr (\d+) -> (\d+) after "
                   r"(\d+) us - RB_BASE (DOES|does NOT) reset")
WRAP  = re.compile(r"b531 WRAP at (\d+) \((\d+) dwords of pad NOT written\): "
                   r"re-established the ring, rptr (\d+) -> (\d+) wptr (\d+)")
CTL   = re.compile(r"control into the driver's own page.*?fences (\d+)/4")
ARM   = re.compile(r"arm \d+ \[[^\]]*\] -> ok \d+ fences (\d+)/4")

edge, reprog, wraps = [], [], []
labels = set()
ctl_ok = ctl_all = arm_ok = arm_all = 0
ring_full = no_catchup = inconsistent = panics = 0

for line in open(sys.argv[1], "r", errors="replace"):
    line = line.rstrip("\r\n")
    m = EDGE.search(line)
    if m:
        g = m.groups()
        edge.append({"w0": int(g[0]), "w1": int(g[1]), "n": int(g[2]),
                     "head": int(g[3]), "need": int(g[4]), "wr": int(g[5]),
                     "next": g[6].startswith("the NEXT")})
        continue
    lab = RPLAB.search(line)
    if lab:
        labels.add(lab.group(1))
    m = RPV.search(line)
    if m:
        g = m.groups()
        reprog.append({"n": int(g[0]), "wp": int(g[3]), "rp0": int(g[4]),
                       "rp1": int(g[5]), "us": int(g[6]),
                       "reset": g[7] == "DOES"})
        continue
    m = WRAP.search(line)
    if m:
        g = m.groups()
        wraps.append({"at": int(g[0]), "pad": int(g[1]), "rp0": int(g[2]),
                      "rp1": int(g[3])})
        continue
    m = CTL.search(line)
    if m:
        ctl_all += 1
        if m.group(1) == "4":
            ctl_ok += 1
        continue
    m = ARM.search(line)
    if m:
        arm_all += 1
        if m.group(1) == "4":
            arm_ok += 1
        continue
    if "ring full" in line:
        ring_full += 1
    elif "did not catch up" in line:
        no_catchup += 1
    elif "ring inconsistent" in line:
        inconsistent += 1
    elif "OP2 PANIC" in line or "Kernel data abort" in line:
        panics += 1

if not edge:
    print("      NO b532 EDGE LINE -- the fill never ran, so the ring was never")
    print("      driven to its end and there is nothing here to read.")
    raise SystemExit(0)

print("      fill: wptr %d -> %d in %d draws, headroom %d need %d -- %s"
      % (edge[0]["w0"], edge[0]["w1"], edge[0]["n"], edge[0]["head"],
         edge[0]["need"],
         "set up the wrap" if edge[0]["next"] else "DID NOT reach the edge"))

print()
print("      wraps taken: %d   reprogram attempts: %d   rptr resets: %d"
      % (len(wraps), len(reprog), len([r for r in reprog if r["reset"]])))
if wraps:
    print("      wrap offsets: %s" % ", ".join(str(w["at"]) for w in wraps))
    print("      rptr after each: %s" % ", ".join(str(w["rp1"]) for w in wraps))
if reprog:
    lat = set(r["us"] for r in reprog)
    print("      reprogram latency: %s" % (", ".join("%d us" % u for u in sorted(lat))))

print()
print("      --- WHOLE BOOT, because there is no gate left to split it ---")
print("      control draws:          %d, of which %d at 4/4%s"
      % (ctl_all, ctl_ok,
         "  (ALL)" if ctl_all and ctl_ok == ctl_all else ""))
print("      arm verdicts:           %d, of which %d at 4/4" % (arm_all, arm_ok))
print("      ring full:              %d" % ring_full)
print("      did not catch up:       %d" % no_catchup)
print("      ring inconsistent:      %d" % inconsistent)
print("      panic lines:            %d" % panics)

print()
print("      --- THE READING ---")
if not wraps:
    print("      THE WRAP NEVER HAPPENED even though the fill set it up. Read the")
    print("      EDGE line against what ensure_room saw; that disagreement is the")
    print("      finding, not the ring.")
elif any(not r["reset"] for r in reprog):
    print("      A REPROGRAM FAILED TO RESET THE READ POINTER. b533 measured 8 of 8")
    print("      taking, so this is new: read the REPROGRAM lines for which attempt")
    print("      and what RPTR held before it.")
elif panics:
    print("      PANIC. The ring cycled but something else broke; read the panic.")
elif ctl_all and ctl_ok == ctl_all and ring_full == 0 and no_catchup == 0:
    print("      THE RING CYCLES FOR THE WHOLE BOOT. %d wraps, every one taking the"
          % len(wraps))
    print("      read pointer to 0 in %s, and not one control draw or arm failed:"
          % (", ".join("%d us" % u for u in sorted(set(r["us"] for r in reprog)))))
    print("      %d of %d control draws at 4/4, %d of %d arm verdicts at 4/4,"
          % (ctl_ok, ctl_all, arm_ok, arm_all))
    print("      ring full 0, did not catch up 0. The gate and the pad were the")
    print("      only things standing between this port and a ring that wraps.")
elif ring_full == 0 and no_catchup == 0:
    print("      THE RING DID NOT FILL, but not every draw retired (%d of %d)."
          % (ctl_ok, ctl_all))
    print("      That is a draw-side fault, not a ring one -- the wrap is working.")
else:
    print("      THE RING STILL WEDGES: ring full %d, did not catch up %d, draws"
          % (ring_full, no_catchup))
    print("      %d of %d at 4/4." % (ctl_ok, ctl_all))
    if labels and all("b534" in l for l in labels):
        if len(reprog) == 8 and len(wraps) > 8:
            print("      THE CALL-SITE GATE IS GONE, BUT THE REPROGRAM STILL")
            print("      STOPPED AFTER 8: %d wraps produced only %d reprogram"
                  % (len(wraps), len(reprog)))
            print("      verdicts, so attempts 9 onward did no writes at all while")
            print("      ring_wrap still returned 1 and still said 're-established")
            print("      the ring'. The gate b534 removed from the call site was")
            print("      still inside op2_c3_ring_reprogram(). Same fault, one")
            print("      level deeper, and the next change is to move that counter")
            print("      from the WRITES to the PRINTING.")
        else:
            print("      The pad is gone and both gates are gone in this image, so")
            print("      whatever is left is NOT the wrap mechanism this project has")
            print("      been chasing -- and it is the next thing to find.")
    else:
        print("      BUT this image is NOT b534: its reprogram label reads %s."
              % (", ".join(sorted(labels)) if labels else "(no label)"))
        print("      That label still carries a gate, so a wedge here is the gate")
        print("      falling through to the pad, not a new fault.")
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
printf '      ... said NEXT draw:     %s   (MUST be 1, or the wrap was not set up)\n' \
    "$(grep -ac 'b532 EDGE: wptr.*the NEXT draw takes the wrap' "$L" 2>/dev/null || true)"
printf '      b533 REPROGRAM lines:   %s   (one per wrap -- no gate now)\n' \
    "$(grep -ac 'b533 REPROGRAM [0-9]*: RB_CNTL 0x' "$L" 2>/dev/null || true)"
printf '      ... rptr DID reset:     %s   (b533: 8 of 8)\n' \
    "$(grep -ac 'RB_BASE DOES reset the read pointer' "$L" 2>/dev/null || true)"
printf '      ... rptr did NOT reset: %s   (MUST be 0)\n' \
    "$(grep -ac 'RB_BASE does NOT reset the read pointer' "$L" 2>/dev/null || true)"
printf '      ... label says b534:    %s   (proves THIS build, not b533)\n' \
    "$(grep -ac 'REPROGRAM [0-9]* (the wrap, b534)' "$L" 2>/dev/null || true)"
printf '      wraps taken:            %s   (b533: 8, then the gate stopped it)\n' \
    "$(grep -ac 'b531 WRAP at' "$L" 2>/dev/null || true)"
printf '      control draws:          %s   (b533: 403)\n' \
    "$(grep -ac 'control into the driver' "$L" 2>/dev/null || true)"
printf '      ... of those 4/4:       %s   (b533: 358 of 403)\n' \
    "$(grep -ac 'control into the driver.*fences 4/4' "$L" 2>/dev/null || true)"
printf '      ring full:              %s   (MUST be 0 -- the pad is gone)\n' \
    "$(grep -ac 'ring full' "$L" 2>/dev/null || true)"
printf '      did not catch up:       %s   (MUST be 0)\n' \
    "$(grep -ac 'did not catch up' "$L" 2>/dev/null || true)"
printf '      ring inconsistent:      %s   (MUST be 0)\n' \
    "$(grep -ac 'ring inconsistent' "$L" 2>/dev/null || true)"
printf '      PAD lines (must be 0):  %s   (b476 parts + b527 PIPE + b529 PIPE)\n' \
    "$(grep -ac 'b476 parts\|b527 PIPE at\|b529 WRAP PIPE' "$L" 2>/dev/null || true)"
echo
echo "    THE QUESTION: with no gate and no pad, does the ring keep cycling for"
echo "    the whole boot -- and does every draw keep retiring?"
echo
echo "    (screen: flash b534, bands OFF, LIVE ${LIVE_SECS}s)"
