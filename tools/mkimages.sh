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

CMDLINE='-v debug=0x14e serial=3 cpus=1 keepsyms=1 op2_deadline=120 op2_maxboot=300 op2_top=10 rd=emmcroot0 emmcroot=system emmcrw=1'

[[ -f "$KERNEL" ]] || { echo "missing kernel $KERNEL" >&2; exit 1; }
[[ -f "$ADT" ]]    || { echo "missing adt $ADT" >&2; exit 1; }

echo "== payload =="
python3 tools/mkpayload.py "$KERNEL" "$ADT" "$PAYLOAD" --cmdline "$CMDLINE"

echo
# VIVO_SKIP_SDHCI: the shim carries an early eMMC probe from the M0 work. It
# faults partway through its register dump (data abort at FAR=0xFD512044 while
# reading TLMM_SDC1_CTL) and, because the shim has no recovery path, it never
# reaches the payload. XNU's own driver does the real eMMC bring-up, so the
# shim's probe is dead weight -- keep it off.
export VIVO_SKIP_SDHCI=1

echo "== boot 1 (no dump) =="
python3 shim/build.py --payload "$PAYLOAD" --output out/vivo-xnu-b1.img

echo
echo "== boot 2 (ramoops dump) =="
VIVO_DUMP_RAMOOPS=1 python3 shim/build.py --payload "$PAYLOAD" --output out/vivo-xnu-b2.img

echo
echo "== sanity =="
for f in out/vivo-xnu-b1.img out/vivo-xnu-b2.img; do
    n=$(strings -a "$f" | grep -c "PREVIOUS RAMOOPS" || true)
    printf '%-24s %8d bytes  dump_strings=%s\n' "$f" "$(stat -f%z "$f")" "$n"
done
