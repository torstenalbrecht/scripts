FROM python:3.12-slim

RUN apt-get update \
 && apt-get install -y --no-install-recommends ffmpeg \
 && rm -rf /var/lib/apt/lists/*

# Deno als JavaScript-Runtime – YouTube liefert ohne sie nicht mehr alle Formate
COPY --from=denoland/deno:bin /deno /usr/local/bin/deno

# yt-dlp mit Extras (yt-dlp-ejs für die JS-Challenges, mutagen für Thumbnails).
# Bei jedem Build frisch – YouTube ändert oft etwas.
ARG YTDLP_VERSION=
RUN pip install --no-cache-dir -U "yt-dlp[default]${YTDLP_VERSION:+==$YTDLP_VERSION}"

RUN useradd -m -u 1000 dl
USER dl
WORKDIR /home/dl

COPY --chown=dl yt_download.py /usr/local/bin/yt_download.py

ENTRYPOINT ["python", "/usr/local/bin/yt_download.py", "-o", "/downloads"]