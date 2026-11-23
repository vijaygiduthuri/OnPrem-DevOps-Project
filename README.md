# On-Prem DevOps on AWS

An RKE2 Kubernetes cluster on EC2 "on-prem" VMs, with a Helm-installed platform (Traefik, MetalLB, OpenBao, Harbor, Jenkins, Headlamp) and a three-tier demo app, **Mini Status Hub**.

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
app/        Mini Status Hub: frontend (nginx), api and stats (FastAPI), docker-compose
k8s/phase2/ Plain manifests to run the app on RKE2 before the Helm chart exists
docs/       One guide per phase
```

More folders (`rke2/`, `helm/platform/`, `helm/app/`, `jenkins/`) are added as the phases progress.
