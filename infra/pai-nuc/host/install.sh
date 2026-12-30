#!/usr/bin/env bash
set -euo pipefail
# Runs on pai, copied there by bin/host.sh.

FLUENT_BIT_VERSION="5.2.2"
FLUENT_BIT_FINGERPRINT="C3C0A28534B9293EAF51FABD9F9DDC083888C1CD"
UBUNTU_CODENAME="resolute"
cd "$(dirname "$0")"

# Without this, apt can restart unrelated services, including the network.
export DEBIAN_FRONTEND=noninteractive NEEDRESTART_SUSPEND=1

echo "--> WiFi power-save off"
sudo install -m 644 wifi-powersave-off.service /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now wifi-powersave-off.service

echo "--> Fluent Bit $FLUENT_BIT_VERSION"
installed="$(dpkg-query -W -f='${Version}' fluent-bit 2>/dev/null || true)"
if [ "$installed" != "$FLUENT_BIT_VERSION" ]; then
  curl -fsS -m 30 -o fluentbit.asc https://packages.fluentbit.io/fluentbit.key
  gpg --show-keys --with-colons fluentbit.asc > fluentbit.info
  if ! grep -q "^fpr:*$FLUENT_BIT_FINGERPRINT:" fluentbit.info; then
    echo "Fluent Bit signing key does not match the expected fingerprint." >&2
    exit 1
  fi
  gpg --yes -o fluentbit.gpg --dearmor fluentbit.asc
  sudo install -m 644 fluentbit.gpg /usr/share/keyrings/fluentbit.gpg
  echo "deb [signed-by=/usr/share/keyrings/fluentbit.gpg] https://packages.fluentbit.io/ubuntu/$UBUNTU_CODENAME $UBUNTU_CODENAME main" \
    | sudo tee /etc/apt/sources.list.d/fluent-bit.list > /dev/null
  sudo apt-get update -qq
  sudo -E apt-get install -y -qq --no-install-recommends "fluent-bit=$FLUENT_BIT_VERSION"
fi

sudo install -m 644 fluent-bit/pai.conf fluent-bit/pai.lua /etc/fluent-bit/
sudo install -d /etc/systemd/system/fluent-bit.service.d
sudo install -m 644 fluent-bit/service-override.conf /etc/systemd/system/fluent-bit.service.d/pai.conf
sudo systemctl daemon-reload

if sudo test -s /etc/fluent-bit/newrelic.env; then
  sudo systemctl enable fluent-bit
  sudo systemctl restart fluent-bit
  sleep 3
  systemctl is-active fluent-bit
else
  echo "No New Relic key on this host; Fluent Bit is installed but not started."
  echo "Re-run bin/host.sh with NEW_RELIC_LICENSE_KEY set."
fi
