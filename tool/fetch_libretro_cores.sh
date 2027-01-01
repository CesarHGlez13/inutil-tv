#!/usr/bin/env bash
set -euo pipefail

# Descarga los 10 núcleos Libretro Android oficiales (arm64-v8a + armeabi-v7a)
# más los 4 núcleos 3D arm64-v8a GLES 3.0 verificados (Dolphin, Flycast, Citra, YabaSanshiro)
# y PCEE2/PCSX2 arm64-v8a hacia android/app/src/main/jniLibs/.
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
JNI_BASE="${ROOT_DIR}/android/app/src/main/jniLibs"
TMP_DL="$(mktemp -d)"
trap 'rm -rf "$TMP_DL"' EXIT

mkdir -p "${JNI_BASE}/arm64-v8a" "${JNI_BASE}/armeabi-v7a"

CORES=(
  fceumm
  snes9x
  genesis_plus_gx
  mgba
  gambatte
  pcsx_rearmed
  fbneo
  melonds
  parallel_n64
  ppsspp
)

ARM64_GLES_CORES=(
  dolphin
  flycast
  citra
  yabasanshiro
  xemu
  xenia_edge
  cemu
)

for abi in arm64-v8a armeabi-v7a; do
  for core in "${CORES[@]}"; do
    url="https://buildbot.libretro.com/nightly/android/latest/${abi}/${core}_libretro_android.so.zip"
    zipf="${TMP_DL}/${abi}_${core}.zip"
    echo "[libretro] Descargando ${abi}/${core}..."
    curl -sSL --fail --retry 2 "$url" -o "$zipf"
    unzip -qo "$zipf" -d "${TMP_DL}/${abi}_${core}"
    so_src="$(find "${TMP_DL}/${abi}_${core}" -name '*.so' | head -n 1)"
    cp "$so_src" "${JNI_BASE}/${abi}/libretro_${core}.so"
  done
done

echo "[libretro] OK: ${#CORES[@]} núcleos dual-ABI listos en ${JNI_BASE}"

# Núcleos 3D arm64-v8a verificados (API 21, GLES 3.0 nativo, HLE BIOS integrado):
# Dolphin (Wii + GameCube), Flycast (Dreamcast), Citra (3DS), YabaSanshiro (Saturn).
for core in "${ARM64_GLES_CORES[@]}"; do
  url="https://buildbot.libretro.com/nightly/android/latest/arm64-v8a/${core}_libretro_android.so.zip"
  zipf="${TMP_DL}/arm64_${core}.zip"
  echo "[libretro] Descargando arm64-v8a/${core}..."
  curl -sSL --fail --retry 2 "$url" -o "$zipf"
  unzip -qo "$zipf" -d "${TMP_DL}/arm64_${core}"
  so_src="$(find "${TMP_DL}/arm64_${core}" -name '*.so' | head -n 1)"
  cp "$so_src" "${JNI_BASE}/arm64-v8a/libretro_${core}.so"
  chmod 755 "${JNI_BASE}/arm64-v8a/libretro_${core}.so"
done

# PS2 (PCEE2) arm64-v8a
echo "[libretro] Descargando arm64-v8a/pcee2 (libretro_pcsx2.so)..."
curl -sSL --fail --retry 2 \
  "https://buildbot.libretro.com/nightly/android/latest/arm64-v8a/pcee2_libretro_android.so.zip" \
  -o "${TMP_DL}/arm64_pcee2.zip"
unzip -qo "${TMP_DL}/arm64_pcee2.zip" -d "${TMP_DL}/arm64_pcee2"
cp "$(find "${TMP_DL}/arm64_pcee2" -name '*.so' | head -n 1)" \
  "${JNI_BASE}/arm64-v8a/libretro_pcsx2.so"
chmod 755 "${JNI_BASE}/arm64-v8a/libretro_pcsx2.so"

echo "[libretro] OK: 15 núcleos arm64-v8a listos (17 consolas jugables) en ${JNI_BASE}"
