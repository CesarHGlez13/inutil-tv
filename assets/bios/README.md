# Bundled Retro BIOS Files — Inutix TV

Archivos BIOS verificados (HTTP 200 en Archive.org) para arranque 100% automático sin configuración del usuario.
`ensureBundledBiosIfNeeded` y `InutixRetroPlugin.startSession` los extraen de forma atómica (`.tmp -> rename`) sin sobrescribir jamás una BIOS válida instalada previamente por el usuario.

| Consola | Archivo | Tamaño | MD5 | Destino en `retro_system/` | Fuente verificada |
| --- | --- | ---: | --- | --- | --- |
| PS2 | `scph30001r.bin` | 4,194,304 B | `b107b5710042abe887c0f6175f6e94bb` | `pcsx2/bios/scph30001r.bin` | Preexistente en repo |
| PS1 | `scph1001.bin` | 524,288 B | `924e392ed05558ffdb115408c263dccf` | `scph1001.bin` | `https://archive.org/download/biosesps1/scph1001.bin` |
| NDS | `bios7.bin` | 16,384 B | `df692a80a5b1bc90728bc3dfc76cd948` | `bios7.bin` | `https://archive.org/download/nds-bios-firmware/bios7.bin` |
| NDS | `bios9.bin` | 4,096 B | `a392174eb3e572fed6447e956bde4b25` | `bios9.bin` | `https://archive.org/download/nds-bios-firmware/bios9.bin` |
| NDS | `firmware.bin` | 262,144 B | `3c704824663ce26b6a1ed4d85238ae5b` | `firmware.bin` | `https://archive.org/download/nds-bios-firmware/firmware.bin` |

> **Nota técnica NDS:** El dump físico real de ARM9 BIOS (`bios9.bin`) de Nintendo DS mide **4,096 bytes** (4 KB), no 131,072 bytes. `firmware.bin` varía de MD5 entre consolas porque almacena ajustes de usuario; su tamaño estándar de DS/DS Lite es 262,144 bytes (256 KB).

## Consolas sin BIOS requerida

`nes`, `snes`, `gb`, `gbc`, `gba`, `md`, `n64`, `psp` y `arcade` declaran `biosRequired: false` y arrancan sin archivos BIOS empaquetados (en Maquinitas Neo Geo, `neogeo.zip` se obtiene automáticamente bajo demanda solo para ROMs Neo Geo).

## Fallback manual

El selector manual de BIOS (`pickPs2Bios`) permanece oculto por defecto y solo aparece si falla la extracción automática de una consola con `biosRequired: true` (`ps1`, `ps2`, `nds`).
