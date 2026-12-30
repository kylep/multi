#!/usr/bin/env bash
set -euo pipefail
# Install or update New Relic's Kubernetes integration on pai, from this Mac.
# Prereqs: helm, bin/kubeconfig.sh has been run, and bin/host.sh has put the
# New Relic ingest key on pai.

CHART_VERSION="9.0.9"
NAMESPACE="newrelic"
SSH_HOST="pai"
INFRA_DIR="$(cd "$(dirname "$0")/.." && pwd)"
export KUBECONFIG="${PAI_KUBECONFIG:-$HOME/.kube/pai-nuc.yaml}"

echo "==> Copying the ingest key into the cluster"
# Runs entirely on pai, so the key never leaves it or appears in an argument.
ssh "$SSH_HOST" "sudo bash -s" << 'REMOTE'
set -euo pipefail
k() { k3s kubectl "$@"; }
k create namespace newrelic --dry-run=client -o yaml | k apply -f - > /dev/null
sed -n 's/^NR_LICENSE_KEY=//p' /etc/fluent-bit/newrelic.env | tr -d '\n' \
  | k -n newrelic create secret generic newrelic-license --from-file=licenseKey=/dev/stdin --dry-run=client -o yaml \
  | k apply -f - > /dev/null
REMOTE

echo "==> Installing nri-bundle $CHART_VERSION"
helm upgrade --install newrelic-bundle nri-bundle \
  --repo https://helm-charts.newrelic.com --version "$CHART_VERSION" \
  --namespace "$NAMESPACE" --values "$INFRA_DIR/k8s-monitoring.yaml" --wait --timeout 4m
