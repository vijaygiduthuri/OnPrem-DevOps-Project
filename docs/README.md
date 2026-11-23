# On-Prem DevOps on AWS: Documentation

AWS EC2 instances stand in for on-prem VMs. An RKE2 Kubernetes cluster runs on them, every platform component is installed with Helm, and a three-tier app (Mini Status Hub) is deployed with a custom Helm chart.

Work through the phases in order. Each one ends with a **Verify** section.

| Phase | Guide | Result | Status |
|---|---|---|---|
| 1 | [Application and local testing](phase-1-application.md) | App running on Docker Compose at `http://localhost:8080` | Done |
| 2 | [RKE2 cluster: 2 masters, 3 workers](phase-2-rke2-cluster.md) | App running on RKE2 via NodePort `:30080` | Ready to test |
| 3 | Platform via Helm: Traefik, MetalLB, OpenBao, Harbor, Jenkins | `http://<ip>/harbor`, `/jenkins`, `/openbao` | Planned |
| 4 | Custom Helm chart for the app | App at `http://<ip>/` with HPA, NetworkPolicies, a postgres StatefulSet, OpenBao auth | Planned |
| 5 | Headlamp dashboard | `http://<ip>/headlamp` | Planned |
| 6+ | Enhancements | cert-manager TLS, Prometheus/Grafana/Loki, Argo CD, External Secrets, Kyverno, Velero/MinIO | Planned |

## Final URL map (after phase 5)

| URL | Target |
|---|---|
| `http://<ip>/` | Mini Status Hub frontend |
| `http://<ip>/api/*` | Mini Status Hub api |
| `http://<ip>/harbor` | Redirects to `http://harbor.<ip>.nip.io`. Harbor can't run under a sub-path |
| `http://<ip>/jenkins` | Jenkins (`jenkinsUriPrefix=/jenkins`) |
| `http://<ip>/openbao` | Redirects to OpenBao's `/ui/` |
| `http://<ip>/headlamp` | Headlamp (`config.baseURL=/headlamp`) |

## Design decisions

- **Traefik, not ingress-nginx.** ingress-nginx was retired upstream in March 2026 and no longer gets security fixes. RKE2's packaged ingress is disabled, and Traefik is installed by Helm.
- **MetalLB is installed for the on-prem story only.** L2 mode needs ARP, which AWS VPCs don't support. Real traffic enters through Traefik's `hostPort: 80` on the node with the public IP.
- **No secrets in git.** `.env`, kubeconfigs, OpenBao unseal keys and Terraform state are all git-ignored.
