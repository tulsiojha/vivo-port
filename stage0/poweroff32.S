/*
 * Fresh AArch32 proof-of-execution stub for the stock 32-bit LK.
 *
 * Entered at 0x80008000. Waits 5 s on the ARM generic timer, then deasserts
 * PS_HOLD at 0x004ab000 (from vivo.dtb). If the phone powers off / resets
 * after ~5 s instead of the usual ~15 s, LK executed this code.
 *
 * Built with Veer's mkbootimg.py: stock-sized kernel image, zImage header,
 * stock ramdisk, page 2048, kernel addr 0x80008000.
 */
	.syntax unified
	.arch armv7-a
	.arm

	.section .text, "ax", %progbits
	.global _start
_start:
	/* CNTFRQ; default 19.2 MHz if LK left it at zero */
	mrc	p15, 0, r4, c14, c0, 0
	cmp	r4, #0
	movweq	r4, #0xf800
	movteq	r4, #0x0124
	lsl	r5, r4, #2		/* 4 s low word */
	lsr	r6, r4, #30		/* carry into high word */
	mrrc	p15, 0, r0, r1, c14	/* CNTPCT */
	adds	r0, r0, r5
	adc	r1, r1, r6		/* target = now + 4*freq */
1:	mrrc	p15, 0, r2, r3, c14
	subs	r12, r2, r0
	sbcs	r12, r3, r1
	bpl	2f
	b	1b
2:
	/* Deassert PS_HOLD */
	movw	r0, #0xb000
	movt	r0, #0x004a
	mov	r1, #0
	str	r1, [r0]
	dsb
3:	b	3b
