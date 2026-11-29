#!/bin/bash
# Run restart-media-stack.sh on the Synology from your laptop over SSH.
#
#   ./remote-restart-media-stack.sh
#
# Connection details come from .env next to this script (see .env.example):
#   NAS_HOST, NAS_USER, NAS_REPO
# Environment variables win over .env, e.g. for a one-off:
#   NAS_USER=someone-else ./remote-restart-media-stack.sh
set -euo pipefail

ENV_FILE="$(cd "$(dirname "$0")" && pwd)/.env"

# Read only the NAS_* keys from .env, without executing the file as shell code.
load_env_var() {
  local key="$1" line value
  [ -n "${!key:-}" ] && return 0        # already set in the environment
  [ -f "$ENV_FILE" ] || return 0
  line="$(grep -E "^[[:space:]]*${key}=" "$ENV_FILE" | tail -n 1 || true)"
  [ -n "$line" ] || return 0
  value="${line#*=}"
  value="${value%$'\r'}"                # tolerate CRLF line endings
  value="${value#\"}"; value="${value%\"}"
  value="${value#\'}"; value="${value%\'}"
  printf -v "$key" '%s' "$value"
}

load_env_var NAS_HOST
load_env_var NAS_USER
load_env_var NAS_REPO
NAS_REPO="${NAS_REPO:-/volume1/plex/docker/synology-plex-arr-stack}"

if [ -z "${NAS_HOST:-}" ] || [ -z "${NAS_USER:-}" ]; then
  echo "NAS_HOST and NAS_USER must be set — add them to ${ENV_FILE} (see .env.example)." >&2
  exit 1
fi

echo "==> Updating media stack on ${NAS_USER}@${NAS_HOST}"
# -t gives sudo a terminal so it can ask for your NAS password.
# "sudo bash" works even if the script lost its executable bit on the NAS.
ssh -t "${NAS_USER}@${NAS_HOST}" "sudo bash '${NAS_REPO}/restart-media-stack.sh'"
