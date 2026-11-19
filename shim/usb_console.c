/*
 * Minimal ChipIdea HSUSB CDC-ACM console for MSM8916 (vivo Y21L).
 *
 * Bare-metal, polled, no interrupts. LK leaves the HSUSB clocks/regulators on
 * for fastboot, so we only reset the controller into device mode. Presents a
 * CDC-ACM serial port (bulk IN EP3 / bulk OUT EP2 / interrupt IN EP1) so the
 * host sees a normal /dev/cu.usbmodem* device.
 *
 * Adapted from the register sequences in TinyUSB's ci_hs driver (MIT).
 */
#include <stdint.h>
#include "vivo.h"

/* ---- ChipIdea registers (0x78d9000 + offset) ---------------------------- */
#define CI_USBCMD           0x140
#define CI_USBSTS           0x144
#define CI_USBINTR          0x148
#define CI_FRINDEX          0x14c
#define CI_DEVICEADDR       0x154
#define CI_ENDPTLISTADDR    0x158
#define CI_PORTSC1          0x184
#define CI_OTGSC            0x1a4
#define CI_USBMODE          0x1a8
#define CI_ENDPTSETUPSTAT   0x1ac
#define CI_ENDPTPRIME       0x1b0
#define CI_ENDPTFLUSH       0x1b4
#define CI_ENDPTSTAT        0x1b8
#define CI_ENDPTCOMPLETE    0x1bc
#define CI_ENDPTCTRL(n)     (0x1c0 + (n) * 4)

#define USBCMD_RUN          (1u << 0)
#define USBCMD_RESET        (1u << 1)

#define USBSTS_USBINT       (1u << 0)
#define USBSTS_ERROR        (1u << 1)
#define USBSTS_PORTCHG      (1u << 2)
#define USBSTS_RESET        (1u << 6)

#define PORTSC_RESET        (1u << 8)
#define PORTSC_CONNECT      (1u << 0)
#define PORTSC_SPEED_SHIFT  26
#define PORTSC_SPEED_MASK   (3u << 26)

#define OTGSC_VBUS_DISCHARGE (1u << 0)
#define OTGSC_TERMINATION   (1u << 3)

#define USBMODE_DEVICE      2

#define ENDPTCTRL_TYPE_BULK (2u << 2)
#define ENDPTCTRL_TYPE_INTR (3u << 2)
#define ENDPTCTRL_ENABLE    (1u << 7)
#define ENDPTCTRL_TXRESET   (1u << 6)

/* ---- Queue heads / transfer descriptors -------------------------------- */
#define QH_BASE             0x80050000UL    /* 2 KB aligned, below shim */
#define TD_BASE             0x80051000UL

typedef struct {
    uint32_t caps;          /* maxpacket<<16 | ZLT | int_on_setup */
    uint32_t current;       /* controller-written current dTD */
    uint32_t overlay[8];    /* dTD overlay (active/token/buffers) */
    uint32_t setup[2];      /* 8-byte setup request for EP0 OUT */
    uint8_t  pad[16];
} qh_t;                     /* 64 bytes */

typedef struct {
    uint32_t next;
    uint32_t token;         /* active(bit7) | total_bytes(16..30) */
    uint32_t buf[5];
    uint16_t expected;
    uint8_t  pad[2];
} td_t;                     /* 32 bytes */

_Static_assert(sizeof(qh_t) == 64, "qh_t");
_Static_assert(sizeof(td_t) == 32, "td_t");

static volatile uint32_t * const USB = (volatile uint32_t *)VIVO_USB_BASE;
static volatile qh_t * const QH = (volatile qh_t *)QH_BASE;
static volatile td_t * const TD = (volatile td_t *)TD_BASE;

#define EP_QH(n, dir)   (&QH[(n) * 2 + (dir)])
#define EP_TD(n, dir)   (&TD[(n) * 2 + (dir)])
#define DIR_IN          1
#define DIR_OUT         0

/* ---- CDC-ACM descriptors ------------------------------------------------ */
#define VID 0x5656
#define PID 0x8916

static const uint8_t dev_desc[18] = {
    18, 1, 0x00, 0x02, 0xef, 0x02, 0x01, 64,
    VID & 0xff, VID >> 8, PID & 0xff, PID >> 8,
    0x00, 0x01, 1, 2, 3, 1,
};

static const uint8_t cfg_desc[] = {
    /* configuration */
    9, 2, 0x4b, 0x00, 2, 1, 0, 0x80, 50,
    /* IAD */
    8, 0x0b, 0, 2, 0x02, 0x02, 0x01, 0,
    /* interface 0: CDC control */
    9, 4, 0, 0, 1, 0x02, 0x02, 0x01, 0,
    5, 0x24, 0x00, 0x10, 0x01,          /* header */
    4, 0x24, 0x02, 0x02,                /* ACM */
    5, 0x24, 0x06, 0x00, 0x01,          /* union */
    5, 0x24, 0x01, 0x00, 0x01,          /* call management */
    7, 5, 0x81, 0x03, 0x10, 0x00, 0x0a, /* EP1 IN interrupt */
    /* interface 1: CDC data */
    9, 4, 1, 0, 2, 0x0a, 0x00, 0x00, 0,
    7, 5, 0x02, 0x02, 0x40, 0x00, 0x00, /* EP2 OUT bulk */
    7, 5, 0x83, 0x02, 0x40, 0x00, 0x00, /* EP3 IN bulk */
};

static const uint8_t str0[] = { 4, 3, 0x09, 0x04 };
static const uint8_t str1[] = { 8, 3, 'V', 0, 'I', 0, 'V', 0 };
static const uint8_t str2[] = { 22, 3, 'Y', 0, '2', 0, '1', 0, 'L', 0, ' ', 0,
                                'U', 0, 'S', 0, 'B', 0, 'C', 0 };

static uint8_t line_coding[7] = { 0x00, 0xc2, 0x01, 0x00, 0, 0, 8 };

/* ---- transmit ring ------------------------------------------------------ */
#define TX_RING 4096
static char tx_ring[TX_RING];
static volatile uint32_t tx_head, tx_tail;
static volatile int configured;
static volatile int tx_busy;

void usb_putc(char c)
{
    uint32_t next = (tx_head + 1) & (TX_RING - 1);
    if (next == tx_tail) return;
    tx_ring[tx_head] = c;
    tx_head = next;
}

void usb_puts(const char *s)
{
    while (*s) usb_putc(*s++);
}

void usb_hex(uint64_t v, int digits)
{
    static const char h[] = "0123456789ABCDEF";
    for (int i = 0; i < digits; i++)
        usb_putc(h[(v >> (4 * (digits - 1 - i))) & 0xf]);
}

/* ---- low-level helpers -------------------------------------------------- */
static inline uint32_t rd(uint32_t off) { return USB[off / 4]; }
static inline void wr(uint32_t off, uint32_t v) { USB[off / 4] = v; }

static void qh_init(volatile qh_t *qh, uint16_t maxp, int setup)
{
    for (int i = 0; i < 16; i++) ((volatile uint32_t *)qh)[i] = 0;
    qh->caps = ((uint32_t)maxp << 16) | (1u << 29) | (setup ? (1u << 15) : 0);
    qh->overlay[0] = 1; /* next = invalid */
}

static void td_setup(volatile td_t *td, const void *buf, uint32_t len)
{
    for (int i = 0; i < 8; i++) ((volatile uint32_t *)td)[i] = 0;
    td->next = 1;
    td->token = (1u << 7) | ((len & 0x7fffu) << 16);   /* active + total bytes */
    td->expected = (uint16_t)len;
    if (buf && len) td->buf[0] = (uint32_t)(uintptr_t)buf;
}

static void ep_open(int n, int dir, uint32_t type, uint16_t maxp)
{
    qh_init(EP_QH(n, dir), maxp, 0);
    volatile uint32_t *ctrl = &USB[CI_ENDPTCTRL(n) / 4];
    uint32_t v = type | ENDPTCTRL_ENABLE | ENDPTCTRL_TXRESET;
    *ctrl = dir ? ((*ctrl & 0xffffu) | (v << 16)) : ((*ctrl & 0xffff0000u) | v);
}

static void ep0_xfer(const void *buf, uint32_t len, int dir)
{
    td_setup(EP_TD(0, dir), buf, len);
    EP_QH(0, dir)->overlay[0] = (uint32_t)EP_TD(0, dir);
    EP_QH(0, dir)->overlay[1] = 0; /* clear active in overlay */
    __asm__ volatile("dsb sy" ::: "memory");
    wr(CI_ENDPTPRIME, 1u << (dir ? 16 : 0));
}

static void ep3_send(const void *buf, uint32_t len)
{
    td_setup(EP_TD(3, DIR_IN), buf, len);
    EP_QH(3, DIR_IN)->overlay[0] = (uint32_t)EP_TD(3, DIR_IN);
    EP_QH(3, DIR_IN)->overlay[1] = 0;
    __asm__ volatile("dsb sy" ::: "memory");
    wr(CI_ENDPTPRIME, 1u << (3 + 16));
    tx_busy = 1;
}

/* ---- EP0 control requests ----------------------------------------------- */
static void handle_setup(void)
{
    volatile uint32_t *s = QH[0].setup;
    uint8_t bm = s[0] & 0xff;
    uint8_t req = (s[0] >> 8) & 0xff;
    uint16_t val = (s[0] >> 16) & 0xffff;
    uint16_t len = (s[1] >> 16) & 0xffff;
    const uint8_t *data = 0;
    uint32_t dlen = 0;

    if ((bm & 0x60) == 0x00 && req == 0x05) { /* SET_ADDRESS */
        wr(CI_DEVICEADDR, ((uint32_t)(val & 0x7f) << 25) | (1u << 24));
        ep0_xfer(0, 0, DIR_IN);
        return;
    }
    if ((bm & 0x60) == 0x00 && req == 0x09) { /* SET_CONFIGURATION */
        configured = 1;
        ep0_xfer(0, 0, DIR_IN);
        return;
    }
    if ((bm & 0x60) == 0x00 && req == 0x06) { /* GET_DESCRIPTOR */
        switch (val >> 8) {
        case 1: data = dev_desc; dlen = sizeof(dev_desc); break;
        case 2: data = cfg_desc; dlen = sizeof(cfg_desc); break;
        case 3:
            switch (val & 0xff) {
            case 0: data = str0; dlen = sizeof(str0); break;
            case 1: data = str1; dlen = sizeof(str1); break;
            case 2: data = str2; dlen = sizeof(str2); break;
            }
            break;
        }
        if (dlen > len) dlen = len;
        ep0_xfer(data, dlen, DIR_IN);
        return;
    }
    if ((bm & 0x60) == 0x20 && req == 0x20) { /* SET_LINE_CODING */
        ep0_xfer(0, 0, DIR_OUT); /* receive 7 bytes into EP0 OUT buffer */
        return;
    }
    if ((bm & 0x60) == 0x20 && req == 0x21) { /* GET_LINE_CODING */
        ep0_xfer(line_coding, len < 7 ? len : 7, DIR_IN);
        return;
    }
    if ((bm & 0x60) == 0x20 && (req == 0x22 || req == 0x23)) {
        ep0_xfer(0, 0, DIR_IN); /* SET_CONTROL_LINE_STATE / SEND_BREAK */
        return;
    }
    /* unknown: stall EP0 */
    wr(CI_ENDPTCTRL(0), rd(CI_ENDPTCTRL(0)) | 1);
}

/* ---- public API ---------------------------------------------------------- */
void usb_console_init(void)
{
    tx_head = tx_tail = 0;
    configured = 0;
    tx_busy = 0;

    /* Reset the controller and select device mode. */
    wr(CI_USBCMD, USBCMD_RESET);
    for (volatile int i = 0; i < 100000 && (rd(CI_USBCMD) & USBCMD_RESET); i++) {}
    wr(CI_USBMODE, USBMODE_DEVICE);
    wr(CI_OTGSC, OTGSC_VBUS_DISCHARGE | OTGSC_TERMINATION);
    wr(CI_ENDPTLISTADDR, QH_BASE);
    wr(CI_USBSTS, rd(CI_USBSTS));

    /* Endpoint 0 OUT + IN, 64-byte packets; setup interrupt on OUT. */
    qh_init(EP_QH(0, DIR_OUT), 64, 1);
    qh_init(EP_QH(0, DIR_IN), 64, 0);
    volatile uint32_t *e0 = &USB[CI_ENDPTCTRL(0) / 4];
    *e0 = (*e0 & ~(1u << 16)) | ENDPTCTRL_ENABLE | ENDPTCTRL_TXRESET;
    *e0 |= (ENDPTCTRL_ENABLE | ENDPTCTRL_TXRESET) << 16;

    wr(CI_USBINTR, 0); /* polled */
    wr(CI_USBCMD, USBCMD_RUN);
    usb_puts("[USB] ChipIdea CDC-ACM console initialized\n");
}

void usb_console_poll(void)
{
    uint32_t sts = rd(CI_USBSTS);
    if (sts) wr(CI_USBSTS, sts);

    if (sts & USBSTS_RESET) {
        for (int i = 0; i < 8; i++) {
            qh_init(EP_QH(i, DIR_OUT), 64, i == 0);
            qh_init(EP_QH(i, DIR_IN), 64, 0);
        }
        volatile uint32_t *e0 = &USB[CI_ENDPTCTRL(0) / 4];
        *e0 = (ENDPTCTRL_ENABLE | ENDPTCTRL_TXRESET) |
              ((ENDPTCTRL_ENABLE | ENDPTCTRL_TXRESET) << 16);
        configured = 0;
        tx_busy = 0;
        usb_puts("[USB] bus reset\n");
    }

    if (rd(CI_ENDPTSETUPSTAT) & 1) {
        wr(CI_ENDPTSETUPSTAT, 1);
        handle_setup();
    }

    if (configured && !tx_busy && tx_head != tx_tail) {
        uint32_t n = tx_tail;
        uint32_t len = (tx_head - n) & (TX_RING - 1);
        if (len > 64) len = 64;
        ep3_send(&tx_ring[n], len);
        tx_tail = (tx_tail + len) & (TX_RING - 1);
    }

    if (tx_busy && (rd(CI_ENDPTCOMPLETE) & (1u << (3 + 16)))) {
        wr(CI_ENDPTCOMPLETE, 1u << (3 + 16));
        tx_busy = 0;
    }
}
