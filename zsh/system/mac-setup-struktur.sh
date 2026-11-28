#!/usr/bin/env bash
#
# mac-setup-struktur.sh
# Legt die Ordnerstruktur an und richtet Git-Trennung, Backup-Ausschlüsse,
# optional einen verschlüsselten Vault und einen Downloads-Cleaner ein.
#
# Idempotent: kann beliebig oft laufen, überschreibt nichts Bestehendes.
#
# Nutzung:
#   ./mac-setup-struktur.sh                 # alles (außer Vault)
#   ./mac-setup-struktur.sh --dry-run       # nur anzeigen, nichts ändern
#   ./mac-setup-struktur.sh --vault         # zusätzlich Vault.sparsebundle anlegen
#   ./mac-setup-struktur.sh --days 14       # Downloads-Aufbewahrung (Default 30)
#   ./mac-setup-struktur.sh --no-cleaner    # Downloads-Cleaner überspringen
#   ./mac-setup-struktur.sh --uninstall-cleaner
#
set -euo pipefail

# ---------------------------------------------------------------- Konfiguration
DEV="$HOME/Developer"
DOCS="$HOME/Documents"
VAULT="$HOME/Vault.sparsebundle"
VAULT_SIZE="20g"
KEEP_DAYS=30

DEV_DIRS="personal work infra forks sandbox"
DOC_DIRS="00_Inbox 10_Arbeit 20_Finanzen 30_Wohnen 40_Gesundheit 50_Schreiben 60_Radsport 90_Archiv"

# Build-/Dependency-Ordner, die nicht ins Time-Machine-Backup gehören
TM_EXCLUDE_NAMES="node_modules .venv venv __pycache__ .pytest_cache .mypy_cache .next .nuxt dist build target .gradle .terraform .cache"

CLEANER_LABEL="com.torsten.downloads-cleanup"
CLEANER_BIN="$HOME/.local/bin/downloads-cleanup.sh"
CLEANER_PLIST="$HOME/Library/LaunchAgents/${CLEANER_LABEL}.plist"
CLEANER_LOG="$HOME/Library/Logs/downloads-cleanup.log"

# ---------------------------------------------------------------- Argumente
DRY=0; DO_VAULT=0; DO_CLEANER=1; UNINSTALL_CLEANER=0
while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run)           DRY=1 ;;
    --vault)             DO_VAULT=1 ;;
    --no-cleaner)        DO_CLEANER=0 ;;
    --uninstall-cleaner) UNINSTALL_CLEANER=1 ;;
    --days)              shift; KEEP_DAYS="${1:?--days braucht eine Zahl}" ;;
    -h|--help)           sed -n '2,20p' "$0"; exit 0 ;;
    *) echo "Unbekannte Option: $1" >&2; exit 1 ;;
  esac
  shift
done

# ---------------------------------------------------------------- Helfer
c_ok=$'\033[32m'; c_skip=$'\033[90m'; c_warn=$'\033[33m'; c_h=$'\033[1;36m'; c_0=$'\033[0m'
head_() { printf '\n%s== %s ==%s\n' "$c_h" "$1" "$c_0"; }
ok()    { printf '  %s✓%s %s\n' "$c_ok" "$c_0" "$1"; }
skip()  { printf '  %s·%s %s\n' "$c_skip" "$c_0" "$1"; }
warn()  { printf '  %s!%s %s\n' "$c_warn" "$c_0" "$1"; }
short() { case "$1" in "$HOME"*) printf '~%s' "${1#"$HOME"}" ;; *) printf '%s' "$1" ;; esac; }
run()   { if [ "$DRY" -eq 1 ]; then printf '  %s[dry]%s %s\n' "$c_skip" "$c_0" "$*"; else "$@"; fi; }

[ "$(uname)" = "Darwin" ] || { echo "Nur für macOS." >&2; exit 1; }
[ "$DRY" -eq 1 ] && warn "Trockenlauf – es wird nichts verändert."

# ---------------------------------------------------------------- Cleaner entfernen
if [ "$UNINSTALL_CLEANER" -eq 1 ]; then
  head_ "Downloads-Cleaner entfernen"
  run launchctl bootout "gui/$(id -u)/${CLEANER_LABEL}" 2>/dev/null || true
  run rm -f "$CLEANER_PLIST" "$CLEANER_BIN"
  ok "entfernt"
  exit 0
fi

# ---------------------------------------------------------------- 1. Ordner
head_ "Ordnerstruktur"
mk() { if [ -d "$1" ]; then skip "$(short "$1") existiert"; else run mkdir -p "$1"; ok "$(short "$1") angelegt"; fi; }

mk "$DEV"
for d in $DEV_DIRS; do mk "$DEV/$d"; done
for d in $DOC_DIRS; do mk "$DOCS/$d"; done
mk "$HOME/.local/bin"

# Sandbox-Hinweis
if [ ! -f "$DEV/sandbox/README" ]; then
  run sh -c "printf 'Wegwerf-Experimente. Darf jederzeit gelöscht werden.\n' > '$DEV/sandbox/README'"
fi

# ---------------------------------------------------------------- 2. Git: Work/Privat trennen
head_ "Git-Identität für ~/Developer/work"
GITCFG="$HOME/.gitconfig"
WORKCFG="$HOME/.gitconfig-work"

if git config --global --get-all "includeIf.gitdir:~/Developer/work/.path" >/dev/null 2>&1; then
  skip "includeIf für work/ ist bereits gesetzt"
else
  run git config --global "includeIf.gitdir:~/Developer/work/.path" "$WORKCFG"
  ok "includeIf in $(short "$GITCFG") eingetragen"
fi

if [ -f "$WORKCFG" ]; then
  skip "$(short "$WORKCFG") existiert – nicht angefasst"
else
  if [ "$DRY" -eq 1 ]; then
    printf '  %s[dry]%s %s anlegen\n' "$c_skip" "$c_0" "$(short "$WORKCFG")"
  else
    cat > "$WORKCFG" <<'EOF'
# Wird automatisch für alle Repos unter ~/Developer/work/ geladen.
# Platzhalter anpassen:
[user]
    name  = Torsten Albrecht
    email = VORNAME.NACHNAME@FIRMA.de
#   signingkey = <work-gpg-keyid oder ssh-pubkey>
#[commit]
#    gpgsign = true
EOF
  fi
  ok "$(short "$WORKCFG") angelegt"
  warn "E-Mail in $(short "$WORKCFG") anpassen!"
fi

# ---------------------------------------------------------------- 3. Time Machine
head_ "Time-Machine-Ausschlüsse"
if command -v asimov >/dev/null 2>&1; then
  skip "asimov ist installiert – übernimmt das automatisch"
  if [ "$DRY" -eq 0 ] && command -v brew >/dev/null 2>&1; then
    brew services start asimov >/dev/null 2>&1 && ok "asimov-Dienst läuft" || true
  fi
else
  # einmalige Ausschlüsse für bestehende Ordner (sticky: folgen dem Ordner)
  count=0
  for name in $TM_EXCLUDE_NAMES; do
    while IFS= read -r p; do
      [ -n "$p" ] || continue
      if tmutil isexcluded "$p" 2>/dev/null | grep -q '\[Excluded\]'; then continue; fi
      run tmutil addexclusion "$p"
      count=$((count+1))
    done <<EOF
$(find "$DEV" -type d -name "$name" -prune 2>/dev/null)
EOF
  done
  ok "$count Build-/Dependency-Ordner ausgeschlossen"
  warn "Neu angelegte node_modules usw. werden NICHT automatisch erfasst."
  warn "Dauerhaft: 'brew install asimov && brew services start asimov'"
fi

# ---------------------------------------------------------------- 4. Spotlight
head_ "Spotlight"
# Ordner lassen sich nicht per CLI zuverlässig ausschließen (mdutil arbeitet
# nur auf Volumes). Der saubere Weg ist die Datenschutz-Liste in den Einstellungen.
warn "~/Developer in Spotlight ausschließen: Einstellungen → Spotlight → Datenschutz → +"
if [ "$DRY" -eq 0 ] && [ -t 0 ]; then
  printf '  Einstellungen jetzt öffnen? [j/N] '
  read -r a
  case "$a" in j|J|y|Y)
    open "x-apple.systempreferences:com.apple.Spotlight-Settings.extension" 2>/dev/null \
      || open -b com.apple.systempreferences
    open -R "$DEV" ;;
  esac
fi

# ---------------------------------------------------------------- 5. Vault
if [ "$DO_VAULT" -eq 1 ]; then
  head_ "Verschlüsselter Vault"
  if [ -e "$VAULT" ]; then
    skip "$(short "$VAULT") existiert"
  elif [ "$DRY" -eq 1 ]; then
    printf '  %s[dry]%s hdiutil create %s (%s, AES-256, APFS)\n' "$c_skip" "$c_0" "$(short "$VAULT")" "$VAULT_SIZE"
  else
    printf '  Passwort für den Vault (am besten aus 1Password generiert): '
    read -rs p1; echo
    printf '  Wiederholen: '
    read -rs p2; echo
    [ "$p1" = "$p2" ] || { warn "Passwörter stimmen nicht überein – Vault übersprungen."; p1=""; }
    if [ -n "$p1" ]; then
      printf '%s\0' "$p1" | hdiutil create -size "$VAULT_SIZE" -type SPARSEBUNDLE -fs APFS \
        -encryption AES-256 -stdinpass -volname Vault "$VAULT" >/dev/null
      unset p1 p2
      ok "$(short "$VAULT") angelegt (wächst dynamisch bis $VAULT_SIZE)"
      warn "Beim ersten Öffnen: 'Im Schlüsselbund sichern' NICHT anhaken."
    fi
  fi
fi

# ---------------------------------------------------------------- 6. Downloads-Cleaner
if [ "$DO_CLEANER" -eq 1 ]; then
  head_ "Downloads-Cleaner (älter als ${KEEP_DAYS} Tage → Papierkorb)"

  if [ "$DRY" -eq 1 ]; then
    printf '  %s[dry]%s %s und %s schreiben, Agent laden (täglich 12:00)\n' \
      "$c_skip" "$c_0" "$(short "$CLEANER_BIN")" "$(short "$CLEANER_PLIST")"
  else
    cat > "$CLEANER_BIN" <<EOF
#!/bin/bash
# Verschiebt Einträge in ~/Downloads, die älter als ${KEEP_DAYS} Tage sind, in den Papierkorb.
set -u
DAYS=${KEEP_DAYS}
cd "\$HOME/Downloads" || exit 1
find . -mindepth 1 -maxdepth 1 -mtime +\$DAYS -print0 | while IFS= read -r -d '' f; do
  f="\${f#./}"
  if [ -x /usr/bin/trash ]; then
    /usr/bin/trash "\$f" || continue
  else
    dest="\$HOME/.Trash/\$f"
    [ -e "\$dest" ] && dest="\$HOME/.Trash/\$(date +%Y%m%d-%H%M%S)_\$f"
    mv "\$f" "\$dest" || continue
  fi
  echo "\$(date '+%F %T') → Papierkorb: \$f"
done
EOF
    chmod +x "$CLEANER_BIN"
    mkdir -p "$(dirname "$CLEANER_PLIST")" "$(dirname "$CLEANER_LOG")"

    cat > "$CLEANER_PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>${CLEANER_LABEL}</string>
  <key>ProgramArguments</key>
  <array><string>${CLEANER_BIN}</string></array>
  <key>StartCalendarInterval</key>
  <dict><key>Hour</key><integer>12</integer><key>Minute</key><integer>0</integer></dict>
  <key>RunAtLoad</key><false/>
  <key>StandardOutPath</key><string>${CLEANER_LOG}</string>
  <key>StandardErrorPath</key><string>${CLEANER_LOG}</string>
</dict>
</plist>
EOF
    launchctl bootout "gui/$(id -u)/${CLEANER_LABEL}" 2>/dev/null || true
    launchctl bootstrap "gui/$(id -u)" "$CLEANER_PLIST"
    ok "Agent geladen – läuft täglich 12:00 (verpasste Läufe holt macOS nach dem Aufwachen nach)"
    warn "macOS schützt ~/Downloads: beim ersten Lauf kann 'Operation not permitted' im Log stehen."
    warn "Dann /bin/bash unter Einstellungen → Datenschutz → Festplattenvollzugriff erlauben."
    printf '  Testlauf: %s   Log: %s\n' "launchctl kickstart gui/$(id -u)/${CLEANER_LABEL}" "$(short "$CLEANER_LOG")"
  fi
fi

head_ "Fertig"
[ "$DRY" -eq 1 ] && echo "  Ohne --dry-run ausführen, um die Änderungen anzuwenden."
echo