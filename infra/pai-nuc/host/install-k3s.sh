#!/usr/bin/env bash
set -euo pipefail
# Runs on pai, copied there by bin/bootstrap.sh with config.yaml and manifests/.
# Usage: install-k3s.sh <k3s-version> <node-ip>

VERSION="$1"
NODE_IP="$2"
CONFIG=/etc/rancher/k3s/config.yaml
MANIFESTS=/var/lib/rancher/k3s/server/manifests
cd "$(dirname "$0")"

# Download first: a failed download must not leave a half-applied config.
curl -fsSL -m 60 -o get-k3s.sh https://get.k3s.io

if ! sudo cmp -s config.yaml "$CONFIG"; then
  echo "--> k3s config changed"
  sudo mkdir -p "$(dirname "$CONFIG")"
  sudo install -m 644 config.yaml "$CONFIG"
fi

INSTALL_K3S_VERSION="$VERSION" sh get-k3s.sh

# The installer does not notice config changes, so compare times ourselves. This
# also catches a config written by an earlier run that stopped before restarting.
started="$(date -d "$(systemctl show k3s -p ActiveEnterTimestamp --value)" +%s)"
if [ "$(sudo stat -c %Y "$CONFIG")" -ge "$started" ]; then
  echo "--> Restarting k3s to apply its config"
  sleep 1 # timestamps are whole seconds; keep the restart later than the write
  sudo systemctl restart k3s
fi

sudo mkdir -p "$MANIFESTS"
for f in manifests/*.yaml; do
  sudo install -m 644 "$f" "$MANIFESTS/"
done

echo "--> Waiting for the node"
actual=""
for _ in $(seq 1 60); do
  actual="$(sudo k3s kubectl get node pai -o jsonpath='{.status.addresses[?(@.type=="InternalIP")].address}' 2>/dev/null || true)"
  if [ "$actual" = "$NODE_IP" ]; then break; fi
  sleep 2
done
if [ "$actual" != "$NODE_IP" ]; then
  echo "k3s is not using the configured node-ip." >&2
  exit 1
fi
sudo k3s kubectl wait --for=condition=Ready node/pai --timeout=120s
