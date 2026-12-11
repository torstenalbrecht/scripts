#!/usr/bin/env bash
# pcloud-backup.sh — verschlüsseltes Backup nach pCloud mit age
#
# Ablauf:
#   1. Quellordner als tar archivieren (kein Zwischenspeichern auf Disk)
#   2. Direkt per pipe durch age verschlüsseln
#   3. Upload nach pCloud via rclone (unverschlüsseltes rclone-Remote,
#      da age die Verschlüsselung übernimmt)
#   4. Alte Versionen jenseits von KEEP_VERSIONS löschen
#
# Voraussetzungen:
#   brew install age rclone
#   rclone config  →  Remote "pcloud" (Typ: pCloud, OAuth)
#   age-keygen -o ~/.config/age/backup.key
#
# Verwendung:
#   ./pcloud-backup.sh              # normales Backup
#   ./pcloud-backup.sh --dry-run    # nur anzeigen, nichts tun
#   ./pcloud-backup.sh --restore 2024-01-15_120000  # Snapshot entpacken

set -euo pipefail

# ──────────────────────────────────────────────
# Konfiguration
# ──────────────────────────────────────────────

SOURCES=(
    "$HOME/Workdir"
)

RCLONE_REMOTE="pcloud:Backups/macbook"          # rclone-Remote:Pfad auf pCloud
AGE_KEY="$HOME/.config/age/backup.key"          # privater age-Schlüssel
AGE_PUBKEY=""                                   # leer → wird aus KEY gelesen
KEEP_VERSIONS=10                                # wie viele Snapshots behalten
LOG_FILE="$HOME/Library/Logs/pcloud-backup.log"
TIMESTAMP=$(date +"%Y-%m-%d_%H%M%S")
DRY_RUN=false
RESTORE_TS=""

# ──────────────────────────────────────────────
# Argumente
# ──────────────────────────────────────────────

for arg in "$@"; do
    case "$arg" in
        --dry-run) DRY_RUN=true ;;
        --restore=*) RESTORE_TS="${arg#--restore=}" ;;
        --restore)   shift; RESTORE_TS="${1:-}" ;;
    esac
done

# ──────────────────────────────────────────────
# Hilfsfunktionen
# ──────────────────────────────────────────────

log() {
    local msg="[$(date '+%Y-%m-%d %H:%M:%S')] $*"
    echo "$msg" | tee -a "$LOG_FILE"
}

die() {
    log "FEHLER: $*"
    exit 1
}

check_deps() {
    for cmd in age rclone tar; do
        command -v "$cmd" &>/dev/null || die "$cmd nicht gefunden. brew install $cmd"
    done
}

get_pubkey() {
    if [[ -n "$AGE_PUBKEY" ]]; then
        echo "$AGE_PUBKEY"
        return
    fi
    [[ -f "$AGE_KEY" ]] || die "age-Schlüssel nicht gefunden: $AGE_KEY"
    # öffentlichen Schlüssel aus der .key-Datei extrahieren
    grep -E '^# public key:' "$AGE_KEY" | awk '{print $NF}'
}

# ──────────────────────────────────────────────
# Restore-Modus
# ──────────────────────────────────────────────

do_restore() {
    local ts="$1"
    local dest="$HOME/restore-$ts"

    log "Starte Restore für Snapshot: $ts"
    mkdir -p "$dest"

    # alle Archive dieses Snapshots herunterladen und entpacken
    local files
    files=$(rclone ls "$RCLONE_REMOTE" --include "*_${ts}.tar.age" 2>/dev/null | awk '{print $2}')

    if [[ -z "$files" ]]; then
        die "Kein Snapshot mit Timestamp '$ts' gefunden."
    fi

    while IFS= read -r file; do
        log "Entschlüssele und entpacke: $file → $dest"
        rclone cat "$RCLONE_REMOTE/$file" \
            | age --decrypt -i "$AGE_KEY" \
            | tar -xz -C "$dest"
    done <<< "$files"

    log "Restore abgeschlossen → $dest"
}

# ──────────────────────────────────────────────
# Backup eines einzelnen Quellordners
# ──────────────────────────────────────────────

backup_source() {
    local src="$1"
    local name
    name=$(basename "$src")
    local archive_name="${name}_${TIMESTAMP}.tar.age"
    local remote_path="$RCLONE_REMOTE/$archive_name"

    if [[ ! -d "$src" ]]; then
        log "WARNUNG: Quellordner nicht gefunden, übersprungen: $src"
        return
    fi

    log "Sichere: $src → $remote_path"

    if $DRY_RUN; then
        log "[DRY-RUN] tar -czp $src | age --encrypt | rclone rcat $remote_path"
        return
    fi

    local pubkey
    pubkey=$(get_pubkey)
    [[ -n "$pubkey" ]] || die "Konnte öffentlichen age-Schlüssel nicht ermitteln."

    # tar → age → rclone: kein Plaintext auf Disk
    tar -czp --exclude='*.DS_Store' \
             --exclude='.git' \
             --exclude='node_modules' \
             --exclude='__pycache__' \
             --exclude='*.pyc' \
             -C "$(dirname "$src")" "$(basename "$src")" \
        | age --encrypt -r "$pubkey" \
        | rclone rcat "$remote_path"

    log "Erfolgreich hochgeladen: $archive_name"
}

# ──────────────────────────────────────────────
# Alte Versionen bereinigen
# ──────────────────────────────────────────────

prune_old_versions() {
    local name="$1"
    log "Prüfe alte Versionen für: $name (behalte $KEEP_VERSIONS)"

    local files
    files=$(rclone ls "$RCLONE_REMOTE" --include "${name}_*.tar.age" 2>/dev/null \
            | sort -k2 \
            | awk '{print $2}')

    local count
    count=$(echo "$files" | grep -c . || true)

    if (( count <= KEEP_VERSIONS )); then
        log "  $count Version(en) vorhanden, nichts zu löschen."
        return
    fi

    local to_delete
    to_delete=$(echo "$files" | head -n $(( count - KEEP_VERSIONS )))

    while IFS= read -r f; do
        log "  Lösche alte Version: $f"
        if ! $DRY_RUN; then
            rclone deletefile "$RCLONE_REMOTE/$f"
        else
            log "  [DRY-RUN] würde löschen: $f"
        fi
    done <<< "$to_delete"
}

# ──────────────────────────────────────────────
# Hauptprogramm
# ──────────────────────────────────────────────

main() {
    mkdir -p "$(dirname "$LOG_FILE")"

    if [[ -n "$RESTORE_TS" ]]; then
        check_deps
        do_restore "$RESTORE_TS"
        exit 0
    fi

    log "═══════════════════════════════════════"
    log "Backup gestartet (timestamp: $TIMESTAMP)"
    $DRY_RUN && log "[DRY-RUN Modus aktiv — keine Änderungen]"

    check_deps

    local errors=0
    for src in "${SOURCES[@]}"; do
        if ! backup_source "$src"; then
            log "FEHLER bei: $src"
            (( errors++ )) || true
        fi
        prune_old_versions "$(basename "$src")"
    done

    if (( errors > 0 )); then
        log "Backup abgeschlossen mit $errors Fehler(n)."
        exit 1
    else
        log "Backup erfolgreich abgeschlossen."
    fi
}

main "$@"
