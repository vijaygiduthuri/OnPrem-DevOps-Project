# On-Prem DevOps on AWS: Documentation

AWS EC2 instances stand in for on-prem VMs. Terraform builds the infrastructure, an RKE2 Kubernetes cluster runs on it, every platform component is installed with Helm, and the demo app (Mini Status Hub) is delivered with GitOps: GitHub Actions builds and pushes images to Harbor, and Argo CD deploys them.

Work through the phases in order. Each one ends with a **Verify** section.

| Phase | Guide | What you build | Result | Status |
|---|---|---|---|---|
| 1 | [Application and local testing](phase-1-application.md) | Mini Status Hub with Docker Compose | `http://localhost:8080` | ✅ Done |
| 2 | [AWS infrastructure with Terraform](phase-2-aws-infra-terraform.md) | VPC, security group, 5 × EC2, Elastic IPs (modular Terraform) | `ssh rke2-master-1` | ✅ Done |
| 3 | [RKE2 cluster: 2 masters, 3 workers](phase-3-rke2-cluster.md) | RKE2 by hand, local-path storage, app via plain manifests (optional) | 5 nodes Ready | ✅ Done |
| 4 | [Traefik + Cloudflare DNS](phase-4-traefik-dns.md) | Traefik (Helm) on worker-1 ports 80/443, IP allowlist for admin UIs, your domain → worker-1 | `http://<domain>` answers | ✅ Done |
| 5 | [cert-manager](phase-5-cert-manager.md) | Let's Encrypt certificate (HTTP-01, no API token), HTTP → HTTPS | `https://<domain>` 🔒 | ✅ Done |
| 6 | [Argo CD](phase-6-argocd.md) | GitOps controller at `/argocd` (your IP only), login admin / admin@123, CLI, demo app | `https://<domain>/argocd` | ✅ Done |
| 7 | [OpenBao + External Secrets](phase-7-openbao.md) | Secrets store (Raft, 3 pods), unseal keys, app secrets, Kubernetes auth, External Secrets sync | `https://<domain>/openbao` | ✅ Done |
| 8 | [Harbor](phase-8-harbor.md) | Private registry (login admin / Admin@12345), project `mini-status-hub`, robots `ci` (push) and `pull`; registry public, UI your IP only | `https://harbor.<domain>` (`/harbor` redirects) | ✅ Done |
| 9 | [GitHub Actions CI + app Helm chart](phase-9-ci-github-actions.md) | Chart in `helm/app/` (HPA, NetworkPolicies, postgres StatefulSet, ExternalSecrets, read-only containers); pipeline builds the 3 images → pushes to Harbor → writes the git SHA as each image tag in `helm/app/values.yaml` | Images in Harbor, tag-bump commit in GitHub | ✅ Done |
| 10 | [Deploy the app with Argo CD](phase-10-argocd-deploy-app.md) | GitHub token as a repo Secret, Argo CD Application for `helm/app/` (auto-sync, self-heal); every pipeline run goes live | App on `https://<domain>/` | ✅ Done |
| 11 | [Headlamp](phase-11-headlamp.md) | Kubernetes dashboard (your IP only), ServiceAccount token login, Headlamp itself without admin rights | `https://<domain>/headlamp` | ✅ Done |
| 12+ | Enhancements | Prometheus/Grafana/Loki, Kyverno, Velero + MinIO, Longhorn, 3rd master | | Later |

## Final URL map (after phase 11)

| URL | Target | Access |
|---|---|---|
| `https://<domain>/` | Mini Status Hub frontend | Public |
| `https://<domain>/api/*` | Mini Status Hub api | Public |
| `https://harbor.<domain>` | Harbor (can't run under a sub-path); `/harbor` redirects here | Public, login required |
| `https://<domain>/argocd` | Argo CD | Your IP only |
| `https://<domain>/openbao` | Redirects to OpenBao's `/ui/` | Your IP only |
| `https://<domain>/headlamp` | Headlamp | Your IP only |

## CI/CD flow (phases 9 and 10)

```mermaid
sequenceDiagram
    autonumber
    box rgba(230,81,0,0.15) You
        actor Dev as Developer
    end
    box rgba(40,53,147,0.15) GitHub
        participant GH as GitHub repo
        participant CI as GitHub Actions
    end
    box rgba(67,160,71,0.15) RKE2 cluster
        participant HB as Harbor
        participant CD as Argo CD
        participant K8s as App pods
    end

    Dev->>GH: git push (change in app/)
    rect rgba(40,53,147,0.10)
        Note over GH,HB: CI (Phase 9)
        GH->>CI: start pipeline
        CI->>CI: build frontend, api, stats
        CI->>HB: push images :<git sha>
        CI->>GH: commit helm/app/values.yaml (tag = <git sha>)
    end
    rect rgba(67,160,71,0.10)
        Note over GH,K8s: CD with Argo CD (Phase 10)
        loop every ~3 minutes
            CD->>GH: anything new in helm/app?
        end
        CD->>K8s: helm upgrade with the new tag
        K8s->>HB: pull the new images
    end
    K8s-->>Dev: new version live at vijaygiduthuri.com
```

## Design decisions

- **Terraform for the infrastructure, manual RKE2.** The VMs are reproducible and cheap to destroy every night; the cluster install stays hands-on for learning.
- **Traefik, not ingress-nginx.** ingress-nginx was retired upstream in March 2026. RKE2's own packaged ingress is disabled (`ingress-controller: none`) and Traefik is installed with Helm.
- **No load balancer.** Traffic enters through Traefik's `hostPort` 80/443 on worker-1, which holds an Elastic IP. MetalLB isn't used: its L2 mode needs ARP, which AWS VPCs don't support.
- **Public web, private admin.** 80/443 are open to the internet (GitHub-hosted runners push to Harbor, Let's Encrypt checks port 80); admin UIs are restricted to your IP by a Traefik IP allowlist. Every other port is open only to your IP, by the security group.
- **No secrets in git.** `.env`, `terraform.tfvars`, Terraform state, kubeconfigs, OpenBao unseal keys and tokens are git-ignored; runtime secrets live in OpenBao and GitHub Secrets.
