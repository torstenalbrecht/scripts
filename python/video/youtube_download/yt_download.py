#!/usr/bin/env python3
"""yt_download.py – YouTube-Videos/Livestreams per yt-dlp herunterladen.

Nutzung:
    python yt_download.py <URL> [URL ...] [-o ZIELORDNER] [-q 1080] [--audio] [--from-start]
"""

from __future__ import annotations

import argparse
import os
import shutil
import sys
from pathlib import Path
from urllib.parse import parse_qs, urlencode, urlparse, urlunparse

try:
    import yt_dlp
except ImportError:
    sys.exit("yt-dlp fehlt: pip install -U yt-dlp")


def clean_url(url: str) -> str:
    """Entfernt Tracking-Parameter wie ?si=..."""
    parts = urlparse(url)
    query = {k: v for k, v in parse_qs(parts.query).items() if k not in {"si", "feature"}}
    return urlunparse(parts._replace(query=urlencode(query, doseq=True)))


def build_options(args: argparse.Namespace) -> dict:
    outdir = Path(args.output).expanduser()
    outdir.mkdir(parents=True, exist_ok=True)

    opts: dict = {
        "outtmpl": str(outdir / "%(upload_date>%Y-%m-%d)s - %(title)s [%(id)s].%(ext)s"),
        "restrictfilenames": True,
        "noplaylist": True,
        "concurrent_fragment_downloads": 4,
        "retries": 10,
        "fragment_retries": 10,
        "writethumbnail": True,
        "postprocessors": [
            {"key": "FFmpegMetadata", "add_chapters": True},
            {"key": "EmbedThumbnail"},
        ],
        # Falls ein Stream noch nicht begonnen hat: alle 60 s neu prüfen
        "wait_for_video": (60, 600),
    }

    if args.audio:
        opts["format"] = "bestaudio[ext=m4a]/bestaudio"
        opts["postprocessors"].insert(
            0, {"key": "FFmpegExtractAudio", "preferredcodec": "m4a"}
        )
    else:
        # H.264 + AAC bevorzugen: läuft überall (QuickTime, iPhone, TV).
        # Gibt es das nicht, nimmt yt-dlp das Nächstbeste und packt es trotzdem in MP4.
        sort = ["vcodec:h264", "acodec:aac"]
        if args.quality:
            sort.insert(0, f"res:{args.quality}")
        # Erst explizit H.264 + AAC verlangen, nur als letzte Rückfallebene etwas anderes
        opts["format"] = (
            "bv*[vcodec^=avc1]+ba[acodec^=mp4a]/b[vcodec^=avc1]/bv*+ba/b"
        )
        opts["format_sort"] = sort
        opts["merge_output_format"] = "mp4"
        opts["postprocessors"].insert(
            0, {"key": "FFmpegVideoRemuxer", "preferedformat": "mp4"}
        )

    if args.from_start:
        opts["live_from_start"] = True

    # Gegen "Sign in to confirm you're not a bot"
    if args.cookies:
        cookie_file = Path(args.cookies).expanduser()
        if not cookie_file.is_file():
            sys.exit(f"Cookie-Datei nicht gefunden: {cookie_file}")
        opts["cookiefile"] = str(cookie_file)
    elif args.cookies_from_browser:
        opts["cookiesfrombrowser"] = (args.cookies_from_browser,)

    return opts


def main() -> int:
    parser = argparse.ArgumentParser(description="YouTube-Download via yt-dlp")
    parser.add_argument("urls", nargs="+", help="eine oder mehrere Video-URLs")
    parser.add_argument("-o", "--output", default="~/Downloads/youtube", help="Zielordner")
    parser.add_argument("-q", "--quality", type=int, help="max. Auflösung, z. B. 1080")
    parser.add_argument("--audio", action="store_true", help="nur Audio (m4a)")
    parser.add_argument("--from-start", action="store_true",
                        help="laufenden Livestream von Anfang an mitschneiden")
    parser.add_argument("--cookies", default=os.environ.get("YTDL_COOKIES_FILE"),
                        help="cookies.txt im Netscape-Format (gegen Bot-Check)")
    parser.add_argument("--cookies-from-browser", metavar="BROWSER",
                        help="Cookies direkt aus Browser lesen, z. B. firefox, chrome, safari "
                             "(nur ohne Container)")
    args = parser.parse_args()

    if not shutil.which("ffmpeg"):
        print("Warnung: ffmpeg nicht gefunden – Zusammenführen/Thumbnails schlagen fehl.",
              file=sys.stderr)

    urls = [clean_url(u) for u in args.urls]
    with yt_dlp.YoutubeDL(build_options(args)) as ydl:
        return ydl.download(urls)


if __name__ == "__main__":
    sys.exit(main())