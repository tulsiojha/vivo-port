#!/bin/bash
#
# b604 -- THE BISECT, NOT A ROUND.
#
# WHAT b603 DID (docs/11 §7.141, daily log 2026-12-05)
#
#   b603 added a fragment program that reads a varying (`ldlv`), four state
#   registers, and a c0.x/c0.y scale -- every one of them gated on
#   `gOP2BandVar`, which only the BAND draw sets. It panicked twice,
#   deterministically, at arm 3 of the plugin's sweep, with IDENTICAL
#   registers both times (x0 0xfffffff007005490, x2 0xfffffff00760cc1c) and
#   only the stack address differing. A fresh full write reproduced it, so it
#   is not write corruption.
#
#   AND ITS OWN CODE NEVER RAN: `grep -c 'b603' <log>` = 0, so `gOP2BandVar`
#   was 0 at every draw and every gated block was skipped. The three layer-B
#   #defines are used only at the band call. Every draw_band site has eight
#   parameters. `A306_D4_PRIMVTX_FD3` is still 0x240. The cmdline is
#   byte-identical to b602's.
#
#   THE CONTROL SETTLED THE REST: `out/b602-b1.img` (`ff23dfb3…`) boots on
#   this same phone, minutes later -- console up, PANIC=0, `b584 C arm 3` x7,
#   band round reached, `ours 1242`. So the phone, the rootfs and the boot
#   args are all healthy and the b603 BUILD is the regression.
#
# WHAT b604 CHANGES -- ONE THING: THE NEW INSTRUCTIONS ARE GONE
#
#   Removed: the `pv` select (back to the constant 0x240), the four state
#   words, the c0.x/c0.y scale, and b603's second term in the tex-state gate.
#   KEPT: `kIr3FsVarTex` (still named by the FS-selection ternary at :7330)
#   and `gOP2BandVar` (still written by the band). So the symbol table and the
#   binary layout are b603's; only the new instructions are absent.
#
#   The image proves it both ways: it CARRIES "b603 VAR" and LACKS "b603 LINK"
#   and "b603 SCALE". That asymmetry is the preflight.
#
# THE PREDICTION, WRITTEN BEFORE THE FLASH
#
#   b604 BOOTS (console up, PANIC=0, `b584 C arm 3` present, band round runs)
#     -> the added code, or its codegen, was CAUSAL. It was not as inert as
#        the gating implied, and the next step is to find how a block that
#        cannot execute changes the sweep.
#
#   b604 PANICS at arm 3 with the same x0/x2
#     -> the new SYMBOLS and the layout they cause are causal, and the added
#        code is exonerated. The next step is a pre-existing latent fault
#        that a 44-byte const array and a 4-byte global can expose.
#
#   Anything else -- a different panic point, a new symptom -- is a third
#   outcome and gets recorded as one, not folded into either branch.
#
# WHY THIS RUNNER DOES NOT RUN VERDICT SECTION (K)
#
#   b604's band round sets `gOP2BandVar` (OP2_FB_LAYER_B_VAR is 1) and the FS
#   therefore selects `kIr3FsVarTex`, but the state words and the scale are
#   DISABLED. So the fragment stage does `ldlv` from an unset VPC slot and
#   multiplies by whatever c0.x/c0.y hold. It will almost certainly paint ONE
#   flat texel, and (K) would report that as P11 "the varying was flat" --
#   which would be a MISREADING of a build that deliberately removed the
#   machinery. (K) is not run here. The band output is a diagnostic, not a
#   measurement of the varying.
#
TAG="${1:-b604}"
LIVE_SECS="${2:-240}"
RECOVERY="out/recovery-b1.img"
IMG="out/b604-b1.img"

FB="./tools/platform-tools/fastboot"
[[ -x "$FB" ]] || FB="/opt/homebrew/bin/fastboot"
[[ -x "$FB" ]] || FB="fastboot"

fb() { perl -e 'alarm 120; exec @ARGV' "$@" 2>&1; }

wait_fastboot() {
    local i out
    for i in $(seq 1 "${1:-400}"); do
        if out=$(fb "$FB" devices 2>/dev/null); then
            case "$out" in
            *fastboot*) return 0 ;;
            esac
        fi
        sleep 1
    done
    return 1
}

preflight() {
    local img="$1" bad=0 dump=/tmp/b604-preflight.strings
    local want_sha="c4f24a1b935c7fa4464cd0ab1ff36c70a3417218ed8bd0a008ea7b947e5e9979"
    local got_sha
    got_sha=$(shasum -a 256 "$img" 2>/dev/null | cut -d' ' -f1)
    if [[ "$got_sha" != "$want_sha" ]]; then
        echo "!! $img is not the image this runner was written for."
        echo "   want $want_sha"
        echo "   got  ${got_sha:-<unreadable>}"
        return 1
    fi

    strings -a "$img" > "$dump" 2>/dev/null
    if [[ ! -s "$dump" ]]; then
        echo "!! could not read $img"; return 1
    fi

    if ! grep -q "metal=2" "$dump"; then
        echo "!! no metal=2"; bad=1
    fi
    if ! grep -q "cpus=2" "$dump"; then
        echo "!! no cpus=2 -- the phone will boot-loop at ~6 s"; bad=1
    fi
    if grep -q "op2fb_bands=1" "$dump"; then
        echo "!! op2fb_bands=1 would paint over the band"; bad=1
    fi
    local gpuarg
    gpuarg=$(grep -ao "op2_gpu=[0-9]*" "$dump" | head -1 | cut -d= -f2)
    if [[ "$gpuarg" != "2047" ]]; then
        echo "!! op2_gpu=${gpuarg:-none}, want 2047"; bad=1
    fi

    # PRESENT -- the instrument b604 keeps, and the inherited ones it must not
    # have lost. "b603 VAR" is in the band entry point, which b604 does not
    # touch; the rest are the band round's own lines.
    local t
    for t in "b603 VAR %ux%u -- the FS reads the varying" \
             "b602 CLIP %ux%u scissor %u tl 0x%08x br 0x%08x" \
             "b600 map legend . sentinel # ours X other 0 zero" \
             "b592 rep %u of %u at vsync %u tick %llu" \
             "b594 BAND PLAIN geom %ux%u pitch %u" \
             "b592 M3 armed: %u GPU draws" \
             "b590 sentinel 0x%08x into rows 0..%u of %u columns" \
             "b590 written x %u..%u y %u..%u" \
             "b590 other first %08x/%u" \
             "b590 map r%u|%s|" \
             "b587 M3 surface %u box %u phys 0x%llx" \
             "b588 DRAW LOCK %s -- one draw at a time" \
             "band %ux%u" \
             "op2gt=1"; do
        if ! grep -qF "$t" "$dump"; then
            echo "!! missing required string \"$t\" -- the build did not take"
            bad=1
        fi
    done

    # ABSENT -- THIS IS THE BISECT. b604 removed exactly these two, and their
    # presence would mean the image is b603 with a different hash.
    for t in "b603 LINK VS_OUT0" "b603 SCALE c0x"; do
        if grep -qF "$t" "$dump"; then
            echo "!! $img still carries \"$t\" -- this is b603, not b604."
            bad=1
        fi
    done

    if (( bad )); then return 1; fi
    echo "    preflight: sha256 matches the b604 build; \"b603 VAR\" is IN,"
    echo "               \"b603 LINK\" and \"b603 SCALE\" are ABSENT -- the"
    echo "               new instructions are gone and the symbols are kept."
    echo "               cpus=2 metal=2 op2_gpu=2047 op2gt=1"
    return 0
}

echo "=== b604: the bisect (b603 minus its instructions) ==="
[[ -f "$IMG" ]] || { echo "!! $IMG missing"; exit 2; }
preflight "$IMG" || { echo "!! preflight REFUSED -- nothing flashed"; exit 2; }

echo "=== waiting for fastboot (up to ${WAIT_SECS:-900}s) ==="
wait_fastboot "${WAIT_SECS:-900}" || {
    echo "!! no fastboot -- nothing flashed, nothing captured"; exit 2; }

echo "=== boot: flash ${TAG}, live capture ${LIVE_SECS}s ==="
if [[ "${SKIP_FLASH:-0}" == "1" ]]; then
    echo "    SKIP_FLASH=1 -- rebooting the image already flashed"
else
    if ! fb "$FB" flash boot "$IMG" > /tmp/flash-b604.log 2>&1; then
        echo "!! could not flash -- NOT capturing (a stale log would lie)"
        grep -a 'FAILED\|error' /tmp/flash-b604.log | sed 's/^/      /'
        exit 2
    fi
    tail -2 /tmp/flash-b604.log
fi
fb "$FB" reboot >/dev/null 2>&1
rm -f "/tmp/${TAG}-live.log"
python3 tools/m2-capture.py "$LIVE_SECS" "/tmp/${TAG}-live.log" >/dev/null 2>&1

L=/tmp/${TAG}-live.log
echo
echo "=== the three facts, measured from the log ==="
SZ=$(wc -c < "$L")
echo "    bytes                : $SZ"
echo "    console up           : $(grep -ac 'live USB console up' "$L")"
echo "    XNU handoff          : $(grep -ac 'Initiating Darwin/XNU' "$L")"
echo "    PANIC                : $(grep -ac 'OP2 PANIC' "$L")"
echo "    'b584 C arm 3'       : $(grep -ac 'b584 C arm 3' "$L")"
echo "    band round (b592 rep): $(grep -ac 'b592 rep' "$L")"
echo "    b603 VAR lines       : $(grep -ac 'b603 VAR' "$L")"
if grep -aq 'OP2 PANIC' "$L"; then
    echo "    panic registers      :"
    grep -a -A2 'OP2 PANIC' "$L" | tail -2 | cut -c1-150 | sed 's/^/      /'
fi
echo
echo "=== reading it ==="
if (( $(grep -ac 'OP2 PANIC' "$L") > 0 )); then
    echo "    PANICKED -> the new symbols / layout are causal; the added code"
    echo "    is exonerated. Compare x0 and x2 against b603's"
    echo "    0xfffffff007005490 / 0xfffffff00760cc1c: identical means the same"
    echo "    fault, different means the layout moved it."
elif (( $(grep -ac 'b584 C arm 3' "$L") > 0 )); then
    echo "    BOOTED -> the added code, or its codegen, was causal."
    echo "    The band output below is a DIAGNOSTIC, not a varying"
    echo "    measurement: b604 removed the state words and the scale."
    echo "    Verdict section (K) is deliberately NOT run."
    grep -a 'written x\|ours ' "$L" | tail -3 | cut -c1-130 | sed 's/^/      /'
else
    echo "    NEITHER -> a third outcome. Read the log before concluding"
    echo "    anything; a shim-only capture is a null about the boot."
fi
echo
echo "=== b604 done. /tmp/${TAG}-live.log is the evidence ==="
