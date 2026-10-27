#!/usr/bin/env bash
# yt-download.sh – YouTube-Videos/Livestreams per yt-dlp herunterladen
#
# Nutzung:
#   ./yt-download.sh <URL> [Zielordner]
#   ./yt-download.sh "https://www.youtube.com/live/T4io7T6K7p8"
#
# Optionen per Umgebungsvariable:
#   QUALITY=1080   max. Auflösung (Standard: beste verfügbare)
#   AUDIO_ONLY=1   nur Audio als m4a
#   FROM_START=1   laufenden Livestream von Anfang an mitschneiden

set -euo pipefail

URL="${1:-}"
OUTDIR="${2:-$HOME/Downloads/youtube}"

if [[ -z "$URL" ]]; then
  echo "Nutzung: $0 <URL> [Zielordner]" >&2
  exit 1
fi

# Abhängigkeiten prüfen
missing=()
command -v yt-dlp >/dev/null || missing+=(yt-dlp)
command -v ffmpeg >/dev/null || missing+=(ffmpeg)
if (( ${#missing[@]} )); then
  echo "Fehlt: ${missing[*]}" >&2
  echo "macOS:  brew install ${missing[*]}" >&2
  echo "Linux:  pipx install yt-dlp && sudo apt install ffmpeg" >&2
  exit 1
fi

# Tracking-Parameter (?si=...) entfernen
URL="${URL%%\?si=*}"
URL="${URL%%&si=*}"

mkdir -p "$OUTDIR"

args=(
  --output "$OUTDIR/%(upload_date>%Y-%m-%d)s - %(title)s [%(id)s].%(ext)s"
  --restrict-filenames
  --no-playlist
  --embed-metadata
  --embed-thumbnail
  --embed-chapters
  --concurrent-fragments 4
  --retries 10
  --fragment-retries 10
)

if [[ "${AUDIO_ONLY:-0}" == "1" ]]; then
  args+=(-f "bestaudio[ext=m4a]/bestaudio" --extract-audio --audio-format m4a)
else
  # H.264 + AAC bevorzugen (läuft überall), Ergebnis immer als MP4
  sort="vcodec:h264,acodec:aac"
  [[ -n "${QUALITY:-}" ]] && sort="res:${QUALITY},${sort}"
  args+=(-f "bv*[vcodec^=avc1]+ba[acodec^=mp4a]/b[vcodec^=avc1]/bv*+ba/b" -S "$sort" --merge-output-format mp4 --remux-video mp4)
fi

# Livestream-Handling
if [[ "${FROM_START:-0}" == "1" ]]; then
  args+=(--live-from-start)
fi
# Falls der Stream noch nicht begonnen hat: warten und alle 60 s neu prüfen
args+=(--wait-for-video 60)

echo "→ Lade: $URL"
echo "→ Ziel: $OUTDIR"
yt-dlp "${args[@]}" "$URL"
echo "✓ Fertig."