# Phase 4: Traefik ingress and your domain (Cloudflare DNS)

Point your domain at the cluster and install **Traefik**, the "front door" that sends each web request to the right app.

**Versions:** Traefik chart `42.3.1` (Traefik `v3.7.17`) · Helm `v4.3.1`

```mermaid
flowchart LR
    user(["🌐 Browser"]):::person
    cf["Cloudflare DNS<br/>vijaygiduthuri.com<br/>*.vijaygiduthuri.com"]:::dns

    subgraph W1["rke2-worker-1 (Elastic IP)"]
        traefik["Traefik<br/>hostPort 80 / 443"]:::edge
    end

    allow{{"admin allowlist<br/>your IP only"}}:::secret
    app["Mini Status Hub<br/>/"]:::app
    admin["Admin UIs (later phases)<br/>/argocd · /openbao · /headlamp"]:::platform

    user -- "vijaygiduthuri.com" --> cf
    cf -- "A records<br/>WORKER1_EIP" --> traefik
    traefik -- "/" --> app
    traefik --> allow
    allow --> admin

    style W1 fill:#00838F1A,stroke:#00838F

    classDef person   fill:#FFE0B2,stroke:#E65100,color:#1a1a1a
    classDef github   fill:#C5CAE9,stroke:#283593,color:#1a1a1a
    classDef dns      fill:#FFF59D,stroke:#F9A825,color:#1a1a1a
    classDef infra    fill:#CFD8DC,stroke:#37474F,color:#1a1a1a
    classDef edge     fill:#B2EBF2,stroke:#00838F,color:#1a1a1a
    classDef platform fill:#D1C4E9,stroke:#4527A0,color:#1a1a1a
    classDef secret   fill:#F8BBD0,stroke:#AD1457,color:#1a1a1a
    classDef app      fill:#C8E6C9,stroke:#2E7D32,color:#1a1a1a
```

**Result:** the app opens at `http://<domain>/`.

You need: the cluster from [Phase 3](phase-3-rke2-cluster.md), a domain in Cloudflare, and `<WORKER1_EIP>`:

```bash
cd terraform-aws/environments/dev && terraform output -raw worker1_eip && cd -
```

In the commands below, replace `<domain>` with your domain (for example `example.com`).

---

## 1. Cloudflare DNS records

In the Cloudflare dashboard: **your domain → DNS → Records → Add record**. Add two records:

| Type | Name | IPv4 address | Proxy status | TTL |
|---|---|---|---|---|
| A | `@` | `<WORKER1_EIP>` | **DNS only** (grey cloud) | Auto |
| A | `*` | `<WORKER1_EIP>` | **DNS only** (grey cloud) | Auto |

- `@` = the domain itself (`<domain>`).
- `*` = any subdomain (`harbor.<domain>`, ...), used from Phase 8.
- **DNS only**, not Proxied: the orange proxy limits uploads to 100 MB (breaks pushing images to Harbor) and hides your real IP from the allowlist.

Check (takes 1-5 minutes):

```bash
dig +short <domain>             # <WORKER1_EIP>
dig +short test.<domain>        # <WORKER1_EIP>
```

---

## 2. Install Helm (laptop)

```bash
curl -fsSL https://raw.githubusercontent.com/helm/helm/main/scripts/get-helm-4 | DESIRED_VERSION=v4.3.1 bash
helm version --short           # v4.3.1
```

---

## 3. Install Traefik

```bash
helm repo add traefik https://traefik.github.io/charts
helm repo update

helm upgrade --install traefik traefik/traefik --version 42.3.1 \
  -n traefik --create-namespace \
  -f helm/platform/traefik/values.yaml

kubectl -n traefik rollout status deploy/traefik      # wait for "successfully rolled out"
kubectl -n traefik get pods -o wide                   # NODE = rke2-worker-1
```

> Use `rollout status` to wait. `helm --wait` returns too early with this setup.

**What our values file does** ([helm/platform/traefik/values.yaml](../helm/platform/traefik/values.yaml)):

| Setting | Simple meaning |
|---|---|
| `nodeSelector: ingress-ready: "true"` | Run on worker-1 (the node with the Elastic IP, labelled in Phase 3) |
| `hostPort: 80 / 443` | Listen directly on the node's ports 80 and 443 |
| `service.spec.type: ClusterIP` | No cloud load balancer needed |
| `maxSurge: 0` | On upgrade, stop the old pod first (two pods can't share port 80) |
| `isDefaultClass: true` | Every Ingress uses Traefik |
| `allowCrossNamespace: true` | Apps in any namespace can use the shared allowlist |
| `accessLog.enabled: true` | Log every request (shows the visitor's IP) |

Check Traefik answers:

```bash
curl -s -o /dev/null -w '%{http_code}\n' http://<domain>/      # 404 = Traefik is answering (no routes yet)
```

---

## 4. Admin allowlist (only your IP)

A shared rule that admin pages (Argo CD, OpenBao, Headlamp) will use: only your IP gets in, everyone else sees 404.

```bash
MY_IP=$(curl -s https://checkip.amazonaws.com)
sed "s#<MY_IP>#$MY_IP#" k8s/platform/traefik/admin-allowlist.yaml | kubectl apply -f -
kubectl -n traefik get middleware admin-allowlist
```

> Your IP changes? Run the two commands again.

---

## 5. Test routing with a test app

```bash
kubectl apply -f k8s/platform/traefik/whoami-test.yaml
kubectl -n whoami rollout status deploy/whoami
```

```bash
curl -s -o /dev/null -w '%{http_code}\n' http://<domain>/whoami          # 200 (public)
curl -s -o /dev/null -w '%{http_code}\n' http://<domain>/whoami-admin    # 200 (your IP is allowed)
curl -s http://<domain>/whoami | grep X-Real-Ip                          # your public IP
```

Prove the allowlist blocks others: open `http://<domain>/whoami-admin` on your phone **with Wi-Fi off** (mobile data) → **404**. Or temporarily allow a fake IP:

```bash
sed "s#<MY_IP>#203.0.113.7#" k8s/platform/traefik/admin-allowlist.yaml | kubectl apply -f -
curl -s -o /dev/null -w '%{http_code}\n' http://<domain>/whoami-admin    # 404
sed "s#<MY_IP>#$MY_IP#" k8s/platform/traefik/admin-allowlist.yaml | kubectl apply -f -   # put your IP back
```

Remove the test app:

```bash
kubectl delete -f k8s/platform/traefik/whoami-test.yaml
```

---

## 6. The app on your domain (**OPTIONAL**)

> Only if you deployed the app in Phase 3, step 9. Otherwise skip this step; Phase 10 puts the app on your domain with Helm and Argo CD.

```bash
kubectl apply -f k8s/app-manifests/50-ingress.yaml
kubectl -n mini-status-hub get ingress

SKIP_OPENBAO=1 ./app/scripts/smoke-test.sh http://<domain>
```

Expected: `RESULT: all checks passed`. Open **http://\<domain\>/** in your browser.

> `https://<domain>` shows a certificate warning for now (Traefik's temporary self-signed certificate). [Phase 5](phase-5-cert-manager.md) adds a real one.

---

## 7. Traefik dashboard (optional)

The dashboard is not exposed to the internet. Open it through a tunnel:

```bash
kubectl -n traefik port-forward deploy/traefik 8080:8080
```

Browse to **http://localhost:8080/dashboard/** (the trailing `/` matters). Ctrl-C to close.

---

## Useful commands

| Command | What it does |
|---|---|
| `helm list -A` | Installed Helm releases |
| `helm -n traefik get values traefik` | Values in use |
| `helm upgrade --install traefik traefik/traefik --version 42.3.1 -n traefik -f helm/platform/traefik/values.yaml` | Apply changes to the values file (after Phase 5, add `-f helm/platform/traefik/values-https-redirect.yaml`) |
| `helm -n traefik history traefik` | Release history |
| `helm -n traefik rollback traefik <REVISION>` | Go back to an earlier version |
| `helm uninstall traefik -n traefik` | Remove Traefik |
| `kubectl -n traefik logs deploy/traefik -f` | Live access log (every request, with client IP) |
| `kubectl get ingress -A` | All web routes |
| `kubectl -n traefik get middleware` | Shared rules (allowlist) |
| `dig +short <domain>` | What IP the domain points to |

---

## Troubleshooting

| Problem | Check | Usual fix |
|---|---|---|
| `dig` shows nothing / wrong IP | Cloudflare DNS records | Fix the A records; wait a few minutes |
| `dig` shows Cloudflare IPs (104.x / 172.6x) | Proxy status | Switch the records to **DNS only** (grey cloud) |
| Traefik pod `Pending` | `kubectl -n traefik describe pod -l app.kubernetes.io/name=traefik` | worker-1 missing the label: `kubectl label node rke2-worker-1 ingress-ready=true` |
| `curl http://<domain>` times out | `kubectl -n traefik get pods -o wide` | Traefik not on worker-1, or port 80 closed in the security group |
| `/whoami-admin` is 404 from your own IP | `curl -s https://checkip.amazonaws.com` | Your IP changed: re-apply the allowlist (Step 4) |
| App returns 404 | `kubectl -n mini-status-hub get ingress` | `50-ingress.yaml` not applied |
| Helm upgrade hangs | `kubectl -n traefik get pods` | Old pod still holds port 80: wait, or delete the old pod |

---

**Next:** [Phase 5](phase-5-cert-manager.md), HTTPS with cert-manager and Let's Encrypt.
