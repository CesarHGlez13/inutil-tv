#!/usr/bin/env bash
set -euo pipefail

# Compila la edición TV LIGHT (solo 2D) de Inutix TV (flavor `tv`, TV_LIGHT=true).
# - NO modifica pubspec.yaml
# - NO publica OTA
# - NO instala por ADB (el instalador usa `adb install -r` sobre dev.cesar.tubotv)
#
# Uso:
#   tool/build_tv_light.sh            # arm64-v8a (por defecto)
#   tool/build_tv_light.sh arm64      # arm64-v8a
#   tool/build_tv_light.sh armv7      # armeabi-v7a
#   tool/build_tv_light.sh split      # split-per-abi arm64-v8a + armeabi-v7a
# Variables opcionales:
#   BUILD_NUMBER=5395                 # --build-number (sin tocar pubspec.yaml)
#   SPLIT_DEBUG_DIR=...               # --split-debug-info

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

MODE="${1:-arm64}"
BUILD_NUMBER="${BUILD_NUMBER:-5395}"
FB_CLOUD_RELAY_HOST="${FB_CLOUD_RELAY_HOST:-api.inutix.com}"
FB_BACKUP_RELAY_HOST="${FB_BACKUP_RELAY_HOST:-backup.inutix.com}"
SPLIT_DEBUG_DIR="${SPLIT_DEBUG_DIR:-${ROOT_DIR}/build/symbols/tv-light-${BUILD_NUMBER}}"
APK_DIR="${ROOT_DIR}/build/app/outputs/flutter-apk"
GRADLE_TV_DIR="${ROOT_DIR}/build/app/outputs/apk/tv"
GRADLE_APK_DIR="${GRADLE_TV_DIR}/release"

EXCLUDED_SO=(
  libretro_parallel_n64.so
  libretro_pcsx_rearmed.so
  libretro_ppsspp.so
  libretro_yabasanshiro.so
  libretro_melonds.so
  libe.so
  libhakuxcore.so
  libretro_cemu.so
  libretro_citra.so
  libretro_dolphin.so
  libretro_flycast.so
  libretro_pcsx2.so
  libyuzu-android.so
)

EXPECTED_ARM64_SO=(
  libretro_fceumm.so
  libretro_gambatte.so
  libretro_snes9x.so
  libretro_genesis_plus_gx.so
  libretro_mgba.so
  libretro_fbneo.so
  libfile_redirect_hook.so
  libgsl_alloc_hook.so
  libhardware_ProcessorInfo.so
  libhook_impl.so
  libkgsl_context_hook.so
  libkgsl_priority_hook.so
  libmain_hook.so
  libvk_hwstub.so
)

EXPECTED_ARMV7_SO=(
  libretro_fceumm.so
  libretro_gambatte.so
  libretro_snes9x.so
  libretro_genesis_plus_gx.so
  libretro_mgba.so
  libretro_fbneo.so
)

mkdir -p "$SPLIT_DEBUG_DIR"

case "$MODE" in
  arm64|arm64-v8a)
    TARGET_ARGS=(--target-platform android-arm64 --split-per-abi)
    GRADLE_APKS=("${GRADLE_APK_DIR}/app-tv-arm64-v8a-release.apk")
    OUT_APKS=("${APK_DIR}/app-arm64-v8a-tv-release.apk")
    CHECK_ABIS=("arm64-v8a")
    EXPECTED_VERSION_CODES=($((BUILD_NUMBER + 2000)))
    EXPECTED_VERSION_LABELS=("${BUILD_NUMBER}+2000=$((BUILD_NUMBER + 2000))")
    ;;
  armv7|armeabi-v7a)
    TARGET_ARGS=(--target-platform android-arm --split-per-abi)
    GRADLE_APKS=("${GRADLE_APK_DIR}/app-tv-armeabi-v7a-release.apk")
    OUT_APKS=("${APK_DIR}/app-armeabi-v7a-tv-release.apk")
    CHECK_ABIS=("armeabi-v7a")
    EXPECTED_VERSION_CODES=($((BUILD_NUMBER + 1000)))
    EXPECTED_VERSION_LABELS=("${BUILD_NUMBER}+1000=$((BUILD_NUMBER + 1000))")
    ;;
  split|both)
    TARGET_ARGS=(--target-platform android-arm,android-arm64 --split-per-abi)
    GRADLE_APKS=(
      "${GRADLE_APK_DIR}/app-tv-arm64-v8a-release.apk"
      "${GRADLE_APK_DIR}/app-tv-armeabi-v7a-release.apk"
    )
    OUT_APKS=(
      "${APK_DIR}/app-arm64-v8a-tv-release.apk"
      "${APK_DIR}/app-armeabi-v7a-tv-release.apk"
    )
    CHECK_ABIS=("arm64-v8a" "armeabi-v7a")
    EXPECTED_VERSION_CODES=($((BUILD_NUMBER + 2000)) $((BUILD_NUMBER + 1000)))
    EXPECTED_VERSION_LABELS=(
      "${BUILD_NUMBER}+2000=$((BUILD_NUMBER + 2000))"
      "${BUILD_NUMBER}+1000=$((BUILD_NUMBER + 1000))"
    )
    ;;
  *)
    echo "Modo inválido: ${MODE}. Usa: arm64 | armv7 | split" >&2
    exit 1
    ;;
esac

echo "[tv-light] Limpiando salidas previas del flavor tv..."
rm -rf "${GRADLE_TV_DIR}" \
  "${APK_DIR}/app-tv-release.apk" \
  "${APK_DIR}/app-tv-release.apk.sha1" \
  "${APK_DIR}/app-*-tv-release.apk" \
  "${APK_DIR}/app-*-tv-release.apk.sha1" \
  "${APK_DIR}/app-tv-*-release.apk" \
  "${APK_DIR}/app-tv-*-release.apk.sha1"

BUILD_START_EPOCH="$(date +%s)"
echo "[tv-light] Compilando flavor=tv (solo 2D) mode=${MODE} build-number=${BUILD_NUMBER} start=$(date '+%Y-%m-%d %H:%M:%S')..."
flutter build apk --release \
  --flavor tv \
  "${TARGET_ARGS[@]}" \
  --split-debug-info="${SPLIT_DEBUG_DIR}" \
  --dart-define=TV_LIGHT=true \
  --dart-define=FB_CLOUD_RELAY_HOST="${FB_CLOUD_RELAY_HOST}" \
  --dart-define=FB_BACKUP_RELAY_HOST="${FB_BACKUP_RELAY_HOST}" \
  --build-number="${BUILD_NUMBER}"

find_aapt() {
  local candidate=""
  for candidate in aapt2 aapt; do
    if command -v "$candidate" >/dev/null 2>&1; then
      command -v "$candidate"
      return 0
    fi
  done
  local sdk_dir
  for sdk_dir in "${ANDROID_HOME:-}" "${ANDROID_SDK_ROOT:-}" "/usr/lib/android-sdk"; do
    [ -d "${sdk_dir}/build-tools" ] || continue
    candidate="$(find "${sdk_dir}/build-tools" -maxdepth 2 \( -name aapt2 -o -name aapt \) 2>/dev/null | sort -V | tail -n 1 || true)"
    if [ -n "$candidate" ]; then
      echo "$candidate"
      return 0
    fi
  done
  return 1
}

AAPT_BIN="$(find_aapt || true)"

verify_apk() {
  local src_apk="$1"
  local dst_apk="$2"
  local abi="$3"
  local expected_vc="$4"
  local expected_vc_label="$5"

  if [ ! -f "$src_apk" ]; then
    echo "[tv-light] ERROR: no se encontró el APK recién generado por Gradle: ${src_apk}" >&2
    echo "[tv-light] APKs presentes en build/app/outputs/:" >&2
    find "${ROOT_DIR}/build/app/outputs" -name "*.apk" -ls 2>/dev/null >&2 || true
    exit 1
  fi

  local src_mtime
  src_mtime="$(stat -c '%Y' "$src_apk")"
  if [ "$src_mtime" -lt "$BUILD_START_EPOCH" ]; then
    echo "[tv-light] ERROR: el APK es antiguo (stale): ${src_apk} (mtime=${src_mtime} < start=${BUILD_START_EPOCH})" >&2
    exit 1
  fi

  mkdir -p "$APK_DIR"
  cp -f "$src_apk" "$dst_apk"

  if [ ! -f "$dst_apk" ]; then
    echo "[tv-light] ERROR: falló la copia fresca hacia ${dst_apk}" >&2
    exit 1
  fi

  local listing
  listing="$(unzip -l "$dst_apk")"

  echo ""
  echo "=========================================="
  echo "APK Gradle: ${src_apk}"
  echo "APK Final:  ${dst_apk}"
  echo "Tamaño: $(du -h "$dst_apk" | awk '{print $1}') ($(stat -c '%s' "$dst_apk") bytes)"
  echo "versionCode esperado (split-per-abi): ${expected_vc_label}"
  if [ -n "$AAPT_BIN" ]; then
    local pkg_line actual_vc
    pkg_line="$("$AAPT_BIN" dump badging "$dst_apk" 2>/dev/null | grep -m1 '^package:' || true)"
    actual_vc="$(echo "$pkg_line" | sed -n "s/.*versionCode='\([0-9]*\)'.*/\1/p")"
    echo "Badging: ${pkg_line}"
    if [ -n "$actual_vc" ] && [ "$actual_vc" != "$expected_vc" ]; then
      echo "[tv-light] ERROR: versionCode real (${actual_vc}) != esperado (${expected_vc}) en ${dst_apk}" >&2
      exit 1
    fi
  else
    echo "Badging: (aapt/aapt2 no disponible)"
  fi
  echo "=========================================="

  echo "--- .so incluidos en lib/${abi}/ ---"
  echo "$listing" | grep "lib/${abi}/" || true

  echo "--- Verificación de ABI única (${abi}) ---"
  local foreign_abis
  foreign_abis="$(echo "$listing" | awk '/lib\/[^/]+\// {split($4,a,"/"); if (a[2] != "'"${abi}"'") print a[2]}' | sort -u || true)"
  if [ -n "$foreign_abis" ]; then
    echo "  [FALLO] ABIs inesperadas incluidas: ${foreign_abis}" >&2
    exit 1
  fi
  echo "  [OK] solo ABI ${abi}"

  echo "--- Verificación de excluidos (deben estar ausentes) ---"
  local leaked=0
  for so in "${EXCLUDED_SO[@]}"; do
    if echo "$listing" | grep -qE "lib/[^/]+/${so}$"; then
      echo "  [FALLO] INCLUIDO INDEBIDAMENTE: ${so}"
      leaked=1
    else
      echo "  [OK] excluido: ${so}"
    fi
  done
  if [ "$leaked" -ne 0 ]; then
    echo "[tv-light] ERROR: se colaron cores 3D/pesados en ${dst_apk}" >&2
    exit 1
  fi

  echo "--- Verificación de cores 2D esperados en ${abi} ---"
  local missing=0
  local -a expected=()
  if [ "$abi" = "arm64-v8a" ]; then
    expected=("${EXPECTED_ARM64_SO[@]}")
  else
    expected=("${EXPECTED_ARMV7_SO[@]}")
  fi
  for so in "${expected[@]}"; do
    if echo "$listing" | grep -qE "lib/${abi}/${so}$"; then
      echo "  [OK] incluido: lib/${abi}/${so}"
    else
      echo "  [FALLO] FALTANTE: lib/${abi}/${so}"
      missing=1
    fi
  done
  if [ "$missing" -ne 0 ]; then
    echo "[tv-light] ERROR: faltan cores 2D en ${dst_apk} (revisa si Gradle siguió los symlinks de jniLibs-tv)" >&2
    exit 1
  fi
}

for i in "${!OUT_APKS[@]}"; do
  verify_apk "${GRADLE_APKS[$i]}" "${OUT_APKS[$i]}" "${CHECK_ABIS[$i]}" "${EXPECTED_VERSION_CODES[$i]}" "${EXPECTED_VERSION_LABELS[$i]}"
done

echo ""
echo "--- Resumen final (timestamp + tamaño) ---"
ls -l "${GRADLE_APKS[@]}" "${OUT_APKS[@]}"
echo ""
echo "[tv-light] OK. Para instalar sobre dev.cesar.tubotv (sin OTA):"
for i in "${!OUT_APKS[@]}"; do
  echo "  # ${CHECK_ABIS[$i]} (versionCode esperado: ${EXPECTED_VERSION_LABELS[$i]})"
  echo "  adb install -r \"${OUT_APKS[$i]}\""
done
