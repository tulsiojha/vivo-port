#!/bin/bash
# b478-hunt: boot until the Home Screen actually arrives, then stop.
#
# WHY A HUNT AND NOT ONE BOOT
#
# The b477 rootfs flash reset /private/var, and SpringBoard's bring-up became a
# draw. Two boots of the SAME image with the SAME /Library and the same /var
# lineage behaved differently:
#
#   b477 boot 1   SpringBoard 1 -> 2 -> 8 threads, created LockBackground.cpbitmap
#                 and LockBackgroundThumbnail.jpg, never presented
#   b477 boot 2   SpringBoard stayed at 1 thread for the whole boot
#   b476 (before) SpringBoard 1 -> 7 -> 10 -> 11 threads, presented 120 times
#
# An asset cannot make a process spawn fewer threads, and the boot that had the
# wallpaper got further than the one without any wallpaper work to do. So the
# wallpaper is not what decides whether the UI arrives -- this port's SpringBoard
# bring-up is flaky and b476 was one draw from that distribution. The way to get
# a screen to look at is to boot again.
#
# THE STOP CONDITION IS A MEASUREMENT
#
# The last `OP2 FB TL min` line's panel_nz FRACTION. The boot logo reads
# 4/412 = 1.0%; the b476 home screen read 410/412 = 99.5%. 5% is clear of the
# logo's noise floor (~50-60 dwords of console text) and far below any real UI.
# `shown >= 5` also stops it, because shown is the surface id the driver chose
# to display and 5 is the home screen's pair-partner of 2.
#
# Each attempt is a full boot (~12 min capture + the wait for fastboot), so this
# is meant to be left running.
set -uo pipefail
cd "$(dirname "$0")/.."

TRIES="${1:-6}"
LIVE="${2:-700}"
RING="${3:-120}"

for i in $(seq 1 "$TRIES"); do
    tag="b478h$i"
    echo "=== attempt $i of $TRIES: $tag ==="
    SKIP_ROOTFS=1 ./tools/b478-run.sh "$tag" "$LIVE" "$RING" \
        > "out/m2-$tag.out" 2>&1
    log="/tmp/$tag-live.log"
    if [[ ! -s "$log" ]]; then
        echo "    no log at all -- next attempt"
        continue
    fi

    last=$(grep -a 'OP2 FB TL min' "$log" | tail -1)
    num=$(printf '%s' "$last" | sed -n 's/.*panel_nz=\([0-9]*\)\/\([0-9]*\).*/\1/p')
    den=$(printf '%s' "$last" | sed -n 's/.*panel_nz=\([0-9]*\)\/\([0-9]*\).*/\2/p')
    shown=$(printf '%s' "$last" | sed -n 's/.*shown=\([0-9]*\).*/\1/p')
    swp=$(grep -a 'OP2 FB SW:' "$log" | tail -1 | sed -n 's/.*swap=\([0-9]*\).*/\1/p')
    mean=$(grep -a 'OP2 FB ASCII min: frame' "$log" | tail -1 | sed -n 's/.*mean=\([0-9]*\).*/\1/p')

    pct=0
    if [[ -n "$num" && -n "$den" && "$den" != "0" ]]; then
        pct=$(( num * 100 / den ))
    fi
    echo "    swap=${swp:-?} shown=${shown:-?} panel=${pct}% mean=${mean:-?}"

    if (( pct >= 5 )) || [[ "${shown:-0}" -ge 5 ]]; then
        echo "=== UI ARRIVED on attempt $i ($tag): panel ${pct}%, shown ${shown}, mean ${mean:-?} ==="
        echo "    log: $log"
        exit 0
    fi
    echo "    still the boot logo -- next attempt"
done

echo "=== no attempt reached the UI in $TRIES tries ==="
exit 1
