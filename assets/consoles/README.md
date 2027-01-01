# Consolas y Núcleos Libretro de Inutix Arcade (20 Nativas + Switch Puente Externo)

Todas las consolas nativas cuentan con núcleo real `arm64-v8a` (OpenGL ES 3.0 / Software o **Vulkan HW Render** en `inutix_vk_renderer.cpp`), BIOS empaquetada o HLE integrado (cero configuración del usuario), catálogo Archive.org verificado HTTP 200 y carátulas indexadas en `assets/arcade_boxarts_index.bin`.

## Consolas Nativas Activas (20 sistemas reales)

| Consola | Core `arm64-v8a` | Renderer | BIOS | TV (<4 GB) | TV (≥4 GB) | Android | Boxarts |
|---|---|---|---|---|---|---|---|
| **Xbox Clásico** | `libretro_xemu.so` (22 MB) | Vulkan HW | Incluida (`mcpx_1.0` + `Complex_4627` + `xbox_hdd.qcow2`) | No | No | Sí (API 29+) | 1,247 |
| **Xbox 360** | `libretro_xenia_edge.so` (33 MB) | Vulkan HW | No | No | No | Sí (API 28+) | 12 |
| **Nintendo Wii U** | `libretro_cemu.so` (23 MB) | Vulkan HW | Opcional (`.wua` directo) | No | No | Sí (API 28+) | 803 |
| **Wii** | `libretro_dolphin.so` (15 MB) | GLES 3.0 | HLE (no) | No | Sí | Sí | 6,349 |
| **GameCube** | `libretro_dolphin.so` (compartido) | GLES 3.0 | HLE (no) | No | Sí | Sí | 1,801 |
| **Nintendo 3DS** | `libretro_citra.so` (31 MB) | GLES 3.0 | HLE (no) | No | Sí | Sí | 2,123 |
| **Sega Dreamcast** | `libretro_flycast.so` (19 MB) | GLES 3.0 | HLE (no) | No | Sí | Sí | 1,356 |
| **Sega Saturn** | `libretro_yabasanshiro.so` (1.5 MB) | GLES 3.0 | HLE (no) | Sí | Sí | Sí | 2,302 |
| **PlayStation 2** | `libretro_pcsx2.so` (31 MB) | Software 60 FPS | Incluida (`scph30001r.bin`) | Sí | Sí | Sí | 9,030 |
| **PSP** | `libretro_ppsspp.so` (21 MB) | GLES 3.0 | HLE (no) | Sí | Sí | Sí | 1,797 |
| **Arcade (FBNeo)** | `libretro_fbneo.so` (78 MB) | Software/GLES | Incluida | Sí | Sí | Sí | 6,482 |
| **PlayStation 1** | `libretro_pcsx_rearmed.so` (1.6 MB) | Software/NEON | Incluida (`scph1001.bin`) | Sí | Sí | Sí | 9,191 |
| **SNES** | `libretro_snes9x.so` (3.0 MB) | Software | No | Sí | Sí | Sí | 3,928 |
| **Nintendo 64** | `libretro_parallel_n64.so` (7.0 MB) | GLES 3.0 | No | Sí | Sí | Sí | 1,118 |
| **Nintendo DS** | `libretro_melonds.so` (2.0 MB) | Software | Incluida (`bios7/9/firmware`) | Sí | Sí | Sí | 10,863 |
| **GBA** | `libretro_mgba.so` (2.4 MB) | Software | HLE (no) | Sí | Sí | Sí | 5,969 |
| **NES** | `libretro_fceumm.so` (2.8 MB) | Software | No | Sí | Sí | Sí | 12,292 |
| **Sega Genesis / MD** | `libretro_genesis_plus_gx.so` (11 MB) | Software | No | Sí | Sí | Sí | 2,492 |
| **Game Boy Color** | `libretro_gambatte.so` (3.3 MB) | Software | No | Sí | Sí | Sí | 1,524 |
| **Game Boy** | `libretro_gambatte.so` (compartido) | Software | No | Sí | Sí | Sí | 1,647 |

## Puente a Emulador Externo y Plataformas Imposibles

- **Nintendo Switch** (solo teléfono Android): no existe core libretro arm64 embebible; Inutix detecta y lanza directamente tu emulador standalone instalado (**Eden**, **Citron**, **Sudachi**, **Yuzu**, **Kenji-NX**, **Skyline** o **Strato**).
- **Xbox One** (oculta en UI): no existe ningún emulador jugable en Android ARM64 ni en PC; no se expone un botón falso por honestidad técnica.
