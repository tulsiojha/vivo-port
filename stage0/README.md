# stage0 — reserved for the AArch32 fallback

This directory is intentionally empty for now. The primary M0 path is the
AArch64 shim in `shim/`, booted directly through the stock LK's TZ SMC state
switch (see `docs/02-aarch64-entry.md`).

If M0 proves that this device's LK cannot hand off to AArch64, the fallback
is a small **AArch32 stage-0 stub** placed in the boot.img kernel slot which:

1. paints a known pattern on `0x83000000` (proof of execution),
2. invokes the TZ SMC state switch itself (or loads qhypstub via lk2nd),
3. jumps to the AArch64 shim.

Upstream references:

- `https://github.com/msm8916-mainline/qhypstub` — 4 KiB EL2 stub; includes
  the TZ SMC aarch32→aarch64 trick and the PSCI secondary-core caveat.
- `https://github.com/msm8916-mainline/lk2nd` — LK packaged in a boot.img,
  able to load qhypstub at runtime without touching the `hyp` partition.

Do not replace `hyp` or `tz` partitions without an EDL recovery plan.
