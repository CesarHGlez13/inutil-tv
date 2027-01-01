# Consolas y Núcleos Libretro de Inutix Arcade (17 Consolas 100% Jugables)

Todas las consolas visibles en la app cuentan con núcleo nativo real `arm64-v8a` (API ≤ 24, OpenGL ES 3.0 / Software), BIOS empaquetada o HLE integrado (cero configuración del usuario), catálogo Archive.org verificado HTTP 200 y carátulas indexadas en `assets/arcade_boxarts_index.bin`.

## Consolas Activas (17 sistemas reales)

| Consola | Core `arm64-v8a` | API ELF | BIOS | TV (<4 GB) | TV (≥4 GB) | Android | Catálogo Archive.org | Boxarts |
|---|---|---|---|---|---|---|---|---|
| **Wii** | `libretro_dolphin.so` (15 MB) | 21 | HLE (no) | No | Sí | Sí | `my-wii-gamecube-rvz-rom-collection` | 6,349 |
| **GameCube** | `libretro_dolphin.so` (compartido) | 21 | HLE (no) | No | Sí | Sí | `gamecubecollectionbyblopez` (590) | 1,801 |
| **Nintendo 3DS** | `libretro_citra.so` (31 MB) | 21 | HLE (no) | No | Sí | Sí | `3ds-decrypted-roms321com` (1,945) | 2,123 |
| **Sega Dreamcast** | `libretro_flycast.so` (19 MB) | 21 | HLE (no) | No | Sí | Sí | `sega-dreamcast-redump-collection` (1,488) | 1,356 |
| **Sega Saturn** | `libretro_yabasanshiro.so` (1.5 MB) | 21 | HLE (no) | Sí | Sí | Sí | `sega-saturn-redump-collection` (2,374) | 2,302 |
| **PlayStation 2** | `libretro_pcsx2.so` (31 MB) | 24 | Incluida (`scph30001r.bin`) | Sí | Sí | Sí | `ps2-redump-usa-chd-part-g_202207` (82) | 9,030 |
| **PSP** | `libretro_ppsspp.so` (21 MB) | 21 | HLE (no) | Sí | Sí | Sí | `psp-colleccion-n` | 1,797 |
| **Arcade (FBNeo)** | `libretro_fbneo.so` (78 MB) | 21 | Incluida | Sí | Sí | Sí | `fbneo-parent` | 6,482 |
| **PlayStation 1** | `libretro_pcsx_rearmed.so` (1.6 MB) | 21 | Incluida (`scph1001.bin`) | Sí | Sí | Sí | `psxgames` | 9,191 |
| **SNES** | `libretro_snes9x.so` (3.0 MB) | 21 | No | Sí | Sí | Sí | `No-Intro_Super_Nintendo_SNES` | 3,928 |
| **Nintendo 64** | `libretro_parallel_n64.so` (7.0 MB) | 21 | No | Sí | Sí | Sí | `N64ROMsPACK` | 1,118 |
| **Nintendo DS** | `libretro_melonds.so` (2.0 MB) | 21 | Incluida (`bios7/9/firmware`) | Sí | Sí | Sí | `retrocollection-1g1r-nintendo-nds-games-2` | 10,863 |
| **GBA** | `libretro_mgba.so` (2.4 MB) | 21 | HLE (no) | Sí | Sí | Sí | `ef_gba_no-intro_2024-02-21` | 5,969 |
| **NES** | `libretro_fceumm.so` (2.8 MB) | 21 | No | Sí | Sí | Sí | `No-Intro_NES` | 12,292 |
| **Sega Genesis / MD** | `libretro_genesis_plus_gx.so` (11 MB) | 21 | No | Sí | Sí | Sí | `sega-genesis-mega-drive-usa` | 2,492 |
| **Game Boy Color** | `libretro_gambatte.so` (3.3 MB) | 21 | No | Sí | Sí | Sí | `game-boy-and-game-boy-color-complete-collection` | 1,524 |
| **Game Boy** | `libretro_gambatte.so` (compartido) | 21 | No | Sí | Sí | Sí | `CentralArquivista-GameBoy` | 1,647 |

## Plataformas No Expuestas (sin soporte real en GLES 3.0 / `minSdk 24`)

No se listan en la UI para evitar consolas fantasma sin core o sin catálogo:
- **Xbox Clásico (`xemu`)**: API 29 > `minSdk 24`, requiere `mcpx_1.0.bin` + flash + `xbox_hdd.qcow2`.
- **Xbox 360 (`xenia_edge`)**: API 28, Vulkan-only (0 soporte GLES 3.0).
- **Wii U (`cemu`)**: API 28, requiere Vulkan + `keys.txt` / `seeprom.bin` / `otp.bin`.
- **Xbox One / Nintendo Switch**: sin core Libretro arm64 estable disponible.
