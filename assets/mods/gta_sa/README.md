# Mods GTA San Andreas (PS2) — Inutix Arcade

Estructura esperada para `Grand Theft Auto: San Andreas (USA) (v3.00)` (`SLUS-20946`, CRC `2C6BE434`) en **`libretro_pcsx2.so` (renderer `software`, sin Vulkan)**.

## Arquitectura: BASE vs MOD (separación estricta)
- **BASE (siempre disponible, sin descargas):** solo opciones `pcsx2_*` del core (de las 25 claves verificadas en el ELF). Nunca depende de archivos externos.
  - `core_widescreen_base`, `no_loading_screens`, `core_audio_stable`, `ee_perf_boost`, `ps2_bilinear_sharpen`, `deinterlace_auto`.
- **MOD (solo si existe archivo local en `<romDir>/gta_sa_mods/` o `<systemDir>/pcsx2/`):**
  - `hybrid`: `coreOptions` **solo** se emiten en `coreOptionsForMods()` si el mod está activo **y** su archivo está instalado; sin archivo se reporta honestamente como `coreActiveFilePending`.
  - `file`: sin archivo se reporta como `pendingFile` (nunca finge estar aplicado).

## Presets por dispositivo (`schemaVersion: 4`)
| Preset | Perfil recomendado | Qué activa |
| --- | --- | --- |
| `base` | Gama baja (`low` / `ultra_low` / `performance`) | Solo mods `core` (`core_widescreen_base`, `no_loading_screens`, `core_audio_stable`, `ee_perf_boost`). Sin descargas ni archivos. |
| `balanced` | Gama media (`mid` / `auto`) | Base core + livianos (`widescreen_16x9`, `spanish_audio_text`, `silentpatch_fixes`, `opl_widescreen_cht`, `realistic_handling`, `weather_overhaul`, `sky_gfx_weather`, `deinterlace_auto`, `sharp_post_fx`). |
| `hyperrealistic` | Gama alta (`high` / `quality`) | Todo HD + Post-FX (`hd_textures`, `hd_ped_models`, `hd_weapons`, `hd_vehicles`, `hd_ui_radar`, `draw_distance`, `reshade_color`, `ps2_bilinear_sharpen`, `high_fps_patch`, `ped_density`, `traffic_chaos`, `camera_free_fov` + `balanced`). En gama baja muestra advertencia y recorta `coreOptions` (`upscale=1`, `ee_cycle_rate=-1`, `ee_cycle_skip=2`, `hw_download_mode=disabled`, `AF=0`, `draw_distance=1.0`). |

## Estructura local de carpetas
```text
assets/mods/gta_sa/          (o directorio local de mods en app filesDir)
├── manifest.json            (schemaVersion 4 · 28 mods · 16 downloads · modPackUrl "")
├── widescreen_16x9/patches/SLUS-20946_2C6BE434.pnach
├── sharp_post_fx/patches/SLUS-20946_2C6BE434_postfx.pnach
├── high_fps_patch/patches/gta_sa_60fps.pnach
├── silentpatch_fixes/patches/gta_sa_fixes.pnach
├── sky_gfx_weather/
│   ├── data/timecyc.dat
│   └── patches/SLUS-20946_2C6BE434_colorfilter.pnach
├── opl_widescreen_cht/cht/SLUS_209.46.cht
├── hd_textures/
│   ├── textures/...
│   └── pcsx2/textures/SLUS-20946/replacements/...
├── hd_ped_models/pcsx2/textures/SLUS-20946/replacements/peds/...
├── hd_weapons/pcsx2/textures/SLUS-20946/replacements/weapons/...
├── hd_vehicles/pcsx2/textures/SLUS-20946/replacements/vehicles/...
├── hd_ui_radar/pcsx2/textures/SLUS-20946/replacements/ui/...
├── realistic_handling/data/handling.cfg
├── ped_density/data/popcycle.dat
├── traffic_chaos/{data/cargrp.dat, data/vehicles.ide}
├── weather_overhaul/{data/timecyc.dat, data/timecycp.dat}
├── cleo_asi_loader/{cleo/, scripts/cleo.ini}
└── draw_distance/{user.ini, gta_sa.ini, patches/gta_sa_lod.pnach}
```

## Investigación verificada (HTTP HEAD 200 el 2027-01-01)
| Mod / Recurso | Qué cambia | Fuente | URL verificada | Peso aprox. | Tipo |
| --- | --- | --- | --- | --- | --- |
| PCSX2 Official Patches (`SLUS-20946_2C6BE434.pnach`) | Widescreen 16:9, Remove Ghosting, Remove Color Filter, 60 FPS, SilentPatch Lite Fixes | GitHub `PCSX2/pcsx2_patches` | `https://raw.githubusercontent.com/PCSX2/pcsx2_patches/main/patches/SLUS-20946_2C6BE434.pnach` | 7.6 KB | `.pnach` |
| PCSX2 Official Patches v1.03 (`399A49CA`) | Referencia de parches para revisión v1.03 | GitHub `PCSX2/pcsx2_patches` | `https://raw.githubusercontent.com/PCSX2/pcsx2_patches/main/patches/SLUS-20946_399A49CA.pnach` | 14.5 KB | `.pnach` |
| Sharp Post Effects | Elimina blur/ghosting de radiosity PS2 | GitHub `CookiePLMonster/Console-Cheat-Codes` | `https://raw.githubusercontent.com/CookiePLMonster/Console-Cheat-Codes/master/PS2/Grand%20Theft%20Auto%20San%20Andreas/Sharp%20Post%20Effects/SLUS-20946_2C6BE434_postfx.pnach` | 1.1 KB | `.pnach` |
| 60 FPS Standalone | Desbloqueo 60 FPS (requiere EE overclock en PCSX2 real) | GitHub `Gabominated/PCSX2` | `https://raw.githubusercontent.com/Gabominated/PCSX2/main/PCSX2%20Patches/SLUS-20946_2C6BE434.pnach` | 0.2 KB | `.pnach` |
| OPL Widescreen Cheats | Cheats panorámicos y fixes `SLUS_209.46` | GitHub `PS2-Widescreen/OPL-Widescreen-Cheats` | `https://raw.githubusercontent.com/PS2-Widescreen/OPL-Widescreen-Cheats/main/CHT/SLUS_209.46.cht` | 10.7 KB | `.cht` |
| GTA SA HD Remaster (directo) | Texturas HD completas (mundo, peds, armas, vehículos, UI) para PCSX2 | Archive.org `pcsx2-hd-texture-packs` | `https://archive.org/download/pcsx2-hd-texture-packs/Grand%20Theft%20Auto%20San%20Andreas%20%28USA%29%20%5BSLUS-20946%5D%20HD%20Remaster.rar` | ~6.0 GiB | `.rar` (texturas) |
| Colección PCSX2 HD Texture Packs | Índice comunitario de packs HD | Archive.org | `https://archive.org/details/pcsx2-hd-texture-packs` | Variable | Colección |
| Repo `PCSX2/pcsx2_patches` | Fuente oficial de parches PCSX2 | GitHub | `https://github.com/PCSX2/pcsx2_patches` | Repo | Ref `.pnach` |
| Repo `AAP/skygfx` | Iluminación, radiosity y color filter PS2 (`timecyc`) | GitHub | `https://github.com/AAP/skygfx` | Repo | Ref `.dat`/`.ini` |
| Repo `CookiePLMonster/SilentPatch` | Referencia de fixes base PC/PS2 | GitHub | `https://github.com/CookiePLMonster/SilentPatch` | Repo | Ref `.pnach` |
| Repo `cleolibrary/CLEO4` | Librería de scripts CLEO (requiere loader externo) | GitHub | `https://github.com/cleolibrary/CLEO4` | Repo | Ref scripts |
| Repo `ThirteenAG/WidescreenFixesPack` | Referencia FOV / widescreen | GitHub | `https://github.com/ThirteenAG/WidescreenFixesPack` | Repo | Ref `.pnach` |
| Repo `vaibhavpandeyvpz/gtahandler` | Editor visual para `handling.cfg` | GitHub | `https://github.com/vaibhavpandeyvpz/gtahandler` | Repo | Ref `.cfg` |
| Ejemplo `handling.cfg` comunitario | Plantilla editable GTA SA (`HYDRA`, `BMX`, `NRG500`, valores modificados) | GitHub Gist | `https://gist.githubusercontent.com/phoikoi/33d8477a4d1eaaef7bb05247abc20bd4/raw` | 64 KB | `.cfg` |
| Repo `batinium/gta-sa-ps2-recompiled` | Documentación de mods PS2 (`handling.cfg`, `weapon.dat`, `popcycle.dat`, `cargrp.dat`, `.dff`/`.txd`) | GitHub | `https://github.com/batinium/gta-sa-ps2-recompiled` | Repo | Ref recomp/datos |
| Repo `user-grinch/Project-Props` | Referencia de props/mapa/LOD | GitHub | `https://github.com/user-grinch/Project-Props` | Repo | Ref mapa |

> **Descartadas en verificación:** `mixmods.com.br` devolvió HTTP `403` (protección anti-bot); `Gabominated/PCSX2-Patches`, `JuniorDjjr/MixSets` y `JuniorDjjr/ProperFixes` devolvieron HTTP `404`. `archive.org/details/grand-theft-auto-san-andreas.-7z_202312` se excluyó por ser un pack de PC (GTX 1050 Ti), no PS2.

## Notas de compatibilidad real (PCSX2 Libretro)
- Dentro de `libretro_pcsx2.so`, solo actúan de forma nativa las 25 claves `pcsx2_*`, parches `.pnach`, cheats `.cht` y reemplazos de texturas en `system/pcsx2/textures/SLUS-20946/replacements/`.
- Los reemplazos de modelos/datos (`peds.img`, `vehicles.img`, `weapon.dat`, `handling.cfg`, `popcycle.dat`, `cargrp.dat`, `timecyc.dat`, `cleo/`) requieren **ISO parcheada** o un runtime alternativo (ej. `batinium/gta-sa-ps2-recompiled`).
- `modPackUrl` se mantiene vacío (`""`) para no inventar paquetes ZIP remotos.
- `pcsx2_audio_buffer_ms` usa **100 ms** como mínimo en `core_audio_stable`, `quality` y `low_latency_audio`.
