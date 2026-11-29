#!/usr/bin/env python3
"""
Validador y reparador en vivo de catálogos y espejos de InútilTV (tvtv).

Uso:
  python3 tool/validate_and_repair_catalog.py --check
  python3 tool/validate_and_repair_catalog.py --repair
"""

from __future__ import annotations

import argparse
import concurrent.futures
import json
import re
import ssl
import sys
import unicodedata
import urllib.error
import urllib.parse
import urllib.request
from collections import Counter
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
CHANNELS_PATH = ROOT / "assets" / "channels_master.json"
VOD_PATH = ROOT / "assets" / "vod_master.json"

CTX = ssl.create_default_context()
CTX.check_hostname = False
CTX.verify_mode = ssl.CERT_NONE

UA = (
    "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 "
    "(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
)

TDT_URL = "https://www.tdtchannels.com/lists/tv.json"
M3U_FEEDS = [
    "https://iptv-org.github.io/iptv/countries/mx.m3u",
    "https://iptv-org.github.io/iptv/countries/es.m3u",
    "https://iptv-org.github.io/iptv/countries/ar.m3u",
    "https://iptv-org.github.io/iptv/countries/co.m3u",
    "https://iptv-org.github.io/iptv/countries/cl.m3u",
    "https://iptv-org.github.io/iptv/countries/us.m3u",
    "https://iptv-org.github.io/iptv/categories/sports.m3u",
    "https://iptv-org.github.io/iptv/categories/movies.m3u",
    "https://iptv-org.github.io/iptv/categories/kids.m3u",
    "https://iptv-org.github.io/iptv/categories/news.m3u",
    "https://iptv-org.github.io/iptv/categories/entertainment.m3u",
    "https://raw.githubusercontent.com/Free-TV/IPTV/master/playlist.m3u8",
]

VOD_MIRRORS = {
    "Poseidon": [
        "https://www.poseidonhd2.co",
        "https://wv3.cuevana3.eu",
        "https://cuevana.biz",
    ],
    "SeriesKao": [
        "https://serieskao.top",
    ],
    "PelisFlix": [
        "https://pelisflix1.guru",
        "https://pelisflix.bio",
    ],
    "JKAnime": [
        "https://jkanime.net",
    ],
    "TioAnime": [
        "https://tioanime.com",
    ],
    "VidHide": [
        "https://callistanise.com",
        "https://peytonepre.com",
        "https://smoothpre.com",
        "https://dhtpre.com",
        "https://vidhidevip.com",
        "https://vidhideplus.com",
        "https://bingezove.com",
        "https://niikaplayerr.com",
    ],
    "StreamWish": [
        "https://swhoi.com",
        "https://jodwish.com",
        "https://embedwish.com",
        "https://swishsrv.com",
        "https://uqloads.xyz",
        "https://iplayerhls.com",
        "https://cdnwish.com",
    ],
}


def strip_accents(s: str) -> str:
    return "".join(
        c for c in unicodedata.normalize("NFD", s) if unicodedata.category(c) != "Mn"
    )


def channel_key(name: str) -> str:
    s = strip_accents(name).lower()
    s = re.sub(r"\([^)]*\)|\[[^\]]*\]", " ", s)
    s = re.sub(r"\b\d+\.\d+\b", " ", s)
    s = re.sub(
        r"\b(hd|fhd|uhd|4k|sd|1080p|720p|480p|360p|live|tv|mexico|espana|spain)\b",
        " ",
        s,
    )
    return re.sub(r"[^a-z0-9]+", " ", s).strip()


def is_playlist_url(url: str) -> bool:
    u = url.lower()
    return any(
        tok in u for tok in (".m3u8", ".m3u", ".mpd", "master.txt", "playlist", "chunklist")
    )


def probe_url(url: str, extra_headers: dict | None = None, timeout: int = 9) -> tuple[bool, str]:
    headers = {"User-Agent": UA, "Accept": "*/*"}
    if extra_headers:
        for k, v in extra_headers.items():
            if v:
                headers[k] = v
    if not is_playlist_url(url) and "Range" not in headers:
        headers["Range"] = "bytes=0-16383"

    req = urllib.request.Request(url, method="GET", headers=headers)
    try:
        with urllib.request.urlopen(req, timeout=timeout, context=CTX) as resp:
            status = getattr(resp, "status", 200)
            if status >= 400:
                return False, f"http_{status}"
            ct = (resp.headers.get("Content-Type") or "").lower()
            chunk = resp.read(2048)
            if not chunk:
                return False, "empty_body"
            lower_head = chunk[:256].lstrip().lower()
            if lower_head.startswith(b"<!doctype html") or lower_head.startswith(b"<html"):
                return False, f"html_body({ct})"
            return True, f"http_{status}"
    except urllib.error.HTTPError as e:
        if e.code in (400, 405, 416, 501) and "Range" in headers:
            no_range = {k: v for k, v in headers.items() if k != "Range"}
            req2 = urllib.request.Request(url, method="GET", headers=no_range)
            try:
                with urllib.request.urlopen(req2, timeout=timeout, context=CTX) as resp2:
                    chunk2 = resp2.read(1024)
                    if resp2.status < 400 and chunk2:
                        head2 = chunk2[:256].lstrip().lower()
                        if head2.startswith(b"<!doctype html") or head2.startswith(b"<html"):
                            return False, "html_body"
                        return True, f"http_{resp2.status}_norange"
            except urllib.error.HTTPError as e2:
                return False, f"http_{e2.code}"
            except Exception as e2:
                return False, type(e2).__name__
        return False, f"http_{e.code}"
    except Exception as e:
        return False, type(e).__name__


def fetch_text(url: str, timeout: int = 12) -> str:
    req = urllib.request.Request(url, headers={"User-Agent": UA})
    with urllib.request.urlopen(req, timeout=timeout, context=CTX) as resp:
        return resp.read().decode("utf-8", errors="replace")


def load_live_backups() -> dict[str, list[dict]]:
    """Returns map: channel_key(name) -> list[{url, headers, quality, server}]."""
    by_key: dict[str, list[dict]] = {}
    seen_urls: set[str] = set()

    def add_candidate(name: str, url: str, server: str, headers: dict | None = None):
        k = channel_key(name)
        if not k or not url.startswith("http") or url in seen_urls:
            return
        seen_urls.add(url)
        by_key.setdefault(k, []).append(
            {
                "url": url,
                "quality": "HD · Señal Reparada",
                "headers": headers or {},
                "server": server,
            }
        )

    # 1. TDTChannels
    try:
        tdt = json.loads(fetch_text(TDT_URL))
        for country in tdt.get("countries", []):
            for amb in country.get("ambits", []):
                for ch in amb.get("channels", []):
                    name = (ch.get("name") or "").strip()
                    for opt in ch.get("options", []):
                        u = (opt.get("url") or "").strip()
                        fmt = (opt.get("format") or "").lower()
                        if u.startswith("http") and ("m3u8" in fmt or ".m3u8" in u):
                            add_candidate(name, u, "tdtchannels")
    except Exception as e:
        print(f"[warn] tdtchannels fetch error: {e}")

    # 2. M3U feeds
    def parse_m3u(feed_url: str) -> list[tuple[str, str]]:
        out: list[tuple[str, str]] = []
        try:
            txt = fetch_text(feed_url)
        except Exception:
            return out
        pending_name = None
        for raw in txt.splitlines():
            line = raw.strip()
            if not line:
                continue
            if line.startswith("#EXTINF:"):
                comma = line.rfind(",")
                pending_name = line[comma + 1 :].strip() if comma != -1 else None
            elif not line.startswith("#") and line.startswith("http"):
                if pending_name:
                    out.append((pending_name, line))
                pending_name = None
        return out

    with concurrent.futures.ThreadPoolExecutor(max_workers=8) as ex:
        for items in ex.map(parse_m3u, M3U_FEEDS):
            for name, u in items:
                add_candidate(name, u, "iptv-sync")

    return by_key


def validate_and_repair_channels(repair: bool) -> dict:
    channels = json.loads(CHANNELS_PATH.read_text(encoding="utf-8"))
    tasks = [
        (ci, si, src["url"], src.get("headers") or {})
        for ci, ch in enumerate(channels)
        for si, src in enumerate(ch.get("sources", []))
    ]
    probe_results: dict[tuple[int, int], tuple[bool, str]] = {}
    with concurrent.futures.ThreadPoolExecutor(max_workers=40) as ex:
        futs = {
            ex.submit(probe_url, url, hdrs, 9): (ci, si)
            for ci, si, url, hdrs in tasks
        }
        for fut in concurrent.futures.as_completed(futs):
            ci, si = futs[fut]
            probe_results[(ci, si)] = fut.result()

    reasons = Counter()
    dead_channels = []
    partial_channels = []
    ok_urls = 0
    dead_urls = 0

    for ci, ch in enumerate(channels):
        alive_srcs = []
        bad_srcs = []
        for si, src in enumerate(ch.get("sources", [])):
            ok, reason = probe_results[(ci, si)]
            if ok:
                ok_urls += 1
                alive_srcs.append(src)
            else:
                dead_urls += 1
                reasons[reason] += 1
                bad_srcs.append((src["url"], reason))
        if not alive_srcs:
            dead_channels.append((ci, ch, bad_srcs))
        elif bad_srcs:
            partial_channels.append((ci, ch, alive_srcs, bad_srcs))

    print(
        f"[CHANNELS] {len(channels) - len(dead_channels)}/{len(channels)} vivos "
        f"({len(dead_channels)} caídos totales, {len(partial_channels)} con fuente parcial caída) | "
        f"URLs: {ok_urls} ok / {dead_urls} caídas"
    )
    if reasons:
        print(f"  Motivos: {reasons.most_common(10)}")

    repaired_from_backup = 0
    pruned_dead_sources = 0
    removed_channels = 0

    if repair:
        backups = load_live_backups()
        used_urls: set[str] = {
            src["url"]
            for ci, ch in enumerate(channels)
            for si, src in enumerate(ch.get("sources", []))
            if probe_results[(ci, si)][0]
        }

        # Prune dead URLs from partially-dead channels first
        for ci, ch, alive_srcs, bad_srcs in partial_channels:
            ch["sources"] = alive_srcs
            pruned_dead_sources += len(bad_srcs)

        # Try replacing the all-dead channels with validated backup URLs
        candidate_jobs = []
        for ci, ch, _ in dead_channels:
            k = channel_key(ch["name"])
            cands = [c for c in backups.get(k, []) if c["url"] not in used_urls][:5]
            if cands:
                candidate_jobs.append((ci, cands))

        cand_results: dict[tuple[int, int], bool] = {}
        with concurrent.futures.ThreadPoolExecutor(max_workers=24) as ex:
            futs = {
                ex.submit(probe_url, c["url"], c.get("headers"), 8): (ci, idx)
                for ci, cands in candidate_jobs
                for idx, c in enumerate(cands)
            }
            for fut in concurrent.futures.as_completed(futs):
                ci, idx = futs[fut]
                ok, _ = fut.result()
                cand_results[(ci, idx)] = ok

        repaired_indices: set[int] = set()
        for ci, cands in candidate_jobs:
            chosen = []
            for idx, c in enumerate(cands):
                if cand_results.get((ci, idx)) and c["url"] not in used_urls:
                    used_urls.add(c["url"])
                    chosen.append(c)
                    if len(chosen) >= 2:
                        break
            if chosen:
                channels[ci]["sources"] = chosen
                repaired_indices.add(ci)
                repaired_from_backup += 1

        dead_indices = {ci for ci, _, _ in dead_channels} - repaired_indices
        removed_channels = len(dead_indices)
        repaired_list = [ch for ci, ch in enumerate(channels) if ci not in dead_indices]

        # Enforce zero duplicate URLs globally
        global_urls: set[str] = set()
        final_list = []
        for ch in repaired_list:
            dedup_sources = []
            for src in ch.get("sources", []):
                u = src["url"]
                if u not in global_urls:
                    global_urls.add(u)
                    dedup_sources.append(src)
            if dedup_sources:
                ch["sources"] = dedup_sources
                final_list.append(ch)

        CHANNELS_PATH.write_text(
            json.dumps(final_list, ensure_ascii=False, indent=2) + "\n",
            encoding="utf-8",
        )
        print(
            f"  [REPAIR] Canales reparados desde respaldos en vivo: {repaired_from_backup} | "
            f"Fuentes caídas removidas: {pruned_dead_sources} | "
            f"Canales irrecuperables removidos: {removed_channels} | "
            f"Total final channels_master.json: {len(final_list)}"
        )

    return {
        "total": len(channels),
        "dead_channels": len(dead_channels),
        "partial_channels": len(partial_channels),
        "repaired": repaired_from_backup,
        "removed": removed_channels,
    }


def validate_and_repair_vod(repair: bool) -> dict:
    items = json.loads(VOD_PATH.read_text(encoding="utf-8"))
    tasks = []
    for vi, item in enumerate(items):
        for si, src in enumerate(item.get("sources", [])):
            tasks.append(("top", vi, -1, si, src["url"], src.get("headers") or {}))
        for ei, ep in enumerate(item.get("episodes", [])):
            for si, src in enumerate(ep.get("sources", [])):
                tasks.append(("ep", vi, ei, si, src["url"], src.get("headers") or {}))

    results = {}
    # archive.org throttles >10 concurrent requests
    with concurrent.futures.ThreadPoolExecutor(max_workers=8) as ex:
        futs = {
            ex.submit(probe_url, url, hdrs, 14): (kind, vi, ei, si)
            for kind, vi, ei, si, url, hdrs in tasks
        }
        for fut in concurrent.futures.as_completed(futs):
            results[futs[fut]] = fut.result()

    dead_items = []
    ok_urls = 0
    dead_urls = 0
    for vi, item in enumerate(items):
        top_alive = [
            src
            for si, src in enumerate(item.get("sources", []))
            if results[("top", vi, -1, si)][0]
        ]
        ok_urls += len(top_alive)
        dead_urls += len(item.get("sources", [])) - len(top_alive)

        ep_alive_count = 0
        for ei, ep in enumerate(item.get("episodes", [])):
            alive_ep_srcs = [
                src
                for si, src in enumerate(ep.get("sources", []))
                if results[("ep", vi, ei, si)][0]
            ]
            ok_urls += len(alive_ep_srcs)
            dead_urls += len(ep.get("sources", [])) - len(alive_ep_srcs)
            if alive_ep_srcs:
                ep_alive_count += 1
            if repair:
                ep["sources"] = alive_ep_srcs

        if repair:
            item["sources"] = top_alive
            if item.get("episodes"):
                item["episodes"] = [ep for ep in item["episodes"] if ep.get("sources")]

        if not top_alive and ep_alive_count == 0:
            dead_items.append((vi, item.get("title")))

    print(
        f"\n[VOD_MASTER] {len(items) - len(dead_items)}/{len(items)} vivos "
        f"({len(dead_items)} caídos) | URLs: {ok_urls} ok / {dead_urls} caídas"
    )
    if repair and dead_items:
        dead_idx = {vi for vi, _ in dead_items}
        kept = [it for vi, it in enumerate(items) if vi not in dead_idx]
        VOD_PATH.write_text(
            json.dumps(kept, ensure_ascii=False, indent=2) + "\n",
            encoding="utf-8",
        )
        print(f"  [REPAIR] Items caídos removidos de vod_master.json: {len(dead_idx)}")

    return {"total": len(items), "dead": len(dead_items), "ok_urls": ok_urls, "dead_urls": dead_urls}


def probe_mirror_http(url: str, timeout: int = 7) -> tuple[bool, str]:
    req = urllib.request.Request(url, method="GET", headers={"User-Agent": UA, "Accept": "*/*"})
    try:
        with urllib.request.urlopen(req, timeout=timeout, context=CTX) as resp:
            status = getattr(resp, "status", 200)
            return status < 400, f"http_{status}"
    except urllib.error.HTTPError as e:
        return False, f"http_{e.code}"
    except Exception as e:
        return False, type(e).__name__


def validate_vod_mirrors():
    print("\n[MIRRORS VOD & EMBED]")
    all_urls = [(grp, u) for grp, urls in VOD_MIRRORS.items() for u in urls]
    with concurrent.futures.ThreadPoolExecutor(max_workers=16) as ex:
        futs = {ex.submit(probe_mirror_http, u, 7): (grp, u) for grp, u in all_urls}
        by_grp: dict[str, list[str]] = {g: [] for g in VOD_MIRRORS}
        for fut in concurrent.futures.as_completed(futs):
            grp, u = futs[fut]
            ok, reason = fut.result()
            by_grp[grp].append(f"{'OK' if ok else 'DEAD'}({reason}) {u}")
    for grp, rows in by_grp.items():
        rows.sort(key=lambda r: (0 if r.startswith("OK") else 1, r))
        print(f"  {grp}: " + " | ".join(rows))


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--check", action="store_true", help="Solo auditar sin modificar archivos")
    parser.add_argument("--repair", action="store_true", help="Reparar y limpiar URLs/canales/VOD caídos")
    args = parser.parse_args()
    repair = bool(args.repair)

    ch_stats = validate_and_repair_channels(repair=repair)
    vod_stats = validate_and_repair_vod(repair=repair)
    validate_vod_mirrors()

    if not repair and (ch_stats["dead_channels"] > 0 or vod_stats["dead"] > 0):
        sys.exit(2)


if __name__ == "__main__":
    main()
