#!/bin/bash
# b324: b323 with the page scan fixed. Same driver, same hypotheses.
#
# b323 fixed the point size (GRAS_SU_POINT_MINMAX 0xffc00010, POINT_SIZE 8, from
# fd3_emit.c:928) and added a draw into the status page. Two things came back:
#
#   step 0-2: fences 3/3 changed 0    the point size alone is not the answer
#   page draw: changed 768 first 256=0xdeadbeef
#
# The second line is b324's reason for existing: it is a BUG IN THE PROBE, not
# a result. 768 is exactly the whole scanned window and 0xdeadbeef is A306_FILL
# -- the page was untouched. The page is filled with A306_FILL and the render
# targets with A306_TGT_PATTERN, and the page draw was scanned with the
# target's sentinel, so every dword counted as a change. A sentinel that does
# not match what the region was filled with turns "nothing happened" into
# "everything happened", and both read as a result in a log line.
#
# b324 adds op2_c3_page_scan(), which compares against A306_FILL, and stops the
# page draw from publishing itself as a ladder step index (b323 set
# firstPixel = A306_D4_STEPS, which made the confirmation draw repeat a state
# that was never measured -- and it hung, 2/3).
#
# The question is unchanged and it is the only one left:
#
#   page draw: red at dw 256   the RB writes at BUF_BASE, raw. The pipe was
#                              never the problem; the 64 KiB target or the
#                              scan was.
#   page draw: other change    the RB writes at BUF_BASE, elsewhere -- a
#                              mapping bug, and the dword says which.
#   page draw: changed 0       four 64 KiB targets AND the status page all
#                              untouched, so the RB writes nowhere we can see.
#                              That is "no fragment reaches the RB", and the
#                              next experiment is the vertex path, not another
#                              register.
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b319}"
LIVE_SECS="${2:-30}"
fb() { perl -e 'alarm 120; exec @ARGV' "$@" 2>&1; }

wait_fastboot() {
    local i
    for i in $(seq 1 "${1:-400}"); do
        fb fastboot devices 2>/dev/null | grep -q . && return 0
        sleep 1
    done
    return 1
}

flash_boot() {
    local img="$1" attempt
    for attempt in 1 2 3; do
        if fb fastboot flash boot "$img" > /tmp/flash.log 2>&1; then
            tail -2 /tmp/flash.log
            return 0
        fi
        echo "    flash attempt ${attempt} FAILED:"
        grep -a "FAILED\|error" /tmp/flash.log | sed 's/^/      /'
        # e000404f (write) and e00002ed (read) both clear with a bootloader
        # restart; a plain retry does not.
        fb fastboot reboot-bootloader >/dev/null 2>&1
        sleep 14
        wait_fastboot 90 || return 1
        sleep 2
    done
    return 1
}

start_boot() {
    local img="$1" out="$2" secs="$3"
    rm -f "$out"
    if ! flash_boot "$img"; then
        echo "!! could not flash $img - NOT capturing (a stale ring would lie)"
        return 1
    fi
    fb fastboot reboot >/dev/null 2>&1
    python3 tools/m2-capture.py "$secs" "$out" >/dev/null 2>&1
    echo "    $out: $(wc -c < "$out" 2>/dev/null) bytes"
}

echo "=== boot 1 (cap 300), live capture ${LIVE_SECS}s ==="
start_boot out/vivo-xnu-b1.img "/tmp/${TAG}-live.log" "$LIVE_SECS" || exit 2

echo "    --- GPU lines seen live ---"
grep -a "GPU8916" "/tmp/${TAG}-live.log" 2>/dev/null | sed 's/^/    /' | tail -40

if wait_fastboot 400; then
    echo "    back in fastboot"
else
    echo "!! never returned to fastboot"; exit 2
fi

echo "=== boot 2: ring replay, capture 70 s ==="
start_boot out/vivo-xnu-b2.img "/tmp/${TAG}-ring.log" 70 || exit 2
echo "    --- GPU lines from the ring ---"
grep -a "GPU8916" "/tmp/${TAG}-ring.log" 2>/dev/null | sed 's/^/    /' | tail -40
echo "done"
