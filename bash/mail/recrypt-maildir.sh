#!/bin/bash
# recrypt-maildir.sh — verschlüsselt ALLE Mails (Klartext + bereits verschlüsselte)
MAILDIR="$HOME/Mail"
NEW_KEY="325508E486659ED1"
FAILED_DIR="$HOME/Mail-recrypt-failed"
FAILED_LOG="/tmp/recrypt-failed.log"
SLEEP=0.1
SUCCESS=0; SKIPPED=0; FAILED=0

mkdir -p "$FAILED_DIR"
> "$FAILED_LOG"

find "$MAILDIR" -type f | while read -r file; do
    headers=$(awk '/^$/{exit} {print}' "$file")
    body=$(awk 'found{print} /^$/{found=1}' "$file")

    # Leere Body überspringen (z.B. .mbsyncstate, Maildir-Metadateien)
    if [[ -z "$body" ]]; then
        SKIPPED=$((SKIPPED+1))
        continue
    fi

    if grep -q "BEGIN PGP MESSAGE" "$file"; then
        # Bereits verschlüsselt — erst entschlüsseln
        plaintext=$(echo "$body" | gpg --quiet --batch --decrypt 2>/tmp/gpg-err)
        if [[ $? -ne 0 ]]; then
            err=$(cat /tmp/gpg-err)
            echo "FAIL (decrypt): $file — $err" | tee -a "$FAILED_LOG"
            rel_path="${file#$MAILDIR/}"
            dest="$FAILED_DIR/$rel_path"
            mkdir -p "$(dirname "$dest")"
            mv "$file" "$dest"
            echo "  → verschoben nach: $dest"
            FAILED=$((FAILED+1))
            continue
        fi
    else
        # Klartext — direkt verwenden
        plaintext="$body"
    fi

    # Verschlüsseln mit neuem Key
    new_body=$(echo "$plaintext" | gpg --quiet --batch --encrypt --armor \
        --recipient "$NEW_KEY" --always-trust 2>/dev/null)

    if [[ -z "$new_body" ]]; then
        echo "FAIL (encrypt): $file" | tee -a "$FAILED_LOG"
        rel_path="${file#$MAILDIR/}"
        dest="$FAILED_DIR/$rel_path"
        mkdir -p "$(dirname "$dest")"
        mv "$file" "$dest"
        echo "  → verschoben nach: $dest"
        FAILED=$((FAILED+1))
        continue
    fi

    printf '%s\n\n%s\n' "$headers" "$new_body" > "$file"
    SUCCESS=$((SUCCESS+1))
    echo "OK: $file"
    sleep "$SLEEP"
done

echo ""
echo "Done — OK: $SUCCESS  Skipped: $SKIPPED  Failed: $FAILED"
echo "Failed-Ordner: $FAILED_DIR"
echo "Failed-Log:    $FAILED_LOG"
