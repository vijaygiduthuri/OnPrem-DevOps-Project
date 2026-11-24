# On-Prem DevOps on AWS

An RKE2 Kubernetes cluster on EC2 "on-prem" VMs built with Terraform, a Helm-installed platform (Traefik, cert-manager, Argo CD, OpenBao, Harbor, Headlamp), and a three-tier demo app, **Mini Status Hub**, delivered with GitOps (GitHub Actions → Harbor → Argo CD).

The step-by-step guides are in [docs/](docs/README.md).

## Architecture

```mermaid
flowchart TB
    dev(["👩‍💻 Developer"])
    user(["🌐 Users and admins"])

    subgraph GH["GitHub"]
        repo[("Repo: app/ · helm/app/ · terraform-aws/")]
        gha["GitHub Actions CI<br/>build → push → update tag"]
    end

    cf["Cloudflare DNS<br/>vijaygiduthuri.com · *.vijaygiduthuri.com"]
    le["Let's Encrypt"]
    tf["Terraform"]

    subgraph AWS["AWS · VPC 10.10.0.0/16"]
        subgraph RKE2["RKE2 cluster: 2 masters + 3 workers"]
            traefik["Traefik ingress<br/>:80 / :443 on worker-1"]
            certm["cert-manager"]

            subgraph PLAT["Platform tools (Helm)"]
                argocd["Argo CD<br/>/argocd"]
                harbor["Harbor registry<br/>harbor.vijaygiduthuri.com"]
                bao["OpenBao ×3<br/>/openbao"]
                eso["External Secrets"]
                headlamp["Headlamp<br/>/headlamp"]
            end

            subgraph APP["Mini Status Hub app"]
                fe["frontend<br/>nginx · HPA"]
                api["api<br/>FastAPI · HPA"]
                stats["stats<br/>FastAPI"]
                pg[("PostgreSQL<br/>StatefulSet")]
            end
        end
    end

    %% build and deliver
    dev -- "git push" --> repo
    repo -- "triggers" --> gha
    gha -- "push images" --> harbor
    gha -- "commit new tag" --> repo
    argocd -- "reads chart" --> repo
    argocd -- "deploys" --> APP
    harbor -. "image pull" .-> APP

    %% traffic
    user -- "vijaygiduthuri.com" --> cf
    cf -- "worker-1 IP" --> traefik
    traefik -- "/ and /api" --> fe
    traefik -- "admin UIs" --> PLAT

    %% inside the app
    fe --> api --> stats --> pg
    stats -- "read config" --> bao
    bao --> eso
    eso -- "DB password,<br/>pull secret" --> APP

    %% certificates and infrastructure
    certm <-- "HTTP-01" --> le
    certm -- "TLS certs" --> traefik
    tf -- "VPC, SG, 5× EC2, IPs" --> AWS
```

### GitOps flow: from `git push` to the live app

```mermaid
sequenceDiagram
    autonumber
    actor Dev as Developer
    participant GH as GitHub repo
    participant CI as GitHub Actions
    participant HB as Harbor
    participant CD as Argo CD
    participant K8s as RKE2 cluster

    Dev->>GH: git push (change in app/)
    GH->>CI: start pipeline
    CI->>CI: build frontend, api, stats
    CI->>HB: push images :<git sha>
    CI->>GH: commit helm/app/values.yaml (tag = <git sha>)
    loop every ~3 minutes
        CD->>GH: anything new in helm/app?
    end
    CD->>K8s: helm upgrade with the new tag
    K8s->>HB: pull the new images
    K8s-->>Dev: new version live at https://vijaygiduthuri.com
```

### Who reaches what

| URL | What | Access |
|---|---|---|
| `https://vijaygiduthuri.com/` | Mini Status Hub app | Public |
| `https://vijaygiduthuri.com/argocd` | Argo CD | Allowlisted IP only |
| `https://vijaygiduthuri.com/openbao` | OpenBao UI | Allowlisted IP only |
| `https://vijaygiduthuri.com/headlamp` | Headlamp dashboard | Allowlisted IP only |
| `https://harbor.vijaygiduthuri.com` | Harbor UI | Allowlisted IP only (registry `/v2` public, login required) |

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
k8s/platform/       Cluster-wide objects (Traefik allowlist, certificates, ingresses, logins, ...)
helm/platform/      Helm values for each platform component (Traefik, cert-manager, Argo CD, OpenBao, ...)
helm/app/           Helm chart of Mini Status Hub (deployed by Argo CD)
.github/workflows/  GitHub Actions CI: build images, push to Harbor, update the chart's image tags
docs/               One guide per phase - start at docs/README.md
```
