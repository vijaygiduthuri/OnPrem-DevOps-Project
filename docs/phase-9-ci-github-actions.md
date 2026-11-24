# Phase 9: CI with GitHub Actions (build → Harbor → update the Helm chart)

Every time you change the app and push to GitHub, **GitHub Actions** builds the 3 images, pushes them to **Harbor**, and writes the new image tag into the app's **Helm chart**. Phase 10 then lets Argo CD deploy it.

```mermaid
flowchart LR
    dev(["👩‍💻 git push<br/>(changes in app/)"]):::person

    subgraph BUILD["CI build (parallel)"]
        b1["frontend"]:::github
        b2["api"]:::github
        b3["stats"]:::github
    end

    hb["Harbor<br/>mini-status-hub/service:SHA"]:::platform
    up["GitHub Actions:<br/>update-tags"]:::github
    repo[("helm/app/values.yaml<br/>tag: SHA")]:::github
    cd["Argo CD<br/>(Phase 10)"]:::platform

    dev --> BUILD
    BUILD -- "push images" --> hb
    hb -- "all 3 pushed" --> up
    up -- "commit" --> repo
    repo -.-> cd

    style BUILD fill:#3949AB1A,stroke:#3949AB

    classDef person   fill:#FFE0B2,stroke:#E65100,color:#1a1a1a
    classDef github   fill:#C5CAE9,stroke:#283593,color:#1a1a1a
    classDef dns      fill:#FFF59D,stroke:#F9A825,color:#1a1a1a
    classDef infra    fill:#CFD8DC,stroke:#37474F,color:#1a1a1a
    classDef edge     fill:#B2EBF2,stroke:#00838F,color:#1a1a1a
    classDef platform fill:#D1C4E9,stroke:#4527A0,color:#1a1a1a
    classDef secret   fill:#F8BBD0,stroke:#AD1457,color:#1a1a1a
    classDef app      fill:#C8E6C9,stroke:#2E7D32,color:#1a1a1a
```

**Result:** a green pipeline in the **Actions** tab, 3 images in Harbor tagged with the commit SHA, and an automatic `ci: deploy images <sha>` commit.

You need: [Phase 8](phase-8-harbor.md) done (Harbor with the `ci` robot, saved in `secrets/harbor-robot-ci.json`).

---

## 1. What's in the repo

**The workflow:** [.github/workflows/ci.yaml](../.github/workflows/ci.yaml)

| Part | What it does |
|---|---|
| `on: push` to `main`, paths `app/**` | Runs only when the app's code changes (also: **Run workflow** button) |
| job `build` (×3) | Builds `app/frontend`, `app/api`, `app/stats` and pushes `…/<service>:<short sha>` |
| job `update-tags` | Writes the short SHA into the three `tag:` lines of `helm/app/values.yaml` and commits it |
| `permissions: contents: write` | Allows the workflow to commit |
| `concurrency` | One run at a time, so two tag commits never collide |

> The tag commit is made by `github-actions[bot]` with GitHub's built-in token. GitHub never starts a new workflow run for such commits, and it only touches `helm/`, so there is no endless loop.

**The Helm chart:** [helm/app/](../helm/app/) (deployed in Phase 10)

| File | What |
|---|---|
| `values.yaml` | Image tags (written by CI), registry, replicas, resources, domain, OpenBao settings |
| `templates/frontend.yaml`, `api.yaml` | Deployment + Service + **HPA** (2-4 pods by CPU) |
| `templates/stats.yaml` | Deployment + Service + ServiceAccount `stats` (logs in to OpenBao) + read access to pods |
| `templates/postgres.yaml` | **StatefulSet** with its own disk + 2 Services |
| `templates/externalsecrets.yaml` | Postgres password and Harbor pull login, copied from **OpenBao** (nothing secret in git) |
| `templates/networkpolicies.yaml` | Only Traefik → frontend/api, frontend → api, api → stats, stats → postgres |
| `templates/ingress.yaml` | `https://vijaygiduthuri.com/` → frontend, `/api` → api |

All app containers run as non-root with a read-only filesystem.

Check the chart on your laptop:

```bash
git pull origin main
helm lint helm/app                          # 1 chart(s) linted, 0 chart(s) failed
helm template msh helm/app | grep 'image:'  # 3 Harbor images (tag "initial" until CI runs) + postgres
```

---

## 2. Add the Harbor robot to GitHub

The workflow logs in to Harbor with the `ci` robot from Phase 8. Print its name and secret:

```bash
jq -r .name   secrets/harbor-robot-ci.json      # robot$mini-status-hub+ci
jq -r .secret secrets/harbor-robot-ci.json      # (the password)
```

In GitHub: **your repo → Settings → Secrets and variables → Actions → New repository secret**. Add two secrets:

| Name | Value |
|---|---|
| `HARBOR_USERNAME` | `robot$mini-status-hub+ci` |
| `HARBOR_PASSWORD` | the secret from the command above |

> Copy them exactly (the `$` and `+` are part of the name). GitHub never shows a secret again; you can only replace it.

---

## 3. Run the pipeline

**Option A: change the app** (the real flow). For example, change the subtitle in `app/frontend/html/index.html`, then:

```bash
git add app/
git commit -m "Change the subtitle"
git push origin main
```

**Option B: run it without a change:** GitHub → **Actions** → **ci** → **Run workflow** → `main` → **Run workflow**.

Watch it in **Actions**: three `build …` jobs run in parallel (2-4 minutes the first time, faster later thanks to the build cache), then `update image tags in helm/app/values.yaml`.

---

## 4. Verify

**GitHub:** the run is green ✅. The repo has a new commit from `github-actions[bot]`: `ci: deploy images <sha>`.

**Your laptop:** get that commit and look at the tags:

```bash
git pull origin main
grep 'tag:' helm/app/values.yaml
#     tag: "3f9c2ab"   (three times, the short SHA of your commit)
```

**Harbor:** the three images with that tag:

```bash
for s in frontend api stats; do
  echo "$s: $(curl -s -u 'admin:Admin@12345' \
    "https://harbor.vijaygiduthuri.com/api/v2.0/projects/mini-status-hub/repositories/$s/artifacts?with_tag=true" \
    | jq -r '[.[].tags[]?.name] | join(", ")')"
done
# frontend: 3f9c2ab
# api: 3f9c2ab
# stats: 3f9c2ab
```

Or in the UI: **Projects → mini-status-hub → Repositories**.

> **Always `git pull` before you push.** The pipeline adds commits to `main`; without pulling first, your next push is rejected (`fetch first`).

---

## Useful commands

| Command | What it does |
|---|---|
| `git pull origin main` | Get the pipeline's tag commit |
| `grep 'tag:' helm/app/values.yaml` | Current image tags |
| `git log --oneline -5` | See `ci: deploy images ...` commits |
| `helm lint helm/app` | Check the chart |
| `helm template msh helm/app` | Show the Kubernetes YAML the chart produces |
| GitHub → Actions → a run → a job | Logs of every step |
| GitHub → Actions → ci → **Run workflow** | Run the pipeline by hand |

---

## Troubleshooting

| Problem | Check | Usual fix |
|---|---|---|
| Pipeline didn't start | — | It only runs when `app/**` or the workflow file changes. Use **Run workflow** |
| `Log in to Harbor` fails: `unauthorized` | Repo → Settings → Secrets | `HARBOR_USERNAME` must be `robot$mini-status-hub+ci` exactly; re-paste `HARBOR_PASSWORD` |
| `Log in to Harbor` times out | `curl -s -o /dev/null -w '%{http_code}\n' https://harbor.vijaygiduthuri.com/v2/` from a non-allowlisted network | Must be **401**. Security group must allow 443 from `0.0.0.0/0`; Cloudflare **DNS only** |
| Push fails: `unauthorized ... action: push` | — | The robot is the `pull` one: use the `ci` robot |
| `update-tags`: `Permission denied` / `403` on push | Repo → Settings → Actions → General → Workflow permissions | Choose **Read and write permissions** (the workflow asks for `contents: write`) |
| `update-tags` fails after 3 tries | Job log | Someone pushed to `main` at the same time: re-run the job |
| Your own `git push` is rejected (`fetch first`) | — | `git pull origin main` (the pipeline committed), then push |

---

**Next:** [Phase 10](phase-10-argocd-deploy-app.md), Argo CD deploys the chart from your private repo, and every new pipeline run updates the live app.
