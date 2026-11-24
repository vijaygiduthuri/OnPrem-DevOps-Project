# Phase 11: Headlamp (Kubernetes dashboard) at https://vijaygiduthuri.com/headlamp

**Headlamp** is a web dashboard for the cluster: nodes, pods, logs, deployments, events, all in the browser.

**Versions:** Headlamp chart `0.46.0` (Headlamp `v0.46.0`)

```mermaid
flowchart LR
    you(["🔑 You<br/>browser"]):::person
    traefik["Traefik<br/>your IP only<br/>/headlamp → /headlamp/"]:::edge
    hl["Headlamp<br/>(no admin rights itself)"]:::platform
    tok{{"token of<br/>headlamp-admin"}}:::secret
    api["Kubernetes API"]:::infra

    you --> traefik
    traefik --> hl
    tok -. "pasted at login" .-> hl
    hl -- "requests with<br/>your token" --> api

    classDef person   fill:#FFE0B2,stroke:#E65100,color:#1a1a1a
    classDef github   fill:#C5CAE9,stroke:#283593,color:#1a1a1a
    classDef dns      fill:#FFF59D,stroke:#F9A825,color:#1a1a1a
    classDef infra    fill:#CFD8DC,stroke:#37474F,color:#1a1a1a
    classDef edge     fill:#B2EBF2,stroke:#00838F,color:#1a1a1a
    classDef platform fill:#D1C4E9,stroke:#4527A0,color:#1a1a1a
    classDef secret   fill:#F8BBD0,stroke:#AD1457,color:#1a1a1a
    classDef app      fill:#C8E6C9,stroke:#2E7D32,color:#1a1a1a
```

**Result:** Headlamp at `https://vijaygiduthuri.com/headlamp` (your IP only), logged in as `headlamp-admin`.

You need: [Phase 5](phase-5-cert-manager.md) done (🔒 on the domain) and the admin allowlist from Phase 4.

---

## 1. Install Headlamp

The small Traefik rule first (it sends `/headlamp` to `/headlamp/`; Headlamp itself shows 404 without the slash):

```bash
kubectl apply -f k8s/platform/headlamp/add-slash.yaml
```

Then Headlamp:

```bash
helm repo add headlamp https://kubernetes-sigs.github.io/headlamp/
helm repo update

helm upgrade --install headlamp headlamp/headlamp --version 0.46.0 \
  -n headlamp --create-namespace \
  -f helm/platform/headlamp/values.yaml \
  --wait --timeout 5m

kubectl -n headlamp get pods,ingress
```

Expected: 1 pod `Running`, an ingress for `vijaygiduthuri.com`.

**What our values file does** ([helm/platform/headlamp/values.yaml](../helm/platform/headlamp/values.yaml)):

| Setting | Simple meaning |
|---|---|
| `config.baseURL: /headlamp` | Headlamp lives under `/headlamp` |
| `clusterRoleBinding.create: false` | Headlamp itself gets **no** admin rights; you log in with your own token |
| `ingress` + `traefik-admin-allowlist` | Only your IP gets in |
| `traefik-headlamp-add-slash` | `/headlamp` → `/headlamp/` |

---

## 2. Create a login (token)

A ServiceAccount `headlamp-admin` with full admin rights and a long-lived token ([k8s/platform/headlamp/admin-user.yaml](../k8s/platform/headlamp/admin-user.yaml)):

```bash
kubectl apply -f k8s/platform/headlamp/admin-user.yaml

kubectl -n headlamp get secret headlamp-admin-token -o jsonpath='{.data.token}' | base64 -d; echo
```

Copy the long token it prints (starts with `eyJ`).

> This is a full-admin login: keep the token private. For a read-only login, change `cluster-admin` to `view` in the file.

---

## 3. Log in

Open **https://vijaygiduthuri.com/headlamp** → paste the token into **ID token** → **Authenticate**.

Things to try:

| Where | What you see |
|---|---|
| **Cluster** | Nodes (5), CPU/memory, events |
| **Workloads → Pods**, namespace `mini-status-hub` | The app's pods; click one → **Logs** |
| **Workloads → Deployments** | Scale `stats` to 3 and watch Argo CD put it back to 2 (self-heal: Git says 2) |
| **Network → Ingresses** | All routes on `vijaygiduthuri.com` |
| **Storage → Persistent Volume Claims** | OpenBao, Harbor and Postgres disks |

Only your IP: on your phone with mobile data, the page shows **404**.

---

## Verify (all of Phase 11)

```bash
kubectl -n headlamp get pods                                                       # Running
curl -s -o /dev/null -w '%{http_code} %{redirect_url}\n' https://vijaygiduthuri.com/headlamp
# 302 https://vijaygiduthuri.com/headlamp/
curl -s -o /dev/null -w '%{http_code}\n' https://vijaygiduthuri.com/headlamp/     # 200
```

---

## Useful commands

| Command | What it does |
|---|---|
| `kubectl -n headlamp get pods` | Is Headlamp running? |
| `kubectl -n headlamp logs deploy/headlamp` | Headlamp logs |
| `kubectl -n headlamp get secret headlamp-admin-token -o jsonpath='{.data.token}' \| base64 -d` | Show the login token again |
| `kubectl -n headlamp delete secret headlamp-admin-token && kubectl apply -f k8s/platform/headlamp/admin-user.yaml` | New token (the old one stops working) |

---

## Troubleshooting

| Problem | Check | Usual fix |
|---|---|---|
| `/headlamp` shows 404 | `curl -s https://checkip.amazonaws.com` | Your IP changed: re-apply the allowlist (Phase 4, step 4) |
| `/headlamp` 404 but `/headlamp/` works | `kubectl -n traefik get middleware headlamp-add-slash` | Apply `k8s/platform/headlamp/add-slash.yaml` |
| Blank page | `kubectl -n headlamp get deploy headlamp -o yaml \| grep base-url` | Must be `-base-url=/headlamp` |
| Token rejected | `kubectl -n headlamp get secret headlamp-admin-token` | Copy the whole token (one long line) from step 2 |
| Logged in, but "forbidden" errors | `kubectl get clusterrolebinding headlamp-admin` | Apply `admin-user.yaml` again |

---

**Files:**

| File | What |
|---|---|
| `helm/platform/headlamp/values.yaml` | Headlamp settings (sub-path, ingress, no admin rights for itself) |
| `k8s/platform/headlamp/add-slash.yaml` | `/headlamp` → `/headlamp/` redirect |
| `k8s/platform/headlamp/admin-user.yaml` | Login: ServiceAccount + admin binding + token |

---

🎉 **The core plan is complete.** Everything at a glance:

| URL | What |
|---|---|
| `https://vijaygiduthuri.com/` | Mini Status Hub (deployed by Argo CD) |
| `https://vijaygiduthuri.com/argocd` | Argo CD (admin / admin@123) |
| `https://vijaygiduthuri.com/openbao` | OpenBao (root token) |
| `https://harbor.vijaygiduthuri.com` | Harbor (admin / Admin@12345) |
| `https://vijaygiduthuri.com/headlamp` | Headlamp (ServiceAccount token) |

Ideas for what's next are in the roadmap ([docs/README.md](README.md), phase 12+).
