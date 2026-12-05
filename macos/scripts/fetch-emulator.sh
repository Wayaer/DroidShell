#!/bin/bash
# Copy the Android emulator from the local Android SDK into build/payload/emulator,
# which bundle-runtime.sh then embeds into the .app.
#
#   macos/scripts/fetch-emulator.sh
#
# Install it first with Android Studio's SDK Manager (or `sdkmanager emulator`).
# The emulator is redistributed by Google as part of the Android SDK; keep the
# LICENSE/NOTICE files it ships with.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SDK="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-${HOME}/Library/Android/sdk}}"
SRC="${SDK}/emulator"
OUT="${ROOT}/build/payload/emulator"

[ -x "${SRC}/emulator" ] || { echo "Android emulator not found in ${SRC} (set ANDROID_HOME)."; exit 1; }

rm -rf "${OUT}"
mkdir -p "${OUT}"
rsync -a "${SRC}/" "${OUT}/"

du -sh "${OUT}"
echo "Wrote ${OUT}"
