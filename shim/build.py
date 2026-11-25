#!/usr/bin/env python3
"""
Build the vivo Y21L (MSM8916) AArch64 boot shim and its Android boot image.

* compiles the bare-metal shim (start.S + C sources) with clang
* links at 0x80080000 with aarch64-linux-gnu-ld
* writes the ARM64 Image DTB offset at 0x2c and appends vivo.dtb
* packages a boot.img v0 with the device's real geometry (page 2048,
  kernel @ 0x80080000, ramdisk @ 0x82000000)

Usage:
  python3 shim/build.py                       # M0 diagnostic image
  python3 shim/build.py --payload out/payload.bin -o out/vivo-xnu.img
"""

import argparse
import os
import shutil
import struct
import subprocess
import sys

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SHIM = os.path.join(REPO, "shim")
OUT = os.path.join(REPO, "out")

SOURCES = ["start.S", "main.c", "console.c", "fdt.c", "loader.c", "sdhci.c", "usb_console.c"]
CFLAGS = [
    "-O2", "-ffreestanding", "-nostdlib", "-fno-pic",
    "-mstrict-align", "-fno-stack-protector", "-mgeneral-regs-only",
    "-Wall", "-Wextra",
]
# Optional M0 power-off delay override: VIVO_M0_SEC=5 python3 shim/build.py ...
M0_SEC = os.environ.get("VIVO_M0_SEC")
if M0_SEC:
    CFLAGS.append(f"-DM0_POWEROFF_SEC={M0_SEC}")
M0_OFF = os.environ.get("VIVO_M0_POWEROFF")
if os.environ.get("VIVO_SKIP_SDHCI"):
    CFLAGS.append("-DSKIP_SDHCI_PROBE=1")
if os.environ.get("VIVO_DUMP_RAMOOPS"):
    CFLAGS.append("-DVIVO_DUMP_PREV_RAMOOPS=1")
# Boot 1 live console: bring the CDC-ACM gadget up in a normal boot so XNU's
# op2_usb_ci.c has a configured bulk-IN endpoint to append to. Without this the
# controller is left detached by LK and boot 1 produces no USB output at all.
if os.environ.get("VIVO_USB_LIVE"):
    CFLAGS.append("-DVIVO_USB_LIVE=1")
if os.environ.get("VIVO_USB_PHY_TIMING"):
    CFLAGS.append("-DVIVO_USB_PHY_TIMING=1")
if os.environ.get("VIVO_USB_PROBE"):
    CFLAGS.append("-DVIVO_USB_PROBE=1")
if os.environ.get("VIVO_USB_SCREEN"):
    CFLAGS.append("-DVIVO_USB_SCREEN=1")
if os.environ.get("VIVO_USB_SKIP_PHY_POR"):
    CFLAGS.append("-DVIVO_USB_SKIP_PHY_POR=1")
if os.environ.get("VIVO_USB_CORE_ONLY"):
    CFLAGS.append("-DVIVO_USB_CORE_ONLY=1")
if os.environ.get("VIVO_USB_HOLD"):
    CFLAGS.append("-DVIVO_USB_HOLD=1")
if os.environ.get("VIVO_USB_REMOTE_RESET"):
    CFLAGS.append("-DVIVO_USB_REMOTE_RESET=1")
if os.environ.get("VIVO_DIAG_PROGRESS"):
    CFLAGS.append("-DVIVO_DIAG_PROGRESS=1")
if os.environ.get("VIVO_SKIP_LOADER"):
    CFLAGS.append("-DVIVO_SKIP_LOADER=1")
if os.environ.get("VIVO_SKIP_FDT"):
    CFLAGS.append("-DVIVO_SKIP_FDT=1")
if os.environ.get("VIVO_STOP_AFTER_FDT"):
    CFLAGS.append("-DVIVO_STOP_AFTER_FDT=1")
RD_SIZE = os.environ.get("VIVO_RD_SIZE")
if RD_SIZE:
    CFLAGS += ["-DVIVO_HARDCODE_INITRD=1", f"-DVIVO_RD_SIZE={RD_SIZE}"]

# Stock vivo boot.img geometry. kernel_offset is the AArch64 text_offset,
# not the ARM32 0x8000 from the stock zImage.
BOOT = {
    "pagesize": "2048",
    "base": "0x80000000",
    "kernel_offset": "0x00080000",
    "ramdisk_offset": "0x02000000",
    "second_offset": "0x00f00000",
    "tags_offset": "0x00000100",
}

CMDLINE = (
    "androidboot.hardware=qcom user_debug=31 msm_rtb.filter=0x37 "
    "ehci-hcd.park=3 lpm_levels.sleep_disabled=1 boot_cpus=0-3 "
    "loop.max_part=7 androidboot.selinux=permissive m0_hold=1"
)


def find_tool(name, fallback):
    p = shutil.which(name)
    return p if p else fallback


def main():
    ap = argparse.ArgumentParser(description="Build vivo Y21L boot shim")
    ap.add_argument("--payload", help="VIVOXNU01 payload used as the ramdisk")
    ap.add_argument("--output", default="out/vivo-m0.img")
    ap.add_argument("--dtb", default=os.path.join(REPO, "vivo.dtb"))
    args = ap.parse_args()

    # main.c deliberately defaults to the M0 power-off proof.  Keep that
    # safe diagnostic behaviour for a no-payload build, but select the
    # normal loader path automatically when a payload is supplied.  An
    # explicit environment setting always wins for diagnostic experiments.
    m0_poweroff = M0_OFF if M0_OFF is not None else (0 if args.payload else 1)
    CFLAGS.append(f"-DM0_POWEROFF={m0_poweroff}")

    # M1 payload embedded in the kernel blob at a fixed offset past the DTB.
    # LK demonstrably loads the whole kernel blob at 0x80080000 (the shim
    # runs), but does not leave the boot.img ramdisk at the header address on
    # this device, so the payload must travel with the kernel instead.
    EMBED_OFF = 0x40000
    EMBED_PA = 0x80080000 + EMBED_OFF
    payload_data = None
    if args.payload:
        payload_data = open(args.payload, "rb").read()
        CFLAGS.extend([
            "-DVIVO_EMBED_PAYLOAD=1",
            f"-DVIVO_EMBED_PAYLOAD_PA=0x{EMBED_PA:x}UL",
            f"-DVIVO_EMBED_PAYLOAD_SIZE={len(payload_data)}",
        ])

    os.makedirs(OUT, exist_ok=True)
    objs = []
    print("[1/5] Compiling shim sources...")
    for src in SOURCES:
        obj = os.path.join(OUT, src.replace(".S", ".o").replace(".c", ".o"))
        cmd = ["clang", "-target", "aarch64-none-elf"]
        if src.endswith(".c"):
            cmd += CFLAGS
        cmd += ["-I", SHIM, "-c", os.path.join(SHIM, src), "-o", obj]
        subprocess.run(cmd, check=True)
        objs.append(obj)

    ld = find_tool("aarch64-linux-gnu-ld", "ld.lld")
    elf = os.path.join(OUT, "shim.elf")
    print(f"[2/5] Linking with {ld} at 0x80080000...")
    subprocess.run([ld, "-T", os.path.join(SHIM, "shim.ld"), *objs, "-o", elf], check=True)

    objcopy = find_tool("llvm-objcopy", "/opt/homebrew/opt/llvm/bin/llvm-objcopy")
    binary = os.path.join(OUT, "shim.bin")
    subprocess.run([objcopy, "-O", "binary", elf, binary], check=True)

    raw = bytearray(open(binary, "rb").read())
    rem = len(raw) % 4096
    if rem:
        raw.extend(b"\x00" * (4096 - rem))
    shim_len = len(raw)
    struct.pack_into("<I", raw, 0x2C, shim_len)  # DTB offset for LK
    assert raw[0x38:0x3C] == b"ARM\x64", "missing ARM64 Image magic"
    assert struct.unpack_from("<Q", raw, 0x08)[0] == 0x80000, "bad text_offset"
    print(f"      shim={shim_len} bytes, dtb_offset=0x{shim_len:x}, ARM64 magic OK")

    dtb = open(args.dtb, "rb").read()
    assert dtb[:4] == b"\xd0\x0d\xfe\xed", "bad DTB magic"
    kernel_blob = bytearray(raw) + dtb
    if payload_data is not None:
        assert len(kernel_blob) <= EMBED_OFF, (
            f"shim+DTB ({len(kernel_blob):#x}) overlaps embedded payload "
            f"offset {EMBED_OFF:#x}")
        kernel_blob += b"\x00" * (EMBED_OFF - len(kernel_blob))
        kernel_blob += payload_data
    kernel = os.path.join(OUT, "shim_kernel.bin")
    with open(kernel, "wb") as f:
        f.write(kernel_blob)
    extra = f" + embedded payload @+{EMBED_OFF:#x}" if payload_data else ""
    print(f"[3/5] kernel image = {len(kernel_blob)} bytes (shim + DTB{extra})")

    # Ramdisk: the embedded copy is authoritative. LK does not leave the
    # boot.img ramdisk at the header address on this device, and duplicating
    # the payload here would overflow the 22 MB boot partition, so always
    # ship a minimal stub.
    ramdisk = os.path.join(OUT, "m0-ramdisk.bin")
    with open(ramdisk, "wb") as f:
        f.write(b"VIVOXNU1" + b"\x00" * 504)
    if not args.payload:
        print("      no payload: generated minimal M0 diagnostic ramdisk")

    boot_img = os.path.join(REPO, args.output)
    print(f"[4/5] Packaging {boot_img} ...")
    subprocess.run([
        sys.executable, os.path.join(REPO, "tools", "mkbootimg.py"),
        "--header_version", "0",
        "--kernel", kernel,
        "--ramdisk", ramdisk,
        "--pagesize", BOOT["pagesize"],
        "--base", BOOT["base"],
        "--kernel_offset", BOOT["kernel_offset"],
        "--ramdisk_offset", BOOT["ramdisk_offset"],
        "--second_offset", BOOT["second_offset"],
        "--tags_offset", BOOT["tags_offset"],
        "--cmdline", CMDLINE,
        "-o", boot_img,
    ], check=True)

    # Verify the result against the stock device layout.
    hdr = open(boot_img, "rb").read(2048)
    assert hdr[:8] == b"ANDROID!"
    ksz, kaddr, rsz, raddr = struct.unpack_from("<IIII", hdr, 8)
    assert kaddr == 0x80080000, f"kernel addr {kaddr:#x}"
    assert raddr == 0x82000000, f"ramdisk addr {raddr:#x}"
    kdata = open(boot_img, "rb").read(2048 + ksz)
    off = struct.unpack_from("<I", kdata, 2048 + 0x2C)[0]
    assert off == shim_len
    assert kdata[2048 + off:2048 + off + 4] == b"\xd0\x0d\xfe\xed"
    if payload_data is not None:
        got = kdata[2048 + EMBED_OFF:2048 + EMBED_OFF + 8]
        assert got == b"VIVOXNU1", f"embedded payload magic {got!r}"
    print(f"[5/5] Verified: kernel@0x{kaddr:08x} ramdisk@0x{raddr:08x} "
          f"dtb@0x{off:x} -> FDT magic OK"
          + (f", payload@0x{EMBED_PA:08x}" if payload_data else ""))
    print(f"DONE: {boot_img} ({os.path.getsize(boot_img)} bytes)")


if __name__ == "__main__":
    main()
