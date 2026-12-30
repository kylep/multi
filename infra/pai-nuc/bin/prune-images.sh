#!/usr/bin/env bash
set -euo pipefail
# Delete old agent-platform images from pai. Lists them unless given --delete.
# What is kept is described in host/prune-images.py.

SSH_HOST="pai"
SCRIPT="$(cd "$(dirname "$0")/../host" && pwd)/prune-images.py"

case "${1:-}" in
  "" | --delete) ;;
  *) echo "Usage: $0 [--delete]" >&2; exit 2 ;;
esac
ssh "$SSH_HOST" "sudo python3 - ${1:-}" < "$SCRIPT"
