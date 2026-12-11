#!/bin/bash
#
# b536: THE BIND IN A SUBMISSION THAT CONTAINS NO DRAW
#
# WHERE F4b-2a STANDS (docs/11 7.21-30)
#
#   The FS stage executes. The program it executes is kIr3FsProbe at offset 0 of
#   fShaderFsVirt, and a DRAW CANNOT REPLACE IT: b517-b521 excluded five
#   mechanisms one variable each, and b522 showed the page cannot be rewritten
#   either, because this GPU caches its fetches per ADDRESS. Constants ARE
#   re-read per draw. The program enters the SP's store at BIND time.
#
#   Which leaves two routes, and this boot takes the first: a bind in a
#   submission that contains NO DRAW.
#
# WHY THAT CONFIGURATION HAS NEVER BEEN TRIED
#
#   A306_D4_BIND_IN_DRAW is 0, so op2_c3_shader_bind() has only ever been
#   emitted in two places:
#
#     stage 2b   the INIT stream -- no draw, but before the pipe had ever run;
#     arm 13     inside a drawing submission -- b520/b521, where it wedged the
#                CP at fences 0/4 and left every later draw at 0/0.
#
#   The configuration a real driver uses -- the bind on its own, retiring on its
#   own fences, with the draw arriving in the NEXT submission -- is the one
#   nobody has run.
#
# THE CHANGE, AND IT IS ONE
#
#   Arm 14 = arm 3's BYTES, delivered in a different SUBMISSION. Same
#   OBJ_OFFSET 0, same OBJ_START = the FS's own page, same kIr3CopyConst in the
#   block-6 upload, same page contents (the addressing comes from the same
#   condition in op2_c3_shader_bind, and drawInto emits nothing FS-related for
#   arm 14). Arm 3 measured the address inside the draw and the box stayed
#   white. Arm 14 moves only where the stream ends.
#
#   The bind is issued in drawInto() as its own append + its own four fences
#   (status dwords 36..39, clear of C3S's 16..23 and the draw's 32..35), waits
#   for them, and only then does the draw append. Capped at four bind-only
#   submissions, because gOP2FsWhere keeps the last arm's value for the rest of
#   the boot and every later control draw would otherwise re-bind the FS.
#
# WHY ALL THREE COLOURS ARE READABLE
#
#   The FS page carries the name-selected program (fo2 -> 0.25) and the upload
#   carries kIr3CopyConst (0.5), and they deliberately DIFFER -- b515's rule.
#
#     0xffffffff   the bind loaded nothing even alone. The program in the SP is
#                  not reachable by any bind this driver can issue; the route
#                  left is "select at INIT".
#     0x40404040   THE BIND LOADED, and the SP read the PAGE copy.
#     0x80808080   THE BIND LOADED, and the SP read the UPLOAD copy.
#
#   White is the value already on screen, so it is the one outcome that can pass
#   with nothing having happened -- and it is the one that says stop binding.
#
# THE SECOND INSTRUMENT, AND WHAT IT CANNOT SAY
#
#   SP_FS_OBJ_OFFSET and OBJ_START are read back after the bind. They answer
#   "did the CP execute the bind's register writes" without asking the pipe
#   anything. They cannot answer "was the program loaded" -- only the draw can.
#   If the bind retires 4/4 and the readback shows 0x80000000 while the box
#   stays white, then the packets ran and the load did not, which is a different
#   fault from "the bind never executed".
#
# A PLUGIN CHANGE, SO A FULL SYSTEM FLASH
#
#   This round edits OP2Metal.m (16 slots, the guard moves to 14, the new arm is
#   15 and LAST because it is the one that can wedge). SKIP_ROOTFS is therefore
#   refused, not defaulted: an unchanged bundle on the device would run the
#   b535 arm table and measure nothing while looking like a failure.
#
# THE CMDLINE IS b520's, BYTE FOR BYTE (247 B)
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b536}"
LIVE_SECS="${2:-540}"
RECOVERY="out/recovery-b1.img"
IMG="out/b536-b1.img"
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

SHOW='b536 BIND-ONLY\|BIND ALONE, THEN DRAW\|b533 REPROGRAM\|b531 WRAP\|b532 EDGE\|control into the driver\|ring full\|did not catch up\|OP2 FB: b512\|panic\|OP2 METAL: plugin loaded'

preflight() {
    local img="$1" bad=0 dump=/tmp/b536-preflight.strings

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
    # cpus=2 is LOAD-BEARING: without it CPUs 2 and 3 come up and the phone
    # hard-resets at ~6 s with the serial cut mid-word and no panic line.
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
            echo "!! op2_gpu=$gpuarg but b513 ran $want"
            bad=1
        fi
        if (( gpuarg & (1<<12) )); then
            echo "!! op2_gpu=$gpuarg sets SYSMEM -- that kills the boot at ~4.5 s"
            bad=1
        fi
    fi

    # THIS ROUND'S DELIVERABLES. A failed build leaves the OLD kernel and
    # mkimages packages it, so PRESENT is not enough -- the tag that only this
    # build carries must be there, and b535's tag must be GONE.
    for t in "the wrap, b536" \
             "b536 BIND-ONLY %u: %u dwords at %u, fences %u/4" \
             "the bind retired with no draw in its submission" \
             "the bind DID NOT retire - it wedges on its own" \
             "b536 BIND-ONLY %u readback: FS objoff 0x%08x objstart" \
             "b533 REPROGRAM %u: RB_CNTL 0x%08x RB_BASE 0x%08x" \
             "RB_BASE DOES reset the read pointer" \
             "b532 EDGE: wptr %u -> %u in %u fill" \
             "b531 WRAP at %u (%u dwords of" \
             "b526 WRAP draw" "b526 ring draw" \
             "ARM where %u prog %u" \
             "ca_uber_fragment_lp0_cp0_fo2" \
             "b512 CTL_FLUSH=0x%08x (all blocks" \
             "msm8916 scanout ON %ux%u stride=%u"; do
        if ! grep -qF "$t" "$dump"; then
            echo "!! $img is missing the required string \"$t\" -- the build"
            echo "   did not take. Do NOT flash it."
            bad=1
        fi
    done
    # THE NEGATIVE SIDE: b535's build tag existed only in the b535 kernel.
    for t in "the wrap, b535"; do
        if grep -qF "$t" "$dump"; then
            echo "!! $img STILL CONTAINS \"$t\" -- this is the OLD kernel."
            echo "   Do NOT flash it."
            bad=1
        fi
    done
    # And the pad's instruments must still be absent (deleted in b534).
    for t in "b476 parts %u" "b527 PIPE at %u" "b529 WRAP PIPE"; do
        if grep -qF "$t" "$dump"; then
            echo "!! $img still contains the deleted pad string \"$t\"."; bad=1
        fi
    done
    return $bad
}

echo "=== b536: the bind with no draw in its submission ==="
if ! preflight "$IMG"; then
    echo "!! preflight failed -- not flashing a known-wrong image"; exit 2
fi
echo "    preflight: b536 tag present, b535 tag ABSENT, pad strings ABSENT,"
echo "               cpus=2 + metal=2 present, op2_gpu=2047 with SYSMEM clear"

if [[ -n "$(diskutil info /dev/disk8 2>/dev/null | awk -F': *' '/Mount Point/ {print $2}')" ]]; then
    echo "!! out/ios12-root.hfs is still mounted -- unmount it first:"
    echo "     diskutil unmount /Volumes/root"
    exit 2
fi

# A PLUGIN CHANGE ALWAYS NEEDS THE ROOTFS FLASHED. SKIP_ROOTFS is refused, not
# defaulted: an unchanged bundle would run b535's 15-slot arm table.
SKIP_ROOTFS="${SKIP_ROOTFS:-0}"
if [[ "$SKIP_ROOTFS" == "1" ]]; then
    echo "!! SKIP_ROOTFS=1 is NOT valid for b536: op2metal changed this round."
    echo "   The bundle on the device would be b535's, with no arm 15 in it,"
    echo "   and this boot would measure nothing while looking like a failure."
    exit 2
fi
for s in "BIND ALONE, THEN DRAW (b536)" "GUARD fo9 (refused by name)" \
         "F4b-2a: arm %u" "REFUSED BY NAME (correct)"; do
    if ! LC_ALL=C grep -qaF "$s" out/ios12-root.hfs; then
        echo "!! out/ios12-root.hfs does not contain the b536 bundle (no \"$s\")."
        echo "   Run tools/op2metal/build.sh then tools/op2metal/install-rootfs.sh."
        exit 2
    fi
done
echo "    rootfs: b536 bundle present, unmounted -- a FULL flash is required"

echo "=== waiting for fastboot (up to ${WAIT_SECS:-900}s) ==="
if ! wait_fastboot "${WAIT_SECS:-900}"; then
    echo "!! no fastboot after ${WAIT_SECS:-900}s -- nothing flashed, nothing captured"
    exit 2
fi
echo "    fastboot is up"

echo "=== flashing the system partition ($(du -h out/ios12-root.hfs | cut -f1)) ==="
if ! bash tools/flash-system-robust.sh out/ios12-root.hfs --log /tmp/b536-system.log; then
    echo "!! system flash failed."; exit 2
fi
wait_fastboot 180 || { echo "!! lost fastboot after the system flash"; exit 2; }

echo "=== boot: flash b536, live capture ${LIVE_SECS}s ==="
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
echo "    --- the bind, on its own fences ---"
python3 - "$L" <<'PY'
import re, sys

BIND = re.compile(r"b536 BIND-ONLY (\d+): (\d+) dwords at (\d+), fences (\d+)/4, "
                  r"wrap (\d+), rptr (\d+) wptr (\d+) -- (.+)$")
READ = re.compile(r"b536 BIND-ONLY (\d+) readback: FS objoff 0x([0-9a-f]{8}) "
                  r"objstart 0x([0-9a-f]{8}) \(page 0x([0-9a-f]{8})\)")
FULL = re.compile(r"b536 BIND-ONLY (\d+): stream is (\d+) dwords but was sized "
                  r"(\d+) \(start (\d+)\) - NOT submitted")
RINGF= re.compile(r"b536 BIND-ONLY (\d+): ring full \(need (\d+)\) - NOT submitted")

text = open(sys.argv[1], "r", errors="replace").read()
lines = text.splitlines()

binds, reads, full, ringf = [], {}, [], []
for ln in lines:
    m = BIND.search(ln)
    if m:
        binds.append(tuple(int(x) for x in m.groups()[:7]) + (m.group(8),))
    m = READ.search(ln)
    if m:
        reads[int(m.group(1))] = (m.group(2), m.group(3), m.group(4))
    m = FULL.search(ln)
    if m:
        full.append(tuple(int(x) for x in m.groups()))
    m = RINGF.search(ln)
    if m:
        ringf.append(tuple(int(x) for x in m.groups()))

if not binds and not full and not ringf:
    print("      NO b536 BIND-ONLY LINE AT ALL.")
    print("      The arm never reached drawInto with gOP2FsWhere == 14, or the")
    print("      submission returned before it. Read the arm table: did arm 15")
    print("      run, and did it run BEFORE the log ended?")
else:
    for (n, dw, start, fences, wrap, rptr, wptr, verdict) in binds:
        print("      bind %u: %u dwords at %u, fences %u/4, wrap %u, "
              "rptr %u wptr %u" % (n, dw, start, fences, wrap, rptr, wptr))
        print("               %s" % verdict.strip())
        if n in reads:
            off, st, page = reads[n]
            print("               readback objoff 0x%s objstart 0x%s (page 0x%s)"
                  % (off, st, page))
        else:
            print("               readback line ABSENT -- the register read "
                  "did not return (or faulted)")
    for (n, dw, sized, start) in full:
        print("      bind %u NOT SUBMITTED: stream %u dwords, sized %u, at %u"
              % (n, dw, sized, start))
    for (n, need) in ringf:
        print("      bind %u NOT SUBMITTED: ring full, need %u" % (n, need))

ARM = re.compile(r"F4b-2a: arm (\d+) \[([^\]]+)\] -> ok (\d+) fences (\d+)/4 "
                 r"changed (\d+)/(\d+) first 0x([0-9a-f]{8}) (CHANGED|UNCHANGED)")
arm15 = None
for ln in lines:
    m = ARM.search(ln)
    if m and int(m.group(1)) == 15:
        arm15 = m

print()
print("    --- arm 15, the draw that follows the bind ---")
if arm15 is None:
    print("      arm 15 DID NOT REPORT. Either the sweep stopped before it --")
    print("      the guard is slot 14 and arm 15 is last -- or the boot ended.")
    print("      A wedge in an earlier arm deletes every later measurement;")
    print("      check whether arms 0..13 and the guard reported.")
else:
    ok, fences, changed, total, first = (int(arm15.group(3)), int(arm15.group(4)),
                                         int(arm15.group(5)), int(arm15.group(6)),
                                         arm15.group(7))
    print("      fences %u/4, changed %u/%u, first 0x%s, %s"
          % (fences, changed, total, first, arm15.group(8)))
    print()
    if fences != 4:
        print("      THE DRAW DID NOT RETIRE (%u/4). Read the BIND-ONLY fences"
              % fences)
        print("      above: if they were 4/4, the bind retired and the DRAW")
        print("      failed on state the bind left behind; if they were < 4, the")
        print("      bind wedges on its own and the draw never got a pipe.")
    elif first == "40404040":
        print("      THE BIND LOADED THE PROGRAM. 0x40404040 is kIr3MovQuarter --")
        print("      the PAGE copy -- and it cannot be inherited from the white")
        print("      this port has drawn since b343. A bind in a submission with")
        print("      NO DRAW is what delivers the program to the SP. F4b-2a's")
        print("      remaining work is the NAME -> program path, not the load.")
    elif first == "80808080":
        print("      THE BIND LOADED THE PROGRAM, and the SP took the UPLOAD")
        print("      copy (kIr3CopyConst, 0.5), not the page. Also a win, and it")
        print("      says WHICH copy the store holds -- which b515 could not.")
    elif first == "ffffffff":
        print("      THE BIND LOADED NOTHING, EVEN ALONE. White is the value")
        print("      already on screen, so this is the one outcome that can be")
        print("      true with nothing having happened -- but the bind's own")
        print("      fences above say whether it ran. If they are 4/4, the")
        print("      packets executed and the load did not, and the route left")
        print("      is to select the program AT INIT.")
    else:
        print("      AN UNEXPECTED VALUE. Neither white, nor the page's 0.25, nor")
        print("      the upload's 0.5. Read it before building on it.")

print()
print("    --- the ring and the rest of the boot ---")
def count(pat, flags=0):
    return len(re.findall(pat, text, flags))
ctl = re.findall(r"control into the driver's own page 0x[0-9a-f]+: fences (\d)/4", text)
print("      control draws:          %d, of which %d at 4/4"
      % (len(ctl), sum(1 for c in ctl if c == "4")))
print("      arm verdicts:           %d" % count(r"F4b-2a: arm \d+ \["))
print("      ring full:              %d" % count(r"ring full"))
print("      did not catch up:       %d" % count(r"did not catch up"))
print("      wraps taken:            %d" % count(r"b531 WRAP at"))
print("      panic lines:            %d" % count(r"(?i)panic"))
print()
if count(r"(?i)panic") == 0 and count(r"ring full") == 0:
    print("      The ring is not the story this boot. Nothing about the wrap")
    print("      gate is being re-litigated here: 540/540 in b535 settled it.")
PY

echo
echo "    --- the draws, in the driver's words ---"
grep -a "F4b-2a: arm 1[45]\|b536 BIND-ONLY\|F4b-2a: fo9" "$L" 2>/dev/null | tr -d '\r' | sed 's/^/    /' | head -12

echo
echo "    --- verdict ---"
printf "      panic lines:            %s   (MUST be 0)\n" "$(grep -acF 'panic' "$L" || true)"
printf "      b536 BIND-ONLY lines:   %s   (MUST be >= 1: the arm reached drawInto)\n" "$(grep -acF 'b536 BIND-ONLY' "$L" || true)"
printf "      ... bind retired 4/4:   %s   (of the above)\n" "$(grep -acF 'fences 4/4' "$L" || true)"
printf "      ... bind did NOT:       %s   (MUST be 0, or it wedges alone)\n" "$(grep -acF 'the bind DID NOT retire' "$L" || true)"
printf "      arm 15 reported:        %s   (MUST be 1)\n" "$(grep -acF 'arm 15 [BIND ALONE' "$L" || true)"
printf "      arm 15 first 0x4040:    %s   (the PAGE copy -- the win)\n" "$(grep -acF 'arm 15 [BIND ALONE' "$L" | grep -acF 'first 0x40404040' || true)"
printf "      arm 15 first 0x8080:    %s   (the UPLOAD copy -- also a win)\n" "$(grep -acF 'arm 15 [BIND ALONE' "$L" | grep -acF 'first 0x80808080' || true)"
printf "      arm 15 first 0xffff:    %s   (loaded nothing even alone)\n" "$(grep -acF 'arm 15 [BIND ALONE' "$L" | grep -acF 'first 0xffffffff' || true)"
printf "      control draws 4/4:      %s   (MUST stay full: the ring is not at issue)\n" "$(grep -acF "control into the driver's own page" "$L" || true)"
printf "      ring full:              %s   (MUST be 0)\n" "$(grep -acF 'ring full' "$L" || true)"

echo
echo "    THE QUESTION: with the bind in a submission that contains no draw,"
echo "    does the program reach the SP -- and if it does, which copy did the"
echo "    SP take?"
echo
echo "    (screen: flash b536, bands OFF, LIVE ${LIVE_SECS}s)"
