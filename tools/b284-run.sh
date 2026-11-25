#!/bin/bash
# b284: does reading the GPU SMMU context banks work now that gcc_smmu_cfg_clk
# and gcc_gfx_tcu_clk are ungated?  b283 died mid-line at "OP2 GPU8916: SMMU
# secur" -- the read hung the bus and reset the SoC.
#
# Same shape as b276-run.sh: the live console only exists for a couple of
# seconds after handoff, so the reader starts immediately after "fastboot
# reboot" and reopens the port in a loop. The live log is not authoritative
# (the TX buffer drops queued bytes on reset) -- the ramoops ring is, and that
# comes from boot 2.
#
# op2_gpu=57 = ON|TZ|SEC|CB, i.e. probe + TZ query + PTBL_INIT/restore_sec_cfg
# + context-bank read, with TUNE and VBIF left off. That is deliberately the
# same value b283 used, so the clock ungating is the only variable.
set -uo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-b284}"
LIVE_SECS="${2:-30}"
fb() { perl -e 'alarm 120; exec @ARGV' "$@" 2>&1; }

wait_fastboot() {
    local i
    for i in $(seq 1 "${1:-400}"); do
        fastboot devices 2>/dev/null | grep -q . && return 0
        sleep 1
    done
    return 1
}

start_boot() {
    local img="$1" out="$2" secs="$3"
    fb fastboot flash boot "$img" | tail -2
    fastboot reboot >/dev/null 2>&1
    python3 tools/m2-capture.py "$secs" "$out" >/dev/null 2>&1
    echo "    $out: $(wc -c < "$out" 2>/dev/null) bytes"
}

echo "=== boot 1 (cap 300), live capture ${LIVE_SECS}s ==="
start_boot out/vivo-xnu-b1.img "/tmp/${TAG}-live.log" "$LIVE_SECS"

echo "    --- GPU lines seen live ---"
grep -a "GPU8916" "/tmp/${TAG}-live.log" 2>/dev/null | sed 's/^/    /' | tail -40

if wait_fastboot 400; then
    echo "    back in fastboot"
else
    echo "!! never returned to fastboot"; exit 2
fi

echo "=== boot 2: ring replay, capture 70 s ==="
start_boot out/vivo-xnu-b2.img "/tmp/${TAG}-ring.log" 70
echo "    --- GPU lines from the ring ---"
grep -a "GPU8916" "/tmp/${TAG}-ring.log" 2>/dev/null | sed 's/^/    /' | tail -40
echo "done"
