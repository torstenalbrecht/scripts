#!/bin/bash
# move-encrypted.sh — verschlüsselte Mails in separaten Ordner verschieben
MAILDIR="$HOME/Mail"
ENCRYPTED_DIR="$HOME/Mail-encrypted"
FAILED_LOG="/tmp/move-encrypted.log"
MOVED=0; SKIPPED=0

mkdir -p "$ENCRYPTED_DIR"
> "$FAILED_LOG"

find "$MAILDIR" -type f | while read -r file; do
    [[ -s "$file" ]] || continue

    if grep -q "BEGIN PGP MESSAGE" "$file"; then
        rel_path="${file#$MAILDIR/}"
        dest="$ENCRYPTED_DIR/$rel_path"
        mkdir -p "$(dirname "$dest")"
        mv "$file" "$dest"
        echo "MOVED: $dest" | tee -a "$FAILED_LOG"
        MOVED=$((MOVED+1))
    else
        SKIPPED=$((SKIPPED+1))
    fi
done

echo ""
echo "Done — Verschoben: $MOVED  Klartext: $SKIPPED"
echo "Zielordner: $ENCRYPTED_DIR"
echo "Log: $FAILED_LOG"

