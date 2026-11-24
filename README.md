# On-Prem DevOps on AWS

An RKE2 Kubernetes cluster on EC2 "on-prem" VMs built with Terraform, a Helm-installed platform (Traefik, cert-manager, Argo CD, OpenBao, Harbor, Headlamp), and a three-tier demo app, **Mini Status Hub**, delivered with GitOps (GitHub Actions → Harbor → Argo CD).

The step-by-step guides are in [docs/](docs/README.md).

## Architecture

```mermaid
flowchart LR
    dev(["👩‍💻 Developer"]):::person
    user(["🌐 Users and admins"]):::person

    subgraph GH["GitHub"]
        repo[("Repo<br/>app/ · helm/app/")]:::github
        gha["GitHub Actions CI<br/>build → push → update tag"]:::github
    end

    subgraph NET["Internet services"]
        cf["Cloudflare DNS<br/>vijaygiduthuri.com<br/>*.vijaygiduthuri.com"]:::dns
        le["Let's Encrypt"]:::dns
        tf["Terraform"]:::infra
    end

    subgraph AWS["AWS · VPC 10.10.0.0/16"]
        subgraph RKE2["RKE2 cluster (5 nodes)"]
            subgraph EDGE["Ingress and TLS"]
                certm["cert-manager"]:::edge
                traefik["Traefik<br/>:80 / :443 · worker-1"]:::edge
            end
            subgraph PLAT["Platform tools (Helm)"]
                argocd["Argo CD<br/>/argocd"]:::platform
                harbor["Harbor<br/>harbor.vijaygiduthuri.com"]:::platform
                headlamp["Headlamp<br/>/headlamp"]:::platform
                bao["OpenBao ×3<br/>/openbao"]:::secret
                eso["External Secrets"]:::secret
            end
            subgraph APP["Mini Status Hub app"]
                fe["frontend<br/>nginx · HPA"]:::app
                api["api<br/>FastAPI · HPA"]:::app
                stats["stats<br/>FastAPI"]:::app
                pg[("PostgreSQL<br/>StatefulSet")]:::app
            end
        end
    end

    %% build and deliver (left to right)
    dev -- "git push" --> repo
    repo -- "triggers" --> gha
    gha -- "push images" --> harbor
    gha -. "commit new tag" .-> repo
    repo -- "chart" --> argocd
    argocd -- "deploys" --> APP
    harbor -. "image pull" .-> APP

    %% traffic
    user -- "vijaygiduthuri.com" --> cf
    cf -- "worker-1 IP" --> traefik
    le -- "HTTP-01 certificates" --> certm
    certm -- "TLS" --> traefik
    traefik -- "/ and /api" --> fe
    traefik -- "admin UIs" --> PLAT

    %% secrets and the app
    bao -- "config<br/>(k8s auth)" --> stats
    bao --> eso
    eso -- "DB password,<br/>pull secret" --> APP
    fe --> api --> stats --> pg

    %% infrastructure
    tf -- "VPC, SG, 5× EC2, IPs" --> AWS

    classDef person   fill:#FFE0B2,stroke:#E65100,color:#1a1a1a
    classDef github   fill:#C5CAE9,stroke:#283593,color:#1a1a1a
    classDef dns      fill:#FFF59D,stroke:#F9A825,color:#1a1a1a
    classDef infra    fill:#CFD8DC,stroke:#37474F,color:#1a1a1a
    classDef edge     fill:#B2EBF2,stroke:#00838F,color:#1a1a1a
    classDef platform fill:#D1C4E9,stroke:#4527A0,color:#1a1a1a
    classDef secret   fill:#F8BBD0,stroke:#AD1457,color:#1a1a1a
    classDef app      fill:#C8E6C9,stroke:#2E7D32,color:#1a1a1a

    style GH   fill:#3949AB1A,stroke:#3949AB
    style NET  fill:#F9A8251A,stroke:#F9A825
    style AWS  fill:#FF99001A,stroke:#FF9900
    style RKE2 fill:#43A0471A,stroke:#43A047
    style EDGE fill:#00838F1A,stroke:#00838F
    style PLAT fill:#5E35B11A,stroke:#5E35B1
    style APP  fill:#2E7D321A,stroke:#2E7D32
```

### GitOps flow: from `git push` to the live app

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
