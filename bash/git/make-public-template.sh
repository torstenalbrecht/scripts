#!/usr/bin/env bash
# GitLab-Repos öffentlich machen – mit eingeschränkten Projekt-Features.
#
#   bash make-public.sh torstenalbrecht/dfs                      # Dry-Run: nur anzeigen
#   bash make-public.sh --apply torstenalbrecht/dfs              # umstellen
#   bash make-public.sh --apply torstenalbrecht/dfs torstenalbrecht/seccheck
#   bash make-public.sh --apply --ci off gruppe/repo             # CI-Erkennung überschreiben
#
# Voraussetzung: glab (angemeldet, siehe `glab auth status`) und jq.
#
# Ablauf je Repo: erst Features sperren, DANN Sichtbarkeit auf public –
# so ist zu keinem Zeitpunkt etwas offen, das nicht offen sein soll.
# "private" bei *_access_level heißt in GitLab: "Only project members".
set -euo pipefail

usage() { sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'; exit 1; }

APPLY=0
CI_MODE=auto
REPOS=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    --apply) APPLY=1 ;;
    --ci)    CI_MODE="${2:?--ci braucht on|off}"; shift ;;
    -h|--help) usage ;;
    -*)      echo "Unbekannte Option: $1" >&2; usage ;;
    *)       REPOS+=("${1%/}") ;;
  esac
  shift
done
[[ ${#REPOS[@]} -gt 0 ]] || usage
command -v glab >/dev/null || { echo "glab fehlt" >&2; exit 1; }
command -v jq   >/dev/null || { echo "jq fehlt"   >&2; exit 1; }

enc() { jq -rn --arg s "$1" '$s|@uri'; }

show() {
  glab api "projects/$1" | jq '{path_with_namespace, visibility, default_branch, request_access_enabled,
    public_jobs, issues_access_level, merge_requests_access_level, builds_access_level,
    wiki_access_level, snippets_access_level, container_registry_access_level, packages_enabled}'
}

process() {
  local path="$1" id ci builds branch
  id=$(enc "$path")
  echo; echo "################ $path ################"

  if ! glab api "projects/$id" >/dev/null 2>&1; then
    echo "✗ Projekt nicht gefunden oder kein Zugriff – übersprungen."; return
  fi
  branch=$(glab api "projects/$id" | jq -r '.default_branch // "main"')

  # CI nötig? → Pipelines nur für Mitglieder, sonst ganz aus
  case "$CI_MODE" in
    on)  ci=1 ;;
    off) ci=0 ;;
    *)   if glab api "projects/$id/repository/files/.gitlab-ci.yml?ref=$(enc "$branch")" >/dev/null 2>&1
         then ci=1; else ci=0; fi ;;
  esac
  builds=$([[ $ci == 1 ]] && echo private || echo disabled)
  echo "CI: $([[ $ci == 1 ]] && echo 'vorhanden → Pipelines nur für Mitglieder' || echo 'keine → Pipelines aus')"

  echo "== Vorher =="; show "$id"

  if [[ $ci == 1 ]]; then
    echo "== CI-Variablen (nur Name/Flags, keine Werte) =="
    glab api "projects/$id/variables" 2>/dev/null \
      | jq -r 'if length==0 then "  (keine)" else .[] | "  \(.key)\tmasked=\(.masked)\tprotected=\(.protected)" end' || true
    unmasked=$(glab api "projects/$id/variables" 2>/dev/null | jq -r '[.[]|select(.masked==false)]|length' || echo 0)
    if [[ "$unmasked" != "0" ]]; then
      echo "⚠ $unmasked Variable(n) nicht maskiert – vor dem Veröffentlichen auf Masked + Protected setzen!"
      [[ $APPLY == 1 ]] && { echo "✗ Abbruch für $path."; return; }
    fi
  fi

  if [[ $APPLY == 0 ]]; then echo "Dry-Run – nichts geändert."; return; fi

  # 1) Features sperren
  glab api -X PUT "projects/$id" \
    -f request_access_enabled=false \
    -f public_jobs=false \
    -f issues_access_level=private \
    -f merge_requests_access_level=private \
    -f forking_access_level=enabled \
    -f builds_access_level="$builds" \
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
  echo "✓ Features eingeschränkt"

  # 2) Default-Branch schützen, kein Force-Push
  local b; b=$(enc "$branch")
  if glab api "projects/$id/protected_branches/$b" >/dev/null 2>&1; then
    glab api -X PATCH "projects/$id/protected_branches/$b" -f allow_force_push=false >/dev/null
  else
    glab api -X POST "projects/$id/protected_branches" -f name="$branch" \
      -f push_access_level=40 -f merge_access_level=40 -f allow_force_push=false >/dev/null
  fi
  echo "✓ $branch geschützt, kein Force-Push"

  # 3) Erst jetzt öffentlich
  glab api -X PUT "projects/$id" -f visibility=public >/dev/null
  echo "✓ Sichtbarkeit: public"

  echo "== Nachher =="; show "$id"
}

for r in "${REPOS[@]}"; do process "$r"; done
[[ $APPLY == 0 ]] && echo && echo "Zum Umstellen mit --apply erneut ausführen."
exit 0