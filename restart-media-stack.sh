#!/bin/bash
# Pull the latest repo changes and container images, restart the media stack, then
# check that everything came up. Run on the NAS as root:  sudo ./restart-media-stack.sh
set -euo pipefail

if [ "$(id -u)" -ne 0 ]; then
  echo "Run this as root: sudo $0" >&2
  exit 1
fi

# Containers that share gluetun's network. They're recreated on every run so they
# can't be left attached to an old gluetun.
VPN_CLIENTS="qbittorrent mam-seedbox"

# name:port for each web UI. Any HTTP reply counts as up.
WEB_UIS="qbittorrent:8080 sabnzbd:8081 prowlarr:9696 byparr:8191 radarr:7878
sonarr:8989 chaptarr:8789 audiobookshelf:13378"

SETTLE=60   # seconds to let containers start (or crash) before checking
TRIES=18    # how many times to poll, 10 seconds apart

problems=()

state() { docker inspect -f '{{.State.Status}}' "$1" 2>/dev/null || echo missing; }
health() { docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{end}}' "$1" 2>/dev/null || true; }

wait_for_vpn() {
  local i
  for ((i = 0; i < TRIES; i++)); do
    [ "$(health gluetun)" = healthy ] && return 0
    sleep 10
  done
  return 1
}

web_up() {
  local i
  for ((i = 0; i < TRIES; i++)); do
    curl -s -o /dev/null --max-time 5 "http://localhost:$1/" && return 0
    sleep 10
  done
  return 1
}

# Everything is inside main so that "git pull" can safely replace this file mid-run.
main() {
  # Always run from the repo folder, wherever the script is called from.
  cd "$(dirname "$0")"

  echo "==> Pulling repo changes"
  git pull

  echo "==> Pulling latest container images"
  docker compose pull

  echo "==> Recreating containers with new images or config"
  # A failure here (usually the VPN not coming up) is reported below, not fatal.
  docker compose up -d || echo "==> Some containers didn't start; checking"

  echo "==> Waiting for the VPN"
  if wait_for_vpn; then
    # shellcheck disable=SC2086
    docker compose up -d --force-recreate --no-deps $VPN_CLIENTS ||
      problems+=("could not recreate: $VPN_CLIENTS")
  else
    problems+=("gluetun: VPN is not healthy (sudo docker logs gluetun)")
  fi

  echo "==> Letting containers settle"
  sleep "$SETTLE"

  local services svc ui
  services=$(docker compose config --services)

  for svc in $services; do
    if [ "$(state "$svc")" != running ]; then
      echo "==> $svc is $(state "$svc"), restarting it"
      docker compose up -d "$svc" || true
      docker restart "$svc" >/dev/null || true
      sleep 10
      [ "$(state "$svc")" = running ] ||
        problems+=("$svc: $(state "$svc") (sudo docker logs $svc)")
    fi
  done

  echo "==> Checking web pages"
  for ui in $WEB_UIS; do
    svc=${ui%:*}
    if ! web_up "${ui#*:}"; then
      echo "==> $svc isn't answering, restarting it"
      docker restart "$svc" >/dev/null || true
      web_up "${ui#*:}" ||
        problems+=("$svc: no reply on port ${ui#*:} (sudo docker logs $svc)")
    fi
  done

  # The newest line says whether MyAnonamouse accepted the VPN's IP.
  case "$(docker logs --tail 1 mam-seedbox 2>&1 || true)" in
    *REJECTED*) problems+=("mam-seedbox: MAM rejected the session; see docs/setup-guide.md §9") ;;
    *"error (HTTP"*) problems+=("mam-seedbox: could not reach MAM (sudo docker logs mam-seedbox)") ;;
  esac

  echo "==> Removing old, unused images"
  docker image prune -f

  echo "==> Current status"
  docker compose ps

  if [ "${#problems[@]}" -gt 0 ]; then
    echo "==> PROBLEMS:"
    printf '  - %s\n' "${problems[@]}"
    return 1
  fi
  echo "==> All containers are up"
}

main "$@"; exit
