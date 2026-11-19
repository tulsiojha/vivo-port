/*
 * Minimal arm64 stand-in for an XNU kernel, used to validate the M1 payload
 * loader without a full XNU build. Runs with MMU off at the relocated
 * physBase 0x90000000. Waits 6 s on the arch timer, then deasserts PS_HOLD.
 * A logo duration of ~6 s proves the loader relocated segments and jumped.
 */
	.text
	.globl _start
_start:
	mrs	x0, cntfrq_el0
	cbz	x0, 1f
	mrs	x1, cntvct_el0
	mov	x2, #6
	mul	x2, x2, x0
	add	x2, x2, x1
	b	2f
1:
	mov	x2, #0x0000
	movk	x2, #0x06d0, lsl #16    /* 6 * 19.2M in low bits fallback */
2:
	mrs	x1, cntvct_el0
	cmp	x1, x2
	b.lo	2b
	movz	x3, #0xb000
	movk	x3, #0x004a, lsl #16   /* PS_HOLD 0x004ab000 */
	str	wzr, [x3]
	dsb	sy
3:	b	3b
