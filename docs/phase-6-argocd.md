# Phase 6: Argo CD (GitOps) at https://vijaygiduthuri.com/argocd

Install **Argo CD**: it watches a Git repo and keeps the cluster the same as what's in Git.

**Versions:** Argo CD chart `10.15.0` (Argo CD `v3.6.1`) · CLI `v3.6.1`

```mermaid
flowchart LR
    you(["👩‍💻 You<br/>browser · argocd CLI"]):::person
    traefik["Traefik<br/>/argocd · your IP only"]:::edge
    argocd["Argo CD<br/>admin / admin@123"]:::platform
    git[("Git repo<br/>demo: podinfo (public)")]:::github

    subgraph K8S["Cluster"]
        demo["podinfo-demo<br/>pods · service · HPA"]:::app
    end

    you --> traefik
    traefik --> argocd
    git -- "reads" --> argocd
    argocd -- "deploys<br/>+ self-heals" --> demo

    style K8S fill:#43A0471A,stroke:#43A047

    classDef person   fill:#FFE0B2,stroke:#E65100,color:#1a1a1a
    classDef github   fill:#C5CAE9,stroke:#283593,color:#1a1a1a
    classDef dns      fill:#FFF59D,stroke:#F9A825,color:#1a1a1a
    classDef infra    fill:#CFD8DC,stroke:#37474F,color:#1a1a1a
    classDef edge     fill:#B2EBF2,stroke:#00838F,color:#1a1a1a
    classDef platform fill:#D1C4E9,stroke:#4527A0,color:#1a1a1a
    classDef secret   fill:#F8BBD0,stroke:#AD1457,color:#1a1a1a
    classDef app      fill:#C8E6C9,stroke:#2E7D32,color:#1a1a1a
```

**Result:** Argo CD UI at `https://vijaygiduthuri.com/argocd` (only from your IP), login **admin / admin@123**, CLI logged in, and a demo app deployed from Git.

You need: [Phase 5](phase-5-cert-manager.md) done (🔒 on `https://vijaygiduthuri.com`).

> No GitHub key or token is needed in this phase. The demo uses a **public** repo. Your private repo is connected in Phase 10.

---

## 1. Install Argo CD

```bash
helm repo add argo https://argoproj.github.io/argo-helm
helm repo update

helm upgrade --install argocd argo/argo-cd --version 10.15.0 \
  -n argocd --create-namespace \
  -f helm/platform/argocd/values.yaml \
  --wait --timeout 10m

kubectl -n argocd get pods
kubectl -n argocd get ingress
```

Expected (about 2 minutes): 5 pods `Running` (+ 1 `Completed` setup job), and an ingress for `vijaygiduthuri.com` path `/argocd`.

> If helm fails with `context deadline exceeded` while downloading the chart, just run the same command again (GitHub download hiccup).

**What our values file does** ([helm/platform/argocd/values.yaml](../helm/platform/argocd/values.yaml)):

| Setting | Simple meaning |
|---|---|
| `server.insecure: true` | Argo CD speaks plain HTTP inside the cluster; Traefik does HTTPS |
| `server.rootpath` / `server.basehref: /argocd` | Argo CD lives under `/argocd` instead of `/` |
| `url: https://vijaygiduthuri.com/argocd` | Its public address |
| `argocdServerAdminPassword` | Fixed login **admin / admin@123** (stored as a bcrypt hash, not the password) |
| `ingress` + `traefik-admin-allowlist` | Route `/argocd` through Traefik, only your IP gets in |
| `dex` / `notifications: false` | Login provider and notifications are not needed: saves memory |

---

## 2. Open the UI and log in

Open **https://vijaygiduthuri.com/argocd** and log in:

| Username | Password |
|---|---|
| `admin` | `admin@123` |

> The password is set in the values file, so there is no random first password to look up. It's a simple password, which is OK only because `/argocd` opens from **your IP only**.

Check only you can open it: on your phone **with Wi-Fi off** (mobile data), the same URL shows **404**.

---

## 3. Install the argocd CLI (laptop)

```bash
curl -sSL -o argocd https://github.com/argoproj/argo-cd/releases/download/v3.6.1/argocd-linux-amd64
sudo install -m 0755 argocd /usr/local/bin/argocd && rm argocd
argocd version --client --short          # argocd: v3.6.1
```

Log in (the extra flags are needed because Argo CD is behind Traefik under `/argocd`):

```bash
argocd login vijaygiduthuri.com --grpc-web --grpc-web-root-path /argocd --username admin --password 'admin@123'

argocd version --short                   # argocd-server: v3.6.1
```

---

## 4. Demo: deploy an app from Git

An Argo CD **Application** = "take this folder from this Git repo and keep it running in this namespace". The demo deploys **podinfo**, a small public example app ([k8s/platform/argocd/demo-podinfo.yaml](../k8s/platform/argocd/demo-podinfo.yaml)):

```bash
kubectl apply -f k8s/platform/argocd/demo-podinfo.yaml
kubectl -n argocd get application podinfo-demo -w       # wait for Synced + Healthy (about 1 minute), Ctrl-C
```

Expected:

```
NAME           SYNC STATUS   HEALTH STATUS
podinfo-demo   Synced        Healthy
```

```bash
kubectl -n podinfo-demo get pods          # 2 podinfo pods Running
argocd app get podinfo-demo               # Repo, Target 6.17.0, Synced, Healthy
```

In the UI, click **podinfo-demo** to see the tree: Deployment → ReplicaSet → Pods, Service, HPA.

**Self-heal demo:** delete the app by hand and watch Argo CD bring it back:

```bash
kubectl -n podinfo-demo delete deployment podinfo
kubectl -n podinfo-demo get deployment podinfo -w        # back within a few seconds, Ctrl-C
```

**Clean up the demo:**

```bash
kubectl -n argocd delete application podinfo-demo        # also deletes what it deployed
kubectl delete namespace podinfo-demo
```

---

## Verify (all of Phase 6)

```bash
kubectl -n argocd get pods                                                     # all Running
curl -s https://vijaygiduthuri.com/argocd/api/version                          # {"Version":"v3.6.1"}
argocd cluster list                                                            # in-cluster
curl -s -o /dev/null -w '%{http_code}\n' http://vijaygiduthuri.com/argocd/     # 301 (to https)
```

---

## Useful commands

| Command | What it does |
|---|---|
| `argocd app list` | All applications |
| `argocd app get <app>` | Status of one app |
| `argocd app sync <app>` | Sync now (don't wait for the next check) |
| `argocd app diff <app>` | What differs between Git and the cluster |
| `argocd app history <app>` | Past syncs |
| `argocd app delete <app>` | Delete an app (and what it deployed) |
| `kubectl -n argocd get applications` | Apps, from kubectl |
| `argocd repo list` | Connected Git repos (Phase 10) |
| `kubectl -n argocd logs deploy/argocd-server` | Argo CD server logs |
| `kubectl -n argocd logs statefulset/argocd-application-controller` | Sync engine logs |

---

## Troubleshooting

| Problem | Check | Usual fix |
|---|---|---|
| `https://vijaygiduthuri.com/argocd` shows **404** | `curl -s https://checkip.amazonaws.com` | Your IP changed: re-apply the allowlist ([Phase 4, step 4](phase-4-traefik-dns.md#4-admin-allowlist-only-your-ip)) |
| Blank page / UI doesn't load | `kubectl -n argocd get cm argocd-cmd-params-cm -o yaml` | `server.rootpath` and `server.basehref` must both be `/argocd`; then `kubectl -n argocd rollout restart deploy/argocd-server` |
| `argocd login` fails / hangs | — | Use both `--grpc-web --grpc-web-root-path /argocd` |
| `Invalid username or password` | — | Use `admin` / `admin@123` (it's set in `helm/platform/argocd/values.yaml`) |
| Want a different password | — | `argocd account bcrypt --password '<new>'`, put the output in `argocdServerAdminPassword` in the values file, run the Step 1 helm command again |
| App stuck `OutOfSync` / `Missing` | `argocd app get <app>` | Read the message; `argocd app sync <app>` |
| App `Progressing` for long | `kubectl -n <namespace> get pods` | Pods not starting: `kubectl describe pod ...` |

---

**Files:**

| File | What |
|---|---|
| `helm/platform/argocd/values.yaml` | Argo CD settings (sub-path, ingress, allowlist, admin password) |
| `k8s/platform/argocd/demo-podinfo.yaml` | Demo Application (public repo) |

---

**Next:** [Phase 7](phase-7-openbao.md), OpenBao (secrets) at `https://vijaygiduthuri.com/openbao`.
