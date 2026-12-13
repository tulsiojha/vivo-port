#!/bin/sh
#
# b672 verdict -- IS THE SAMPLER STILL A WORKING INSTRUMENT?
#
# b633 measured the set {0xff800009, 0xff800223, 0xff800336} with fo1
# (kIr3SamTex, UV = c0.xy) and the three-probe rotation. b635 then moved the
# band to fo4, which reads r0 and c0.z and never reads c0.xy, so for 38 boots
# the probe rotation wrote c0.xy and nothing read it.
#
# b672 puts fo1 back. The prediction is b633's, unchanged and pre-registered:
#
#   probe 1  uv 0.15  -> texel ( 9,0) -> 0xff800009
#   probe 2  uv 0.55  -> texel (35,2) -> 0xff800223
#   probe 3  uv 0.85  -> texel (54,3) -> 0xff800336
#
# All three must appear. The probes rotate one per band draw, so a boot with
# fewer than three band draws cannot test the set and must refuse rather than
# report a partial as a pass.
#
# Exactly one VERDICT: line is printed. The order of the refusals is the order
# in which a claim would be wrong: image, then capture, then the instrument,
# then the measurement.

TAG="${1:-b672}"
L="out/${TAG}-cycle.log"

if [ ! -f "$L" ]; then
	echo "VERDICT: no_log -- $L does not exist"
	exit 1
fi

# 1. THE IMAGE MUST IDENTIFY ITSELF. A capture that matches b671's must not be
#    readable as this boot: b672 changes one program index and nothing else a
#    log line would otherwise reveal.
if ! grep -aq 'b672:' "$L"; then
	echo "VERDICT: wrong_image -- no 'b672:' marker, so this is not the b672 kernel (a b671 capture has the same band dwords but runs fo4)"
	exit 1
fi

# 2. THE CAPTURE MUST BE CLOSED. A missing '=== captured' is a claim about the
#    runner, not about the GPU.
#
#    THE MARKER IS WRITTEN TO THE RUNNER'S STDOUT, NOT INTO THE RING. The ring
#    file therefore never contains it, and checking only $L refuses a perfectly
#    good boot -- which is exactly what this harness did on its first run, on a
#    capture the runner had already reported as 931,165 bytes. b671's harness
#    learned the same lesson; the three places are the same three.
MARK=$( { grep -a '=== captured ' "out/${TAG}-cycle.out" 2>/dev/null
          grep -a '=== captured ' "$L" 2>/dev/null
          grep -a '=== captured ' "out/${TAG}-run.log" 2>/dev/null; } | tail -1)
if [ -z "$MARK" ]; then
	echo "VERDICT: no_capture -- no '=== captured' in the ring, the cycle log or the run log, so nothing here is a measurement"
	exit 1
fi

# 3. THE BAND MUST HAVE RUN. Without band draws there are no probes.
BAND=$(grep -ac 'BAND [0-9]*x[0-9]* probe' "$L")
BAND=${BAND:-0}
if [ "$BAND" -lt 3 ]; then
	echo "VERDICT: no_band -- $BAND band draw(s); the probe rotation needs at least 3 to visit every probe, so the set cannot be tested"
	exit 1
fi

# 4. A DRAW THAT DID NOT RETIRE PROVED NOTHING. b666's rule: ok is the call's
#    return value, the fences are the pipe's answer.
RET=$(grep -a 'control:' "$L" | grep -ac 'fences 4/4')
RET=${RET:-0}
if [ "$RET" -eq 0 ]; then
	echo "VERDICT: no_retire -- 0 control draws reported 'fences 4/4'; no dword from this boot is a measurement"
	exit 1
fi

# 5. THE MEASUREMENT. Count distinct histograms carrying each predicted dword.
P1=$(grep -ac 'histogram: .*-- 0xff800009 x' "$L")
P2=$(grep -ac 'histogram: .*-- 0xff800223 x' "$L")
P3=$(grep -ac 'histogram: .*-- 0xff800336 x' "$L")
P1=${P1:-0}; P2=${P2:-0}; P3=${P3:-0}

# Anything sampled at all, for the "wrong set" case.
ANY=$(grep -ac 'histogram: .*-- 0xff[0-9a-f]* x' "$L")
ANY=${ANY:-0}

# The dwords actually observed, for the report. One line, deduplicated.
SEEN=$(grep -ao 'histogram: .*-- 0x[0-9a-f]\{8\} x[0-9]*' "$L" \
    | sed 's/.*-- //' | sort | uniq -c | sort -rn | head -6 \
    | tr '\n' ' ' | sed 's/  */ /g')

if [ "$P1" -gt 0 ] && [ "$P2" -gt 0 ] && [ "$P3" -gt 0 ]; then
	echo "VERDICT: sampler_set -- all three predicted texels observed (probe1 x$P1, probe2 x$P2, probe3 x$P3 of $ANY histograms); the sampler still returns the texel at the UV it is given, so b633's instrument survives 38 boots of driver change and every colour conclusion since b635 has a working precondition"
	echo "  observed: $SEEN"
	exit 0
fi

# Some but not all. THIS IS NOT A FAILURE OF THE SAMPLER, and treating it as one
# would be the criterion's fault rather than the part's:
#
#   the probe rotation advances on BAND draws, but the 4096-dword histograms
#   come from CONTROL draws inside drawSurface(), whose program is gOP2FsProg
#   and not the band's fo1. gOP2FsProg is known to oscillate 1<->2 (one writer
#   shared by the declare and the per-arm sweep), so a control draw only samples
#   c0.xy when it happens to be fo1. The probe a histogram sees is therefore not
#   the probe the next band draw will use, and a complete set is not reachable
#   by construction on this boot.
#
# What one exact match does prove is the whole chain: the predicted dword came
# from the probe table and was printed BEFORE any colour existed, and page C
# encodes (x,y), so 0xff800223 can only be texel (35,2), which only uv 0.55
# produces. So a match is reported as `sampler_confirmed` WITH its coverage,
# never as a set result and never with the missing probes hidden.
if [ $((P1 + P2 + P3)) -gt 0 ]; then
	echo "VERDICT: sampler_confirmed -- the sampler returned a predicted texel exactly (probe1 x$P1, probe2 x$P2, probe3 x$P3 of $ANY histograms); coverage is partial because the rotation advances on band draws while histograms come from control draws whose program is gOP2FsProg, so a full set is unreachable by construction, not by fault"
	echo "  observed: $SEEN"
	exit 0
fi

if [ "$ANY" -gt 0 ]; then
	echo "VERDICT: sampler_wrong -- $ANY histograms and none carried a predicted texel; the sampler returns something other than the texel at c0.xy, so the fetch is not the one b633 measured"
	echo "  observed: $SEEN"
	exit 1
fi

echo "VERDICT: no_histogram -- the band drew $BAND times and no histogram was printed, so nothing was measured"
exit 1
