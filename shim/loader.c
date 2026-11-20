/*
 * Bare-metal XNU / Darwin bootloader for vivo Y21L (MSM8916).
 *
 * Receives the FDT pointer from Little Kernel, locates the VIVOXNU01 payload
 * in the ramdisk, maps segments into the safe DRAM window (0x90000000+),
 * lays down the Apple Device Tree and xnu-4903 boot_args, and transfers control.
 */
#include <stdint.h>
#include "fdt.h"
#include "loader.h"
#include "vivo.h"

extern int is_qemu;

#define BOOT_LINE_LENGTH	256
#define PAGE_4K			0x1000UL

void ramoops_puts(const char *s);
void ramoops_putc(char c);
uint32_t ramoops_size(void);
void ramoops_hex(uint64_t val, int digits);
void usb_console_flush(uint32_t timeout_ms);

struct payload_seg {
	uint64_t vmaddr;
	uint64_t vmsize;
	uint64_t file_off;
	uint64_t file_size;
};

struct payload {
	char magic[8];
	uint32_t version;
	uint32_t nsegs;
	uint64_t virt_base;
	uint64_t entry_va;
	uint64_t adt_off;
	uint64_t adt_size;
	uint64_t kernel_end;
	uint64_t phys_base;
	uint64_t mem_size;
	char cmdline[BOOT_LINE_LENGTH];
	struct payload_seg segs[];
};

/* pexpert/pexpert/arm64/boot.h for xnu-4903 */
struct boot_video {
	uint64_t v_baseAddr;
	uint64_t v_display;
	uint64_t v_rowBytes;
	uint64_t v_width;
	uint64_t v_height;
	uint64_t v_depth;
};

struct boot_args {
	uint16_t Revision;
	uint16_t Version;
	uint32_t _pad0;
	uint64_t virtBase;
	uint64_t physBase;
	uint64_t memSize;
	uint64_t topOfKernelData;
	struct boot_video Video;
	uint32_t machineType;
	uint32_t _pad1;
	uint64_t deviceTreeP;
	uint32_t deviceTreeLength;
	char CommandLine[BOOT_LINE_LENGTH];
	uint32_t _pad2;
	uint64_t bootFlags;
	uint64_t memSizeActual;
};

_Static_assert(__builtin_offsetof(struct payload, segs) == 0x148, "payload header offset");
_Static_assert(__builtin_offsetof(struct boot_args, Video) == 40, "boot_args Video offset");
_Static_assert(__builtin_offsetof(struct boot_args, CommandLine) == 108, "boot_args CommandLine offset");
_Static_assert(sizeof(struct boot_args) == 384, "boot_args size must match xnu-4903 (384 bytes)");

/* Copy in 8-byte words */
static void copy64(uintptr_t dst, uintptr_t src, uint64_t n)
{
	volatile uint64_t *d = (volatile uint64_t *)dst;
	volatile const uint64_t *s = (volatile const uint64_t *)src;
	uint64_t words = (n + 7) / 8;
	for (uint64_t i = 0; i < words; i++)
		d[i] = s[i];
}

/* Same copy, but emits a '.' every 256 KiB.
 *
 * The MMU is still off here, so these stores are Device-nGnRnE: strongly
 * ordered, no write combining, one bus transaction each. A 6.5 MB segment is
 * therefore not instant, and without a progress trail a slow copy is
 * indistinguishable from a wedged one. */
static void copy64_traced(uintptr_t dst, uintptr_t src, uint64_t n)
{
	volatile uint64_t *d = (volatile uint64_t *)dst;
	volatile const uint64_t *s = (volatile const uint64_t *)src;
	uint64_t words = (n + 7) / 8;
	const uint64_t mark = 32768;	/* 256 KiB worth of words */

	for (uint64_t i = 0; i < words; i++) {
		d[i] = s[i];
		if (mark && (i % mark) == 0 && i)
			ramoops_putc('.');
	}
}

static void zero64(uintptr_t dst, uint64_t n)
{
	volatile uint64_t *d = (volatile uint64_t *)dst;
	uint64_t words = n / 8;
	for (uint64_t i = 0; i < words; i++)
		d[i] = 0;
}

static int magic_ok(const char *m)
{
	static const char want[] = VIVO_PAYLOAD_MAGIC;
	for (int i = 0; i < 8; i++) {
		if (m[i] != want[i])
			return 0;
	}
	return 1;
}

typedef void (*xnu_entry_t)(uint64_t boot_args_pa);

static uint64_t cntvct(void)
{
	uint64_t v;
	__asm__ volatile("isb; mrs %0, cntvct_el0" : "=r"(v));
	return v;
}

static uint64_t cntfrq(void)
{
	uint64_t f;
	__asm__ volatile("mrs %0, cntfrq_el0" : "=r"(f));
	return f ? f : 19200000ULL;
}

const char *loader_boot(uintptr_t fdt_addr)
{
	uint64_t rd_start = 0, rd_end = 0;

#if defined(VIVO_EMBED_PAYLOAD)
	rd_start = VIVO_EMBED_PAYLOAD_PA;
	rd_end = VIVO_EMBED_PAYLOAD_PA + VIVO_EMBED_PAYLOAD_SIZE;
#elif defined(VIVO_HARDCODE_INITRD)
	rd_start = 0x82000000UL;
	rd_end = 0x82000000UL + VIVO_RD_SIZE;
#else
	if (!fdt_chosen_u64(fdt_addr, "linux,initrd-start", &rd_start) ||
	    !fdt_chosen_u64(fdt_addr, "linux,initrd-end", &rd_end)) {
		return "no initrd found in FDT /chosen";
	}
#endif

	ramoops_puts("[LOADER] Found ramdisk at 0x");
	ramoops_hex(rd_start, 16);
	ramoops_puts(" .. 0x");
	ramoops_hex(rd_end, 16);
	ramoops_puts(" (");
	ramoops_hex(rd_end - rd_start, 8);
	ramoops_puts(" bytes)\n");

	const struct payload *p = (const struct payload *)rd_start;
	if (!magic_ok(p->magic)) {
		ramoops_puts("[LOADER] Payload magic mismatch: got '");
		for (int i = 0; i < 8; i++)
			ramoops_putc(p->magic[i]);
		ramoops_puts("'\n");
		return "invalid payload magic";
	}

	if (p->version != 1)
		return "unsupported payload version";

	ramoops_puts("[LOADER] Valid VIVOXNU01 payload detected!\n");
	ramoops_puts("  PhysBase   : 0x"); ramoops_hex(p->phys_base, 16); ramoops_puts("\n");
	ramoops_puts("  MemSize    : 0x"); ramoops_hex(p->mem_size, 16);  ramoops_puts("\n");
	ramoops_puts("  VirtBase   : 0x"); ramoops_hex(p->virt_base, 16); ramoops_puts("\n");
	ramoops_puts("  EntryVA    : 0x"); ramoops_hex(p->entry_va, 16);  ramoops_puts("\n");
	ramoops_puts("  Segments   : ");   ramoops_hex(p->nsegs, 2);      ramoops_puts("\n");

	uint64_t pa_of_va_base = p->phys_base - p->virt_base;

	/* Verify no overlap between ramdisk and kernel destination */
	uint64_t kernel_load_end = p->phys_base + (p->kernel_end - p->virt_base) + 0x200000;
	if (rd_end > p->phys_base && rd_start < kernel_load_end)
		return "ramdisk overlaps kernel image destination";

	/* 1. Copy segments */
	for (uint32_t i = 0; i < p->nsegs; i++) {
		const struct payload_seg *s = &p->segs[i];
		uintptr_t dst = s->vmaddr + pa_of_va_base;
		uint64_t t0 = cntvct();
		ramoops_puts("  [LOADER] Seg ");
		ramoops_hex(i, 2);
		ramoops_puts(": dst=0x");
		ramoops_hex(dst, 16);
		ramoops_puts(" sz=0x");
		ramoops_hex(s->file_size, 8);
		ramoops_puts(" ");
		copy64_traced(dst, rd_start + s->file_off, s->file_size);
		{
			uint64_t ms = (cntvct() - t0) / (cntfrq() / 1000);
			ramoops_puts(" ");
			ramoops_hex(ms, 4);
			ramoops_puts("ms\n");
		}
		if (s->vmsize > s->file_size) {
			uint64_t padded_file = (s->file_size + 7) & ~7UL;
			if (s->vmsize > padded_file)
				zero64(dst + padded_file, s->vmsize - padded_file);
		}
	}
	ramoops_puts("[LOADER] Segments relocated successfully.\n");

	/* 2. Copy Apple Device Tree behind kernel */
	uintptr_t adt_pa = p->kernel_end + pa_of_va_base;
	copy64(adt_pa, rd_start + p->adt_off, p->adt_size);
	ramoops_puts("[LOADER] ADT placed at PA 0x");
	ramoops_hex(adt_pa, 16);
	ramoops_puts(" (");
	ramoops_hex(p->adt_size, 6);
	ramoops_puts(" bytes)\n");

	/* 3. Construct boot_args (4 KB page aligned) */
	uintptr_t ba_pa = (adt_pa + p->adt_size + PAGE_4K - 1) & ~(PAGE_4K - 1);
	uintptr_t top = ba_pa + PAGE_4K;
	zero64(ba_pa, PAGE_4K);

	volatile struct boot_args *ba = (volatile struct boot_args *)ba_pa;
	ba->Revision = 2;
	ba->Version = 2;
	ba->virtBase = p->virt_base;
	ba->physBase = p->phys_base;
	ba->memSize = p->mem_size;
	ba->topOfKernelData = top;
	/* No video console.
	 *
	 * The LK continuous-splash surface sits at 0x83000000, which is outside
	 * the physmap XNU builds (physBase..physBase+memSize = 0x90000000..
	 * 0xBFF00000). Passing it as Video.v_baseAddr therefore does not give
	 * us a console: the first character PE_init_printf emits takes a
	 * translation fault on the framebuffer and the boot dies exactly there,
	 * which is why the panel only ever showed the stock vivo logo.
	 *
	 * XNU's kprintf output goes to the ramoops console instead (see
	 * pexpert/arm/pe_serial.c), which appends to the same buffer the shim
	 * writes, so the next boot replays shim trace + kernel log in order. */
	if (!is_qemu) {
		ba->Video.v_baseAddr = 0;
		ba->Video.v_display = 0;
		ba->Video.v_rowBytes = 0;
		ba->Video.v_width = 0;
		ba->Video.v_height = 0;
		ba->Video.v_depth = 0;
	} else {
		ba->Video.v_baseAddr = 0;
		ba->Video.v_display = 0;
		ba->Video.v_rowBytes = 0;
		ba->Video.v_width = 0;
		ba->Video.v_height = 0;
		ba->Video.v_depth = 0;
	}
	ba->machineType = 0;
	ba->deviceTreeP = adt_pa - pa_of_va_base; /* VA when MMU is on */
	ba->deviceTreeLength = (uint32_t)p->adt_size;

	for (int i = 0; i < BOOT_LINE_LENGTH; i++)
		ba->CommandLine[i] = p->cmdline[i];

	ba->bootFlags = 0;
	ba->memSizeActual = p->mem_size;

	ramoops_puts("[LOADER] boot_args placed at PA 0x");
	ramoops_hex(ba_pa, 16);
	ramoops_puts(", topOfKernelData = 0x");
	ramoops_hex(top, 16);
	ramoops_puts("\n");
	ramoops_puts("  Cmdline: ");
	ramoops_puts((const char *)ba->CommandLine);
	ramoops_puts("\n");

	uintptr_t entry_pa = p->entry_va + pa_of_va_base;
	ramoops_puts("[LOADER] Kernel Entry Point PA: 0x");
	ramoops_hex(entry_pa, 16);
	ramoops_puts("\n");

	/* Verify the copy really landed and mark the breadcrumb cell.
	 *
	 * The first word at the entry point must be a `b` to start_first_cpu.
	 * The scratch tag is what distinguishes the two failure shapes on the
	 * next boot: 0xAAAA means the shim's own store works but XNU never
	 * executed a single instruction; 0x1111 means XNU got as far as its
	 * first breadcrumb; anything else means the cell was clobbered by
	 * something other than the breadcrumbs.
	 *
	 * Written to the same cell the breadcrumbs use, so this doubles as a
	 * proof that the address is usable DRAM from the shim's side. */
	{
		volatile uint64_t *bc = (volatile uint64_t *)VIVO_BC_PA;
		uint32_t first = *(volatile uint32_t *)entry_pa;
		bc[0] = 0xAAAA;
		__asm__ volatile("dsb sy" ::: "memory");
		ramoops_puts("[LOADER] Entry word: 0x");
		ramoops_hex(first, 8);
		ramoops_puts(" (expect 0x140007F0), bc sentinel readback 0x");
		ramoops_hex((uint32_t)bc[0], 8);
		ramoops_puts("\n");
	}
	ramoops_puts("[LOADER] Flushing CPU caches and transferring control to Darwin/XNU...\n\n");

	/*
	 * No usb_console_flush() here. It used to be a 3 s blocking drain of the
	 * echo ring, and usb_console_poll() can spin on a controller register
	 * that never becomes ready once the host stops reading. That turned the
	 * handoff into a hang: the whole loader trace completed, the sentinel was
	 * written, and then nothing -- the watchdog reset the phone a few seconds
	 * later with j still 0. The trace is already in ramoops and the periodic
	 * polls in ramoops_putc have pushed all but the last few dozen bytes, so
	 * blocking here buys nothing and can cost the boot.
	 */

	/* Invalidate icache and synchronize pipeline */
	__asm__ volatile("dsb sy\nic iallu\ndsb sy\nisb" ::: "memory");

	/*
	 * Last store before the handoff. bc[3] is read back by the replay as
	 * "j", and it splits the two failure shapes that 0xAAAA cannot tell
	 * apart: 0xAAAA with j=0 means the loader died between the sentinel
	 * and here (the 3 s USB flush is the only thing in between), while
	 * j=0xBBBB means the branch really was taken and XNU itself never
	 * reached its first store.
	 */
	{
		volatile uint64_t *bc = (volatile uint64_t *)VIVO_BC_PA;
		bc[3] = 0xBBBB;
		/* Record where the shim's own trace ends: everything past this
		 * offset in the persistent log was written by XNU's console, so the
		 * next boot can replay just the kernel output instead of trying to
		 * push the whole (now multi-KB) record over the USB console. */
		bc[11] = ramoops_size();
		__asm__ volatile("dsb sy" ::: "memory");
	}

	/* Transfer control to XNU with boot_args in x0 */
	((xnu_entry_t)entry_pa)(ba_pa);

	return "XNU entry returned unexpectedly";
}
