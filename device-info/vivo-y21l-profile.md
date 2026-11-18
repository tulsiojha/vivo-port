# vivo Y21L (PD1309F) — device profile for the iOS 12 port

Collected over adb serial c25ac45b on 2026-11-06. Not in git.

## Device
- Model: vivo Y21L, board/device Y21L, product PD1309F_EX (DTS: `vivo,product-model`)
- DTB: `vivo.dtb` in repo root, model "Qualcomm Technologies, Inc. MSM 8916 MTP - PD1309F_EX",
  compatible "qcom,msm8916-mtp","qcom,msm8916","qcom,mtp", msm-id 0xce/0xf8/0xf9/0xfa, board-id <8 13>
- Android: 5.1.1 LMY47V, user build (ro.secure=1, ro.debuggable=0), no root
- Kernel: Linux 3.10.49-gfd3dec819 (gcc 4.8), #1 SMP PREEMPT Thu Dec 13 17:45:58 CST 2018
- cmdline (DTS /chosen): sched_enable_hmp=1
- Bootloader: fastboot prints `product: MSM8916`, bootloader is unlocked.

## SoC
- MSM8916, 4x Cortex-A53 (CPU part 0xd03), ARMv8-A but Android userland is armeabi-v7a only
- Adreno 306 (kgsl-3d0 @0x1c00000); Venus @0x1de0000; WCNSS WiFi/BT (a000000.qcom,wcnss-wlan,
  pronto @0x21b000); no 64-bit kernel has ever been shipped on this device
- RAM: 920,996 kB MemTotal (~1 GB)

## Storage (eMMC, sdhci-msm)
- bootdevice 7824900.sdhci (sdhc1, 8-bit); sdhc2 @0x7864900 is the SD slot
- mmcblk0 = 15,267,840 KiB (~14.6 GiB)
  - p1 65536K, p2 1K, p3 8K, p4-p11 512K each, p12/p13/p15 1536K, p14 32K, p16 16K,
    p17/p18 10240K, p19/p20/p21 65536K, p22 8192K, p23 3145728K (system),
    p24 153600K, p25 32768K, p26 1024K, p27/p28 512K, p29 65536K, p30/p31 10240K,
    p32 10240K, p33 11509743K (userdata), rpmb 4096K
- mounts: system ext4 ro (p23), oem ext4 ro, userdata ext4 rw (p33), cache, persist, modem vfat
- ro.frp.pst = /dev/block/bootdevice/by-name/config

## Display
- Panel: "tmnt35510s fwvga command mode dsi panel" (NT35510S), 480x854 (0x1e0 x 0x356), 60 Hz,
  command-mode DSI; fb0 name mdssfb_90000, stride 1920 B, 32 bpp, virtual 480x1708 (double buffer)
- MDSS MDP @0x1a00000, DSI ctrl @0x1a98000 (PHY @0x1a98500, mmss_misc @0x193e000)
- Backlight: PWM (bl_ctrl_pwm, bank 0), /sys/class/leds/lcd-backlight max 255
- Android: 480x854 @ 240 dpi

## Input
- Touch: Synaptics RMI4 "synaptics_3202" @ i2c-5 addr 0x20; IRQ GPIO 0x48/13 (77), reset 0x48/12 (76);
  display coords 0..0x437 x 0..0x77f (touch IC config covers multiple panels)
- Keys: qpnp_pon (PM8916 PON) + gpio-keys
- Sensors on i2c-0: lis3dh, yas533 mag, TMD2771 light/prox

## PMIC / power
- SPMI PM8916 (spmi@200f000); SMB358 charger @ i2c-4 0x57; BMS; smb-dc; usb
- Battery: Li-ion, 3.7 V, present

## USB
- ChipIdea HS USB OTG @0x78d9000 ("qcom,hsusb-otg", phy type 2, mode 3, otg control 2) — NOT DWC3
- USB BAM @0x78c4000 (not needed for device mode)
- UART: 78b0000.serial

## I2C buses
- i2c-0 (78b6000): sensors; i2c-3 (78b7000): flash LED; i2c-4 (78b8000): SMB358;
  i2c-5 (78b9000): touch; i2c-6 (78ba000)

## Bring-up channels (extracted from vivo.dtb, 2026-11-06)

### USB device mode (chosen logging channel)
- `usb@78d9000`, compatible `qcom,hsusb-otg`, core reg <0x78d9000 0x400>.
  SDIO/PHY via ULPI vendor regs; DT phy-init-seq: write 0x74/0x80, 0x68/0x81,
  0x38/0x82, 0x33/0x83 (reg/value pairs over the ULPI viewport).
- Mode context: `qcom,hsusb-otg-mode = <3>` (peripheral), `qcom,dp-manual-pullup`.
- Clocks (GCC #clock-cells phandle 0x42): iface_clk, core_clk, sleep_clk + XO.
  Regulators: HSUSB_1p8 / HSUSB_3p3 (PMIC LDOs; LK keeps them on for fastboot).
  USB BAM @0x78c4000 exists but is for ADB/fastboot only - not needed.
- Interrupts: GIC SPI 0x86 (core), 0x8c (async). GICv2 @0x12400000 (TZ may
  restrict some GIC CPU interface access from NS EL1).

### UART (probably not reachable in hardware)
- `serial@78b0000` = serial0 = ttyHSL0 (kernel console), plain LSUART
  (msm-lsuart), core+iface clocks from GCC; pins GPIO4 (TX) / GPIO5 (RX),
  pin-func 2 = BLSP1 UART2 (pmx-uartconsole). No external connector documented.

### eMMC (SDHCI)
- `sdhci@07824000`: SDHCI regs @0x7824900 (0x11c), SDCC wrapper @0x7824000
  (0x800); 8-bit, HS200 1.8V; irqs GIC SPI 0x7b, 0x8a; iface/core clocks GCC;
  clock rates up to 0x0a988e10 (177.6 MHz).

### AArch64 entry state (after QSEE elexec)
- EL1, AArch64, MMU off, x0 = dtb physical (0x8f... tags from LK; LK passes
  tags_phys, the DTB is embedded in the boot.img dt area loaded to 0x... -
  verify which pointer we receive).
