/*
 * vivo Y21L (MSM8916) Boot Shim Main Entry Point
 * Adapted from the OnePlus 2 (MSM8994) reference shim.
 */
#include <stdint.h>
#include "console.h"
#include "fdt.h"
#include "loader.h"
#include "sdhci.h"
#include "vivo.h"

/* USB CDC-ACM console */
extern void usb_console_init(void);
extern void usb_console_poll(void);
extern void usb_puts(const char *s);
extern void usb_hex(uint64_t v, int digits);

/* M0 diagnostic mode. Set to 0 for the normal loader path.
 * M0_SPIN: hold on the panel/USB console, no reset.
 * M0_POWEROFF: after a delay, deassert PS_HOLD. A phone that goes dark is
 * unambiguous proof that this (AArch64) code actually executed, independent
 * of the command-mode panel and of any log channel. */
#define M0_SPIN     0
#ifndef M0_POWEROFF
#define M0_POWEROFF 1
#endif
#ifndef M0_POWEROFF_SEC
#define M0_POWEROFF_SEC 12
#endif

#define RAMOOPS_CONSOLE	VIVO_RAMOOPS_BASE
#define RAMOOPS_SIG	0x43474244U

/* Last stage reached, shown by the exception dump so a single photo tells us
 * exactly where execution stopped. Non-static: start.S reads it by symbol. */
const char *shim_stage = "ENTRY";

#ifdef VIVO_DIAG_PROGRESS
/* Add a stage's delay to the visible logo time; the total tells us how far
 * execution got without needing any log channel. */
#define PROGRESS(n) do { shim_stage = #n; delay_sec(n); } while (0)
#else
#define PROGRESS(n) do { } while (0)
#endif

void *memcpy(void *dest, const void *src, unsigned long n)
{
	char *d = dest;
	const char *s = src;
	while (n--)
		*d++ = *s++;
	return dest;
}

void *memset(void *s, int c, unsigned long n)
{
	char *p = s;
	while (n--)
		*p++ = (char)c;
	return s;
}

struct persistent_ram_buffer {
	uint32_t sig;
	uint32_t start;
	uint32_t size;
	char data[];
};

int is_qemu = 0;

static void ramoops_init(void)
{
	if (is_qemu) return;
	volatile struct persistent_ram_buffer *buf = (volatile void *)RAMOOPS_CONSOLE;
	buf->sig = RAMOOPS_SIG;
	buf->start = 0;
	buf->size = 0;
}

void ramoops_putc(char c)
{
	if (is_qemu) {
		*(volatile uint32_t *)0x09000000UL = (uint32_t)(unsigned char)c;
		return;
	}
	volatile struct persistent_ram_buffer *buf = (volatile void *)RAMOOPS_CONSOLE;
	uint32_t sz = buf->size;
	if (sz < VIVO_RAMOOPS_SIZE - 16) {
		buf->data[sz] = c;
		buf->start = sz + 1;
		buf->size = sz + 1;
	}
}

void ramoops_puts(const char *s)
{
	while (*s)
		ramoops_putc(*s++);
}

void ramoops_hex(uint64_t v, int digits)
{
	static const char hex[] = "0123456789ABCDEF";
	for (int i = 0; i < digits; i++)
		ramoops_putc(hex[(v >> (4 * (digits - 1 - i))) & 0xf]);
}

static inline uint32_t get_current_el(void)
{
	uint64_t el;
	__asm__ volatile("mrs %0, CurrentEL" : "=r"(el));
	return (uint32_t)(el >> 2);
}

static inline uint64_t get_cntvct(void)
{
	uint64_t val;
	__asm__ volatile("isb; mrs %0, cntvct_el0" : "=r"(val));
	return val;
}

static void delay_sec(uint32_t sec)
{
	if (is_qemu) return;
	uint64_t start = get_cntvct();
	uint64_t ticks = (uint64_t)sec * 19200000ULL;
	while (get_cntvct() - start < ticks) {
		__asm__ volatile("isb");
	}
}

static int str_contains(const char *haystack, const char *needle)
{
	for (int i = 0; haystack[i] != '\0'; i++) {
		int j = 0;
		while (needle[j] != '\0' && haystack[i + j] == needle[j])
			j++;
		if (needle[j] == '\0')
			return 1;
	}
	return 0;
}

static void watchdog_arm(uint32_t seconds)
{
	if (is_qemu) return;
	volatile uint32_t *wdt = (volatile uint32_t *)VIVO_WDT_BASE;
	uint32_t ticks = seconds * 32765U;
	wdt[0x10 / 4] = ticks;                  /* WDT0_BARK_TIME */
	wdt[0x14 / 4] = ticks + (5U * 32765U);  /* WDT0_BITE_TIME (+5s) */
	wdt[0x08 / 4] = 1;                     /* WDT0_EN */
	wdt[0x04 / 4] = 1;                     /* WDT0_RST */
	__asm__ volatile("dmb sy" ::: "memory");
	ramoops_puts("[SHIM] Hardware Watchdog armed (bite timeout = ");
	ramoops_hex(seconds + 5, 2);
	ramoops_puts("s (watchdog)\n");
}

static void reset_to_recovery(void)
{
	if (is_qemu) {
		ramoops_puts("\n[SHIM] QEMU execution halted.\n");
		for (;;) __asm__ volatile("wfi");
	}
	ramoops_puts("\n[SHIM] Setting restart_reason to RECOVERY...\n");
	/* Write recovery reboot cookie to IMEM restart_reason */
	*(volatile uint32_t *)VIVO_IMEM_RESTART = VIVO_RECOVERY_COOKIE;

	ramoops_puts("[SHIM] Deasserting PS_HOLD for PMIC reset...\n");
	*(volatile uint32_t *)VIVO_PS_HOLD = 0;
	for (;;)
		__asm__ volatile("wfe");
}

/* Called from the assembly exception vectors in start.S. Paints the last
 * stage plus the architectural fault state on the splash framebuffer. */
__attribute__((noreturn)) void shim_panic_dump(uint64_t slot, uint64_t esr,
                                               uint64_t far, uint64_t elr)
{
	uint64_t spsr;
	uint64_t el;
	__asm__ volatile("mrs %0, spsr_el1" : "=r"(spsr));
	__asm__ volatile("mrs %0, CurrentEL" : "=r"(el));

	con_clear(RED);
	con_str("PANIC", "VIVO SHIM EXCEPTION");
	con_str("STAGE", shim_stage);
	con_hex("SLOT", slot);
	con_hex("ESR", esr);
	con_hex("FAR", far);
	con_hex("ELR", elr);
	con_hex("SPSR", spsr);
	con_str("EL", (el >> 2) == 1 ? "EL1" : (el >> 2) == 2 ? "EL2" : "EL0/3");
	ramoops_puts("[SHIM] EXCEPTION: see framebuffer dump.\n");
	/* Timing readout: reset after 2 s so the logo duration proves an
	 * exception happened (the panel itself never repaints). */
	{
		uint64_t f;
		__asm__ volatile("mrs %0, cntfrq_el0" : "=r"(f));
		if (!f) f = 19200000ULL;
		uint64_t s = get_cntvct();
		while (get_cntvct() - s < 2 * f)
			__asm__ volatile("isb");
		__asm__ volatile("dsb sy" ::: "memory");
		*(volatile uint32_t *)VIVO_PS_HOLD = 0;
	}
	for (;;)
		__asm__ volatile("wfe");
}

/* Deassert PS_HOLD after a delay. The PMIC powers the phone off, which is
 * visible even when the command-mode panel never repaints. Used as the M0
 * execution proof: a screen that goes dark means THIS code ran. */
static void poweroff_after(uint32_t seconds)
{
	uint64_t freq;
	__asm__ volatile("mrs %0, cntfrq_el0" : "=r"(freq));
	if (freq == 0)
		freq = 19200000ULL;
	uint64_t start = get_cntvct();
	uint64_t ticks = (uint64_t)seconds * freq;
	while (get_cntvct() - start < ticks)
		__asm__ volatile("isb");
	ramoops_puts("[SHIM] Deasserting PS_HOLD (power-off proof).\n");
	__asm__ volatile("dsb sy" ::: "memory");
	*(volatile uint32_t *)VIVO_PS_HOLD = 0;
	for (;;)
		__asm__ volatile("wfe");
}

void shim_main(uint64_t fdt_addr, uint64_t entry_pc)
{
	/* QEMU lives in 0x40000000..0x4fffffff; the real device enters at
	 * 0x80080000 and must NOT be mistaken for QEMU. */
	is_qemu = (entry_pc >= 0x40000000UL && entry_pc < 0x50000000UL);
	/* 1. Initialize Ramoops console */
	shim_stage = "CONSOLE";
	PROGRESS(2);
	ramoops_init();
	ramoops_puts("\n=======================================================\n");
	ramoops_puts("  [VIVO-Y21L-SHIM] MSM8916 Boot Stage Active\n");
	ramoops_puts("=======================================================\n");

	/* Visible proof of AArch64 entry on the continuous-splash panel.
	 * This is the primary M0 readout (no adb / serial required). */
	con_clear(DARK_BLUE);
	con_str("SHIM", "VIVO-Y21L MSM8916 ACTIVE");
	con_str("STATE", "AArch64 EL1 reached");
#ifdef VIVO_SKIP_FDT
	shim_stage = "NO-FDT";
	poweroff_after(3);   /* proves console setup works before FDT */
#endif
#if M0_SPIN || M0_POWEROFF
	ramoops_puts("[SHIM] M0 diag: USB console, no FDT access.\n");
	shim_stage = "USB";
	usb_console_init();
	usb_puts("\r\n[VIVO-SHIM] AArch64 EL1 reached on MSM8916\r\n");
	usb_puts("EntryPC 0x"); usb_hex(entry_pc, 16); usb_puts("\r\n");
	usb_puts("FDTptr  0x"); usb_hex(fdt_addr, 16); usb_puts("\r\n");
#if M0_POWEROFF
	shim_stage = "POWEROFF-WAIT";
	poweroff_after(M0_POWEROFF_SEC); /* screen goes dark => AArch64 shim executed */
#endif
	{
		uint64_t last = get_cntvct();
		for (;;) {
			usb_console_poll();
			if (get_cntvct() - last > 19200000ULL) {
				last = get_cntvct();
				usb_puts("[VIVO-SHIM] heartbeat\r\n");
			}
		}
	}
#endif

	uint32_t el = get_current_el();
	ramoops_puts("  Actual Entry PC : 0x");
	ramoops_hex(entry_pc, 16);
	ramoops_puts("\n  CurrentEL       : EL");
	ramoops_putc('0' + el);
	ramoops_puts("\n  FDT Pointer (x0): 0x");
	ramoops_hex(fdt_addr, 16);
	ramoops_puts("\n");
	con_hex("EntryPC", entry_pc);
	con_hex("FDTptr ", fdt_addr);

	shim_stage = "FDT";
	PROGRESS(3);
	uint32_t fdt_magic = *(volatile uint32_t *)fdt_addr;
	ramoops_puts("  FDT Header Magic: 0x");
	ramoops_hex(__builtin_bswap32(fdt_magic), 8);
	ramoops_puts("\n");
	con_hex("FDTmagic", __builtin_bswap32(fdt_magic));
#ifdef VIVO_STOP_AFTER_FDT
	shim_stage = "AFTER-FDT";
	poweroff_after(3);
#endif

	/* 2. Check for VIVOXNU01 payload in ramdisk */
	shim_stage = "PAYLOAD";
	PROGRESS(4);
	uint64_t rd_start = 0, rd_end = 0;
#if defined(VIVO_EMBED_PAYLOAD)
	/* Payload travels inside the kernel blob at a fixed offset, so its
	 * address does not depend on LK's ramdisk placement. */
	rd_start = VIVO_EMBED_PAYLOAD_PA;
	rd_end = VIVO_EMBED_PAYLOAD_PA + VIVO_EMBED_PAYLOAD_SIZE;
#elif defined(VIVO_HARDCODE_INITRD)
	rd_start = 0x82000000UL;
	rd_end = 0x82000000UL + VIVO_RD_SIZE;
#endif
	if (
#if defined(VIVO_EMBED_PAYLOAD) || defined(VIVO_HARDCODE_INITRD)
	    1
#else
	    fdt_chosen_u64(fdt_addr, "linux,initrd-start", &rd_start) &&
	    fdt_chosen_u64(fdt_addr, "linux,initrd-end", &rd_end)
#endif
	    ) {
		ramoops_puts("  Initrd Start    : 0x");
		ramoops_hex(rd_start, 16);
		ramoops_puts("\n  Initrd End      : 0x");
		ramoops_hex(rd_end, 16);
		ramoops_puts(" (Length: ");
		ramoops_hex(rd_end - rd_start, 8);
		ramoops_puts(" bytes)\n");

		const char *magic = (const char *)rd_start;
		if (magic[0] == 'V' && magic[1] == 'I' && magic[2] == 'V' &&
		    magic[3] == 'O' && magic[4] == 'X' && magic[5] == 'N' &&
		    magic[6] == 'U' && magic[7] == '1') {
			if (!is_qemu) {
				/* Arm the recovery cookie so any reset lands in TWRP */
				*(volatile uint32_t *)VIVO_IMEM_RESTART = VIVO_RECOVERY_COOKIE;

				const char *cmdline = (const char *)(rd_start + 0x48);
				if (str_contains(cmdline, "wdt=1") || str_contains(cmdline, "wdt_en=1")) {
					watchdog_arm(30);
				} else {
					ramoops_puts("[SHIM] Hardware Watchdog disabled (prevents PMIC emergency latch off)\n");
				}
			}

			con_str("PAYLOAD", "VIVOXNU1 FOUND");

			/* Bare-metal eMMC / SDHCI Probe. Skip for the M1 loader
			 * test: an unclocked SDHCI can hang forever. */
#ifndef SKIP_SDHCI_PROBE
			shim_stage = "SDHCI";
			sdhci_probe();
#endif

#ifdef VIVO_SKIP_LOADER
			shim_stage = "PAYLOAD-OK";
			poweroff_after(3);   /* proves payload detection worked */
#endif
			shim_stage = "LOADER";
			PROGRESS(5);
			ramoops_puts("\n[SHIM] Initiating Darwin/XNU payload boot sequence...\n");
			const char *err = loader_boot(fdt_addr);
			ramoops_puts("\n[SHIM] loader_boot error: ");
			ramoops_puts(err);
			ramoops_puts("\n");
			con_str("LOADERR", err);
		} else {
			ramoops_puts("  Ramdisk payload : (no VIVOXNU01 header)\n");
		}
	} else {
		ramoops_puts("  No ramdisk present in /chosen.\n");
	}

	char cmdline[256];
	if (fdt_chosen_str(fdt_addr, "bootargs", cmdline, sizeof(cmdline))) {
		ramoops_puts("  Bootargs        : ");
		ramoops_puts(cmdline);
		ramoops_puts("\n");
	}

	/* 3. Comprehensive FDT Dump (/memory, /reserved-memory, /cpus) */
	fdt_dump_all(fdt_addr);

	/* 4. Diagnostic hold or safe reboot to TWRP */
	if (str_contains(cmdline, "m0_hold=1")) {
		ramoops_puts("\n[SHIM] m0_hold=1: holding (no reset).\n");
		con_str("HOLD", "M0 DIAGNOSTIC HOLD");
		for (;;)
			__asm__ volatile("wfe");
	}
	ramoops_puts("\n[SHIM] Rebooting into TWRP Recovery...\n");
	delay_sec(5);
	reset_to_recovery();
}
