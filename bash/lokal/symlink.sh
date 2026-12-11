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

Link "$DOTFILES/config/ghostty/"     "$HOME/.config/ghostty"
Link "$DOTFILES/config/mise/"        "$HOME/.config/mise"

echo ""
echo "Fertig. Prüfen mit:"
echo "  for d in ~/.config/*/; do d=\"\${d%/}\"; [ -L \"\$d\" ] && echo \"OK \$d\" || echo \"REAL \$d\"; done"
