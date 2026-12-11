# b477: WHAT IS ON THE GLASS, AND DOES SPRINGBOARD HAVE A WALLPAPER TO DRAW.
#
# b476 was the first boot of this project that was captured for as long as the
# boot actually takes. Every run from b474 on forced MAXBOOT1=300 DEADLINE1=280
# on the mkimages command line -- a five-minute cap -- and captured 30 s live
# plus 140 s ring, so no capture ever extended past ~170 s. mkimages.sh already
# defaults to 900/880. The home screen takes 10-12 minutes on this device.
#
# With a 760 s capture it arrived:
#
#   OP2 FB SW: swap=120 begin=120 end_ok=120 ... nsent=1830 target=5
#   OP2 FB TL min5: presents=143 kicks=245 shown=5 panel_nz=80 surface_nz=5001
#   OP2 FB: b476 swap 13 layers mask 0x1 id44=5 ... nz~5001 bbox x 0..1240 y 16..2032
#
# and the user reports what the panel shows: the home screen, without a
# wallpaper. So the display path works. This boot is about the wallpaper.
#
#   THE NZ NUMBERS WERE MISREAD IN BOTH DIRECTIONS, AND BOTH ERRORS ARE FIXED
#   IN THIS IMAGE.
#
#   `nz~5001` was not a measurement, it was the CAP. op2_fb_sample_nz walked
#   every 8th pixel of a 1242x2208 surface -- 43,056 samples -- and stopped the
#   moment nz exceeded 5000, so every full-screen frame printed the same 5001,
#   i.e. "at least 11.6%", and no two frames could be told apart. b477 passes
#   no cap and prints the denominator: `nz~NNNN/43056`.
#
#   `panel_nz=410` looked like 20% of a 2,000-sample cap. The timeline loop
#   steps by 997 across 480x854 = 409,920 pixels, so it runs out of buffer after
#   412 samples and the cap never binds. 410 of 412 is 99.5%. The panel buffer
#   at minute 6 and later is almost ENTIRELY non-black.
#
#   That second correction matters more than the first, because it kills the
#   obvious explanation. A home screen with no wallpaper is icons on pure black,
#   and pure black counts as zero -- it would read a few percent, not 99.5%.
#   Something is filling the whole screen with a non-black colour. Either the
#   wallpaper IS being drawn and is flat and dark, or SpringBoard fills with a
#   background colour and never draws the image, or the fill is ours.
#
# THREE INSTRUMENTS, ALL OF THEM READ-ONLY.
#
#   census   op2_fb_census(), once a minute for the whole boot (b476 ran its
#            census four times inside the first forty seconds and found one
#            surface -- the boot logo -- because that is what exists at forty
#            seconds; a measurement window shorter than the event it waits for
#            cannot report the event). Whole id space, no geometry filter, and
#            surfaces are ranked by FRACTION, not by count, because a status bar
#            visits 1,240 samples and a full screen visits 43,056.
#
#   photo    op2_fb_ascii_panel("min") every other minute: 48x40 cells of the
#            panel buffer, rendered as DARKNESS, with frame min/mean/max. This
#            is the only instrument that separates a flat fill from structure.
#            A wallpaper has structure; a background colour does not.
#
#   asset    op2_wallpaper_probe() at t=120 and t=600, from the probe thread.
#            Lists /var/mobile/Library/SpringBoard and stats HomeBackground.jpg,
#            LockBackground.jpg and HomeBackground.cpbitmap. Twice, because at
#            t=120 /var may not be mounted and one ENOENT would not say which.
#            SpringBoard's own logging is invisible to us -- ULOGCNT reads
#            sb_w=0 sb_s=4, it never writes to stdout -- so a grep for the word
#            "wallpaper" in a 554 KB log returns nothing and always would.
#
# A SECOND, DATA-ONLY CHANGE: THE WALLPAPER ASSETS ARE PUT BACK ON THE DEVICE.
#
# The asset probe was written to answer "does SpringBoard have a wallpaper to
# draw" with a boot. It was answered without one, by mounting out/ios12-root.hfs
# -- the exact image this script flashes -- and the original 12.5.7 rootfs:
#
#   /Library                    DOES NOT EXIST on the staged rootfs. iOS 12's
#                               built-in stills live in /Library/Wallpaper/iPhone
#                               (39 files, 39 MB, and default-414w-736h@3x.jpg ->
#                               500.WWDC2018-414w-736h@3x~iphone.jpg).
#   ~/Library/SpringBoard       exists, EMPTY. No HomeBackground.jpg, no
#                               HomeWallpaperOptions.plist.
#   ~/Library/Preferences       no com.apple.springboard.plist at all.
#
#   and the dyld shared cache hardcodes /Library/Wallpaper, /Library/Wallpaper/
#   iPhone, /Library/Wallpaper/Motion and DefaultWallpapers, so there is no
#   ambiguity about which directory SBFWallpaperDefaultConfigurationSet reads.
#
#   tools/mkop2root.py already had tweak_wallpaper(), which copies the WWDC2018
#   still into ~/Library/SpringBoard and builds the .cpbitmap caches. It never
#   ran: `if os.path.exists(wp_src)` has no else, and wp_src is under the
#   /Library that was never staged, so the step reported success having copied
#   nothing. A path reachable only from an event that never fires never runs.
#
# So this script restores /Library/Wallpaper into the image and flashes the
# system partition (SKIP_ROOTFS=1 skips it). 414w-736h@3x is 1242x2208, the
# panel's exact geometry.
#
# It deliberately does NOT seed ~/Library/SpringBoard. That is the OTHER
# mechanism -- SBFWallpaperConfigurationManager, the one a user "sets" a
# wallpaper through -- and its cpbitmap builder has never executed. If the
# default-configuration path works on its own, the wallpaper appears and we
# learn which mechanism is live. Doing both would answer neither.
#
# PRE-REGISTERED
#
#   WALLPAPER UP      the photo at minute 6+ shows structure (min low, mean
#                    mid, max high) and `surface_nz` jumps well above the
#                    b476 reading, or the user simply sees a wallpaper. The
#                    default-configuration path is the live one and the display
#                    driver never had anything to do with it.
#   STILL FLAT        the photo is one uniform character with min~=mean~=max.
#                    The default configuration set is not enough on this
#                    device; the next step is seeding ~/Library/SpringBoard
#                    with HomeBackground.jpg + HomeWallpaperOptions.plist.
#   ASSET MISSING     `OP2 WP: .../HomeBackground.jpg -> 2` still, with the
#                    /Library listing present. Then SpringBoard is looking
#                    somewhere else and the probe's own listing says where.
#
#   SECOND SURFACE   the census lists a surface id other than 2 and 5 with a
#                    non-trivial fraction. A wallpaper layer exists and is never
#                    composed -- a second MDP5 pipe, and the b474 ctl0/lm0 dumps
#                    were collected for exactly that.
#   FLAT PANEL       the photo is one uniform character with min~=max~=mean>0.
#                    The screen is a solid colour: the "home screen" the user
#                    sees is icons over a flat fill, and the wallpaper layer is
#                    either absent or transparent.
#   STRUCTURED       the photo shows glyph clusters on a field, min low, mean
#                    mid, max high. Then the panel really is the home screen
#                    over something, and the question moves to whether that
#                    something is the wallpaper image or a placeholder.
#
# cmdline is BYTE-IDENTICAL to b476's, verified from the image:
#
#   -v debug=0x14e serial=3 cpus=2 cs_enforcement_disable=1
#   launchd_unsecure_cache=1 op2fb_scanout=1 op2fb_client_ui=1 op2fb_double=0
#   op2fb_keepon=1 op2fb_hwscale=1 rd=emmcroot0 emmcroot=system emmcrw=1
#   op2_gpu=6143 op2_deadline=880 op2_maxboot=900
#
# No GPU code is touched, and op2_autoinput stays at its default 1 -- the value
# the successful home-screen boot ran with. Mode 4 finishes its six attempts in
# ~40 s and would be long gone by minute five.
#
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b478}"
LIVE_SECS="${2:-700}"
RING_SECS="${3:-120}"
RECOVERY="out/recovery-b1.img"
fb() { perl -e 'alarm 120; exec @ARGV' "$@" 2>&1; }

wait_fastboot() {
    local i
    for i in $(seq 1 "${1:-400}"); do
        fb fastboot devices 2>/dev/null | grep -q . && return 0
        sleep 1
    done
    return 1
}

recover() {
    local attempt

    # b456 -- ONLY RECOVER WHEN THE BOOT PRODUCED NOTHING.
    # (written in b456, carried unchanged; the failure it prevents is not
    # specific to any one boot.)
    #
    # This trap fired at the end of b455's run, found fastboot, flashed
    # out/recovery-b1.img and rebooted into it -- and the host has not seen
    # the phone since. That image has op2_gpu=0, so the driver this whole
    # project exists to test never runs, and a phone running it is not
    # reachable to flash again.
    #
    # The trap was written for a wedged GPU: a boot whose log never arrives.
    # It should not fire when the boot completed and simply reset into
    # fastboot on its own -- which is the ordinary end of every run, and
    # exactly when the phone is already in the state the next run wants.
    #
    # So: recover only if we flashed and got no log at all.
    if [[ "${FLASHED:-0}" != "1" || "${GOTLOG:-0}" == "1" ]]; then
        echo "    (run reached its capture; leaving the phone as it is)"
        return 0
    fi

    echo "=== recovery: flashed but captured nothing -- flashing the safe image ==="
    for attempt in 1 2 3; do
        if wait_fastboot 40; then
            if fb fastboot flash boot "$RECOVERY" >/tmp/flash-rec.log 2>&1; then
                fb fastboot reboot >/dev/null 2>&1
                echo "    RECOVERED - safe image (op2_gpu=0) flashed and booted"
                return 0
            fi
        fi
        echo "    recovery attempt ${attempt}: no fastboot"
        sleep 3
    done
    echo "    (device left as-is; b477 only reads)"
    return 0
}
trap recover EXIT

flash_boot() {
    local img="$1" attempt
    for attempt in 1 2 3; do
        if fb fastboot flash boot "$img" > /tmp/flash.log 2>&1; then
            tail -2 /tmp/flash.log
            return 0
        fi
        echo "    flash attempt ${attempt} FAILED:"
        grep -a "FAILED\|error" /tmp/flash.log | sed 's/^/      /'
        fb fastboot reboot-bootloader >/dev/null 2>&1
        sleep 14
        wait_fastboot 90 || return 1
        sleep 2
    done
    return 1
}

SHOW='OP2 CENSUS\|OP2 TREND\|OP2 FB SW:\|b478 census #\|b478 surf \|b478 L[0-9]\|b478 swap \|OP2 WP:\|OP2 LS:\|OP2 FB ASCII min\|OP2 FB TL min\|OP2 FB SW:\|OP2 FB SRC:\|OP2 FB CP:\|OP2 FB REC:\|OP2 FB GEO:\|OP2 FB CLK:\|OP2 FB:\|now showing\|OP2 FS:\|msm8916 pipe\|AppleCLCD 480x854\|OP2 PROBE: t=\|OP2 ULOGCNT\|OP2 TASK: pid=4[0-9] \|OP2 FB: swap \|double buffering\|preserving display\|HAND-OFF\|HALF-BLACK'

preflight() {
    local img="$1" bad=0 dump=/tmp/b477-preflight.strings

    strings -a "$img" > "$dump" 2>/dev/null
    if [[ ! -s "$dump" ]]; then
        echo "!! could not read $img"; return 1
    fi

    # The kernel. b477 touches no GPU code, so this boot asserts nothing about
    # it -- a check for a GPU line here would be asserting an experiment this
    # image does not run.
    if ! grep -q "op2_gpu=6143" "$dump"; then
        echo "!! $img does NOT carry op2_gpu=6143."
        bad=1
    fi
    # Instrument 1: the census, and its fraction form. A census that still
    # prints `nz~%u` alone would repeat the b476 misreading.
    if ! grep -q "b478 census #%u" "$dump"; then
        echo "!! $img is missing the b478 census -- the one measurement this"
        echo "   boot exists to take did not compile in."
        echo "   mkimages.sh repackages; it does not compile."
        bad=1
    fi
    if ! grep -q "b478 surf %u" "$dump"; then
        echo "!! $img carries the census summary but not the per-surface line --"
        echo "   a count of surfaces with no geometry and no fraction cannot say"
        echo "   which one holds the wallpaper."
        bad=1
    fi
    # Instrument 2: the photo, and the denominator on the timeline.
    if ! grep -q "OP2 FB ASCII %s r" "$dump"; then
        echo "!! $img is missing the panel photo -- a flat fill and a drawn"
        echo "   wallpaper are the same pixel count, so the count alone cannot"
        echo "   answer this boot's question."
        bad=1
    fi
    # The whole TL shape, not just `panel_nz=%u/%u`: `OP2 FB STATS:` has
    # printed panel_nz with a denominator since b466, so the short pattern is
    # satisfied by the OLD image and proves nothing. Tested both ways -- this
    # string is 0 in b476-b1.img and 1 in b477-b1.img.
    if ! grep -q "panel_nz=%u/%u surface_nz=%u/%u" "$dump"; then
        echo "!! the timeline still prints panel_nz without its denominator --"
        echo "   that is the exact misreading this image was built to stop (410"
        echo "   looked like 20% of 2000 and is 99.5% of 412)."
        bad=1
    fi
    # Instrument 3: the asset probe. Both halves: the listing and the stat.
    if ! grep -q "OP2 WP: t=%ds wallpaper probe b478" "$dump"; then
        echo "!! $img is missing the wallpaper probe -- whether SpringBoard has"
        echo "   an image at all is the first branch of the verdict."
        bad=1
    fi
    if ! grep -q "OP2 WP: %s -> %llu bytes" "$dump" ||
       ! grep -q "LockBackgroundThumbnail.jpg" "$dump"; then
        echo "!! $img carries the probe header but not the stat line, so every"
        echo "   file would report 'present' with no size and the branch that"
        echo "   separates an empty asset from a real one would be lost."
        bad=1
    fi
    # The boot args the previous boot's reading depends on.
    if ! grep -q "op2fb_hwscale=1" "$dump"; then
        echo "!! $img is missing op2fb_hwscale=1."
        bad=1
    fi
    if grep -q "op2_autoinput=4" "$dump"; then
        echo "!! $img carries op2_autoinput=4. Mode 4 spends its six attempts in"
        echo "   the first forty seconds and the home screen arrives at minute"
        echo "   five, so this boot would pulse nothing while the UI appears."
        bad=1
    fi
    return $bad
}

if ! preflight out/b478-b1.img; then
    echo "!! preflight failed -- not flashing a known-wrong image"; exit 2
fi
echo "    preflight: the b477 census with its fraction form, the panel photo,"
echo "    panel_nz with its denominator, both halves of the wallpaper probe,"
echo "    op2fb_hwscale=1, op2_gpu=6143, and the absence of op2_autoinput=4"

echo "=== waiting for fastboot (up to ${WAIT_SECS:-900}s) ==="
if ! wait_fastboot "${WAIT_SECS:-900}"; then
    echo "!! no fastboot after ${WAIT_SECS:-900}s -- nothing flashed, nothing captured"
    exit 2
fi
echo "    fastboot is up"

# ---------------------------------------------------------------------------
# THE ROOTFS. This boot changes two things, not one, and the second is data.
#
# The wallpaper is not missing from the display path -- it is missing from the
# device. Measured on the image this script flashes, with no boot spent:
#
#   /Library                     DOES NOT EXIST on the staged rootfs
#   /Library/Wallpaper/iPhone    39 files, 39 MB -- the built-in stills, and
#                                default-414w-736h@3x.jpg -> 500.WWDC2018-...
#   ~/Library/SpringBoard        exists and is EMPTY (no HomeBackground.jpg,
#                                no HomeWallpaperOptions.plist)
#   com.apple.springboard.plist  absent from ~/Library/Preferences
#
# and the dyld shared cache hardcodes the paths, so there is no ambiguity about
# which directory SpringBoard reads:
#
#   /Library/Wallpaper   /Library/Wallpaper/iPhone   /Library/Wallpaper/iPad
#   /Library/Wallpaper/Motion   DefaultWallpapers     (+SBFWallpaperDefault
#   ConfigurationSet defaultWallpaperBaseURL / defaultWallpaperDictionary /
#   systemDefaultConfigurationSet)
#
# tools/mkop2root.py's tweak_wallpaper() was written to seed ~/Library/SpringBoard
# from /Library/Wallpaper/iPhone/500.WWDC2018-... and it never ran: the source
# path did not exist, and the `if os.path.exists(wp_src)` has no else, so the
# step succeeded silently having copied nothing. A path reachable only from an
# event that never fires has never run.
#
# So this script restores /Library/Wallpaper from the original 12.5.7 rootfs
# (out/ios12-root.hfs was augmented in place: 39 MB copied, checksums verified,
# 0755/0644, 161 MB still free) and flashes the system partition. 414w-736h@3x
# is 1242x2208 -- the panel's exact geometry.
#
# It does NOT seed ~/Library/SpringBoard, deliberately: that is the second
# mechanism (SBFWallpaperConfigurationManager, the one a user "sets" a wallpaper
# through) and it is untested code. If the default-configuration path works on
# its own, the wallpaper appears and we learn which mechanism is live. Adding
# both at once would answer neither.
#
# Rollback: delete /Library/Wallpaper from out/ios12-root.hfs and reflash the
# system partition. Nothing else was touched.
# ---------------------------------------------------------------------------
ROOTFS="out/ios12-root.hfs"
if [[ "${SKIP_ROOTFS:-0}" != "1" ]]; then
    if [[ ! -f "$ROOTFS" ]]; then
        echo "!! $ROOTFS missing -- the wallpaper would not be on the device"
        exit 2
    fi
    echo "=== flashing the system partition ($(du -h "$ROOTFS" | cut -f1)) ==="
    echo "    vivo fastboot, not platform-tools: platform-tools refuses >2 GiB"
    if ! ~/Downloads/vivo_fastboot/fastboot flash system "$ROOTFS" -S150M \
            > /tmp/b477-system.log 2>&1; then
        echo "!! system flash FAILED:"
        tail -6 /tmp/b477-system.log | sed 's/^/      /'
        exit 2
    fi
    grep -c "OKAY" /tmp/b477-system.log | sed 's/^/    chunks OKAY: /'
    tail -2 /tmp/b477-system.log | sed 's/^/    /'
    wait_fastboot 120 || { echo "!! lost fastboot after the system flash"; exit 2; }
fi

echo "=== boot 1: flash b477, live capture ${LIVE_SECS}s ==="
if ! flash_boot out/b478-b1.img; then
    echo "!! could not flash - NOT capturing (a stale ring would lie)"; exit 2
fi
FLASHED=1
fb fastboot reboot >/dev/null 2>&1
rm -f "/tmp/${TAG}-live.log"
python3 tools/m2-capture.py "$LIVE_SECS" "/tmp/${TAG}-live.log" >/dev/null 2>&1
echo "    /tmp/${TAG}-live.log: $(wc -c < "/tmp/${TAG}-live.log") bytes"
if [[ -s "/tmp/${TAG}-live.log" ]]; then GOTLOG=1; fi

echo "    --- boot 1: sub 1 (the control), then sub 2 ---"
# The SMMU post-draw line and the ladder are NOT filtered for: with
# A306_D4_PANEL_TGT=1 the panel block ends in an unconditional return, so
# everything after it is dead code and -O2 removes it, strings included.
# They are absent from the image, not silent on the wire.
grep -a "$SHOW" "/tmp/${TAG}-live.log" 2>/dev/null | tr -d '\r' | sed 's/^/    /'

# No second boot. A replay needs op2_maxboot to be reached, and the panel probe
# returns from drawSysmem after its submissions, so the reporter never arms the
# replay -- measured in b428, b431, b432 and b433. The window below is the SAME
# boot, captured later, to catch the GPU reporter's 60 s re-log if the first
# window ended before it.
echo "=== the same boot, a later window: capture ${RING_SECS}s ==="
rm -f "/tmp/${TAG}-ring.log"
python3 tools/m2-capture.py "$RING_SECS" "/tmp/${TAG}-ring.log" >/dev/null 2>&1
echo "    /tmp/${TAG}-ring.log: $(wc -c < "/tmp/${TAG}-ring.log") bytes"

echo "    --- later window: anything the first capture missed ---"
grep -a "$SHOW" "/tmp/${TAG}-ring.log" 2>/dev/null | tr -d '\r' | sed 's/^/    /' | head -40

echo "done"

