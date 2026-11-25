#!/bin/bash
# Build both boot images from the current kernel.
#
#   tools/mkimages.sh
#
# Produces:
#   out/vivo-xnu-b1.img   no ramoops dump -- fast handoff, this is boot 1
#   out/vivo-xnu-b2.img   ramoops dump enabled -- this is boot 2, the one whose
#                         console the host captures
#
# Both carry the same XNU payload; the only difference is whether the shim
# spends ~13 s bringing up USB before handing off.
set -euo pipefail
cd "$(dirname "$0")/.."

KERNEL="${KERNEL:-xnu/BUILD/obj/DEVELOPMENT_ARM64_MSM8916/kernel.development.msm8916}"
ADT="${ADT:-out/vivo.adt}"
PAYLOAD="out/payload-xnu.bin"
PAYLOAD2="out/payload-xnu-b2.bin"

# Override with CMDLINE=... to run a focused diagnostic without editing this file.
#
# cpus=2, not 4: the qcom,arm-cortex-acc release works for core 1 (0xb098000)
# but B63 showed core 2 (0xb0a8000) stalling CPU 0 inside the ACC block, which
# burns the whole boot on the 120s cap. Two cores is the largest configuration
# currently known to boot, and it is enough to keep the dualq scheduler healthy.
#
# trace_syscalls=1 is NOT optional for diagnostics. It gates the entire
# syscall hook in osfmk/arm64/sleh.c, so without it there is no `spawn:`, no
# `pthread_kill`, no `ABORT_STACK` and no filesystem probe -- the log looks
# like a boot that did nothing. cs_enforcement_disable=1 and
# launchd_unsecure_cache=1 are likewise needed for the userspace to get as far
# as launchd. B89 lost a whole cycle to this: the default here did not carry
# them, so rebuilding silently reset the cmdline that the working runs used.
#
# op2_maxboot is the unconditional wall-clock cap; op2_deadline is the *hang*
# detector (no console output AND no eMMC reads for N s). Host side,
# tools/cycle.sh DEADLINE must be >= op2_maxboot or it polls for fastboot on a
# device that has not reset yet -- and because the ramoops ring is circular,
# a boot that runs longer than the host waits produces a capture that looks
# empty rather than late.
#
# Correction (B164): the deadline panic does NOT dump more than the maxboot
# panic on this board. Both call op2_cpu_dump_status() and then panic(); the
# exit-ring/spawn-ring/eMMC/FB dumps sit inside
# `#if defined(ARM64_BOARD_CONFIG_MSM8994)` in
# pexpert/arm/pe_identify_machine.c and are compiled out for MSM8916. An
# earlier version of this comment claimed otherwise and the idea propagated
# into a review of the port. If those rings are wanted, widen that guard.
#
# Keep the two in the same ratio the working runs use (290/300). They were
# 590/600 for one experiment (B159) and the default was left behind, which
# meant a plain `tools/mkimages.sh` produced an image that cycle.sh would
# abandon 285 s early. The defaults now match the command line that B163 and
# B164 actually booted (253/255 bytes).
#
# The cap used to be 120 s, on the reasoning that "every diagnostic completes
# by ~t=50 s". That was wrong about where the boot time goes. B97c showed the
# eMMC read counter still climbing at the deadline -- 1,110,256 reads at
# t=80 s, 1,158,352 at t=115 s, ~1370 reads/s -- with SpringBoard parked in
# libdyld.dylib (+0x5dac) having read ~594 MB of the 1.27 GB dyld cache. It is
# not hung, it is starved: this part services reads in 512-byte PIO chunks.
# 300 s gives SpringBoard room to finish paging in the frameworks it needs.
# Keep op2_deadline well below it so a genuine hang still wins the race.
#
# THE CMDLINE MUST FIT IN 255 BYTES. XNU's boot_args.CommandLine is a fixed
# char[256]; the loader copies into it and silently drops the tail. B96's
# cmdline was 262 bytes, so the last 6 characters -- "mmcrw=1" -- never
# reached the kernel, leaving only a bare "e". The kernel therefore booted
# with no emmcrw argument and reported:
#
#     OP2 eMMC: read-only mode (pass emmcrw=1 to allow writes)
#     vfs_mountroot: root mounted READ-ONLY
#
# That is a silent, invisible failure: the boot still works, it just cannot
# write anything, so SpringBoard can never persist its state. The guard below
# makes the overflow loud instead. Dropped to pay for it: op2_top, op2_poke
# (default 0) and trace_syscalls -- the syscall trace floods the 256 KB
# ramoops ring, and ring space is worth more than the trace now.
#
# PER-IMAGE TIME CAPS.
#
# Boot 1 and boot 2 want opposite things, so they no longer share a cmdline:
#
#   boot 1 is the real boot. Its cap is how long the phone stays usable, so
#   it should be long enough to unlock it, open apps and reproduce a problem.
#   It was 300 s, which is roughly when SpringBoard finally reaches the Home
#   Screen -- so every interactive session ended just as it became useful.
#
#   boot 2 exists only to replay boot 1's ring over USB, and that replay is
#   finished seconds after the shim starts. Its cap is pure dead time between
#   one cycle and the next fastboot window, so keep it short.
#
# op2_deadline is the silence detector, not the cap: it fires when the console
# has said nothing for that many seconds. It must stay just under the cap or
# it will reset a healthy but quiet boot.
#
# op2_dump_at is dropped (0 disables it). A task dump at 60 s is noise in an
# interactive run, and the 16 bytes it frees matter against the 255-byte limit.
#
# op2_gpu=1 runs the Adreno 306 stage A probe (OP2GPU8916.cpp) at platform-expert
# start: power the oxili domain, enable its GCC clocks, read the identification
# registers back. Baked into the base line on purpose -- B89 lost a cycle because
# a diagnostic arg lived only on the command line and the next rebuild silently
# dropped it. The probe fails safe: if the GDSC never asserts PWR_ON it returns
# without writing a clock or reading the core, so a missing GPU rail costs the
# probe and nothing else. It re-logs its result every 60 s, because the ramoops
# ring keeps only its tail and an early-boot line is scrolled out long before the
# capture at the cap.
BASE_CMDLINE="${BASE_CMDLINE:--v debug=0x14e serial=3 cpus=2 keepsyms=1 cs_enforcement_disable=1 launchd_unsecure_cache=1 op2fb_hz=15 op2fb_scanout=1 op2fb_client_ui=1 op2fb_double=0 op2fb_keepon=1 rd=emmcroot0 emmcroot=system emmcrw=1 op2_gpu=1}"
MAXBOOT1="${MAXBOOT1:-900}"; DEADLINE1="${DEADLINE1:-880}"
MAXBOOT2="${MAXBOOT2:-60}";  DEADLINE2="${DEADLINE2:-50}"

if [[ -n "${CMDLINE:-}" ]]; then
    # Explicit override: the same line for both images, as before.
    CMDLINE_B1="$CMDLINE"
    CMDLINE_B2="$CMDLINE"
else
    CMDLINE_B1="$BASE_CMDLINE op2_deadline=$DEADLINE1 op2_maxboot=$MAXBOOT1"
    CMDLINE_B2="$BASE_CMDLINE op2_deadline=$DEADLINE2 op2_maxboot=$MAXBOOT2"
fi

for pair in "boot1:$CMDLINE_B1" "boot2:$CMDLINE_B2"; do
    name="${pair%%:*}"
    line="${pair#*:}"
    if (( ${#line} > 255 )); then
        echo "refusing: $name cmdline is ${#line} bytes, limit is 255 (boot_args.CommandLine[256])." >&2
        echo "          the tail would be silently truncated; drop something." >&2
        exit 1
    fi
    echo "   $name cmdline ${#line}/255 bytes"
done

[[ -f "$KERNEL" ]] || { echo "missing kernel $KERNEL" >&2; exit 1; }
[[ -f "$ADT" ]]    || { echo "missing adt $ADT" >&2; exit 1; }

echo "== payloads =="
python3 tools/mkpayload.py "$KERNEL" "$ADT" "$PAYLOAD"  --cmdline "$CMDLINE_B1"
python3 tools/mkpayload.py "$KERNEL" "$ADT" "$PAYLOAD2" --cmdline "$CMDLINE_B2"

echo
# VIVO_SKIP_SDHCI: the shim carries an early eMMC probe from the M0 work. It
# faults partway through its register dump (data abort at FAR=0xFD512044 while
# reading TLMM_SDC1_CTL) and, because the shim has no recovery path, it never
# reaches the payload. XNU's own driver does the real eMMC bring-up, so the
# shim's probe is dead weight -- keep it off.
export VIVO_SKIP_SDHCI=1

echo "== boot 1 (no dump, live USB console) =="
# VIVO_USB_LIVE brings the CDC-ACM gadget up in a normal boot so that XNU's
# op2_usb_ci.c has a configured bulk-IN endpoint to append to. LK's boot path
# detaches the device on the way out, so without this boot 1 emits nothing over
# USB at all. Set LIVE=0 to go back to a silent boot 1 (and keep needing boot 2).
if [[ "${LIVE:-1}" == "1" ]]; then
    VIVO_USB_LIVE=1 python3 shim/build.py --payload "$PAYLOAD" --output out/vivo-xnu-b1.img
else
    python3 shim/build.py --payload "$PAYLOAD" --output out/vivo-xnu-b1.img
fi

echo
echo "== boot 2 (ramoops dump) =="
VIVO_DUMP_RAMOOPS=1 python3 shim/build.py --payload "$PAYLOAD2" --output out/vivo-xnu-b2.img

echo
echo "== sanity =="
for f in out/vivo-xnu-b1.img out/vivo-xnu-b2.img; do
    n=$(strings -a "$f" | grep -c "PREVIOUS RAMOOPS" || true)
    printf '%-24s %8d bytes  dump_strings=%s\n' "$f" "$(stat -f%z "$f")" "$n"
done
