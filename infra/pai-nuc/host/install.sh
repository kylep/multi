#!/usr/bin/env bash
set -euo pipefail
# Runs on pai, copied there by bin/host.sh. A newrelic.env next to this script
# is a new ingest key to install.

FLUENT_BIT_VERSION="5.2.2"
FLUENT_BIT_FINGERPRINT="C3C0A28534B9293EAF51FABD9F9DDC083888C1CD"
UBUNTU_CODENAME="resolute"
WIFI_INTERFACE="wlp58s0"
KEY_FILE=/etc/fluent-bit/newrelic.env
cd "$(dirname "$0")"

# NEEDRESTART_SUSPEND stops apt restarting unrelated services, including the
# network. It has to be passed through `env`: sudo-rs ignores `sudo -E`.
apt_get() {
  sudo env DEBIAN_FRONTEND=noninteractive NEEDRESTART_SUSPEND=1 apt-get "$@"
}

# Sends one log line using the key in the given file, keeping the key out of argv.
key_works() {
  local status
  status="$(sudo sed -n 's/^NR_LICENSE_KEY=/Api-Key: /p' "$1" \
    | curl -sS -m 20 -o /dev/null -w '%{http_code}' -H @- -H 'Content-Type: application/json' \
        -d '[{"message":"New Relic key check from host/install.sh","hostname":"pai","logtype":"setup"}]' \
        https://log-api.newrelic.com/log/v1)" || true
  echo "New Relic answered HTTP ${status:-none} to a test log."
  case "$status" in
    202) return 0 ;;
    401 | 403) return 1 ;;
    *) return 2 ;; # outage or network problem: says nothing about the key
  esac
}

echo "--> WiFi power-save off"
if ! command -v iw > /dev/null; then
  apt_get update -qq
  apt_get install -y -qq --no-install-recommends iw
fi
sudo install -m 644 wifi-powersave-off.service /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now wifi-powersave-off.service
if ! /usr/sbin/iw dev "$WIFI_INTERFACE" get power_save | grep 'Power save: off'; then
  echo "WiFi power save is still on for $WIFI_INTERFACE." >&2
  exit 1
fi

echo "--> SSH with keys only"
if ! ssh-keygen -lf ~/.ssh/authorized_keys > /dev/null; then
  echo "No usable key in ~/.ssh/authorized_keys; leaving SSH passwords on." >&2
  exit 1
fi
sudo install -m 644 sshd-keys-only.conf /etc/ssh/sshd_config.d/10-pai.conf
if ! sudo sshd -t; then
  sudo rm /etc/ssh/sshd_config.d/10-pai.conf
  echo "sshd rejects its configuration; removed ours again." >&2
  exit 1
fi
sudo systemctl reload ssh # open sessions stay up
if ! sudo sshd -T | grep -x 'passwordauthentication no'; then
  echo "SSH still accepts passwords: another file overrides ours." >&2
  exit 1
fi

echo "--> Host health report"
if ! command -v smartctl > /dev/null; then
  apt_get update -qq
  apt_get install -y -qq --no-install-recommends smartmontools
fi
sudo install -d /usr/local/lib/pai
sudo install -m 755 host-health.py /usr/local/lib/pai/host-health.py
sudo install -m 644 host-health.service host-health.timer /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now host-health.timer
sudo systemctl start host-health.service

echo "--> Quieter host logs"
if [ -d /etc/rsyslog.d ]; then # absent on a journal-only install
  sudo install -m 644 rsyslog-quiet.conf /etc/rsyslog.d/10-pai-quiet.conf
  if ! problems="$(sudo rsyslogd -N1 2>&1)"; then
    sudo rm /etc/rsyslog.d/10-pai-quiet.conf
    echo "rsyslog rejects its configuration; removed ours again." >&2
    echo "$problems" >&2
    exit 1
  fi
  sudo systemctl restart rsyslog
fi

echo "--> AppArmor profile for containers"
# Loaded every time, and before the file is installed: comparing files would miss
# a run that stopped in between. Running containers switch to it straight away.
sudo apparmor_parser -r cri-containerd.apparmor.d
sudo install -m 644 cri-containerd.apparmor.d /etc/apparmor.d/cri-containerd.apparmor.d

echo "--> Fluent Bit $FLUENT_BIT_VERSION"
installed="$(dpkg-query -W -f='${Version}' fluent-bit 2>/dev/null || true)"
if [ "$installed" != "$FLUENT_BIT_VERSION" ]; then
  if ! command -v gpg > /dev/null; then
    apt_get update -qq
    apt_get install -y -qq --no-install-recommends gpg gpg-agent
  fi
  curl -fsS -m 30 -o fluentbit.asc https://packages.fluentbit.io/fluentbit.key
  # Export only the expected key, so nothing else in the download is trusted.
  mkdir -m 700 gnupg
  gpg --homedir gnupg --quiet --import fluentbit.asc
  gpg --homedir gnupg --export "$FLUENT_BIT_FINGERPRINT" > fluentbit.gpg
  if [ ! -s fluentbit.gpg ]; then
    echo "The Fluent Bit download does not contain the expected signing key." >&2
    exit 1
  fi
  sudo install -m 644 fluentbit.gpg /usr/share/keyrings/fluentbit.gpg
  echo "deb [signed-by=/usr/share/keyrings/fluentbit.gpg] https://packages.fluentbit.io/ubuntu/$UBUNTU_CODENAME $UBUNTU_CODENAME main" \
    | sudo tee /etc/apt/sources.list.d/fluent-bit.list > /dev/null
  apt_get update -qq
  apt_get install -y -qq --no-install-recommends --allow-downgrades --allow-change-held-packages \
    "fluent-bit=$FLUENT_BIT_VERSION"
fi
# Upgrades happen by changing FLUENT_BIT_VERSION, not through `apt upgrade`.
sudo apt-mark hold fluent-bit > /dev/null

if [ -e newrelic.env ]; then
  if ! key_works newrelic.env; then
    echo "The new key was not installed." >&2
    exit 1
  fi
  sudo install -o root -g root -m 600 newrelic.env "$KEY_FILE"
fi

sudo install -m 644 fluent-bit/pai.conf fluent-bit/pai.lua /etc/fluent-bit/
sudo install -d /etc/systemd/system/fluent-bit.service.d
sudo install -m 644 fluent-bit/service-override.conf /etc/systemd/system/fluent-bit.service.d/pai.conf
sudo systemctl daemon-reload

if ! sudo test -s "$KEY_FILE"; then
  echo "No New Relic key on this host; Fluent Bit is installed but not started."
  echo "Re-run bin/host.sh with NEW_RELIC_LICENSE_KEY set."
  exit 0
fi
sudo systemctl enable fluent-bit
sudo systemctl restart fluent-bit
sleep 3
systemctl is-active fluent-bit

result=0
key_works "$KEY_FILE" || result=$?
if [ "$result" = 1 ]; then
  echo "The host services are installed, but New Relic rejects the key on this host." >&2
  exit 1
elif [ "$result" = 2 ]; then
  echo "Could not test the key; Fluent Bit buffers logs and keeps retrying." >&2
fi
