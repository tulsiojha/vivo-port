#!/bin/bash
#
# b524: THE SENTINEL OVERFLOW -- THE GUARD MOVED IN FRONT OF THE WRITE
#
# WHAT b523 PROVED (docs/11 7.30)
#
#   The b522 panic is PRE-EXISTING: b523's kernel is b522's with the page
#   write removed, and it aborts identically. The wedge had been hiding it --
#   b520 ran 153 control draws and 149 "NO SURFACE VERDICT" early returns,
#   b521 236/237, b523 17/0. Every wedged boot short-circuited at
#   `if (ctl.landed != 4U) return true;` and never reached the surface code.
#   The first boot with a live pipe aborted there, in 17 draws.
#
# WHAT THE PANIC ACTUALLY WAS
#
#   Not op2_surface_copy() -- that is a locked table lookup and a retain().
#   Two lines before the abort the log says it:
#
#     surface target holds 128 dwords, too small for a 64 box (4096 dwords)
#
#   That refusal comes from drawInto(), which is called AFTER the b515
#   sentinel loop. The loop was:
#
#     for (q = 0; q < box * box; q++) kb[q] = 0xa5a5a5a5U;
#
#   box*box = 4096 dwords, kb is the surface's kernel address, and the
#   surface holds 128 dwords. 16 KB written into a 512-byte buffer. The
#   registers agree: x8 = 0x1000 (4096), x2 = x3 = 0x80 (128, the surface's
#   real size), x0 = the surface address. A guard that runs after the write
#   cannot prevent the write.
#
# THIS BOOT DIFFERS FROM b523 IN EXACTLY ONE BEHAVIOURAL THING
#
#   The size check moved in front of the sentinel, against the same `total`
#   drawInto will test. A surface too small is now a REFUSED MEASUREMENT
#   (return false, logged) instead of a kernel abort.
#
#   Plus one instrumentation-only change, no behaviour: the control line now
#   carries `ARM where %u prog %u`. It has to. With the surface leg refused,
#   the control draw is the ONLY measurement an arm produces, and until now
#   that line did not say which arm it belonged to -- the arm's answer could
#   only be recovered by counting lines backwards through two processes'
#   interleaved output, which is how b520's 140 arm lines were first misread
#   as "the sweep runs twice". `where 99` means "not an arm".
#
#   Arm 13 stays RETIRED (inert). Nothing else changes.
#
# WHAT EACH ANSWER MEANS
#
#   no panic, 140 refusals, every control 4/4
#       -> the overflow WAS the fault and the surface path is now a refusal.
#          The arm table below is the first complete one ever taken with a
#          live pipe: 14 arms x 10 passes, every line attributable by name.
#          That is the baseline the "bind in its own submission" needs.
#   panic again
#       -> the overflow was not the only fault on the surface path. Read the
#          new dump's x0/x8: the sentinel can no longer be the writer, so the
#          address and the size will name the next one.
#   refusals fewer than 140, control lines with `total` >= 4096
#       -> the surface changed between boots and is now large enough. Then
#          the sentinel ran and the SURFACE line is the arm's reading, which
#          makes this boot incomparable to b523 -- say so, do not blend them.
#   any `NO SURFACE VERDICT`
#       -> the pipe wedged and every arm after that point is silence, not
#          agreement. Read the passes by POSITION, never from the total.
#   arm 13 wedges
#       -> impossible: it emits nothing. The image is not this one.
#
# KERNEL-ONLY, SO NO SYSTEM FLASH
#
#   SKIP_ROOTFS defaults to 1, legitimate because the full system flash
#   completed (40 OKAY, 183.6 s). The plugin bundle is unchanged by this round
#   and is verified by string below, so a stale rootfs cannot pass silently.
#
# THE CMDLINE IS b520's, BYTE FOR BYTE (247 B)
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b524}"
LIVE_SECS="${2:-760}"
RING_SECS="${3:-90}"
RECOVERY="out/recovery-b1.img"
IMG="out/b524-b1.img"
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

# Every alternative is a substring of RENDERED text, not a format string.
SHOW='b524 surface\|ARM where \|control into the driver\|NO SURFACE VERDICT\|F4b-2a: arm \|OP2 KMD: F4b-2a\|OP2 METAL: F4b-2a\|OP2 FB: b512\|OP2 FB: msm8916\|OP2 FB: copy \|OP2 FB TL\|OP2 FB GEO\|OP2 FB SRC\|OP2 FB: now showing\|OP2 KMD: draw \|OP2 KMD: fill \|DISPLAY HAND-OFF\|booted to homescreen\|panic\|Panic\|assertion failed\|published AGXAccelerator\|OP2 METAL: plugin loaded'

preflight() {
    local img="$1" bad=0 dump=/tmp/b524-preflight.strings

    strings -a "$img" > "$dump" 2>/dev/null
    if [[ ! -s "$dump" ]]; then
        echo "!! could not read $img"; return 1
    fi

    # metal=2 must stay: without it the accelerator names AGXMetalA8 and our
    # bundle is never looked at, so the boot would differ from b513 in the
    # SpringBoard path as well as in the submission path.
    if ! grep -q "metal=2" "$dump"; then
        echo "!! $img does NOT carry metal=2 -- our bundle would never be loaded"
        bad=1
    fi
    # The bands must stay ABSENT: they paint over every composited frame, and
    # this round's readout is the panel showing the shaded box change shade.
    # (The kernel still contains the string "op2fb_bands" -- that is the
    # boot-arg NAME passed to PE_parse_boot_argn, not the cmdline.)
    if grep -q "op2fb_bands=1" "$dump"; then
        echo "!! $img carries op2fb_bands=1 -- the test bands would paint over"
        echo "   every frame and the panel could not show the shaded box."
        bad=1
    fi
    # cpus=2 is LOAD-BEARING, not a budget line: without it the kernel brings up
    # CPUs 2 and 3, and `arm_cpu_init(): cpu 3 online` is followed within the
    # same second by a hard reset with no panic and the serial cut mid-word.
    # b512's first packaging dropped cpus=2 for 15 bytes and boot-looped every
    # 6 s for 12 sessions. b511 (cpus=2): `cpu 3 online` 0 times. b512: 6.
    if ! grep -q "cpus=2" "$dump"; then
        echo "!! $img does NOT carry cpus=2 -- CPUs 2 and 3 will come up,"
        echo "   \`cpu 3 online\` will be followed by a hard reset, and the phone"
        echo "   will boot-loop at ~6 s with no panic line to read."
        bad=1
    fi

    # The flags are not the variable this round, but a wrong bitmask silently
    # removes the GPU ladder and then the boot measures something else. Derived
    # from the #defines, asserted bit by bit BY NAME.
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
            echo "   (b508 and b509 both did) and there would be no panel to read."
            bad=1
        fi
    fi

    # THIS ROUND'S DELIVERABLES, all KERNEL strings. The plugin's lines live in
    # out/ios12-root.hfs and are checked in the rootfs section below -- putting
    # a plugin string in this list is how a preflight reports MISSING for a
    # string that is in the other binary.
    #
    # "b524 surface" is the FIX. If it is absent the build did not take and the
    # boot would repeat b523's abort with no new information -- refuse to flash.
    # "ARM where" is the instrumentation that makes the arm table readable.
    for t in "b524 surface" \
             "ARM where %u prog %u" \
             "ARM where 99 prog 0" \
             "F4b-2a name" \
             "F4b-2a fs \"%s\" prog %d where %u" \
             "b523 arm %u declares hlsq %u ctrl %u bind none" \
             "b523 arm 13 " \
             "ca_uber_fragment_lp0_cp0_fo1" \
             "ca_uber_fragment_lp0_cp0_fo2"; do
        if ! grep -qF "$t" "$dump"; then
            echo "!! $img is missing the b524 string \"$t\" -- the kernel build"
            echo "   did not take. Do NOT flash it."
            bad=1
        fi
    done

    # The b523 sentinel bug must be GONE: the old unbounded form is not a
    # string, so it cannot be grepped -- instead the guard's own wording is
    # required above and its absence is what the panic count measures.

    # The display path must still be the one b513 showed, or the panel
    # comparison has no referent.
    for t in "b512 CTL_FLUSH=0x%08x (all blocks" \
             "msm8916 scanout ON %ux%u stride=%u" \
             "copy %ux%u -> %ux%u stride %u dst_nz=%u/%u"; do
        if ! grep -qF "$t" "$dump"; then
            echo "!! $img is missing the display string \"$t\"."
            bad=1
        fi
    done
    return $bad
}

echo "=== b524: the sentinel guard, moved in front of the write ==="
if ! preflight "$IMG"; then
    echo "!! preflight failed -- not flashing a known-wrong image"; exit 2
fi
echo "    preflight: cpus=2 + metal=2 present, bands ABSENT, op2_gpu=2047 bit"
echo "               by bit by name, SYSMEM clear, b524 guard + ARM field +"
echo "               F4b-2a + display strings present"

# The system image must be a clean file on disk, not a mounted volume whose
# writes may still be in flight -- fastboot reads the raw bytes.
if [[ -n "$(diskutil info /dev/disk8 2>/dev/null | awk -F': *' '/Mount Point/ {print $2}')" ]]; then
    echo "!! out/ios12-root.hfs is still mounted -- unmount it first:"
    echo "     diskutil unmount /Volumes/root"
    exit 2
fi

# b524 DOES NOT CHANGE THE PLUGIN -- it changes when the kernel writes the
# sentinel -- so the 14-arm bundle already on the device is the right one and
# SKIP_ROOTFS defaults to 1. That is legitimate ONLY because b520's own full
# system flash completed (40 OKAY, 183.6 s): an aborted sparse flash corrupts
# the partition, and "bundle unchanged" does not imply "partition intact". The
# bundle is still verified by string below, so a stale rootfs cannot pass.
SKIP_ROOTFS="${SKIP_ROOTFS:-1}"
for s in "F4b-2a: arm %u" "REFUSED BY NAME (correct)" "ca_uber_fragment_lp0_cp0_fo9" "ca_uber_fragment_lp0_cp0_fo2"; do
    if ! LC_ALL=C grep -qaF "$s" out/ios12-root.hfs; then
        echo "!! out/ios12-root.hfs does not contain the b520 bundle (unchanged since b520) (no \"$s\")."
        echo "   Run tools/op2metal/build.sh then tools/op2metal/install-rootfs.sh."
        exit 2
    fi
done
echo "    rootfs: bundle present (b524 does not change it) -- system flash will be SKIPPED"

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
    if ! bash tools/flash-system-robust.sh out/ios12-root.hfs --log /tmp/b524-system.log; then
        echo "!! system flash failed."; exit 2
    fi
    wait_fastboot 180 || { echo "!! lost fastboot after the system flash"; exit 2; }
fi

echo "=== boot: flash b524, live capture ${LIVE_SECS}s ==="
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

echo "    --- the fix, in the log's own words ---"
grep -a 'b524 surface' "$L" 2>/dev/null | tr -d '\r' | sed 's/^/    /' | head -4
echo "    (that is the refusal, not a crash: it says what the surface held and"
echo "     what the box needed, and returns before the first store)"

echo "    --- the panic that b523 took here, and must not happen now ---"
if grep -aq 'Kernel data abort\|OP2 PANIC' "$L" 2>/dev/null; then
    grep -a 'OP2 PANIC\|Kernel data abort\|x0:\|x8:' "$L" 2>/dev/null \
        | tr -d '\r' | sed 's/^/    /' | head -6
else
    echo "    none"
fi

echo "    --- F4b-2a, the kernel side (name -> program -> verdict) ---"
grep -a 'OP2 KMD: F4b-2a' "$L" 2>/dev/null | tr -d '\r' | sed 's/^/    /' | head -10

echo "    --- the display path, unchanged and still the referent ---"
grep -a 'b512 CTL_FLUSH\|msm8916 scanout ON\|OP2 FB: copy \|now showing' \
    "$L" 2>/dev/null | tr -d '\r' | sed 's/^/    /' | head -10

echo "    --- everything else ---"
grep -a "$SHOW" "$L" 2>/dev/null | tr -d '\r' | sed 's/^/    /' | head -16

echo "    --- verdict ---"
printf '      panic lines:          %s   (MUST be 0 -- b523 took a data abort here)\n' \
    "$(grep -ac 'OP2 PANIC\|Kernel data abort' "$L" 2>/dev/null || true)"
printf '      b524 refusals:        %s   (expect 140: 14 arms x 10 passes)\n' \
    "$(grep -ac 'b524 surface .* refusing' "$L" 2>/dev/null || true)"
printf '      control draws:        %s   (expect 140 arms + F4b-1 draws)\n' \
    "$(grep -ac 'control into the driver' "$L" 2>/dev/null || true)"
printf '      ... of those 4/4:     %s   (must equal the line above: live pipe)\n' \
    "$(grep -ac 'control into the driver.*fences 4/4' "$L" 2>/dev/null || true)"
printf '      NO SURFACE VERDICT:   %s   (must be 0 -- a wedge here voids the table)\n' \
    "$(grep -ac 'NO SURFACE VERDICT' "$L" 2>/dev/null || true)"
printf '      arm lines:            %s   (expect 140: 14 arms, 10 passes)\n' \
    "$(grep -ac 'OP2 METAL: F4b-2a: arm ' "$L" 2>/dev/null || true)"
printf '      guard REFUSED:        %s   (expect 10: one per pass)\n' \
    "$(grep -ac 'REFUSED BY NAME (correct)' "$L" 2>/dev/null || true)"
printf '      guard ACCEPTED wrong: %s   (must be 0)\n' \
    "$(grep -ac 'ACCEPTED (WRONG' "$L" 2>/dev/null || true)"
echo
echo "      THE ARM TABLE -- and this is the new thing: every line names its"
echo "      own arm, so no counting backwards through two processes. One row"
echo "      per distinct (where, prog): the value the control draw measured."
echo
printf '      %-6s %-6s %-6s %-12s %-9s %s\n' where prog count first changed fences
for w in 0 1 2 3 4 5 6 7 8 9 10 11 12 13; do
    grep -a "ARM where ${w} prog " "$L" 2>/dev/null | tr -d '\r' \
    | awk -v w="$w" '
        {
            prog = ""; first = ""; ch = ""; fe = "";
            for (i = 1; i <= NF; i++) {
                if ($i == "ARM") prog = $(i + 4);
                if ($i == "first") first = $(i + 1);
                if ($i == "changed") { split($(i + 1), p, "/"); ch = p[1]; }
                if ($i == "fences") { split($(i + 1), q, "/"); fe = q[1] "/" q[2]; }
            }
            key = prog "|" first "|" ch "|" fe;
            if (!(key in n)) { order[++k] = key; }
            n[key]++;
        }
        END {
            if (k == 0) { printf "      %-6s %-6s %-6s %-12s %-9s %s\n", w, "-", 0, "(no such line)", "-", "-"; }
            for (j = 1; j <= k; j++) {
                split(order[j], f, "|");
                printf "      %-6s %-6s %-6s %-12s %-9s %s\n", w, f[1], n[order[j]], f[2], f[3], f[4];
            }
        }'
done
echo
echo "      what this table must say, from b520's live pass: where 0-5 and 7-12"
echo "      read first 0xffffffff, where 6 reads 0x0000ffff (its const block"
echo "      holds a texture coordinate, so CHANGED is the claim, not the value),"
echo "      and where 13 -- retired -- reads whatever the default program writes."
echo "      A row with count 0 means that arm produced NO measurement: say so,"
echo "      do not read the absence as agreement."
echo
echo "    THE QUESTION, AND IT IS ONE: was the overflow the whole fault?"
echo
echo "      NO PANIC, 140 refusals, every control 4/4"
echo "        -> yes. The surface path is a refusal now, not a crash, and the"
echo "           table above is the first complete live-pipe arm table ever"
echo "           taken. That is the baseline for a bind in its OWN submission."
echo "      PANIC AGAIN"
echo "        -> no. The sentinel can no longer be the writer, so the new dump's"
echo "           x0 (address) and x8 (size) name the next suspect directly."
echo
echo "    (screen: flash b524, bands OFF, LIVE ${LIVE_SECS}s)"
