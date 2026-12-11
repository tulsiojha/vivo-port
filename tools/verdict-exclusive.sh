#!/usr/bin/env bash
# verdict-exclusive.sh -- prove a runner's verdict harness is EXCLUSIVE.
#
#   bash tools/verdict-exclusive.sh [--cover] tools/b618-run.sh log [log ...]
#
# Two DIFFERENT properties, and only one of them is true of every input:
#
#   EXCLUSIVITY (always checked) -- for any log, the "reading it" section emits
#   EXACTLY ONE `VERDICT: <token>` line. A harness that can print two labels
#   for one log is ambiguous, and an ambiguous harness makes every future
#   reading of it a judgement call.
#
#   DISTINCTNESS (only with --cover) -- every token differs. This is a property
#   of a COVERAGE SET, i.e. a synthetic set built to reach all outcomes. Real
#   logs are not a coverage set: two of them both being `wrong_image` is the
#   correct answer, not a failure. Demanding distinctness of real logs would
#   report a fault that is not there.
#
# Why a slice and not the whole runner: the runner flashes. Only the part after
# "=== the facts, measured from the log ===" is the harness, and it reads just
# two variables from above -- $L (the log) and $MARK (the image's identity).
# Both are supplied here. Supplying $MARK matters: without it, `grep -F ""`
# matches everything and every log looks like the right image.
set -u
COVER=0
if [[ "${1:-}" == "--cover" ]]; then COVER=1; shift; fi
RUNNER=${1:?usage: verdict-exclusive.sh [--cover] <runner> <log...>}
shift
[[ -f "$RUNNER" ]] || { echo "!! no runner $RUNNER"; exit 2; }

START=$(grep -n '=== the facts, measured from the log ===' "$RUNNER" | head -1 | cut -d: -f1)
[[ -n "$START" ]] || { echo "!! $RUNNER has no 'the facts' section -- cannot slice"; exit 2; }
MARK=$(grep -m1 '^MARK=' "$RUNNER" | sed 's/^MARK=//; s/^"//; s/"$//')
[[ -n "$MARK" ]] || { echo "!! $RUNNER defines no MARK -- refusing to prove anything"; exit 2; }

SLICE=$(mktemp /tmp/verdict-slice.XXXXXX)
tail -n "+$START" "$RUNNER" > "$SLICE"

echo "runner : $RUNNER"
echo "slice  : from line $START (${SLICE})"
echo "MARK   : \"$MARK\""
echo
printf '%-34s %-8s %s\n' "FIXTURE" "COUNT" "VERDICT"
echo "---------------------------------------------------------------"
fail=0
declare -a SEEN=()
for f in "$@"; do
    [[ -f "$f" ]] || { echo "!! no fixture $f"; fail=1; continue; }
    OUT=$(L="$f" MARK="$MARK" bash -c "set -u; MARK=\"\$MARK\"; L=\"\$L\"; $(cat "$SLICE")" 2>&1)
    V=$(printf '%s\n' "$OUT" | grep -c 'VERDICT:')
    TOK=$(printf '%s\n' "$OUT" | grep -o 'VERDICT: [a-z0-9_]*' | sed 's/VERDICT: //' | tr '\n' ',')
    printf '%-34s %-8s %s\n' "$(basename "$f")" "$V" "${TOK%,}"
    if (( V != 1 )); then
        echo "   !! NOT EXCLUSIVE -- $V verdict lines. This harness is ambiguous"
        echo "      for this log; fix it before trusting any reading of it."
        fail=1
    fi
    SEEN+=("${TOK%,}")
done
echo "---------------------------------------------------------------"
if (( COVER == 0 )); then
    echo "coverage not asserted (no --cover): these logs are not a coverage set,"
    echo "so identical verdicts are allowed and expected."
    rm -f "$SLICE"
    if (( fail )); then echo; echo "RESULT: FAIL"; exit 1; fi
    echo
    echo "RESULT: PASS -- one verdict per log."
    exit 0
fi
# Distinctness: two different fixtures must not report the same token, or one
# of the two outcomes is unreachable and its fixture is testing nothing.
UNIQ=$(printf '%s\n' "${SEEN[@]}" | sort -u | wc -l | tr -d ' ')
TOT=${#SEEN[@]}
echo "fixtures $TOT, distinct verdicts $UNIQ"
if (( UNIQ != TOT )); then
    echo "!! TWO FIXTURES SHARE A VERDICT -- an outcome is unreachable, so one"
    echo "   of these fixtures proves nothing. Duplicates:"
    printf '%s\n' "${SEEN[@]}" | sort | uniq -d | sed 's/^/      /'
    fail=1
fi
rm -f "$SLICE"
if (( fail )); then echo; echo "RESULT: FAIL"; exit 1; fi
echo
echo "RESULT: PASS -- one verdict per log, and every outcome reachable."
