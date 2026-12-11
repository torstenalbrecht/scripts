#!/usr/bin/env bash
# GitLab-Repos auf privat stellen – inkl. der Einstellungen, die trotz
# "private" sonst noch nach außen offen sein können.
#
#   bash make-private.sh torstenalbrecht/dfs                       # Dry-Run: nur anzeigen
#   bash make-private.sh --apply torstenalbrecht/dfs               # umstellen
#   bash make-private.sh --apply torstenalbrecht/dfs torstenalbrecht/seccheck
#   bash make-private.sh --apply --restore-features gruppe/repo    # Features für Mitglieder wieder an
#
# Voraussetzung: glab (angemeldet, siehe `glab auth status`) und jq.
#
# Ablauf je Repo: ERST Sichtbarkeit auf private, DANN Rest-Lecks schließen –
# so ist das Repo so früh wie möglich zu.
# In einem privaten Projekt heißen "enabled" und "private" bei *_access_level
# beides: "Only project members". Ausnahmen, die trotzdem öffentlich sein
# können: Pages (public), Package Registry (public), öffentliche Job-Logs.
set -euo pipefail

usage() { sed -n '2,11p' "$0" | sed 's/^# \{0,1\}//'; exit 1; }

APPLY=0
RESTORE=0
REPOS=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    --apply)            APPLY=1 ;;
    --restore-features) RESTORE=1 ;;
    -h|--help)          usage ;;
    -*)                 echo "Unbekannte Option: $1" >&2; usage ;;
    *)                  REPOS+=("${1%/}") ;;
  esac
  shift
done
[[ ${#REPOS[@]} -gt 0 ]] || usage
command -v glab >/dev/null || { echo "glab fehlt" >&2; exit 1; }
command -v jq   >/dev/null || { echo "jq fehlt"   >&2; exit 1; }

enc() { jq -rn --arg s "$1" '$s|@uri'; }

show() {
  glab api "projects/$1" | jq '{path_with_namespace, visibility, forks_count, request_access_enabled,
    public_jobs, forking_access_level, pages_access_level, package_registry_access_level,
    issues_access_level, merge_requests_access_level, builds_access_level, wiki_access_level,
    snippets_access_level, container_registry_access_level, packages_enabled}'
}

process() {
  local path="$1" id vis
  id=$(enc "$path")
  echo; echo "################ $path ################"

  if ! glab api "projects/$id" >/dev/null 2>&1; then
    echo "✗ Projekt nicht gefunden oder kein Zugriff – übersprungen."; return
  fi

  echo "== Vorher =="; show "$id"

  # Forks bleiben, wie sie sind – sie werden NICHT mit privat.
  echo "== Forks =="
  glab api "projects/$id/forks?per_page=100" 2>/dev/null \
    | jq -r 'if length==0 then "  (keine)" else .[] | "  \(.path_with_namespace)\t\(.visibility)" end' || true
  pubforks=$(glab api "projects/$id/forks?per_page=100" 2>/dev/null \
    | jq -r '[.[]|select(.visibility!="private")]|length' || echo 0)
  [[ "$pubforks" != "0" ]] && echo "⚠ $pubforks Fork(s) nicht privat – die bleiben sichtbar, ggf. selbst umstellen/löschen."

  # Push-Mirrors spiegeln den Code ggf. weiter an öffentliche Orte.
  echo "== Push-Mirrors =="
  glab api "projects/$id/remote_mirrors" 2>/dev/null \
    | jq -r 'if length==0 then "  (keine)" else .[] | "  \(.url)\tenabled=\(.enabled)" end' || true

  if [[ $APPLY == 0 ]]; then echo "Dry-Run – nichts geändert."; return; fi

  # 1) Sofort privat
  glab api -X PUT "projects/$id" -f visibility=private >/dev/null
  echo "✓ Sichtbarkeit: private"

  # 2) Was trotz "private" noch nach außen zeigen kann
  glab api -X PUT "projects/$id" \
    -f public_jobs=false \
    -f request_access_enabled=false \
    -f forking_access_level=private \
    -f pages_access_level=private >/dev/null
  echo "✓ Job-Logs, Zugriffsanfragen, Forking, Pages nur für Mitglieder"

  # Package Registry kann bei privaten Projekten separat auf "public" stehen.
  # Feld gibt es erst in neueren GitLab-Versionen – Fehler wird toleriert.
  if glab api -X PUT "projects/$id" -f package_registry_access_level=private >/dev/null 2>&1; then
    echo "✓ Package Registry nur für Mitglieder"
  else
    echo "• Package Registry: Feld nicht unterstützt – übersprungen"
  fi

  # 3) Optional: die vom Public-Skript gesperrten Features wieder einschalten
  #    ("enabled" = in privaten Projekten nur Mitglieder).
  if [[ $RESTORE == 1 ]]; then
    glab api -X PUT "projects/$id" \
      -f issues_access_level=enabled \
      -f merge_requests_access_level=enabled \
      -f builds_access_level=enabled \
      -f wiki_access_level=enabled \
      -f snippets_access_level=enabled \
      -f container_registry_access_level=enabled \
      -f packages_enabled=true \
      -f analytics_access_level=enabled \
      -f security_and_compliance_access_level=private \
      -f environments_access_level=enabled \
      -f feature_flags_access_level=enabled \
      -f infrastructure_access_level=enabled \
      -f monitor_access_level=enabled \
      -f releases_access_level=enabled \
      -f requirements_access_level=enabled >/dev/null
    echo "✓ Features für Mitglieder wieder eingeschaltet"
  fi

  vis=$(glab api "projects/$id" | jq -r '.visibility')
  [[ "$vis" == "private" ]] || echo "✗ ACHTUNG: Sichtbarkeit ist '$vis', nicht 'private'!"

  echo "== Nachher =="; show "$id"
}

for r in "${REPOS[@]}"; do process "$r"; done
[[ $APPLY == 0 ]] && echo && echo "Zum Umstellen mit --apply erneut ausführen."
exit 0
