#!/usr/bin/env python3
"""
Build the M0d test image: AArch32 stage0 -> TZ elexec SMC -> AArch64 shim.

Kernel image layout (all offsets from the boot.img kernel load @0x80008000):

  0x00000  switch64.bin   AArch32 stub (DTB offset word at +0x2c)
  0x78000  shim.bin       AArch64 shim (linked at 0x80080000)
  0x80000  vivo.dtb       appended DTB (patched by LK into /chosen)
"""
import os
import struct
import subprocess
import sys

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(REPO, "out")
SHIM = 0x78000          # stage0 base 0x80008000 + 0x78000 = 0x80080000
DTB_OFF = 0x80000

OBJCOPY = "/opt/homebrew/opt/llvm/bin/llvm-objcopy"


def main():
    os.makedirs(OUT, exist_ok=True)

    obj = os.path.join(OUT, "switch64.o")
    stub = os.path.join(OUT, "switch64.bin")
    subprocess.run([
        "clang", "--target=arm-none-eabi", "-march=armv8-a", "-c",
        os.path.join(REPO, "stage0", "switch64.S"), "-o", obj,
    ], check=True)
    subprocess.run([OBJCOPY, "-O", "binary", "--only-section=.text", obj, stub], check=True)

    stage0 = bytearray(open(stub, "rb").read())
    shim = open(os.path.join(OUT, "shim.bin"), "rb").read()
    dtb = open(os.path.join(REPO, "vivo.dtb"), "rb").read()
    assert dtb[:4] == b"\xd0\x0d\xfe\xed"

    # Match the stock kernel size/header so this LK accepts the image.
    stock_size = 0x7c8280
    image = bytearray(stock_size)
    image[:len(stage0)] = stage0
    image[SHIM:SHIM + len(shim)] = shim
    image[DTB_OFF:DTB_OFF + len(dtb)] = dtb

    # zImage header (as in the stock kernel) so LK accepts an AArch32 image.
    struct.pack_into("<I", image, 0x24, 0x016f2818)
    struct.pack_into("<I", image, 0x28, 0)
    struct.pack_into("<I", image, 0x2C, stock_size)  # stock zImage "end"

    # NOTE: we do NOT ask LK to append the DTB (word 0x2C is the zImage end
    # address, not a DTB offset in this layout). stage0 passes our own
    # embedded DTB pointer (0x80088000) to the AArch64 shim.

    kernel = os.path.join(OUT, "m0d-kernel.bin")
    open(kernel, "wb").write(image)
    print(f"stage0={len(stage0)}B shim={len(shim)}B dtb={len(dtb)}B "
          f"kernel={len(image)}B dtb_off=0x{DTB_OFF:x}")

    # Use the real stock ramdisk: this LK seems to reject images that look
    # too small or have an empty ramdisk.
    ramdisk = os.path.join(OUT, "stock-ramdisk.gz")

    boot = os.path.join(OUT, "vivo-m0d.img")
    subprocess.run([
        sys.executable, os.path.join(REPO, "tools", "mkbootimg.py"),
        "--header_version", "0",
        "--kernel", kernel, "--ramdisk", ramdisk,
        "--pagesize", "2048", "--base", "0x80000000",
        "--kernel_offset", "0x00008000", "--ramdisk_offset", "0x02000000",
        "--second_offset", "0x00f00000", "--tags_offset", "0x00000100",
        "--cmdline", ("console=ttyHSL0,115200,n8 androidboot.console=null "
                      "androidboot.hardware=qcom user_debug=30 msm_rtb.filter=0x3F "
                      "ehci-hcd.park=3 androidboot.bootdevice=7824900.sdhci "
                      "lpm_levels.sleep_disabled=1 "
                      "product.version=PD1309F_EX_A_1.17.2"),
        "-o", boot,
    ], check=True)

    hdr = open(boot, "rb").read(2048)
    ksz, kaddr = struct.unpack_from("<II", hdr, 8)
    assert kaddr == 0x80008000
    kdata = open(boot, "rb").read(2048 + ksz)
    assert struct.unpack_from("<I", kdata, 2048 + 0x24)[0] == 0x016f2818
    assert kdata[2048 + DTB_OFF:2048 + DTB_OFF + 4] == b"\xd0\x0d\xfe\xed"
    assert kdata[2048 + SHIM + 0x38:2048 + SHIM + 0x3C] == b"ARMd"
    print(f"DONE: {boot} ({os.path.getsize(boot)} bytes)")


if __name__ == "__main__":
    main()
