# Phase 10: Deploy the app with Argo CD (GitOps)

Argo CD reads the app's Helm chart (`helm/app`) from your **private** GitHub repo and deploys it. From now on, every pipeline run (Phase 9) updates the live app by itself.

```mermaid
flowchart LR
    dev(["👩‍💻 git push"]):::person
    gha["GitHub Actions<br/>(Phase 9)"]:::github
    repo[("GitHub repo<br/>helm/app · values.yaml")]:::github
    tok{{"repo Secret<br/>GitHub token"}}:::secret
    argocd["Argo CD<br/>app: mini-status-hub"]:::platform
    harbor["Harbor"]:::platform

    subgraph NS["ns mini-status-hub"]
        fe["frontend"]:::app
        api["api"]:::app
        stats["stats"]:::app
        pg[("postgres")]:::app
    end
    user(["🌐 vijaygiduthuri.com"]):::person

    dev -- "push" --> repo
    repo -- "triggers" --> gha
    gha -- "images" --> harbor
    gha -. "tag commit" .-> repo
    repo -- "checked every ~3 min" --> argocd
    tok -. "credentials" .-> argocd
    argocd -- "sync + self-heal" --> NS
    harbor -. "image pull" .-> NS
    fe --> api --> stats --> pg
    NS --> user

    style NS fill:#2E7D321A,stroke:#2E7D32

    classDef person   fill:#FFE0B2,stroke:#E65100,color:#1a1a1a
    classDef github   fill:#C5CAE9,stroke:#283593,color:#1a1a1a
    classDef dns      fill:#FFF59D,stroke:#F9A825,color:#1a1a1a
    classDef infra    fill:#CFD8DC,stroke:#37474F,color:#1a1a1a
    classDef edge     fill:#B2EBF2,stroke:#00838F,color:#1a1a1a
    classDef platform fill:#D1C4E9,stroke:#4527A0,color:#1a1a1a
    classDef secret   fill:#F8BBD0,stroke:#AD1457,color:#1a1a1a
    classDef app      fill:#C8E6C9,stroke:#2E7D32,color:#1a1a1a
```

**Result:** the app live at **https://vijaygiduthuri.com** (all cards green), deployed and kept up to date by Argo CD.

You need: Phases 6-9 done (Argo CD, OpenBao + External Secrets, Harbor with the pipeline's images, green pipeline).

> All YAML for this phase is written out below and applied with `kubectl apply -f - <<EOF ... EOF`.

---

## 1. Let Ingresses report their address (one-time Traefik change)

Argo CD only marks an Ingress **Healthy** when its status shows an address. Our Traefik has no load balancer, so tell it to publish the domain instead. This is already in [helm/platform/traefik/values.yaml](../helm/platform/traefik/values.yaml) (`ingressEndpoint.hostname`); apply it:

```bash
git pull origin main

helm upgrade --install traefik traefik/traefik --version 42.3.1 -n traefik \
  -f helm/platform/traefik/values.yaml \
  -f helm/platform/traefik/values-https-redirect.yaml

kubectl -n traefik rollout status deploy/traefik
kubectl get ingress -A        # ADDRESS column now shows vijaygiduthuri.com
```

---

## 2. Create a GitHub token (read-only)

GitHub → your avatar → **Settings → Developer settings → Personal access tokens → Fine-grained tokens → Generate new token**:

| Field | Value |
|---|---|
| Token name | `argocd-onprem` |
| Expiration | e.g. 90 days |
| Repository access | **Only select repositories** → `OnPrem-DevOps-Project` |
| Repository permissions | **Contents: Read-only** (Metadata: Read-only is added automatically) |
| Everything else | No access |

**Generate token** → copy it (starts with `github_pat_`). GitHub shows it only once.

---

## 3. Give the token to Argo CD (Kubernetes Secret)

Argo CD finds repo credentials in Secrets labelled `argocd.argoproj.io/secret-type: repository`. The token is read from your keyboard into a variable, so it never lands in a file, the repo, or your shell history:

```bash
read -rsp "GitHub token: " GH_TOKEN; echo

kubectl apply -f - <<EOF
apiVersion: v1
kind: Secret
metadata:
  name: repo-onprem-devops
  namespace: argocd
  labels:
    argocd.argoproj.io/secret-type: repository
stringData:
  type: git
  url: https://github.com/vijaygiduthuri/OnPrem-DevOps-Project.git
  username: vijaygiduthuri
  password: ${GH_TOKEN}
EOF

unset GH_TOKEN
```

Check (CLI logged in from Phase 6):

```bash
argocd repo list
```

Expected: `https://github.com/vijaygiduthuri/OnPrem-DevOps-Project.git ... STATUS Successful`.

> The token is **not** in the Application or the chart. Argo CD matches it automatically by the repo URL.

---

## 4. Create the Argo CD Application

```bash
kubectl apply -f - <<'EOF'
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: mini-status-hub
  namespace: argocd
  finalizers:
    - resources-finalizer.argocd.argoproj.io/background   # deleting the app deletes what it deployed
spec:
  project: default
  source:
    repoURL: https://github.com/vijaygiduthuri/OnPrem-DevOps-Project.git
    targetRevision: main          # branch to follow
    path: helm/app                # the Helm chart
    helm:
      valueFiles:
        - values.yaml             # image tags written by the pipeline
  destination:
    server: https://kubernetes.default.svc
    namespace: mini-status-hub
  syncPolicy:
    automated:
      prune: true                 # remove things that were removed from git
      selfHeal: true              # undo manual changes in the cluster
    syncOptions:
      - CreateNamespace=true
EOF
```

Watch it (about 2-3 minutes):

```bash
kubectl -n argocd get application mini-status-hub -w        # wait for Synced + Healthy, Ctrl-C
kubectl -n mini-status-hub get pods
```

Expected:

```
NAME              SYNC STATUS   HEALTH STATUS
mini-status-hub   Synced        Healthy
```

and 7 pods `Running`: 2 × frontend, 2 × api, 2 × stats, `postgres-0`.

In the Argo CD UI (`https://vijaygiduthuri.com/argocd`) click **mini-status-hub** to see the whole tree.

---

## 5. Open the app

**https://vijaygiduthuri.com**: all cards green. The **Version** on every card is the git SHA built by the pipeline, the **OpenBao** card says `openbao (kubernetes auth)`, and **Pods by node** shows the 7 pods.

```bash
./app/scripts/smoke-test.sh https://vijaygiduthuri.com
# RESULT: all checks passed
```

---

## 6. The GitOps loop: change → live

Change something visible, e.g. the subtitle in `app/frontend/html/index.html`, then:

```bash
git pull origin main                 # always first: the pipeline commits to main
git add app/
git commit -m "Change the subtitle"
git push origin main
```

What happens next, with nothing else to do:

| Time | What |
|---|---|
| 0-4 min | GitHub Actions builds and pushes the images (Actions tab) |
| +10 s | Pipeline commits `ci: deploy images <sha>` |
| +0-3 min | Argo CD notices the new commit and updates the pods one by one |

Check:

```bash
curl -s https://vijaygiduthuri.com/version.json        # "version":"<new sha>"
argocd app get mini-status-hub | grep -E 'Sync Status|Health Status'
```

Refresh the page: new version on every card, same visitor count (the database isn't touched).

> Don't want to wait for Argo CD's 3-minute check? `argocd app sync mini-status-hub` (or **Refresh** in the UI).
> Re-running an **old** pipeline run rebuilds the **old** commit: use **Actions → ci → Run workflow** (or a new push) to build the latest.

---

## 7. Self-heal demo

```bash
kubectl -n mini-status-hub delete deployment frontend
kubectl -n mini-status-hub get deployment frontend -w        # back within seconds, Ctrl-C

kubectl -n mini-status-hub scale deployment stats --replicas=5
sleep 20; kubectl -n mini-status-hub get deployment stats    # back to 2: Git says 2
```

Git is the source of truth: anything changed by hand is put back.

---

## Verify (all of Phase 10)

```bash
argocd repo list                                              # Successful
kubectl -n argocd get application mini-status-hub            # Synced, Healthy
kubectl -n mini-status-hub get pods                           # 7 Running
kubectl -n mini-status-hub get externalsecret                # 2 × SecretSynced
grep 'tag:' helm/app/values.yaml                              # same SHA as...
curl -s https://vijaygiduthuri.com/version.json              # ...the live version
./app/scripts/smoke-test.sh https://vijaygiduthuri.com        # all checks passed
```

---

## Useful commands

| Command | What it does |
|---|---|
| `argocd app get mini-status-hub` | Status of every resource |
| `argocd app sync mini-status-hub` | Sync now |
| `argocd app history mini-status-hub` | Past deployments (git revisions) |
| `argocd app rollback mini-status-hub <ID>` | Go back to an earlier deployment (turn off auto-sync first, or revert the commit in git instead) |
| `argocd app diff mini-status-hub` | Differences between git and the cluster |
| `argocd repo list` | Is the repo connection OK? |
| `kubectl -n mini-status-hub get pods,svc,ingress,hpa` | The app's objects |
| `kubectl -n mini-status-hub logs deploy/stats` | Logs of a component |

The best "rollback" in GitOps: `git revert` the pipeline's tag commit and push. Argo CD deploys the previous version.

---

## Troubleshooting

| Problem | Check | Usual fix |
|---|---|---|
| `argocd repo list` not `Successful` | `argocd repo get https://github.com/vijaygiduthuri/OnPrem-DevOps-Project.git` | Token wrong/expired or missing **Contents: Read-only**: create a new token, run step 3 again |
| App stuck **Progressing**, everything else Healthy | `argocd app get mini-status-hub` → the Ingress is Progressing | Step 1 not applied: Ingress has no address |
| Pods `ImagePullBackOff` | `kubectl -n mini-status-hub describe pod <pod>` | Tag not in Harbor (pipeline failed?), or `harbor-pull` secret missing: `kubectl -n mini-status-hub get externalsecret` |
| ExternalSecret `SecretSyncedError` | `kubectl -n mini-status-hub describe externalsecret <name>` | OpenBao sealed (unseal, Phase 7), or `secret/mini-status-hub/harbor-pull` / `postgres` missing (Phases 7-8) |
| OpenBao card red | `kubectl -n mini-status-hub logs deploy/stats` | OpenBao sealed, or role `stats` missing (Phase 7) |
| App doesn't update after a pipeline run | `git log -1 origin/main` | No new `ci: deploy images` commit = nothing to deploy (re-run of an old run). Otherwise wait 3 min or `argocd app sync` |
| Namespace `mini-status-hub` already exists | `kubectl get ns mini-status-hub` | Left from the optional Phase 3 app: `kubectl delete namespace mini-status-hub`, then step 4 again |
| Token expired | — | New token, then run step 3 again (it replaces the Secret) |

---

## Start over

```bash
kubectl -n argocd delete application mini-status-hub      # deletes the app's objects (finalizer)
kubectl -n mini-status-hub delete pvc --all               # the database disk
kubectl delete namespace mini-status-hub
kubectl -n argocd delete secret repo-onprem-devops        # the repo connection (token)
```

---

**Next:** [Phase 11](phase-11-headlamp.md), Headlamp (Kubernetes dashboard) at `https://vijaygiduthuri.com/headlamp`.
