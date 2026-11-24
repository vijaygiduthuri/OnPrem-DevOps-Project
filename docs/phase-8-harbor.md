# Phase 8: Harbor (container registry) at https://harbor.vijaygiduthuri.com

Run your own **image registry** in the cluster. GitHub Actions will push the app's images here (Phase 9) and the cluster will pull them (Phase 10).

**Versions:** Harbor chart `1.19.4` (Harbor `v2.15.4`)

```mermaid
flowchart LR
    gha["GitHub Actions<br/>robot: ci (push)"]:::github
    nodes["Cluster nodes<br/>robot: pull"]:::app
    you(["🔑 You<br/>admin / Admin@12345"]):::person
    short["vijaygiduthuri.com/harbor"]:::dns

    subgraph HB["harbor.vijaygiduthuri.com"]
        reg["/v2 · /service<br/>registry: PUBLIC (login needed)"]:::platform
        ui["/ UI · /api<br/>YOUR IP ONLY"]:::platform
    end

    gha -- "docker push" --> reg
    nodes -- "image pull" --> reg
    you --> ui
    short -- "redirect" --> ui

    style HB fill:#5E35B11A,stroke:#5E35B1

    classDef person   fill:#FFE0B2,stroke:#E65100,color:#1a1a1a
    classDef github   fill:#C5CAE9,stroke:#283593,color:#1a1a1a
    classDef dns      fill:#FFF59D,stroke:#F9A825,color:#1a1a1a
    classDef infra    fill:#CFD8DC,stroke:#37474F,color:#1a1a1a
    classDef edge     fill:#B2EBF2,stroke:#00838F,color:#1a1a1a
    classDef platform fill:#D1C4E9,stroke:#4527A0,color:#1a1a1a
    classDef secret   fill:#F8BBD0,stroke:#AD1457,color:#1a1a1a
    classDef app      fill:#C8E6C9,stroke:#2E7D32,color:#1a1a1a
```

**Result:** Harbor UI (login **admin / Admin@12345**), a private project `mini-status-hub`, two robot accounts (`ci` = push, `pull` = pull only), and a tested push + pull.

You need: [Phase 7](phase-7-openbao.md) done, DNS `*.vijaygiduthuri.com` → worker-1 (Phase 4), and Docker on your laptop.

> Harbor can't run under a sub-path (`/harbor`), because Docker needs the registry at the root of a hostname. So it gets its own name: `harbor.vijaygiduthuri.com`.

---

## 1. Install Harbor

```bash
helm repo add harbor https://helm.goharbor.io
helm repo update

helm upgrade --install harbor harbor/harbor --version 1.19.4 \
  -n harbor --create-namespace \
  -f helm/platform/harbor/values.yaml \
  --wait --timeout 12m

kubectl -n harbor get pods
```

Expected (3-5 minutes): 7 pods `Running` (`core`, `database`, `jobservice`, `nginx`, `portal`, `redis`, `registry`). A few restarts of `harbor-jobservice` at the start are normal (it waits for the database).

> If helm fails with `context deadline exceeded`, run the same command again (GitHub download hiccup).

**What our values file does** ([helm/platform/harbor/values.yaml](../helm/platform/harbor/values.yaml)):

| Setting | Simple meaning |
|---|---|
| `expose.type: clusterIP` | No Ingress from the chart; we add our own (step 3) to split public and private paths |
| `externalURL` | The address Docker and the UI use: `https://harbor.vijaygiduthuri.com` |
| `harborAdminPassword` | Login **admin / Admin@12345** |
| `persistence` | Disks: images 10 Gi, database 2 Gi, redis 1 Gi, job logs 1 Gi (kept on uninstall) |
| `trivy.enabled: false` | Image scanner off (saves ~1 GB memory) |

---

## 2. Certificate for harbor.vijaygiduthuri.com

Same Let's Encrypt method as Phase 5:

```bash
kubectl apply -f k8s/platform/harbor/certificate.yaml
kubectl -n harbor wait --for=condition=Ready certificate/harbor --timeout=240s
```

Expected (~30 s): `certificate.cert-manager.io/harbor condition met`.

---

## 3. Routes (public registry, private UI)

```bash
kubectl apply -f k8s/platform/harbor/ingress.yaml
```

| Path on `harbor.vijaygiduthuri.com` | Who can reach it |
|---|---|
| `/v2/…`, `/service/…` (the registry) | **Everyone**, but Harbor asks for a login |
| `/` (UI), `/api/…` | **Your IP only** (others get 404) |
| `https://vijaygiduthuri.com/harbor` | Redirects to `https://harbor.vijaygiduthuri.com/` |

Check:

```bash
curl -s -o /dev/null -w '%{http_code}\n' https://harbor.vijaygiduthuri.com/       # 200
curl -s -o /dev/null -w '%{http_code}\n' https://harbor.vijaygiduthuri.com/v2/    # 401 (registry asks for login)
curl -s -o /dev/null -w '%{http_code} -> %{redirect_url}\n' https://vijaygiduthuri.com/harbor
# 302 -> https://harbor.vijaygiduthuri.com/
echo | openssl s_client -connect harbor.vijaygiduthuri.com:443 -servername harbor.vijaygiduthuri.com 2>/dev/null \
  | openssl x509 -noout -subject -issuer
# subject=CN=harbor.vijaygiduthuri.com   issuer=... Let's Encrypt ...
```

---

## 4. Log in to the UI

Open **https://harbor.vijaygiduthuri.com** (or `https://vijaygiduthuri.com/harbor`):

| Username | Password |
|---|---|
| `admin` | `Admin@12345` |

---

## 5. Project and robot accounts

A **project** is a folder for images. **Robot accounts** are logins for machines, with limited rights.

```bash
H=https://harbor.vijaygiduthuri.com
A='admin:Admin@12345'
mkdir -p secrets

# private project
curl -s -o /dev/null -w '%{http_code}\n' -u "$A" -X POST $H/api/v2.0/projects \
  -H 'Content-Type: application/json' \
  -d '{"project_name":"mini-status-hub","metadata":{"public":"false"}}'
# 201

# robot "ci": push + pull (GitHub Actions, Phase 9)
curl -s -u "$A" -X POST $H/api/v2.0/robots -H 'Content-Type: application/json' -d '{
  "name":"ci", "description":"GitHub Actions: push images", "level":"project", "duration":-1,
  "permissions":[{"kind":"project","namespace":"mini-status-hub","access":[
    {"resource":"repository","action":"push"},{"resource":"repository","action":"pull"}]}]
}' > secrets/harbor-robot-ci.json

# robot "pull": pull only (the cluster, Phase 10)
curl -s -u "$A" -X POST $H/api/v2.0/robots -H 'Content-Type: application/json' -d '{
  "name":"pull", "description":"Cluster: pull images", "level":"project", "duration":-1,
  "permissions":[{"kind":"project","namespace":"mini-status-hub","access":[
    {"resource":"repository","action":"pull"}]}]
}' > secrets/harbor-robot-pull.json

chmod 600 secrets/harbor-robot-*.json
jq -r .name secrets/harbor-robot-ci.json secrets/harbor-robot-pull.json
# robot$mini-status-hub+ci
# robot$mini-status-hub+pull
```

> The robot **secrets** are only shown once, at creation. They're saved in `secrets/` (git-ignored). Keep them.

In the UI: **Projects → mini-status-hub → Robot Accounts** shows both.

---

## 6. Test push and pull (laptop)

Push a test image with the `ci` robot:

```bash
R=harbor.vijaygiduthuri.com

jq -r .secret secrets/harbor-robot-ci.json | docker login $R -u "$(jq -r .name secrets/harbor-robot-ci.json)" --password-stdin
# Login Succeeded

docker pull busybox:1.37
docker tag busybox:1.37 $R/mini-status-hub/test:1
docker push $R/mini-status-hub/test:1
```

The `pull` robot can pull but **not** push:

```bash
jq -r .secret secrets/harbor-robot-pull.json | docker login $R -u "$(jq -r .name secrets/harbor-robot-pull.json)" --password-stdin
docker push $R/mini-status-hub/test:1        # unauthorized ... action: push   (correct!)
docker rmi $R/mini-status-hub/test:1
docker pull $R/mini-status-hub/test:1        # works
docker logout $R
```

See it in the UI: **Projects → mini-status-hub → Repositories → test**. Then delete the test image:

```bash
curl -s -o /dev/null -w '%{http_code}\n' -u 'admin:Admin@12345' -X DELETE \
  https://harbor.vijaygiduthuri.com/api/v2.0/projects/mini-status-hub/repositories/test
# 200
```

---

## 7. Save the pull robot in OpenBao (for Phase 10)

The cluster will get its "pull" login from OpenBao through External Secrets, so it never has to be typed into a YAML file.

```bash
export BAO_TOKEN=$(jq -r .root_token secrets/openbao-init.json)
bao() { kubectl -n openbao exec -i openbao-0 -- env BAO_TOKEN="$BAO_TOKEN" bao "$@"; }

bao kv put secret/mini-status-hub/harbor-pull \
  username="$(jq -r .name secrets/harbor-robot-pull.json)" \
  password="$(jq -r .secret secrets/harbor-robot-pull.json)"

bao kv get -field=username secret/mini-status-hub/harbor-pull
# robot$mini-status-hub+pull
```

The `ci` robot goes into **GitHub Secrets** in Phase 9.

---

## Verify (all of Phase 8)

```bash
kubectl -n harbor get pods                       # 7 Running
kubectl -n harbor get certificate harbor         # True
kubectl -n harbor get ingress                    # harbor-registry, harbor-ui, harbor-redirect
curl -s -u 'admin:Admin@12345' https://harbor.vijaygiduthuri.com/api/v2.0/systeminfo | jq -r .harbor_version   # v2.15.4-...
PID=$(curl -s -u 'admin:Admin@12345' https://harbor.vijaygiduthuri.com/api/v2.0/projects/mini-status-hub | jq .project_id)
curl -s -u 'admin:Admin@12345' "https://harbor.vijaygiduthuri.com/api/v2.0/robots?q=Level%3Dproject,ProjectID%3D$PID" | jq -r '.[].name'
# robot$mini-status-hub+ci
# robot$mini-status-hub+pull
```

From your phone on mobile data: `https://harbor.vijaygiduthuri.com` shows **404** (UI is your IP only).

---

## Useful commands

| Command | What it does |
|---|---|
| `kubectl -n harbor get pods` | Harbor components |
| `kubectl -n harbor logs deploy/harbor-core` | Core logs (logins, API) |
| `kubectl -n harbor logs deploy/harbor-registry -c registry` | Registry logs (push/pull) |
| `curl -s -u "$A" $H/api/v2.0/projects \| jq -r '.[].name'` | List projects |
| `curl -s -u "$A" $H/api/v2.0/projects/mini-status-hub/repositories \| jq -r '.[].name'` | Images in the project |
| `curl -s -u "$A" "$H/api/v2.0/robots?q=Level%3Dproject,ProjectID%3D$PID" \| jq -r '.[].name'` | Robot accounts of the project (`PID` from the Verify section) |
| `docker login harbor.vijaygiduthuri.com` | Log in Docker |
| `kubectl -n harbor get pvc` | Harbor's disks |

---

## Troubleshooting

| Problem | Check | Usual fix |
|---|---|---|
| UI shows 404 | `curl -s https://checkip.amazonaws.com` | Your IP changed: re-apply the allowlist (Phase 4, step 4) |
| Certificate stays `False` | `kubectl describe challenge -A` | DNS `harbor.vijaygiduthuri.com` must point to worker-1 (`dig +short harbor.vijaygiduthuri.com`) |
| `docker login`: `unauthorized` | `jq -r .name secrets/harbor-robot-ci.json` | Use the robot name **with** `robot$...` and its secret; with `--password-stdin` no quoting problems |
| `docker push`: `unauthorized ... action: push` | — | Logged in as the `pull` robot; log in with `ci` |
| Robot creation returns `409` | — | It already exists. Lost its secret? UI: Robot Accounts → ⋮ → **Refresh secret** |
| Pods `CrashLoopBackOff` after install | `kubectl -n harbor logs deploy/harbor-core` | Usually the database still starting: wait 2-3 minutes |
| `docker push` very slow / stops | — | Large images over a home connection; retry. Cloudflare must be **DNS only** (proxy limits uploads to 100 MB) |
| Uninstall + reinstall keeps old data | `kubectl -n harbor get pvc` | Volumes are kept on uninstall: `kubectl -n harbor delete pvc --all` for a clean start |

---

**Files:**

| File | What |
|---|---|
| `helm/platform/harbor/values.yaml` | Harbor settings (URL, admin password, disks, no Trivy) |
| `k8s/platform/harbor/certificate.yaml` | Certificate for `harbor.vijaygiduthuri.com` |
| `k8s/platform/harbor/ingress.yaml` | Public registry paths, private UI, `/harbor` redirect |
| `secrets/harbor-robot-ci.json`, `secrets/harbor-robot-pull.json` | **Robot logins** (laptop only, git-ignored) |

---

**Next:** [Phase 9](phase-9-ci-github-actions.md), GitHub Actions builds the app images and pushes them to Harbor.
