# Infrastructure

Everything here runs on or supports the Rancher Desktop cluster on the
Mac laptop, except pai-nuc which is its own machine.

## [pai-nuc](pai-nuc/)
Host-level setup of the pai Intel NUC: single-node k3s (SSH bootstrap,
auto-deploy manifests), WiFi fix, and OS log forwarding.

## [local-k8s](local-k8s/)
Bootstrap for the local cluster (Vault etc.).

## [ai-security-toolkit-1](ai-security-toolkit-1/)
semgrep + trivy + gitleaks scan image used by this repo's pre-PR checks.

Retired infra (aws, mac-setup, openclaw-k8s, ai-lint-toolkit,
containers, and the pai-m1 `ai-agents` stack — its agent workloads are
superseded by the agent-platform project) moved to
[kylep/multi-sandbox](https://github.com/kylep/multi-sandbox).
