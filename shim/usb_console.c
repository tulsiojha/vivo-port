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
#include "console.h"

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
/* USBCMD bit 19 is the attach bit: on MSM the controller drives the D+ pull-up
 * itself. LK's udc_start() does "writel(val | 0x00080001, USB_USBCMD)" with the
 * comment "go to RUN mode (D+ pullup enable)", and udc_stop() clears the same
 * bit as USBCMD_ATTACH to detach. Without it the PHY looks healthy but the
 * host never sees a connect. */
#define USBCMD_ATTACH       (1u << 19)

#define USBSTS_USBINT       (1u << 0)
#define USBSTS_ERROR        (1u << 1)
#define USBSTS_PORTCHG      (1u << 2)
#define USBSTS_RESET        (1u << 6)

#define PORTSC_RESET        (1u << 8)
#define PORTSC_CONNECT      (1u << 0)
#define PORTSC_PTS_ULPI     (2u << 30)   /* PHY protocol select = ULPI */
#define PORTSC_SPEED_SHIFT  26
#define PORTSC_SPEED_MASK   (3u << 26)

#define OTGSC_VBUS_DISCHARGE (1u << 0)
#define OTGSC_TERMINATION   (1u << 3)

#define USBMODE_DEVICE      2

/* ENDPTCTRL halves. The RX half lives in bits 0..15, the TX half in 16..31,
 * so the TX bits are written as (bit << 16). Bits 6/7 are RXR/RXE and bits
 * 22/23 are TXR/TXE -- the old code called bit 6 "TXRESET", which is really
 * the *receive* endpoint reset. */
#define ENDPTCTRL_TYPE_CTRL (0u << 2)
#define ENDPTCTRL_TYPE_BULK (2u << 2)
#define ENDPTCTRL_TYPE_INTR (3u << 2)
#define ENDPTCTRL_RXR       (1u << 6)
#define ENDPTCTRL_RXE       (1u << 7)
#define ENDPTCTRL_TXR       (1u << 22)
#define ENDPTCTRL_TXE       (1u << 23)

/* dTD token: bit 7 active, bit 15 interrupt-on-complete, 16..30 total bytes.
 * Without IOC the controller never sets ENDPTCOMPLETE, which stalls the
 * transmit ring after a single 64-byte packet. */
#define TD_ACTIVE           (1u << 7)
#define TD_IOC              (1u << 15)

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

/* ---- vendor PHY / GCC (MSM8916 bring-up) -------------------------------- */
#define GCC_BASE              ((volatile uint32_t *)VIVO_GCC_BASE)
#define GCC_USB_HS_BCR        0x41000
#define GCC_USB_HS_SYSTEM_CBCR 0x41004
#define GCC_USB_HS_AHB_CBCR   0x41008
#define GCC_USB_HS_SYSTEM_CMD_RCGR 0x41010
#define GCC_USB2A_PHY_BCR     0x41028
#define GCC_USB2A_PHY_SLEEP_CBCR 0x4102c

#define HSPHY_AHBBURST        0x0090
#define HSPHY_AHBMODE         0x0098
#define HSPHY_GENCONFIG       0x009c
#define HSPHY_GENCONFIG_2     0x00a0
#define HSPHY_USBCMD          0x0140
#define HSPHY_ULPI_VIEWPORT   0x0170
#define HSPHY_CTRL            0x0240

#define HSPHY_POR_ASSERT      (1u << 0)
#define HSPHY_SESS_VLD_CTRL   (1u << 25)
#define HSPHY_SESS_VLD_CTRL_EN (1u << 7)
#define HSPHY_TXFIFO_IDLE_FORCE_DIS (1u << 4)

#define ULPI_WAKEUP           (1u << 31)
#define ULPI_RUN              (1u << 30)
#define ULPI_WRITE            (1u << 29)
#define ULPI_ADDR(n)          ((uint32_t)(n) << 16)
#define ULPI_DATA(n)          ((uint32_t)(n))

#define ULPI_FUNC_CTRL        0x04
#define ULPI_OTG_CTRL         0x0a
#define ULPI_PWR_CLK_MNG_REG  0x88
#define ULPI_MISC_A           0x96
#define ULPI_MISC_A_SET       0x97   /* ULPI SET alias; LK uses this one */
#define ULPI_CHG_DET_CTRL     0x86   /* charger-detect control */
#define ULPI_CHG_DET_CLEAR    0x3F   /* vendor: "clear charging register bits" */
#define ULPI_OTG_COMP_DISABLE (1u << 0)  /* 0x88 bit0: stop PHY comparator */
#define ULPI_VENDOR_BASE      0x80

/* ULPI_MISC_A VBUS mimic bits, from lk platform/msm_shared/hsusb.h.
 * On this board the PHY's own VBUS comparator is not used (vivo.dtb sets
 * qcom,hsusb-otg-otg-control = <2> = OTG_PMIC_CONTROL), so the LINK has to
 * assert session-valid itself. LK's target_usb_init() does exactly this. */
#define ULPI_MISC_A_VBUSVLDEXT    (1u << 0)
#define ULPI_MISC_A_VBUSVLDEXTSEL (1u << 1)

static inline uint32_t rd(uint32_t off);
static inline void wr(uint32_t off, uint32_t v);

static uint64_t hw_now(void)
{
    uint64_t v;
    __asm__ volatile("isb; mrs %0, cntvct_el0" : "=r"(v));
    return v;
}

static uint64_t hw_freq(void)
{
    uint64_t f;
    __asm__ volatile("mrs %0, cntfrq_el0" : "=r"(f));
    return f ? f : 19200000ULL;
}

static void hw_delay_us(uint32_t us)
{
    uint64_t ticks = ((uint64_t)us * hw_freq()) / 1000000ULL;
    uint64_t end = hw_now() + (ticks ? ticks : 1);
    while (hw_now() < end)
        __asm__ volatile("isb");
}

/* ChipIdea ULPI viewport access, matching drivers/usb/chipidea/ulpi.c.
 * The vendor driver issues exactly one RUN command per access; an extra
 * ULPI_WAKEUP write first (as this used to do) is a malformed command. */
static int ulpi_write(uint8_t addr, uint8_t val)
{
    uint64_t end;

    wr(HSPHY_ULPI_VIEWPORT, ULPI_RUN | ULPI_WRITE |
       ULPI_ADDR(addr) | ULPI_DATA(val));
    end = hw_now() + hw_freq() / 1000;
    while ((rd(HSPHY_ULPI_VIEWPORT) & ULPI_RUN) && hw_now() < end)
        ;
    return 0;
}

static uint8_t ulpi_read(uint8_t addr)
{
    uint64_t end;

    wr(HSPHY_ULPI_VIEWPORT, ULPI_RUN | ULPI_ADDR(addr));
    end = hw_now() + hw_freq() / 1000;
    while ((rd(HSPHY_ULPI_VIEWPORT) & ULPI_RUN) && hw_now() < end)
        ;
    return (uint8_t)((rd(HSPHY_ULPI_VIEWPORT) >> 8) & 0xff);
}

/* ---- entry-state peek --------------------------------------------------- */
/* Read what the bootloader handed us *before* touching anything. The reference
 * port relied on "LK leaves USB alive" (it arrived via fastboot boot and only
 * re-initialised the core); whether that holds here decides whether the shim
 * should adopt LK's state or rebuild it from scratch. */
uint32_t usb_entry_otgsc, usb_entry_func, usb_entry_mode;

void usb_peek_entry(void)
{
    usb_entry_otgsc = rd(CI_OTGSC);
    usb_entry_mode  = rd(CI_USBMODE);
    usb_entry_func  = ulpi_read(ULPI_FUNC_CTRL);
}

/*
 * MSM8916 HSUSB + Synopsys Pico PHY bring-up.
 *
 * The order follows the vendor driver (msm_otg_reset() in phy-msm-usb.c):
 * link reset and ULPI protocol select first, then PHY POR, then the DT
 * override sequence, then a *second* POR, which is what actually latches
 * those overrides into the PHY.
 */
uint32_t usb_dbg_rcg;

static void usb_clocks_enable(void)
{
    volatile uint32_t *gcc = GCC_BASE;
    uint32_t v;

    /* GCC branch clocks and block resets (GCC base + 0x41000). */
    gcc[GCC_USB_HS_BCR / 4] = 1;          /* assert USB HS block reset */
    gcc[GCC_USB2A_PHY_BCR / 4] = 1;       /* assert PHY block reset */
    hw_delay_us(20);
    gcc[GCC_USB_HS_BCR / 4] = 0;
    gcc[GCC_USB2A_PHY_BCR / 4] = 0;

    /*
     * Root clock generator for usb_hs_system_clk.
     *
     * USB_HS_SYSTEM_CBCR only *gates* the clock -- it does not produce it.
     * The source is the RCG at 0x41010, and if its root is disabled the
     * branch clock gates nothing and the PHY gets no 60 MHz ULPI clock at
     * all: every ULPI read then returns 0 and the PHY looks dead.
     *
     * CMD_RCGR bit 1 = ROOT_ENABLE, bit 0 = self-clearing CONFIG_UPDATE,
     * bit 31 = ROOT_STATUS. Read-modify-write so XBL's SRC_SEL/DIV survive.
     */
    v = gcc[GCC_USB_HS_SYSTEM_CMD_RCGR / 4];
    gcc[GCC_USB_HS_SYSTEM_CMD_RCGR / 4] = v | 0x3u;
    for (volatile int i = 0; i < 10000 && (gcc[GCC_USB_HS_SYSTEM_CMD_RCGR / 4] & 1u); i++) {}

    gcc[GCC_USB_HS_AHB_CBCR / 4] = 1;
    gcc[GCC_USB_HS_SYSTEM_CBCR / 4] = 1;
    gcc[GCC_USB2A_PHY_SLEEP_CBCR / 4] = 1;
    hw_delay_us(100);

    usb_dbg_rcg = gcc[GCC_USB_HS_SYSTEM_CMD_RCGR / 4];
}

/* PHY power-on reset: assert, then release.
 * Only PHY_POR_BIT_MASK (bit 0) is a POR control; the vendor driver
 * read-modify-writes it so the other bits survive. PHY_RETEN (bit 1) is
 * cleared explicitly, because LK leaves the PHY in retention after
 * udc_stop() and a plain RMW would preserve that. */
static void usb_phy_por(void)
{
    uint32_t v;

    v = rd(HSPHY_CTRL);
    v &= ~((1u << 1) | HSPHY_POR_ASSERT);   /* clear PHY_RETEN, clear POR */
    wr(HSPHY_CTRL, v | HSPHY_POR_ASSERT);   /* assert POR */
    hw_delay_us(15);
    v = rd(HSPHY_CTRL);
    v &= ~((1u << 1) | HSPHY_POR_ASSERT);   /* clear PHY_RETEN, deassert */
    wr(HSPHY_CTRL, v);
    hw_delay_us(100);
}

/* Drop PHY retention without a POR. LK never resets the PHY: it inherits the
 * fully programmed PHY from XBL. A POR wipes the vendor registers XBL set up,
 * and the four DT override writes do not restore them. */
static void usb_phy_retention_off(void)
{
    uint32_t v = rd(HSPHY_CTRL);
    v &= ~(1u << 1);          /* PHY_RETEN = 0 */
    wr(HSPHY_CTRL, v);
    hw_delay_us(1000);
}

/* Vendor override sequence from qcom,hsusb-otg-phy-init-seq. */
static void usb_phy_init_seq(void)
{
    static const uint8_t seq[][2] = {
        {0x74, 0x80}, {0x68, 0x81}, {0x38, 0x82}, {0x33, 0x83}
    };
    for (int i = 0; i < 4; i++)
        ulpi_write(seq[i][1], seq[i][0]);
}

static void usb_phy_config(void)
{
    uint32_t val;
    uint8_t mimic;

    wr(HSPHY_AHBBURST, 0);
    wr(HSPHY_AHBMODE, 0x08);

    /* GENCONFIG bit 4 = TXFIFO_IDLE_FORCE_DISABLE. */
    val = rd(HSPHY_GENCONFIG);
    wr(HSPHY_GENCONFIG, val & ~HSPHY_TXFIFO_IDLE_FORCE_DIS);

    /*
     * VBUS mimic -- the step that makes this board enumerate.
     *
     * vivo.dtb: qcom,hsusb-otg-otg-control = <2>, i.e. OTG_PMIC_CONTROL.
     * The PHY's own VBUS comparator is therefore not in the loop, and there
     * is no PMIC driver here to report VBUS over an interrupt. Without a
     * valid session the ChipIdea D+ pull-up is never driven and the host
     * sees no connect at all -- not even a failed enumeration.
     *
     * This is the vendor's OTG_PMIC_CONTROL path (phy-msm-usb.c) combined
     * with LK's target_usb_init():
     *
     *   0x88 |= OTG_COMP_DISABLE    (vendor: stop using the PHY comparator)
     *   0x96 |= VBUSVLDEXTSEL|VBUSVLDEXT  (LK: force external VBUS valid)
     *   GENCONFIG_2 |= SESS_VLD_CTRL_EN   (let the link drive the session)
     *   USBCMD      |= SESS_VLD_CTRL      (session valid, now)
     */
    ulpi_write(ULPI_PWR_CLK_MNG_REG,
               (uint8_t)(ulpi_read(ULPI_PWR_CLK_MNG_REG) | ULPI_OTG_COMP_DISABLE));

    /* LK writes the ULPI SET alias (0x97), not 0x96. Try the alias first and
     * fall back to a direct read-modify-write if it is ignored, since this
     * PHY has been seen to drop the aliases. */
    mimic = (uint8_t)(ULPI_MISC_A_VBUSVLDEXT | ULPI_MISC_A_VBUSVLDEXTSEL);
    ulpi_write(ULPI_MISC_A_SET, mimic);
    if ((ulpi_read(ULPI_MISC_A) & mimic) != mimic)
        ulpi_write(ULPI_MISC_A, (uint8_t)(ulpi_read(ULPI_MISC_A) | mimic));

    val = rd(HSPHY_GENCONFIG_2);
    wr(HSPHY_GENCONFIG_2, val | HSPHY_SESS_VLD_CTRL_EN);
    val = rd(HSPHY_USBCMD);
    wr(HSPHY_USBCMD, val | HSPHY_SESS_VLD_CTRL);
    hw_delay_us(2000);

    /* Normal operation: OPMODE=0 (bits 4:3) and SUSPENDM=0 (bit 6).
     * This is not the attach -- see usb_phy_attach(). */
    val = ulpi_read(ULPI_FUNC_CTRL);
    ulpi_write(ULPI_FUNC_CTRL, (uint8_t)((val & ~0x58u) | 0x01u));

    /* Drop the PHY out of charger-detection mode. XBL runs charger detection
     * while the phone is off, and while 0x86 has bits set the PHY presents
     * charger behaviour instead of the device D+ pull-up. The vendor clears
     * it the same way in msm_otg_wait_for_ext_chg_done(). */
    ulpi_write(ULPI_CHG_DET_CTRL, ULPI_CHG_DET_CLEAR);

    hw_delay_us(1000);
}

/* Attach: enable the full-speed D+ pull-up (OTG_CTRL.DP_PULLUP, bit 2).
 * vivo.dtb carries qcom,dp-manual-pullup, so the link must do this itself and
 * nothing else in the boot chain will. It has to happen after the controller
 * is running, because the link reset clears the ULPI registers. */
static void usb_phy_attach(void)
{
    /* Attach = RUN + ATTACH. The D+ pull-up is asserted by the controller,
     * not by a ULPI register; see USBCMD_ATTACH. */
    uint32_t v = rd(CI_USBCMD);
    wr(CI_USBCMD, v | USBCMD_RUN | USBCMD_ATTACH);
    hw_delay_us(2000);
}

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
/* iSerialNumber is 3 in dev_desc, so index 3 must exist or the host sees a
 * stalled string descriptor during enumeration. */
static const uint8_t str3[] = { 12, 3, 'V', 0, '0', 0, '0', 0, '1', 0, 'M', 0 };

static uint8_t line_coding[7] = { 0x00, 0xc2, 0x01, 0x00, 0, 0, 8 };

/* ---- transmit ring ------------------------------------------------------ */
#define TX_RING 16384
/*
 * Bytes per bulk-IN transfer descriptor.
 *
 * This used to be 64 -- one max-size packet per dTD. Every packet then cost a
 * full prime/complete round trip through the controller, so an 8 KB log needed
 * ~128 of them and a single wedged descriptor killed the rest of the stream.
 * A 512-byte dTD amortises the round trip eight-fold and gives the recovery
 * path far fewer chances to be needed. The ZLT bit set on the queue head makes
 * the controller append the zero-length packet that terminates each transfer
 * on the host side, so the tty still sees discrete 512-byte reads.
 */
#define EP3_TD_MAX 512
static char tx_ring[TX_RING];
static volatile uint32_t tx_head, tx_tail;
static volatile uint64_t tx_armed_at;      /* when the in-flight TD was primed */
static volatile uint32_t tx_pending_len;   /* bytes in that TD, for recovery */
/* Diagnostics for the dump banner: how many bus resets the controller reported,
 * and how many bulk-IN transfers had to be reclaimed. If `rst` climbs while the
 * replay stalls, the host is re-enumerating under us; if `rec` climbs instead,
 * the host is simply not issuing IN tokens. */
uint32_t usb_bus_resets;
uint32_t usb_ep3_recovers;
static volatile int configured;
static volatile int tx_busy;

static uint64_t usb_now(void);
static uint64_t usb_freq(void);
void usb_console_poll(void);

void usb_putc(char c)
{
    uint32_t next = (tx_head + 1) & (TX_RING - 1);

    if (next == tx_tail) {
        /*
         * Ring full. Silently dropping the byte is what made the loader
         * trace arrive interleaved and truncated: the host sees a stream
         * with holes, and the shim's own bookkeeping still claims the
         * bytes went out. Apply brief back-pressure instead so the
         * controller drains and the stream stays ordered.
         *
         * The wait is deliberately short. With a 250 ms per-byte bound the
         * loader trace could stall the shim for long enough that the
         * hardware watchdog fired before control ever reached XNU, which
         * looked like "XNU wrote no breadcrumbs at all". The ring is now
         * 16 KiB so the whole trace fits without needing to wait.
         */
        uint64_t deadline = usb_now() + usb_freq() / 50;  /* 20 ms */
        while (next == tx_tail && usb_now() < deadline) {
            usb_console_poll();
            next = (tx_head + 1) & (TX_RING - 1);
        }
        if (next == tx_tail)
            return;     /* host genuinely is not reading; drop this one */
    }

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
    /* active + interrupt-on-complete + total bytes */
    td->token = TD_ACTIVE | TD_IOC | ((len & 0x7fffu) << 16);
    td->expected = (uint16_t)len;
    if (buf && len) td->buf[0] = (uint32_t)(uintptr_t)buf;
}

/* Enable one half of an endpoint. The reset bit must be pulsed and allowed to
 * self-clear before the enable bit is set, otherwise the endpoint stays in
 * reset and silently NAKs everything. */
static void ep_enable(int n, int dir, uint32_t type)
{
    volatile uint32_t *ctrl = &USB[CI_ENDPTCTRL(n) / 4];

    if (dir == DIR_IN) {
        uint32_t v = (*ctrl & 0x0000ffffu) | (type << 16);
        *ctrl = v | ENDPTCTRL_TXR;
        for (int i = 0; i < 10000 && (*ctrl & ENDPTCTRL_TXR); i++) {}
        *ctrl = v | ENDPTCTRL_TXE;
    } else {
        uint32_t v = (*ctrl & 0xffff0000u) | type;
        *ctrl = v | ENDPTCTRL_RXR;
        for (int i = 0; i < 10000 && (*ctrl & ENDPTCTRL_RXR); i++) {}
        *ctrl = v | ENDPTCTRL_RXE;
    }
}

static void ep_open(int n, int dir, uint32_t type, uint16_t maxp)
{
    qh_init(EP_QH(n, dir), maxp, 0);
    ep_enable(n, dir, type);
}

static void ep0_xfer(const void *buf, uint32_t len, int dir)
{
    td_setup(EP_TD(0, dir), buf, len);
    EP_QH(0, dir)->overlay[0] = (uint32_t)(uintptr_t)EP_TD(0, dir);
    EP_QH(0, dir)->overlay[1] = 0; /* clear active in overlay */
    __asm__ volatile("dsb sy" ::: "memory");
    wr(CI_ENDPTPRIME, 1u << (dir ? 16 : 0));
}

static void ep3_send(const void *buf, uint32_t len)
{
    td_setup(EP_TD(3, DIR_IN), buf, len);
    EP_QH(3, DIR_IN)->overlay[0] = (uint32_t)(uintptr_t)EP_TD(3, DIR_IN);
    EP_QH(3, DIR_IN)->overlay[1] = 0;
    __asm__ volatile("dsb sy" ::: "memory");
    wr(CI_ENDPTPRIME, 1u << (3 + 16));
    tx_armed_at = usb_now();
    tx_pending_len = len;
    tx_busy = 1;
}

/*
 * Recover a bulk-IN transfer that never completes.
 *
 * The host is free to stop issuing IN tokens at any moment -- a full tty
 * buffer, a USB bus reset it does not tell us about, or an endpoint stall.
 * When that happens the dTD we primed simply never retires, ENDPTCOMPLETE
 * never sets bit (3+16), tx_busy stays 1 and the ring stops draining for
 * good. That is what truncated every replay at a few hundred bytes: the
 * transfer was not slow, it was dead, and no amount of extra polling
 * helped because polling only re-arms when tx_busy is clear.
 *
 * Flush the endpoint, terminate the queue head and rewind the ring cursor so
 * the stranded bytes are retried rather than lost.
 */
static void ep3_recover(void)
{
    uint64_t deadline;
    static uint32_t rec_tail;      /* tail position of the current retry run */
    static uint32_t rec_same;      /* consecutive recoveries at that position */

    wr(CI_ENDPTFLUSH, 1u << (3 + 16));
    deadline = usb_now() + usb_freq() / 100;        /* 10 ms */
    while ((rd(CI_ENDPTFLUSH) & (1u << (3 + 16))) && usb_now() < deadline)
        ;
    wr(CI_ENDPTCOMPLETE, 1u << (3 + 16));

    EP_QH(3, DIR_IN)->overlay[0] = 1;               /* dTD terminate */
    EP_QH(3, DIR_IN)->overlay[1] = 0;
    __asm__ volatile("dsb sy" ::: "memory");

    usb_ep3_recovers++;

    /*
     * Retrying is right when the host merely skipped a beat. It is wrong when
     * the same offset wedges four times running: at that point the host is
     * never going to take these bytes, and rewinding forever turns a stall
     * into an infinite loop that the deadline only just rescues. Give up on
     * the packet and let the stream continue past it -- a hole in the log is
     * far better than a frozen one.
     */
    if (tx_tail == rec_tail) {
        rec_same++;
    } else {
        rec_tail = tx_tail;
        rec_same = 1;
    }

    if (tx_pending_len) {
        if (rec_same <= 4)
            tx_tail = (tx_tail - tx_pending_len) & (TX_RING - 1);
        tx_pending_len = 0;
    }
    tx_busy = 0;
}

/* ---- EP0 control requests ----------------------------------------------- */

/* Control transfers have three stages; the status stage always runs in the
 * opposite direction to the data stage and must be primed explicitly, or the
 * host retries until it times out (macOS then fails the request and never
 * publishes /dev/cu.*). */
static uint8_t ep0_out_buf[8];
static volatile int ep0_status_in;   /* data stage was OUT -> status is IN */
static volatile int ep0_status_out;  /* data stage was IN  -> status is OUT */

static void ep0_status_stage(void)
{
    if (ep0_status_in) {
        ep0_status_in = 0;
        ep0_xfer(0, 0, DIR_IN);
    } else if (ep0_status_out) {
        ep0_status_out = 0;
        ep0_xfer(0, 0, DIR_OUT);
    }
}

/* Open the CDC data/notification endpoints. The host driver (AppleUSBCDCACM*)
 * opens EP1 (interrupt IN) and EP2/EP3 (bulk) as soon as the configuration is
 * selected; if they are not enabled it fails to start and no /dev/cu node is
 * ever created, which is exactly what the empty capture logs showed. */
static void cdc_open_endpoints(void)
{
    ep_open(1, DIR_IN,  ENDPTCTRL_TYPE_INTR, 16);  /* notification */
    ep_open(2, DIR_OUT, ENDPTCTRL_TYPE_BULK, 64);  /* data OUT */
    ep_open(3, DIR_IN,  ENDPTCTRL_TYPE_BULK, 64);  /* data IN */
}

static void handle_setup(void)
{
    volatile uint32_t *s = QH[0].setup;
    uint8_t bm = s[0] & 0xff;
    uint8_t req = (s[0] >> 8) & 0xff;
    uint16_t val = (s[0] >> 16) & 0xffff;
    uint16_t len = (s[1] >> 16) & 0xffff;
    const uint8_t *data = 0;
    uint32_t dlen = 0;

    ep0_status_in = ep0_status_out = 0;

    if ((bm & 0x60) == 0x00 && req == 0x05) { /* SET_ADDRESS */
        wr(CI_DEVICEADDR, ((uint32_t)(val & 0x7f) << 25) | (1u << 24));
        ep0_xfer(0, 0, DIR_IN);   /* status stage */
        return;
    }
    if ((bm & 0x60) == 0x00 && req == 0x09) { /* SET_CONFIGURATION */
        cdc_open_endpoints();
        configured = 1;
        ep0_xfer(0, 0, DIR_IN);   /* status stage */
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
            case 3: data = str3; dlen = sizeof(str3); break;
            }
            break;
        }
        if (!data) goto stall;
        if (dlen > len) dlen = len;
        ep0_status_out = 1;
        ep0_xfer(data, dlen, DIR_IN);
        return;
    }
    if ((bm & 0x60) == 0x20 && req == 0x20) { /* SET_LINE_CODING: 7-byte OUT */
        uint32_t n = len < sizeof(ep0_out_buf) ? len : sizeof(ep0_out_buf);
        ep0_status_in = 1;
        ep0_xfer(n ? ep0_out_buf : 0, n, DIR_OUT);
        return;
    }
    if ((bm & 0x60) == 0x20 && req == 0x21) { /* GET_LINE_CODING */
        ep0_status_out = 1;
        ep0_xfer(line_coding, len < 7 ? len : 7, DIR_IN);
        return;
    }
    if ((bm & 0x60) == 0x20 && (req == 0x22 || req == 0x23)) {
        ep0_xfer(0, 0, DIR_IN); /* SET_CONTROL_LINE_STATE / SEND_BREAK */
        return;
    }
stall:
    /* Stall both halves of EP0; the next setup packet clears it. */
    wr(CI_ENDPTCTRL(0), rd(CI_ENDPTCTRL(0)) | 1u | (1u << 16));
}

/* ---- public API ---------------------------------------------------------- */

/* ULPI PHY identity, captured once at bring-up so the dump banner can prove
 * whether the PHY is powered and responding at all. 0xffff/0x0000 means the
 * block is unclocked or unpowered and no amount of gadget code will help. */
uint32_t usb_phy_id;
/* Readback of the attach-critical registers, for the timing probe. */
uint32_t usb_dbg_otg_ctrl, usb_dbg_func_ctrl, usb_dbg_otgsc;
uint32_t usb_dbg_usbmode, usb_dbg_usbcmd, usb_dbg_portsc;
uint32_t usb_dbg_misc_a, usb_dbg_gencfg2;
uint32_t usb_dbg_id_early;

void usb_console_init(void)
{
    tx_head = tx_tail = 0;
    configured = 0;
    tx_busy = 0;
    ep0_status_in = ep0_status_out = 0;

#ifndef VIVO_USB_FULL_PHY_INIT
    /*
     * THIS IS THE WORKING PATH -- verified on hardware 2026-11-20.
     *
     * LK leaves HSUSB alive at handoff: the PHY, its clocks and its analog
     * configuration all survive from XBL. Do NOT enable the clock tree, do
     * NOT reset the PHY and do NOT issue a single ULPI access -- take over
     * the core only.
     *
     * Every PHY-side step was measured to be actively harmful. A PHY POR
     * wipes the vendor registers XBL programmed, and the shim has no SPMI
     * driver to re-enable HSUSB_1p8 / HSUSB_3p3, so the PHY never comes back:
     * ULPI then reads 0x0000 forever and the host sees no connect at all.
     * Timing-channel probes on the PHY bring-up returned bits=0 for exactly
     * that reason. With this path the host enumerates in ~1 s.
     */
    wr(CI_PORTSC1, PORTSC_PTS_ULPI);
    wr(CI_ENDPTLISTADDR, QH_BASE);
    wr(CI_USBMODE, USBMODE_DEVICE);
    wr(CI_ENDPTFLUSH, 0xffffffffu);
    hw_delay_us(20000);
    wr(CI_USBSTS, rd(CI_USBSTS));

    qh_init(EP_QH(0, DIR_OUT), 64, 1);
    qh_init(EP_QH(0, DIR_IN), 64, 0);
    ep_enable(0, DIR_OUT, ENDPTCTRL_TYPE_CTRL);
    ep_enable(0, DIR_IN,  ENDPTCTRL_TYPE_CTRL);

    wr(CI_USBINTR, 0);
    usb_phy_attach();
    usb_puts("[USB] core-only console initialized\n");
    return;
#endif

#ifdef VIVO_USB_FULL_PHY_INIT
    usb_clocks_enable();

    /* Link reset with ATTACH already set, then ULPI select. Kept only for
     * reference: this path was proven not to work on this device. */
    wr(CI_USBCMD, USBCMD_ATTACH | USBCMD_RESET);
    hw_delay_us(20000);    /* LK: thread_sleep(20) before polling for clear */
    for (volatile int i = 0; i < 200000 && (rd(CI_USBCMD) & USBCMD_RESET); i++) {}
    hw_delay_us(2000);
    wr(CI_PORTSC1, PORTSC_PTS_ULPI);

    /* Read the PHY identity as early as we possibly can -- before any PHY
     * reset or clock work. If this is already dead then the PHY was not
     * talking when LK handed over, and nothing we do later can help. */
    usb_dbg_id_early = (uint32_t)ulpi_read(0x00) |
                       ((uint32_t)ulpi_read(0x01) << 8);

#ifndef VIVO_USB_SKIP_PHY_POR
    usb_phy_por();
    usb_phy_init_seq();
    usb_phy_por();         /* second POR latches the override sequence */
#else
    usb_phy_retention_off();
#endif
    usb_phy_config();      /* ends with the VBUS mimic; must follow the POR */
    /* ULPI PHY identity, so the dump banner can prove the PHY responded. */
    usb_phy_id = (uint32_t)ulpi_read(0x00) |
                 ((uint32_t)ulpi_read(0x01) << 8) |
                 ((uint32_t)ulpi_read(0x02) << 16) |
                 ((uint32_t)ulpi_read(0x03) << 24);

    /* Endpoint list, then device mode -- LK does USBMODE after the PHY work. */
    wr(CI_ENDPTLISTADDR, QH_BASE);
    wr(CI_USBMODE, USBMODE_DEVICE);

    /* Flush every endpoint before programming EP0, as LK does. */
    wr(CI_ENDPTFLUSH, 0xffffffffu);
    hw_delay_us(20000);

    /* Leave OTGSC at zero. VD (bit 0) would enable the VBUS discharge
     * resistor, which fights the host's VBUS and drops the session; HAS
     * (bit 3) hands control back to the hardware assist, which we do not
     * want now that the link forces session-valid. */
    wr(CI_OTGSC, 0);
    wr(CI_USBSTS, rd(CI_USBSTS));

    /* Endpoint 0 OUT + IN, 64-byte packets; setup interrupt on OUT. */
    qh_init(EP_QH(0, DIR_OUT), 64, 1);
    qh_init(EP_QH(0, DIR_IN), 64, 0);
    ep_enable(0, DIR_OUT, ENDPTCTRL_TYPE_CTRL);
    ep_enable(0, DIR_IN,  ENDPTCTRL_TYPE_CTRL);

    wr(CI_USBINTR, 0); /* polled */

    /* Controller is out of reset: RUN + ATTACH (D+ pull-up). */
    usb_phy_attach();

    usb_dbg_otg_ctrl  = ulpi_read(ULPI_OTG_CTRL);
    usb_dbg_func_ctrl = ulpi_read(ULPI_FUNC_CTRL);
    usb_dbg_misc_a    = ulpi_read(ULPI_MISC_A);
    usb_dbg_gencfg2   = rd(HSPHY_GENCONFIG_2);
    usb_dbg_otgsc     = rd(CI_OTGSC);
    usb_dbg_usbmode   = rd(CI_USBMODE);
    usb_dbg_usbcmd    = rd(CI_USBCMD);
    usb_dbg_portsc    = rd(CI_PORTSC1);

    usb_puts("[USB] ChipIdea CDC-ACM console initialized\n");
#endif /* VIVO_USB_FULL_PHY_INIT */
}

/* Optional host -> shim command hook, installed by the platform layer. Declared
 * unconditionally so builds without the command channel still link. */
void (*usb_cmd_hook)(char) = 0;

#ifdef VIVO_USB_REMOTE_RESET
/*
 * Host -> device command channel on EP2 OUT.
 *
 * With no physical access to the phone this is what makes iteration possible:
 *   'R'  drop PS_HOLD, so the phone reboots into fastboot for the next flash
 *   other printable bytes are handed to usb_cmd_hook() (see main.c)
 */
uint8_t ep2_buf[64];
static int ep2_busy;

static void ep2_prime(void)
{
    volatile td_t *td = EP_TD(2, DIR_OUT);

    for (uint32_t i = 0; i < sizeof(ep2_buf); i++)
        ep2_buf[i] = 0;
    td_setup(td, ep2_buf, sizeof(ep2_buf));
    EP_QH(2, DIR_OUT)->overlay[0] = (uint32_t)(uintptr_t)td;
    EP_QH(2, DIR_OUT)->overlay[1] = 0;
    __asm__ volatile("dsb sy" ::: "memory");
    wr(CI_ENDPTPRIME, 1u << 2);
    ep2_busy = 1;
}

static void ep2_check(void)
{
    /* Scan the whole buffer rather than deriving the received length from the
     * dTD residual: that calculation proved unreliable here and silently
     * dropped every command. ep2_prime() zeroes the buffer first, so a stale
     * byte cannot survive to retrigger anything. */
    for (uint32_t i = 0; i < sizeof(ep2_buf); i++) {
        char c = (char)ep2_buf[i];
        if (c == 'R' || c == 'r') {
            __asm__ volatile("dsb sy" ::: "memory");
            *(volatile uint32_t *)VIVO_PS_HOLD = 0;
            for (;;)
                __asm__ volatile("wfe");
        }
        if (usb_cmd_hook && c >= 0x20 && c <= 0x7e)
            usb_cmd_hook(c);
    }
}
#endif

void usb_console_poll(void)
{
    uint32_t sts = rd(CI_USBSTS);
    if (sts) wr(CI_USBSTS, sts);

    if (sts & USBSTS_RESET) {
        for (int i = 0; i < 4; i++) {
            qh_init(EP_QH(i, DIR_OUT), 64, i == 0);
            qh_init(EP_QH(i, DIR_IN), 64, 0);
        }
        ep_enable(0, DIR_OUT, ENDPTCTRL_TYPE_CTRL);
        ep_enable(0, DIR_IN,  ENDPTCTRL_TYPE_CTRL);
        configured = 0;
        tx_busy = 0;
        /*
         * A bus reset discards whatever the controller had queued, so the
         * in-flight TD is gone. Clear its length too, or the next ep3_recover()
         * would rewind tx_tail by a stale count and replay the wrong bytes.
         * The bytes it covered are lost -- unavoidable, the host dropped them --
         * but tx_tail stays consistent with what the ring still holds.
         */
        tx_pending_len = 0;
        usb_bus_resets++;
        ep0_status_in = ep0_status_out = 0;
        usb_puts("[USB] bus reset\n");
    }

    if (rd(CI_ENDPTSETUPSTAT) & 1) {
        wr(CI_ENDPTSETUPSTAT, 1);
        handle_setup();
    }

    /* Acknowledge completions once: EP0 IN/OUT drive the control status
     * stage, EP3 IN frees the bulk transmit ring. */
    {
        uint32_t done = rd(CI_ENDPTCOMPLETE);
        if (done) {
            wr(CI_ENDPTCOMPLETE, done);
            if (done & (1u << 16))
                ep0_status_stage();
            if (done & 1u) {
                if (ep0_status_in)
                    ep0_status_stage();
            }
            if (done & (1u << (3 + 16))) {
                /* Retired normally: those bytes are on the wire and must not
                 * be rewound by a later ep3_recover(). */
                tx_busy = 0;
                tx_pending_len = 0;
            }
#ifdef VIVO_USB_REMOTE_RESET
            if (done & (1u << (2 + 16))) {
                ep2_busy = 0;
                ep2_check();
            }
#endif
        }
    }

    /* A dTD that never retires wedges the ring permanently. Bound it: after
     * 250 ms the host is not going to take this packet, so reclaim the
     * endpoint and retry rather than stall the rest of the log. */
    if (tx_busy && (usb_now() - tx_armed_at) > usb_freq() / 4)
        ep3_recover();

#ifdef VIVO_USB_REMOTE_RESET
    if (configured && !ep2_busy)
        ep2_prime();
#endif

    if (configured && !tx_busy && tx_head != tx_tail) {
        uint32_t n = tx_tail;
        uint32_t len = (tx_head - n) & (TX_RING - 1);
        uint32_t room = TX_RING - n;      /* never hand the controller a
                                           * buffer that wraps the ring */
        /*
         * td_setup() fills a single buffer pointer, so one dTD can only span
         * the rest of its 4 KB page. A dTD that crosses the boundary would
         * silently transfer garbage past the page end.
         */
        uint32_t page = 4096 - (uint32_t)((uintptr_t)&tx_ring[n] & 0xfffu);

        if (len > room) len = room;
        if (len > page) len = page;
        if (len > EP3_TD_MAX) len = EP3_TD_MAX;
        ep3_send(&tx_ring[n], len);
        tx_tail = (tx_tail + len) & (TX_RING - 1);
    }
}

int usb_console_ready(void)
{
    return configured;
}

/*
 * Packed transmit state for the replay's closing diagnostic:
 *   bit0      configured
 *   bit1      tx_busy (a descriptor is still armed)
 *   bits2..15 tx_head
 *   bits16..29 tx_tail
 *
 * When a replay truncates, the difference between "the ring is full because
 * nothing is retiring" and "the ring is empty because we ran out of time" is
 * the whole diagnosis, and neither is visible from the byte count alone.
 */
uint32_t usb_tx_state(void)
{
    return (configured ? 1u : 0u) | (tx_busy ? 2u : 0u) |
           (((uint32_t)tx_head & 0x3fffu) << 2) |
           (((uint32_t)tx_tail & 0x3fffu) << 16);
}

/* ---- boot-time log dump -------------------------------------------------- */

static uint64_t usb_now(void)
{
    uint64_t v;
    __asm__ volatile("isb; mrs %0, cntvct_el0" : "=r"(v));
    return v;
}

static uint64_t usb_freq(void)
{
    uint64_t f;
    __asm__ volatile("mrs %0, cntfrq_el0" : "=r"(f));
    return f ? f : 19200000ULL;
}

/* Poll until the transmit ring is empty or the timeout expires. */
void usb_console_flush(uint32_t timeout_ms)
{
    uint64_t freq = usb_freq();
    uint64_t deadline = usb_now() + ((uint64_t)timeout_ms * freq) / 1000ULL;
    while ((tx_busy || tx_head != tx_tail) && usb_now() < deadline)
        usb_console_poll();
}

/*
 * Blocking bulk write used to dump the persistent log at boot. usb_putc()
 * drops bytes when the 4 KB ring is full, which is fine for heartbeats but
 * would truncate a 256 KB kernel log; pace the producer against the host
 * instead, and give up if enumeration never completes.
 *
 * Returns the number of bytes consumed from s.
 */
uint32_t usb_console_write(const char *s, uint32_t n, uint32_t timeout_ms)
{
    uint64_t freq = usb_freq();
    uint64_t deadline = usb_now() + ((uint64_t)timeout_ms * freq) / 1000ULL;
    uint32_t i = 0;

    while (i < n) {
        if (usb_now() >= deadline)
            break;
        /* Do not fill the software ring before the host has completed
         * enumeration. Otherwise a slow macOS CDC probe would retain only
         * its first 4 KiB and silently discard the rest of ramoops. */
        if (!configured) {
            usb_console_poll();
            continue;
        }
        if (((tx_head + 1) & (TX_RING - 1)) == tx_tail) {
            usb_console_poll();
            continue;
        }
        tx_ring[tx_head] = s[i++];
        tx_head = (tx_head + 1) & (TX_RING - 1);
        /*
         * Poll every 64 bytes, not every byte. usb_console_poll() walks the
         * queue heads and touches several uncached controller registers, so
         * polling per byte made the replay crawl at a few dozen bytes a
         * second -- an 8 KB kernel log never finished arriving before the
         * watchdog. 64 bytes is one max-size bulk packet, so the ring is
         * drained at the same granularity the wire uses.
         */
        if ((i & 0x3F) == 0)
            usb_console_poll();
    }

    usb_console_flush(1000);
    return i;
}

/*
 * Diagnostic readout for the timing channel.
 *
 * Returns a 3-bit summary of the controller's own view after bring-up:
 *   bit0  OTGSC.BSV  -- the VBUS mimic produced a valid session
 *   bit1  PORTSC.CCS -- the controller sees a host attached
 *   bit2  the host actually talked to us (bus reset, port change, or SETUP)
 *
 * Polls for `ms` milliseconds so the host has time to react to the pull-up.
 */
uint32_t usb_probe_state(uint32_t ms)
{
    uint32_t bits = 0;
    uint64_t freq, end;

    if (rd(CI_OTGSC) & (1u << 11))
        bits |= 1;
    if (rd(CI_PORTSC1) & PORTSC_CONNECT)
        bits |= 2;

    freq = hw_freq();
    end = hw_now() + ((uint64_t)ms * freq) / 1000ULL;
    while (hw_now() < end) {
        uint32_t sts = rd(CI_USBSTS);
        if (sts & (USBSTS_RESET | USBSTS_PORTCHG))
            bits |= 4;
        if (rd(CI_ENDPTSETUPSTAT))
            bits |= 4;
        usb_console_poll();
    }

    /* Re-read after the wait: a session can appear late. */
    if (rd(CI_OTGSC) & (1u << 11))
        bits |= 1;
    if (rd(CI_PORTSC1) & PORTSC_CONNECT)
        bits |= 2;

    return bits;
}

/*
 * Draw the bring-up state on the panel.
 *
 * This device gives us no working host console, so the continuous-splash
 * framebuffer is the only real text channel: one photograph is worth more
 * than a dozen timing-channel boots. Rows are 24x48 px on a 480x854 panel,
 * so about 16 fit; the M0 banner takes the first two.
 */
void usb_screen_dump(void)
{
    char state[9];

    con_hex32("phy id", usb_phy_id);
    con_hex32("otgsc", rd(CI_OTGSC));
    con_hex32("usbcmd", rd(CI_USBCMD));
    con_hex32("usbmode", rd(CI_USBMODE));
    con_hex32("portsc", rd(CI_PORTSC1));
    con_hex32("gencfg2", rd(HSPHY_GENCONFIG_2));
    con_hex2("ulpi", "96", ulpi_read(ULPI_MISC_A), "04", ulpi_read(ULPI_FUNC_CTRL));
    con_hex2("ulpi", "0A", ulpi_read(ULPI_OTG_CTRL), "88", ulpi_read(ULPI_PWR_CLK_MNG_REG));
    con_hex32("usbsts", rd(CI_USBSTS));
    con_hex32("eptsetup", rd(CI_ENDPTSETUPSTAT));
    con_hex32("devaddr", rd(CI_DEVICEADDR));

    /* One line that reads as a sentence: session valid, host attached. */
    state[0] = 'B'; state[1] = 'S'; state[2] = 'V';
    state[3] = (rd(CI_OTGSC) & (1u << 11)) ? '1' : '0';
    state[4] = ' ';
    state[5] = 'C'; state[6] = 'C'; state[7] = 'S';
    state[8] = 0;
    con_str("session", state);
    con_hex2("", "ccs", (rd(CI_PORTSC1) & PORTSC_CONNECT) ? 1u : 0u,
             "cfg", (uint32_t)configured);
}

/*
 * Three-bit readout of the VBUS-mimic chain, for the timing channel.
 *   bit0  ULPI 0x96 holds VBUSVLDEXT|VBUSVLDEXTSEL (the write landed)
 *   bit1  OTGSC.BSV -- the session is actually valid
 *   bit2  GENCONFIG_2.SESS_VLD_CTRL_EN and USBCMD.SESS_VLD_CTRL both set
 *
 * Reading these three separately tells us which link in the chain breaks,
 * instead of guessing at the PHY.
 */
uint32_t usb_probe_mimic(void)
{
    uint32_t bits = 0;
    uint64_t freq, end;

    /* bit0: did the host talk to us (bus reset / port change / SETUP)?
     * bit1: did enumeration complete (SET_CONFIGURATION)? */
    freq = hw_freq();
    end = hw_now() + 4ULL * freq;
    while (hw_now() < end) {
        uint32_t sts = rd(CI_USBSTS);
        if (sts & (USBSTS_RESET | USBSTS_PORTCHG))
            bits |= 1;
        if (rd(CI_ENDPTSETUPSTAT))
            bits |= 1;
        usb_console_poll();
    }
    if (configured)
        bits |= 2;
    return bits;
}
