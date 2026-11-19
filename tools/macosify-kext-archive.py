#!/usr/bin/env python3
"""Retag iOS Mach-O objects in a kext archive as macOS.

The xnu-4903 tree ships lib/libcc_kext.a and lib/libfirehose_kernel.a built
for iOS. Modern ld64 refuses to link iOS objects into a macOS-targeted kernel,
so produce a thin arm64 copy whose platform load commands say macOS. The
kernel is bare-metal; only the linker's platform check cares about the tag.
"""

import os
import shutil
import struct
import subprocess
import sys
import tempfile

MH_MAGIC_64 = 0xFEEDFACF
LC_VERSION_MIN_MACOSX = 0x24
LC_VERSION_MIN_IPHONEOS = 0x25
LC_BUILD_VERSION = 0x32
PLATFORM_MACOS = 1
PLATFORM_IOS = 2


def patch_macho(path):
    data = bytearray(open(path, "rb").read())
    if len(data) < 32 or struct.unpack_from("<I", data, 0)[0] != MH_MAGIC_64:
        return 0
    ncmds = struct.unpack_from("<I", data, 16)[0]
    off = 32
    patched = 0
    for _ in range(ncmds):
        if off + 8 > len(data):
            break
        cmd, size = struct.unpack_from("<II", data, off)
        if size < 8 or off + size > len(data):
            break
        if cmd == LC_VERSION_MIN_IPHONEOS:
            struct.pack_into("<I", data, off, LC_VERSION_MIN_MACOSX)
            patched += 1
        elif cmd == LC_BUILD_VERSION:
            platform = struct.unpack_from("<I", data, off + 8)[0]
            if platform == PLATFORM_IOS:
                struct.pack_into("<I", data, off + 8, PLATFORM_MACOS)
                patched += 1
        off += size
    if patched:
        with open(path, "wb") as f:
            f.write(data)
    return patched


def main():
    if len(sys.argv) != 3:
        sys.exit(f"usage: {sys.argv[0]} <in.a> <out.a>")

    src, dst = sys.argv[1], sys.argv[2]
    with tempfile.TemporaryDirectory() as td:
        thin = os.path.join(td, "thin.a")
        r = subprocess.run(["lipo", "-thin", "arm64", "-output", thin, src],
                           capture_output=True)
        if r.returncode != 0:
            shutil.copyfile(src, thin)

        members = [m for m in subprocess.check_output(["ar", "t", thin], text=True).splitlines()
                   if not m.startswith("__.SYMDEF")]
        objdir = os.path.join(td, "obj")
        os.makedirs(objdir)
        for member in members:
            subprocess.run(["ar", "x", thin, member], cwd=objdir, check=True)

        patched = sum(patch_macho(os.path.join(objdir, m)) for m in members)

        out = os.path.join(td, "out.a")
        subprocess.run(["libtool", "-static", "-o", out] + members,
                       cwd=objdir, check=True)
        shutil.copyfile(out, dst)
    print(f"{dst}: {len(members)} arm64 objects, {patched} platform tags retagged")


if __name__ == "__main__":
    main()
