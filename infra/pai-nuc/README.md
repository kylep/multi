# pai-nuc

Everything host-level on the pai Intel NUC (Ubuntu Server 26.04, WiFi-attached,
reachable as `pai`), including its single-node k3s.

- `bin/bootstrap.sh` — installs/updates everything over SSH; idempotent
- `bin/host.sh` — just the host services in `host/`, without touching k3s
- `bin/kubeconfig.sh` — pulls a local kubeconfig to `~/.kube/pai-nuc.yaml`
- `k3s-config.yaml` — the k3s server config; bootstrap adds `node-ip` and syncs it to `/etc/rancher/k3s/config.yaml`
- `manifests/` — workloads, synced to the k3s auto-deploy dir
- `host/` — WiFi power-save fix, OS log forwarding to New Relic, netplan template

## Local values

This repo is public, so real addresses and credentials stay out of it:

| What | Where |
|------|-------|
| `K3S_NODE_IP` | `~/.config/pai-nuc/env` on the Mac (start from `env.example`) |
| Real netplan config | `~/.config/pai-nuc/netplan.yaml` on the Mac (template in `host/netplan.example.yaml`) |
| New Relic ingest key | `/etc/fluent-bit/newrelic.env` on pai, set by running `bin/host.sh` with `NEW_RELIC_LICENSE_KEY` |

`bootstrap.sh` stops if `K3S_NODE_IP` is missing. Netplan is applied by hand,
because a mistake there cuts off SSH.

## OS logs

Fluent Bit sends the systemd journal (kernel, auth, services; not pod logs) to
New Relic. Query it with `SELECT * FROM Log WHERE hostname = 'pai'`. It masks
common password and token patterns, and drops lines above 40 per second averaged
over an hour to protect the free tier's monthly quota.

Full documentation: [pai NUC k3s wiki page](../../apps/blog/blog/markdown/wiki/devops/pai-nuc-k3s.md).
