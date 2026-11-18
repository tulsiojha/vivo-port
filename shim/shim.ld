ENTRY(_head)

SECTIONS
{
	. = 0x80080000;	/* LK loads ARM64 Images at base(0x80000000)+text_offset(0x80000) */

	.text : {
		*(.text.head)
		*(.text*)
	}

	.rodata : {
		*(.rodata*)
	}

	.data : {
		*(.data*)
	}

	. = ALIGN(16);
	_bss_start = .;
	.bss : {
		*(.bss*)
		*(COMMON)
	}
	. = ALIGN(16);
	_bss_end = .;

	. = ALIGN(4096);
	_shim_end = .;

	/DISCARD/ : {
		*(.comment)
		*(.note*)
		*(.eh_frame*)
	}
}
