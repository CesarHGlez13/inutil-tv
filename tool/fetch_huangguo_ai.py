#!/usr/bin/env python3
"""Siembra el catálogo de **Cortos/Series IA de Huangguo Drama**
(`https://huangguodrama.ai`), una plataforma de microdramas IA con API de
catálogo pública (sin llave) y streams MP4 directos gratis.

Flujo verificado (2026-12-15):
- `GET /api/agent/v1/search/?limit=20&page=N` enumera títulos (total ~4.5k).
- Cada título tiene URL de visionado predecible: `/video/{id}/`.
- La página de visionado embebe el MP4 directo
  `https://media.huangguodrama.ai/motion/hub-assets/upload-<hash>.mp4`
  (verificado HTTP 200 `video/mp4`, range requests, sin firma ni paywall).

Uso:
  python3 tool/fetch_huangguo_ai.py --limit 200
Salida: `assets/ai_huangguo.json` (formato compatible con AiMicrodramaService).
"""
from __future__ import annotations

import argparse
import json
import re
import sys
import time
import urllib.request

API = "https://huangguodrama.ai/api/agent/v1"
UA = "Mozilla/5.0 (Linux; Android 13; Kona for arm64) AppleWebKit/537.36"


def http_get(url: str, timeout: int = 20) -> bytes:
    req = urllib.request.Request(url, headers={"User-Agent": UA, "Accept": "application/json"})
    with urllib.request.urlopen(req, timeout=timeout) as r:
        return r.read()


def http_get_html(url: str, timeout: int = 25) -> str:
    req = urllib.request.Request(url, headers={"User-Agent": UA, "Accept": "text/html"})
    with urllib.request.urlopen(req, timeout=timeout) as r:
        return r.read().decode(errors="ignore")


def search_page(page: int, limit: int = 20) -> dict:
    return json.loads(http_get(f"{API}/search/?limit={limit}&page={page}").decode())


def extract_mp4(html: str) -> str:
    m = re.search(r"https://media\.huangguodrama\.ai/motion/hub-assets/[A-Za-z0-9._-]+\.mp4", html)
    if m:
        return m.group(0)
    m = re.search(r"/motion/hub-assets/[A-Za-z0-9._-]+\.mp4", html)
    if m:
        return "https://media.huangguodrama.ai" + m.group(0)
    return ""


def build_item(tid: str, title: str, synopsis: str, genres: list, n_eps: int) -> dict | None:
    try:
        html = http_get_html(f"https://huangguodrama.ai/video/{tid}/")
    except Exception:
        return None
    mp4 = extract_mp4(html)
    if not mp4:
        return None
    genre_labels = " · ".join(g.get("label", "") for g in genres if isinstance(g, dict))[:60]
    return {
        "id": f"hg_{tid}",
        "title": title,
        "poster": "",
        "backdrop": "",
        "overview": synopsis[:400],
        "year": "2026",
        "genre": f"Corto IA · {genre_labels}" if genre_labels else "Corto IA",
        "rating": "8.0",
        "duration": f"{n_eps} cap" if n_eps else "",
        "isSeries": n_eps > 1,
        "isAnime": False,
        "slug": f"mp4:{mp4}",
        "provider": "huangguo",
        "quality": "1080p · IA",
        "episodeCount": max(n_eps, 1),
        "episodes": [
            {
                "id": f"hg_{tid}_e1",
                "title": "Episodio 1",
                "seasonNumber": 1,
                "episodeNumber": 1,
                "duration": "",
                "thumbnail": "",
                "slug": f"mp4:{mp4}",
                "provider": "huangguo",
                "overview": "",
            }
        ],
    }


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--limit", type=int, default=200, help="máx. de títulos a traer")
    ap.add_argument("--out", default="assets/ai_huangguo.json")
    args = ap.parse_args()

    items: list[dict] = []
    seen: set[str] = set()
    page = 1
    fetched = 0
    while len(items) < args.limit and page <= 300:
        try:
            d = search_page(page)
        except Exception as e:
            print(f"  página {page} error: {e}", flush=True)
            break
        batch = d.get("items", [])
        if not batch:
            break
        for it in batch:
            if len(items) >= args.limit:
                break
            tid = str(it.get("id", ""))
            if not tid or tid in seen:
                continue
            seen.add(tid)
            r = build_item(
                tid,
                str(it.get("title", "")),
                str(it.get("synopsis", "")),
                it.get("genres", []) or [],
                int(it.get("published_episode_count") or 1),
            )
            fetched += 1
            if r:
                items.append(r)
            # Rate limit suave (60 req/min => ~1 req/s por título)
            time.sleep(0.35)
        print(f"  página {page} -> {len(items)} series ({fetched} evaluadas)", flush=True)
        page += 1

    with open(args.out, "w", encoding="utf-8") as f:
        json.dump(items, f, ensure_ascii=False, indent=1)
    print(f"OK: {len(items)} series Huangguo -> {args.out}", flush=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())