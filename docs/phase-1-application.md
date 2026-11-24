# Phase 1: Build and test the application locally

In this phase you build **Mini Status Hub**, the app that later runs on the RKE2 cluster, and test it on your laptop with Docker Compose. Nothing touches AWS yet.

## What you are building

| Service | Tech | Port | Kubernetes kind (phase 4) | Role |
|---|---|---|---|---|
| `frontend` | Nginx (unprivileged) | 8080 | Deployment + HPA | Serves the status page; proxies `/api/` to the api |
| `api` | Python FastAPI | 8000 | Deployment + HPA | Public API: `GET /api/status`, `POST /api/visit` |
| `stats` | Python FastAPI | 8001 | Deployment | Reads config from OpenBao, counts visitors in PostgreSQL, lists pods from the Kubernetes API |
| `postgres` | PostgreSQL 16 | 5432 | **StatefulSet** + PVC | Stores the visitor counter |
| `openbao` | OpenBao 2.6 (dev mode) | 8200 | Helm chart (phase 3) | Holds the secret `secret/mini-status-hub/config` |

```mermaid
flowchart LR
    user(["🌐 Browser<br/>localhost:8080"]):::person

    subgraph DC["Docker Compose · laptop"]
        fe["frontend<br/>nginx :8080"]:::app
        api["api<br/>FastAPI :8000"]:::app
        stats["stats<br/>FastAPI :8001"]:::app
        pg[("PostgreSQL<br/>visitor counter")]:::app
        bao["OpenBao (dev mode)<br/>project config"]:::secret
    end
    k8s["Kubernetes API<br/>(in-cluster only)"]:::infra

    user -- "/" --> fe
    fe -- "/api/*" --> api
    api -- "GET /stats<br/>POST /visit" --> stats
    stats -- "visitors" --> pg
    stats -- "read config<br/>(token / k8s auth)" --> bao
    stats -. "list pods" .-> k8s

    style DC fill:#2496ED1A,stroke:#2496ED

    classDef person   fill:#FFE0B2,stroke:#E65100,color:#1a1a1a
    classDef github   fill:#C5CAE9,stroke:#283593,color:#1a1a1a
    classDef dns      fill:#FFF59D,stroke:#F9A825,color:#1a1a1a
    classDef infra    fill:#CFD8DC,stroke:#37474F,color:#1a1a1a
    classDef edge     fill:#B2EBF2,stroke:#00838F,color:#1a1a1a
    classDef platform fill:#D1C4E9,stroke:#4527A0,color:#1a1a1a
    classDef secret   fill:#F8BBD0,stroke:#AD1457,color:#1a1a1a
    classDef app      fill:#C8E6C9,stroke:#2E7D32,color:#1a1a1a
```

### How the stats service finds its data

Behaviour is set with environment variables, so one image works locally and in the cluster:

| Variable | Local (compose) | Cluster (phase 4) |
|---|---|---|
| `BAO_AUTH` | `token` (dev root token) | `kubernetes` (pod's service account JWT) |
| `BAO_ADDR` | `http://openbao:8200` | `http://openbao.openbao.svc:8200` |
| `BAO_ROLE` | n/a | `stats` |
| `DB_HOST` / `DB_PASSWORD` | `postgres` / from `.env` | headless service / Kubernetes Secret |
| Pod listing | disabled: no service account token | enabled: `GET /api/v1/namespaces/<ns>/pods` |

If OpenBao is unreachable, stats falls back to the `PROJECT_TITLE` env var and the UI shows the OpenBao card in red. The page stays up.

### Endpoints

| URL | Served by | Purpose |
|---|---|---|
| `/` | frontend | Status page (refreshes every 5 s) |
| `/healthz` | frontend | Liveness probe |
| `/version.json` | frontend | Frontend version and pod name |
| `/api/healthz` | api | Health check through the ingress path |
| `/api/status` | api | Aggregated status (api + stats + db + openbao + k8s) |
| `/api/visit` (POST) | api → stats | Increments the visitor counter |
| `/api/docs` | api | Swagger UI |
| `stats:8001/healthz`, `/readyz` | stats | Probes; `/readyz` returns 503 if PostgreSQL is down |

## Folder layout

```
app/
├── docker-compose.yml        # local stack: postgres, openbao (dev), seed job, stats, api, frontend
├── .env.example              # copy to .env (git-ignored)
├── scripts/smoke-test.sh     # reusable in every phase: pass a base URL
├── frontend/
│   ├── Dockerfile
│   ├── nginx/default.conf.template
│   └── html/{index.html,styles.css,app.js}
├── api/{Dockerfile,main.py,requirements.txt}
└── stats/{Dockerfile,main.py,requirements.txt}
```

Image design:
- **api / stats** use a multi-stage build. Stage 1 installs dependencies into a virtualenv; stage 2 copies only the venv and `main.py` onto `python:3.13-slim` and runs as **uid 10001**.
- **frontend** uses `nginxinc/nginx-unprivileged`, which runs as **uid 101** and listens on 8080. There is no build step, so it has a single stage. The nginx image renders `default.conf.template` with `envsubst` at startup, so `API_UPSTREAM` and `APP_VERSION` are set at runtime.
- Every image has a `HEALTHCHECK`. Kubernetes ignores it and uses the chart's probes in phase 4.

## Prerequisites

| Tool | Check |
|---|---|
| Docker Engine 24+ with Compose v2 | `docker --version && docker compose version` |
| curl, jq | `sudo apt install -y curl jq` |

## Step 1: Create the env file

```bash
cd app
cp .env.example .env
```

Edit `.env` and set your own `POSTGRES_PASSWORD` and `BAO_DEV_ROOT_TOKEN`. If port 8080 is already in use on your machine, change `FRONTEND_PORT` (for example `8088`).

`.env` is git-ignored. Compose refuses to start if a password is missing; that's the `:?` in `docker-compose.yml`.

## Step 2: Build and start

```bash
docker compose up -d --build
docker compose ps -a
```

Expected: `postgres`, `openbao`, `stats`, `api` and `frontend` are `Up (healthy)`, and `openbao-seed` is `Exited (0)` (it's a one-shot job).

Start-up order is enforced with `depends_on` conditions: postgres healthy and openbao seeded → stats → api → frontend.

## Step 3: Verify

```bash
./scripts/smoke-test.sh http://localhost:8080      # use your FRONTEND_PORT
```

Expected output:

```
Smoke testing http://localhost:8080
  [PASS] GET / (frontend page)              HTTP 200
  [PASS] GET /api/healthz                   HTTP 200
  [PASS] api -> stats reachable             api=43ce5f3f8432 stats=4a844ef0ef89
  [PASS] stats -> PostgreSQL                visitors=0
  [PASS] stats -> OpenBao secret            source=openbao (token auth)
  [PASS] visitor counter increments         1 -> 2
Kubernetes: {"reason":"not running in Kubernetes"}
RESULT: all checks passed
```

Then open **http://localhost:8080** in a browser. All cards except Kubernetes should be green. Kubernetes stays amber until phase 2.

## Step 4: Demo checks

**The data survives a database restart** (this is why postgres becomes a StatefulSet with a PVC later):
```bash
curl -s localhost:8080/api/status | jq .stats.database.visitors
docker compose restart postgres
curl -s localhost:8080/api/status | jq .stats.database.visitors   # same number
```

**The page degrades instead of crashing:**
```bash
docker compose stop stats
curl -s localhost:8080/api/status | jq '{stats_reachable, error}'  # false + error, still HTTP 200
docker compose start stats
```

**The secret really comes from OpenBao:**
```bash
source .env
docker compose exec -e BAO_TOKEN=$BAO_DEV_ROOT_TOKEN openbao bao kv get secret/mini-status-hub/config
docker compose exec -e BAO_TOKEN=$BAO_DEV_ROOT_TOKEN openbao \
  bao kv put secret/mini-status-hub/config project_title="Hello from OpenBao" environment=local-docker
# The page title changes within 60 s (stats caches the secret for 60 s).
```

**Containers don't run as root:**
```bash
docker compose exec stats id      # uid=10001(app)
docker compose exec frontend id   # uid=101(nginx)
```

**Logs:**
```bash
docker compose logs -f stats api
```

## Step 5: Tear down

```bash
docker compose down        # keep the postgres volume
docker compose down -v     # also delete the visitor data
```

## Troubleshooting

| Symptom | Cause / fix |
|---|---|
| `Bind for 0.0.0.0:8080 failed: port is already allocated` | Set `FRONTEND_PORT=8088` in `.env`, then `docker compose up -d --force-recreate frontend` |
| `set POSTGRES_PASSWORD in app/.env` | You skipped Step 1 |
| OpenBao card is red, source says `openbao unavailable` | `docker compose logs openbao openbao-seed`. The dev server is in-memory, so after `docker compose restart openbao` run `docker compose up openbao-seed` again |
| PostgreSQL card is red after changing the password | The volume keeps the old password: `docker compose down -v` |
| 502 on `/api/*` | The api container is down: `docker compose logs api` |

## What's next

[Phase 2](phase-2-aws-infra-terraform.md) builds the AWS infrastructure with Terraform: a VPC, security groups, five EC2 instances and two Elastic IPs. [Phase 3](phase-3-rke2-cluster.md) then installs a 2-master, 3-worker RKE2 cluster on them and runs these same images. Harbor doesn't exist yet at that point, so the images are exported with `docker save` and imported into each node's containerd.
