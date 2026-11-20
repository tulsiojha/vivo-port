/*
 * vivo Y21L (PD1309F_EX / MSM8916) hardware constants for the boot shim.
 *
 * Every device-specific address lives here. Values marked VERIFY were
 * inherited from the MSM8994 reference and must be confirmed on hardware.
 */
#pragma once
#include <stdint.h>

/* ---- DRAM / load window ------------------------------------------------ */
#define VIVO_DRAM_BASE          0x80000000UL
#define VIVO_DRAM_SIZE          0x40000000UL    /* 1 GiB */

/* LK loads an ARM64 Image at base + text_offset (0x80000). */
#define VIVO_LK_BASE            0x80000000UL
#define VIVO_SHIM_LINK          0x80080000UL

/* Safe window for relocated XNU segments: above modem/adsp + peripheral
 * carveouts (end at 0x8c300000), below top of DRAM. */
#define VIVO_XNU_PHYS_BASE      0x90000000UL
#define VIVO_XNU_MEM_SIZE       0x30000000UL    /* 768 MiB */

/* Persistent log buffer (1 MiB below top of DRAM). */
#define VIVO_RAMOOPS_BASE       0xbff00000UL
#define VIVO_RAMOOPS_SIZE       0x00040000UL    /* 256 KiB used */
/* XNU's persistent serial driver intentionally leaves the final 2 KiB of
 * this region alone for its diagnostics. Keep this exact geometry in the
 * shim so a previous wrapped XNU log is decoded correctly. */
#define VIVO_RAMOOPS_DATA_SIZE  260000UL

/* Early-boot breadcrumb cell shared with XNU's osfmk/arm64/start.s.
 *
 * Must satisfy two constraints at once:
 *   - inside the window XNU's bootstrap tables map, physBase..physBase+memSize,
 *     or the store faults the instant the MMU comes on;
 *   - away from the kernel image and from the pmap's bootstrap structures.
 * A cell at 0x90b00000 satisfied only the first: XNU overwrote it with code
 * once it got going, which made a working MMU look like a dead one. This one
 * sits in the last mapped 2 MB block, ~750 MB above the kernel image.
 *
 * XNU accesses the same cell through the kernel mapping as
 * 0xfffffff034d00000 (virtBase + 0x2ed00000). */
#define VIVO_BC_PA              0x90000000UL

/* ---- Continuous splash framebuffer ------------------------------------ */
#define VIVO_FB_BASE            0x83000000UL    /* cont_splash_mem */
#define VIVO_FB_WIDTH           480
#define VIVO_FB_HEIGHT          854
#define VIVO_FB_STRIDE          1920            /* 480 * 4 bytes */
#define VIVO_FB_DEPTH           32

/* ---- Peripherals ------------------------------------------------------- */
#define VIVO_SDHC_HC_BASE       0x07824900UL    /* sdhci@07824000, "hc_mem" */
#define VIVO_SDHC_CORE_BASE     0x07824000UL    /* "core_mem" */
#define VIVO_TLMM_SDC1_CTL      0xfd512044UL    /* VERIFY: MSM8994 value */
#define VIVO_UART_BASE          0x78b00000UL    /* ttyHSL0, msm-lsuart */
#define VIVO_USB_BASE           0x78d9000UL     /* ChipIdea HSUSB */
#define VIVO_GCC_BASE           0x1800000UL     /* GCC (USB clocks/resets) */

#define VIVO_WDT_BASE           0x0b017000UL    /* qcom,msm-watchdog (vivo.dtb) */

/* DTB-derived (vivo.dtb):
 *   qcom,msm-imem@8600000 / restart_reason@65c  -> 0x0860065c
 *   restart@4ab000 (qcom,pshold)                -> 0x004ab000
 *   interrupt-controller@b000000 (qcom,msm-qgic2) -> GICD/GICC below
 */
#define VIVO_IMEM_RESTART       0x0860065cUL
#define VIVO_PS_HOLD            0x004ab000UL
#define VIVO_GICD_BASE          0x0b000000UL
#define VIVO_GICC_BASE          0x00b002000UL   /* 0xb002000 */
#define VIVO_RECOVERY_COOKIE    0x77665502UL

/* ---- Payload contract -------------------------------------------------- */
#define VIVO_PAYLOAD_MAGIC      "VIVOXNU1"
