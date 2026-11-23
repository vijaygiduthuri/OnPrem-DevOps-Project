# Phase 6: Argo CD (GitOps) at https://vijaygiduthuri.com/argocd

Install **Argo CD**: it watches a Git repo and keeps the cluster the same as what's in Git.

**Versions:** Argo CD chart `10.15.0` (Argo CD `v3.6.1`) · CLI `v3.6.1`

```
browser / argocd CLI ──► https://vijaygiduthuri.com/argocd ──► Traefik (your IP only) ──► argocd-server
                                                                                              │
Git repo  ◄──── Argo CD reads ────────────────────────────────────────────────────────────────┘
          ────► deploys into the cluster, and fixes anything changed by hand
```

**Result:** Argo CD UI at `https://vijaygiduthuri.com/argocd` (only from your IP), CLI logged in, and a demo app deployed from Git.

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
| `ingress` + `traefik-admin-allowlist` | Route `/argocd` through Traefik, only your IP gets in |
| `dex` / `notifications: false` | Login provider and notifications are not needed: saves memory |

---

## 2. Open the UI and log in

Get the first admin password:

```bash
kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d; echo
```

Open **https://vijaygiduthuri.com/argocd** → username `admin`, password from above.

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
argocd login vijaygiduthuri.com --grpc-web --grpc-web-root-path /argocd --username admin
# Password: (the one from step 2)

argocd version --short                   # argocd-server: v3.6.1
```

---

## 4. Change the admin password

```bash
argocd account update-password
# current password: the one from step 2
# new password: your own strong password
```

Log in again with the new password, then delete the first-password secret (no longer needed):

```bash
argocd login vijaygiduthuri.com --grpc-web --grpc-web-root-path /argocd --username admin
kubectl -n argocd delete secret argocd-initial-admin-secret
```

---

## 5. Demo: deploy an app from Git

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
| `argocd account update-password` | Change your password |
| `kubectl -n argocd logs deploy/argocd-server` | Argo CD server logs |
| `kubectl -n argocd logs statefulset/argocd-application-controller` | Sync engine logs |

---

## Troubleshooting

| Problem | Check | Usual fix |
|---|---|---|
| `https://vijaygiduthuri.com/argocd` shows **404** | `curl -s https://checkip.amazonaws.com` | Your IP changed: re-apply the allowlist ([Phase 4, step 4](phase-4-traefik-dns.md#4-admin-allowlist-only-your-ip)) |
| Blank page / UI doesn't load | `kubectl -n argocd get cm argocd-cmd-params-cm -o yaml` | `server.rootpath` and `server.basehref` must both be `/argocd`; then `kubectl -n argocd rollout restart deploy/argocd-server` |
| `argocd login` fails / hangs | — | Use both `--grpc-web --grpc-web-root-path /argocd` |
| `argocd-initial-admin-secret` not found | — | Already deleted after changing the password (step 4). Lost the password? `kubectl -n argocd patch secret argocd-secret -p '{"data":{"admin.password":null,"admin.passwordMtime":null}}'` then `kubectl -n argocd rollout restart deploy/argocd-server` and read the new initial secret |
| App stuck `OutOfSync` / `Missing` | `argocd app get <app>` | Read the message; `argocd app sync <app>` |
| App `Progressing` for long | `kubectl -n <namespace> get pods` | Pods not starting: `kubectl describe pod ...` |

---

**Files:**

| File | What |
|---|---|
| `helm/platform/argocd/values.yaml` | Argo CD settings (sub-path, ingress, allowlist) |
| `k8s/platform/argocd/demo-podinfo.yaml` | Demo Application (public repo) |

---

**Next:** Phase 7, OpenBao (secrets) at `https://vijaygiduthuri.com/openbao`.
