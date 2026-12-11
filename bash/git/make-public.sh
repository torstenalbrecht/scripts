#!/usr/bin/env bash
# dfs und seccheck öffentlich machen – mit eingeschränkten Projekt-Features.
# Voraussetzung: glab installiert und angemeldet (glab auth status), jq installiert.
#   bash make-public.sh            # Dry-Run: zeigt nur den aktuellen Stand
#   bash make-public.sh --apply    # ändert die Einstellungen
#
# Reihenfolge: erst Features sperren, DANN Sichtbarkeit auf public –
# so ist zu keinem Zeitpunkt etwas offen, das nicht offen sein soll.
# "private" bei *_access_level heißt in GitLab: "Only project members".
set -euo pipefail

APPLY=${1:-}

show() {
  glab api "projects/$1" | jq '{path_with_namespace, visibility, request_access_enabled, public_jobs,
    issues_access_level, merge_requests_access_level, builds_access_level, wiki_access_level,
    snippets_access_level, container_registry_access_level, packages_enabled, forking_access_level}'
}

lockdown() {        # $1 = URL-kodierter Pfad, $2 = CI-Zugriff (disabled|private)
  glab api -X PUT "projects/$1" \
    -f request_access_enabled=false \
    -f public_jobs=false \
    -f issues_access_level=private \
    -f merge_requests_access_level=private \
    -f forking_access_level=enabled \
    -f builds_access_level="$2" \
    -f wiki_access_level=disabled \
    -f snippets_access_level=disabled \
    -f container_registry_access_level=disabled \
    -f packages_enabled=false \
    -f pages_access_level=private \
    -f analytics_access_level=private \
    -f security_and_compliance_access_level=private \
    -f environments_access_level=private \
    -f feature_flags_access_level=disabled \
    -f infrastructure_access_level=disabled \
    -f monitor_access_level=private \
    -f releases_access_level=private \
    -f requirements_access_level=disabled \
    -f model_experiments_access_level=disabled \
    -f model_registry_access_level=disabled >/dev/null
  # main: kein Force-Push
  glab api -X PATCH "projects/$1/protected_branches/main" -f allow_force_push=false >/dev/null
}

go_public() {
  glab api -X PUT "projects/$1" -f visibility=public >/dev/null
}

DFS="torstenalbrecht%2Fdfs"
SEC="torstenalbrecht%2Fseccheck"

echo "== Vorher =="; show "$DFS"; show "$SEC"

echo "== CI-Variablen in seccheck (nur Name/Flags, keine Werte) =="
glab api "projects/$SEC/variables" | jq -r '.[] | "\(.key)\tmasked=\(.masked)\tprotected=\(.protected)"'

if [[ "$APPLY" != "--apply" ]]; then
  echo; echo "Dry-Run – nichts geändert. Mit --apply ausführen."; exit 0
fi

lockdown "$DFS" disabled      # dfs hat keine Pipeline
lockdown "$SEC" private       # seccheck braucht CI, aber Jobs/Logs/Artefakte nur für Mitglieder
go_public "$DFS"
go_public "$SEC"

echo "== Nachher =="; show "$DFS"; show "$SEC"