#!/bin/bash
# 把一个解压好的 Android 系统镜像目录打成可上传到 GitHub Releases 的 zip。
#
#   scripts/package-image.sh <system-image-dir> [android-version] [arch]
#
# arch 默认取镜像目录名（arm64-v8a / x86_64），并归一化成 arm64 / x86_64 后缀。
# 产物命名形如 droidshell-android-15-arm64-20260101.zip，前缀与
# AppConfig.imageAssetPrefix 一致，应用启动时按「版本 + 本机架构」在 Releases 里挑镜像。
#
# 镜像来源：Android Studio SDK Manager 安装 system-images 后，位于
#   <SDK>/system-images/android-35/default/arm64-v8a/
# 目录里应包含 system.img、vendor.img、kernel-ranchu、ramdisk.img。
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="${1:-}"
VER="${2:-15}"
RAW_ARCH="${3:-$(basename "${SRC}")}"

case "${RAW_ARCH}" in
    arm64*|aarch64*) ARCH="arm64" ;;
    x86_64*|x64*) ARCH="x86_64" ;;
    *) ARCH="${RAW_ARCH}" ;;
esac

[ -n "${SRC}" ] || { echo "usage: scripts/package-image.sh <system-image-dir> [android-version] [arch]"; exit 1; }
[ -f "${SRC}/system.img" ] || { echo "not a system image directory: ${SRC}"; exit 1; }
for f in vendor.img ramdisk.img data/empty_data_disk encryptionkey.img advancedFeatures.ini; do
    [ -f "${SRC}/${f}" ] || { echo "missing ${f} in ${SRC}"; exit 1; }
done

OUT_DIR="${ROOT}/build/images"
mkdir -p "${OUT_DIR}"
OUT="${OUT_DIR}/droidshell-android-${VER}-${ARCH}-$(date +%Y%m%d).zip"

BASE="$(basename "${SRC}")"
# 整目录打包，别裁任何文件：
#   * data/ 里的 empty_data_disk 是 emulator 创建 userdata 的开关，缺了它首次启动
#     会直接报 "Could not open .../userdata-qemu.img"；
#   * encryptionkey.img 会在首次启动被复制成 metadata 分区，缺了它动态分区起不来；
#   * advancedFeatures.ini 决定 DynamicPartition 等特性开关。
# 这三样加起来不到 20 MB，却决定了镜像能不能跑起来。
(cd "$(dirname "${SRC}")" && zip -q -r -y "${OUT}" "${BASE}")

echo "Wrote ${OUT} ($(du -h "${OUT}" | awk '{print $1}'))"
if command -v shasum >/dev/null; then
    shasum -a 256 "${OUT}"
else
    sha256sum "${OUT}"
fi
# 最后一行只放路径，方便 CI 直接取用。
echo "ASSET=${OUT}"
