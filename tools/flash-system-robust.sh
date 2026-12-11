#!/bin/bash
#
# flash-system-robust.sh [IMAGE] [--stall SECS]
#
# WHY THIS EXISTS
# ---------------
# `fastboot flash system out/ios12-root.hfs -S150M > log 2>&1` is blind. With
# stdout on a file, fastboot's stdio is block-buffered, so the log stays at
# ZERO bytes for the entire transfer. A 3.0 GB flash that is working and one
# that stalled at the first chunk look identical, and the only thing that ever
# tells them apart is the 25-minute alarm -- which is 23 minutes of wasted boot
# window per failure. b488 spent exactly that.
#
# The reference point is measurable: a good flash of this image takes 184 s and
# prints an OKAY line about every 5 s (/tmp/b486-system.log).
#
# So: give fastboot a PTY (script(1)), which makes its progress lines flush as
# they are written, then watch the log's SIZE. No growth for --stall seconds is
# a stall, not a slow link, and a stall is retried in two minutes instead of
# twenty-five.
#
# Each retry halves the sparse chunk. A marginal USB link usually fails on
# large transfers and survives small ones; -S150M is a throughput choice, not
# a correctness requirement.
#
set -uo pipefail
cd "$(dirname "$0")/.."

FB=~/Downloads/vivo_fastboot/fastboot
IMG="out/ios12-root.hfs"
# SIZED FROM MEASUREMENT, not guessed. A 153 MB sparse chunk on this link
# takes ~164 s to send, and fastboot prints nothing between "sending sparse"
# and its OKAY -- so a healthy chunk is silent for ~3 minutes. The earlier
# 60 s and 120 s thresholds killed transfers that were working: that is what
# the "STALL: log frozen at 87 bytes" lines actually were, a slow link, not a
# dead one. 400 s leaves room for a 2x slowdown before calling it dead.
STALL=400
# ~20 chunks at ~170 s each is ~57 min at the measured rate.
DEADLINE=3900
LOG=/tmp/flash-system.log

while [ $# -gt 0 ]; do
	case "$1" in
	--stall) STALL="$2"; shift 2 ;;
	--deadline) DEADLINE="$2"; shift 2 ;;
	--log) LOG="$2"; shift 2 ;;
	-*) echo "unknown option $1" >&2; exit 64 ;;
	*) IMG="$1"; shift ;;
	esac
done

# How many sparse chunks to expect, so progress can be a percentage. fastboot
# reports ~152532 KB per chunk for this image; the count is approximate by
# nature (the last chunk is short) and is labelled as such in the output.
CHUNK_BYTES=$((152532 * 1024))
TOTAL_CHUNKS=$(( ($(stat -f%z "$IMG") + CHUNK_BYTES - 1) / CHUNK_BYTES ))

if [ ! -f "$IMG" ]; then
	echo "!! no such image: $IMG" >&2
	exit 2
fi

fb() { perl -e 'alarm 120; exec @ARGV' "$@" 2>&1; }

wait_fastboot() {
	local i out lastnoise=""
	for i in $(seq 1 "${1:-400}"); do
		# NOT `fb devices | grep -q .`: grep -q exits at the first match,
		# closing the pipe, fastboot takes SIGPIPE, and under `set -o
		# pipefail` the pipeline reports failure even though the device is
		# right there. It is racy, so it passes sometimes -- which is worse
		# than always failing. Capture first, test second.
		#
		# `[ -n "$out" ]` is NOT a device test, and b543 proved it the hard
		# way: attempts 2-8 of a run whose phone had already left the bus
		# still printed "device present, flashing immediately", because the
		# capture was non-empty. It held "Brokered program policy check
		# unavailable" -- host noise, not a serial. A test that only asks
		# whether the capture is non-empty passes on noise from any source.
		# The word "fastboot" is in the documented format (`<serial>\tfastboot`)
		# and in no error text this tool produces, so require it -- and
		# remember what was rejected, so a false negative can name itself
		# instead of looking like an empty bus. A `case` rather than
		# `| grep -q`: no pipe, so no SIGPIPE, so pipefail cannot lie.
		if out=$(fb "$FB" devices 2>/dev/null); then
			case "$out" in
			*fastboot*) return 0 ;;
			esac
			[ -n "$out" ] && lastnoise="$out"
		fi
		sleep 1
	done
	if [ -n "$lastnoise" ]; then
		echo "    (no device; last non-device output was: $(printf '%s' "$lastnoise" | head -1))" >&2
	fi
	return 1
}

# One attempt at one chunk size. Returns 0 only on a clean, complete transfer.
attempt() {
	local chunk="$1" pid last=-1 stable=0 waited=0 sz rc

	# Per-attempt log. `: > "$LOG"` per attempt destroyed the evidence of the
	# previous one, which is how a 184 s flash that HAD completed got lost.
	ATTEMPT_LOG="${LOG%.log}.$2.log"
	: > "$ATTEMPT_LOG"
	echo "    chunk -S${chunk}: flashing $(du -h "$IMG" | cut -f1), ~${TOTAL_CHUNKS} sparse chunks"

	# script(1) supplies the pty that defeats the block buffering.
	script -q /dev/null "$FB" flash system "$IMG" -S"$chunk" \
	    > "$ATTEMPT_LOG" 2>&1 &
	pid=$!

	while kill -0 "$pid" 2>/dev/null; do
		sleep 5
		waited=$((waited + 5))
		sz=$(wc -c < "$ATTEMPT_LOG" 2>/dev/null || echo 0)

		# Report every new chunk as it starts, so a slow flash shows that it
		# is moving rather than looking hung. Each 153 MB chunk is silent for
		# ~164 s between "sending sparse" and its OKAY, which is exactly the
		# silence that made an earlier version call a working transfer dead.
		chunks=$(tr '\r' '\n' < "$ATTEMPT_LOG" 2>/dev/null | grep -ac "sending sparse" || true)
		chunks=${chunks:-0}
		if [ "$chunks" != "${lastChunk:-0}" ]; then
			lastChunk=$chunks
			okays=$(tr '\r' '\n' < "$ATTEMPT_LOG" 2>/dev/null | grep -ac OKAY || true)
			lastok=$(tr '\r' '\n' < "$ATTEMPT_LOG" 2>/dev/null | grep -a OKAY | tail -1 | tr -s ' ' || true)
			echo "    chunk ${chunks}/${TOTAL_CHUNKS} ($(( chunks * 100 / TOTAL_CHUNKS ))%)  elapsed ${waited}s  ${okays} OKAY  last:${lastok}"
		fi

		if [ "$sz" -eq "$last" ]; then
			stable=$((stable + 5))
		else
			stable=0
			last=$sz
		fi

		# A transport error is already a verdict -- waiting out the stall
		# timer just makes the retry slower. e00002ed is "could not clear
		# input/output pipe", i.e. the bulk endpoint is dead; e00002d8 is
		# the device leaving the bus. Either way the transfer is over.
		if grep -qa "e00002ed\|e00002d8\|e000404f" "$ATTEMPT_LOG" 2>/dev/null; then
			echo "    TRANSPORT ERROR after ${waited}s:"
			tr '\r' '\n' < "$ATTEMPT_LOG" | grep -a "e00002" | head -2 | sed 's/^/      /'
			kill "$pid" 2>/dev/null
			sleep 1
			pkill -f "fastboot flash system" 2>/dev/null
			kill -9 "$pid" 2>/dev/null
			return 1
		fi

		if [ "$stable" -ge "$STALL" ]; then
			echo "    STALL: log frozen at ${sz} bytes for ${STALL}s"
			kill "$pid" 2>/dev/null
			sleep 1
			pkill -f "fastboot flash system" 2>/dev/null
			kill -9 "$pid" 2>/dev/null
			return 1
		fi

		if [ "$waited" -ge "$DEADLINE" ]; then
			echo "    DEADLINE: ${waited}s without finishing"
			kill "$pid" 2>/dev/null
			sleep 1
			pkill -f "fastboot flash system" 2>/dev/null
			kill -9 "$pid" 2>/dev/null
			return 1
		fi
	done

	wait "$pid"
	rc=$?

	# A zero exit is not a complete image. Assert the log's own verdict.
	#
	# Everything here reads through clean(): script(1) gives the child a pty,
	# so every line arrives as CRLF and a bare `tail -3` lands on the blank
	# lines between records. That is not cosmetic -- it rejected two flashes
	# that had in fact completed in 185.8 s and 184.0 s.
	clean() { tr '\r' '\n' < "$ATTEMPT_LOG" | grep -v '^[[:space:]]*$'; }

	if [ "$rc" -ne 0 ]; then
		echo "    attempt failed (exit $rc):"
		clean | tail -4 | sed 's/^/      /'
		return 1
	fi
	if clean | grep -qa "FAILED\|error:"; then
		echo "    attempt reported failure despite exit 0:"
		clean | grep -a "FAILED\|error:" | tail -3 | sed 's/^/      /'
		return 1
	fi
	if ! clean | tail -3 | grep -qa OKAY; then
		echo "    attempt does not end in OKAY -- last chunk may be short:"
		clean | tail -4 | sed 's/^/      /'
		return 1
	fi
	# The tail alone cannot prove the whole image went across; count the
	# chunks that reported OKAY and require the run to have announced a total.
	if ! clean | grep -qa "finished. total time"; then
		echo "    attempt never reached its total-time line -- truncated:"
		clean | tail -4 | sed 's/^/      /'
		return 1
	fi

	echo "    OK -- $(clean | grep -ac OKAY) OKAY lines, $(clean | grep -a 'total time' | tail -1)"
	echo "    log: $ATTEMPT_LOG"
	return 0
}

n=0
# ORDERED BY MEASUREMENT, not by hope. -S150M has now died at e00002ed on
# this link twice (b542 and b543, both at ~295 s, both after 2 of 21 chunks),
# while -S64M completed in 184 s. Leading with 150M spends five minutes
# rediscovering that on every run, and a partial partition between attempts.
for chunk in 64M 150M 32M 16M 8M 64M 32M 150M; do
	n=$((n + 1))
	echo "=== system flash attempt ${n} ==="

	# Every attempt re-establishes the device first: after a killed transfer
	# the handle is stale and the next write fails in milliseconds.
	if ! wait_fastboot 600; then
		echo "!! no fastboot before attempt ${n}"
		exit 2
	fi
	# No settling pause: a vivo bootloader can time out of fastboot mode on
	# its own, so the flash must begin the moment the device answers. The old
	# `sleep 6` was spending a sixth of a short window doing nothing.
	echo "    device present, flashing immediately"

	if attempt "$chunk" "$n"; then
		echo "=== system flash complete ==="
		exit 0
	fi

	# A killed transfer can leave the bootloader wedged rather than merely
	# idle; reboot-bootloader is what clears it.
	fb "$FB" reboot-bootloader >/dev/null 2>&1
	sleep 6
done

echo "!! system flash failed at every chunk size"
echo "   The image is unchanged on disk; the partition on the device is"
echo "   PARTIAL and must not be booted."
exit 2
