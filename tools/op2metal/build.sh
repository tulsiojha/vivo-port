#!/bin/bash
#
# Build OP2Metal.bundle -- the Metal driver plugin for the Adreno 306.
#
# Why the flags look like this
# ---------------------------
# No framework is linked. The plugin runs inside SpringBoard/backboardd, which
# already has Foundation, IOKit and libobjc loaded, so every symbol resolves
# from the host at load time. That removes the entire class of failure where a
# bundle links a stub that the 2018 runtime does not export, and it means this
# script needs no Metal headers -- the two protocols it must conform to are
# looked up by name at runtime (MTLDeviceSPI has no public header at all).
#
# -bundle (MH_BUNDLE) rather than -dynamiclib: a dylib is shared-cache
# eligible by default, and the linker refuses -undefined dynamic_lookup for
# those ("Shared cache eligible dylibs cannot use '-undefined dynamic_lookup'").
# MH_BUNDLE is the documented CFBundle plugin type and is never cache-eligible,
# so it can resolve against the host. Apple's own bundles in this rootfs are
# MH_DYLIB only because they live in the cache.
#
# -miphoneos-version-min=12.0: the rootfs is 12.5 (DTSDKName
# iphoneos12.5.internal), so there is nothing to be gained by claiming 8.0.
#
# Output: out/op2metal/OP2Metal.bundle  (installed by install-rootfs.sh)
#
set -euo pipefail
cd "$(dirname "$0")/../.."

SRC=tools/op2metal
OUT=out/op2metal
BUNDLE="$OUT/OP2Metal.bundle"
SDK=$(xcrun --sdk iphoneos --show-sdk-path)

rm -rf "$OUT"
mkdir -p "$BUNDLE"

echo "=== compiling OP2Metal.m (arm64, iOS 12.0, $SDK)"
#
# OP2_AS_DYLIB=1 builds MH_DYLIB instead of MH_BUNDLE.
#
# This exists because Apple's own plugins in this rootfs (AGXMetalA8,
# AGXGLDriver) are MH_DYLIB, and b486 showed Foundation declining to hand back
# a class from an MH_BUNDLE that had demonstrably loaded. If a bundle keeps
# failing to resolve, the file type is the next single variable: CFBundle may
# treat a dylib and a bundle differently when it walks an image back to its
# bundle. -not_for_dyld_shared_cache is required because the linker refuses
# -undefined dynamic_lookup for shared-cache-eligible dylibs.
#
if [ "${OP2_AS_DYLIB:-0}" = "1" ]; then
    KIND="-dynamiclib -install_name /System/Library/Extensions/OP2Metal.bundle/OP2Metal -Wl,-not_for_dyld_shared_cache"
else
    KIND="-bundle"
fi
clang -arch arm64 \
      -miphoneos-version-min=12.0 \
      -isysroot "$SDK" \
      $KIND \
      -undefined dynamic_lookup \
      -fobjc-arc \
      -Os \
      -Wall \
      -Wno-unused-parameter \
      -o "$BUNDLE/OP2Metal" \
      "$SRC/OP2Metal.m"

cp "$SRC/Info.plist" "$BUNDLE/Info.plist"
chmod 0755 "$BUNDLE/OP2Metal"
chmod 0644 "$BUNDLE/Info.plist"

echo "=== ad-hoc signing"
codesign --force --sign - --timestamp=none "$BUNDLE" 2>&1 | sed 's/^/    /'

echo "=== verifying"
fail=0

# 1. It must be a 64-bit arm64 Mach-O dylib.
file "$BUNDLE/OP2Metal" | sed 's/^/    /'
otool -hv "$BUNDLE/OP2Metal" | awk 'NR==4 {print "    filetype " $5}'

# 2. The device class is created at RUNTIME (objc_allocateClassPair) as a
#    subclass of MTLIOAccelDevice, because the loader's guard at 0x182fd8628 is
#    `[cls isSubclassOfClass:[MTLIOAccelDevice class]]` and no SDK ships a
#    header for that class. So the checks are the opposite of the usual ones:
#
#      a. a STATIC OP2MetalDevice must NOT exist -- it would be an NSObject
#         subclass, NSClassFromString would find it before +load could create
#         the real one, and the boot would repeat b486;
#      b. the class-pair calls must be linked;
#      c. the base class name must be in the image;
#      d. the class carrying +load must be defined.
if nm -gU "$BUNDLE/OP2Metal" 2>/dev/null | grep -q "_OBJC_CLASS_\$_OP2MetalDevice"; then
    echo "    !! a STATIC OP2MetalDevice is exported -- it would be an"
    echo "       NSObject subclass and fail the MTLIOAccelDevice guard"
    fail=1
else
    echo "    OP2MetalDevice: not static (created at runtime, as intended)"
fi
for sym in _objc_allocateClassPair _objc_registerClassPair; do
    if nm -u "$BUNDLE/OP2Metal" 2>/dev/null | grep -q "$sym"; then
        echo "    links: $sym"
    else
        echo "    !! $sym not referenced -- the device class is never created"
        fail=1
    fi
done
if nm "$BUNDLE/OP2Metal" 2>/dev/null | grep -q "_OBJC_CLASS_\$_OP2MetalLoader"; then
    echo "    OP2MetalLoader: defined (carries +load)"
else
    echo "    !! OP2MetalLoader not defined -- nothing would run +load"
    fail=1
fi

# 2b. The stub route (b490) needs the dummy class to exist at COMPILE time: it
#     is what every unanswered factory returns, and a nil there is what makes
#     QuartzCore's Metal backend assert ("cannot have null pipeline state").
if nm "$BUNDLE/OP2Metal" 2>/dev/null | grep -q "_OBJC_CLASS_\$_OP2MetalDummy"; then
    echo "    OP2MetalDummy: defined (stubbed factories return this)"
else
    echo "    !! OP2MetalDummy missing -- a stubbed new* would return nil"
    fail=1
fi

# 3. The plist must parse and agree with the binary name.
if plutil -lint "$BUNDLE/Info.plist" >/dev/null 2>&1; then
    echo "    Info.plist: valid"
else
    echo "    !! Info.plist does not parse"
    fail=1
fi
plutil -p "$BUNDLE/Info.plist" | grep -E "NSPrincipalClass|CFBundleExecutable|CFBundlePackageType" | sed 's/^/    /'

# 4. Preflight the strings the kernel log will be greped for. A runner whose
#    SHOW pattern is not in the binary cannot ever match.
for s in "OP2MetalDevice" "MTLIOAccelDevice" "initWithAcceleratorPort" "plugin loaded" "guard isSubclassOfClass" \
         "stub route, super init only" "newCommandQueueWithDescriptor:" "featureProfile" "newLibraryWithFile:error:" "device published for -device" "MISS %c %s types=" \
         "b554: DECLARE" "no user client -- the name cannot be declared"; do
    if strings "$BUNDLE/OP2Metal" | grep -qF "$s"; then
        echo "    strings: \"$s\""
    else
        echo "    !! strings: \"$s\" missing"
        fail=1
    fi
done

echo "=== $BUNDLE ($(du -h "$BUNDLE/OP2Metal" | cut -f1) binary, $(du -sh "$BUNDLE" | cut -f1) bundle)"
if [ "$fail" -ne 0 ]; then
    echo "!! BUILD VERIFICATION FAILED -- do not install this bundle"
    exit 1
fi
echo "OK"
