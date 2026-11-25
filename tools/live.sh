#!/bin/bash
# Single-boot LIVE run for the vivo Y21L: one flash, one boot, one log.
#
#   tools/live.sh [capture_seconds] [outfile]
#
# What changed and why this is one boot instead of two
# ----------------------------------------------------
#
# Boot 2 existed only to replay boot 1's ramoops ring over USB, because the
# shim's console died at handoff and XNU printed to the ring and nowhere else.
# Two things now make that unnecessary:
#
#   1. shim/main.c, under VIVO_USB_LIVE, brings the CDC-ACM gadget up in a
#      NORMAL boot. Before this, usb_console_init() only ever ran inside
#      dump_prev_ramoops(), which is compiled for boot 2 alone -- so in boot 1
#      the controller was left detached by LK and the host saw no device.
#
#   2. bsd/dev/op2_usb_ci.c installs op2_usb_putc_hook from PE_init_iokit(),
#      so every character that reaches the ramoops ring also goes to the
#      bulk-IN endpoint, live, from IOKit matching onwards.
#
# Together: the shim's own output covers the loader, XNU covers everything
# after, and there is nothing left for boot 2 to replay.
#
# The one thing that MUST be right
# --------------------------------
#
# The tty has to be opened while the SHIM still owns EP0. macOS issues class
# requests when a port is opened, and after handoff nothing services EP0 (the
# kernel console is TX-only on purpose -- servicing control transfers from a
# console hook would mean sleeping inside kprintf). So the capture is started
# BEFORE the flash, and it opens the port exactly once and never reopens.
#
# That is also why this uses tools/live-capture.py rather than
# tools/m2-capture.py: the latter reopens on every disconnect.
set -uo pipefail
cd "$(dirname "$0")/.."

SECS="${1:-340}"
OUT="${2:-out/live-$(date +%H%M).log}"
IMG="${IMG:-out/vivo-xnu-b1.img}"

[[ -f "$IMG" ]] || { echo "no image $IMG" >&2; exit 1; }

wait_fastboot() {
    local i
    for i in $(seq 1 "${1:-90}"); do
        fastboot devices 2>/dev/null | grep -q . && return 0
        sleep 1
    done
    return 1
}

# macOS has no timeout(1); perl's alarm survives exec, so fastboot itself gets
# SIGALRM. 142 = 128 + SIGALRM.
fastboot_timeout() {
    local secs="$1"
    shift
    perl -e 'alarm shift; exec @ARGV' "$secs" fastboot "$@"
}

usb_needs_replug() {
    echo "    !! flash failed -- the USB endpoint is dead." >&2
    echo "    !! UNPLUG the phone and plug it back in, then say it is ready." >&2
}

# `fastboot devices` only proves enumeration; a wedged endpoint keeps
# enumerating while every real transfer fails. getvar is an actual bulk read.
fb_healthy() {
    local out
    out=$(perl -e 'alarm 20; exec @ARGV' fastboot getvar version 2>&1)
    printf '%s\n' "$out" | grep -qi "e00002\|FAILED" && return 1
    printf '%s\n' "$out" | grep -qi "version:" || return 1
    return 0
}

flash_boot() {
    local img="$1" out rc
    if ! fb_healthy; then
        usb_needs_replug
        return 1
    fi
    out=$(fastboot_timeout 120 flash boot "$img" 2>&1)
    rc=$?
    printf '%s\n' "$out" | sed 's/^/    /'
    (( rc == 142 )) && { echo "    !! fastboot timed out" >&2; usb_needs_replug; return 1; }
    printf '%s\n' "$out" | grep -qiE "e00002ed|e000404f" && { usb_needs_replug; return 1; }
    printf '%s\n' "$out" | grep -qi "FAILED" && { usb_needs_replug; return 1; }
    printf '%s\n' "$out" | grep -qi "finished" || { usb_needs_replug; return 1; }
    return 0
}

flash_boot_retry() {
    flash_boot "$1" && return 0
    echo "    retrying the flash once after a pause" >&2
    sleep 8
    flash_boot "$1"
}

# "fastboot reboot" can report OKAY and leave the phone in fastboot, which
# silently costs the whole boot: the ring is never written and the capture is
# empty. Prove it left.
wait_leave_fastboot() {
    local tries="${1:-3}" i j
    for ((i = 1; i <= tries; i++)); do
        fastboot reboot >/dev/null 2>&1
        for j in $(seq 1 15); do
            fastboot devices 2>/dev/null | grep -q . || return 0
            sleep 1
        done
        echo "    reboot did not take, retrying ($i/$tries)" >&2
    done
    return 1
}

if ! wait_fastboot "${FBINIT:-60}"; then
    echo "!! device not in fastboot" >&2
    exit 4
fi

echo "=== live run: $IMG, window ${SECS}s ==="
echo "    starting the reader BEFORE the flash: it must open the tty while"
echo "    the shim still services EP0, and it never reopens"

python3 tools/live-capture.py "$SECS" "$OUT" &
CAP=$!
sleep 1

if ! flash_boot_retry "$IMG"; then
    kill "$CAP" 2>/dev/null
    echo "!! flash failed" >&2
    exit 1
fi
wait_leave_fastboot 3 || echo "!! boot may not have started" >&2

echo "    booting; the capture ends when the device resets at op2_maxboot"
wait "$CAP" 2>/dev/null

SZ=$(wc -c < "$OUT" 2>/dev/null || echo 0)
echo "=== captured $SZ bytes -> $OUT ==="
[[ "$SZ" -gt 0 ]] || { echo "!! empty capture" >&2; exit 3; }

echo "--- did XNU take over the console? ---"
grep -c 'OP2 USBCON' "$OUT" 2>/dev/null | sed 's/^/    OP2 USBCON lines: /'
grep -c '^\[SHIM\]' "$OUT" 2>/dev/null | sed 's/^/    [SHIM] lines:     /'
grep -m1 'OP2 USBCON: live console on EP3 IN' "$OUT" 2>/dev/null | sed 's/^/    /'
