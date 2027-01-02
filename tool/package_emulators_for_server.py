#!/usr/bin/env python3
"""Empaqueta todos los emuladores (cores .so + BIOS) y drivers Mesa Turnip
para alojarlos en el servidor (`api.inutix.com/v1/arcade/emulators/files/...`)
y genera `emulators_manifest.json` con tamaños y SHA-256 reales medidos.

Uso:
  python3 tool/package_emulators_for_server.py
  BASE_URL=https://api.inutix.com/v1/arcade/emulators/files python3 tool/package_emulators_for_server.py
"""
from __future__ import annotations

import datetime
import hashlib
import json
import os
import pathlib
import shutil
import zipfile

ROOT = pathlib.Path(__file__).resolve().parent.parent
JNILIBS = ROOT / "android/app/src/main/jniLibs"
BIOS_DIR = ROOT / "assets/bios"
TURNIP_DIR = ROOT / "tool/emulator_assets/xendroid"
OUT_DIR = ROOT / "build/server_emulators"
CORES_OUT = OUT_DIR / "cores"
DRIVERS_OUT = OUT_DIR / "drivers"

BASE_URL = os.environ.get(
    "BASE_URL", "https://api.inutix.com/v1/arcade/emulators/files"
).rstrip("/")

ENTRIES = [
    {
        "id": "nes",
        "consoleIds": ["nes"],
        "name": "NES (FCEUmm)",
        "coreFile": "libretro_fceumm.so",
        "type": "2d",
        "light": True,
        "requiresTurnip": False,
        "description": "Nintendo Entertainment System · 2D ligero (60 FPS en TV y celular)",
        "bios": [],
    },
    {
        "id": "gb",
        "consoleIds": ["gb", "gbc"],
        "name": "Game Boy / Color (Gambatte)",
        "coreFile": "libretro_gambatte.so",
        "type": "2d",
        "light": True,
        "requiresTurnip": False,
        "description": "Game Boy y Game Boy Color · 2D ligero",
        "bios": [],
    },
    {
        "id": "snes",
        "consoleIds": ["snes"],
        "name": "Super Nintendo (Snes9x)",
        "coreFile": "libretro_snes9x.so",
        "type": "2d",
        "light": True,
        "requiresTurnip": False,
        "description": "Super Nintendo Entertainment System · 2D ligero",
        "bios": [],
    },
    {
        "id": "md",
        "consoleIds": ["md"],
        "name": "Sega Mega Drive (Genesis Plus GX)",
        "coreFile": "libretro_genesis_plus_gx.so",
        "type": "2d",
        "light": True,
        "requiresTurnip": False,
        "description": "Sega Genesis / Mega Drive / Master System · 2D ligero",
        "bios": [],
    },
    {
        "id": "gba",
        "consoleIds": ["gba"],
        "name": "Game Boy Advance (mGBA)",
        "coreFile": "libretro_mgba.so",
        "type": "2d",
        "light": True,
        "requiresTurnip": False,
        "description": "Game Boy Advance · 2D ligero de alta precisión",
        "bios": [],
    },
    {
        "id": "arcade",
        "consoleIds": ["arcade"],
        "name": "Arcade / Neo Geo (FBNeo)",
        "coreFile": "libretro_fbneo.so",
        "type": "2d",
        "light": True,
        "requiresTurnip": False,
        "description": "FinalBurn Neo · CPS1/2/3, Neo Geo y arcades clásicos",
        "bios": [],
    },
    {
        "id": "ps1",
        "consoleIds": ["ps1"],
        "name": "PlayStation 1 (PCSX ReARMed)",
        "coreFile": "libretro_pcsx_rearmed.so",
        "type": "3d",
        "light": False,
        "requiresTurnip": False,
        "description": "PlayStation 1 · incluye BIOS configurada (SCPH-1001)",
        "bios": [("scph1001.bin", "bios/scph1001.bin")],
    },
    {
        "id": "nds",
        "consoleIds": ["nds"],
        "name": "Nintendo DS (melonDS)",
        "coreFile": "libretro_melonds.so",
        "type": "3d",
        "light": False,
        "requiresTurnip": False,
        "description": "Nintendo DS · incluye BIOS y firmware configurados",
        "bios": [
            ("bios7.bin", "bios/bios7.bin"),
            ("bios9.bin", "bios/bios9.bin"),
            ("firmware.bin", "bios/firmware.bin"),
        ],
    },
    {
        "id": "n64",
        "consoleIds": ["n64"],
        "name": "Nintendo 64 (ParaLLEl N64)",
        "coreFile": "libretro_parallel_n64.so",
        "type": "3d",
        "light": False,
        "requiresTurnip": False,
        "description": "Nintendo 64 · GLES acelerado",
        "bios": [],
    },
    {
        "id": "psp",
        "consoleIds": ["psp"],
        "name": "PSP (PPSSPP)",
        "coreFile": "libretro_ppsspp.so",
        "type": "3d",
        "light": False,
        "requiresTurnip": False,
        "description": "PlayStation Portable · 3D acelerado",
        "bios": [],
    },
    {
        "id": "saturn",
        "consoleIds": ["saturn"],
        "name": "Sega Saturn (YabaSanshiro)",
        "coreFile": "libretro_yabasanshiro.so",
        "type": "3d",
        "light": False,
        "requiresTurnip": False,
        "description": "Sega Saturn · solo ARM64",
        "bios": [],
    },
    {
        "id": "dc",
        "consoleIds": ["dc"],
        "name": "Dreamcast (Flycast)",
        "coreFile": "libretro_flycast.so",
        "type": "3d",
        "light": False,
        "requiresTurnip": False,
        "description": "Sega Dreamcast · GLES/Vulkan ARM64",
        "bios": [],
    },
    {
        "id": "wii",
        "consoleIds": ["wii", "gc"],
        "name": "GameCube / Wii (Dolphin)",
        "coreFile": "libretro_dolphin.so",
        "type": "pesado",
        "light": False,
        "requiresTurnip": False,
        "description": "Nintendo GameCube y Wii · ARM64",
        "bios": [],
    },
    {
        "id": "3ds",
        "consoleIds": ["3ds"],
        "name": "Nintendo 3DS (Citra)",
        "coreFile": "libretro_citra.so",
        "type": "pesado",
        "light": False,
        "requiresTurnip": False,
        "description": "Nintendo 3DS · ARM64",
        "bios": [],
    },
    {
        "id": "ps2",
        "consoleIds": ["ps2"],
        "name": "PlayStation 2 (LRPS2 / PCSX2)",
        "coreFile": "libretro_pcsx2.so",
        "type": "pesado",
        "light": False,
        "requiresTurnip": False,
        "description": "PlayStation 2 Vulkan/GLES · incluye BIOS SCPH-30001R configurada",
        "bios": [("scph30001r.bin", "bios/scph30001r.bin")],
    },
    {
        "id": "wiiu",
        "consoleIds": ["wiiu"],
        "name": "Wii U (Cemu)",
        "coreFile": "libretro_cemu.so",
        "type": "pesado",
        "light": False,
        "requiresTurnip": False,
        "description": "Nintendo Wii U Vulkan · ARM64",
        "bios": [],
    },
    {
        "id": "xbox",
        "consoleIds": ["xbox"],
        "name": "Xbox Clásico (hakuX)",
        "coreFile": "libhakuxcore.so",
        "type": "pesado",
        "light": False,
        "requiresTurnip": True,
        "description": "Xbox Clásico Vulkan · incluye BIOS MCPX/Complex y driver Turnip",
        "bios": [
            ("xemu/mcpx_1.0.bin", "bios/xemu/mcpx_1.0.bin"),
            ("xemu/Complex_4627.bin", "bios/xemu/Complex_4627.bin"),
            ("xemu/xbox_hdd.qcow2.zip", "bios/xemu/xbox_hdd.qcow2.zip"),
        ],
    },
    {
        "id": "xbox360",
        "consoleIds": ["xbox360"],
        "name": "Xbox 360 (Xendroid+)",
        "coreFile": "libe.so",
        "type": "pesado",
        "light": False,
        "requiresTurnip": True,
        "description": "Xbox 360 Vulkan · descarga automática de driver Mesa Turnip",
        "bios": [],
    },
    {
        "id": "switch",
        "consoleIds": ["switch"],
        "name": "Nintendo Switch (Yuzu Vulkan)",
        "coreFile": "libyuzu-android.so",
        "type": "pesado",
        "light": False,
        "requiresTurnip": True,
        "description": "Nintendo Switch ARM64 Vulkan · descarga automática de driver Mesa Turnip",
        "bios": [],
    },
]


def sha256_file(path: pathlib.Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def build_zip(out_zip: pathlib.Path, files: list[tuple[pathlib.Path, str]]) -> tuple[int, int, str]:
    tmp = out_zip.with_suffix(".zip.tmp")
    uncompressed = 0
    with zipfile.ZipFile(tmp, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=9) as zf:
        for src, arcname in files:
            uncompressed += src.stat().st_size
            info = zipfile.ZipInfo(arcname, date_time=(2027, 1, 2, 0, 0, 0))
            info.compress_type = zipfile.ZIP_DEFLATED
            with src.open("rb") as f:
                zf.writestr(info, f.read(), compress_type=zipfile.ZIP_DEFLATED, compresslevel=9)
    tmp.replace(out_zip)
    return out_zip.stat().st_size, uncompressed, sha256_file(out_zip)


def main() -> None:
    CORES_OUT.mkdir(parents=True, exist_ok=True)
    DRIVERS_OUT.mkdir(parents=True, exist_ok=True)

    manifest_entries = []
    total_zip_arm64 = 0
    total_zip_armv7 = 0

    for spec in ENTRIES:
        abis_map = {}
        for abi in ("arm64-v8a", "armeabi-v7a"):
            so_path = JNILIBS / abi / spec["coreFile"]
            if not so_path.is_file():
                continue
            zip_files = [(so_path, spec["coreFile"])]
            for rel_bios, arc_bios in spec["bios"]:
                bpath = BIOS_DIR / rel_bios
                if bpath.is_file():
                    zip_files.append((bpath, arc_bios))
            zip_name = f"{spec['id']}-{abi}.zip"
            out_zip = CORES_OUT / zip_name
            zip_size, raw_size, zip_sha = build_zip(out_zip, zip_files)
            if abi == "arm64-v8a":
                total_zip_arm64 += zip_size
            else:
                total_zip_armv7 += zip_size
            abis_map[abi] = {
                "url": f"{BASE_URL}/cores/{zip_name}",
                "sizeBytes": zip_size,
                "installedSizeBytes": raw_size,
                "sha256": zip_sha,
                "soSha256": sha256_file(so_path),
            }
        manifest_entries.append(
            {
                "id": spec["id"],
                "consoleIds": spec["consoleIds"],
                "name": spec["name"],
                "coreFile": spec["coreFile"],
                "type": spec["type"],
                "light": spec["light"],
                "bundledInTvLight": False,
                "bundledOnly": False,
                "requiresTurnip": spec["requiresTurnip"],
                "description": spec["description"],
                "abis": abis_map,
            }
        )

    shared_assets = {}
    for variant in ("turnip_aio", "turnip_a8xx"):
        src = TURNIP_DIR / f"{variant}.zip"
        if not src.is_file():
            continue
        dst = DRIVERS_OUT / f"{variant}.zip"
        shutil.copy2(src, dst)
        shared_assets[variant] = {
            "id": variant,
            "relativePath": f"xendroid/{variant}.zip",
            "url": f"{BASE_URL}/drivers/{variant}.zip",
            "sizeBytes": dst.stat().st_size,
            "sha256": sha256_file(dst),
        }

    manifest = {
        "schemaVersion": 2,
        "updatedAt": datetime.datetime.now(datetime.timezone.utc).replace(microsecond=0).isoformat(),
        "baseUrl": BASE_URL,
        "sharedAssets": shared_assets,
        "emulators": manifest_entries,
    }

    for target in (OUT_DIR / "emulators_manifest.json", ROOT / "tool/emulators_manifest.json"):
        target.write_text(json.dumps(manifest, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")

    print(f"Empaquetados {len(manifest_entries)} emuladores + {len(shared_assets)} drivers Turnip en {OUT_DIR}")
    print(f"Total ZIP arm64-v8a: {total_zip_arm64 / (1024*1024):.1f} MB | armeabi-v7a: {total_zip_armv7 / (1024*1024):.1f} MB")
    print(f"{'ID':<10} {'Tipo':<7} {'arm64 ZIP':>10} {'armv7 ZIP':>10} {'BIOS/Turnip'}")
    for e in manifest_entries:
        a64 = e["abis"].get("arm64-v8a")
        a32 = e["abis"].get("armeabi-v7a")
        s64 = f"{a64['sizeBytes']/(1024*1024):.1f} MB" if a64 else "-"
        s32 = f"{a32['sizeBytes']/(1024*1024):.1f} MB" if a32 else "-"
        extra = "Turnip" if e["requiresTurnip"] else ("BIOS" if e["id"] in ("ps1", "nds", "ps2") else "-")
        if e["id"] == "xbox":
            extra = "BIOS+Turnip"
        print(f"{e['id']:<10} {e['type']:<7} {s64:>10} {s32:>10} {extra}")


if __name__ == "__main__":
    main()
