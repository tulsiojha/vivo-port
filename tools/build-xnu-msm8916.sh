#!/usr/bin/env bash
#
# Build XNU-4903 for the vivo Y21L (MSM8916) on a modern host.
#
# Uses the MacOSX10.14 SDK (headers/libs only, from out/sdk) with the host
# Xcode toolchain. Override MACOSX_SDK or TOOLCHAIN if needed.
#
set -o errexit
set -o pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export REPO_ROOT
XNU_SRC="${XNU_SRC:-$REPO_ROOT/xnu}"
SDK="${MACOSX_SDK:-$REPO_ROOT/out/sdk/MacOSX.platform/Developer/SDKs/MacOSX10.14.sdk}"
TOOLCHAIN="${TOOLCHAIN:-$(xcode-select -p)/Toolchains/XcodeDefault.xctoolchain/usr/bin}"
JOBS="${JOBS:-$(sysctl -n hw.ncpu)}"

[ -d "$XNU_SRC" ] || { echo "error: XNU tree not found at $XNU_SRC" >&2; exit 1; }
[ -d "$SDK" ] || { echo "error: MacOSX10.14 SDK not found at $SDK" >&2; exit 1; }
[ -x "$TOOLCHAIN/clang" ] || { echo "error: clang not found in $TOOLCHAIN" >&2; exit 1; }

export PATH="$REPO_ROOT/tools/bin:$TOOLCHAIN:/usr/bin:/bin:/usr/sbin:/sbin"
mkdir -p "$REPO_ROOT/tools/bin"
ln -sf ../xcrun-host "$REPO_ROOT/tools/bin/xcrun"
unset DEVELOPER_DIR
export TOOLCHAIN MACOSX_SDK="$SDK"
export XCRUN="$REPO_ROOT/tools/xcrun-host"

BUILD_DIR="$XNU_SRC/BUILD"
mkdir -p "$BUILD_DIR/obj" "$BUILD_DIR/dst"

# Modern ld64 refuses to link the iOS-built archives shipped in xnu/lib into a
# macOS-targeted kernel. Produce thin arm64 copies retagged as macOS and link
# those instead.
CC_KEXT_MACOS="$XNU_SRC/lib/libcc_kext_macos.a"
FIREHOSE_MACOS="$XNU_SRC/lib/libfirehose_kernel_macos.a"
if [ ! -f "$CC_KEXT_MACOS" ] || [ "$XNU_SRC/lib/libcc_kext.a" -nt "$CC_KEXT_MACOS" ]; then
  python3 "$REPO_ROOT/tools/macosify-kext-archive.py" \
    "$XNU_SRC/lib/libcc_kext.a" "$CC_KEXT_MACOS"
fi
if [ ! -f "$FIREHOSE_MACOS" ] || [ "$XNU_SRC/lib/libfirehose_kernel.a" -nt "$FIREHOSE_MACOS" ]; then
  python3 "$REPO_ROOT/tools/macosify-kext-archive.py" \
    "$XNU_SRC/lib/libfirehose_kernel.a" "$FIREHOSE_MACOS"
fi

echo "[BUILD] XNU 4903 ARM64 MSM8916 (DEVELOPMENT, -j$JOBS)"
echo "[BUILD] SDK: $SDK"
echo "[BUILD] CC:  $("$TOOLCHAIN/clang" --version | head -1)"

make -C "$XNU_SRC" \
  -j"$JOBS" \
  MAKEJOBS="--jobs=$JOBS" \
  VERBOSE=YES \
  SRCROOT="$XNU_SRC" \
  OBJROOT="$BUILD_DIR/obj" \
  DSTROOT="$BUILD_DIR/dst" \
  SDKROOT="$SDK" \
  HOST_SDKROOT=macosx \
  ARCH_CONFIGS=ARM64 \
  KERNEL_CONFIGS=DEVELOPMENT \
  MACHINE_CONFIGS=MSM8916 \
  ARCH_STRING_FOR_CURRENT_MACHINE_CONFIG=arm64 \
  XCRUN="$XCRUN" \
  BUILD_LTO=0 \
  DO_CTFCONVERT=0 \
  DO_CTFMERGE=0 \
  BUILD_WERROR=0 \
  LD_KERNEL_LIBS="$CC_KEXT_MACOS" \
  LD_KERNEL_ARCHIVES="$FIREHOSE_MACOS" \
  "$@" 2>&1 | tee "$REPO_ROOT/build-msm8916.log"
