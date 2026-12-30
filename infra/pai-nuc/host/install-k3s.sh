#!/usr/bin/env bash
set -euo pipefail
# Runs on pai, copied there by bin/bootstrap.sh with config.yaml and manifests/.
# Usage: install-k3s.sh <k3s-version> <node-ip>

VERSION="$1"
NODE_IP="$2"
CONFIG=/etc/rancher/k3s/config.yaml
MANIFESTS=/var/lib/rancher/k3s/server/manifests
cd "$(dirname "$0")"

service_hash() {
  # The files do not exist yet on a fresh machine.
  { sudo cat /usr/local/bin/k3s /etc/systemd/system/k3s.service /etc/systemd/system/k3s.service.env 2> /dev/null || true; } | sha256sum
}
node() { sudo k3s kubectl get node pai -o jsonpath="$1" 2> /dev/null || true; }
running_ip() { node '{.status.addresses[?(@.type=="InternalIP")].address}'; }
running_version() { node '{.status.nodeInfo.kubeletVersion}'; }

# Do every download before touching the config, so a failed one changes nothing
# that a later reboot would pick up. We restart k3s ourselves: the installer
# does not notice config changes or an earlier run that stopped halfway.
curl -fsSL -m 60 -o get-k3s.sh https://get.k3s.io
before="$(service_hash)"
INSTALL_K3S_VERSION="$VERSION" INSTALL_K3S_SKIP_START=true sh get-k3s.sh

restart=""
[ "$before" = "$(service_hash)" ] || restart="k3s was installed or updated"
if ! sudo cmp -s config.yaml "$CONFIG"; then
  sudo mkdir -p "$(dirname "$CONFIG")"
  sudo install -m 644 config.yaml "$CONFIG"
  restart="its config changed"
fi
if ! systemctl is-active --quiet k3s; then
  restart="it is not running"
elif [ -z "$restart" ]; then
  # Leftovers from an interrupted run.
  started="$(date -d "$(systemctl show k3s -p ActiveEnterTimestamp --value)" +%s)"
  if [ "$(sudo stat -c %Y "$CONFIG")" -ge "$started" ]; then
    restart="its config is newer than the running service"
  elif [ "$(running_version)" != "$VERSION" ]; then
    restart="it is running a different version"
  fi
fi
if [ -n "$restart" ]; then
  echo "--> Restarting k3s: $restart"
  sleep 1 # timestamps are whole seconds; keep the restart later than the write
  sudo systemctl restart k3s
fi

sudo mkdir -p "$MANIFESTS"
for f in manifests/*.yaml; do
  sudo install -m 644 "$f" "$MANIFESTS/"
done

echo "--> Waiting for the node"
for _ in $(seq 1 60); do
  if [ "$(running_ip)" = "$NODE_IP" ] && [ "$(running_version)" = "$VERSION" ]; then break; fi
  sleep 2
done
if [ "$(running_ip)" != "$NODE_IP" ] || [ "$(running_version)" != "$VERSION" ]; then
  echo "k3s is not running $VERSION on the configured node-ip. Check: systemctl status k3s" >&2
  exit 1
fi
sudo k3s kubectl wait --for=condition=Ready node/pai --timeout=120s
