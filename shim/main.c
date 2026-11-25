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
extern void usb_putc(char c);
extern void usb_hex(uint64_t v, int digits);
extern void usb_console_flush(uint32_t timeout_ms);
extern uint32_t usb_console_write(const char *s, uint32_t n, uint32_t timeout_ms);
extern int usb_console_ready(void);
extern uint32_t usb_tx_state(void);
extern uint32_t usb_bus_resets, usb_ep3_recovers;
extern uint32_t usb_probe_state(uint32_t ms);
extern uint32_t usb_probe_mimic(void);
extern void usb_screen_dump(void);
extern uint32_t usb_phy_id;
extern uint32_t usb_dbg_otg_ctrl, usb_dbg_func_ctrl, usb_dbg_otgsc;
extern uint32_t usb_dbg_usbmode, usb_dbg_usbcmd, usb_dbg_portsc;
extern uint32_t usb_dbg_misc_a, usb_dbg_gencfg2;
extern void usb_peek_entry(void);
extern uint32_t usb_entry_otgsc, usb_entry_func, usb_entry_mode;
extern void (*usb_cmd_hook)(char);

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

/* Scratch word just past the ring. Whatever a boot leaves here survives the
 * reset, so the next boot can report how far the previous replay got even if
 * the transfer itself died. */
#define VIVO_SCRATCH	(VIVO_RAMOOPS_BASE + VIVO_RAMOOPS_SIZE - 16)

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

/* When set, everything written to the persistent ring is also pushed to the
 * USB console as it happens. The ring alone can only tell us where execution
 * STOPPED (the tail freezes); a live mirror shows the stop while the WDT is
 * still counting down, and distinguishes "hung here" from "reset here". */
int shim_usb_echo = 0;
static uint32_t usb_echo_n;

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
	if (shim_usb_echo) {
		usb_putc(c);
		if ((usb_echo_n++ & 0x3F) == 0)
			usb_console_poll();
	}
	volatile struct persistent_ram_buffer *buf = (volatile void *)RAMOOPS_CONSOLE;
	uint32_t sz = buf->size;
	uint32_t start = buf->start;
	if (start >= VIVO_RAMOOPS_DATA_SIZE)
		start = 0;
	buf->data[start++] = c;
	if (start == VIVO_RAMOOPS_DATA_SIZE)
		start = 0;
	if (sz < VIVO_RAMOOPS_DATA_SIZE)
		sz++;
	buf->start = start;
	buf->size = sz;
}

void ramoops_puts(const char *s)
{
	while (*s)
		ramoops_putc(*s++);
}

/* Bytes currently in the persistent record. The loader stores this at the
 * moment it hands off, so the next boot can replay just the kernel's part. */
uint32_t ramoops_size(void)
{
	if (is_qemu)
		return 0;
	return ((volatile struct persistent_ram_buffer *)RAMOOPS_CONSOLE)->size;
}

void ramoops_hex(uint64_t v, int digits)
{
	static const char hex[] = "0123456789ABCDEF";
	for (int i = 0; i < digits; i++)
		ramoops_putc(hex[(v >> (4 * (digits - 1 - i))) & 0xf]);
}

/* Push a buffer to the USB console in bounded chunks.
 *
 * usb_console_write() spins for its whole timeout waiting for the host to
 * drain the ring. Handing it 16 KB in one call with a 20 s timeout wedges the
 * gadget (and the phone resets), so cap each call and give up as soon as a
 * chunk makes no progress. */
static void usb_dump_bytes(const char *p, uint32_t n)
{
	uint32_t off = 0;

	while (off < n) {
		uint32_t chunk = n - off;
		uint32_t w;

		if (chunk > 512)
			chunk = 512;
		w = usb_console_write(p + off, chunk, 1500);
		if (w == 0)
			break;
		off += w;
	}
}

static volatile int dump_requested;

/* Host typed a printable byte on the serial port. 'D' asks for the full log. */
static void shim_usb_command(char c)
{
	if (c == 'D' || c == 'd')
		dump_requested = 1;
}

/* Replay the whole ramoops ring over USB.
 *
 * The host only opens the port after enumeration, so everything the shim
 * printed before that was sent into the void. The ring still holds it, and
 * this is how we get the complete log back. */
static void shim_dump_log(void)
{
	volatile struct persistent_ram_buffer *buf =
	    (volatile void *)RAMOOPS_CONSOLE;
	const uint32_t cap = VIVO_RAMOOPS_DATA_SIZE;
	uint32_t sz = buf->size;
	uint32_t st = buf->start;
	const char *data = (const char *)(uintptr_t)buf->data;

	if (buf->sig != RAMOOPS_SIG || sz == 0 || sz > cap) {
		usb_puts("\r\n[DUMP] no log\r\n");
		usb_console_flush(1000);
		return;
	}

	/* Keep the transfer bounded: the ring fills up with heartbeats, and
	 * pushing 260 KB through a 64-byte bulk pipe with the host possibly not
	 * reading is a good way to wedge the gadget. The tail is what matters. */
	{
		const uint32_t limit = 16384;
		if (sz > limit) {
			st = (st + (sz - limit)) % cap;
			sz = limit;
		}
	}

	usb_puts("\r\n===== SHIM LOG =====\r\n");
	if (sz < cap) {
		usb_dump_bytes(data, sz);
	} else {
		if (st >= cap)
			st = 0;
		usb_dump_bytes(data + st, cap - st);
		usb_dump_bytes(data, st);
	}
	usb_puts("\r\n===== END SHIM LOG =====\r\n");
	usb_console_flush(3000);
}

#ifdef VIVO_DUMP_PREV_RAMOOPS
/* Capture the log from the previous boot before ramoops_init() clears the
 * header. The ring is written uncached by both the shim and XNU, so it is
 * intact if the reset did not cycle the DRAM rails. */
static uint64_t boot_now(void)
{
	uint64_t v;
	__asm__ volatile("isb; mrs %0, cntvct_el0" : "=r"(v));
	return v;
}

static uint64_t boot_freq(void)
{
	uint64_t f;
	__asm__ volatile("mrs %0, cntfrq_el0" : "=r"(f));
	return f ? f : 19200000ULL;
}

static void dump_prev_ramoops(void)
{
	if (is_qemu)
		return;

	volatile struct persistent_ram_buffer *buf =
	    (volatile void *)RAMOOPS_CONSOLE;
	const uint32_t cap = VIVO_RAMOOPS_DATA_SIZE;
	uint32_t sig = buf->sig;
	uint32_t sz  = buf->size;
	uint32_t st  = buf->start;
	int valid = (sig == RAMOOPS_SIG) && sz > 0 && sz <= cap;
	const char *data = (const char *)(uintptr_t)buf->data;

	usb_console_init();

	/* Let the host enumerate the CDC-ACM device and open the port
	 * before the burst starts. Keep polling until the configuration is
	 * selected so a slow macOS probe is not mistaken for a dead PHY. */
	{
		uint64_t f = boot_freq();
		uint64_t t0 = boot_now();
		while (boot_now() - t0 < 8 * f && !usb_console_ready())
			usb_console_poll();
	}

	/* Being "configured" is not the same as the host having opened the
	 * tty. Without this settle the first few hundred bytes go into a void
	 * and the host's first read begins mid-line, which is exactly how the
	 * breadcrumb readout kept getting lost. */
	{
		uint64_t f = boot_freq();
		uint64_t t0 = boot_now();
		while (boot_now() - t0 < 5 * f)
			usb_console_poll();
	}

	/* Breadcrumbs first: this is the one datum we cannot afford to lose,
	 * and everything printed after it competes with the loader trace for
	 * the transmit ring. See VIVO_BC_PA for the cell choice. */
	{
		volatile uint64_t *bc = (volatile uint64_t *)VIVO_BC_PA;
		volatile uint64_t *ph = (volatile uint64_t *)(VIVO_BC_PA + 0x38);
		volatile uint64_t *old = (volatile uint64_t *)0x90B00000UL;

		/*
		 * One line, deliberately. The breadcrumb readout is the datum
		 * that matters and a short single line survives the USB path
		 * intact, whereas a second line printed right after it was
		 * repeatedly dropped. "ph" is early/late/keb: the per-phase
		 * slots from osfmk/arm/vivo_bc.h.
		 */
		usb_puts("BC tag "); usb_hex(bc[0], 4);
		usb_puts(" ph "); usb_hex((uint32_t)ph[0], 4);
		usb_puts("/"); usb_hex((uint32_t)ph[1], 4);
		usb_puts("/"); usb_hex((uint32_t)ph[2], 4);
		usb_puts(" args "); usb_hex(bc[1], 16);
		usb_puts(" sp "); usb_hex(bc[6], 16);
		usb_puts(" j "); usb_hex(bc[3], 4);
		usb_puts(" old "); usb_hex(old[0], 16);
		usb_puts("\r\n");
		usb_console_flush(2000);
	}

	usb_puts("===== PREVIOUS RAMOOPS =====\r\n");
	usb_puts("phy "); usb_hex(usb_phy_id, 8);
	usb_puts(usb_console_ready() ? " host=up\r\n" : " host=NO-ENUM\r\n");
	usb_console_flush(1000);

	if (!valid) {
		usb_puts("no valid previous log (sig/size mismatch)\r\n");
		usb_puts("===== END PREVIOUS RAMOOPS =====\r\n");
		usb_console_flush(3000);
		return;
	}

	usb_puts("size "); usb_hex(sz, 8);
	usb_puts(" start "); usb_hex(st, 8);
	usb_puts("\r\n");
	usb_console_flush(1000);

	/* Report where the *previous* replay stopped. A value below sz means the
	 * transfer died there rather than the log being short. */
	usb_puts("prev_dump ");
	usb_hex(*(volatile uint32_t *)VIVO_SCRATCH, 8);
	usb_puts("\r\n");
	usb_console_flush(500);
	*(volatile uint32_t *)VIVO_SCRATCH = 0;

	/* Oldest -> newest. An unwrapped ring is linear, so follow the live
	 * write cursor: if the shim faults while replaying, the panic text it
	 * appends lands in the ring and is streamed too. */
	uint32_t dumped = 0;

	if (sz < cap) {
		uint32_t off = 0;
		uint32_t stall = 0;

		/*
		 * The persistent log holds the shim's own boot trace followed by
		 * everything XNU's ramoops console wrote. Pushing all of it costs
		 * more time than the boot has, and the interesting half is the
		 * kernel's, so start at the offset the loader recorded at handoff
		 * (bc[11], see loader.c).
		 */
		{
			uint32_t xoff = (uint32_t)*(volatile uint64_t *)(VIVO_BC_PA + 0x58);
			if (xoff > 0 && xoff < sz) {
				usb_puts("--- kernel log starts at "); usb_hex(xoff, 8);
				usb_puts(" ---\r\n");
				off = xoff;
			}
		}
		while (off < cap) {
			uint32_t live = buf->size;
			uint32_t chunk, w;
			if (live > cap)
				live = cap;
			if (off >= live)
				break;
			chunk = live - off;
			/* 512 bytes per call: usb_console_write() ends with a bounded
			 * drain, so a 64-byte chunk size meant one drain per 64 bytes
			 * and the whole replay ran at a few dozen bytes a second. */
			if (chunk > 512)
				chunk = 512;
			w = usb_console_write(data + off, chunk, 4000);
			if (w == 0) {
				/*
				 * Abandoning the record on the first empty transfer is
				 * what made every replay stop at the same ~0x300 bytes
				 * and look like the loader died mid-line. The host's
				 * reader does hiccup; retry a bounded number of times
				 * before concluding the wire really is gone.
				 */
				if (++stall < 40)
					continue;
				break;
			}
			stall = 0;
			off += w;
			*(volatile uint32_t *)VIVO_SCRATCH = off;
		}
		dumped = off;
		*(volatile uint32_t *)VIVO_SCRATCH = off;
	} else {
		if (st >= cap)
			st = 0;
		usb_dump_bytes(data + st, cap - st);
		usb_dump_bytes(data, st);
		dumped = cap;
	}

	usb_puts("\r\n===== END PREVIOUS RAMOOPS =====\r\n");
	usb_puts("dump_end "); usb_hex(dumped, 8);
	usb_puts(" of ");      usb_hex(sz, 8);
	usb_puts(dumped == sz ? " COMPLETE\r\n" : " TRUNCATED\r\n");
	/*
	 * Why it stopped, in one line: `tx` is usb_tx_state() -- bit0 configured,
	 * bit1 tx_busy, then tx_head and tx_tail as 14-bit ring cursors. `rst`
	 * counts bus resets seen by the controller, `rec` counts bulk-IN
	 * transfers that had to be reclaimed. A stalled replay with rst climbing
	 * means the host is re-enumerating underneath us; with rec climbing and
	 * rst flat it means the host simply stopped issuing IN tokens.
	 */
	{
		uint32_t tx = usb_tx_state();
		usb_puts("tx ");  usb_hex(tx, 8);
		usb_puts(" rst "); usb_hex(usb_bus_resets, 8);
		usb_puts(" rec "); usb_hex(usb_ep3_recovers, 8);
		usb_puts("\r\n");
	}
	usb_console_flush(3000);

	/*
	 * Hold here and keep polling.
	 *
	 * The replay image does not need to reach XNU, and the controller can
	 * only retire one bulk packet at a time: returning to the loader now
	 * leaves the tail of the record stranded in the transmit ring, which is
	 * why a fast dump delivered only its first hundred bytes. Poll for a
	 * fixed window so the wire can catch up.
	 */
	{
		uint64_t f = boot_freq();
		uint64_t t0 = boot_now();
		while (boot_now() - t0 < 25 * f)
			usb_console_poll();
	}
}
#endif /* VIVO_DUMP_PREV_RAMOOPS */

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

	/* The panel is frozen at handoff (LK stops MDP/DSI), so the framebuffer
	 * dump below is decoration. The ring is the channel that survives a
	 * reset, so put the whole architectural fault state there as text. */
	ramoops_puts("\n[SHIM] EXCEPTION slot=");
	ramoops_hex(slot, 1);
	ramoops_puts(" el=");
	ramoops_hex(el >> 2, 1);
	ramoops_puts(" stage=");
	ramoops_puts(shim_stage);
	ramoops_puts("\n  ESR=0x");
	ramoops_hex(esr, 16);
	ramoops_puts(" FAR=0x");
	ramoops_hex(far, 16);
	ramoops_puts("\n  ELR=0x");
	ramoops_hex(elr, 16);
	ramoops_puts(" SPSR=0x");
	ramoops_hex(spsr, 16);
	ramoops_puts("\n");
	usb_console_flush(2000);

	con_clear(RED);
	con_str("PANIC", "VIVO SHIM EXCEPTION");
	con_str("STAGE", shim_stage);
	con_hex("SLOT", slot);
	con_hex("ESR", esr);
	con_hex("FAR", far);
	con_hex("ELR", elr);
	con_hex("SPSR", spsr);
	con_str("EL", (el >> 2) == 1 ? "EL1" : (el >> 2) == 2 ? "EL2" : "EL0/3");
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
	/* Keep servicing the USB gadget while we wait. Without this the EP0
	 * control transfers are never handled, enumeration stalls, and the host
	 * never creates a serial port even though the pull-up is up. */
	while (get_cntvct() - start < ticks)
		usb_console_poll();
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
	/* Mirror the ring to USB from the very first byte. A fault during the
	 * replay then announces itself live instead of freezing silently. */
	shim_usb_echo = 1;
#ifdef VIVO_DUMP_PREV_RAMOOPS
	/* Must run before ramoops_init() resets the header. */
	dump_prev_ramoops();
#endif
	/* 1. Initialize Ramoops console */
	shim_stage = "CONSOLE";
	PROGRESS(2);
	ramoops_init();
#if defined(VIVO_USB_LIVE) && !defined(VIVO_DUMP_PREV_RAMOOPS)
	/*
	 * Bring the CDC-ACM gadget up in a NORMAL boot, not just in the
	 * replay boot.
	 *
	 * Until now usb_console_init() only ever ran inside
	 * dump_prev_ramoops(), which is compiled for boot 2 alone -- so in
	 * boot 1 the controller was left exactly as LK's boot path left it,
	 * which is detached: `fastboot reboot` clears USBCMD_ATTACH on the
	 * way out. The host saw no device at all in boot 1, which is why
	 * every capture had an empty "SESSION 2".
	 *
	 * That matters because XNU's new live console (bsd/dev/
	 * op2_usb_ci.c) does not enumerate anything: it appends to an
	 * already-configured bulk-IN endpoint. It needs this to have run.
	 *
	 * The waits are shorter than the replay boot's on purpose. That boot
	 * needs the host to have OPENED the tty before it starts a 256 KB
	 * burst, or the first bytes go nowhere. This one has the whole of
	 * XNU's boot to keep writing, so it only has to reach "configured"
	 * and give the host a moment to open the port.
	 *
	 * Bounded on both counts: an absent host must cost seconds, not the
	 * boot. The shim's watchdog is the reason.
	 */
	{
		uint64_t f, t0;

		shim_stage = "USB-LIVE";
		usb_console_init();

		__asm__ volatile("mrs %0, cntfrq_el0" : "=r"(f));
		if (f == 0) f = 19200000ULL;

		t0 = get_cntvct();
		while (get_cntvct() - t0 < 6 * f && !usb_console_ready())
			usb_console_poll();

		/* The host opens the tty asynchronously after it sees the
		 * device; without this the first lines race the open(). */
		t0 = get_cntvct();
		while (get_cntvct() - t0 < f * 3 / 2)
			usb_console_poll();

		ramoops_puts(usb_console_ready()
		    ? "[SHIM] live USB console up; XNU appends to it after handoff\n"
		    : "[SHIM] live USB console NOT configured; boot 1 will be silent\n");
	}
#endif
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
#ifdef VIVO_USB_PHY_TIMING
	usb_peek_entry();
#endif
	usb_cmd_hook = shim_usb_command;
	usb_console_init();

	/* Wait for the host to enumerate and select a configuration before
	 * writing the banner; anything sent earlier is dropped. */
	{
		uint64_t f, t0;
		__asm__ volatile("mrs %0, cntfrq_el0" : "=r"(f));
		if (f == 0) f = 19200000ULL;
		t0 = get_cntvct();
		while (get_cntvct() - t0 < 8 * f && !usb_console_ready())
			usb_console_poll();
	}

	usb_puts("\r\n[VIVO-SHIM] AArch64 EL1 reached on MSM8916\r\n");
	usb_puts("EntryPC 0x"); usb_hex(entry_pc, 16); usb_puts("\r\n");
	usb_puts("FDTptr  0x"); usb_hex(fdt_addr, 16); usb_puts("\r\n");
#ifdef VIVO_USB_SCREEN
	/* Give the host a few seconds to react to the pull-up, then draw the whole
	 * bring-up state on the panel. This is the readout: no host console. */
	for (int i = 0; i < 12; i++) {
		usb_console_poll();
		delay_sec(1);
	}
	usb_screen_dump();
	ramoops_puts("[SHIM] usb screen dump drawn\n");
	poweroff_after(900);   /* hold so the panel can be photographed */
#endif
#ifdef VIVO_USB_PROBE
	/* No host console, so encode which link of the VBUS-mimic chain is broken
	 * in the one readout this device gives us: how long until PS_HOLD resets
	 * the PMIC and fastboot comes back.
	 *   bit0 ULPI 0x96 holds VBUSVLDEXT|VBUSVLDEXTSEL (write landed)
	 *   bit1 OTGSC.BSV (session actually valid)
	 *   bit2 GENCONFIG_2.SESS_VLD_CTRL_EN && USBCMD.SESS_VLD_CTRL
	 * delay = 5 + 12 * bits, so the bucket survives +/-3 s of boot jitter. */
	{
		uint32_t bits = usb_probe_mimic();
		ramoops_puts("[SHIM] usb mimic bits ");
		ramoops_hex(bits, 1);
		ramoops_puts(" misc_a 0x");
		ramoops_hex(usb_dbg_misc_a, 2);
		ramoops_puts(" otgsc 0x");
		ramoops_hex(usb_dbg_otgsc, 8);
		ramoops_puts("\n");
		poweroff_after(5 + 12 * bits);
	}
#endif
#ifdef VIVO_USB_PHY_TIMING
	/* No host console available, so encode the ULPI probe result in the one
	 * readout this device gives us: how long until PS_HOLD resets the PMIC
	 * and fastboot comes back.
	 *   ~5 s  -> PHY answered with a real ID (gadget/descriptor problem)
	 *   ~20 s -> PHY ID reads 0xffffffff (ULPI floating: no PHY clock/rail)
	 *   ~40 s -> PHY ID reads 0x00000000 (viewport/controller not clocked)
	 *   ~2 s  -> exception (see the framebuffer dump) */
	{
		uint32_t bits = 0;
		/* State as handed over by LK, before the shim touched anything:
		 * bit0: OTGSC.BSV -- VBUS session already valid at entry
		 * bit1: FUNC_CTRL out of suspend at entry
		 * bit2: USBMODE == device at entry */
		if (usb_entry_otgsc & (1u << 11))
			bits |= 1;
		if ((usb_entry_func & 0x58u) == 0)
			bits |= 2;
		if ((usb_entry_mode & 3u) == 2u)
			bits |= 4;

		ramoops_puts("[SHIM] entry bits ");
		ramoops_hex(bits, 1);
		ramoops_puts(" otgsc 0x");
		ramoops_hex(usb_entry_otgsc, 8);
		ramoops_puts(" func 0x");
		ramoops_hex(usb_entry_func, 2);
		ramoops_puts(" mode 0x");
		ramoops_hex(usb_entry_mode, 8);
		ramoops_puts("\n");
		poweroff_after(5 + 12 * bits);
	}
#endif
#if M0_POWEROFF
	shim_stage = "POWEROFF-WAIT";
#ifndef VIVO_USB_HOLD
	poweroff_after(M0_POWEROFF_SEC); /* screen goes dark => AArch64 shim executed */
#endif
#endif
	{
		uint64_t last = get_cntvct();
		for (;;) {
			usb_console_poll();
			if (dump_requested) {
				dump_requested = 0;
				shim_dump_log();
			}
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

	/*
	 * CPU feature ID registers, read here at EL1 before XNU runs.
	 *
	 * dyld/launchd died on AESE/AESMC (0x4e284887 / 0x4e2868e7), the ARMv8
	 * crypto extensions. AESE is a SIMD instruction, so an undefined-
	 * instruction trap on it means either the AES extension is absent or
	 * userspace FP/SIMD access is not enabled. ID_AA64ISAR0_EL1 settles it:
	 *   bits 7:4   AES      (0 = not implemented, 1 = AESE/AESD, 2 = +PMULL)
	 *   bits 11:8  SHA1
	 *   bits 15:12 SHA2
	 *   bits 19:16 CRC32
	 * ID_AA64PFR0_EL1 bits 19:16 is AdvSIMD, 23:20 is FP.
	 */
	{
		uint64_t isar0, pfr0;
		__asm__ volatile("mrs %0, ID_AA64ISAR0_EL1" : "=r"(isar0));
		__asm__ volatile("mrs %0, ID_AA64PFR0_EL1" : "=r"(pfr0));
		ramoops_puts("  ID_AA64ISAR0    : 0x");
		ramoops_hex(isar0, 16);
		ramoops_puts(" AES=");
		ramoops_hex((isar0 >> 4) & 0xF, 1);
		ramoops_puts(" SHA1=");
		ramoops_hex((isar0 >> 8) & 0xF, 1);
		ramoops_puts(" SHA2=");
		ramoops_hex((isar0 >> 12) & 0xF, 1);
		ramoops_puts(" CRC=");
		ramoops_hex((isar0 >> 16) & 0xF, 1);
		ramoops_puts("\n  ID_AA64PFR0     : 0x");
		ramoops_hex(pfr0, 16);
		ramoops_puts(" FP=");
		ramoops_hex((pfr0 >> 20) & 0xF, 1);
		ramoops_puts(" SIMD=");
		ramoops_hex((pfr0 >> 16) & 0xF, 1);
		ramoops_puts("\n");
	}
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
