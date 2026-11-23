# On-Prem DevOps on AWS

An RKE2 Kubernetes cluster on EC2 "on-prem" VMs built with Terraform, a Helm-installed platform (Traefik, cert-manager, Argo CD, OpenBao, Harbor, Headlamp), and a three-tier demo app, **Mini Status Hub**, delivered with GitOps (GitHub Actions → Harbor → Argo CD).

The step-by-step guides are in [docs/](docs/README.md).

## Quick start (phase 1, local)

```bash
cd app
cp .env.example .env          # set your own passwords
docker compose up -d --build
./scripts/smoke-test.sh http://localhost:8080
```

## Repository layout

```
app/                Mini Status Hub: frontend (nginx), api and stats (FastAPI), docker-compose
terraform-aws/      AWS infrastructure: modules (vpc, security-groups, key-pair, ec2, elastic-ip)
                    and environments/dev with all the values
k8s/app-manifests/  Plain manifests to run the app on RKE2 before the Helm chart exists
k8s/platform/       Cluster-wide objects (Traefik allowlist, test routes, ...)
helm/platform/      Helm values for each platform component (Traefik, cert-manager, Argo CD, OpenBao, ...)
helm/app/           Helm chart of Mini Status Hub (deployed by Argo CD)
.github/workflows/  GitHub Actions CI: build images, push to Harbor, update the chart's image tags
docs/               One guide per phase - start at docs/README.md
```

More folders (`argocd/`) are added as the phases progress.
