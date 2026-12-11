#!/bin/bash
#
# b512: THE PANEL IS THE ONLY INSTRUMENT THAT READS THE SCANOUT PATH.
#
# WHAT b511 PROVED, AND WHAT IT DID NOT
#
#   b511 closed F4b-1 on the memory side: the 3D pipe renders into surface 2 at
#   surface 2's own stride (control changed 4096/4096, surface 256/4096 with
#   rows 0/20/40/60 = 1280/64 apart). Every number in this project's display
#   stack agreed with every other number:
#
#     OP2 FB: msm8916 scanout ON 480x854 stride=1920 at 0x83200000 flush=0x8
#     OP2 FB: copy 1242x2208 -> 480x854 stride 1920 dst_nz=1/412
#     OP2 FB TL min1: ... panel_nz=1/412 ... active=0x83200000
#
#   and the user, looking at the panel, reported: a blue line with random white
#   dashes or dots. The memory side is not wrong -- it is answering a different
#   question. panel_nz, dst_nz, bbox and the ASCII dumps all read the buffer we
#   WROTE. None of them reads the buffer the pipe READ.
#
# THE TWO THINGS THAT DECIDE WHAT REACHES THE PANEL, NEITHER EVER READ
#
#   1. CTL_FLUSH was 0x00020048 = 0x00020040 | (1u << 3) for RGB0. The table
#      that produced (1u << 3) also maps DMA0 to (1u << 6), and LM0 is bit 6 in
#      the same table. Those two cannot both be right. If the layout runs
#      VIG0,VIG1,RGB0,RGB1,DMA0,DMA1 then RGB0 is bit 2 and this driver has been
#      flushing RGB1: the SRC0 / SRC0_STRIDE / FORMAT writes never latch, the
#      pipe keeps scanning LK's frame, and the panel shows a sheared version of
#      a buffer nobody is looking at. That is a "stride-mismatched smear", which
#      is exactly what this file's own comment predicted for a wrong flush bit.
#      The error survived because VIG0 is the only pipe the MSM8994 path ever
#      ran, and bit 0 is VIG0 under any ordering.
#
#   2. LM0 was read from 0x1a44000. The mdp5 catalog for this block family puts
#      the layer mixers at {0x44000, 0x45000} alongside ctl {0x1000,0x1200,
#      0x1400}, pipe_rgb {0x14000,..}, pipe_dma {0x24000} and pp {0x70000} --
#      four of which already match this driver exactly, which is what makes the
#      fifth authoritative. So LM0 is 0x1a45000 and every `b476 lm0` dump in
#      this project has been reading a hole, all zeros. The mixer has never
#      been observed.
#
# WHAT b512 CHANGES
#
#   a. CTL_FLUSH = 0x0003FFFF -- do not index the table at all. MSM8916's
#      catalog declares .flush_hw_mask = 0xffffffff, so every flush bit is real
#      and a flush bit for a block outside this CTL's pipeline is a no-op.
#   b. LM0 base 0x1a45000, with the old page kept as `lm0lo` so the diff between
#      the two dumps is the proof of which is which.
#   c. Read-only inventory of the blocks that were never read: ctl1, ctl2 (same
#      page as ctl0), dspp0, intf1, dsi0.
#
# THE READOUT -- op2fb_bands=1
#
#   The driver paints three full-width horizontal bands into the scanout buffer
#   AFTER the copy, so the copy cannot erase them: red rows 0..53, green rows
#   400..453, blue rows 800..853, on black. Then:
#
#     PIPE LATCHED (32bpp, 1920 B rows)  -> three HORIZONTAL bands.
#     PIPE NOT LATCHED (24bpp, 1440)     -> three DIAGONAL stripes, sheared
#                                           120 px per row, wrapping every 410 KB.
#
#   Horizontal and diagonal cannot be confused, and neither shape can be
#   produced by the other hypothesis. The three colours keep their hue under a
#   24bpp misread, so a channel-order error cannot masquerade as a stride error.
#
#   THIS IS THE POINT OF THE BOOT. Ask the panel, not the log.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b512}"
LIVE_SECS="${2:-420}"
RING_SECS="${3:-90}"
RECOVERY="out/recovery-b1.img"
IMG="out/b512-b1.img"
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
SHOW='OP2 FB: b512\|OP2 FB: msm8916\|OP2 FB: copy \|OP2 FB TL\|OP2 FB GEO\|OP2 FB SRC\|OP2 FB: now showing\|OP2 FB: initial panel kickoff\|DISPLAY HAND-OFF\|DISPLAY SWITCHED\|panel_nz\|booted to homescreen\|panic\|Panic\|assertion failed\|published AGXAccelerator\|OP2 METAL: plugin loaded'

preflight() {
    local img="$1" bad=0 dump=/tmp/b512-preflight.strings

    strings -a "$img" > "$dump" 2>/dev/null
    if [[ ! -s "$dump" ]]; then
        echo "!! could not read $img"; return 1
    fi

    # metal=2 must stay: without it the accelerator names AGXMetalA8 and our
    # bundle is never looked at, so the boot would differ from b511 in the
    # SpringBoard path as well as in the display path. One variable at a time.
    if ! grep -q "metal=2" "$dump"; then
        echo "!! $img does NOT carry metal=2 -- this boot would then differ"
        echo "   from b511 in the SpringBoard path too. Rebuild."
        bad=1
    fi
    # The readout has to be armed IN THE IMAGE. A boot-arg that is not there is
    # an experiment that never ran, and the log would look like a negative.
    if ! grep -q "op2fb_bands=1" "$dump"; then
        echo "!! $img does NOT carry op2fb_bands=1 -- the panel readout is not"
        echo "   armed, so this boot cannot answer its question."
        bad=1
    fi
    # b512's own boot loop. `cpus=2` is LOAD-BEARING, not a budget line: without
    # it the kernel brings up CPUs 2 and 3, and `arm_cpu_init(): cpu 3 online`
    # is followed within the same second by a hard reset with no panic and the
    # serial log cut mid-word. b512's first packaging dropped cpus=2 to make 15
    # bytes of room for op2fb_bands=1 and boot-looped every 6 s for 12 sessions.
    # b511 (cpus=2): `cpu 3 online` 0 times. b512 (no cpus=2): 6 times, 6 boots.
    # Never pay for a new boot-arg out of this one.
    if ! grep -q "cpus=2" "$dump"; then
        echo "!! $img does NOT carry cpus=2 -- CPUs 2 and 3 will come up,"
        echo "   `cpu 3 online` will be followed by a hard reset, and the phone"
        echo "   will boot-loop at ~6 s with no panic line to read. THIS IS"
        echo "   b512's FIRST FAILURE. Find the 8 bytes somewhere else."
        bad=1
    fi

    # b512 -- the flags are NOT the variable this round, but a wrong bitmask
    # silently removes the GPU ladder and then the boot measures something else.
    # Derived from the #defines, asserted bit by bit BY NAME.
    local want=$(( (1<<0) | (1<<1) | (1<<2) | (1<<3) | (1<<4) | (1<<5) | \
                  (1<<6) | (1<<7) | (1<<8) | (1<<9) | (1<<10) ))
    local gpuarg
    gpuarg=$(grep -ao "op2_gpu=[0-9]*" "$dump" | head -1 | cut -d= -f2)
    if [[ -z "$gpuarg" ]]; then
        echo "!! $img carries no op2_gpu= at all."; bad=1
    else
        if (( gpuarg != want )); then
            echo "!! op2_gpu=$gpuarg but b511 (and so b512) ran $want"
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

    # b512's own deliverables. All KERNEL strings; the plugin's lines live in
    # out/ios12-root.hfs and are checked there. Putting a plugin string in this
    # list is how a preflight reports MISSING for a string in the other binary.
    #
    # The inventory tags are ARGUMENTS to op2_fb_dump_block, so "OP2 FB: b476
    # dspp0" is never a literal in the binary -- the format is "... b476 %s
    # +%03x" and the tag arrives at runtime. Assert the format once, then each
    # tag as its own literal. (A pattern must be a substring of what is
    # RENDERED; here it must be a substring of what is COMPILED, which is the
    # format string plus a separate tag constant.)
    for t in "b512 CTL_FLUSH=0x%08x (all blocks" \
             "b512 layer0 ctl0=" \
             "b512 bands ON" \
             "lm0lo@44000" \
             "OP2 FB: b476 %s +%03x"; do
        if ! grep -qF "$t" "$dump"; then
            echo "!! $img is missing the b512 string \"$t\" -- the kernel build"
            echo "   did not take. Check out/b512-build.log. Do NOT flash it."
            bad=1
        fi
    done
    for t in ctl1 ctl2 lm0lo dspp0 intf1; do
        if ! grep -qF "$t" "$dump"; then
            echo "!! $img has no \"$t\" tag -- that block would not be dumped."
            bad=1
        fi
    done

    # The display path this boot is measuring must still be the one b511 logged,
    # or the comparison to b511's screen has no referent.
    for t in "msm8916 scanout ON %ux%u stride=%u" \
             "copy %ux%u -> %ux%u stride %u dst_nz=%u/%u" \
             "now showing surface %u"; do
        if ! grep -qF "$t" "$dump"; then
            echo "!! $img is missing the display string \"$t\"."
            bad=1
        fi
    done
    return $bad
}

echo "=== b512: the display path -- ask the panel, not the log ==="
if ! preflight "$IMG"; then
    echo "!! preflight failed -- not flashing a known-wrong image"; exit 2
fi
echo "    preflight: op2fb_bands=1 armed, op2_gpu=$(( (1<<11) - 1 )) with every"
echo "               bit asserted by name and SYSMEM clear, b512 inventory"
echo "               strings, display strings unchanged from b511"

# The system image must be a clean file on disk, not a mounted volume whose
# writes may still be in flight -- fastboot reads the raw bytes.
if [[ -n "$(diskutil info /dev/disk8 2>/dev/null | awk -F': *' '/Mount Point/ {print $2}')" ]]; then
    echo "!! out/ios12-root.hfs is still mounted -- unmount it first:"
    echo "     diskutil unmount /Volumes/root"
    exit 2
fi

# No plugin change this round: nothing in op2metal was edited, so the rootfs on
# the device is the one b511 flashed and SKIP_ROOTFS is legitimate. It is only
# legitimate because that flash COMPLETED -- an aborted sparse flash corrupts
# the partition and "bundle unchanged" does not imply "partition intact".
if [[ "${SKIP_ROOTFS:-1}" == "1" ]]; then
    echo "    rootfs: skipped (no plugin change; b511's full flash completed)"
else
    for s in "F4: %u/%u fills" "surface=%p id=%u"; do
        if ! LC_ALL=C grep -qaF "$s" out/ios12-root.hfs; then
            echo "!! out/ios12-root.hfs does not contain the b511 bundle"
            echo "   (no \"$s\"). Run tools/op2metal/build.sh then"
            echo "   tools/op2metal/install-rootfs.sh."
            exit 2
        fi
    done
    echo "    rootfs: bundle present, unmounted"
fi

echo "=== waiting for fastboot (up to ${WAIT_SECS:-900}s) ==="
if ! wait_fastboot "${WAIT_SECS:-900}"; then
    echo "!! no fastboot after ${WAIT_SECS:-900}s -- nothing flashed, nothing captured"
    exit 2
fi
echo "    fastboot is up"

if [[ "${SKIP_ROOTFS:-1}" != "1" ]]; then
    echo "=== flashing the system partition ($(du -h out/ios12-root.hfs | cut -f1)) ==="
    if ! bash tools/flash-system-robust.sh out/ios12-root.hfs --log /tmp/b512-system.log; then
        echo "!! system flash failed."; exit 2
    fi
    wait_fastboot 180 || { echo "!! lost fastboot after the system flash"; exit 2; }
fi

echo "=== boot: flash b512, live capture ${LIVE_SECS}s ==="
if ! flash_boot "$IMG"; then
    echo "!! could not flash - NOT capturing (a stale log would lie)"; exit 2
fi
FLASHED=1
fb "$FB" reboot >/dev/null 2>&1
rm -f "/tmp/${TAG}-live.log"
python3 tools/m2-capture.py "$LIVE_SECS" "/tmp/${TAG}-live.log" >/dev/null 2>&1
echo "    /tmp/${TAG}-live.log: $(wc -c < "/tmp/${TAG}-live.log") bytes"
if [[ -s "/tmp/${TAG}-live.log" ]]; then GOTLOG=1; fi

echo "    --- the flush and the bands (the two things b512 changed) ---"
grep -a 'b512 CTL_FLUSH\|b512 bands ON\|b512 layer0' \
    "/tmp/${TAG}-live.log" 2>/dev/null | tr -d '\r' | sed 's/^/    /' | head -20

echo "    --- the display inventory: ctl0/1/2, lm0 vs lm0lo, dspp0, intf1, dsi0 ---"
grep -a 'OP2 FB: b476 ctl[012]\|OP2 FB: b476 lm0\|OP2 FB: b476 dspp0\|OP2 FB: b476 intf1\|OP2 FB: b476 dsi0\|OP2 FB: b476 pp0' \
    "/tmp/${TAG}-live.log" 2>/dev/null | tr -d '\r' | sed 's/^/    /' | head -60

echo "    --- what the pipe was told ---"
grep -a 'msm8916 pipe \|msm8916 active pipe\|msm8916 scanout ON\|fPixels=\|OP2 FB GEO' \
    "/tmp/${TAG}-live.log" 2>/dev/null | tr -d '\r' | sed 's/^/    /' | head -20

echo "    --- what the copy put there ---"
grep -a 'OP2 FB: copy \|OP2 FB SRC\|OP2 FB TL\|HALF-BLACK\|now showing' \
    "/tmp/${TAG}-live.log" 2>/dev/null | tr -d '\r' | sed 's/^/    /' | head -20

echo "    --- everything else ---"
grep -a "$SHOW" "/tmp/${TAG}-live.log" 2>/dev/null | tr -d '\r' | sed 's/^/    /' | head -20

echo "    --- verdict ---"
printf '      CTL_FLUSH line:   %s\n' "$(grep -ac 'b512 CTL_FLUSH' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      bands armed:      %s\n' "$(grep -ac 'b512 bands ON' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      scanout ON:       %s\n' "$(grep -ac 'msm8916 scanout ON' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      copy lines:       %s\n' "$(grep -ac 'OP2 FB: copy ' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      now showing:      %s\n' "$(grep -ac 'now showing' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
printf '      panic lines:      %s\n' "$(grep -ac 'panic\|Panic' "/tmp/${TAG}-live.log" 2>/dev/null || true)"
echo
echo "    THE QUESTION FOR THE PANEL, and it is the only question:"
echo "      three HORIZONTAL bands (red top, green middle, blue bottom)"
echo "        -> the pipe latched our geometry; the display path is fixed,"
echo "           and the dashes were a flush-bit defect."
echo "      three DIAGONAL stripes sheared down-and-left"
echo "        -> the pipe is still scanning LK's 24bpp/1440 frame; the flush"
echo "           never reached it, and the next variable is which CTL drives"
echo "           INTF1/DSI -- read from the ctl0/ctl1/ctl2 dumps above."
echo "      nothing but the blue line at the top, no bands at all"
echo "        -> the copy never ran after the bands were armed, or the bands"
echo "           were written outside the pipe's window."
echo
echo "    (screen: flash b512 booted with op2fb_bands=1; LIVE ${LIVE_SECS}s)"
