#!/usr/bin/env bash
set -euo pipefail
# Install the host-level services in host/ on the pai NUC. Does not touch k3s.
# Called by bootstrap.sh; also safe to run alone, repeatedly.
#
# Set NEW_RELIC_LICENSE_KEY (the 40-character ingest key, not an NRAK user key)
# on first install or to rotate it. Otherwise the key already on pai is kept.

SSH_HOST="pai"
HOST_DIR="$(cd "$(dirname "$0")/../host" && pwd)"

if [ -n "${NEW_RELIC_LICENSE_KEY:-}" ]; then
  if [[ ! "$NEW_RELIC_LICENSE_KEY" =~ ^[A-Za-z0-9]{40}$ ]]; then
    echo "NEW_RELIC_LICENSE_KEY should be a 40-character ingest key." >&2
    exit 1
  fi
fi

echo "==> Installing host services"
REMOTE_DIR="$(ssh "$SSH_HOST" 'mktemp -d')"
trap 'ssh "$SSH_HOST" "rm -rf $REMOTE_DIR"' EXIT
scp -qr "$HOST_DIR/." "$SSH_HOST:$REMOTE_DIR/"
if [ -n "${NEW_RELIC_LICENSE_KEY:-}" ]; then
  # mktemp -d is private to the pai user. install.sh tests the key before using it.
  printf 'NR_LICENSE_KEY=%s\n' "$NEW_RELIC_LICENSE_KEY" \
    | ssh "$SSH_HOST" "umask 077; cat > $REMOTE_DIR/newrelic.env"
fi
ssh "$SSH_HOST" "bash $REMOTE_DIR/install.sh"
