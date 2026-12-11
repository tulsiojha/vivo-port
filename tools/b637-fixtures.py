#!/usr/bin/env python3
"""
b635-fixtures.py -- one synthetic log per VERDICT the b635 runner can emit,
so `verdict-exclusive.sh --cover` can prove two properties at once:

  EXCLUSIVITY  every log yields exactly one `VERDICT:` line
  COVERAGE     every token is reachable, i.e. no branch is dead code

Why a generator and not hand-written files: b632's fixtures were built ad hoc
in /tmp and two of them silently did not change when the marker text was
edited, because an earlier replacement had already rewritten the string the
second one searched for. One generator with one template cannot do that.

Usage:
    tools/b635-fixtures.py OUTDIR        # writes OUTDIR/*.log, prints the list

WHAT THE CRITERION IS, AND WHY THE FIXTURES ARE ARITHMETIC

b635 asks whether the fragment coordinate reaches the sampler without a
varying. The subject is page C again -- 64x4, texel (x,y) = 0xff80yyxx, NEAREST
sampling -- so every expected dword is a LITERAL the driver can predict, and
the fixtures can therefore be exact rather than merely distinct (b634 could
only require distinctness, because its subject was the client's frame).

The ramp, for a 1242-wide band sampled at x = 0, 621, 1241 and rows
0,64,...,448:

    ty = r // 128        tx = 0 / 32 / 63
    dword = 0xff800000 | ty << 8 | tx

    rows    0, 64   0xff800000  0xff800020  0xff80003f
    rows  128,192   0xff800100  0xff800120  0xff80013f
    rows  256,320   0xff800200  0xff800220  0xff80023f
    rows  384,448   0xff800300  0xff800320  0xff80033f

THE MIDDLE COLUMN IS EXCEPTIONAL AND DELIBERATELY SO. x = 621 sits exactly on
the 31/32 texel boundary -- 621 times float32 of 1/1242 is exactly 0.5 -- so a
hardware UV-to-texel rule that rounds ties the other way reads 0xff80<ty>1f.
The runner accepts either, and the `mid_tie` fixture pins that: it carries the
0x..1f form in every row and must still PASS. A fixture set that only carried
the 0x..20 form would let a regression that rejects the tie round pass
silently, which is the failure mode this project has paid for most often.

THE TWO TRUNCATION CASES ARE NOT HYPOTHETICAL

  * `ramp_truncated` exists because a first draft of the RAMP line put the y
    pattern at character 275 and IOLog cuts at 255 -- measured, not assumed:
    b634's DESCPAGEC line stops at exactly 255. That draft would have flashed,
    captured, and refused a perfectly good boot with no_ramp, and the fix
    would have looked like a GPU finding.
  * `no_enable` and `enable_absent` exist because COORD_MASK is a #define: it
    emits no string, and a flat colour is produced both by "the coordinate was
    never requested" and by "the coordinate is not reachable". Those are
    different findings with different next rungs, so the boot prints the value
    that reached the ring and the runner refuses without it.
"""

import os
import sys

# --- The real line shapes. Taken from a b634 capture where the line already
#     existed, and from the format strings for the two new ones. A fixture
#     that is not faithful to the printed format proves nothing (b565).
MARK = ("OP2 GPU8916 F4b-2b: b637 M6.3c STATERESTORE -- the band SAVES the "
        "program it names into the FS page the bind declares, flush + "
        "cache-invalidate + re-arm, read back before the draw; b635 named "
        "fo4 and ran fo1 because it wrote no page")

DESC = ("OP2 GPU8916 F4b-2b: b634 DESCPAGEC page C 0x91b93000 64x4 RGBA8 "
        "pitch 5120, PITCHALIGN 0; CONST0 0x4cc06880 CONST1 0x00100004 "
        "CONST2 0x0140000e INDX 14 -> mip[0] 0x91b93000. uv 0.15/0.55/0.85 -> "
        "texel (9,0)/(35,2)/(54,3). stride 5120 (PITCH) -> 0xff800009")

RBRC_OK = ("OP2 GPU8916 F4b-2b: b637 RBRC 0x0000c260 bin 38 coord 3 w 1242 "
           "-- the BAND'S OWN stream, matched on its width; coord 0 means "
           "COORD_MASK never reached it")

RAMP_OK = ("OP2 GPU8916 F4b-2b: b635 RAMP 1242x512 prog "
           "ca_uber_fragment_lp0_cp0_fo4 op 0x10080000 0x40c00004 tx "
           "0/32/63 at x 0/621/1241 ty 00112233 dword 0xff80<ty><tx>")

BAND_OK = ("OP2 GPU8916 F4b-2b: b635 BAND 1242x512 probe 1 prog "
           "ca_uber_fragment_lp0_cp0_fo4 op 0x10080000 0x40c00004 -- the UV "
           "is the FRAGMENT COORDINATE, not probe 1; the RAMP line is the "
           "prediction for every row this draw writes")

# b636 -- THE READBACK OF THE PAGE THE DRAW WROTE, AND IT IS THE PRECONDITION.
# The physical address is the one the bind declares; the two dwords are what the
# driver read back after its own memcpy and dcache flush. They must equal the
# BAND line's `op` dwords or the write did not land -- which is exactly what
# b635 produced when nothing wrote the page at all.
PAGE_OK = ("OP2 GPU8916 F4b-2b: b637 PAGE 0x91b4a000 prog 4 first "
           "0x10080000 0x40c00004 prev 0x00000000 0x20244004 -- written "
           "and flushed BEFORE the draw; first must be the BAND's op dwords")

# The old program's line. Its presence means the band ran the constant-UV
# sampler, which is the else branch of this build's selection.
BAND_OLD = ("OP2 GPU8916 F4b-2b: b634 BAND 1242x512 probe 1 uv 0x3ecccccd prog "
            "ca_uber_fragment_lp0_cp0_fo1 op 0x00000000 0x20244004 -- one "
            "texel of page C; predict texel (9,0) -> 0xff800009")

VAR0 = ("OP2 GPU8916 F4b-2b: b623 band 1242x512 var 0 -- the varying is "
        "written to the colour, so the criterion is the CONTENT: every dword "
        "must carry R 0x40, and empty is exactly 0xff400000")

VAR1 = ("OP2 GPU8916 F4b-2b: b623 band 1242x512 var 1 -- the varying is "
        "written to the colour, so the criterion is the CONTENT: every dword "
        "must carry R 0x40, and empty is exactly 0xff400000")

SESSION = "##### SESSION 1 @ 12:00:00"

ROWS = (0, 64, 128, 192, 256, 320, 384, 448)


def row(r, left, mid, right, sent=False):
    if sent:
        return "OP2 FB: b590 row %d all sentinel" % r
    return ("OP2 FB: b590 row %d x 0..1241 ours 0 zero 0 other 1242 sent 0 "
            "left 0x%08x mid 0x%08x right 0x%08x" % (r, left, mid, right))


def ramp_row(r, txm=32, txl=63):
    """The row the shader must produce at row r."""
    ty = r // 128
    base = 0xFF800000 + ty * 256
    return row(r, base, base + txm, base + txl)


def good_rows():
    return [ramp_row(r) for r in ROWS]


def build():
    cases = {}

    # --- 1. no_capture: nothing was read. NOT wrong_image. ---
    cases["no_capture"] = ""

    # --- 2. wrong_image: a boot, but not this build's. ---
    cases["wrong_image"] = "\n".join([
        SESSION,
        "OP2 GPU8916 F4b-2b: b634 M6.2c SURFSUBJ -- the band's texture "
        "subject is the CLIENT'S own surface",
        DESC, RBRC_OK, RAMP_OK, VAR0, BAND_OK] + good_rows()) + "\n"

    # --- 3. panicked: the kernel died. ---
    cases["panicked"] = "\n".join([
        SESSION, MARK,
        "OP2 PANIC: kernel trap at 0xfffffff0074a1c00, far 0x0, esr 0x96000006",
        DESC, RBRC_OK, RAMP_OK, VAR0, BAND_OK] + good_rows()) + "\n"

    # --- 4. still_declaring: the precondition failed. ---
    cases["still_declaring"] = "\n".join([
        SESSION, MARK, DESC, RBRC_OK, RAMP_OK, VAR1, BAND_OK]
        + good_rows()) + "\n"

    # --- 5. wrong_program: the band ran the OLD sampler. ---
    #     This is the one the branch exists for: a b634 BAND line cannot be
    #     reached by design, so its presence means the selection did not take.
    cases["wrong_program"] = "\n".join([
        SESSION, MARK, DESC, RBRC_OK, RAMP_OK, VAR0, BAND_OLD]
        + good_rows()) + "\n"

    # --- 6. no_descriptor: the subject was never witnessed. ---
    cases["no_descriptor"] = "\n".join([
        SESSION, MARK, RBRC_OK, RAMP_OK, VAR0, BAND_OK] + good_rows()) + "\n"

    # --- 7. no_ramp: the driver never stated its prediction. ---
    cases["no_ramp"] = "\n".join([
        SESSION, MARK, DESC, RBRC_OK, VAR0, BAND_OK] + good_rows()) + "\n"

    # --- 8. ramp_truncated: the console ate the prediction at 255 chars.
    #     Built by padding the real line past the cap, which is exactly what a
    #     verbose format string does.
    pad = " " + ("reasoning " * 20)
    cases["ramp_truncated"] = "\n".join([
        SESSION, MARK, DESC, RBRC_OK,
        RAMP_OK[:RAMP_OK.index(" tx ")] + pad + "tx 0/32/63 at x 0/621/1241 "
        "ty 00112233", VAR0, BAND_OK] + good_rows()) + "\n"

    # --- 9. no_enable: no RBRC line, so the enable is unwitnessed. ---
    cases["no_enable"] = "\n".join([
        SESSION, MARK, DESC, RAMP_OK, VAR0, BAND_OK] + good_rows()) + "\n"

    # --- 10. enable_absent: the ring carries the value WITHOUT COORD_MASK. ---
    cases["enable_absent"] = "\n".join([
        SESSION, MARK, DESC,
        "OP2 GPU8916 F4b-2b: b637 RBRC 0x00000260 bin 38 coord 0 w 1242 -- the band "
        "stream's RB_RENDER_CONTROL; coord 0 means COORD_MASK never reached "
        "the ring",
        RAMP_OK, VAR0, BAND_OK] + good_rows()) + "\n"

    # --- 11. ramp_mismatch: the driver's arithmetic is not the runner's.
    #     The middle texel is 31 here, which is what a wrong divisor gives.
    cases["ramp_mismatch"] = "\n".join([
        SESSION, MARK, DESC, RBRC_OK,
        RAMP_OK.replace("tx 0/32/63", "tx 0/31/63"), VAR0, BAND_OK]
        + good_rows()) + "\n"

    # --- 12. no_band: descriptor and enable witnessed, no draw. ---
    cases["no_band"] = "\n".join([
        SESSION, MARK, DESC, RBRC_OK, RAMP_OK, VAR0] + good_rows()) + "\n"

    # --- 13. no_row: the band ran, nothing was read back. ---
    cases["no_row"] = "\n".join([
        SESSION, MARK, DESC, RBRC_OK, RAMP_OK, VAR0, BAND_OK]) + "\n"

    # --- 14. unattributable: row lines exist but none is parseable. ---
    cases["unattributable"] = "\n".join([
        SESSION, MARK, DESC, RBRC_OK, RAMP_OK, VAR0, BAND_OK]
        + [row(r, 0, 0, 0, sent=True) for r in ROWS]) + "\n"

    # --- 15. band_painted_nothing: every row is zero in all three columns.
    #     This is b634's actual reading, so it is not hypothetical.
    cases["band_painted_nothing"] = "\n".join([
        SESSION, MARK, DESC, RBRC_OK, RAMP_OK, VAR0, BAND_OK]
        + [row(r, 0, 0, 0) for r in ROWS]) + "\n"

    # --- 16. flat: one dword everywhere. THE COORDINATE IS NOT REACHABLE. ---
    cases["flat"] = "\n".join([
        SESSION, MARK, DESC, RBRC_OK, RAMP_OK, VAR0, BAND_OK]
        + [row(r, 0xFF800000, 0xFF800000, 0xFF800000) for r in ROWS]) + "\n"

    # --- 17. no_x_ramp: left equals right on every row, rows differ. ---
    cases["no_x_ramp"] = "\n".join([
        SESSION, MARK, DESC, RBRC_OK, RAMP_OK, VAR0, BAND_OK]
        + [row(r, 0xFF800000 + (r // 128) * 256,
               0xFF800000 + (r // 128) * 256,
               0xFF800000 + (r // 128) * 256) for r in ROWS]) + "\n"

    # --- 18. no_y_ramp: one triple for every row, left differs from right. ---
    cases["no_y_ramp"] = "\n".join([
        SESSION, MARK, DESC, RBRC_OK, RAMP_OK, VAR0, BAND_OK]
        + [row(r, 0xFF800000, 0xFF800020, 0xFF80003F) for r in ROWS]) + "\n"

    # --- 19. mixed: seven rows right, one wrong by a whole texel row. ---
    mixed = good_rows()
    mixed[3] = row(ROWS[3], 0xFF800000, 0xFF800020, 0xFF80003F)  # ty 0, want 1
    cases["mixed"] = "\n".join([
        SESSION, MARK, DESC, RBRC_OK, RAMP_OK, VAR0, BAND_OK] + mixed) + "\n"

    # --- 20. ramp_sampled: the whole ramp, as the shader must produce it. ---
    cases["ramp_sampled"] = "\n".join([
        SESSION, MARK, DESC, RBRC_OK, RAMP_OK, VAR0, BAND_OK]
        + good_rows()) + "\n"

    # --- 21. program_absent: THE PAGE DOES NOT HOLD THE PROGRAM THE DRAW
    #     NAMED. b636 writes the page itself, so the failure mode is no longer
    #     "nothing wrote it" but "the write did not land": the page still reads
    #     fo1's 00000000 20244004 while the BAND line names fo4. The rows are
    #     the FULL CORRECT RAMP on purpose -- without the precondition this log
    #     would read as ramp_sampled, a PASS on a boot that never ran the
    #     shader.
    cases["program_absent"] = "\n".join([
        SESSION, MARK, DESC, RBRC_OK, RAMP_OK, VAR0,
        "OP2 GPU8916 F4b-2b: b637 PAGE 0x91b4a000 prog 4 first "
        "0x00000000 0x20244004 prev 0x00000000 0x20244004 -- written "
        "and flushed BEFORE the draw",
        BAND_OK] + good_rows()) + "\n"

    # --- EVERY CASE THAT NAMES A DRAW ALSO CARRIES THE READBACK. b636's
    #     precondition is mandatory, so a fixture without a PAGE line would
    #     reach program_absent and the coverage set would collapse to one
    #     token. Done here rather than in twenty lists because a list edited
    #     twenty times is twenty chances to miss one, and a missed one fails
    #     as "the runner is broken" rather than "the fixture is wrong".
    for name, text in list(cases.items()):
        if BAND_OK in text and "b637 PAGE" not in text:
            cases[name] = text.replace(BAND_OK, PAGE_OK + "\n" + BAND_OK, 1)

    return cases


def build_controls():
    """Positive controls: boots that must PASS, each with one legitimate
    variation. They are kept OUT of the --cover set because --cover requires
    every fixture to reach a DISTINCT verdict, and by construction these two
    reach the same one. They are proven separately, with exclusivity only --
    which is the property that matters for them: a control that passes must
    still print exactly one verdict line.

    Without them the criterion is only ever exercised against failure. A
    runner that rejected everything would pass a coverage set and fail a boot.
    """
    controls = {}

    # --- mid_tie: THE SAME BOOT with the middle column on the other side of
    #     the 31/32 boundary. x = 621 is exactly 0.5 texels, so a hardware
    #     UV-to-texel rule that rounds ties the other way reads 0x..1f. That is
    #     not a defect and must not be reported as one.
    controls["mid_tie"] = "\n".join([
        SESSION, MARK, DESC, RBRC_OK, RAMP_OK, VAR0, BAND_OK]
        + [ramp_row(r, txm=31) for r in ROWS]) + "\n"

    # --- two_layers: the 256-row submission's rows. The DIVISOR IS STILL 512
    #     -- it is a constant in c2, not a property of the draw -- so a
    #     256-row band only reaches v = 255/512 and its eight rows carry
    #     ty 0,0,0,0,1,1,1,1, NOT 0,0,1,1,2,2,3,3. This control exists because
    #     the first version of the driver's print divided by the band height
    #     and published a prediction its own GPU would contradict. The runner
    #     computes the pattern from the printed band height and the fixed
    #     divisor, so the two must be made to agree here or not at all.
    two = [ramp_row(r) for r in (0, 32, 64, 96, 128, 160, 192, 224)]
    controls["two_layers"] = "\n".join([
        SESSION, MARK, DESC, RBRC_OK,
        RAMP_OK.replace("1242x512", "1242x256").replace(
            "ty 00112233", "ty 00001111"), VAR0,
        BAND_OK.replace("1242x512", "1242x256")] + two) + "\n"

    # The controls must carry the readback too, or they would reach
    # program_absent and stop being controls for the PASS path.
    for name, text in list(controls.items()):
        if "b637 PAGE" not in text:
            controls[name] = text.replace(VAR0, VAR0 + "\n" + PAGE_OK, 1)

    return controls


def main():
    outdir = sys.argv[1] if len(sys.argv) > 1 else "/tmp/b635-fixtures"
    ctl = os.path.join(outdir, "controls")
    os.makedirs(outdir, exist_ok=True)
    os.makedirs(ctl, exist_ok=True)
    cases = build()
    for name, text in cases.items():
        with open(os.path.join(outdir, name + ".log"), "w") as f:
            f.write(text)
    for name in cases:
        print(os.path.join(outdir, name + ".log"))
    print("# --- positive controls (exclusivity only, NOT the --cover set) ---")
    controls = build_controls()
    for name, text in controls.items():
        with open(os.path.join(ctl, name + ".log"), "w") as f:
            f.write(text)
    for name in controls:
        print(os.path.join(ctl, name + ".log"))


if __name__ == "__main__":
    main()
