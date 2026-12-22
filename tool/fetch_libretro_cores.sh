#!/usr/bin/env bash
set -euo pipefail

# Descarga los 6 núcleos Libretro Android oficiales (arm64-v8a + armeabi-v7a)
# hacia android/app/src/main/jniLibs/ para el motor nativo C++ + GGPO Rollback.
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
JNI_BASE="${ROOT_DIR}/android/app/src/main/jniLibs"
TMP_DL="$(mktemp -d)"
trap 'rm -rf "$TMP_DL"' EXIT

mkdir -p "${JNI_BASE}/arm64-v8a" "${JNI_BASE}/armeabi-v7a"

for abi in arm64-v8a armeabi-v7a; do
  for core in fceumm snes9x genesis_plus_gx mgba gambatte pcsx_rearmed; do
    url="https://buildbot.libretro.com/nightly/android/latest/${abi}/${core}_libretro_android.so.zip"
    zipf="${TMP_DL}/${abi}_${core}.zip"
    echo "[libretro] Descargando ${abi}/${core}..."
    curl -sSL --fail --retry 2 "$url" -o "$zipf"
    unzip -qo "$zipf" -d "${TMP_DL}/${abi}_${core}"
    so_src="$(find "${TMP_DL}/${abi}_${core}" -name '*.so' | head -n 1)"
    cp "$so_src" "${JNI_BASE}/${abi}/libretro_${core}.so"
  done
done

echo "[libretro] OK: 6 núcleos nativos listos en ${JNI_BASE}"
