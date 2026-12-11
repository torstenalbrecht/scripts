#!/bin/bash
set -euo pipefail

# ============================================================
# Dotfiles-Repo Neuaufbau mit git-crypt
# ============================================================
# Vorher prüfen: git-crypt installiert?
#   brew install git-crypt
#
# Dieses Skript:
#   1. Sichert das alte Repo (NUR als Sicherheitsnetz, wird sonst
#      nirgends mehr gelesen - alle Configs kommen aus den LIVE-Pfaden)
#   2. Initialisiert ein neues Repo mit git-crypt
#   3. Fügt den YubiKey-GPG-Key als Collaborator hinzu
#   4. Exportiert einen Emergency-Key (symmetrisch, Token-unabhängig)
#   5. Baut die Verzeichnisstruktur
#   6. Migriert Configs ausschließlich aus den LIVE-Pfaden
#      (~/.zshrc, ~/.config/...) - NICHTS aus dem alten Repo
#   7. Legt .gitattributes für verschlüsselte Pfade an
#   8. Setzt alle Symlinks neu
#
# Manuell danach: git commit, ggf. Remote (privates GitHub/GitLab) hinzufügen
# ============================================================

GPG_KEY="0xB80C1AAAA871247B"
DOTFILES="$HOME/Workdir/dotfiles"
BACKUP="$HOME/Workdir/dotfiles.backup-$(date +%Y%m%d-%H%M%S)"
EMERGENCY_KEY_DIR="$HOME/Workdir/Backups/Keys"

echo "=== 1. Altes Repo sichern ==="
if [ -d "$DOTFILES" ]; then
  mv "$DOTFILES" "$BACKUP"
  echo "Gesichert nach: $BACKUP"
else
  echo "Kein bestehendes Repo unter $DOTFILES gefunden - überspringe."
fi

echo ""
echo "=== 2. Neues Repo initialisieren ==="
mkdir -p "$DOTFILES"
cd "$DOTFILES"
git init
git-crypt init

echo ""
echo "=== 3. GPG-Key als git-crypt Collaborator hinzufügen ==="
echo "Achtung: YubiKey muss eingesteckt sein, ggf. Touch-Bestätigung nötig."
git-crypt add-gpg-user "$GPG_KEY"

echo ""
echo "=== 4. Emergency-Key exportieren (Token-unabhängiger Fallback) ==="
mkdir -p "$EMERGENCY_KEY_DIR"
EMERGENCY_KEY_FILE="$EMERGENCY_KEY_DIR/dotfiles-gitcrypt-emergency.key"
git-crypt export-key "$EMERGENCY_KEY_FILE"

echo "Verschlüssele Emergency-Key mit Passphrase (age -p)..."
echo "Du wirst gleich nach einer Passphrase gefragt - sicher und separat aufbewahren!"
age -p -o "${EMERGENCY_KEY_FILE}.age" "$EMERGENCY_KEY_FILE"

echo "Lösche Klartext-Version des Emergency-Keys..."
rm -P "$EMERGENCY_KEY_FILE" 2>/dev/null || shred -u "$EMERGENCY_KEY_FILE"
echo "Emergency-Key (verschlüsselt) liegt unter: ${EMERGENCY_KEY_FILE}.age"
echo "WICHTIG: Diese Datei zusätzlich offline sichern (USB-Stick im Safe, ausgedruckt o.ä.)"

echo ""
echo "=== 5. Verzeichnisstruktur anlegen ==="
mkdir -p config/{nvim,starship,aerc,iterm2,kitty,age,rclone,op}
mkdir -p zshrc scripts

echo ""
echo "=== 6. .gitattributes für git-crypt anlegen ==="
cat > .gitattributes << 'EOF'
# Secrets - werden von git-crypt verschlüsselt
config/age/** filter=git-crypt diff=git-crypt
config/rclone/** filter=git-crypt diff=git-crypt
config/op/** filter=git-crypt diff=git-crypt
.ssh/config filter=git-crypt diff=git-crypt

# Public Keys NICHT verschlüsseln (vereinfacht Diffs, kein Geheimnis)
config/age/*.pub !filter !diff
EOF

echo ""
echo "=== 7. .gitignore anlegen ==="
cat > .gitignore << 'EOF'
.DS_Store
**/.DS_Store
*.swp
EOF

echo ""
echo "=== 8. Configs aus LIVE-Pfaden migrieren ==="
echo "Es wird NICHTS aus dem alten Repo-Backup übernommen - nur aktuelle"
echo "Inhalte aus ~/.config/... bzw. \$HOME direkt."

copy_if_exists() {
  local src="$1" dst="$2"
  if [ -e "$src" ]; then
    cp -r "$src" "$dst"
    echo "  ✓ $src -> $dst"
  else
    echo "  - $src existiert nicht, übersprungen"
  fi
}

# .zshrc direkt aus dem aktuell aktiven Symlink-Ziel übernehmen
if [ -L "$HOME/.zshrc" ]; then
  cp "$(readlink "$HOME/.zshrc")" "zshrc/.zshrc"
  echo "  ✓ aktuelle .zshrc (via bestehendem Symlink) -> zshrc/.zshrc"
elif [ -e "$HOME/.zshrc" ]; then
  copy_if_exists "$HOME/.zshrc" "zshrc/.zshrc"
fi

# starship.toml: ebenfalls über bestehenden Symlink, da der korrekt zeigt
if [ -L "$HOME/.config/starship.toml" ]; then
  cp "$(readlink "$HOME/.config/starship.toml")" "config/starship/starship.toml"
  echo "  ✓ aktuelle starship.toml (via bestehendem Symlink) -> config/starship/"
fi

# Alle übrigen Configs aus den LIVE ~/.config Pfaden
copy_if_exists "$HOME/.config/nvim"                 "config/"
if [ -e "$HOME/Library/Preferences/aerc" ]; then
  cp -r "$HOME/Library/Preferences/aerc/." "config/aerc/"
  echo "  ✓ ~/Library/Preferences/aerc -> config/aerc"
else
  echo "  - ~/Library/Preferences/aerc existiert nicht, übersprungen"
fi
copy_if_exists "$HOME/.config/age"                  "config/"
copy_if_exists "$HOME/.config/rclone"               "config/"
copy_if_exists "$HOME/.config/op"                   "config/"
copy_if_exists "$HOME/.config/kitty"                "config/"

# iterm2: sockets/ NICHT übernehmen (Laufzeit-Artefakt, kein Config-Inhalt)
if [ -e "$HOME/.config/iterm2" ]; then
  mkdir -p config/iterm2
  rsync -a --exclude 'sockets' "$HOME/.config/iterm2/" "config/iterm2/" 2>/dev/null \
    || { cp -r "$HOME/.config/iterm2" "config/iterm2.tmp" && rm -rf "config/iterm2.tmp/sockets" && cp -r config/iterm2.tmp/* config/iterm2/ && rm -rf config/iterm2.tmp; }
  echo "  ✓ ~/.config/iterm2 -> config/iterm2 (ohne sockets/)"
fi

echo ""
echo "=== 9. Setup-Skript für Symlinks ablegen ==="
cat > scripts/setup-symlinks.sh << 'SCRIPT_EOF'
#!/bin/bash
set -euo pipefail

DOTFILES="$HOME/Workdir/dotfiles"

link() {
  local src="$1" dst="$2"
  if [ -L "$dst" ]; then
    rm "$dst"
  elif [ -e "$dst" ]; then
    echo "⚠️  $dst existiert real und ist KEIN Symlink — überspringe (manuell prüfen!)"
    return
  fi
  mkdir -p "$(dirname "$dst")"
  ln -s "$src" "$dst"
  echo "✅ $dst -> $src"
}

link "$DOTFILES/zshrc/.zshrc"                  "$HOME/.zshrc"
link "$DOTFILES/config/starship/starship.toml" "$HOME/.config/starship.toml"
link "$DOTFILES/config/nvim"                   "$HOME/.config/nvim"
link "$DOTFILES/config/aerc"                   "$HOME/Library/Preferences/aerc"
link "$DOTFILES/config/iterm2"                 "$HOME/.config/iterm2"
link "$DOTFILES/config/kitty"                  "$HOME/.config/kitty"
link "$DOTFILES/config/rclone"                 "$HOME/.config/rclone"
link "$DOTFILES/config/op"                     "$HOME/.config/op"
link "$DOTFILES/config/age"                    "$HOME/.config/age"

echo ""
echo "Fertig. Prüfen mit:"
echo "  for d in ~/.config/*/; do d=\"\${d%/}\"; [ -L \"\$d\" ] && echo \"OK \$d\" || echo \"REAL \$d\"; done"
SCRIPT_EOF
chmod +x scripts/setup-symlinks.sh

echo ""
echo "=== 10. Initial-Commit ==="
git add .
git commit -m "Initial commit: dotfiles repo neu aufgesetzt mit git-crypt"

echo ""
echo "============================================================"
echo "FERTIG. Nächste Schritte (manuell):"
echo "============================================================"
echo "1. Status prüfen:        git-crypt status"
echo "2. Symlinks setzen:      bash scripts/setup-symlinks.sh"
echo "   -> Hinweis: aktuelle reale Verzeichnisse unter ~/.config/*"
echo "      müssen vorher entfernt/umbenannt werden, sonst wird"
echo "      übersprungen (Skript überschreibt nie automatisch real dirs)."
echo "3. Remote hinzufügen:    git remote add origin <privates-repo-url>"
echo "4. Pushen:                git push -u origin main"
echo "5. Emergency-Key sichern: ${EMERGENCY_KEY_FILE}.age"
echo "   -> zusätzlich offline/getrennt aufbewahren!"
echo "6. Backup-Repo bei Bedarf löschen, sobald alles verifiziert ist:"
echo "   $BACKUP"
echo "============================================================"