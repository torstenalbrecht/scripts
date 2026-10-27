#!/bin/bash
# decrypt-maildir.sh — entschlüsselt alle Mails, fehlgeschlagene → failed/
MAILDIR="$HOME/Mail"
FAILED_DIR="$HOME/Mail-decrypt-failed"
FAILED_LOG="/tmp/decrypt-failed.log"
SLEEP=0.1
SUCCESS=0; SKIPPED=0; FAILED=0

mkdir -p "$FAILED_DIR"
> "$FAILED_LOG"

find "$MAILDIR" -type f | while read -r file; do
    # Nicht-Mail-Dateien überspringen
    if [[ ! -s "$file" ]]; then
        continue
    fi

    # Nur verschlüsselte Mails verarbeiten
    if ! grep -q "BEGIN PGP MESSAGE" "$file"; then
        SKIPPED=$((SKIPPED+1))
        continue
    fi

    headers=$(awk '/^$/{exit} {print}' "$file")
    body=$(awk 'found{print} /^$/{found=1}' "$file")

    # Entschlüsseln
    plaintext=$(echo "$body" | gpg --quiet --batch --decrypt 2>/tmp/gpg-err)

    if [[ $? -ne 0 ]]; then
        err=$(cat /tmp/gpg-err)
        echo "FAIL: $file — $err" | tee -a "$FAILED_LOG"

        # Ordnerstruktur im Failed-Dir erhalten
        rel_path="${file#$MAILDIR/}"
        dest="$FAILED_DIR/$rel_path"
        mkdir -p "$(dirname "$dest")"
        cp "$file" "$dest"
        echo "  → kopiert nach: $dest"

        FAILED=$((FAILED+1))
        continue
    fi

    # Entschlüsselte Mail zurückschreiben
    printf '%s\n\n%s\n' "$headers" "$plaintext" > "$file"
    SUCCESS=$((SUCCESS+1))
    echo "OK: $file"
    sleep "$SLEEP"
done

echo ""
echo "Done — OK: $SUCCESS  Skipped (Klartext): $SKIPPED  Failed: $FAILED"
echo "Failed-Ordner: $FAILED_DIR"
echo "Failed-Log:    $FAILED_LOG"
