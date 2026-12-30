#!/usr/bin/env bash
set -euo pipefail
# Bootstrap the pai NUC from this Mac, over SSH: k3s plus host-level services.
# Idempotent — safe to re-run; re-syncs config and manifests each time.
#
# Prereqs: `ssh pai` works passwordless (key + ~/.ssh/config alias), the pai
# user has passwordless sudo, and ~/.config/pai-nuc/env exists (see env.example).
#
# Netplan is deliberately not applied here: a mistake would cut off SSH.

K3S_VERSION="v1.36.2+k3s1"
SSH_HOST="pai"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
INFRA_DIR="$SCRIPT_DIR/.."
LOCAL_ENV="${PAI_NUC_ENV:-$HOME/.config/pai-nuc/env}"

if [ ! -f "$LOCAL_ENV" ]; then
  echo "Missing $LOCAL_ENV — copy $INFRA_DIR/env.example there and fill it in." >&2
  exit 1
fi
# shellcheck source=/dev/null
. "$LOCAL_ENV"
# Without node-ip, k3s picks the primary address, which is the wrong one on pai.
if [[ ! "${K3S_NODE_IP:-}" =~ ^[0-9]+(\.[0-9]+){3}$ ]]; then
  echo "K3S_NODE_IP in $LOCAL_ENV is not set to an IPv4 address." >&2
  exit 1
fi

echo "==> Syncing k3s config"
{ cat "$INFRA_DIR/k3s-config.yaml"; echo "node-ip: $K3S_NODE_IP"; } \
  | ssh "$SSH_HOST" 'cat > /tmp/k3s-config.yaml'
ssh "$SSH_HOST" 'sudo mkdir -p /etc/rancher/k3s && sudo mv /tmp/k3s-config.yaml /etc/rancher/k3s/config.yaml'

echo "==> Installing k3s $K3S_VERSION (no-op if already at this version)"
ssh "$SSH_HOST" "curl -sfL https://get.k3s.io | INSTALL_K3S_VERSION=$K3S_VERSION sh -"

echo "==> Syncing auto-deploy manifests"
scp -q "$INFRA_DIR"/manifests/*.yaml "$SSH_HOST:/tmp/"
for f in "$INFRA_DIR"/manifests/*.yaml; do
  base="$(basename "$f")"
  ssh "$SSH_HOST" "sudo mv /tmp/$base /var/lib/rancher/k3s/server/manifests/$base"
done

echo "==> Waiting for node Ready"
ssh "$SSH_HOST" 'sudo k3s kubectl wait --for=condition=Ready node/pai --timeout=120s'

"$SCRIPT_DIR/host.sh"

echo "==> Done. Fetch a local kubeconfig with bin/kubeconfig.sh"
