# Mods GTA San Andreas (PS2) — Inutix Arcade

Estructura esperada para mods reales de `Grand Theft Auto: San Andreas (USA) (v3.00)` (`SLUS-20946`):

```text
assets/mods/gta_sa/          (o directorio descargado de mods en app filesDir)
├── manifest.json
├── hd_textures/
│   └── textures/...         -> copiado a <romDir>/gta_sa_mods/textures/ y
│                               <systemDir>/pcsx2/textures/SLUS-20946/replacements/
├── widescreen_16x9/
│   └── patches/gta_sa_widescreen.pnach
├── realistic_handling/
│   └── data/handling.cfg    -> copiado a <romDir>/gta_sa_mods/data/handling.cfg
├── ped_density/
│   └── data/popcycle.dat
└── draw_distance/
    ├── user.ini
    └── gta_sa.ini
```

Mods declarados en `manifest.json` (14): `hd_textures`, `widescreen_16x9`, `realistic_handling`, `ped_density`, `draw_distance`, `no_loading_screens`, `spanish_audio_text`, `high_fps_patch`, `cleo_asi_loader`, `reshade_color`, `weather_overhaul`, `traffic_chaos`, `cutscene_skip` y `low_latency_audio`.

## Notas técnicas
- Los archivos binarios pesados de mods (texturas HD, audio modificado, `handling.cfg` de terceros) **no** se incluyen en este repositorio por tamaño de APK y licenciamiento.
- Al activar toggles en el panel **Mods GTA SA**, `ArcadePs2ModsService`:
  1. Persiste las selecciones en `SharedPreferences` (`ps2_gta_sa_mods`).
  2. Copia los archivos reales que existan en el directorio local de mods (descargados o colocados manualmente) al directorio de la ROM y al directorio `pcsx2/` de sistema.
  3. Genera `gta_sa_mods.ini` y `pcsx2_mods.json` con las banderas activas (incluyendo `draw_distance`, `ped_density`, `no_loading_screens`, `language=es`).
  4. Envía los flags nativos (`widescreen`, `hdTextures`, `drawDistance`, `fastBoot`) a `inutix_retro_engine.cpp` para aplicar `pcsx2_*` en vivo.
- **Nota sobre ISO/CHD:** En PS2 los parches `widescreen` / `pnach` y reemplazos de textura en PCSX2 se aplican de forma nativa desde `system/pcsx2/textures/` y `system/pcsx2/cheats_ws/`; los archivos `handling.cfg` y `popcycle.dat` solo surten efecto si el usuario aporta una imagen parcheada o un loader que lea el directorio de mods.
