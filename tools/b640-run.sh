#!/bin/bash
#
# b635 -- M6.3a: IS THE FRAGMENT COORDINATE REACHABLE WITHOUT A VARYING?
#
# WHY THIS BOOT
#
#   Every per-fragment UV this series has attempted has gone through the
#   VS -> FS linkage, and every one of them parks the pipe (docs/11 7.166-171:
#   "fences 3/4", "busy VPC,SP,HLSQ", "fault 0" -- a WAIT, never a rejection).
#   b623 closed the producer's registers, b627 the consumer's count, b628
#   TOTALVSOUTVAR at 0/1/2, b629 the export register. b631 then closed the
#   register axis by REACHABILITY rather than by presence: every linkage
#   register is emitted from one block guarded by "gOP2BandVar != 0", and
#   b634 passed var 0 for all fourteen band draws -- so the declaration was
#   NEVER EMITTED, and "any varying hangs" has never actually been tested in a
#   boot that also carried the client's surface.
#
#   So the question is no longer how to make the varying work. It is whether a
#   per-fragment coordinate can be had WITHOUT declaring anything. fd3 says
#   yes: gl_FragCoord is not interpolated at all, it is PLACED IN A REGISTER
#   (fd3_program.c:242, A3XX_HLSQ_CONTROL_1_REG_FRAGCOORDXYREGID(regid(0,0))),
#   gated by RB_RENDER_CONTROL.XCOORD|YCOORD (fd3_emit.c:507). regid(0,0) is
#   0, which is the reset value of a register this driver has never written
#   (0x2201 appears in the source only as a #define), so the only thing
#   missing on that side is the ENABLE.
#
# THE CHANGE -- TWO BITS AND ONE PROGRAM
#
#   RB_RENDER_CONTROL.COORD_MASK (0x20c1 bits 14:17, a3xx.xml:869) has been 0
#   in every boot so far. It is now X|Y (0xc000) in the band's own stream.
#   BIN_WIDTH is untouched, so this boot differs from b634 in this field, in
#   the program, and in nothing else.
#
#   The FS is a NEW table entry, ca_uber_fragment_lp0_cp0_fo4, so fo1 keeps
#   the constant-UV sampler that b633's descriptor result rests on and a boot
#   never quietly changes the meaning of an earlier measurement. It is two
#   MEASURED instructions with one field changed each (kIr3FsPosTex's own
#   mul, decoded against ir3-cat2.xml):
#
#     mul.f32 r1.x, r0.x, c2.x     was  r1.x, r1.x, c0.x
#     mul.f32 r1.y, r0.y, c2.y     was  r1.y, r1.y, c0.y
#     sam.f32 r0.xyzw, r1.xy, s#0, t#0
#
#   c2 is eight zeros in every build and no program indexes it, so writing it
#   cannot move any other program's output. c2.x = 1/1242 and c2.y = 1/512 --
#   kFsConst carries why 512 and not the surface's 2208.
#
# THE PREDICTION, WRITTEN BEFORE ANY FLASH
#
#   Page C is 64x4 with texel (x,y) = 0xff80yyxx and the sampler is NEAREST on
#   both filters, so a UV resolves to one texel and is never blended:
#
#     texel_x = floor(x*64/1242)    0 -> 0,  621 -> 32,  1241 -> 63
#     texel_y = floor(y*4/512)      rows   0, 64 -> 0     rows 128,192 -> 1
#                                   rows 256,320 -> 2     rows 384,448 -> 3
#
#   A correct read is therefore a 2-D RAMP, and the row dump samples exactly
#   those eight rows at x = 0, w/2, w-1:
#
#     rows    0, 64   0xff800000  0xff800020  0xff80003f
#     rows  128,192   0xff800100  0xff800120  0xff80013f
#     rows  256,320   0xff800200  0xff800220  0xff80023f
#     rows  384,448   0xff800300  0xff800320  0xff80033f
#
#   IF THE TEXTURE IS SCALED ACROSS THE VIEWPORT the fragment coordinate is
#   reachable, the varying is NOT on the critical path for the client's quad,
#   and M6.1 stays parked. IF EVERY FRAGMENT READS ONE TEXEL the position is
#   not reachable that way, the varying really is the only route, and the
#   structural hypothesis (binning) becomes the next rung. Both outcomes are
#   decisive and neither needs the pipe to survive a declaration.
#
# THE MIDDLE COLUMN IS NOT LOAD-BEARING
#
#   x = 621 lands exactly on the 31/32 texel boundary -- 621 times float32 of
#   1/1242 is exactly 0.5 -- so a hardware UV-to-texel rule that rounds ties
#   the other way would read 0xff80<ty>1f and that is NOT a defect. The runner
#   accepts either. The outer two columns sit 0.026 and 0.974 texel units from
#   any boundary, so THEY are the criterion.
#
# TWO WITNESSES THIS BUILD WOULD OTHERWISE LACK
#
#   COORD_MASK is a #define, so it emits no string and a preflight that greps
#   the image cannot tell a boot that sets it from one that does not -- and
#   the colours cannot tell them apart either, because "never asked for" and
#   "not reachable" both give one dword per band. So the value the band's
#   stream actually carries is printed once (b635 RBRC), and it is arithmetic:
#   for w = 1242, (1242 >> 5) & 0xff = 38, 38 << 4 = 0x260, plus 0xc000 for
#   X|Y -> 0x0000c260. A reading of 0x00000260 means the enable never reached
#   the ring, which is a different finding from a flat colour.
#
#   The RAMP line is the driver STATING its prediction. The runner parses it
#   and refuses if it does not equal the arithmetic the runner applies
#   (ramp_mismatch): a criterion whose expected value is computed in two
#   places must be shown to agree in the log, not assumed to.
#
# WHAT THIS BOOT DOES NOT ASK
#
#   Not the varying (parked, 7.175). Not the descriptor (closed by b633). Not
#   the client's frame: b634 showed the client's draw is dropped in userland
#   and that the band's rectangle covers the rows it samples, which makes a
#   surface read a DESTRUCTIVE read (7.183). The subject is page C again,
#   because page C is the only texture whose content this driver can predict
#   to the dword, and this boot's question is about the COORDINATE.
#
# TAG: the positional argument WINS, then an inherited TAG, then the default.
# It was `TAG="${1:-b635}"`, which silently IGNORES an exported TAG: a reslice
# written as `RESLICE=1 TAG=b636 ./run.sh` read /tmp/b635-live.log and reported
# on a different boot than the one named. The verdict happened to be right
# (both logs lack this build's marker) but the ATTRIBUTION was wrong, and an
# instrument that reads the wrong file and answers confidently is the worst
# kind. Pass the tag positionally anyway -- but do not let the env var lie.
TAG="${1:-${TAG:-b635}}"
LIVE_SECS="${2:-240}"
RECOVERY="out/recovery-b1.img"
IMG="out/vivo-xnu-b2.img"
MARK="b640 M6.3f HLSQREAD"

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

recover() {
    echo
    echo "!! INTERRUPTED -- flashing the known-good image"
    if [[ -f "$RECOVERY" ]]; then
        fb "$FB" flash boot "$RECOVERY" >/dev/null 2>&1
        fb "$FB" reboot >/dev/null 2>&1
        echo "   recovery flashed and rebooted"
    else
        echo "   !! $RECOVERY missing -- the phone is on the experiment image"
    fi
    exit 130
}
trap recover INT TERM

preflight() {
    local img="$1" bad=0 dump=/tmp/b635-preflight.strings
    local want_sha="9c9ee31e2de852bc312d28d389188d1ca63f4e2800062eee7e32eb28a34e66df"
    local got_sha
    got_sha=$(shasum -a 256 "$img" 2>/dev/null | cut -d' ' -f1)
    if [[ "$got_sha" != "$want_sha" ]]; then
        echo "!! $img is not the image this runner was written for."
        echo "   want $want_sha  (b640)"
        echo "   got  ${got_sha:-<unreadable>}"
        case "$got_sha" in
        4b9425fd*) echo "   that is b634 -- surface subject, no COORD_MASK. Refusing." ;;
        4ccb10a9*) echo "   that is b633 -- page C at pitch 5120. Refusing." ;;
        esac
        return 1
    fi

    strings -a "$img" > "$dump" 2>/dev/null
    [[ -s "$dump" ]] || { echo "!! could not read $img"; return 1; }

    # THE CMDLINE IS LOAD-BEARING AND mkimages.sh's DEFAULT IS WRONG FOR THIS.
    if ! grep -q "metal=2" "$dump"; then echo "!! no metal=2"; bad=1; fi
    if ! grep -q "cpus=2" "$dump"; then
        echo "!! no cpus=2 -- the phone will boot-loop at ~6 s"; bad=1; fi
    if grep -q "op2fb_bands=1" "$dump"; then
        echo "!! op2fb_bands=1 would paint over the band"; bad=1; fi
    local gpuarg
    gpuarg=$(grep -ao "op2_gpu=[0-9]*" "$dump" | head -1 | cut -d= -f2)
    if [[ "$gpuarg" != "2047" ]]; then
        echo "!! op2_gpu=${gpuarg:-none}, want 2047"; bad=1; fi
    if ! grep -qF "op2gt=1" "$dump"; then
        echo "!! no op2gt=1 -- this image would boot with no band. Refusing."
        bad=1; fi

    # --- THIS BUILD'S markers, present. ---
    if ! grep -qF "$MARK" "$dump"; then
        echo "!! no b640 init marker -- this is not b640."; bad=1; fi
    # The RAMP line is the driver stating its own prediction; the runner parses
    # it and refuses if it disagrees. Without it the criterion would have no
    # expected value in the log at all.
    if ! grep -qF "b635 RAMP %ux%u prog %s op 0x%08x 0x%08x" "$dump"; then
        echo "!! no RAMP line -- the prediction would not be stated by the"
        echo "   driver, only assumed by the runner."; bad=1; fi
    if ! grep -qF "tx %u/%u/%u at x 0/%u/%u ty %s dword 0xff80<ty><tx>" "$dump"; then
        echo "!! the RAMP line does not carry the x triple, the x columns AND"
        echo "   the y pattern -- the y axis would be unreadable from the log."; bad=1; fi
    if ! grep -qF "b635 BAND %ux%u probe %u prog %s op 0x%08x 0x%08x" "$dump"; then
        echo "!! the band line does not name its program by BYTES -- the"
        echo "   fragment-coordinate program could not be told from the"
        echo "   constant-UV sampler."; bad=1; fi
    # THE ENABLE'S ONLY WITNESS. It is a bit, so it emits no string of its own;
    # this line is the only place the value reaching the ring is visible.
    # NOTE: the token moved b635 -> b637 on purpose, so the check below is the
    # b637 form and NOT the b635 one. A runner that keeps looking for the old
    # token refuses a correct image and calls it a missing witness.
    if ! grep -qF "b637 RBRC 0x%08x bin %u coord %u w %u" "$dump"; then
        echo "!! no attributable RBRC line -- COORD_MASK would be a #define the"
        echo "   image cannot be checked for, and a flat colour would be"
        echo "   ambiguous between 'never asked for' and 'not reachable'."; bad=1; fi
    # --- THE CONTROL THAT PROVES THE BRANCH IS A BRANCH. ---
    # fo1 keeps the constant-UV sampler, so the b634 BAND line must still be in
    # the build even though this boot never prints it. If it were gone, the
    # fragment-coordinate path would have REPLACED the sampler rather than
    # joined it, and b633's descriptor result would rest on a program that no
    # longer exists.
    if ! grep -qF "one texel of %s; predict texel (%u,%u) -> 0x%08x" "$dump"; then
        echo "!! the constant-UV prediction line is GONE -- the new program"
        echo "   replaced the sampler instead of joining it."; bad=1; fi
    if ! grep -qF "b634 DESCPAGEC page C 0x%08x" "$dump"; then
        echo "!! no DESCPAGEC line -- the page-C subject is unwitnessed, so a"
        echo "   ramp failure could not be attributed to the coordinate."; bad=1; fi
    # --- STALE PACKAGE. This boot KEEPS b634's marker (the surface code path
    #     is still in the tree and still correct), so "the previous marker is
    #     gone" is NOT available as the discriminator -- and demanding it would
    #     reject a correct image, which is the b565 lesson. The discriminators
    #     are instead a string ONLY this build emits (above) and the sha256
    #     gate at the top, which is what the constant-only rounds use. ---
    if ! grep -qF "b633 M6.2b PITCHSEP" "$dump"; then
        echo "!! b633's marker is missing -- this tree is not b637's ancestor."; bad=1; fi
    if ! grep -qF "byte1 predicts 0x%02x" "$dump"; then
        echo "!! the b584 line is still the broken 7-conversion form."; bad=1; fi
    # --- THE WRITE AND ITS READBACK. Without the PAGE line the image cannot
    #     prove the band wrote anything, which is b635's whole failure. ---
    if ! grep -qF "b637 PAGE 0x%08x prog %u first 0x%08x 0x%08x prev" "$dump"; then
        echo "!! no b637 PAGE line -- the readback that is this boot's entire"
        echo "   precondition would be absent from the image."; bad=1; fi
    # --- AND THE RESTORE, WHICH NOW CARRIES BOTH SIDES. b636 restored an INDEX
    #     (fo2) and printed it as if it were the state. This line prints the
    #     restored dwords AND the saved ones, so the two can be compared in the
    #     log instead of assumed equal. ---
    if ! grep -qF "b637 RESTORE first 0x%08x 0x%08x saved 0x%08x 0x%08x" "$dump"; then
        echo "!! no b637 RESTORE line -- the restore's own pre/post pair would"
        echo "   be absent, which is how b637's wrong restore went unnoticed."; bad=1; fi
    # --- THE ENABLE, AND IT MUST BE THE BAND'S. b637's witness fired on a
    #     64-wide stream and the line claimed to be the band's. This build has
    #     two: RBRC (width-matched, checked above) and RBRCOTHER (the mismatch,
    #     named as such). Both must exist in the image; only RBRC is evidence. ---
    if ! grep -qF "b640 HLSQ1 0x%08x XYREGID %u" "$dump"; then
        echo "!! no b640 HLSQ1 line -- the readback that is this boot's whole"
        echo "   question would be absent from the image."; bad=1; fi
    if ! grep -qF "b637 RBRCOTHER 0x%08x bin %u w %u" "$dump"; then
        echo "!! no b637 RBRCOTHER line -- a boot whose band stream never"
        echo "   arrives could not say which stream was seen instead."; bad=1; fi
    # --- THE PREVIOUS MARKER MUST BE GONE. b637 REPLACED b637's identity
    #     string rather than adding a second one, so its presence means a stale
    #     package was built or an old image is being flashed. ---
    if grep -qF "b639 M6.3e IDX16" "$dump"; then
        echo "!! b639's marker is STILL in the image -- stale package."; bad=1; fi

    if (( bad )); then return 1; fi
    echo "    preflight: sha256 is b640's; HLSQREAD + PAGE(readback + prev)"
    echo "               + RESTORE(first/saved pair) + RAMP(texel_x, texel_y"
    echo "               pattern) + BAND(program bytes) + attributable RBRC"
    echo "               (width-matched) + RBRCOTHER + DESCPAGEC IN; b639's"
    echo "               marker GONE (stale-package discriminator); b633"
    echo "               ancestry present; cpus=2 metal=2 op2_gpu=2047 op2gt=1"
    echo "    NOTE: COORD_MASK is a #define and b634's marker is deliberately"
    echo "          retained, so identity rests on the sha256 plus b635 RAMP --"
    echo "          not on a previous marker being absent."
    return 0
}

echo "=== b635: is the fragment coordinate reachable without a varying? ==="

L="/tmp/${TAG}-live.log"
if [[ "${PREFLIGHT_ONLY:-0}" == "1" ]]; then
    preflight "$IMG" || { echo "!! preflight REFUSED"; exit 2; }
    echo "    PREFLIGHT_ONLY=1 -- stopping here; nothing flashed, nothing captured"
    exit 0
fi
if [[ "${RESLICE:-0}" == "1" ]]; then
    [[ -s "$L" ]] || { echo "!! RESLICE=1 but $L is absent or empty"; exit 2; }
    echo "    RESLICE=1 -- reading $L as it stands; nothing flashed, nothing captured"
else
[[ -f "$IMG" ]] || { echo "!! $IMG missing"; exit 2; }
preflight "$IMG" || { echo "!! preflight REFUSED -- nothing flashed"; exit 2; }

echo "=== waiting for fastboot (up to ${WAIT_SECS:-900}s) ==="
wait_fastboot "${WAIT_SECS:-900}" || {
    echo "!! no fastboot -- nothing flashed, nothing captured"; exit 2; }

echo "=== boot: flash ${TAG}, live capture ${LIVE_SECS}s ==="
if [[ "${SKIP_FLASH:-0}" == "1" ]]; then
    echo "    SKIP_FLASH=1 -- rebooting the image already flashed"
else
    if ! fb "$FB" flash boot "$IMG" > /tmp/flash-b635.log 2>&1; then
        echo "!! could not flash -- NOT capturing (a stale log would lie)"
        grep -a 'FAILED\|error' /tmp/flash-b635.log | sed 's/^/      /'
        exit 2
    fi
    tail -2 /tmp/flash-b635.log
fi
fb "$FB" reboot >/dev/null 2>&1
rm -f "$L"
python3 tools/m2-capture.py "$LIVE_SECS" "$L" >/dev/null 2>&1
fi

echo
echo "=== the facts, measured from the log ==="
# Page C's geometry, the band's width, and the two divisors the shader uses.
# Defined here so the criterion is self-contained: verdict-exclusive.sh re-runs
# this section alone under `set -u` and supplies only $L and $MARK.
TW=64
TH=4
BAND_W=1242
CY_DIV=512
SZ=$(wc -c < "$L" 2>/dev/null || echo 0)
# --- AN EMPTY CAPTURE IS NOT A WRONG IMAGE. ---
CAPTURE_MIN=64
# NOT `grep -c ... || echo 0`: grep -c prints 0 AND exits 1, so the fallback
# fires on the ordinary no-panic path and the value becomes "0\n0". A command
# substitution's EXIT STATUS is part of its VALUE.
#
# b641 -- A CAP RESET IS NOT A PANIC, AND THIS COUNTER SAID IT WAS.
# The kernel prints the hard boot cap through the SAME "OP2 PANIC:" prefix as
# a real panic, so `grep -c 'OP2 PANIC'` counted every clean end-of-boot as a
# crash. b641's capture had two of them -- one per boot image, "hard boot cap
# 300 s reached" and "hard boot cap 60 s reached" -- and the verdict came back
# `panicked` on a boot whose 14 band draws, page readback and restore were all
# green. That is the worst kind of criterion: it fires on the NORMAL path, so
# a real panic and a successful boot are the same reading. The cap message is
# the only OP2 PANIC text this kernel emits on purpose, so it is excluded by
# name rather than by guessing at a wider pattern.
P=$(grep -a 'OP2 PANIC' "$L" 2>/dev/null | grep -avc 'hard boot cap' 2>/dev/null); P=${P:-0}
CAPHITS=$(grep -ac 'hard boot cap' "$L" 2>/dev/null); CAPHITS=${CAPHITS:-0}
BANDN=$(grep -ac 'b635 BAND ' "$L" 2>/dev/null); BANDN=${BANDN:-0}
ROWN=$(grep -ac 'b590 row ' "$L" 2>/dev/null); ROWN=${ROWN:-0}
RET=$(grep -ac 'all three tail packets returned' "$L" 2>/dev/null); RET=${RET:-0}
V1=$(grep -a 'b623 band ' "$L" 2>/dev/null | grep -ac 'var 1'); V1=${V1:-0}
# A b634 BAND line means the band ran the OLD program -- the else branch of the
# new selection. It cannot happen by design, so if it happens the selection did
# not take and no colour here is a reading of the coordinate.
OLDB=$(grep -ac 'b634 BAND ' "$L" 2>/dev/null); OLDB=${OLDB:-0}

# --- WHICH PROGRAM THE BAND RAN, BY ITS FIRST TWO INSTRUCTION DWORDS. ---
#   kIr3FragCoordTex 10080000 40c00004   mul r1.x, r0.x, c2.x
#   kIr3SamTex       00000000 20244004   mov r1.x, c0.x
PROG=$(grep -a 'b635 BAND ' "$L" | tail -1 \
       | sed -n 's/.*op 0x\([0-9a-f]\{8\}\) 0x\([0-9a-f]\{8\}\).*/\1 \2/p')

# --- THE RAMP LINE: the driver's own statement of the prediction. ---
# A TRUNCATED PREDECESSOR FUSES ONTO THIS LINE. IOLog cuts a record at 255
# characters and the NEXT record begins on the same line with no newline, so a
# plain `grep` returns "…truncated tail…OP2 GPU8916 … b635 RAMP …". b634's SURF
# line is exactly 255 chars and did that in b635's own capture, which made this
# line measure 413 and the runner refuse a boot whose numbers were ALL present.
# Anchor on the token, not on the line.
RAMP=$(grep -a -o 'b635 RAMP .*' "$L" | tail -1)
#   ... b635 RAMP 1242x512 prog ca_uber_fragment_lp0_cp0_fo4 op 0x10080000
#       0x40c00004 tx 0/32/63 at x 0/621/1241 ty 00112233 dword 0xff80<ty><tx>
TXS=$(printf '%s' "$RAMP" \
      | sed -n 's/.* tx \([0-9]\{1,\}\)\/\([0-9]\{1,\}\)\/\([0-9]\{1,\}\) at x \([0-9]\{1,\}\)\/\([0-9]\{1,\}\)\/\([0-9]\{1,\}\) ty \([0-9]\{1,\}\).*/\1 \2 \3 \4 \5 \6 \7/p')
# SEVEN fields, not six: the sed captures the x=0 column too. A first version
# of this mapping dropped it and shifted everything by one, so RX0 was read as
# RXM and TYPAT was read as the last column -- every fixture then refused with
# ramp_mismatch, including the good one. The field count is the defect the
# fixtures exist to catch, and they caught it before any flash.
TX0=$(printf '%s' "$TXS" | cut -d' ' -f1)
TXM=$(printf '%s' "$TXS" | cut -d' ' -f2)
TXL=$(printf '%s' "$TXS" | cut -d' ' -f3)
RX0=$(printf '%s' "$TXS" | cut -d' ' -f4)
RXM=$(printf '%s' "$TXS" | cut -d' ' -f5)
RXL=$(printf '%s' "$TXS" | cut -d' ' -f6)
TYPAT=$(printf '%s' "$TXS" | cut -d' ' -f7)
RH=$(printf '%s' "$RAMP" | sed -n 's/.*RAMP [0-9]\{1,\}x\([0-9]\{1,\}\) .*/\1/p')
# --- THE PROGRAM, AS THE DRIVER ITSELF NAMES IT. ---
# The BAND line and the RAMP line are both printed from kOp2FsProgs[gOP2BandProg],
# so they must agree. Comparing the band's bytes against a LITERAL in this runner
# is what rejected b639: the build changed the fragcoord program's operand, the
# runner still demanded 10080000 40c00004, and a correct image was refused with
# `wrong_program`. That is the b565 lesson (an inherited check that rejects a
# correct image) living in a VERDICT branch instead of the preflight.
RAMPNAME=$(printf '%s' "$RAMP" | sed -n 's/.* prog \([A-Za-z0-9_]*\) op .*/\1/p')
RAMPPROG=$(printf '%s' "$RAMP" | sed -n 's/.* op 0x\([0-9a-f]\{8\}\) 0x\([0-9a-f]\{8\}\).*/\1 \2/p')
BANDNAME=$(grep -a 'b635 BAND ' "$L" | tail -1 | sed -n 's/.* prog \([A-Za-z0-9_]*\) op .*/\1/p')
# --- THE RAMP LINE MUST FIT THE CONSOLE. IOLog truncates at 255 characters
#     (measured: b634's DESCPAGEC stops at exactly 255), so a prediction whose
#     numbers sit past that point is never printed and the runner would refuse
#     a good boot. A first draft of this line put the y pattern at 275.
# ${#RAMP} measures from the token; the record begins 22 characters earlier
# ("OP2 GPU8916 F4b-2b: "), so add the prefix back before comparing to 255.
RAMP_LEN=$(( ${#RAMP} + 22 ))

# --- THE PAGE READBACK: THE PROGRAM THE DRAW ITSELF PUT THERE. ---
# b635 compared the BAND line against the shim's "FS PROG" line, which named
# fo1 -- correctly, because nothing had written the page. b636 changes that:
# the band WRITES the page, so the page's content is no longer the shim's
# business. `b636 PAGE ... first 0x.. 0x..` is the driver reading back the page
# it just wrote and flushed, from the same virtual address the bind's physical
# address maps to. If those dwords are not the BAND line's `op` dwords, the
# write did not land and every row below is the old program.
PAGELINE=$(grep -a 'b637 PAGE ' "$L" | tail -1)
PAGEFIRST=$(printf '%s' "$PAGELINE" \
         | sed -n 's/.* first 0x\([0-9a-f]\{8\}\) 0x\([0-9a-f]\{8\}\).*/\1 \2/p')
PROGRAM_MATCH=1
if [[ -n "${PAGEFIRST:-}" && -n "${PROG:-}" && "$PAGEFIRST" != "$PROG" ]]; then
    PROGRAM_MATCH=0
fi
# A missing PAGE line is NOT a match. b635's failure was precisely a boot where
# the program was named and never written; absence must not read as success.
[[ -z "${PAGEFIRST:-}" && -n "${PROG:-}" ]] && PROGRAM_MATCH=2

# --- THE RESTORE'S OWN PRE/POST PAIR. ---
# Not a refusal: the restore happens AFTER the draw, so a failed restore cannot
# invalidate this boot's rows -- it poisons the NEXT draw. It is reported
# because b637's restore silently replaced fo1 with fo2 and NOTHING in the log
# compared the two; the line now prints both sides so the comparison is in the
# capture rather than in the reader's assumption.
RESTLINE=$(grep -a 'b637 RESTORE ' "$L" | tail -1)
RESTPAIR=$(printf '%s' "$RESTLINE" \
         | sed -n 's/.*first 0x\([0-9a-f]\{8\}\) 0x\([0-9a-f]\{8\}\) saved 0x\([0-9a-f]\{8\}\) 0x\([0-9a-f]\{8\}\).*/\1 \2 \3 \4/p')
RESTA=$(printf '%s' "$RESTPAIR" | cut -d' ' -f1,2)
RESTB=$(printf '%s' "$RESTPAIR" | cut -d' ' -f3,4)
REST_OK=0
if [[ -n "$RESTPAIR" && "$RESTA" == "$RESTB" ]]; then REST_OK=1; fi

# --- THE RBRC WITNESS: did COORD_MASK reach the ring? ---
RBRCLINE=$(grep -a 'b637 RBRC 0x' "$L" | tail -1)
RBRC=$(printf '%s' "$RBRCLINE" | sed -n 's/.*RBRC 0x\([0-9a-f]\{8\}\).*/\1/p')
RCOORD=$(printf '%s' "$RBRCLINE" \
         | sed -n 's/.*bin [0-9]\{1,\} coord \([0-9]\{1,\}\).*/\1/p')
# ANCHORED ON "bin .. coord", NOT ON "coord" ALONE. The line says "coord 3" and
# then explains "coord 0 means COORD_MASK never reached the ring", so a greedy
# match on the word took the EXPLANATION as the value and printed coord 0 on a
# correct boot. A line that contradicts itself is worse than no line.
# The value the band stream must carry, computed the way the emitter computes
# it: BIN_WIDTH is (w >> 5) & 0xff at bit 4, COORD_MASK is at bits 14:17.
#
# b642 -- THE EXPECTED MASK DEPENDS ON THE BUILD, SO IT IS READ FROM THE BUILD.
# b635 wrote X|Y only (0xc000). b642 writes the complete mask fd3 writes
# (X|Y|Z|W, 0x3c000). Hard-coding either one makes the runner reject the other
# as a broken enable -- and this project has already paid for a criterion that
# remembered a value from a previous build (b639's false wrong_program). So the
# mask is selected by the build's own identity marker, which prints
# unconditionally, and an unknown build falls back to X|Y.
if grep -qa 'b642 M6.3h MASKFULL' "$L"; then
    COORD_MASK_BITS=0x3c000
    COORD_WANT=15
else
    COORD_MASK_BITS=0xc000
    COORD_WANT=3
fi
RBRC_WANT=$(printf '0x%08x' $(( ((BAND_W >> 5) & 0xff) << 4 | COORD_MASK_BITS )))
RBRC_NOCOORD=$(printf '0x%08x' $(( ((BAND_W >> 5) & 0xff) << 4 )))

# --- THE PAGE-C SUBJECT WITNESS. Without it a ramp failure could be the
#     texture, not the coordinate. ---
DESCC=$(grep -ac 'b634 DESCPAGEC page C ' "$L" 2>/dev/null); DESCC=${DESCC:-0}
DESCLINE=$(grep -a 'b634 DESCPAGEC page C ' "$L" | tail -1)
DCGEOM=$(printf '%s' "$DESCLINE" \
         | sed -n 's/.*page C 0x[0-9a-f]\{8\} \([0-9]\{1,\}\)x\([0-9]\{1,\}\) RGBA8 pitch \([0-9]\{1,\}\).*/\1 \2 \3/p')
DCW=$(printf '%s' "$DCGEOM" | cut -d' ' -f1)
DCH=$(printf '%s' "$DCGEOM" | cut -d' ' -f2)
DCP=$(printf '%s' "$DCGEOM" | cut -d' ' -f3)

# =====================================================================
# THE CRITERION -- THE RAMP, NOT A SUMMARY OF IT.
#
# Every row line is compared against the dword the shader must produce there:
#
#   ty   = floor(r * TH / CY_DIV)     r is the ABSOLUTE row, and both band
#                                     draws start at row 0, so the
#                                     viewport-relative y IS the absolute row
#                                     and one formula covers both layers
#   dword = 0xff800000 | ty << 8 | tx
#
# `left` is the tx=0 column and `right` is the tx=63 column, so those two
# carry BOTH axes: a wrong ty moves them and a wrong tx moves them.
#
# Output:
#   ATTR total=<n> painted=<n> zero=<n> ok=<n> bad=<n> xflat=<n> yok=<n>
#   OBS  <dword>                        one per correct row
#   BAD  row=<r> ty=<t> want=<l>/<m>/<r> got=<l>/<m>/<r>
# =====================================================================
ATTR_OUT=$(awk -v txm="${TXM:-0}" -v txl="${TXL:-0}" \
               -v th="$TH" -v div="$CY_DIV" '
function h2d(s,  i, c, v) {
    v = 0
    # The substr below keeps the 0x prefix, so it has to be stripped here:
    # index() returns 0 for x, which would make every value NEGATIVE and no
    # row would ever match. A first version of this function did exactly that
    # and every fixture refused with ramp_mismatch.
    if (substr(s, 1, 2) == "0x") s = substr(s, 3)
    for (i = 1; i <= length(s); i++) {
        c = substr(s, i, 1)
        v = v * 16 + index("0123456789abcdef", c) - 1
    }
    return v
}
/ b590 row / {
    if (match($0, /all sentinel/)) { sent++; next }
    r = -1
    if (match($0, /b590 row [0-9]+/)) {
        seg = substr($0, RSTART, RLENGTH); split(seg, b, " "); r = b[3] + 0
    }
    if (r < 0) next
    # NOTE: no apostrophes in these comments. The awk program is a single
    # quoted shell string, so one apostrophe ends it mid-program and awk then
    # sees a truncated script -- which fails as an EMPTY RESULT, not as an
    # error in the log. b633 paid for this once; not worth a second time.
    l = m = q = ""
    if (match($0, /left 0x[0-9a-f]+/))  l = substr($0, RSTART + 5, RLENGTH - 5)
    if (match($0, /mid 0x[0-9a-f]+/))   m = substr($0, RSTART + 4, RLENGTH - 4)
    if (match($0, /right 0x[0-9a-f]+/)) q = substr($0, RSTART + 6, RLENGTH - 6)
    if (l == "" || q == "") next
    total++
    dl = h2d(l); dm = h2d(m); dq = h2d(q)
    # A row that is entirely zero was never painted -- the readout can run
    # before the band draws. That is not a wrong colour, it is no colour, and
    # counting it as a failure would report a race as a shader fault.
    if (dl == 0 && dm == 0 && dq == 0) { zero++; next }
    painted++
    ty = int(r * th / div)
    base = 4286578688 + ty * 256
    el = base; em = base + txm; er = base + txl
    # The middle column sits exactly on a texel boundary; either neighbour is
    # admissible, and the outer two are not near one.
    if (dl == el && dq == er && (dm == em || dm == em - 1)) {
        ok++
        print "OBS " l
    } else {
        bad++
        print "BAD row=" r " ty=" ty " want=" el "/" em "/" er " got=" l "/" m "/" q
    }
    if (dl == dq) xflat++
    if (dl == el) yok++
    seen[dl] = 1
    trip[l " " m " " q] = 1
}
END {
    nd = 0; for (k in seen) nd++
    nt = 0; for (k in trip) nt++
    printf "ATTR total=%d painted=%d zero=%d ok=%d bad=%d xflat=%d yok=%d ndist=%d ntriple=%d sent=%d\n",
        total, painted, zero, ok, bad, xflat, yok, nd, nt, sent
}
' "$L")

ATTR=$(printf '%s\n' "$ATTR_OUT" | grep '^ATTR ' | tail -1)
# --- THE FIELD EXTRACTION, AND IT IS NOT EIGHT SED ONE-LINERS. ---
# It was, and that was b637's own instrument defect: `s/.*ok=\([0-9]*\).*/\1/p`
# is GREEDY and the ATTR line also carries `yok=`, which ENDS IN `ok=`. So A_OK
# read the ty-right count and the runner printed "RAMP MATCH: 7 of 56" on a boot
# whose true count was 0 of 56. The verdict was unaffected only because A_OK is
# used in prose and not in a branch -- which is luck, not design.
#
# A value that is right by accident is indistinguishable from one that is right
# by measurement, so the extraction is now keyed on the WHOLE TOKEN. A suffix
# cannot collide with a token, and this is the same defect as the `coord 3` parse
# that once read the word "coord" out of the line's own explanation.
attr_field() {
    printf '%s' "$ATTR" | tr ' ' '\n' | awk -F= -v k="$1" '$1 == k { print $2; exit }'
}
A_TOT=$(attr_field total);   A_PNT=$(attr_field painted); A_ZER=$(attr_field zero)
A_OK=$(attr_field ok);       A_BAD=$(attr_field bad);     A_XFL=$(attr_field xflat)
A_YOK=$(attr_field yok);     A_ND=$(attr_field ndist);    A_NT=$(attr_field ntriple)
A_SEN=$(attr_field sent)
A_TOT=${A_TOT:-0}; A_PNT=${A_PNT:-0}; A_ZER=${A_ZER:-0}; A_OK=${A_OK:-0}
A_BAD=${A_BAD:-0}; A_XFL=${A_XFL:-0}; A_YOK=${A_YOK:-0}; A_ND=${A_ND:-0}
A_NT=${A_NT:-0}; A_SEN=${A_SEN:-0}

# --- THE ARITHMETIC IS PART OF THE VERDICT. ---
# The awk increments `painted` once per parsed row and then exactly one of
# `ok`/`bad`, so ok + bad == painted holds BY CONSTRUCTION. If it does not, one
# of the three fields was read wrong -- which is precisely the defect above --
# and no verdict downstream can be trusted. This is not a verdict branch: no log
# can trigger it, so no fixture could cover it, and a verdict that no fixture can
# reach is a verdict that would never be tested. It is an INSTRUMENT refusal.
if (( A_OK + A_BAD != A_PNT )); then
    echo
    echo "!! THE EXTRACTION IS INCONSISTENT: ok $A_OK + bad $A_BAD != painted $A_PNT."
    echo "   The awk increments exactly one of ok/bad per painted row, so this cannot"
    echo "   come from the log -- one of the three fields was read wrong. Refusing"
    echo "   before any verdict, because a criterion whose arithmetic is wrong is not"
    echo "   a criterion. (This is how b637 printed 7 of 56 when the truth was 0.)"
    exit 3
fi

# --- WHICH TEXELS PAGE C WAS ACTUALLY SAMPLED FROM. ---
# The dword comparison answers "is this the predicted VALUE", i.e. the ramp. It
# does NOT answer "which TEXEL is this", and on b637 those two came apart: every
# sampled dword was a page-C texel from row 2 with tx in {0,16,64}, but four of
# the six values had exactly ONE BYTE CLEARED (A 0xff->0x00, or the 0x80 marker
# byte ->0x00). That made ntriple 11 instead of 1, so the `flat` branch -- which
# requires ntriple == 1 -- could not fire on a boot that is flat in substance.
#
# A criterion that only recognises flatness when the corruption is ABSENT cannot
# recognise it when the corruption is PRESENT. So the texel set is computed
# separately. Two buckets, and the split matters:
#   `exact`  -- the 0x80 marker byte is intact, so the dword IS a page-C texel.
#               A cleared ALPHA byte (0xff800210 -> 0x00800210) stays here: the
#               texel is still legible and the alpha fault is a separate finding.
#   `folded` -- the MARKER byte is cleared (0xff800210 -> 0xff000210), so the
#               dword is a texel only once that byte is put back. Reported
#               separately BECAUSE it is an inference, not a reading.
# The texel is what the coordinate controls; a cleared byte is a different fault
# and must not be allowed to hide the first one.
TEXSET=$(awk '
function h2d(s,  i, c, v) {
    v = 0
    if (substr(s, 1, 2) == "0x") s = substr(s, 3)
    for (i = 1; i <= length(s); i++) { c = substr(s, i, 1); v = v * 16 + index("0123456789abcdef", c) - 1 }
    return v
}
function take(d,  tx, ty, mk, al) {
    tx = d % 256; ty = int(d / 256) % 256
    mk = int(d / 65536) % 256; al = int(d / 16777216) % 256
    if (mk == 128) { exact++; key(tx, ty) }
    else if (al == 255 && mk == 0 && ty <= 3) { fold++; key(tx, ty) }
    else if (al == 0 && mk == 128 && ty <= 3) { fold++; key(tx, ty) }
    else other++
}
function key(tx, ty) { seen[tx "," ty] = 1; tot++ }
/ b590 row / {
    if (match($0, /all sentinel/)) next
    if (!match($0, /b590 row [0-9]+/)) next
    if (match($0, /left 0x[0-9a-f]+/))  take(h2d(substr($0, RSTART + 5, RLENGTH - 5)))
    if (match($0, /mid 0x[0-9a-f]+/))   take(h2d(substr($0, RSTART + 4, RLENGTH - 4)))
    if (match($0, /right 0x[0-9a-f]+/)) take(h2d(substr($0, RSTART + 6, RLENGTH - 6)))
}
END {
    s = ""
    for (k in seen) s = s " (" k ")"
    printf "samples=%d exact=%d folded=%d other=%d distinct=%d set=%s\n",
        tot, exact, fold, other, length(seen), (s == "" ? "<none>" : s)
}
' "$L")
TEX_N=$(printf '%s' "$TEXSET" | sed -n 's/.*samples=\([0-9]*\).*/\1/p')
TEX_E=$(printf '%s' "$TEXSET" | sed -n 's/.*exact=\([0-9]*\).*/\1/p')
TEX_F=$(printf '%s' "$TEXSET" | sed -n 's/.*folded=\([0-9]*\).*/\1/p')
TEX_O=$(printf '%s' "$TEXSET" | sed -n 's/.*other=\([0-9]*\).*/\1/p')
TEX_D=$(printf '%s' "$TEXSET" | sed -n 's/.*distinct=\([0-9]*\).*/\1/p')
TEX_S=$(printf '%s' "$TEXSET" | sed -n 's/.*set=//p' | tr ' ' '\n' | grep ',' \
        | sort -t, -k2n -k1n | tr '\n' ' ')

# The y pattern the driver printed, checked against the arithmetic the runner
# applies. Both are derived, so a disagreement is a defect in one of them and
# must be refused rather than resolved by picking the convenient one.
TYPAT_WANT=""
for i in 0 1 2 3 4 5 6 7; do
    if [[ -n "${RH:-}" ]] && (( RH > 0 )); then
        rr=$(( (RH * i) / 8 ))
        TYPAT_WANT="${TYPAT_WANT}$(( (rr * TH) / CY_DIV ))"
    fi
done
TXM_WANT=$(( ((BAND_W / 2) * TW) / BAND_W ))
TXL_WANT=$(( ((BAND_W - 1) * TW) / BAND_W ))

echo "    bytes                : $SZ"
echo "    sessions             : $(grep -ac 'SESSION' "$L")"
echo "    PANIC                : $P   (cap resets, not panics: $CAPHITS)"
echo "    b635 BAND lines      : $BANDN   (b634 BAND lines: $OLDB -- must be 0)"
echo "    band program (bytes) : ${PROG:-<absent>}   (RAMP names ${RAMPPROG:-<no RAMP>})"
echo "    page readback        : ${PAGEFIRST:-<no b637 PAGE line>}   (agrees: ${PROGRAM_MATCH}; 2 = no readback)"
echo "    restore pre/post     : ${RESTA:-<none>} vs ${RESTB:-<none>}   (reproduced: ${REST_OK})"
echo "    RBRC on the ring     : ${RBRC:-<absent>}   (want ${RBRC_WANT#0x}; without COORD_MASK ${RBRC_NOCOORD#0x})"
echo "    COORD_MASK readback  : coord ${RCOORD:-?}   (want ${COORD_WANT})"
echo "    RAMP says            : tx ${TX0:-?}/${TXM:-?}/${TXL:-?} at x 0/${RXM:-?}/${RXL:-?}, y pattern ${TYPAT:-?} over 8 rows of an ${RH:-?}-row band"
echo "                           (line is $RAMP_LEN chars; IOLog cuts at 255)"
echo "    the runner computes  : tx ${TXM_WANT}/${TXL_WANT}, y pattern ${TYPAT_WANT:-?}"
echo "    page C (DESCPAGEC)   : ${DCW:-?}x${DCH:-?} pitch ${DCP:-?}  ($DESCC line(s))"
echo "    rows                 : $ROWN  (all-sentinel: $A_SEN)"
echo "    painted / unpainted  : $A_PNT / $A_ZER"
echo "    RAMP MATCH           : $A_OK of $A_PNT painted rows"
echo "                           ($A_BAD wrong; x flat within row: $A_XFL; ty right: $A_YOK)"
echo "    distinct dwords      : $A_ND   (distinct row triples: $A_NT)"
# REPORTED, NOT JUDGED. This is a witness for the next criterion, added after
# b637 showed that ntriple == 1 cannot fire when one byte of every dword is
# cleared. It deliberately changes no branch here: a criterion amended after
# seeing the numbers, to flip the verdict those numbers produced, is not a
# criterion.
echo "    TEXELS SAMPLED       : $TEX_N samples -> $TEX_E exact + $TEX_F byte-cleared"
echo "                           ($TEX_O unclassifiable), $TEX_D distinct texels"
echo "                           set(tx,ty):${TEX_S:- <none>}"
if (( A_BAD > 0 )); then
    echo "    the bad rows         :"
    printf '%s\n' "$ATTR_OUT" | grep '^BAD ' | head -6 | sed 's/^/      /'
fi

echo
echo "=== reading it ==="
echo
if (( SZ < CAPTURE_MIN )); then
    echo "    VERDICT: no_capture"
    echo "    THE CAPTURE IS EMPTY ($SZ bytes), so it carries no statement about"
    echo "    the image. This is NOT 'wrong_image': the marker is absent because"
    echo "    NOTHING was read, not because the build is wrong."
    echo "    -> Check, in order: is the phone powered and does it appear in"
    echo "       fastboot devices or as /dev/cu.usbmodem*; is the cable seated;"
    echo "       did it hard-reset. The flash itself succeeded, so this is a"
    echo "       capture-path failure, not a write one."
elif ! grep -aqF "$MARK" "$L"; then
    echo "    VERDICT: wrong_image"
    echo "    THE IMAGE WAS NOT b637. The init marker is absent and it prints"
    echo "    unconditionally, so this is not a dead boot's silence."
elif (( P > 0 )); then
    echo "    VERDICT: panicked"
    echo "    PANICKED. This build adds no call and removes none: it sets one"
    echo "    field in a register the stream already writes, adds a table entry,"
    echo "    and prints. So a panic here names COORD_MASK (a field the RB has"
    echo "    never been asked for) or the new program's bytes, and the last"
    echo "    line of the log is the only evidence."
elif (( V1 > 0 )); then
    echo "    VERDICT: still_declaring"
    echo "    THE PRECONDITION FAILED: $V1 band line(s) print var 1, so a varying"
    echo "    is declared and the pipe is wedged. Every row read is then layer"
    echo "    A's alone and the ramp comparison has no subject. Refusing."
elif (( OLDB > 0 )); then
    echo "    VERDICT: wrong_program"
    echo "    THE BAND RAN THE CONSTANT-UV PROGRAM: $OLDB b634 BAND line(s) are"
    echo "    present. That line is the else branch of this build's selection and"
    echo "    no band draw can reach it, so the selection did not take and the UV"
    echo "    was c0.xy -- a single texel per draw, which cannot produce a ramp"
    echo "    and says nothing about the fragment coordinate."
elif [[ -n "$PROG" && -n "${RAMPPROG:-}" && "$PROG" != "$RAMPPROG" ]]; then
    echo "    VERDICT: wrong_program"
    echo "    THE BAND DID NOT RUN THE PROGRAM THE DRIVER SAYS IT SELECTED. Its"
    echo "    first two instruction dwords are ${PROG}; the RAMP line -- printed"
    echo "    from the same table entry, on the same boot -- names"
    echo "    ${RAMPPROG}. Two statements from one source that disagree mean the"
    echo "    draw is not the one the prediction describes."
elif [[ -n "${BANDNAME:-}" && -n "${RAMPNAME:-}" && "$BANDNAME" != "$RAMPNAME" ]]; then
    echo "    VERDICT: wrong_program"
    echo "    THE BAND NAMES ${BANDNAME} AND THE RAMP PREDICTS FOR ${RAMPNAME}."
    echo "    Same table, two names: the prediction does not describe this draw."
elif (( DESCC == 0 )); then
    echo "    VERDICT: no_descriptor"
    echo "    THE SUBJECT WAS NEVER WITNESSED. No DESCPAGEC line, so nothing in"
    echo "    this log says the descriptor names page C -- and the ramp is a"
    echo "    prediction about page C's texels specifically. A wrong texture"
    echo "    would look exactly like a wrong coordinate."
    echo "    -> This is a REFUSAL, not a null. The line prints on the first"
    echo "       non-band draw; if it is absent the band's subject must be"
    echo "       established before any colour is read."
elif [[ -z "${RAMP:-}" ]]; then
    echo "    VERDICT: no_ramp"
    echo "    THE DRIVER NEVER STATED ITS PREDICTION. No b635 RAMP line, so the"
    echo "    expected dwords exist only in this runner and a pass would be the"
    echo "    runner agreeing with itself."
elif (( PROGRAM_MATCH != 1 )); then
    echo "    VERDICT: program_absent"
    echo "    THE PAGE DOES NOT HOLD THE PROGRAM THE DRAW NAMED."
    echo "    b637 BAND named ${PROG} and wrote it to the page, but the readback"
    echo "    was '${PAGEFIRST:-<no b637 PAGE line>}' (agrees=${PROGRAM_MATCH};"
    echo "    2 means no readback at all). Either the write did not land or the"
    echo "    driver never printed it, and in both cases every row below was"
    echo "    shaded by whatever the page already held."
    echo "    -> This is a REFUSAL about the INSTRUMENT. It is the exact reading"
    echo "       b635 produced for a different reason, and it must never be"
    echo "       allowed to look like 'the coordinate is unreachable'."
elif (( RAMP_LEN >= 255 )); then
    echo "    VERDICT: ramp_truncated"
    echo "    THE CONSOLE ATE THE PREDICTION: the RAMP line is $RAMP_LEN"
    echo "    characters and IOLog truncates at 255. Whatever the numbers would"
    echo "    have been, they are not in this log, so the comparison below would"
    echo "    be against a value the driver never printed."
    echo "    -> This is a REFUSAL about the INSTRUMENT, not about the GPU. The"
    echo "       fix is in the format string: the numbers must come before the"
    echo "       prose. b634's DESCPAGEC line stops at exactly 255, which is"
    echo "       where the limit was measured."
elif [[ -z "${RBRC:-}" ]]; then
    echo "    VERDICT: no_enable"
    echo "    THE ENABLE WAS NEVER WITNESSED. No b637 RBRC line, so nothing says"
    echo "    whether COORD_MASK reached the ring. A flat colour after that is"
    echo "    ambiguous between 'never asked for' and 'not reachable', and those"
    echo "    are different findings with different next rungs."
elif [[ "$RBRC" != "${RBRC_WANT#0x}" ]]; then
    echo "    VERDICT: enable_absent"
    echo "    COORD_MASK DID NOT REACH THE RING: the band stream carries"
    echo "    0x${RBRC}, and the arithmetic says 0x${RBRC_WANT#0x}"
    echo "    ((($BAND_W >> 5) & 0xff) << 4 | 0xc000). The value without the"
    echo "    enable is 0x${RBRC_NOCOORD#0x}, so a reading of that is the OR"
    echo "    not being applied and a reading of anything else is a different"
    echo "    writer of 0x20c1 running after this one."
    echo "    -> Nothing downstream can be read: the fragment coordinate was"
    echo "       never requested, so the colour is not evidence about it."
elif [[ "$TX0" != "0" || "$TXM" != "$TXM_WANT" || "$TXL" != "$TXL_WANT" \
        || "$RX0" != "0" || "$RXM" != "$(( BAND_W / 2 ))" \
        || "$RXL" != "$(( BAND_W - 1 ))" \
        || "$TYPAT" != "$TYPAT_WANT" ]]; then
    echo "    VERDICT: ramp_mismatch"
    echo "    THE DRIVER'S PREDICTION IS NOT THE RUNNER'S. The RAMP line says"
    echo "    texel_x ${TX0:-?}/${TXM:-?}/${TXL:-?} at x 0/${RXM:-?}/${RXL:-?} and"
    echo "    y pattern ${TYPAT:-?}; the arithmetic says texel_x"
    echo "    0/${TXM_WANT}/${TXL_WANT} at x 0/$(( BAND_W / 2 ))/$(( BAND_W - 1 ))"
    echo "    and y pattern ${TYPAT_WANT:-?}."
    echo "    -> Both are derived, so one of them is wrong. Refusing rather than"
    echo "       picking the convenient one: a criterion whose expected value is"
    echo "       computed in two places must be shown to agree, not assumed to."
elif (( BANDN == 0 )); then
    echo "    VERDICT: no_band"
    echo "    THE BAND NEVER RAN. The descriptor and the enable are both"
    echo "    witnessed, but no band draw followed."
elif (( ROWN == 0 )); then
    echo "    VERDICT: no_row"
    echo "    THE BAND RAN BUT NO ROW LINE EXISTS, so nothing was read back and"
    echo "    no colour can be compared with the ramp."
elif (( A_TOT == 0 )); then
    echo "    VERDICT: unattributable"
    echo "    NO ROW LINE COULD BE PARSED ($A_SEN all-sentinel line(s) were"
    echo "    skipped). The criterion this runner exists for cannot be evaluated,"
    echo "    and that is a REFUSAL, not a null."
elif (( A_PNT == 0 )); then
    echo "    VERDICT: band_painted_nothing"
    echo "    EVERY PARSED ROW IS 0x00000000 IN ALL THREE COLUMNS ($A_ZER of"
    echo "    $A_TOT). That is not a wrong ramp: it is no colour at all, which"
    echo "    means the readout ran before the band drew, or the band drew"
    echo "    somewhere else."
    echo "    -> Do not read this as 'the coordinate is unreachable'. Find out"
    echo "       whether the band's own changed count moved before concluding"
    echo "       anything about the shader."
elif (( A_XFL == A_PNT && A_NT == 1 )); then
    echo "    VERDICT: flat"
    echo "    ONE DWORD EVERYWHERE: all $A_PNT painted rows carry the same value"
    echo "    in all three columns. THE FRAGMENT COORDINATE IS NOT REACHABLE"
    echo "    THIS WAY -- the UV is a constant, so every pixel resolves to the"
    echo "    same texel. COORD_MASK was witnessed reaching the ring"
    echo "    (0x${RBRC}), so this is not 'never asked for'."
    echo "    -> THE VARYING IS THE ONLY ROUTE and M6.1 cannot stay parked."
    echo "       The structural hypothesis (the draw is binned, so the"
    echo "       coordinate would be tile-relative rather than screen-relative)"
    echo "       is the next rung -- and note a tile-relative coordinate would"
    echo "       also produce a repeating ramp, which is why this boot samples"
    echo "       eight rows across the whole band rather than one."
elif (( A_XFL == A_PNT )); then
    echo "    VERDICT: no_x_ramp"
    echo "    THE X AXIS IS DEAD AND THE Y AXIS IS ALIVE: left equals right on"
    echo "    every one of the $A_PNT painted rows, yet $A_NT distinct triples"
    echo "    exist. So r0.y reached the sampler and r0.x did not, which points"
    echo "    at COORD_MASK's X bit or at c2.x rather than at the coordinate"
    echo "    machinery as a whole."
    echo "    -> The Y half of the enable is proven by the same boot, so this is"
    echo "       a field-level finding, not a null."
elif (( A_NT == 1 )); then
    echo "    VERDICT: no_y_ramp"
    echo "    THE Y AXIS IS DEAD: every painted row carries the same triple, so"
    echo "    the texture is swept along x only and v never leaves texel row 0."
    echo "    The x ramp is real ($A_ND distinct dwords within rows), so the"
    echo "    coordinate reached the sampler and c2.y or COORD_MASK's Y bit did"
    echo "    not."
elif (( A_BAD > 0 )); then
    echo "    VERDICT: mixed"
    echo "    THE RAMP IS NOT THE IDENTITY: $A_BAD of $A_PNT painted rows carry a"
    echo "    dword other than the one the shader must produce there."
    echo "    -> Two causes, and the bad rows above tell them apart. If a row is"
    echo "       OFF BY A WHOLE TEXEL ROW, the divisor or the coordinate origin"
    echo "       is wrong (a tile-relative coordinate shifts every row by the"
    echo "       tile origin, which is what a binned draw would do). If a row"
    echo "       carries a dword no ramp value predicts, suspect a race: the"
    echo "       readout can run while the band is mid-draw."
else
    echo "    VERDICT: ramp_sampled"
    echo "    THE TEXTURE IS SCALED ACROSS THE VIEWPORT BY THE FRAGMENT"
    echo "    COORDINATE, WITH NO VARYING DECLARED."
    echo "    enable    : RB_RENDER_CONTROL 0x${RBRC} -- COORD_MASK X|Y reached"
    echo "                the ring (coord ${RCOORD}), BIN_WIDTH untouched"
    echo "    program   : ${PROG} = mul.f32 r1.x, r0.x, c2.x"
    echo "    subject   : page C ${DCW}x${DCH} at pitch ${DCP}, from DESCPAGEC"
    echo "    ramp      : texel_x ${TX0}/${TXM}/${TXL} at x 0/${RXM}/${RXL},"
    echo "                texel_y ${TYPAT} over the eight sampled rows"
    echo "    rows      : $A_OK of $A_PNT painted rows matched, x flat on $A_XFL,"
    echo "                ty right on $A_YOK, $A_ND distinct dwords"
    echo "    -> M6.3 IS UNBLOCKED WITHOUT M6.1. The client's quad needs a"
    echo "       per-fragment UV and it can have one: r0.xy * c2 with c2 ="
    echo "       (1/w, 1/h) of whatever it draws into. The varying stays parked,"
    echo "       and the next rung is the client's quad's own program -- not the"
    echo "       linkage."
    echo "    -> NOT yet: the client's draw. drawIndexedPrimitives is still a"
    echo "       log-only stub in the shim, so there is still no quad to shade"
    echo "       (7.183). This boot removes the UV as a REASON it could not work."
fi
echo
echo "=== the lines the verdict rests on ==="
grep -a 'b640 HLSQ1 \|b637 RBRC \|b637 PAGE \|b637 RESTORE \|b635 RAMP \|b635 BAND \|b634 BAND \|b634 DESCPAGEC\|b590 row ' "$L" \
    | tail -14 | cut -c1-260
