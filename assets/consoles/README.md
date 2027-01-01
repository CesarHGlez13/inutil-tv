# Estado real de consolas — Inutix Arcade (Android `arm64-v8a`)

Verificado contra el motor nativo (`inutix_retro_engine.cpp`, `inutix_gl_renderer.cpp`), `FlutterExtension.kt` (`flutter.minSdkVersion = 24`, Android 7.0), headers ELF `.note.android.ident` de `buildbot.libretro.com/nightly/android/latest/arm64-v8a/` y repos de `libretro-thumbnails`.

> **Por qué NO se subió `minSdk` a 28/29:** el motor nativo solo presenta OpenGL ES (`inutix_gl_renderer.cpp` tiene 0 referencias Vulkan). Subir `minSdk` rompería compatibilidad con Android 7–9 sin poder renderizar cores Vulkan.

| Consola | Core libretro `arm64-v8a` | API ELF | Tamaño `.so` | Renderer | BIOS | Repo `libretro-thumbnails` | Estado |
| --- | --- | --- | --- | --- | --- | --- | --- |
| Wii | `libretro_dolphin.so` | 21 | 15,014,232 B | GLES / SW | No | `Nintendo_-_Wii` (6,349 boxarts) | **Soportada** (2 juegos: `wii_sports_resort`, `wii_mario_kart`) |
| PS2 | `libretro_pcsx2.so` | 24 | 32,296,896 B | `software` | `scph30001r.bin` (incluida) | `Sony_-_PlayStation_2` (9,030) | **Soportada** |
| PSP / PS1 / N64 / NDS / Arcade / SNES / GBA / NES / MD / GBC / GB | 9 cores en `tool/fetch_libretro_cores.sh` | ≤ 24 | — | GLES / SW | Solo PS1 y NDS (incluidas) | Indexados en `arcade_boxarts_index.bin` | **Soportadas** |
| Xbox clásico | `xemu_libretro_android.so` (HTTP 200) | **29** | 23,058,648 B | Vulkan (3 refs) / GLES (2) | `mcpx_1.0.bin`, `Complex_4627.bin`, `xbox_hdd.qcow2` | `Microsoft_-_Xbox` (HTTP 200, no indexado) | **`unsupported`** (API 29 > `minSdk` 24 + sin presenter Vulkan) |
| Xbox 360 | `xenia_edge_libretro_android.so` (HTTP 200; `xenia` 404) | **28** | 34,149,352 B | **Solo Vulkan** (0 refs GLES) | No | `Microsoft_-_Xbox_360` (HTTP 200, no indexado) | **`unsupported`** (API 28 > `minSdk` 24 + solo Vulkan) |
| Xbox One | — (sin core libretro) | — | — | — | — | — | **`unsupported`** (sin core ni emulador móvil) |
| Wii U | `cemu_libretro_android.so` (HTTP 200) | **28** | 23,992,664 B | Vulkan (3 refs) / GLES (1) | `keys.txt`, `seeprom.bin` | `Nintendo_-_Wii_U` (HTTP 200, no indexado) | **`unsupported`** (API 28 > `minSdk` 24 + sin presenter Vulkan) |
| Switch | — (`yuzu`/`ryujinx`/`eden`/`skyline` HTTP 404) | — | — | — | `prod.keys` | `Nintendo_-_Switch` (HTTP 404) | **`unsupported`** (sin core arm64 ni repo boxarts) |

## Separación automática TV vs Android (teléfono)

Sin selector manual. La app detecta el hardware vía `MethodChannel('inutix_arcade/native_retro').invokeMethod('getDeviceKind')` (`isTv`, `totalRamGb`, `supportsVulkan`, `apiLevel`):

- **TV / TV Box:** SOLO consolas retro que corren en 1–2 GB RAM (`NES`, `SNES`, `GB`, `GBC`, `MD`, `GBA`, `N64`, `Arcade`, `PS1`, `NDS`, `PSP`, `PS2`). `Wii` (Dolphin) solo aparece en TV si `totalRamGb >= 4`. `Xbox`, `Xbox 360`, `Xbox One`, `Wii U` y `Switch` siempre se ocultan en TV.
- **Android teléfono:** muestra TODAS las consolas (retro + pesadas) con badge honesto (`Soportada`, `Requiere Vulkan`, `Sin core estable`) y RAM recomendada (`Wii` 4 GB en TV, `Xbox`/`Xbox 360`/`Wii U`/`Switch` 8 GB, `Xbox One` 12 GB).

## Cores pesados bajo demanda (no incluidos en el APK por defecto)

Para no inflar el APK base (~77 MB extra en `.so`), `libretro_xemu.so`, `libretro_xenia_edge.so` y `libretro_cemu.so` **NO** se empaquetan por defecto. Si en runtime el `.so` no existe (`getCoreExists`), la UI muestra **«Core no instalado»** en lugar de crashear.

Descarga opcional solo para `arm64-v8a`:

```bash
FETCH_HEAVY_CORES=1 bash tool/fetch_libretro_cores.sh
```
