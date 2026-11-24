# Phase 5: HTTPS with cert-manager and Let's Encrypt

Get a free, trusted certificate for your domain, so the site opens with 🔒 **https://**.

**Versions:** cert-manager `v1.21.3` · Let's Encrypt · Traefik chart `42.3.1`

```mermaid
sequenceDiagram
    autonumber
    box rgba(0,131,143,0.15) Your cluster
        participant CM as cert-manager
        participant T as Traefik
    end
    box rgba(249,168,37,0.15) Internet
        participant LE as Let's Encrypt
        actor B as Browser
    end

    CM->>LE: please issue a certificate for vijaygiduthuri.com
    LE->>T: fetch /.well-known/acme-challenge/token (port 80)
    T-->>LE: answer from cert-manager's temporary pod
    LE->>CM: certificate (valid 90 days)
    CM->>T: saved as Secret domain-tls = Traefik's default certificate
    B->>T: vijaygiduthuri.com over HTTPS
    T-->>B: 🔒 trusted certificate
    Note over CM,LE: renewed automatically 30 days before it expires
```

**How Let's Encrypt checks you own the domain (HTTP-01):** it downloads a temporary file from your domain over port 80. No Cloudflare API token needed.

**Result:** `https://vijaygiduthuri.com` with a valid certificate, renewed automatically, and `http://` redirects to `https://`.

You need: [Phase 4](phase-4-traefik-dns.md) done (Traefik answering on `http://vijaygiduthuri.com`).

Domain used in this guide and in the files: **vijaygiduthuri.com**. Check Traefik answers:

```bash
curl -s -o /dev/null -w '%{http_code}\n' http://vijaygiduthuri.com/      # 404 = Traefik answering (good)
```

---

## 1. Install cert-manager

```bash
helm repo add jetstack https://charts.jetstack.io
helm repo update

helm upgrade --install cert-manager jetstack/cert-manager --version v1.21.3 \
  -n cert-manager --create-namespace \
  -f helm/platform/cert-manager/values.yaml \
  --wait

kubectl -n cert-manager get pods
```

Expected: 3 pods `Running` (`cert-manager`, `cert-manager-cainjector`, `cert-manager-webhook`).

---

## 2. Create the Let's Encrypt issuers

Two "issuers" = two Let's Encrypt servers:

| Issuer | Use |
|---|---|
| `letsencrypt-staging` | **Test** certificates (browser shows a warning), generous limits |
| `letsencrypt-prod` | **Real** certificates, strict limits (5 per week for the same name) |

```bash
kubectl apply -f k8s/platform/cert-manager/cluster-issuers.yaml
kubectl get clusterissuer
```

Expected (after a few seconds):

```
NAME                  READY
letsencrypt-prod      True
letsencrypt-staging   True
```

---

## 3. Test with a staging certificate

Always test with staging first, so a mistake doesn't hit the real limits.

```bash
kubectl apply -f k8s/platform/cert-manager/certificate-staging.yaml
kubectl -n traefik wait --for=condition=Ready certificate/domain-staging --timeout=180s
```

Expected: `certificate.cert-manager.io/domain-staging condition met` (about 30-60 seconds).

Check it came from staging:

```bash
kubectl -n traefik get secret domain-staging-tls -o jsonpath='{.data.tls\.crt}' | base64 -d | openssl x509 -noout -issuer
# issuer=... (STAGING) ...
```

✅ The challenge works. Remove the test certificate:

```bash
kubectl -n traefik delete certificate domain-staging
kubectl -n traefik delete secret domain-staging-tls
```

> Stuck? See [Troubleshooting](#troubleshooting) before trying production.

---

## 4. Get the real certificate

```bash
kubectl apply -f k8s/platform/cert-manager/certificate.yaml
kubectl -n traefik wait --for=condition=Ready certificate/domain --timeout=180s
kubectl -n traefik get certificate
```

Expected:

```
NAME     READY   SECRET       AGE
domain   True    domain-tls   1m
```

---

## 5. Use it in Traefik

Make it Traefik's default certificate, so every https:// route on your domain uses it:

```bash
kubectl apply -f k8s/platform/traefik/tlsstore-default.yaml
```

Check (wait ~10 seconds):

```bash
echo | openssl s_client -connect vijaygiduthuri.com:443 -servername vijaygiduthuri.com 2>/dev/null | openssl x509 -noout -subject -issuer -dates
```

Expected:

```
subject=CN=vijaygiduthuri.com
issuer=C=US, O=Let's Encrypt, CN=...
notBefore=...
notAfter=...              (about 90 days from today; renewed automatically 30 days before)
```

Open **https://vijaygiduthuri.com** in your browser: 🔒, no warning. (The page shows 404 until an app is deployed; that's fine.)

---

## 6. Redirect http:// to https://

Upgrade Traefik with the extra values file:

```bash
helm upgrade --install traefik traefik/traefik --version 42.3.1 -n traefik \
  -f helm/platform/traefik/values.yaml \
  -f helm/platform/traefik/values-https-redirect.yaml

kubectl -n traefik rollout status deploy/traefik
```

Check:

```bash
curl -s -o /dev/null -w '%{http_code} -> %{redirect_url}\n' http://vijaygiduthuri.com/
# 301 -> https://vijaygiduthuri.com/
```

> From now on, **always use both `-f` files** when you upgrade Traefik, or the redirect is removed.

Renewals still work with the redirect: Let's Encrypt follows it for the challenge.

---

## Verify (all of Phase 5)

```bash
kubectl -n cert-manager get pods                       # 3 Running
kubectl get clusterissuer                              # both True
kubectl -n traefik get certificate                     # domain   True
curl -sI https://vijaygiduthuri.com/ | head -1                    # HTTP/2 404  (valid TLS, no app yet)
curl -s -o /dev/null -w '%{http_code}\n' http://vijaygiduthuri.com/   # 301
```

If you deployed the optional app (Phase 3 step 9 + Phase 4 step 6):

```bash
SKIP_OPENBAO=1 ./app/scripts/smoke-test.sh https://vijaygiduthuri.com
```

---

## Useful commands

| Command | What it does |
|---|---|
| `kubectl get certificate -A` | All certificates and whether they're Ready |
| `kubectl -n traefik describe certificate domain` | Status, expiry, renewal time, errors |
| `kubectl get certificaterequest,order,challenge -A` | The steps of an issuance in progress |
| `kubectl describe challenge -A` | Why a challenge is failing |
| `kubectl -n cert-manager logs deploy/cert-manager -f` | cert-manager logs |
| `kubectl get clusterissuer` | Issuers ready? |
| `kubectl -n traefik delete secret domain-tls` | Force a new certificate (cert-manager re-issues it) |
| `echo \| openssl s_client -connect vijaygiduthuri.com:443 -servername vijaygiduthuri.com 2>/dev/null \| openssl x509 -noout -issuer -dates` | Which certificate the site serves |

---

## Troubleshooting

| Problem | Check | Usual fix |
|---|---|---|
| Certificate stays `False` | `kubectl describe challenge -A` | Read the `Reason` line, then below |
| Challenge: `connection refused` / `timeout` | `curl http://vijaygiduthuri.com/.well-known/acme-challenge/x` from your laptop | Port 80 not reachable: check Traefik pod is Running on worker-1, security group allows 80 from `0.0.0.0/0` |
| Challenge: wrong IP / `NXDOMAIN` | `dig +short vijaygiduthuri.com @8.8.8.8` | DNS must point to `<WORKER1_EIP>`, **DNS only** (grey cloud) |
| Challenge: `403` / `404` | `kubectl -n traefik get ingress` (a `cm-acme-http-solver-...` ingress must exist while pending) | Ingress class must be `traefik`; re-apply `cluster-issuers.yaml` |
| `too many certificates already issued` | — | Let's Encrypt limit (5 per week per name): wait, and test with staging |
| Browser still shows "TRAEFIK DEFAULT CERT" | `kubectl -n traefik get tlsstore default` | Apply `tlsstore-default.yaml`; secret `domain-tls` must exist in `traefik` |
| `http://` no longer redirects | `helm -n traefik get values traefik` | Upgrade again with **both** `-f` files (Step 6) |
| Issuer not `True` | `kubectl describe clusterissuer letsencrypt-prod` | Nodes need outbound internet to reach Let's Encrypt |

---

**Files:**

| File | What |
|---|---|
| `helm/platform/cert-manager/values.yaml` | cert-manager settings (installs its CRDs) |
| `k8s/platform/cert-manager/cluster-issuers.yaml` | Let's Encrypt staging + production, HTTP-01 via Traefik |
| `k8s/platform/cert-manager/certificate-staging.yaml` | Test certificate |
| `k8s/platform/cert-manager/certificate.yaml` | Real certificate for `vijaygiduthuri.com` |
| `k8s/platform/traefik/tlsstore-default.yaml` | Traefik's default certificate = the real one |
| `helm/platform/traefik/values-https-redirect.yaml` | http → https redirect |

---

**Next:** [Phase 6](phase-6-argocd.md), Argo CD at `https://vijaygiduthuri.com/argocd`.
