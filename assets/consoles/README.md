# Estado real de consolas — Inutix Arcade (Android `arm64-v8a`)

Verificado contra el motor nativo (`inutix_retro_engine.cpp`, `inutix_gl_renderer.cpp`), `FlutterExtension.kt` (`flutter.minSdkVersion = 24`, Android 7.0), headers ELF `.note.android.ident` de `buildbot.libretro.com/nightly/android/latest/arm64-v8a/` y repos de `libretro-thumbnails`.

> **Por qué NO se subió `minSdk` a 28/29:** el motor nativo solo presenta OpenGL ES (`inutix_gl_renderer.cpp` tiene 0 referencias Vulkan). Subir `minSdk` rompería compatibilidad con Android 7–9 sin poder renderizar cores Vulkan.

| Consola | Core libretro `arm64-v8a` | API ELF | Tamaño `.so` | Renderer | BIOS | Repo `libretro-thumbnails` | Estado |
| --- | --- | --- | --- | --- | --- | --- | --- |
| Wii | `libretro_dolphin.so` | 21 | 15,014,232 B | GLES / SW | No | `Nintendo_-_Wii` (6,349 boxarts) | **Soportada** (6 juegos HEAD 200 + boxart 200) |
| PS2 | `libretro_pcsx2.so` | 24 | 32,296,896 B | `software` | `scph30001r.bin` (incluida) | `Sony_-_PlayStation_2` (9,030) | **Soportada** |
| PSP / PS1 / N64 / NDS / Arcade / SNES / GBA / NES / MD / GBC / GB | 9 cores en `tool/fetch_libretro_cores.sh` | ≤ 24 | — | GLES / SW | Solo PS1 y NDS (incluidas) | Indexados en `arcade_boxarts_index.bin` | **Soportadas** |
| Xbox clásico | `libretro_xemu.so` (descargado `arm64-v8a`) | **29** | 23,058,648 B | Vulkan (253 refs) / GLES (21) · `xemu_renderer=opengl\|vulkan` | `mcpx_1.0.bin`, `Complex_4627.bin`, `xbox_hdd.qcow2` | `Microsoft_-_Xbox` (**1,247** indexados) | **`unsupported`** (API 29 > `minSdk` 24; 20 opciones ELF + 7 ROMs HEAD 200 + 7 boxarts 200) |
| Xbox 360 | `libretro_xenia_edge.so` (descargado `arm64-v8a`; `xenia` 404) | **28** | 34,149,352 B | **Solo Vulkan** (703 refs / 0 GLES) | No | `Microsoft_-_Xbox_360` (**12** indexados) | **`unsupported`** (API 28 > `minSdk` 24 + solo Vulkan; 21 opciones ELF + 8 ROMs HEAD 200 + 4 boxarts 200) |
| Xbox One | — (`xenia_one`/`xbone`/`xwine1` HTTP 404) | — | — | — | — | `Microsoft_-_Xbox_One` (HTTP 404) | **`unsupported`** (sin core ni emulador móvil; placeholder honesto) |
| Wii U | `libretro_cemu.so` (descargado `arm64-v8a`) | **28** | 23,992,664 B | Vulkan (111 refs) / GLES (1) | `keys.txt`, `seeprom.bin`, `otp.bin` | `Nintendo_-_Wii_U` (**803** indexados) | **`unsupported`** (API 28 > `minSdk` 24 + sin presenter Vulkan; 16 opciones ELF + 8 ROMs HEAD 200 + 8 boxarts 200) |
| Switch | — (`yuzu`/`ryujinx`/`eden`/`skyline`/`sudachi`/`citron`/`suyu`/`torzu` HTTP 404) | — | — | — | `prod.keys` | `Nintendo_-_Switch` (HTTP 404) | **`unsupported`** (sin core libretro arm64 ni repo boxarts; placeholder honesto) |

## Separación automática TV vs Android (teléfono)

Sin selector manual. La app detecta el hardware vía `MethodChannel('inutix_arcade/native_retro').invokeMethod('getDeviceKind')` (`isTv`, `totalRamGb`, `supportsVulkan`, `apiLevel`):

- **TV / TV Box:** SOLO consolas retro que corren en 1–2 GB RAM (`NES`, `SNES`, `GB`, `GBC`, `MD`, `GBA`, `N64`, `Arcade`, `PS1`, `NDS`, `PSP`, `PS2`). `Wii` (Dolphin) solo aparece en TV si `totalRamGb >= 4`. `Xbox`, `Xbox 360`, `Xbox One`, `Wii U` y `Switch` siempre se ocultan en TV.
- **Android teléfono:** muestra TODAS las consolas (retro + pesadas) con badge honesto (`Soportada`, `Requiere Vulkan`, `Sin core estable`) y RAM recomendada (`Wii` 4 GB en TV, `Xbox`/`Xbox 360`/`Wii U`/`Switch` 8 GB, `Xbox One` 12 GB).

## Cores pesados `arm64-v8a` descargados

`libretro_xemu.so` (22 MB, API 29), `libretro_xenia_edge.so` (33 MB, API 28, solo Vulkan) y `libretro_cemu.so` (23 MB, API 28) están descargados en `android/app/src/main/jniLibs/arm64-v8a/` con sus `coreOptions` verificadas contra el ELF. Si en runtime un `.so` no existe (`getCoreExists`), la UI muestra **«Core no instalado»** en lugar de crashear.

Descarga completa o solo pesados para `arm64-v8a`:

```bash
FETCH_HEAVY_CORES=1 bash tool/fetch_libretro_cores.sh
FETCH_HEAVY_ONLY=1 bash tool/fetch_libretro_cores.sh
```
