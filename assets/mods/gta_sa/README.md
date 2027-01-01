# Mods GTA San Andreas (PS2) — Inutix Arcade

Estructura esperada para mods reales de `Grand Theft Auto: San Andreas (USA) (v3.00)` (`SLUS-20946`, CRC `2C6BE434`):

```text
assets/mods/gta_sa/          (o directorio local de mods en app filesDir)
├── manifest.json            (schemaVersion 3 · 22 mods · modPackUrl vacío)
├── hd_textures/
│   └── textures/...         -> copiado a <romDir>/gta_sa_mods/textures/ y
│                               <systemDir>/pcsx2/textures/SLUS-20946/replacements/
├── hd_ui_radar/
│   └── pcsx2/textures/SLUS-20946/replacements/ui/...
├── widescreen_16x9/
│   └── patches/SLUS-20946_2C6BE434.pnach
├── sharp_post_fx/
│   └── patches/SLUS-20946_2C6BE434_postfx.pnach
├── opl_widescreen_cht/
│   └── cht/SLUS_209.46.cht
├── realistic_handling/
│   └── data/handling.cfg    -> copiado a <romDir>/gta_sa_mods/data/handling.cfg
├── ped_density/
│   └── data/popcycle.dat
├── traffic_chaos/
│   ├── data/cargrp.dat
│   └── data/vehicles.ide
├── weather_overhaul/
│   ├── data/timecyc.dat
│   └── data/timecycp.dat
├── cleo_asi_loader/
│   ├── cleo/
│   └── scripts/cleo.ini
└── draw_distance/
    ├── user.ini
    ├── gta_sa.ini
    └── patches/gta_sa_lod.pnach
```

## Clasificación honesta (22 mods)
- **Solo `core` (aplicados al instante con las 25 claves `pcsx2_*` verificadas):** `no_loading_screens`, `ee_perf_boost`, `ps2_bilinear_sharpen`, `deinterlace_auto`.
- **`hybrid` (core activo + archivo opcional pendiente si no existe en dispositivo):** `widescreen_16x9`, `spanish_audio_text`, `hd_textures`, `high_fps_patch`, `draw_distance`, `weather_overhaul`, `reshade_color`, `cutscene_skip`, `low_latency_audio`.
- **`file` (pendientes de archivo, `defaultEnabled: false`):** `sharp_post_fx`, `realistic_handling`, `ped_density`, `traffic_chaos`, `cleo_asi_loader`, `silentpatch_fixes`, `camera_free_fov`, `opl_widescreen_cht`, `hd_ui_radar`.

## Fuentes verificadas (`downloads` en `manifest.json`, HTTP HEAD 200)
- `PCSX2/pcsx2_patches` (`SLUS-20946_2C6BE434.pnach`)
- `CookiePLMonster/Console-Cheat-Codes` (`SLUS-20946_2C6BE434_postfx.pnach`)
- `PS2-Widescreen/OPL-Widescreen-Cheats` (`SLUS_209.46.cht`)
- `archive.org/details/pcsx2-hd-texture-packs` (incluye remaster HD de `SLUS-20946`)
- Repositorios de referencia: `AAP/skygfx`, `CookiePLMonster/SilentPatch`, `cleolibrary/CLEO4`, `ThirteenAG/WidescreenFixesPack`.

## Notas técnicas
- `modPackUrl` permanece vacío (`""`) para no inventar paquetes ZIP inexistentes.
- `pcsx2_audio_buffer_ms` usa **100 ms** como mínimo en `quality` y `low_latency_audio` (los `75 ms` anteriores causaban underruns y audio lento bajo GS software).
- En ISO/CHD de PS2, los parches `.pnach` y reemplazos de textura solo actúan dentro de PCSX2 (`system/pcsx2/`); los archivos `handling.cfg`, `popcycle.dat`, `timecyc.dat` y `cleo/` requieren ISO parcheada o loader externo.
