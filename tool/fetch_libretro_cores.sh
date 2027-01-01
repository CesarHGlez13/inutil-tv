#!/usr/bin/env bash
set -euo pipefail

# Descarga los 10 núcleos Libretro Android oficiales (arm64-v8a + armeabi-v7a)
# hacia android/app/src/main/jniLibs/ para el motor nativo C++ (hasta PSP/N64/NDS/Arcade).
# Dolphin (Wii) solo arm64-v8a: se descarga aparte abajo.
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

# Activar con: FETCH_HEAVY_CORES=1 bash tool/fetch_libretro_cores.sh
# Solo los 3 pesados sin sobreescribir retro: FETCH_HEAVY_ONLY=1 bash tool/fetch_libretro_cores.sh
if [[ "${FETCH_HEAVY_ONLY:-0}" == "1" ]]; then
  FETCH_HEAVY_CORES=1
else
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

  echo "[libretro] OK: ${#CORES[@]} núcleos nativos listos en ${JNI_BASE}"

  # Dolphin (Wii) — solo arm64-v8a (el zip de armeabi-v7a no existe en buildbot).
  echo "[libretro] Descargando arm64-v8a/dolphin..."
  curl -sSL --fail --retry 2 \
    "https://buildbot.libretro.com/nightly/android/latest/arm64-v8a/dolphin_libretro_android.so.zip" \
    -o "${TMP_DL}/arm64_dolphin.zip"
  unzip -qo "${TMP_DL}/arm64_dolphin.zip" -d "${TMP_DL}/arm64_dolphin"
  cp "$(find "${TMP_DL}/arm64_dolphin" -name '*.so' | head -n 1)" \
    "${JNI_BASE}/arm64-v8a/libretro_dolphin.so"
  echo "[libretro] OK: Dolphin (Wii) listo en ${JNI_BASE}/arm64-v8a/libretro_dolphin.so"
fi

# Cores pesados arm64-v8a (xemu API 29, xenia_edge API 28 solo Vulkan, cemu API 28).
# Switch (yuzu/ryujinx/eden/skyline/sudachi/citron/suyu/torzu) y Xbox One no existen en buildbot (404).
if [[ "${FETCH_HEAVY_CORES:-0}" == "1" ]]; then
  HEAVY_CORES=(xemu xenia_edge cemu)
  for core in "${HEAVY_CORES[@]}"; do
    url="https://buildbot.libretro.com/nightly/android/latest/arm64-v8a/${core}_libretro_android.so.zip"
    zipf="${TMP_DL}/arm64_${core}.zip"
    echo "[libretro] Descargando core pesado arm64-v8a/${core}..."
    curl -sSL --fail --retry 2 "$url" -o "$zipf"
    unzip -qo "$zipf" -d "${TMP_DL}/arm64_${core}"
    so_src="$(find "${TMP_DL}/arm64_${core}" -name '*.so' | head -n 1)"
    cp "$so_src" "${JNI_BASE}/arm64-v8a/libretro_${core}.so"
    chmod 755 "${JNI_BASE}/arm64-v8a/libretro_${core}.so"
  done
  echo "[libretro] OK: cores pesados (xemu, xenia_edge, cemu) listos en ${JNI_BASE}/arm64-v8a/"
fi
