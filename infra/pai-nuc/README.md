# pai-nuc

Everything host-level on the pai Intel NUC (Ubuntu Server 26.04, WiFi-attached,
reachable as `pai`), including its single-node k3s.

- `bin/bootstrap.sh` — installs/updates everything over SSH; restarts k3s only if something about it changed
- `bin/host.sh` — just the host services in `host/`, without touching k3s
- `bin/prune-images.sh` — lists old agent-platform images on pai; `--delete` removes them, keeping what is in use and the newest five of each
- `bin/kubeconfig.sh` — pulls a local kubeconfig to `~/.kube/pai-nuc.yaml`
- `k3s-config.yaml` — the k3s server config; bootstrap adds `node-ip` and syncs it to `/etc/rancher/k3s/config.yaml`
- `manifests/` — workloads, synced to the k3s auto-deploy dir
- `bin/k8s-monitoring.sh` — New Relic's Kubernetes integration, configured by `k8s-monitoring.yaml`
- `host/` — WiFi power-save fix, key-only SSH, log forwarding to New Relic, quieter rsyslog, the container AppArmor profile, netplan template

## Local values

This repo is public, so real addresses and credentials stay out of it:

| What | Where |
|------|-------|
| `K3S_NODE_IP` | `~/.config/pai-nuc/env` on the Mac (start from `env.example`) |
| Real netplan config | `~/.config/pai-nuc/netplan.yaml` on the Mac (template in `host/netplan.example.yaml`) |
| New Relic ingest key | `/etc/fluent-bit/newrelic.env` on pai, set by running `bin/host.sh` with `NEW_RELIC_LICENSE_KEY` |

`bootstrap.sh` stops before changing anything unless `K3S_NODE_IP` is a secondary
address on pai's WiFi interface. Netplan is applied by hand, because a mistake there cuts off SSH.
On a fresh machine, do that first.

## Alerts

`bin/alerts.py` creates or updates New Relic's alert policy "pai" from the list at the
top of the file, and emails the address already set up in the account. Run it after
changing the list. It needs `NEW_RELIC_API_KEY`, a user key.

## Telemetry

| Data | Sent by | Query |
|------|---------|-------|
| OS journal (kernel, auth, services) | Fluent Bit on the host | `FROM Log WHERE logtype = 'journald'` |
| Pod logs, every namespace | Fluent Bit on the host | `FROM Log WHERE logtype = 'pod' FACET workload` |
| Drives, temperature, updates (hourly) | `host/host-health.py` | `FROM Log WHERE syslog_identifier = 'host-health'` |
| Cluster health and events | `nri-bundle` in the cluster | `FROM K8sContainerSample`, `FROM InfrastructureEvent` |

Agent runs are sent by agent-platform itself, not from here.

- **Private text is withheld.** Agent runner output, failed-tool output, Postgres
  error details, URL query strings, email addresses and domain names in
  `agent-controls` (formerly `parental-controls`) never leave pai. A line whose
  pod can't be identified is sent without its text. Add new rules to `PRIVATE` in `host/fluent-bit/pai.lua`.
- **No privileged pods.** The Kubernetes integration can't read Secrets or
  ConfigMaps, which costs some host metrics. Its `descriptions` scraper must stay
  off: it sends every workload's environment values.

- **Masking is best effort.** `host/fluent-bit/pai.lua` masks values given to names
  such as password, token, secret and API key, plus URL and `Authorization`
  credentials. It prefers hiding too much: `token=x&id=1` loses the `id` too,
  and a list or object hides the rest of the line. It
  can't recognise a bare secret or short flags like `-pVALUE`.
- **Routine noise is dropped.** `JOURNAL_NOISE` and `POD_NOISE` in
  `host/fluent-bit/pai.lua` list it, by exact line shape. Rules skip warnings and
  errors unless marked `any = true`, which a few kernel and pod-network lines are.
  A rule with `level` sends the line at that level instead of dropping it.
  The lines are still on pai, in the journal and `kubectl logs`; the two kernel
  ones are also kept out of `/var/log` by `host/rsyslog-quiet.conf`.
- **Byte budget.** Auth, kernel, other OS logs and pod logs have separate budgets, about 78 GB a
  month in total, to stay under the 100 GB free tier. When one runs out, lines are
  dropped and a `log-budget` warning is sent at most once a minute.
- **Key check.** `bin/host.sh` sends New Relic a test log line, and one more when
  installing a new key.
- **Outages.** Up to 500 MB is buffered on disk, then the oldest logs are dropped. New
  Relic may also discard logs that arrive more than 48 hours late. A crash can lose
  the last batch read from the journal. Catching up after Fluent Bit has been stopped
  for most of a day can exceed the byte budget.

Full documentation: [pai NUC k3s wiki page](../../apps/blog/blog/markdown/wiki/devops/pai-nuc-k3s.md).
