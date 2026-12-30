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
  if [ "${#NEW_RELIC_LICENSE_KEY}" -ne 40 ]; then
    echo "NEW_RELIC_LICENSE_KEY should be a 40-character ingest key." >&2
    exit 1
  fi
  echo "==> Installing the New Relic ingest key"
  printf 'NR_LICENSE_KEY=%s\n' "$NEW_RELIC_LICENSE_KEY" \
    | ssh "$SSH_HOST" 'sudo install -d /etc/fluent-bit && sudo install -m 600 /dev/stdin /etc/fluent-bit/newrelic.env'
fi

echo "==> Installing host services"
REMOTE_DIR="$(ssh "$SSH_HOST" 'mktemp -d')"
scp -qr "$HOST_DIR/." "$SSH_HOST:$REMOTE_DIR/"
ssh "$SSH_HOST" "bash $REMOTE_DIR/install.sh; status=\$?; rm -rf $REMOTE_DIR; exit \$status"
