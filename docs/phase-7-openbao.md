# Phase 7: OpenBao (secrets) + External Secrets

Store passwords and settings in **OpenBao** (a secrets vault), and let **External Secrets** copy them into Kubernetes when apps need them.

**Versions:** OpenBao chart `0.30.6` (OpenBao `v2.7.2`) · External Secrets chart `2.14.0`

```mermaid
flowchart LR
    you(["🔑 You<br/>/openbao · root token"]):::person

    subgraph BAO["OpenBao (Raft)"]
        b0["openbao-0"]:::secret
        b1["openbao-1"]:::secret
        b2["openbao-2"]:::secret
    end

    kv[("secret/mini-status-hub/<br/>config · postgres · harbor-pull")]:::secret
    eso["External Secrets"]:::secret
    ksec["Kubernetes Secret"]:::app
    stats["stats service<br/>(Phase 10)"]:::app

    you --> BAO
    BAO --- kv
    kv -- "k8s auth<br/>role external-secrets" --> eso
    eso --> ksec
    kv -- "k8s auth<br/>role stats" --> stats

    style BAO fill:#AD14571A,stroke:#AD1457

    classDef person   fill:#FFE0B2,stroke:#E65100,color:#1a1a1a
    classDef github   fill:#C5CAE9,stroke:#283593,color:#1a1a1a
    classDef dns      fill:#FFF59D,stroke:#F9A825,color:#1a1a1a
    classDef infra    fill:#CFD8DC,stroke:#37474F,color:#1a1a1a
    classDef edge     fill:#B2EBF2,stroke:#00838F,color:#1a1a1a
    classDef platform fill:#D1C4E9,stroke:#4527A0,color:#1a1a1a
    classDef secret   fill:#F8BBD0,stroke:#AD1457,color:#1a1a1a
    classDef app      fill:#C8E6C9,stroke:#2E7D32,color:#1a1a1a
```

**Result:** OpenBao UI at `https://vijaygiduthuri.com/openbao` (your IP only), the app's secrets stored, and a demo Secret synced into Kubernetes.

You need: [Phase 6](phase-6-argocd.md) done, and `jq` on your laptop (`sudo apt install -y jq`).

**Two words you'll see:**
- **Sealed:** OpenBao starts locked. Nothing can be read until 3 of the 5 **unseal keys** are entered.
- **Root token:** the admin password of OpenBao.

---

## 1. Install OpenBao

```bash
helm repo add openbao https://openbao.github.io/openbao-helm
helm repo update

helm upgrade --install openbao openbao/openbao --version 0.30.6 \
  -n openbao --create-namespace \
  -f helm/platform/openbao/values.yaml

kubectl -n openbao get pods -o wide        # wait until all 3 are Running (0/1 is normal: still sealed)
```

Expected: `openbao-0`, `openbao-1`, `openbao-2`, one on each worker, `0/1 Running`.

> If helm fails with `context deadline exceeded`, run the same command again (GitHub download hiccup).

**What our values file does** ([helm/platform/openbao/values.yaml](../helm/platform/openbao/values.yaml)):

| Setting | Simple meaning |
|---|---|
| `ha.replicas: 3` + `raft` | 3 OpenBao servers sharing the same data; if one dies, another takes over |
| `retry_join` | Pods 1 and 2 join pod 0 automatically |
| `podManagementPolicy: Parallel` | Start all 3 pods at once |
| `dataStorage.size: 2Gi` | A disk per pod (local-path) |
| `tls_disable = 1` | Plain HTTP inside the cluster; Traefik does HTTPS |
| `injector.enabled: false` | Not needed: we use External Secrets |

---

## 2. Initialize (one time only)

This creates the **5 unseal keys** and the **root token**, and saves them in `secrets/openbao-init.json` on your laptop (git-ignored, never pushed):

```bash
mkdir -p secrets
kubectl -n openbao exec openbao-0 -- bao operator init -key-shares=5 -key-threshold=3 -format=json > secrets/openbao-init.json
chmod 600 secrets/openbao-init.json

jq '{keys: (.unseal_keys_b64 | length), threshold: .unseal_threshold}' secrets/openbao-init.json
# { "keys": 5, "threshold": 3 }
```

> ⚠️ **Back up `secrets/openbao-init.json`** (e.g. a password manager). Lose it and the data in OpenBao is gone forever. Never commit it.

---

## 3. Unseal all 3 pods

Enter 3 of the 5 keys on each pod. Pod 0 first, then pods 1 and 2 (they first join pod 0, so they need a few seconds):

```bash
unseal() {
  for k in 0 1 2; do
    kubectl -n openbao exec $1 -- bao operator unseal "$(jq -r ".unseal_keys_b64[$k]" secrets/openbao-init.json)" > /dev/null
  done
}

unseal openbao-0
sleep 10
unseal openbao-1
unseal openbao-2
sleep 15

kubectl -n openbao get pods        # all 3: 1/1 Running
```

> While unsealing pods 1 and 2 it may still print `Sealed true`; they finish unsealing a few seconds later. If a pod is still `0/1` after 30 s, run `unseal openbao-1` (or `-2`) again.

---

## 4. Configure OpenBao

A small helper so `bao` commands run inside the cluster with the root token:

```bash
export BAO_TOKEN=$(jq -r .root_token secrets/openbao-init.json)
bao() { kubectl -n openbao exec -i openbao-0 -- env BAO_TOKEN="$BAO_TOKEN" bao "$@"; }

bao operator raft list-peers
```

Expected: `openbao-0` **leader**, `openbao-1` and `openbao-2` **follower**.

**Turn on the secrets store and add the app's secrets:**

```bash
bao secrets enable -path=secret kv-v2

bao kv put secret/mini-status-hub/config project_title="On-Prem DevOps on AWS" environment="rke2-aws"
bao kv put secret/mini-status-hub/postgres password="$(openssl rand -hex 16)"

bao kv get secret/mini-status-hub/config
```

**Who may read them** (a read-only policy, and logins for Kubernetes pods):

```bash
bao policy write mini-status-hub-read - < k8s/platform/openbao/mini-status-hub-read.hcl

bao auth enable kubernetes
bao write auth/kubernetes/config kubernetes_host="https://kubernetes.default.svc:443"

# the app's stats service (Phase 10)
bao write auth/kubernetes/role/stats \
  bound_service_account_names=stats bound_service_account_namespaces=mini-status-hub \
  policies=mini-status-hub-read ttl=1h

# External Secrets (step 6)
bao write auth/kubernetes/role/external-secrets \
  bound_service_account_names=external-secrets bound_service_account_namespaces=external-secrets \
  policies=mini-status-hub-read ttl=1h

bao list auth/kubernetes/role        # external-secrets, stats
```

| What | Simple meaning |
|---|---|
| `kv-v2` at `secret/` | A key/value store that keeps old versions |
| policy `mini-status-hub-read` | May **only read** `secret/mini-status-hub/*` |
| `auth kubernetes` | Pods log in with their Kubernetes ServiceAccount, no password needed |
| role `stats` / `external-secrets` | Which ServiceAccount gets the read-only policy |

---

## 5. Open the UI

```bash
kubectl apply -f k8s/platform/openbao/ingress.yaml

curl -s https://vijaygiduthuri.com/v1/sys/health | jq '{initialized, sealed, version}'
# { "initialized": true, "sealed": false, "version": "2.7.2" }
```

Open **https://vijaygiduthuri.com/openbao** → it redirects to `/ui/` → Method **Token** → paste the root token:

```bash
jq -r .root_token secrets/openbao-init.json
```

Click **secret/** → **mini-status-hub** → **config** to see the values.

> OpenBao's UI can't move to a sub-path, so it lives at `/ui` (and its API at `/v1`). `/openbao` is a shortcut that redirects there. All three are your IP only.

---

## 6. External Secrets

**Install:**

```bash
helm repo add external-secrets https://charts.external-secrets.io
helm repo update

helm upgrade --install external-secrets external-secrets/external-secrets --version 2.14.0 \
  -n external-secrets --create-namespace \
  -f helm/platform/external-secrets/values.yaml \
  --wait --timeout 10m

kubectl -n external-secrets get pods        # 3 Running
```

**Connect it to OpenBao:**

```bash
kubectl apply -f k8s/platform/external-secrets/cluster-secret-store.yaml
kubectl get clustersecretstore openbao
```

Expected: `STATUS Valid`, `READY True`.

**Demo:** copy `project_title` from OpenBao into a Kubernetes Secret:

```bash
kubectl apply -f k8s/platform/external-secrets/demo-externalsecret.yaml
sleep 15
kubectl -n eso-demo get externalsecret demo-config                         # SecretSynced, True
kubectl -n eso-demo get secret demo-config -o jsonpath='{.data.project_title}' | base64 -d; echo
# On-Prem DevOps on AWS
```

Change it in OpenBao and watch Kubernetes follow (within about a minute):

```bash
bao kv patch secret/mini-status-hub/config project_title="Hello from OpenBao"
sleep 60
kubectl -n eso-demo get secret demo-config -o jsonpath='{.data.project_title}' | base64 -d; echo
# Hello from OpenBao

bao kv patch secret/mini-status-hub/config project_title="On-Prem DevOps on AWS"   # put it back
```

Clean up the demo:

```bash
kubectl delete namespace eso-demo
```

---

## Verify (all of Phase 7)

```bash
kubectl -n openbao get pods                                   # 3 × 1/1 Running
bao operator raft list-peers                                  # 1 leader, 2 followers
curl -s https://vijaygiduthuri.com/v1/sys/health | jq .sealed # false
kubectl -n external-secrets get pods                          # 3 Running
kubectl get clustersecretstore openbao                        # Valid, True
curl -s -o /dev/null -w '%{http_code}\n' https://vijaygiduthuri.com/openbao   # 302 (to /ui/)
```

From your phone on mobile data, `https://vijaygiduthuri.com/openbao` shows **404** (your IP only).

---

## After a restart: unseal again

OpenBao pods come back **sealed** after any restart: a pod crash, `kubectl delete pod`, or **stopping/starting the EC2 instances**. While at least 2 pods are unsealed everything keeps working; a sealed pod shows `0/1`.

```bash
kubectl -n openbao get pods          # which ones are 0/1?

unseal() {
  for k in 0 1 2; do
    kubectl -n openbao exec $1 -- bao operator unseal "$(jq -r ".unseal_keys_b64[$k]" secrets/openbao-init.json)" > /dev/null
  done
}
for p in openbao-0 openbao-1 openbao-2; do unseal $p; sleep 5; done
kubectl -n openbao get pods          # all 1/1
```

(Never run `bao operator init` again: that's only for the very first time.)

---

## Useful commands

| Command | What it does |
|---|---|
| `kubectl -n openbao exec openbao-0 -- bao status` | Sealed? Leader? Version |
| `bao operator raft list-peers` | The 3 servers and who is leader |
| `bao kv get secret/mini-status-hub/config` | Read a secret |
| `bao kv put secret/<path> key=value` | Create/replace a secret |
| `bao kv patch secret/<path> key=value` | Change one field |
| `bao kv metadata get secret/<path>` | Versions of a secret |
| `bao policy read mini-status-hub-read` | Show a policy |
| `bao read auth/kubernetes/role/stats` | Show a role |
| `kubectl get externalsecret -A` | All synced secrets and their status |
| `kubectl get clustersecretstore` | Connection to OpenBao |
| `kubectl -n external-secrets logs deploy/external-secrets` | External Secrets logs |

(`bao` here is the helper function from step 4; set it again in a new terminal.)

---

## Troubleshooting

| Problem | Check | Usual fix |
|---|---|---|
| Pods stay `0/1` | `kubectl -n openbao exec openbao-0 -- bao status` | `Sealed true`: unseal (step 3 / "After a restart") |
| Only `openbao-0` exists | `kubectl -n openbao get sts openbao -o jsonpath='{.spec.podManagementPolicy}'` | Must be `Parallel`: uninstall, `kubectl -n openbao delete pvc --all`, install again |
| `bao operator init` says already initialized | — | Only run it once. Use your saved `secrets/openbao-init.json` |
| `permission denied` in `bao` commands | `echo $BAO_TOKEN` | Set the token and the `bao` helper again (step 4) |
| `/openbao` shows 404 | `curl -s https://checkip.amazonaws.com` | Your IP changed: re-apply the allowlist (Phase 4, step 4) |
| UI login fails | — | Method must be **Token**; paste the `root_token` from `secrets/openbao-init.json` |
| ClusterSecretStore not `Valid` | `kubectl describe clustersecretstore openbao` | OpenBao sealed, or the `external-secrets` role / kubernetes auth missing (step 4) |
| ExternalSecret `SecretSyncedError` | `kubectl -n <ns> describe externalsecret <name>` | Wrong `key`/`property`, or the secret doesn't exist in OpenBao |
| Helm `context deadline exceeded` | — | GitHub download hiccup: run the command again |

---

**Files:**

| File | What |
|---|---|
| `helm/platform/openbao/values.yaml` | OpenBao: 3 pods, Raft, UI |
| `helm/platform/external-secrets/values.yaml` | External Secrets settings |
| `k8s/platform/openbao/ingress.yaml` | `/openbao` → `/ui/`, `/ui` and `/v1` routes (your IP only) |
| `k8s/platform/openbao/mini-status-hub-read.hcl` | Read-only policy for the app's secrets |
| `k8s/platform/external-secrets/cluster-secret-store.yaml` | External Secrets → OpenBao connection |
| `k8s/platform/external-secrets/demo-externalsecret.yaml` | Demo |
| `secrets/openbao-init.json` | **Your unseal keys + root token** (laptop only, git-ignored) |

---

**Next:** [Phase 8](phase-8-harbor.md), Harbor (container registry) at `https://harbor.vijaygiduthuri.com`.
