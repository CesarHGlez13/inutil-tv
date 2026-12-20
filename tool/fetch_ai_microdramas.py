#!/usr/bin/env python3
"""Siembra el catálogo empaquetado de microdramas/series IA de StardustTV.

Fuentes verificadas (2026-12-15):
- `https://www.stardusttv.net/sitemap.xml` -> `sitemap-videos-*.xml` con las
  URLs de TODOS los episodios (`/es/episodes/01-<slug>-<vidId>`).
- Cada página de episodio embebe `__NUXT_DATA__` con la lista completa de
  episodios de la serie y sus `filepath` HLS (`https://v.stardust-tv.com/prod/...m3u8`),
  verificados públicos (HTTP 200 sin firma).
- Portadas en `https://assets.stardusttv.cc/<vidId>/...`.

Uso:
  python3 tool/fetch_ai_microdramas.py --limit 400
  python3 tool/fetch_ai_microdramas.py --limit 0   # todo el sitemap

Salida: `assets/ai_microdramas.json` (formato compatible con
`AiMicrodramaService.parseCatalogJson`).
"""
from __future__ import annotations

import argparse
import json
import os
import re
import sys
import time
import urllib.request
from concurrent.futures import ThreadPoolExecutor, as_completed
from html import unescape

BASE = "https://www.stardusttv.net"
UA = "Mozilla/5.0 (Linux; Android 13; Kona for arm64) AppleWebKit/537.36"


def http_get(url: str, timeout: int = 20) -> bytes:
    req = urllib.request.Request(url, headers={"User-Agent": UA, "Accept-Language": "es-ES,es;q=0.9"})
    with urllib.request.urlopen(req, timeout=timeout) as r:
        return r.read()


def http_get_curl(url: str, timeout: int = 25) -> bytes:
    """Respaldo vía curl (maneja mejor TLS/cookies que urllib ante el WAF)."""
    import subprocess

    r = subprocess.run(
        ["curl", "-sL", "--compressed", "-m", str(timeout), "-A", UA,
         "-H", "Accept-Language: es-ES,es;q=0.9", url],
        capture_output=True,
    )
    if r.returncode != 0 or not r.stdout:
        raise RuntimeError(f"curl failed rc={r.returncode}")
    return r.stdout


def fetch_html(url: str) -> str:
    """Obtiene el HTML de una página; reintenta con curl si el WAF bloquea urllib."""
    try:
        html = http_get(url).decode(errors="ignore")
    except Exception:
        html = http_get_curl(url).decode(errors="ignore")
    # El WAF de StardustTV devuelve una página de "access limit" con HTTP 200;
    # detectarla para que el llamador pueda reintentar más tarde.
    if "reached your access limit" in html or "access limit" in html[:4000]:
        raise RuntimeError("WAF access limit")
    return html


def sitemap_video_urls() -> list[str]:
    idx = http_get(f"{BASE}/sitemap.xml").decode(errors="ignore")
    parts = re.findall(r"<loc>([^<]+)</loc>", idx)
    urls: list[str] = []
    for p in parts:
        if "sitemap-videos" not in p:
            continue
        xml = http_get(p).decode(errors="ignore")
        for loc in re.findall(r"<loc>([^<]+)</loc>", xml):
            if "/es/episodes/" in loc:
                urls.append(loc)
    return urls


def parse_nuxt(html: str):
    """Devuelve (video_info, episodes, m3u8_ep1) resueltos desde __NUXT_DATA__."""
    m = re.search(r'__NUXT_DATA__"[^>]*>(.*?)</script>', html, re.S)
    if not m:
        return None, [], ""
    try:
        data = json.loads(m.group(1))
    except Exception:
        return None, [], ""

    def res(v, depth=0):
        if depth > 10:
            return v
        if isinstance(v, int) and 0 <= v < len(data):
            return res(data[v], depth + 1)
        if isinstance(v, list):
            return [res(x, depth + 1) for x in v]
        if isinstance(v, dict):
            return {k: res(x, depth + 1) for k, x in v.items()}
        return v

    def walk(v):
        if isinstance(v, dict) and "episode_total" in v and ("name" in v or "english_name" in v):
            yield v
        elif isinstance(v, list):
            for x in v:
                yield from walk(x)
        elif isinstance(v, dict):
            for x in v.values():
                yield from walk(x)

    info = None
    for o in walk(res(data)):
        if isinstance(o.get("id"), int) and o.get("id") > 1000:
            info = o
            break
    if info is None:
        return None, [], ""
    eps = []
    s = json.dumps(res(data), ensure_ascii=False)
    # Cada episodio expone su `filepath` HLS y `coin_count` (0 = gratis).
    # El payload Nuxt serializa los objetos con sus valores ya resueltos, por
    # lo que `filepath` es una URL literal y `coin_count` un entero.
    ep_re = re.compile(
        r'\{"id": \d+, "vid": \d+.*?"filepath": "(https://[^"]+\.m3u8)".*?'
        r'"coin_count": (\d+)',
    )
    for em in ep_re.finditer(s):
        eps.append({"url": em.group(1), "coins": int(em.group(2))})
    return info, eps, (eps[0]["url"] if eps else "")


def fetch_series(url: str, retries: int = 3, pause: float = 2.0):
    vid = url.rstrip("/").split("-")[-1]
    html = None
    for attempt in range(retries):
        try:
            html = fetch_html(url)
            break
        except RuntimeError as e:
            if "access limit" in str(e) and attempt < retries - 1:
                time.sleep(pause * (attempt + 1))
                continue
            return None
        except Exception:
            return None
    if html is None:
        return None
    info, eps, _ = parse_nuxt(html)
    if not info or not eps:
        return None
    # "Gratis y completo": conservar SOLO la temporada completa de episodios
    # gratuitos (coin_count == 0). Si una serie tiene episodios de pago, se
    # descartan para no mostrar un catálogo cortado a mitad con muro de pago.
    free_eps = [e for e in eps if e.get("coins", 0) == 0]
    if not free_eps:
        return None
    total = info.get("episode_total")
    try:
        total = int(total)
    except Exception:
        total = len(eps)
    # Serie completa = todos sus episodios son gratis. Si solo hay parte gratis,
    # la descartamos (evita series truncas con paywall a la mitad).
    if total > 0 and len(free_eps) < total:
        return None
    eps = free_eps
    name = str(info.get("name") or info.get("english_name") or "").strip()
    if not name:
        return None
    intro = str(info.get("intro") or "").strip()
    cat = info.get("category")
    cat = str(cat).strip() if isinstance(cat, str) else ""
    plays = info.get("plays_num")
    if isinstance(plays, str):
        m2 = re.search(r"([\d.]+)(k|m)?", plays, re.I)
        try:
            plays = int(float(m2.group(1)) * (1000 if (m2.group(2) or "").lower() == "k" else 1_000_000 if (m2.group(2) or "").lower() == "m" else 1))
        except Exception:
            plays = 0
    else:
        try:
            plays = int(plays)
        except Exception:
            plays = 0
    episodes = []
    for i, e in enumerate(eps, 1):
        episodes.append(
            {
                "id": f"sd_{vid}_e{i}",
                "title": f"Episodio {i}",
                "seasonNumber": 1,
                "episodeNumber": i,
                "duration": "",
                "thumbnail": str(info.get("cover_path") or f"https://assets.stardusttv.cc/{vid}/cover.jpg"),
                "slug": f"hls:{e['url']}",
                "provider": "stardust",
                "overview": "",
            }
        )
    return {
        "id": f"sd_{vid}",
        "title": unescape(name),
        "poster": str(info.get("cover_path") or f"https://assets.stardusttv.cc/{vid}/cover.jpg"),
        "backdrop": "",
        "overview": unescape(intro)[:400],
        "year": "2026",
        "genre": f"Microdrama IA · {cat}" if cat else "Microdrama IA",
        "rating": "8.0",
        "duration": f"{len(eps)} caps",
        "isSeries": True,
        "isAnime": False,
        "slug": f"hls:{eps[0]['url']}",
        "provider": "stardust",
        "quality": "1080p · IA",
        "episodeCount": len(eps),
        "plays": plays,
        "episodes": episodes,
    }


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--limit", type=int, default=0, help="0 = todo el sitemap")
    ap.add_argument("--workers", type=int, default=4)
    ap.add_argument("--out", default="assets/ai_microdramas.json")
    ap.add_argument(
        "--merge",
        action="store_true",
        help="Fusiona con el catálogo existente conservando las series ya traídas",
    )
    ap.add_argument(
        "--start",
        type=int,
        default=0,
        help="Índice de inicio dentro de la lista de URLs del sitemap",
    )
    args = ap.parse_args()

    print("Descargando sitemap...", flush=True)
    urls = sitemap_video_urls()
    print(f"Episodios en sitemap: {len(urls)}", flush=True)
    if args.start:
        urls = urls[args.start:]
    if args.limit:
        urls = urls[: args.limit]

    # Series ya empaquetadas (se conservan al fusionar)
    existing: dict[str, dict] = {}
    if args.merge and os.path.exists(args.out):
        try:
            with open(args.out, encoding="utf-8") as f:
                for it in json.load(f):
                    existing[it["id"]] = it
            print(f"Catálogo previo: {len(existing)} series", flush=True)
        except Exception:
            pass

    items: list[dict] = []
    seen_vid: set[str] = set(existing.keys())
    done = 0
    waf_hits = 0
    with ThreadPoolExecutor(max_workers=args.workers) as ex:
        futs = {ex.submit(fetch_series, u): u for u in urls}
        for fut in as_completed(futs):
            done += 1
            if done % 100 == 0:
                print(
                    f"  progreso {done}/{len(urls)} -> +{len(items)} nuevas "
                    f"(WAF limit: {waf_hits})",
                    flush=True,
                )
            r = fut.result()
            if not r:
                waf_hits += 1
                continue
            vid = r["id"].split("_")[1]
            if vid in seen_vid:
                continue
            seen_vid.add(vid)
            items.append(r)

    merged = {**existing, **{it["id"]: it for it in items}}
    out_items = list(merged.values())
    out_items.sort(key=lambda x: -x.get("plays", 0))
    for it in out_items:
        it.pop("plays", None)
    with open(args.out, "w", encoding="utf-8") as f:
        json.dump(out_items, f, ensure_ascii=False, indent=1)
    print(
        f"OK: {len(items)} nuevas + {len(existing)} previas = {len(out_items)} series -> {args.out}",
        flush=True,
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())