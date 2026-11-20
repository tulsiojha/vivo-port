/*
 * vivo-init -- the smallest possible PID 1 for the vivo Y21L port.
 *
 * Purpose is proof, not function: it demonstrates that the kernel reaches
 * userland on real MSM8916 hardware. It opens /dev/console, writes a banner and
 * its own pid, then exits. Every character it emits arrives in the ramoops ring
 * through console_devsw -> cnwrite -> cons_ops[].putc, so the next boot's replay
 * shows userspace output interleaved with the kernel log.
 *
 * Built by tools/mkinit.py into a static, ad-hoc signed arm64 Mach-O. That
 * builder only accepts a single __text section with no relocations, so all data
 * lives inline here and is addressed with adr (PC-relative, no relocation).
 *
 * Syscall convention on XNU arm64: `svc #0x80`, number in x16, args in x0-x5,
 * result in x0 with the carry flag set on error.
 */
	.text
	.globl _start
	.align 2
_start:
	/* fd = open("/dev/console", O_WRONLY, 0) */
	adr	x0, path_console
	mov	w1, #1			/* O_WRONLY */
	mov	w2, #0
	mov	x16, #5			/* SYS_open */
	svc	#0x80
	mov	x19, x0			/* console fd, or -errno */

	/* write(fd, banner, sizeof banner - 1)
	 *
	 * The length comes from two adr's rather than `mov x2, #(end - start)`:
	 * LLVM's integrated assembler rejects a label difference as a mov
	 * immediate on AArch64 ("unknown AArch64 fixup kind"), and a .set would
	 * need absolute symbols that mkinit.py cannot relocate. */
	mov	x0, x19
	adr	x1, banner
	adr	x2, banner_end
	sub	x2, x2, x1
	mov	x16, #4			/* SYS_write */
	svc	#0x80

	/*
	 * Print the pid as a single decimal digit. Not for information -- it
	 * forces a second, independent syscall whose result has to come back
	 * from the kernel, so the banner above cannot be mistaken for anything
	 * the kernel printed on our behalf.
	 */
	sub	sp, sp, #16
	mov	x16, #20		/* SYS_getpid */
	svc	#0x80
	add	w1, w0, #'0'
	strb	w1, [sp]
	mov	x0, x19
	mov	x1, sp
	mov	x2, #1
	mov	x16, #4			/* SYS_write */
	svc	#0x80

	mov	x0, x19
	adr	x1, newline
	mov	x2, #1
	mov	x16, #4			/* SYS_write */
	svc	#0x80

	/* exit(0). PID 1 leaving is itself observable: the kernel panics. */
	mov	x0, #0
	mov	x16, #1			/* SYS_exit */
	svc	#0x80

	/* exit() should not return; spin if it somehow does. */
0:	b	0b

	.align 3
path_console:
	.asciz "/dev/console"
	.align 3
banner:
	.ascii "VIVO: userspace alive, pid "
banner_end:
	.align 3
newline:
	.ascii "\n"
