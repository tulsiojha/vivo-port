#!/bin/sh
#
# Summarise a ramoops capture for the M4 (SpringBoard render) investigation.
#
# The probe emits a lot of interleaved streams and the interesting ones are
# easy to miss: B141's decisive evidence was in PROC_EXIT/memorystatus lines,
# not in any of the OP2 probe output. This prints each stream separately so a
# capture can be read in one pass.
#
# Usage: tools/op2-m4-summary.sh out/m4-b143.log
#
set -u

LOG="${1:-}"
if [ -z "$LOG" ] || [ ! -f "$LOG" ]; then
    echo "usage: $0 <capture.log>" >&2
    exit 1
fi

hdr() { printf '\n=== %s ===\n' "$1"; }

hdr "capture"
wc -l < "$LOG" | sed 's/^/  lines: /'
printf '  sessions: %s\n' "$(grep -c '##### SESSION' "$LOG" 2>/dev/null || echo 0)"

hdr "memory pressure / jetsam decision (per event)"
grep -n "OP2 VMPRESSURE" "$LOG" | head -20

hdr "jetsam kills (by name)"
grep -oE "killing_[a-z_]+_process pid [0-9]+ \[[^]]*\]" "$LOG" \
    | sed 's/.*\[//;s/\]//' | sort | uniq -c | sort -rn | head -20
printf '  total kill lines: %s\n' \
    "$(grep -cE 'killing_[a-z_]+_process' "$LOG" 2>/dev/null || echo 0)"

hdr "process health (signal exits, non-zero only)"
grep -E "PROC_EXIT.*\(sig [1-9]" "$LOG" | sed 's/ reason_ns.*//' | tail -20
printf '  total: %s\n' \
    "$(grep -cE 'PROC_EXIT.*\(sig [1-9]' "$LOG" 2>/dev/null || echo 0)"

hdr "progress: deadend count over time"
grep "OP2 TREND" "$LOG" | tail -4

hdr "signal path counters (survives the ring wrapping)"
grep "OP2 SIGSTAT" "$LOG" | tail -6
# No `|| echo 0`: grep -c already prints 0 on no match and only sets the exit
# status, which nothing here tests -- adding a fallback yields "0\n0".
printf '  PSIG:    %s\n' "$(grep -c 'OP2 PSIG' "$LOG")"
printf '  SIGDROP: %s\n' "$(grep -c 'OP2 SIGDROP' "$LOG")"
printf '  SIGDELIV:%s\n' "$(grep -c 'OP2 SIGDELIV' "$LOG")"
printf '  TWP:     %s\n' "$(grep -c 'OP2 TWP' "$LOG")"
printf '  FAULT:   %s\n' "$(grep -c 'OP2 FAULT' "$LOG")"

hdr "dropped signals, by reason"
grep "OP2 SIGDROP" "$LOG" | sed 's/.*why=\([a-z0-9-]*\).*/\1/' | sort | uniq -c | sort -rn

hdr "recent fatal signal activity (raw, last 20)"
grep -E "OP2 (PSIG|SIGDROP|SIGDELIV|TWP|FAULT)" "$LOG" | tail -20

hdr "port census"
grep "OP2 CENSUS" "$LOG" | tail -8

hdr "watched queues (transitions marked KL+ / DRAIN)"
grep "OP2 WATCH" "$LOG" | tail -12

hdr "blocked bootstrap lookups (hname names the service)"
grep "hname=" "$LOG" | tail -8

hdr "task message counters"
grep "OP2 MSGCNT" "$LOG" | tail -9

hdr "SpringBoard thread state"
grep "OP2 TASK: pid=46" "$LOG" | tail -3
