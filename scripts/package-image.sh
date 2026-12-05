#!/bin/bash
# 把一个解压好的 Android 系统镜像目录打成可上传到 GitHub Releases 的 zip。
#
#   scripts/package-image.sh <system-image-dir> [android-version]
#
# 产物命名形如 droidshell-android-15-20260101.zip，前缀与
# AppConfig.imageAssetPrefix 一致，应用启动时按这个前缀在 Releases 里找最新镜像。
#
# 镜像来源：Android Studio SDK Manager 安装 system-images 后，位于
#   <SDK>/system-images/android-35/default/arm64-v8a/
# 目录里应包含 system.img、vendor.img、kernel-ranchu、ramdisk.img。
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="${1:-}"
VER="${2:-15}"

[ -n "${SRC}" ] || { echo "usage: scripts/package-image.sh <system-image-dir> [android-version]"; exit 1; }
[ -f "${SRC}/system.img" ] || { echo "not a system image directory: ${SRC}"; exit 1; }
for f in vendor.img ramdisk.img; do
    [ -f "${SRC}/${f}" ] || { echo "missing ${f} in ${SRC}"; exit 1; }
done

OUT_DIR="${ROOT}/build/images"
mkdir -p "${OUT_DIR}"
OUT="${OUT_DIR}/droidshell-android-${VER}-$(date +%Y%m%d).zip"

BASE="$(basename "${SRC}")"
# 只打包启动必需的分区与引导文件；data/ 是预置 userdata，encryptionkey 会由
# emulator 在运行时生成，排除它们能显著缩小发布包（GitHub 单文件上限 2GB）。
(cd "$(dirname "${SRC}")" && zip -q -r -y "${OUT}" "${BASE}" \
    -x "${BASE}/data/*" "${BASE}/encryptionkey.img" "${BASE}/advancedFeatures.ini")

echo "Wrote ${OUT} ($(du -h "${OUT}" | awk '{print $1}'))"
shasum -a 256 "${OUT}"
# 最后一行只放路径，方便 CI 直接取用。
echo "ASSET=${OUT}"
