#!/bin/sh
#
# b676 verdict -- DOES THE VIEWPORT TRANSFORM PRODUCE A PER-FRAGMENT COORDINATE?
#
# THE EXPERIMENT. One boot. The band's draw is given a REAL viewport transform
# instead of the VP_XFORM_DISABLE bypass: the per-draw clip value drops bits 20
# and 21 (0x01bb0000 -> 0x018b0000), GRAS_CL_VPORT maps NDC -1..1 onto the band's
# own w x h, and the vertex buffer is emitted in NDC. Nothing else changes: same
# program (fo6), same box, same readback window, same target.
#
# WHY THIS QUESTION. docs/11 §7.226 read the delivered value rather than its
# routing. The band's FS scale is 1/w with w = gOP2M3BandW, so b674's
# `R = 0x80` means r3.x = w/2 = 621 -- the CENTRE of the render target, constant
# over all 4096 fragments. A per-primitive position was being handed to a
# per-fragment stage. The register database has no fourth coordinate control
# (a3xx.xml has exactly four `coord` fields, and ZCOORD/WCOORD gate z and w
# only), so the remaining mechanism is that the bypass leaves the rasteriser
# with no per-fragment window position to report.
#
# GEOMETRY IS THE PRECONDITION, NOT THE RESULT. This build changes the vertices
# and the transform together, so the first thing that can go wrong is that the
# quad no longer covers the box. A boot in which geometry regressed cannot
# answer the coordinate question at all and must REFUSE -- reporting it as a
# negative result would be the "infer a cause from an absence" trap.
#
# THE OUTCOMES ARE KEPT APART:
#   ramp_seen        >= 3 distinct dwords in the band's own surface histogram --
#                    the coordinate varies per fragment.
#   two_values       exactly 2 -- could be a two-tone artefact rather than a
#                    gradient; needs reading, not a verdict.
#   centre_survives  1 distinct with geometry intact -- the bypass is EXONERATED
#                    and the a306-vs-a3xx divergence is what is left.
#
# ATTRIBUTION IS BY LINE TYPE, NOT POSITION. b675's harness attributed
# histograms to the most recent marker and collected unrelated draws; that
# failure mode is designed out here. The band's own result is the line the
# driver prints for the surface draw (`surface histogram:` and `draw id 2`),
# which carries its own identity.

TAG="${1:-b676}"
L="out/${TAG}-cycle.log"

if [ ! -f "$L" ]; then
	echo "VERDICT: no_log -- $L does not exist"
	exit 1
fi

# 1. THE IMAGE MUST IDENTIFY ITSELF.
if ! grep -aq 'b676 VIEWPORT ON' "$L"; then
	echo "VERDICT: wrong_image -- no 'b676 VIEWPORT ON' marker, so this is not the b676 kernel"
	exit 1
fi

# 1b. THE VERTEX PATH MUST HAVE TAKEN THE NDC BRANCH.
#
#    b676's first run changed the viewport and the clip but NOT the vertices:
#    the band draw on surface 2 comes through the client-quad branch, which
#    returns unconditionally, so the band branch the edit was made in was dead.
#    The transform was then applied to window coordinates (0..1242 read as
#    NDC) and the quad covered only the right half of each row. Nothing in
#    that capture said which path the vertices came from, which is why this
#    line exists and why it is checked BEFORE any number is read.
if ! grep -aq 'b676 NDCVERTS' "$L"; then
	echo "VERDICT: wrong_vertex_path -- no 'b676 NDCVERTS' line, so the band's vertices were NOT emitted in NDC; the transform was applied to window coordinates and this boot does not test the viewport hypothesis"
	exit 1
fi

# 2. THE CAPTURE MUST BE CLOSED. The marker goes to the runner's stdout, never
#    into the ring.
MARK=$( { grep -a '=== captured ' "out/${TAG}-cycle.out" 2>/dev/null
          grep -a '=== captured ' "$L" 2>/dev/null
          grep -a '=== captured ' "out/${TAG}-run.log" 2>/dev/null; } | tail -1)
if [ -z "$MARK" ]; then
	echo "VERDICT: no_capture -- no '=== captured' in the ring, the cycle log or the run log"
	exit 1
fi

# 3. THE PROGRAM MUST STILL BE fo6. b676 varies the transform and the vertices,
#    not the shader. If the SRC1 dwords moved, this boot changed more than one
#    thing and neither answer is clean.
BAND=$(grep -ac 'b674 BAND .*src1 0x10100004 0x10100008 0x1010000c' "$L")
BAND=${BAND:-0}
if [ "$BAND" -lt 1 ]; then
	echo "VERDICT: wrong_program -- the band did not report fo6's SRC1 dwords, so the program changed as well and this is not a one-variable experiment"
	exit 1
fi

# 4. A DRAW THAT DID NOT RETIRE PROVED NOTHING.
RET=$(grep -a 'control:' "$L" | grep -ac 'fences 4/4')
RET=${RET:-0}
if [ "$RET" -eq 0 ]; then
	echo "VERDICT: no_retire -- 0 control draws reported 'fences 4/4'"
	exit 1
fi

# 5. THE PRECONDITION: THE BAND'S OWN DRAW MUST HAVE RUN AND FILLED THE BOX.
#    This is the geometry that is CLOSED. If the NDC conversion moved the quad,
#    the coordinate question was never asked.
M3=$(grep -ac 'b587 M3 surface 2 box 64' "$L")
M3=${M3:-0}
if [ "$M3" -eq 0 ]; then
	echo "VERDICT: no_band -- no 'b587 M3 surface 2 box 64' line; the band draw never reported, so nothing about the coordinate was measured"
	exit 1
fi
FULL=$(grep -a 'b587 M3 surface 2 box 64' "$L" | grep -ac 'changed 4096/4096')
FULL=${FULL:-0}
if [ "$FULL" -eq 0 ]; then
	echo "VERDICT: geometry_regressed -- the band draw reported but none of its $M3 reading(s) filled the box (changed 4096/4096 absent); the NDC conversion moved the quad, so this boot cannot answer the coordinate question and must not be read as a negative result"
	exit 1
fi

# 6. THE MEASUREMENT, from the band's own surface histogram -- and ONLY from
#    dwords the subject program can have written.
#
#    THE FIRST RUN OF THIS HARNESS WAS WRONG, and this is the fix. It took
#    every `surface histogram:` line and reported the widest, on the
#    assumption that a surface histogram belongs to the band's fo6 draw. It
#    does not: that boot produced histograms for fo2 (0x40404040), page C
#    (0xff800000) and fo3 (0xffbf8040), and NOT ONE carrying fo6's
#    0x40800000. The harness read fo3's dword and reported centre_survives.
#
#    The project has a name for this: a marker must be checked against every
#    other program's output, not just the subject. fo6 writes A = 0x40, so its
#    family is the 0x40 prefix with fo2's 0x40404040 excluded by value. If no
#    surface histogram is in that family, the subject was never measured and
#    this boot cannot answer the question.
HIST=$(grep -a 'surface histogram:' "$L" \
    | sed -n 's/.*surface histogram: \([0-9]*\) distinct in [0-9]* changed dwords -- \(0x[0-9a-f]*\).*/\1 \2/p')
NH=$(printf '%s\n' "$HIST" | grep -c '[0-9]')
NH=${NH:-0}
if [ "$NH" -eq 0 ]; then
	echo "VERDICT: no_histogram -- the surface draw never emitted a histogram, so nothing was measured; this is not a uniform reading"
	exit 1
fi

# Keep only the subject family.
SUBJ=$(printf '%s\n' "$HIST" | awk '$2 ~ /^0x40/ && $2 != "0x40404040" { print }')
NS=$(printf '%s\n' "$SUBJ" | grep -c '[0-9]')
NS=${NS:-0}
if [ "$NS" -eq 0 ]; then
	echo "VERDICT: no_subject_histogram -- $NH surface histogram(s) exist but NONE carries fo6's dword family (0x40 prefix, 0x40404040 excluded), so the band's own program was never measured this boot; the values present belong to other programs and reading them as the subject is how the first b676 run produced a false centre_survives"
	echo "  observed: $(printf '%s\n' "$HIST" | awk '{print $2}' | sort -u | tr '\n' ' ')"
	exit 1
fi
WIDEST=$(printf '%s\n' "$SUBJ" | awk '{print $1}' | sort -n | tail -1)
WIDEST=${WIDEST:-0}

# The dwords of the widest SUBJECT reading, for the report. Filtered to the
# subject family as well: reporting the first line that happens to share the
# distinct count printed a foreign program's dword beside a correct verdict,
# which is how a reader talks themselves out of a right answer.
WIDE_DW=$(grep -a 'surface histogram:' "$L" \
    | grep -a " ${WIDEST} distinct in " \
    | grep -a 'changed dwords -- 0x40' \
    | grep -av 'changed dwords -- 0x40404040' \
    | sed -n 's/.*changed dwords -- //p' | head -1 | cut -c1-120)

if [ "$WIDEST" -ge 3 ]; then
	echo "VERDICT: ramp_seen -- the band's surface histogram reports $WIDEST distinct dwords (widest of $NH readings) with geometry intact, so the fragment coordinate now VARIES per fragment; the viewport transform was the missing stage and §7.226's hypothesis is confirmed"
	echo "  dwords: $WIDE_DW"
	exit 0
fi

if [ "$WIDEST" -eq 2 ]; then
	echo "VERDICT: two_values -- the band's surface histogram reports exactly 2 distinct dwords with geometry intact; that is as consistent with a two-tone artefact as with a gradient, so it is not yet evidence of a per-fragment coordinate and the next step is to read WHICH two values, not to accept this as a ramp"
	echo "  dwords: $WIDE_DW"
	exit 0
fi

echo "VERDICT: centre_survives -- geometry intact (changed 4096/4096) and the band's surface histogram still reports a single distinct dword across $NH reading(s), so enabling the viewport transform did NOT produce a per-fragment coordinate; the VP_XFORM_DISABLE bypass is EXONERATED and the a306-vs-a3xx divergence is the only remaining explanation, which is a result, not a failure"
echo "  dwords: $WIDE_DW"
exit 0
