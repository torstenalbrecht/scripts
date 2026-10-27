import subprocess
import shutil
import tkinter as tk
from tkinter import filedialog, messagebox, ttk
from pathlib import Path
from datetime import datetime
import wave
import sys

import numpy as np


# ============================================================
# KONFIGURATION
# ============================================================

# Ein Abschnitt muss mindestens so lang sein
MIN_SONG_LENGTH = 90

# Sehr lange Abschnitte werden ebenfalls als verdächtig markiert
MAX_SONG_LENGTH = 15 * 60

# Analysefenster
ANALYSIS_WINDOW = 0.20

# Mögliche Pause zwischen Liedern
MIN_SILENCE = 1.5

# Stille-Schwelle
SILENCE_THRESHOLD_DB = -32

# Ein deutlicher Lautstärkeabfall kann ebenfalls
# eine Liedgrenze darstellen
DROP_DB = 12

# MP3 Qualität
MP3_BITRATE = "192k"


# ============================================================
# GLOBALE VARIABLEN
# ============================================================

LOG_FILE = None
MP4_FILE = None
TOTAL_DURATION = 0

segments = []


# ============================================================
# LOGGING
# ============================================================

def log(message):

    timestamp = datetime.now().strftime(
        "%Y-%m-%d %H:%M:%S"
    )

    line = f"[{timestamp}] {message}"

    print(line)

    if LOG_FILE:

        with open(
            LOG_FILE,
            "a",
            encoding="utf-8"
        ) as f:

            f.write(line + "\n")


def log_separator():

    log("=" * 75)


# ============================================================
# ZEIT
# ============================================================

def format_time(seconds):

    seconds = max(0, int(seconds))

    h = seconds // 3600
    m = (seconds % 3600) // 60
    s = seconds % 60

    return f"{h:02d}:{m:02d}:{s:02d}"


def parse_time(text):

    text = text.strip()

    try:

        parts = text.split(":")

        if len(parts) == 3:

            h, m, s = parts

            return (
                int(h) * 3600 +
                int(m) * 60 +
                float(s)
            )

        if len(parts) == 2:

            m, s = parts

            return (
                int(m) * 60 +
                float(s)
            )

        return float(text)

    except Exception:

        raise ValueError(
            f"Ungültige Zeit: {text}"
        )


# ============================================================
# FFmpeg
# ============================================================

def check_ffmpeg():

    ffmpeg = shutil.which("ffmpeg")

    if not ffmpeg:

        messagebox.showerror(
            "FFmpeg fehlt",
            "FFmpeg wurde nicht gefunden.\n\n"
            "Bitte FFmpeg installieren und zum PATH hinzufügen."
        )

        return False

    log(f"FFmpeg: {ffmpeg}")

    return True


def run_ffmpeg(command):

    log("FFmpeg:")
    log(" ".join(
        f'"{x}"' if " " in x else x
        for x in command
    ))

    result = subprocess.run(
        command,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        encoding="utf-8",
        errors="replace"
    )

    if result.stderr:

        log(result.stderr)

    log(
        f"Exit-Code: {result.returncode}"
    )

    return result


# ============================================================
# AUDIO EXTRAHIEREN
# ============================================================

def extract_audio(mp4_file, wav_file):

    log_separator()
    log("Extrahiere Audio")

    command = [
        "ffmpeg",
        "-y",
        "-i", str(mp4_file),
        "-vn",
        "-ac", "1",
        "-ar", "16000",
        "-sample_fmt", "s16",
        str(wav_file)
    ]

    result = run_ffmpeg(command)

    if result.returncode != 0:

        raise RuntimeError(
            "Audio konnte nicht extrahiert werden."
        )


# ============================================================
# AUDIO ANALYSIEREN
# ============================================================

def analyse_audio(wav_file):

    log_separator()
    log("Starte Audioanalyse")

    with wave.open(
        str(wav_file),
        "rb"
    ) as wav:

        sample_rate = wav.getframerate()
        frame_count = wav.getnframes()

        raw = wav.readframes(
            frame_count
        )

    samples = np.frombuffer(
        raw,
        dtype=np.int16
    ).astype(np.float32)

    if len(samples) == 0:

        raise RuntimeError(
            "Keine Audiodaten gefunden."
        )

    duration = (
        len(samples) /
        sample_rate
    )

    log(
        f"Dauer: {duration:.2f}s"
    )

    window_size = int(
        sample_rate *
        ANALYSIS_WINDOW
    )

    count = (
        len(samples) //
        window_size
    )

    db_values = []

    times = []

    for i in range(count):

        start = (
            i * window_size
        )

        end = (
            start +
            window_size
        )

        chunk = samples[
            start:end
        ]

        rms = np.sqrt(
            np.mean(chunk ** 2)
        )

        if rms <= 0:

            db = -100

        else:

            db = (
                20 *
                np.log10(
                    rms / 32768
                )
            )

        db_values.append(db)

        times.append(
            start / sample_rate
        )

    db_values = np.array(
        db_values
    )

    times = np.array(
        times
    )

    # --------------------------------------------------------
    # 1. Stille Bereiche
    # --------------------------------------------------------

    silent = (
        db_values <
        SILENCE_THRESHOLD_DB
    )

    silence_regions = []

    start = None

    for i, value in enumerate(
        silent
    ):

        if value and start is None:

            start = times[i]

        elif not value and start is not None:

            end = times[i]

            if (
                end - start
                >= MIN_SILENCE
            ):

                silence_regions.append(
                    (
                        start,
                        end
                    )
                )

            start = None

    # --------------------------------------------------------
    # 2. Lautstärkeabfälle
    # --------------------------------------------------------

    drop_candidates = []

    look_back = int(
        5 /
        ANALYSIS_WINDOW
    )

    if look_back < 1:
        look_back = 1

    for i in range(
        look_back,
        len(db_values)
    ):

        before = np.mean(
            db_values[
                i-look_back:i
            ]
        )

        after = np.mean(
            db_values[
                i:i+min(
                    look_back,
                    len(db_values)-i
                )
            ]
        )

        drop = before - after

        if drop >= DROP_DB:

            drop_candidates.append(
                (
                    times[i],
                    drop
                )
            )

    log(
        f"Stillebereiche: "
        f"{len(silence_regions)}"
    )

    log(
        f"Lautstärkeabfälle: "
        f"{len(drop_candidates)}"
    )

    # --------------------------------------------------------
    # Kandidaten zusammenführen
    # --------------------------------------------------------

    candidates = []

    for start, end in silence_regions:

        center = (
            start + end
        ) / 2

        candidates.append(
            (
                center,
                "silence"
            )
        )

    for time, drop in drop_candidates:

        candidates.append(
            (
                time,
                "drop"
            )
        )

    candidates.sort(
        key=lambda x: x[0]
    )

    # Kandidaten in unmittelbarer Nähe
    # zusammenfassen
    merged = []

    for time, reason in candidates:

        if not merged:

            merged.append(
                [time, reason]
            )

            continue

        previous_time = (
            merged[-1][0]
        )

        if (
            abs(time - previous_time)
            < 8
        ):

            # Stille ist aussagekräftiger
            if reason == "silence":

                merged[-1] = [
                    time,
                    "silence"
                ]

        else:

            merged.append(
                [time, reason]
            )

    # --------------------------------------------------------
    # Sinnvolle Grenzen auswählen
    # --------------------------------------------------------

    boundaries = []

    last = 0

    for time, reason in merged:

        if (
            time - last
            >= MIN_SONG_LENGTH
        ):

            boundaries.append(
                (
                    time,
                    reason
                )
            )

            last = time

    log(
        f"Erkannte Grenzen: "
        f"{len(boundaries)}"
    )

    for time, reason in boundaries:

        log(
            f"Grenze {format_time(time)} "
            f"({reason})"
        )

    return boundaries, duration


# ============================================================
# SEGMENTE ERZEUGEN
# ============================================================

def create_segments(
    boundaries,
    duration
):

    result = []

    start = 0

    for boundary, reason in boundaries:

        result.append(
            {
                "start": start,
                "end": boundary,
                "reason": reason
            }
        )

        start = boundary

    result.append(
        {
            "start": start,
            "end": duration,
            "reason": "end"
        }
    )

    return result


# ============================================================
# LISTE AKTUALISIEREN
# ============================================================

def refresh_list():

    listbox.delete(
        0,
        tk.END
    )

    for i, segment in enumerate(
        segments,
        start=1
    ):

        start = segment["start"]
        end = segment["end"]

        duration = (
            end - start
        )

        reason = segment["reason"]

        listbox.insert(
            tk.END,
            (
                f"{i:02d}   "
                f"{format_time(start)}   "
                f"{format_time(end)}   "
                f"{format_time(duration)}   "
                f"{reason}"
            )
        )


# ============================================================
# SEGMENT AUSWÄHLEN
# ============================================================

def get_selected_index():

    selection = listbox.curselection()

    if not selection:

        messagebox.showwarning(
            "Keine Auswahl",
            "Bitte zuerst einen Abschnitt auswählen."
        )

        return None

    return selection[0]


# ============================================================
# NEUE GRENZE
# ============================================================

def add_boundary():

    value = boundary_entry.get()

    try:

        time = parse_time(value)

    except ValueError as error:

        messagebox.showerror(
            "Fehler",
            str(error)
        )

        return

    if time <= 0 or time >= TOTAL_DURATION:

        messagebox.showerror(
            "Fehler",
            "Die Grenze muss innerhalb des Konzerts liegen."
        )

        return

    # Prüfen, ob schon eine Grenze existiert
    for segment in segments:

        if (
            abs(segment["start"] - time)
            < 1
        ):

            messagebox.showinfo(
                "Hinweis",
                "An dieser Stelle existiert bereits eine Grenze."
            )

            return

    # Segment suchen
    for index, segment in enumerate(
        segments
    ):

        if (
            segment["start"]
            < time
            < segment["end"]
        ):

            old_end = segment["end"]

            first = {
                "start": segment["start"],
                "end": time,
                "reason": "manual"
            }

            second = {
                "start": time,
                "end": old_end,
                "reason": "manual"
            }

            segments[
                index:index+1
            ] = [
                first,
                second
            ]

            refresh_list()

            log(
                f"Manuelle Grenze: "
                f"{format_time(time)}"
            )

            boundary_entry.delete(
                0,
                tk.END
            )

            return


# ============================================================
# GRENZE ENTFERNEN
# ============================================================

def remove_segment_boundary():

    index = get_selected_index()

    if index is None:
        return

    if index == 0:

        messagebox.showinfo(
            "Hinweis",
            "Die erste Startposition kann nicht entfernt werden."
        )

        return

    # Das ausgewählte Segment mit dem
    # vorherigen zusammenführen

    previous = segments[
        index - 1
    ]

    current = segments[
        index
    ]

    previous["end"] = current["end"]

    previous["reason"] = "merged"

    del segments[index]

    refresh_list()


# ============================================================
# ZEIT EDITIEREN
# ============================================================

def edit_end():

    index = get_selected_index()

    if index is None:
        return

    value = boundary_entry.get()

    try:

        new_end = parse_time(value)

    except ValueError as error:

        messagebox.showerror(
            "Fehler",
            str(error)
        )

        return

    segment = segments[index]

    if index < len(segments) - 1:

        next_segment = segments[
            index + 1
        ]

        if (
            new_end <= segment["start"]
            or new_end >= next_segment["end"]
        ):

            messagebox.showerror(
                "Fehler",
                "Die neue Grenze ist ungültig."
            )

            return

        segment["end"] = new_end

        next_segment["start"] = new_end

    else:

        if new_end <= segment["start"]:

            messagebox.showerror(
                "Fehler",
                "Die neue Zeit ist ungültig."
            )

            return

        segment["end"] = new_end

    segment["reason"] = "manual"

    refresh_list()


# ============================================================
# AUSWAHL IN EINGABEFELD
# ============================================================

def selection_changed(event=None):

    index = get_selected_index()

    if index is None:
        return

    segment = segments[index]

    boundary_entry.delete(
        0,
        tk.END
    )

    boundary_entry.insert(
        0,
        format_time(
            segment["end"]
        )
    )


# ============================================================
# MP3 EXPORT
# ============================================================

def export_mp3(
    source,
    output,
    start,
    end
):

    command = [
        "ffmpeg",
        "-y",
        "-ss", str(start),
        "-to", str(end),
        "-i", str(source),
        "-vn",
        "-codec:a",
        "libmp3lame",
        "-b:a",
        MP3_BITRATE,
        str(output)
    ]

    result = run_ffmpeg(
        command
    )

    if result.returncode != 0:

        raise RuntimeError(
            f"Fehler beim Erzeugen:\n{output}"
        )


# ============================================================
# EXPORT ALLER SEGMENTE
# ============================================================

def export_all():

    if not segments:

        messagebox.showwarning(
            "Keine Segmente",
            "Es wurden keine Segmente gefunden."
        )

        return

    if MP4_FILE is None:

        return

    output_folder = (
        MP4_FILE.parent /
        f"{MP4_FILE.stem}_MP3"
    )

    output_folder.mkdir(
        exist_ok=True
    )

    log_separator()
    log("STARTE MP3-EXPORT")

    try:

        for i, segment in enumerate(
            segments,
            start=1
        ):

            start = segment["start"]
            end = segment["end"]

            # Keine Doppelpunkte im Windows-Dateinamen
            filename = (
                f"{i:02d} - "
                f"{format_time(start).replace(':', '-')}"
                f" - "
                f"{format_time(end).replace(':', '-')}"
                f".mp3"
            )

            output = (
                output_folder /
                filename
            )

            status_label.config(
                text=(
                    f"Exportiere "
                    f"{i}/{len(segments)}..."
                )
            )

            root.update()

            log(
                f"Export {i}: "
                f"{start:.2f} - "
                f"{end:.2f}"
            )

            export_mp3(
                MP4_FILE,
                output,
                start,
                end
            )

        status_label.config(
            text="Export abgeschlossen."
        )

        log_separator()
        log("EXPORT ERFOLGREICH")

        messagebox.showinfo(
            "Fertig",
            f"{len(segments)} MP3-Dateien wurden erstellt.\n\n"
            f"Ordner:\n{output_folder}\n\n"
            f"Log:\n{LOG_FILE}"
        )

    except Exception as error:

        log(
            f"EXPORTFEHLER: {repr(error)}"
        )

        messagebox.showerror(
            "Exportfehler",
            f"{error}\n\n"
            f"Siehe:\n{LOG_FILE}"
        )


# ============================================================
# KONZERT ANALYSIEREN
# ============================================================

def analyse_concert():

    global MP4_FILE
    global LOG_FILE
    global TOTAL_DURATION
    global segments

    if not check_ffmpeg():

        return

    filename = filedialog.askopenfilename(
        title="Konzert auswählen",
        filetypes=[
            (
                "MP4",
                "*.mp4"
            ),
            (
                "Video",
                "*.mp4 *.mkv *.mov *.avi"
            ),
            (
                "Alle Dateien",
                "*.*"
            )
        ]
    )

    if not filename:

        return

    MP4_FILE = Path(
        filename
    )

    output_folder = (
        MP4_FILE.parent /
        f"{MP4_FILE.stem}_MP3"
    )

    output_folder.mkdir(
        exist_ok=True
    )

    LOG_FILE = (
        output_folder /
        "conversion.log"
    )

    with open(
        LOG_FILE,
        "w",
        encoding="utf-8"
    ) as f:

        f.write(
            "Konzert Splitter\n"
        )

        f.write(
            f"Start: {datetime.now()}\n"
        )

        f.write(
            "=" * 75 +
            "\n"
        )

    try:

        analyse_button.config(
            state=tk.DISABLED
        )

        status_label.config(
            text="Audio wird extrahiert..."
        )

        root.update()

        wav_file = (
            output_folder /
            "_analysis.wav"
        )

        extract_audio(
            MP4_FILE,
            wav_file
        )

        status_label.config(
            text="Audio wird analysiert..."
        )

        root.update()

        boundaries, TOTAL_DURATION = (
            analyse_audio(
                wav_file
            )
        )

        segments = create_segments(
            boundaries,
            TOTAL_DURATION
        )

        refresh_list()

        # WAV löschen
        try:

            wav_file.unlink()

        except OSError:

            pass

        status_label.config(
            text=(
                f"{len(segments)} Abschnitte erkannt – "
                f"bitte prüfen."
            )
        )

        export_button.config(
            state=tk.NORMAL
        )

        log(
            f"{len(segments)} Segmente bereit."
        )

    except Exception as error:

        log(
            f"ANALYSEFEHLER: {repr(error)}"
        )

        messagebox.showerror(
            "Fehler",
            f"{error}\n\n"
            f"Logdatei:\n{LOG_FILE}"
        )

    finally:

        analyse_button.config(
            state=tk.NORMAL
        )


# ============================================================
# GUI
# ============================================================

root = tk.Tk()

root.title(
    "Konzert Splitter"
)

root.geometry(
    "900x650"
)

root.minsize(
    800,
    600
)


title = tk.Label(
    root,
    text="🎵 Konzert Splitter",
    font=("Arial", 20, "bold")
)

title.pack(
    pady=(15, 5)
)


description = tk.Label(
    root,
    text=(
        "Automatische Songgrenzen erkennen, "
        "kontrollieren und anschließend als MP3 exportieren."
    )
)

description.pack(
    pady=(0, 10)
)


analyse_button = tk.Button(
    root,
    text="🎬 Konzert auswählen und analysieren",
    command=analyse_concert,
    font=("Arial", 12),
    padx=20,
    pady=10
)

analyse_button.pack(
    pady=10
)


columns = (
    "Nr",
    "Start",
    "Ende",
    "Dauer",
    "Erkennung"
)

frame = tk.Frame(
    root
)

frame.pack(
    fill="both",
    expand=True,
    padx=20,
    pady=10
)


listbox = tk.Listbox(
    frame,
    font=("Consolas", 11),
    selectmode=tk.SINGLE
)

listbox.pack(
    side=tk.LEFT,
    fill="both",
    expand=True
)

scrollbar = tk.Scrollbar(
    frame,
    command=listbox.yview
)

scrollbar.pack(
    side=tk.RIGHT,
    fill="y"
)

listbox.config(
    yscrollcommand=scrollbar.set
)

listbox.bind(
    "<<ListboxSelect>>",
    selection_changed
)


# ============================================================
# Bearbeitungsbereich
# ============================================================

edit_frame = tk.LabelFrame(
    root,
    text="Schnitt bearbeiten",
    padx=10,
    pady=10
)

edit_frame.pack(
    fill="x",
    padx=20,
    pady=5
)


tk.Label(
    edit_frame,
    text="Zeit:"
).pack(
    side=tk.LEFT
)


boundary_entry = tk.Entry(
    edit_frame,
    width=15,
    font=("Consolas", 11)
)

boundary_entry.pack(
    side=tk.LEFT,
    padx=5
)


tk.Button(
    edit_frame,
    text="Grenze hinzufügen",
    command=add_boundary
).pack(
    side=tk.LEFT,
    padx=5
)


tk.Button(
    edit_frame,
    text="Ende ändern",
    command=edit_end
).pack(
    side=tk.LEFT,
    padx=5
)


tk.Button(
    edit_frame,
    text="Grenze entfernen",
    command=remove_segment_boundary
).pack(
    side=tk.LEFT,
    padx=5
)


# ============================================================
# Export
# ============================================================

export_button = tk.Button(
    root,
    text="💾 MP3-Dateien erzeugen",
    command=export_all,
    state=tk.DISABLED,
    font=("Arial", 12, "bold"),
    padx=30,
    pady=12
)

export_button.pack(
    pady=10
)


status_label = tk.Label(
    root,
    text="Bereit",
    fg="gray"
)

status_label.pack(
    pady=(0, 15)
)


root.mainloop()