#!/bin/bash
#
# b527: WHERE THE PIPE GOES BUSY -- AND `CP_ME_CNTL = 0` COMES OUT OF THE WRAP
#
# WHAT b526 SETTLED (docs/11 7.33)
#
#   The pad's SHAPE is innocent. b526 padded to an even length and put a
#   one-dword NOP in the ring's last dword -- verified in the log as
#   `zpad 1008 last 0xc0001000`, zero remaining zeros -- and the wrap draw
#   failed byte for byte as before:
#
#     RPTR=151 WPTR=151 start=0, control fences 0/4 first 0xcdcdcdcd,
#     parked at CP_WAIT_FOR_IDLE, then WPTR=74244 and "ring full" x969.
#
#   So "the pad desyncs the CP" is REFUTED. Alignment was a real defect and it
#   is fixed; it was never the wedge.
#
# WHAT IS LEFT, AND WHY THIS BOOT SEPARATES THE TWO
#
#   Two things about the wrap have never been measured:
#
#     the pad's EFFECT   ~504 TYPE-0 packets, each a write of 0 to CP register
#                        0, executed one at a time immediately before a 3D
#                        draw. "The pad is well formed" says nothing about
#                        what executing it does to the pipe.
#
#     CP_ME_CNTL = 0     b444's "the unhalt is the enable", kept by b456 after
#                        the halt was removed. The comment above it has called
#                        it the prime suspect since b460 and nothing has ever
#                        read the register across it.
#
#   A3XX_RBBM_STATUS reports the 3D pipe (CP_NRT_BUSY) separately from the CP
#   (CP_ME_BUSY), and this driver already decodes it. Five snapshots, at the
#   five points the wrap already times:
#
#     st0  on entry, before the pad      st3  after WPTR = 0, the commit
#     st1  after the pad + dcache flush  st4  after the drain poll
#     st2  after wait_idle
#
#   st0/st1 cannot accuse the pad: WPTR is still the old head and RPTR has
#   caught up to it, so work is zero and the CP has not walked the pad yet.
#   The pad becomes work only when WPTR goes to 0 -- so st4 is the pad's
#   verdict, and it is the one number this boot exists for.
#
# THE WRITE COMES OUT IN THE SAME BOOT, AND THAT DOES NOT CONFOUND IT
#
#   me[0] is read on entry, me[1] after the write's old site, me[2] after the
#   commit. HALT is bit 28. If me[0] has bit 28 clear there was nothing to
#   re-enable, the removal is provably the removal of an inert write, and this
#   boot is instrumentation only -- b525's shape. If bit 28 is SET then the ME
#   really was halted at wrap time, the removal is the experiment, and me[] is
#   its evidence. One boot answers both ways, and the log says which it was.
#
#   The string "no-me-write" exists only in the format string that sits where
#   the write was. Preflight greps for it, so a stale image cannot be read as a
#   result -- the same discipline that caught b519.
#
# WHAT EACH ANSWER MEANS
#
#   st4 busy, wrap draw still 0/4
#       -> THE PAD IS GUILTY. Walking 1009 dwords of TYPE-0 register-0 writes
#          leaves the 3D pipe busy; CP_ME_CNTL was never in the argument.
#          b528 replaces the pad with a type-2 skip (never reaches the decoder)
#          and keeps everything else.
#   st4 idle, wrap draw still 0/4 and parked
#       -> THE PAD IS EXONERATED, and so is the commit: the CP sat at ring
#          offset 0 with work = 0 and the pipe idle, and the wedge happens in
#          the NEXT stream. b528 then asks what a draw sees at offset 0 that it
#          does not see at offset 15375.
#   st4 idle, wrap draw 4/4, more than one wrap
#       -> FIXED. The ME restart was the cause. The ring cycles and the pipe
#          survives past draw 40 for the first time.
#   st0 or st1 busy
#       -> the wrap is being taken with the pipe already working, i.e. the
#          previous draw's fence landed before its pipe drained. That reframes
#          the whole thing and the pad is not the fault.
#   no PIPE line at all
#       -> the boot never wrapped. Nothing was tested; say so.
#
# KERNEL-ONLY, SO NO SYSTEM FLASH
#
#   SKIP_ROOTFS defaults to 1, legitimate because the full system flash
#   completed (40 OKAY, 183.6 s). The plugin bundle is unchanged this round and
#   is verified by string below.
#
# THE CMDLINE IS b520's, BYTE FOR BYTE (247 B)
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b527}"
LIVE_SECS="${2:-480}"
RECOVERY="out/recovery-b1.img"
IMG="out/b527-b1.img"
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

SHOW='b527 PIPE\|b526 WRAP draw\|parked at CP_WAIT_FOR_IDLE\|NO SURFACE VERDICT\|ring full\|did not catch up\|OP2 METAL: F4b-2a: arm 0 \|OP2 KMD: F4b-2a fs\|OP2 FB: b512\|OP2 FB: msm8916 scanout\|booted to homescreen\|panic\|Panic\|published AGXAccelerator\|OP2 METAL: plugin loaded'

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

    # THIS ROUND'S DELIVERABLES. "no-me-write" is the one that matters: it is a
    # literal in the format string that sits where CP_ME_CNTL = 0 used to be,
    # so its presence is the only cheap proof this image carries the removal
    # and not b526's kernel.
    for t in "b527 PIPE at %u st0 %08x" \
             "b527 PIPE names at %u no-me-write" \
             "b524 surface" \
             "ARM where %u prog %u" \
             "ca_uber_fragment_lp0_cp0_fo2"; do
        if ! grep -qF "$t" "$dump"; then
            echo "!! $img is missing the b527 string \"$t\" -- the kernel build"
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

echo "=== b527: the pipe across the wrap; CP_ME_CNTL = 0 removed ==="
if ! preflight "$IMG"; then
    echo "!! preflight failed -- not flashing a known-wrong image"; exit 2
fi
echo "    preflight: cpus=2 + metal=2 present, bands ABSENT, op2_gpu=2047 bit"
echo "               by bit by name, SYSMEM clear, b527 PIPE strings, the"
echo "               no-me-write marker, b524's guard, F4b-2a names"

if [[ -n "$(diskutil info /dev/disk8 2>/dev/null | awk -F': *' '/Mount Point/ {print $2}')" ]]; then
    echo "!! out/ios12-root.hfs is still mounted -- unmount it first:"
    echo "     diskutil unmount /Volumes/root"
    exit 2
fi

# b527 DOES NOT CHANGE THE PLUGIN, so the bundle already on the device is the
# right one. Legitimate ONLY because b520's full system flash completed
# (40 OKAY, 183.6 s); the bundle is still verified by string below.
SKIP_ROOTFS="${SKIP_ROOTFS:-1}"
for s in "F4b-2a: arm %u" "REFUSED BY NAME (correct)" "ca_uber_fragment_lp0_cp0_fo2"; do
    if ! LC_ALL=C grep -qaF "$s" out/ios12-root.hfs; then
        echo "!! out/ios12-root.hfs does not contain the b520 bundle (no \"$s\")."
        echo "   Run tools/op2metal/build.sh then tools/op2metal/install-rootfs.sh."
        exit 2
    fi
done
echo "    rootfs: bundle present (b527 does not change it) -- system flash will be SKIPPED"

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
    if ! bash tools/flash-system-robust.sh out/ios12-root.hfs --log /tmp/b527-system.log; then
        echo "!! system flash failed."; exit 2
    fi
    wait_fastboot 180 || { echo "!! lost fastboot after the system flash"; exit 2; }
fi

echo "=== boot: flash b527, live capture ${LIVE_SECS}s ==="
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

echo "    --- the raw snapshots ---"
grep -a 'b527 PIPE' "$L" 2>/dev/null | tr -d '\r' | sed 's/^/    /' | head -10
if ! grep -aq 'b527 PIPE at' "$L" 2>/dev/null; then
    echo "    NONE -- the boot never wrapped, so nothing was tested"
fi

echo
echo "    --- the pipe at each of the wrap's five points, decoded ---"
python3 - "$L" <<'PY'
import re, sys

# The bit names are OP2GPU8916.cpp's op2_rbbm_bit_name() table, verbatim. A
# register decoded by hand is a register read wrong, so the names come from the
# same list the driver prints rather than from a second opinion.
BITS = ["HI", "CP_ME", "CP_PFP", None, None, None, None, None,
        None, None, None, None, None, None, "CP_NRT", "VBIF",
        "TSE", "RAS", "RB", "PC_DCALL", "PC_VSD", "VFD", "VPC", "UCHE",
        "SP", "TPL1", "MARB", "VSC", "ARB", "HLSQ", "GPU_NOHC", "GPU"]

def names(v):
    out = [BITS[b] for b in range(32) if (v >> b) & 1 and BITS[b]]
    return ",".join(out) if out else "none"

PIPE = re.compile(r"b527 PIPE at (\d+) st0 ([0-9a-f]{8}) st1 ([0-9a-f]{8}) "
                  r"st2 ([0-9a-f]{8}) st3 ([0-9a-f]{8}) st4 ([0-9a-f]{8}) "
                  r"me ([0-9a-f]{8}) ([0-9a-f]{8}) ([0-9a-f]{8})")
CTL = re.compile(r"control into the driver.*?fences (\d+)/(\d+).*?first (\S+)")

rows, cur = [], None
with open(sys.argv[1], "r", errors="replace") as fh:
    for line in fh:
        line = line.rstrip("\r\n")
        m = PIPE.search(line)
        if m:
            g = m.groups()
            cur = {"at": int(g[0]), "st": [int(x, 16) for x in g[1:6]],
                   "me": [int(x, 16) for x in g[6:9]], "ctl": None}
            rows.append(cur)
            continue
        if cur is not None and cur["ctl"] is None:
            c = CTL.search(line)
            if c:
                cur["ctl"] = (int(c.group(1)), int(c.group(2)), c.group(3))

if not rows:
    print("      no PIPE line in the log -- nothing to decode")
    raise SystemExit(0)

LABEL = ["st0 entry    ", "st1 after pad", "st2 after wait",
         "st3 after WPTR=0", "st4 after drain"]

for r in rows:
    print("      wrap at %d" % r["at"])
    for i, lab in enumerate(LABEL):
        print("        %s  0x%08x  %s" % (lab, r["st"][i], names(r["st"][i])))
    halt = ["HALT" if (m >> 28) & 1 else "run" for m in r["me"]]
    print("        me         0x%08x 0x%08x 0x%08x   (%s, %s, %s)"
          % (r["me"][0], r["me"][1], r["me"][2], halt[0], halt[1], halt[2]))
    if r["ctl"]:
        print("        that draw's control: fences %d/%d first %s"
              % r["ctl"])
    else:
        print("        that draw's control: NO LINE -- it never reached the "
              "driver's report")
    print()

# The reading. One statement per branch of the header's table, and the first
# that applies wins -- so the log cannot be read two ways.
for r in rows:
    st = r["st"]
    ctl = r["ctl"]
    if st[0] or st[1]:
        print("      READING: the wrap was taken with the pipe ALREADY busy "
              "(st0 0x%08x st1 0x%08x)." % (st[0], st[1]))
        print("               The previous draw's fence landed before its pipe "
              "drained; the pad is not the fault.")
    elif st[2]:
        print("      READING: the CP is idle (st2 read after wait_idle) and the "
              "pipe is still up (%s)." % names(st[2]))
        print("               A wrap committed into a draining pipe -- that is "
              "the window the halt used to cover.")
    elif st[4]:
        print("      READING: THE PAD IS GUILTY. st4 (after the drain, with all "
              "1009 pad dwords behind the CP) is %s." % names(st[4]))
        print("               Walking the TYPE-0 register-0 pad left the 3D "
              "pipe busy; CP_ME_CNTL was never in the argument.")
    elif ctl and ctl[0] < ctl[1]:
        print("      READING: THE PAD IS EXONERATED AND SO IS THE COMMIT. "
              "st4 is none -- the pad was walked and the pipe went idle -- and "
              "the draw still retired %d/%d." % (ctl[0], ctl[1]))
        print("               The wedge is in the NEXT stream, not the wrap.")
    elif ctl:
        print("      READING: FIXED. st4 none and that draw retired %d/%d. "
              "The ME restart was the cause." % (ctl[0], ctl[1]))
    else:
        print("      READING: st4 is none, so the pad executed cleanly -- but "
              "the draw never reported, so the outcome is unknown.")
PY

echo
echo "    --- where the pipe stopped, in the driver's words ---"
if grep -aq 'parked at CP_WAIT_FOR_IDLE' "$L" 2>/dev/null; then
    grep -a 'parked at CP_WAIT_FOR_IDLE' "$L" 2>/dev/null | tr -d '\r' \
        | sed 's/^/    /' | head -2
else
    echo "    none -- the pipe did not park at idle anywhere in this boot"
fi
grep -a 'ring full\|did not catch up' "$L" 2>/dev/null | tr -d '\r' \
    | sed 's/^/    /' | head -3

echo
echo "    --- the display path, unchanged ---"
grep -a 'b512 CTL_FLUSH\|msm8916 scanout ON' "$L" 2>/dev/null | tr -d '\r' | sed 's/^/    /' | head -3

echo
echo "    --- everything else ---"
grep -a "$SHOW" "$L" 2>/dev/null | tr -d '\r' | sed 's/^/    /' | head -10

echo "    --- verdict ---"
N_PIPE=$(grep -ac 'b527 PIPE at' "$L" 2>/dev/null || true)
N_ST4_IDLE=$(grep -a 'b527 PIPE at' "$L" 2>/dev/null | grep -ac ' st4 00000000 ' || true)
N_HALT=$(grep -a 'b527 PIPE at' "$L" 2>/dev/null | grep -ac ' me 1[0-9a-f]\{7\} ' || true)
printf '      panic lines:          %s   (MUST be 0)\n' \
    "$(grep -ac 'OP2 PANIC\|Kernel data abort' "$L" 2>/dev/null || true)"
printf '      wraps taken:          %s   (b525 and b526: 1 each)\n' "${N_PIPE:-0}"
printf '      st4 idle:             %s   (the pad was walked and the pipe went idle)\n' \
    "${N_ST4_IDLE:-0}"
printf '      st4 busy:             %s   (wraps minus idle -- nonzero means pad guilty)\n' \
    "$(( ${N_PIPE:-0} - ${N_ST4_IDLE:-0} ))"
printf '      me HALT set on entry: %s   (0 = the removed write had nothing to re-enable)\n' \
    "${N_HALT:-0}"
printf '      parked at idle:       %s   (b526: 2.  Must be 0 if the wrap was it)\n' \
    "$(grep -ac 'parked at CP_WAIT_FOR_IDLE' "$L" 2>/dev/null || true)"
printf '      NO SURFACE VERDICT:   %s   (b526: 2)\n' \
    "$(grep -ac 'NO SURFACE VERDICT' "$L" 2>/dev/null || true)"
printf '      ring full:            %s   (b526: 969.  Must be 0 for a live ring)\n' \
    "$(grep -ac 'ring full' "$L" 2>/dev/null || true)"
printf '      control draws:        %s\n' \
    "$(grep -ac 'control into the driver' "$L" 2>/dev/null || true)"
printf '      ... of those 4/4:     %s\n' \
    "$(grep -ac 'control into the driver.*fences 4/4' "$L" 2>/dev/null || true)"
echo
echo "    THE QUESTION, AND IT IS ONE: where does the pipe go busy?"
echo
echo "      st4 busy   -> the pad's 1009 dwords left the 3D pipe working. b528"
echo "                    replaces the pad with a type-2 skip, which never"
echo "                    reaches the decoder, and changes nothing else."
echo "      st4 idle   -> the pad and the commit are both clean and the wedge is"
echo "                    in the next stream. b528 asks what a draw sees at ring"
echo "                    offset 0 that it does not see at 15375."
echo "      st0/st1 up -> the wrap is taken too early; the halt's old window was"
echo "                    real and the fence is not a pipe-drain signal."
echo
echo "    (screen: flash b527, bands OFF, LIVE ${LIVE_SECS}s)"
