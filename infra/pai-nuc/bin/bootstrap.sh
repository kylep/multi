#!/usr/bin/env bash
set -euo pipefail
# Bootstrap the pai NUC from this Mac, over SSH: k3s plus host-level services.
# Restarts k3s only if its config, version or service definition changed.
#
# Prereqs: `ssh pai` works passwordless (key + ~/.ssh/config alias), the pai
# user has passwordless sudo, netplan is already applied by hand, and
# ~/.config/pai-nuc/env exists (see env.example).

K3S_VERSION="v1.36.2+k3s1"
SSH_HOST="pai"
INTERFACE="wlp58s0"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
INFRA_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
LOCAL_ENV="${PAI_NUC_ENV:-$HOME/.config/pai-nuc/env}"

if [ ! -f "$LOCAL_ENV" ]; then
  echo "Missing $LOCAL_ENV — copy $INFRA_DIR/env.example there and fill it in." >&2
  exit 1
fi
unset K3S_NODE_IP
# shellcheck source=/dev/null
. "$LOCAL_ENV"
if [[ ! "${K3S_NODE_IP:-}" =~ ^[0-9]+(\.[0-9]+){3}$ ]]; then
  echo "K3S_NODE_IP in $LOCAL_ENV is not set to an IPv4 address." >&2
  exit 1
fi

echo "==> Checking that K3S_NODE_IP is a secondary address on $SSH_HOST's $INTERFACE"
addresses="$(ssh "$SSH_HOST" "ip -o -4 addr show dev $INTERFACE scope global")"
if ! grep -F " inet $K3S_NODE_IP/" <<< "$addresses" | grep -w secondary > /dev/null; then
  echo "K3S_NODE_IP in $LOCAL_ENV is not a secondary address on $SSH_HOST's $INTERFACE. Nothing was changed." >&2
  exit 1
fi

echo "==> Installing k3s $K3S_VERSION"
REMOTE_DIR="$(ssh "$SSH_HOST" 'mktemp -d')"
trap 'ssh "$SSH_HOST" "rm -rf $REMOTE_DIR"' EXIT
{ cat "$INFRA_DIR/k3s-config.yaml"; echo "node-ip: $K3S_NODE_IP"; } \
  | ssh "$SSH_HOST" "cat > $REMOTE_DIR/config.yaml"
scp -qr "$INFRA_DIR/host/install-k3s.sh" "$INFRA_DIR/manifests" "$SSH_HOST:$REMOTE_DIR/"
ssh "$SSH_HOST" "bash $REMOTE_DIR/install-k3s.sh '$K3S_VERSION' '$K3S_NODE_IP'"

"$SCRIPT_DIR/host.sh"

echo "==> Done. Fetch a local kubeconfig with bin/kubeconfig.sh"
