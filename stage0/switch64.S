/*
 * stage0 switch64 — AArch32 entry stub for vivo Y21L (MSM8916)
 *
 * Loaded by stock 32-bit LK at 0x80008000. It:
 *   1. clears the IMEM restart reason (so watchdog resets don't land in fastboot),
 *   2. disables the watchdog at 0xb017000,
 *   3. paints the panel RED (proof that AArch32 code executed),
 *   4. issues the TZ SCM elexec call (0x0200010f) to switch EL1 to AArch64
 *      and enter the AArch64 shim at 0x80080000,
 *   5. if the SMC returns, paints YELLOW and spins (failure marker).
 *
 * The DTB pointer LK passes in r0 is forwarded as el1_x0.
 */
	.arm
	.syntax unified
	.global _start
	.text
_start:
	b	real_start
	.org	0x2c
	.word	0x00000000		/* patched by build.py: appended DTB offset */

real_start:
	mov	r4, r0			/* save DTB pointer from LK */

	/* Paint FIRST: if the following register writes fault (XPU/security),
	 * we still have visible proof that our code executed. CYAN cannot be
	 * produced by the vivo logo. 480x854x4 = 0x32040 words. */
	ldr	r0, =0x83000000
	ldr	r1, =0x00ffff00
	ldr	r2, =0x32040
1:	str	r1, [r0], #4
	subs	r2, r2, #1
	bne	1b

	/* Clear IMEM restart_reason and disable the watchdog. */
	ldr	r0, =0x0860065c
	mov	r1, #0
	str	r1, [r0]
	ldr	r0, =0xb017008
	mov	r1, #0
	str	r1, [r0]

	/* Build el1_system_param at 0x80060000 (zeroed, 96 bytes) */
	ldr	r5, =0x80060000
	mov	r0, #0
	mov	r1, #0
	mov	r2, #12
2:	strd	r0, r1, [r5], #8
	subs	r2, r2, #1
	bne	2b

	ldr	r5, =0x80060000
	/* Use our own embedded DTB (kernel + 0x80000 = 0x80088000), not LK's
	 * tags copy: LK's 182 KB DTB copy would overwrite stage0 at 0x80008000. */
	ldr	r4, =0x80088000
	str	r4, [r5]			/* el1_x0 = DTB pointer */
	ldr	r6, =0x80080000
	str	r6, [r5, #72]			/* el1_elr (LK layout, 80-byte struct) */
	str	r6, [r5, #80]			/* also cover the 88-byte TZ layout */

	/* SCM elexec: r0 = 0x0200010f, r1 = 0x12, r2 = param, r3 = size */
	ldr	r0, =0x0200010f
	mov	r1, #0x12
	ldr	r2, =0x80060000
	mov	r3, #80			/* sizeof(el1_system_param), LK layout */
smc_retry:
	smc	#0
	cmp	r0, #1			/* SCM convention: r0 == 1 means retry */
	beq	smc_retry

	/* SMC returned: failure — the CYAN paint stays; spin. */
4:	b	4b

	.align	2
