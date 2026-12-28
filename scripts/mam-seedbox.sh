#!/bin/sh
# Keeps MyAnonamouse's "Dynamic Seedbox" record pointed at the VPN's current IP.
#
# Runs inside gluetun's network namespace (network_mode: service:gluetun), so the
# request to MAM leaves through the same VPN IP that qBittorrent announces from.
# MAM_ID is the mam_id of a session created in MAM → Preferences → Security for
# this purpose only (ASN-locked, "Dynamic seedbox: Yes"). MAM can rotate the
# cookie in its reply, so the rotated value is kept in a cookie jar and used from
# then on. Changing MAM_SEEDBOX_ID in .env discards the jar and starts over.
#
# MAM replies:  200 "Completed" (IP updated) · 200 "No change"
#               429 "Last Change too recent" (retry next round)
#               403 IP/ASN mismatch or bad cookie → make a new session

JAR=/data/mam.cookies
SEED=/data/mam_id.seed          # the MAM_ID the jar was started from
INTERVAL="${MAM_SEEDBOX_INTERVAL:-3600}"
URL=https://t.myanonamouse.net/json/dynamicSeedbox.php

log() { echo "$(date '+%Y-%m-%d %H:%M:%S') $*"; }

# Restarting gluetun leaves this container attached to gluetun's old network,
# which has nothing but loopback, until this container restarts too.
has_network() {
  awk 'NR > 1 && $1 != "lo" { found = 1 } END { exit !found }' /proc/net/route
}

# Sleep for $1 seconds, checking the network every minute. If it's gone, give
# gluetun a minute to come back up, then exit so Docker restarts this container
# on gluetun's new network.
nap() {
  left="$1"
  while [ "$left" -gt 0 ]; do
    sleep 60
    left=$((left - 60))
    if ! has_network; then
      log "lost gluetun's network (gluetun restarted?), restarting in 60 seconds"
      sleep 60
      exit 1
    fi
  done
}

if [ -z "$MAM_ID" ]; then
  log "MAM_SEEDBOX_ID is not set in .env; nothing to do."
  # Sleep instead of exiting so restart: unless-stopped doesn't spin.
  exec sleep 2147483647
fi

# A new MAM_ID in .env means a new session: forget the old session's cookie.
if [ "$(cat "$SEED" 2>/dev/null)" != "$MAM_ID" ]; then
  rm -f "$JAR"
  printf '%s' "$MAM_ID" > "$SEED"
fi

while true; do
  if grep -q mam_id "$JAR" 2>/dev/null; then
    cookie="$JAR"
  else
    cookie="mam_id=$MAM_ID"
  fi

  body=$(curl -sS --max-time 30 -w '\n%{http_code}' -c "$JAR" -b "$cookie" "$URL" 2>&1)
  code=$(printf '%s' "$body" | tail -n1)
  msg=$(printf '%s' "$body" | sed '$d')

  wait="$INTERVAL"
  case "$code" in
    200) log "ok: $msg" ;;
    429) log "too recent, will retry next round: $msg" ;;
    403) log "REJECTED: $msg - create a new ASN-locked dynamic seedbox session in MAM and put its mam_id in MAM_SEEDBOX_ID" ;;
    *)   # Usually the VPN isn't up yet (e.g. gluetun just restarted): retry soon.
         log "error (HTTP $code, VPN down?), retrying in 5 minutes: $msg"
         wait=300 ;;
  esac

  nap "$wait"
done
