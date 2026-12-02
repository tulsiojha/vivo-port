#!/bin/bash
#
# b567-replay: read the RAM ring of the PREVIOUS boot.
#
# WHY THIS EXISTS. §7.84's first attempt produced a 126-byte live capture and
# the record could not say whether the shim hung or the boot ran with an
# unconfigured console. The live capture reads the HOST side of the USB
# channel; the ring is written unconditionally by ramoops_putc(), so it is the
# only witness that survives a dead console.
#
# This flashes the boot-2 image (the same kernel built with
# VIVO_DUMP_PREV_RAMOOPS), which dumps the ring before it resets the header,
# and runs the same verdict as the live runner on the result.
#
# It only makes sense if the phone has NOT been power-cycled since the boot
# whose ring you want: the ring lives in DRAM. If the phone has been off, this
# prints the ring of the boot before that instead -- so read the first lines
# and check which boot they describe before believing any of it.
#
TAG="${1:-b567-replay}"
LIVE_SECS="${2:-180}"
RECOVERY="out/recovery-b1.img"
IMG="out/b567-b2.img"
FB=~/Downloads/vivo_fastboot/fastboot
fb() { perl -e 'alarm 120; exec @ARGV' "$@" 2>&1; }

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
    [ -n "$lastnoise" ] && echo "    (no device; last non-device output: $lastnoise)" >&2
    return 1
}

if [[ ! -f "$IMG" ]]; then
    echo "!! $IMG is missing -- package it first:"
    echo "     CMDLINE=\"\$(strings -a out/b567-b1.img | grep -o '^-v debug.*maxboot=[0-9]*' | head -1)\" \\"
    echo "       ./tools/mkimages.sh && cp out/vivo-xnu-b2.img out/b567-b2.img"
    exit 2
fi
# The b2 image must be the SAME kernel as b1: a replay of a different build
# would print another boot's lines and read exactly like a result.
if ! python3 -c 'import sys; b=open(sys.argv[1],"rb").read(); sys.exit(0 if (b"b567 REGIONS box" in b and b"b567 TEXEL A at dword" in b) else 1)' "$IMG"; then
    echo "!! $IMG does not carry b567's strings -- it is not this build's boot 2."
    exit 2
fi

echo "=== b567 replay: flash the boot-2 image and read the ring ==="
if ! wait_fastboot "${WAIT_SECS:-900}"; then
    echo "!! no fastboot -- nothing flashed"; exit 2
fi
for attempt in 1 2 3; do
    if fb "$FB" flash boot "$IMG" > /tmp/flash-replay.log 2>&1; then
        tail -2 /tmp/flash-replay.log
        break
    fi
    echo "    flash attempt ${attempt} failed:"; grep -a "FAILED\|error" /tmp/flash-replay.log | sed 's/^/      /'
    fb "$FB" reboot-bootloader >/dev/null 2>&1; sleep 14
    wait_fastboot 90 || { echo "!! lost fastboot"; exit 2; }
done
fb "$FB" reboot >/dev/null 2>&1
rm -f "/tmp/${TAG}.log"
python3 tools/m2-capture.py "$LIVE_SECS" "/tmp/${TAG}.log" >/dev/null 2>&1
echo "    /tmp/${TAG}.log: $(wc -c < "/tmp/${TAG}.log") bytes"

echo
echo "    --- which boot is this a replay of? ---"
grep -a -m3 -E "PREV|previous|REPLAY|dump" "/tmp/${TAG}.log" | head -5
echo
echo "    --- the same verdict, on the ring ---"
awk '/^python3 - "\$L" <<.PY.$/{f=1;next} /^PY$/{f=0} f' tools/b567-run.sh > /tmp/v567-replay.py
python3 /tmp/v567-replay.py "/tmp/${TAG}.log"
