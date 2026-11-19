/*
 * arm32-probe: proof-of-execution for the stock 32-bit LK.
 *
 * Paints the whole continuous-splash framebuffer RED and then spins.
 * Packaged with kernel_addr = 0x80008000 and no appended DTB, exactly
 * like the stock boot.img. If the screen turns red, LK enters in AArch32.
 */
	.arm
	.global _start
	.text
_start:
	ldr	r0, =0x83000000
	ldr	r1, =0x00ff0000		/* red pixel (BGRA layout) */
	ldr	r2, =0x32040		/* 480*854*4/4 words */
1:	str	r1, [r0], #4
	subs	r2, r2, #1
	bne	1b
2:	b	2b

	.align	2
