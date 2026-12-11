#!/usr/bin/env bash
# Container- und Dienst-Inventar pro Server
# Aufruf:  sudo bash inventory.sh
# Ergebnis: ./inventory-<host>.tsv  (Container, Docker auf dem Host + in LXD-Instanzen)
#           ./services-<host>.txt   (laufende systemd-Dienste, Snaps, LXD-Instanzen)
set -uo pipefail

HOST=$(hostname -s)
OUT="inventory-${HOST}.tsv"
SVC="services-${HOST}.txt"

printf 'host\tlxd_instance\tcontainer\timage\ttag\tpinned\timage_created\tdigest\tcompose_project\tcompose_dir\tstatus\trestart\tports\tmounts\tlikely_stateful\n' > "$OUT"

STATEFUL_RE='postgres|postgis|mysql|mariadb|mongo|redis|valkey|elasticsearch|opensearch|clickhouse|synapse|mastodon|stalwart|globaleaks|minio|influx|signoz'

# $@ = Präfix-Kommando (leer für Host, "lxc exec <name> --" für LXD)
collect_docker() {
  local where="$1"; shift
  local -a pre=("$@")
  "${pre[@]}" sh -c 'command -v docker >/dev/null 2>&1' || return 0
  local ids
  ids=$("${pre[@]}" docker ps -aq 2>/dev/null) || return 0
  [ -z "$ids" ] && return 0

  # shellcheck disable=SC2086
  "${pre[@]}" docker inspect --format \
'{{.Name}}|{{.Config.Image}}|{{.Image}}|{{index .Config.Labels "com.docker.compose.project"}}|{{index .Config.Labels "com.docker.compose.project.working_dir"}}|{{.State.Status}}|{{.HostConfig.RestartPolicy.Name}}|{{range $p, $b := .NetworkSettings.Ports}}{{if $b}}{{(index $b 0).HostPort}}->{{$p}} {{end}}{{end}}|{{range .Mounts}}{{if .Name}}{{.Name}}{{else}}{{.Source}}{{end}}:{{.Destination}} {{end}}' \
    $ids 2>/dev/null |
  while IFS='|' read -r name image imgid proj dir status restart ports mounts; do
    name=${name#/}
    local tag="latest"
    local base="${image%@*}"
    [[ "${base##*/}" == *:* ]] && tag="${base##*:}"
    [[ "$image" == *@sha256:* ]] && tag="digest"
    local pinned="nein"
    [[ "$tag" != "latest" && "$tag" != "stable" && "$tag" != "main" ]] && pinned="ja"
    local created digest
    created=$("${pre[@]}" docker image inspect --format '{{.Created}}' "$imgid" 2>/dev/null | cut -c1-10)
    digest=$("${pre[@]}" docker image inspect --format '{{if .RepoDigests}}{{index .RepoDigests 0}}{{end}}' "$imgid" 2>/dev/null | sed 's/.*@//' | cut -c1-19)
    local stateful="nein"
    if [[ "$image $name" =~ $STATEFUL_RE ]] || [[ -n "${mounts// /}" && "$mounts" == *"/var/lib"* ]]; then
      stateful="ja"
    fi
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
      "$HOST" "$where" "$name" "${base%:*}" "$tag" "$pinned" "$created" "$digest" \
      "$proj" "$dir" "$status" "$restart" "${ports% }" "${mounts% }" "$stateful" >> "$OUT"
  done
}

echo "== Docker auf dem Host"
collect_docker "-"

{
  echo "# Host: $HOST  ($(date -Iseconds))"
  echo "# OS: $(. /etc/os-release 2>/dev/null; echo "${PRETTY_NAME:-unbekannt}")"
  echo "# Docker: $(docker version --format '{{.Server.Version}}' 2>/dev/null || echo '-')"
  echo
  echo "## Laufende systemd-Dienste"
  systemctl list-units --type=service --state=running --no-legend --no-pager 2>/dev/null | awk '{print $1}'
  echo
  if command -v snap >/dev/null 2>&1; then
    echo "## Snaps"; snap list 2>/dev/null; echo
  fi
} > "$SVC"

if command -v lxc >/dev/null 2>&1; then
  echo "== LXD-Instanzen"
  {
    echo "## LXD-Instanzen"
    lxc list -c nsN4 --format csv 2>/dev/null
    echo
  } >> "$SVC"
  while IFS=, read -r inst state; do
    [ "$state" = "RUNNING" ] || continue
    echo "   -> $inst"
    collect_docker "$inst" lxc exec "$inst" --
    {
      echo "## Dienste in LXD-Instanz $inst"
      lxc exec "$inst" -- systemctl list-units --type=service --state=running --no-legend --no-pager 2>/dev/null | awk '{print $1}'
      echo
    } >> "$SVC"
  done < <(lxc list -c ns --format csv 2>/dev/null)
fi

echo
echo "Fertig: $(($(wc -l < "$OUT") - 1)) Container -> $OUT"
echo "        Dienste/Snaps/LXD     -> $SVC"
