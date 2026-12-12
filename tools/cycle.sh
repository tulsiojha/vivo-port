#!/bin/bash
# Two-boot test cycle for the vivo Y21L.
#
#   tools/cycle.sh [capture_seconds] [outfile]
#
#   BOOT2_ONLY=1 tools/cycle.sh [capture_seconds] [outfile]
#       Skip boot 1 and only replay the ring left by a previous boot 1.
#       Use this when boot 1 already ran to its cap but boot 2's flash failed:
#       the ring lives in RAM, so as long as the phone was not POWER CYCLED
#       (a USB re-plug is fine -- it does not cut battery power) the 600 s
#       boot-1 run does not have to be repeated. Turns a 10-minute cycle into
#       about two minutes.
#
# There are TWO boot images on purpose:
#
#   out/vivo-xnu-b1.img  built WITHOUT VIVO_DUMP_RAMOOPS -- the shim skips the
#                        USB settle entirely and hands off to XNU immediately.
#                        Boot 1 must be fast: the shim's watchdog bites at 35 s
#                        and every second spent enumerating USB is a second XNU
#                        does not get.
#
#   out/vivo-xnu-b2.img  built WITH VIVO_DUMP_RAMOOPS -- the shim brings up the
#                        CDC-ACM console, replays the ramoops ring from the
#                        previous boot, then continues to XNU.
#
# This bootloader refuses "fastboot boot" while locked, so images go through
# the boot partition and are triggered with "fastboot reboot".
set -uo pipefail
cd "$(dirname "$0")/.."

SECS="${1:-80}"
# How long boot 1 runs before the op2_maxboot cap fires, and how long to wait
# for the device to come back to fastboot after it. DEADLINE must be the cap
# plus real margin: B267 (cap 900, deadline 920) and B268 (cap 600, deadline
# 620) both failed at "did not return to fastboot" with only 20 s of it, so the
# margin is now 60 s and the cap is read from the image itself rather than
# repeated here -- a hard-coded number drifts the moment mkimages changes.
FBWAIT="${FBWAIT:-300}"
OUT="${2:-out/m2-b$(date +%H%M).log}"
B1="${B1:-out/vivo-xnu-b1.img}"
B2="${B2:-out/vivo-xnu-b2.img}"
BOOT2_ONLY="${BOOT2_ONLY:-0}"

if [[ -z "${DEADLINE:-}" ]]; then
    _cap=$(strings "$B1" 2>/dev/null | sed -n 's/.*op2_maxboot=\([0-9]*\).*/\1/p' | head -1)
    if [[ -n "$_cap" ]]; then
        DEADLINE=$((_cap + 60))
    else
        DEADLINE=305
        echo "!! no op2_maxboot in $B1 -- assuming a 300 s cap" >&2
    fi
fi

for f in "$B1" "$B2"; do
    [[ -f "$f" ]] || { echo "no image $f" >&2; exit 1; }
done

# b645 -- ENUMERATION IS NOT LIVENESS.
#
# b645's first attempt cost a cycle: `fastboot devices` listed the phone, the
# flash then died with usb_write e00002ed, and a getvar failed the same way on
# the READ path. A wedged LK fastboot stack keeps the USB device enumerated, so
# "does `fastboot devices` print anything" answered a different question from
# the one being asked -- and answered it yes.
#
# The probe is a read: safe on a healthy device, cannot touch the boot
# partition. It retries a few times first, because a phone that has just
# re-entered fastboot can enumerate a moment before LK answers, and aborting a
# healthy cycle on that transient would be worse than the failure being fixed.
fastboot_alive() {
    local i out
    for i in 1 2 3 4 5; do
        if out=$(fastboot_timeout 20 getvar version 2>&1); then
            case "$out" in
            *"version:"*) return 0 ;;
            esac
        fi
        sleep 1
    done
    return 1
}

wait_fastboot() {
    local i
    for i in $(seq 1 "${1:-90}"); do
        if fastboot devices 2>/dev/null | grep -q .; then
            fastboot_alive && return 0
            echo "    !! enumerated but WEDGED -- getvar fails on the read path" >&2
            echo "    !! a wedged LK fastboot stack clears ONLY on a physical" >&2
            echo "       power cycle. Unplugging the cable does not clear it." >&2
            echo "       Hold power until the phone is off, then boot it into" >&2
            echo "       fastboot again (volume down + power)." >&2
            return 2
        fi
        sleep 1
    done
    return 1
}

# macOS has no timeout(1). A dead USB endpoint makes some fastboot builds block
# forever waiting for a device -- the vivo build does, which is how B88b sat
# silent for 4 minutes with no flash output at all. Bound every flash.
#
# Do NOT hand-roll this with `fastboot & ... kill -0 $pid`: a background child
# that has exited stays a zombie until it is waited on, and `kill -0` succeeds
# on a zombie, so the poll never sees it finish and every flash "times out".
# perl's alarm survives exec, so the fastboot process itself gets SIGALRM.
# 142 = 128 + SIGALRM.
fastboot_timeout() {
    local secs="$1"
    shift
    perl -e 'alarm shift; exec @ARGV' "$secs" fastboot "$@"
}

# Recover a wedged USB endpoint.
#
# After a successful flash this device leaves the host's USB interface in a
# state where the NEXT write fails immediately with e00002ed (kIOReturnNotOpen)
# or e000404f, while reads keep working. That makes it look like a mystery:
# `fastboot devices` answers normally, so nothing appears to be wrong. It is
# not a per-binary problem -- Google's and the vivo build fail identically.
#
# Two traps, both learned the hard way:
#
#  1. A wedged endpoint still answers `fastboot devices`, so a successful
#     listing is NOT proof that anything was delivered. `fastboot
#     reboot-bootloader` reports OKAY and does nothing.
#  2. The wedge only clears when the phone actually resets. The command often
#     has to be issued several times before LK acts on it, and the proof that
#     it worked is the device DISAPPEARING from the bus -- not a reply.
#
# So: keep issuing the reset until the device leaves, then wait for it to come
# back. Typically takes 30-60 s. If nothing works, the phone needs a physical
# power cycle (a failed LK transfer can wedge its own fastboot stack too).
# A failed or unhealthy transfer is NOT recoverable from the host.
#
# The phone's LK fastboot stack wedges on a failed bulk transfer and only a
# physical power cycle clears it. `fastboot reboot-bootloader` and `fastboot
# reboot` are refused with e00002ed at that point, and looping them makes
# things worse -- it was tried repeatedly and never once recovered the link.
#
# So do not try. Stop, say so plainly, and wait for the operator to unplug the
# phone. This is a deliberate policy, not a missing feature.
usb_needs_replug() {
    echo "    !! flash failed -- the USB endpoint is dead." >&2
    echo "    !! A POWER CYCLE is required, not a replug: unplugging the" >&2
    echo "    !!  cable leaves the LK fastboot stack wedged. Hold power" >&2
    echo "    !!  until the phone is off, then volume-down + power." >&2
    echo "    !! (not retrying: a wedged LK fastboot stack only clears on a" >&2
    echo "    !!  physical power cycle, and reboot commands are refused.)" >&2
}

# Is the USB endpoint actually usable?
#
# `fastboot devices` only reports USB enumeration, and a wedged endpoint keeps
# enumerating perfectly -- that is why B104's "device present" check passed
# while every real transfer failed with e00002ed. getvar performs an actual
# bulk read, so it is the only honest health probe.
fb_healthy() {
    local out
    out=$(perl -e 'alarm 20; exec @ARGV' fastboot getvar version 2>&1)
    printf '%s\n' "$out" | grep -qi "e00002\|FAILED" && return 1
    printf '%s\n' "$out" | grep -qi "version:" || return 1
    return 0
}

# Flash the boot partition and verify the transfer really completed.
#
# The old form was `fastboot flash ... | grep FAILED && exit 1`, which is
# inverted under `set -o pipefail`: the pipeline reports fastboot's non-zero
# status even when grep matched, so the guard never fired and the script
# happily continued after a failed write (B41).
#
# The success marker is matched case-insensitively on purpose: Google's
# platform-tools prints "Finished. Total time:", the vivo build prints
# "finished. total time:". A case-sensitive match made every vivo flash look
# like a failure.
#
# A USB error is NOT retried and NOT worked around by rebooting -- see
# usb_needs_replug above. The cycle stops and asks for a physical re-plug.
flash_boot() {
    local img="$1" out rc
    # Probe before spending a flash attempt: a wedged endpoint fails the write
    # after a full 10 MB send, which wastes a cycle and can wedge LK further.
    if ! fb_healthy; then
        usb_needs_replug
        return 1
    fi
    out=$(fastboot_timeout 120 flash boot "$img" 2>&1)
    rc=$?
    printf '%s\n' "$out" | sed 's/^/    /'
    if (( rc == 142 )); then
        echo "    !! fastboot timed out" >&2
        usb_needs_replug
        return 1
    fi
    if printf '%s\n' "$out" | grep -qiE "e00002ed|e000404f"; then
        usb_needs_replug
        return 1
    fi
    if printf '%s\n' "$out" | grep -qi "FAILED"; then
        usb_needs_replug
        return 1
    fi
    printf '%s\n' "$out" | grep -qi "finished" || { usb_needs_replug; return 1; }
    return 0
}

# Flash with one retry.
#
# The e00002ed write failure is transient and is not confined to the second
# flash in a session: B157 hit it on the *first* flash of a fresh session,
# right after the previous cycle left the device sitting in fastboot. A retry
# after a pause succeeded in B156 and is far cheaper than giving up, which
# costs a re-plug plus a whole boot.
flash_boot_retry() {
    local img="$1"
    flash_boot "$img" && return 0
    echo "    retrying the flash once after a pause" >&2
    sleep 8
    flash_boot "$img"
}

# Confirm the device actually left fastboot after "fastboot reboot".
#
# B49 lost a whole boot to this: "fastboot reboot" returned success but the
# phone stayed in fastboot, so boot 1 never ran, the ramoops ring was never
# written, and boot 2 reported "no valid previous log (sig/size mismatch)".
# The failure is silent -- the cycle still completes and still captures bytes,
# they are just the wrong bytes. Re-issuing the reboot clears the USB state
# (the e00002c0 family) and the retry takes.
wait_leave_fastboot() {
    local tries="${1:-3}" i
    for ((i = 1; i <= tries; i++)); do
        fastboot reboot >/dev/null 2>&1
        local j
        for j in $(seq 1 15); do
            fastboot devices 2>/dev/null | grep -q . || return 0
            sleep 1
        done
        echo "    reboot did not take, retrying ($i/$tries)" >&2
    done
    return 1
}

# The initial wait must cover a whole boot-2 loop when the phone is stuck
# replaying one: a boot-2 image resets and LK immediately boots it again, so
# fastboot is only visible for a moment somewhere inside a ~210 s period.
# 60 s frequently lands entirely between two windows and reports "device not
# in fastboot" on a phone that is perfectly healthy. Override for the case
# where the phone is known to be looping.
# b645 -- two different failures, two different sentences. wait_fastboot
# returns 1 for "no device" and 2 for "enumerated but wedged", and the wedged
# branch has already said what to do. Printing "device not in fastboot" over
# the top of it would send the operator looking for a cable problem.
wait_fastboot "${FBINIT:-60}"
FB_RC=$?
if [[ "$FB_RC" -ne 0 ]]; then
    [[ "$FB_RC" -eq 1 ]] && echo "!! device not in fastboot" >&2
    exit 4
fi

if [[ "$BOOT2_ONLY" == "1" ]]; then
    echo "=== BOOT2_ONLY: skipping boot 1, replaying the existing ring ==="
    echo "    (valid only if the phone was re-plugged, not power cycled)"
else
    echo "=== boot 1: $B1 ==="
    flash_boot_retry "$B1" || { echo "!! flash failed" >&2; exit 1; }
    wait_leave_fastboot 3 || { echo "!! boot 1 never started" >&2; exit 1; }
    echo "    running; hard cap at ${DEADLINE}s"
    sleep "$DEADLINE"
    if ! wait_fastboot "$FBWAIT"; then
        echo "!! did not return to fastboot" >&2
        exit 2
    fi
    echo "=== boot 1 done, device in fastboot ==="

    # Re-enumerate the USB stack before the second flash.
    #
    # B156 lost a full 200 s boot to this: the boot-1 flash took, boot 1 ran
    # its full cap and reset into fastboot, and then the boot-2 write died
    # with e00002ed on the very first "Sending 'boot'". fb_healthy() cannot
    # catch it -- getvar is a bulk read, and reads keep working when writes
    # do not -- so the only symptom is a dead write after the expensive part
    # of the cycle has already been paid for.
    #
    # "fastboot reboot-bootloader" resets LK back into fastboot, which
    # re-enumerates the device without touching DRAM: the ramoops ring is a
    # reserved region at the top of physical memory and survives a warm
    # reset, so only a power cycle clears it. REBOOT_BL=0 skips this.
    if [[ "${REBOOT_BL:-1}" == "1" ]]; then
        echo "    re-enumerating USB before boot 2"
        fastboot_timeout 20 reboot-bootloader >/dev/null 2>&1 || true
        wait_fastboot 60 || echo "    (no fastboot after reboot-bootloader; trying anyway)"
    fi
fi

echo "=== boot 2: $B2, capturing ${SECS}s ==="
python3 tools/m2-capture.py "$SECS" "$OUT" >/dev/null 2>&1 &
CAP=$!
sleep 2
if ! flash_boot_retry "$B2"; then
    kill "$CAP" 2>/dev/null
    echo "!! flash failed" >&2
    exit 1
fi
wait_leave_fastboot 3 || echo "!! boot 2 may not have started" >&2
wait "$CAP" 2>/dev/null

SZ=$(wc -c < "$OUT" 2>/dev/null || echo 0)
echo "=== captured $SZ bytes -> $OUT ==="
[[ "$SZ" -gt 0 ]] || { echo "!! empty capture: check that $B2 has the dump" >&2; exit 3; }
