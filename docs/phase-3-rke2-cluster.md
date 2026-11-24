# Phase 3: RKE2 cluster (2 masters, 3 workers) and the app on it

Install Kubernetes (RKE2) by hand on the 5 VMs from [Phase 2](phase-2-aws-infra-terraform.md), then run the app on it.

**Versions:** RKE2 `v1.36.4+rke2r1` · Ubuntu 24.04 · Canal network plugin

| Node | Private IP | Role |
|---|---|---|
| rke2-master-1 | 10.10.1.11 | control plane + etcd (has Elastic IP: `<MASTER1_EIP>`) |
| rke2-master-2 | 10.10.1.12 | control plane + etcd |
| rke2-worker-1 | 10.10.1.21 | worker (has Elastic IP: `<WORKER1_EIP>`, web traffic enters here later) |
| rke2-worker-2 | 10.10.1.22 | worker |
| rke2-worker-3 | 10.10.1.23 | worker |

```mermaid
flowchart LR
    laptop(["💻 Your laptop<br/>kubectl"]):::person

    subgraph RKE2["RKE2 cluster"]
        subgraph CP["Masters (control plane)"]
            m1["rke2-master-1<br/>10.10.1.11 · API :6443"]:::platform
            m2["rke2-master-2<br/>10.10.1.12"]:::platform
        end
        subgraph WK["Workers (your apps)"]
            w1["rke2-worker-1<br/>10.10.1.21"]:::app
            w2["rke2-worker-2<br/>10.10.1.22"]:::app
            w3["rke2-worker-3<br/>10.10.1.23"]:::app
        end
    end

    laptop -- "API :6443<br/>(master-1 Elastic IP)" --> m1
    m1 <-- "etcd sync" --> m2
    m1 -- "workers join :9345<br/>pods scheduled" --> WK

    style RKE2 fill:#43A0471A,stroke:#43A047
    style CP   fill:#5E35B11A,stroke:#5E35B1
    style WK   fill:#2E7D321A,stroke:#2E7D32

    classDef person   fill:#FFE0B2,stroke:#E65100,color:#1a1a1a
    classDef github   fill:#C5CAE9,stroke:#283593,color:#1a1a1a
    classDef dns      fill:#FFF59D,stroke:#F9A825,color:#1a1a1a
    classDef infra    fill:#CFD8DC,stroke:#37474F,color:#1a1a1a
    classDef edge     fill:#B2EBF2,stroke:#00838F,color:#1a1a1a
    classDef platform fill:#D1C4E9,stroke:#4527A0,color:#1a1a1a
    classDef secret   fill:#F8BBD0,stroke:#AD1457,color:#1a1a1a
    classDef app      fill:#C8E6C9,stroke:#2E7D32,color:#1a1a1a
```

> ⚠️ **2 masters is not "high availability".** Kubernetes' database (etcd) needs more than half of the masters alive. With 2, losing **either one** stops the cluster. Use 1, 3 or 5 masters. Step 10 shows this, and "Add a third master" fixes it.

Get your two public IPs (from `terraform-aws/environments/dev`):

```bash
terraform output -raw master1_eip      # <MASTER1_EIP>
terraform output -raw worker1_eip      # <WORKER1_EIP>
```

---

## 1. Prepare all 5 nodes

Terraform already set the **hostname** and **/etc/hosts**. Check it on each node:

```bash
ssh rke2-master-1
hostname                       # rke2-master-1
getent hosts rke2-worker-3     # 10.10.1.23  rke2-worker-3
cloud-init status              # status: done
```

Now run this on **all 5 nodes** (same commands everywhere; use 5 terminal tabs):

```bash
# Update packages
sudo apt-get update && sudo apt-get upgrade -y

# Turn off swap (Kubernetes won't start with swap on)
sudo swapoff -a
sudo sed -i '/ swap / s/^/#/' /etc/fstab

# Load kernel modules needed for container networking
sudo tee /etc/modules-load.d/rke2.conf <<EOF
overlay
br_netfilter
EOF
sudo modprobe overlay
sudo modprobe br_netfilter

# Network settings needed for pods
sudo tee /etc/sysctl.d/99-rke2.conf <<EOF
net.bridge.bridge-nf-call-iptables  = 1
net.bridge.bridge-nf-call-ip6tables = 1
net.ipv4.ip_forward                 = 1
fs.inotify.max_user_instances       = 8192
fs.inotify.max_user_watches         = 524288
EOF
sudo sysctl --system

# Turn off the Ubuntu firewall (the AWS security group does the filtering)
sudo ufw disable
```

Check:

```bash
lsmod | grep -E 'overlay|br_netfilter'     # both listed
sysctl net.ipv4.ip_forward                 # = 1
swapon --show                              # no output
```

---

## 2. Install master-1

On **rke2-master-1**:

```bash
# Install RKE2 (server = master)
curl -sfL https://get.rke2.io | sudo INSTALL_RKE2_VERSION=v1.36.4+rke2r1 sh -

# Config file: replace <MASTER1_EIP>
sudo mkdir -p /etc/rancher/rke2
sudo tee /etc/rancher/rke2/config.yaml <<EOF
node-name: rke2-master-1
write-kubeconfig-mode: "0644"
tls-san:
  - "<MASTER1_EIP>"
  - "10.10.1.11"
  - "10.10.1.12"
  - "rke2-master-1"
  - "rke2-master-2"
cni: canal
ingress-controller: none
node-taint:
  - "CriticalAddonsOnly=true:NoExecute"
etcd-snapshot-schedule-cron: "0 */6 * * *"
etcd-snapshot-retention: 10
EOF

# Start (takes 3-5 minutes)
sudo systemctl enable --now rke2-server.service
```

Watch it start (in a second terminal):

```bash
sudo journalctl -u rke2-server -f
```

**What the config means:**

| Setting | Simple meaning |
|---|---|
| `tls-san` | Addresses allowed on the API certificate. **Must include `<MASTER1_EIP>`**, or kubectl from your laptop fails with an `x509` error |
| `cni: canal` | The network plugin that connects pods across nodes |
| `ingress-controller: none` | Don't install RKE2's built-in Traefik. We install our own in Phase 4 |
| `node-taint` | Keep apps off the masters; apps run only on workers |
| `etcd-snapshot-*` | Back up the cluster database every 6 hours, keep 10 |

Set up kubectl on the master:

```bash
cat >> ~/.bashrc <<'EOF'

# RKE2
export PATH=$PATH:/var/lib/rancher/rke2/bin
export KUBECONFIG=/etc/rancher/rke2/rke2.yaml
alias k=kubectl
EOF
source ~/.bashrc

kubectl get nodes      # rke2-master-1   Ready   control-plane,etcd
```

📌 **Copy the join token** (the other 4 nodes need it):

```bash
sudo cat /var/lib/rancher/rke2/server/node-token     # starts with K10... treat it like a password
```

---

## Open a terminal for each node

Your SSH config (Phase 2) already knows all five nodes. Open 5 terminals:

| Terminal | Command | Node |
|---|---|---|
| 1 | `ssh rke2-master-1` | master-1 |
| 2 | `ssh rke2-master-2` | master-2 |
| 3 | `ssh rke2-worker-1` | worker-1 |
| 4 | `ssh rke2-worker-2` | worker-2 |
| 5 | `ssh rke2-worker-3` | worker-3 |

The prompt shows where you are, for example `ubuntu@rke2-worker-2:~$`.

If a short name stops working, use the key and the public IP (from `terraform output nodes`):

```bash
ssh -i ~/.ssh/onprem-rke2 ubuntu@<MASTER2_PUBLIC_IP>      # master-2
ssh -i ~/.ssh/onprem-rke2 ubuntu@<WORKER1_EIP>            # worker-1
ssh -i ~/.ssh/onprem-rke2 ubuntu@<WORKER2_PUBLIC_IP>      # worker-2
ssh -i ~/.ssh/onprem-rke2 ubuntu@<WORKER3_PUBLIC_IP>      # worker-3
```

> master-2, worker-2 and worker-3 get new public IPs after a stop/start. Refresh with [Phase 2, step 7](phase-2-aws-infra-terraform.md#7-stop--start-save-money).

---

## 3. Join master-2

On **rke2-master-2**: same as master-1, plus `server` and `token`.

First put the token (from Step 2) in a variable. Keep the single quotes:

```bash
NODE_TOKEN='K10...paste-the-whole-token...'
```

Then:

```bash
curl -sfL https://get.rke2.io | sudo INSTALL_RKE2_VERSION=v1.36.4+rke2r1 sh -

sudo mkdir -p /etc/rancher/rke2
sudo tee /etc/rancher/rke2/config.yaml <<EOF
server: https://10.10.1.11:9345
token: ${NODE_TOKEN}
node-name: rke2-master-2
write-kubeconfig-mode: "0644"
tls-san:
  - "<MASTER1_EIP>"
  - "10.10.1.11"
  - "10.10.1.12"
  - "rke2-master-1"
  - "rke2-master-2"
cni: canal
ingress-controller: none
node-taint:
  - "CriticalAddonsOnly=true:NoExecute"
etcd-snapshot-schedule-cron: "0 */6 * * *"
etcd-snapshot-retention: 10
EOF

sudo grep '^token:' /etc/rancher/rke2/config.yaml      # must start with "token: K10"

sudo systemctl enable --now rke2-server.service
sudo journalctl -u rke2-server -f
```

On master-1:

```bash
kubectl get nodes
# rke2-master-1   Ready   control-plane,etcd
# rke2-master-2   Ready   control-plane,etcd
```

> All settings except `server`, `token` and `node-name` must be **the same** on both masters.

---

## 4. Join the 3 workers

On **each worker**, one at a time. Change `node-name` each time:

```bash
NODE_TOKEN='K10...paste-the-whole-token...'

# Install RKE2 agent (agent = worker)
curl -sfL https://get.rke2.io | sudo INSTALL_RKE2_TYPE="agent" INSTALL_RKE2_VERSION=v1.36.4+rke2r1 sh -

sudo mkdir -p /etc/rancher/rke2
sudo tee /etc/rancher/rke2/config.yaml <<EOF
server: https://10.10.1.11:9345
token: ${NODE_TOKEN}
node-name: rke2-worker-1
EOF

sudo grep '^token:' /etc/rancher/rke2/config.yaml      # must start with "token: K10"

sudo systemctl enable --now rke2-agent.service
sudo journalctl -u rke2-agent -f
```

| Remember | Why |
|---|---|
| Port **9345**, not 6443 | 9345 is where nodes register |
| **Private** IP `10.10.1.11` | Traffic stays inside AWS |
| `rke2-agent.service` | Workers use the agent service, masters use the server service |

Each worker joins in 1-2 minutes. Check with `kubectl get nodes` on master-1 before the next one.

---

## 5. Verify the cluster

On master-1:

```bash
kubectl get nodes -o wide
```

Expected:

```
NAME            STATUS   ROLES                AGE   VERSION          INTERNAL-IP
rke2-master-1   Ready    control-plane,etcd   20m   v1.36.4+rke2r1   10.10.1.11
rke2-master-2   Ready    control-plane,etcd   14m   v1.36.4+rke2r1   10.10.1.12
rke2-worker-1   Ready    <none>               6m    v1.36.4+rke2r1   10.10.1.21
rke2-worker-2   Ready    <none>               4m    v1.36.4+rke2r1   10.10.1.22
rke2-worker-3   Ready    <none>               2m    v1.36.4+rke2r1   10.10.1.23
```

Label the workers (`ingress-ready` is used in Phase 4 to place Traefik on worker-1):

```bash
for w in rke2-worker-1 rke2-worker-2 rke2-worker-3; do
  kubectl label node $w node-role.kubernetes.io/worker=true
done
kubectl label node rke2-worker-1 ingress-ready=true
kubectl get nodes
```

More checks:

```bash
kubectl get pods -n kube-system -o wide | grep canal     # 5 canal pods, one per node
kubectl get pods -A                                      # all Running or Completed
kubectl top nodes                                        # CPU/memory per node
```

Check the database (etcd) has 2 members:

```bash
kubectl -n kube-system exec etcd-rke2-master-1 -- etcdctl \
  --cacert /var/lib/rancher/rke2/server/tls/etcd/server-ca.crt \
  --cert   /var/lib/rancher/rke2/server/tls/etcd/server-client.crt \
  --key    /var/lib/rancher/rke2/server/tls/etcd/server-client.key \
  member list -w table
```

Expected: 2 rows (`rke2-master-1`, `rke2-master-2`), both `started`.

---

## 6. Network test (pods on different nodes can talk)

"Ready" nodes don't prove pods on different nodes can reach each other. This does:

```bash
kubectl create deployment web --image=nginx:alpine --replicas=6
kubectl expose deployment web --port=80
kubectl rollout status deployment web
kubectl get pods -l app=web -o wide        # pods spread over the 3 workers

kubectl run tester --rm -it --image=busybox:1.37 --restart=Never -- \
  sh -c 'for i in $(seq 1 10); do wget -qO- http://web | grep -o "<title>.*</title>"; done'
```

Expected: 10 lines of `<title>Welcome to nginx!</title>`. If it hangs, nodes can't talk over UDP 8472 (security group).

Clean up:

```bash
kubectl delete service,deployment web
```

---

## 7. kubectl from your laptop

```bash
# Install kubectl (same version as the cluster)
curl -LO "https://dl.k8s.io/release/v1.36.4/bin/linux/amd64/kubectl"
sudo install -m 0755 kubectl /usr/local/bin/kubectl && rm kubectl

# Copy the kubeconfig and point it at master-1's public IP
mkdir -p ~/.kube
scp rke2-master-1:/etc/rancher/rke2/rke2.yaml ~/.kube/rke2-onprem.yaml
sed -i 's#https://127.0.0.1:6443#https://<MASTER1_EIP>:6443#' ~/.kube/rke2-onprem.yaml
chmod 600 ~/.kube/rke2-onprem.yaml

export KUBECONFIG=~/.kube/rke2-onprem.yaml     # add to ~/.bashrc to keep it
kubectl get nodes
```

From now on, run everything from your laptop, in the project folder.

---

## 8. Storage (local-path)

RKE2 has no storage by default, so the database pod can't get a disk. Install local-path (stores data in a folder on the node):

```bash
kubectl apply -f https://raw.githubusercontent.com/rancher/local-path-provisioner/v0.0.37/deploy/local-path-storage.yaml
kubectl -n local-path-storage rollout status deploy/local-path-provisioner

# make it the default
kubectl patch storageclass local-path \
  -p '{"metadata":{"annotations":{"storageclass.kubernetes.io/is-default-class":"true"}}}'
kubectl get storageclass     # local-path (default)
```

---

## 9. Deploy the app (**OPTIONAL**)

> **Optional.** This runs the app on the cluster as a test (via NodePort 30080). The cluster is complete without it, and Phase 10 deploys the app properly with Helm and Argo CD. Skip to Phase 4 if you like. (If you skip it, also skip Phase 4, step 6.)

**Build the images** (laptop, project folder):

```bash
cd app
APP_VERSION=0.1.0 docker compose build
cd ..
```

> Apple Silicon Mac: `DOCKER_DEFAULT_PLATFORM=linux/amd64 APP_VERSION=0.1.0 docker compose build`

**Copy the images to the 3 workers** (there's no image registry yet):

```bash
docker save mini-status-hub/frontend:0.1.0 mini-status-hub/api:0.1.0 mini-status-hub/stats:0.1.0 -o /tmp/msh-0.1.0.tar

for w in rke2-worker-1 rke2-worker-2 rke2-worker-3; do
  scp /tmp/msh-0.1.0.tar $w:/tmp/
  ssh $w 'sudo /var/lib/rancher/rke2/bin/ctr --address /run/k3s/containerd/containerd.sock \
            -n k8s.io images import /tmp/msh-0.1.0.tar && rm /tmp/msh-0.1.0.tar'
done
```

**Deploy:**

```bash
kubectl apply -f k8s/app-manifests/00-namespace.yaml

# database password: only in the cluster, never in git
kubectl -n mini-status-hub create secret generic postgres-credentials \
  --from-literal=password="$(openssl rand -hex 16)"

kubectl apply -f k8s/app-manifests/
kubectl -n mini-status-hub get pods -o wide -w        # wait until all are Running (Ctrl-C)
```

**Test:**

```bash
SKIP_OPENBAO=1 ./app/scripts/smoke-test.sh http://<WORKER1_EIP>:30080
```

Expected: `RESULT: all checks passed`. Open **http://\<WORKER1_EIP\>:30080** in your browser.

- The **Kubernetes** card and **Pods by node** now show live data.
- The **OpenBao** card is red: expected, OpenBao comes in Phase 7.

Quick demos:

```bash
kubectl -n mini-status-hub delete pod -l app.kubernetes.io/name=api       # pods come back by themselves
kubectl -n mini-status-hub scale deploy/api --replicas=4                  # watch "Pods by node"
kubectl -n mini-status-hub delete pod postgres-0                          # visitor count is kept (disk)
```

---

## 10. Why 2 masters is not enough (**OPTIONAL** demo)

```bash
# terminal 1 (laptop): watch the cluster
while true; do date +%T; kubectl get nodes --request-timeout=3s 2>&1 | tail -n +2; sleep 3; done
```

Stop **rke2-master-2** (EC2 console, or from `terraform-aws/environments/dev`):

```bash
aws ec2 stop-instances --instance-ids $(terraform output -json nodes | jq -r '.["rke2-master-2"].id')
```

- kubectl stops working, **even though master-1 is still up** (1 of 2 masters is not a majority).
- The app at `http://<WORKER1_EIP>:30080` **keeps working** (running pods don't need the masters).

Start master-2 again; the cluster recovers in 1-2 minutes:

```bash
aws ec2 start-instances --instance-ids $(terraform output -json nodes | jq -r '.["rke2-master-2"].id')
```

---

## Add a third master (real high availability)

1. Add to `nodes` in `terraform.tfvars`, then `terraform apply`:
   ```hcl
   rke2-master-3 = { role = "master", instance_type = "t3.large", subnet = "public-a", private_ip = "10.10.1.13", root_volume_size = 50 }
   ```
2. On the 5 existing nodes: `echo "10.10.1.13 rke2-master-3" | sudo tee -a /etc/hosts`
3. On master-3: run Step 1.
4. On master-1 and master-2: add `"10.10.1.13"` and `"rke2-master-3"` to `tls-san`, then `sudo systemctl restart rke2-server` (one at a time).
5. On master-3: Step 3 with `node-name: rke2-master-3` and the longer `tls-san`.
6. etcd member list now shows 3. Stopping any one master no longer stops the cluster.

---

## Backup and restore

```bash
# on a master
sudo rke2 etcd-snapshot list                                  # automatic backups (every 6 h)
sudo rke2 etcd-snapshot save --name manual-$(date +%Y%m%d)    # backup now
ls /var/lib/rancher/rke2/server/db/snapshots/
```

Restore (stops the cluster):

```bash
sudo systemctl stop rke2-server                          # on BOTH masters

# master-1
sudo rke2 server --cluster-reset \
  --cluster-reset-restore-path=/var/lib/rancher/rke2/server/db/snapshots/<name>
sudo systemctl start rke2-server

# master-2
sudo rm -rf /var/lib/rancher/rke2/server/db
sudo systemctl start rke2-server
```

---

## Useful commands

| Command | What it does |
|---|---|
| `sudo systemctl status rke2-server` / `rke2-agent` | Is RKE2 running (master / worker) |
| `sudo journalctl -u rke2-server -f` / `-u rke2-agent -f` | Live RKE2 logs |
| `sudo systemctl restart rke2-server` | Restart RKE2 (after editing `config.yaml`) |
| `kubectl get nodes -o wide` | Nodes, status, IPs |
| `kubectl get pods -A -o wide` | All pods, and which node they're on |
| `kubectl describe node <node>` | Details and problems of a node |
| `kubectl describe pod <pod> -n <ns>` | Why a pod is Pending / crashing |
| `kubectl logs <pod> -n <ns>` | Pod logs |
| `kubectl get events -A --sort-by=.lastTimestamp` | Recent cluster events |
| `kubectl top nodes` / `kubectl top pods -A` | CPU and memory use |
| `kubectl drain <node> --ignore-daemonsets --delete-emptydir-data` | Move pods off a node (maintenance) |
| `kubectl uncordon <node>` | Allow pods on the node again |
| `sudo /var/lib/rancher/rke2/bin/crictl --runtime-endpoint unix:///run/k3s/containerd/containerd.sock images` | Images on a node |
| `sudo rke2 etcd-snapshot list` / `save` | List / take etcd backups |
| `sudo /usr/local/bin/rke2-uninstall.sh` | Remove RKE2 from a master |
| `sudo /usr/local/bin/rke2-agent-uninstall.sh` | Remove RKE2 from a worker |

---

## Troubleshooting

| Problem | Check | Usual fix |
|---|---|---|
| `not authorized` / node never joins | `sudo grep '^token:' /etc/rancher/rke2/config.yaml` | Token not pasted (still `<NODE_TOKEN>`): set it, `sudo systemctl restart rke2-server` (or `rke2-agent`) |
| `connection refused` on join | `nc -zv 10.10.1.11 9345` | rke2-server on master-1 not running yet |
| master-2 won't join | compare both `config.yaml` | `cni` / `ingress-controller` must match |
| Node `NotReady` | `kubectl describe node <node>` | Network plugin problem: check canal pods |
| Network test hangs | Step 6 | Nodes can't talk on UDP 8472: check the security group |
| `x509: certificate is valid for ...` | `tls-san` in `config.yaml` | Add the missing IP, restart rke2-server |
| kubectl times out from laptop | `curl -k https://<MASTER1_EIP>:6443/healthz` | Your IP changed: update `admin_cidrs` in Terraform |
| Hostname is `ip-10-10-1-x` | `cloud-init status --long` | cloud-init not finished; wait, or check `/var/log/cloud-init-output.log` |
| App pod `ErrImagePull` | `crictl images` on that worker | Image not imported on that worker (Step 9) |
| App pod `exec format error` | — | Built on Apple Silicon: rebuild with `DOCKER_DEFAULT_PLATFORM=linux/amd64` |
| Database PVC `Pending` | `kubectl get storageclass` | local-path not installed (Step 8) |
| kubectl dead after one master stops | — | Normal with 2 masters (Step 10) |

---

## Reference

| Path | Contents |
|---|---|
| `/etc/rancher/rke2/config.yaml` | Node settings |
| `/etc/rancher/rke2/rke2.yaml` | Admin kubeconfig (masters) |
| `/var/lib/rancher/rke2/server/node-token` | Join token (masters) |
| `/var/lib/rancher/rke2/bin/` | `kubectl`, `crictl`, `ctr` |
| `/var/lib/rancher/rke2/server/db/snapshots/` | etcd backups (masters) |

| Network | Range |
|---|---|
| VPC (nodes) | `10.10.0.0/16` |
| Pods | `10.42.0.0/16` |
| Services | `10.43.0.0/16` |

Docs: [RKE2](https://docs.rke2.io) · [HA](https://docs.rke2.io/install/ha) · [Config reference](https://docs.rke2.io/reference/server_config) · [Backup/restore](https://docs.rke2.io/datastore/backup_restore)

---

**Next:** [Phase 4](phase-4-traefik-dns.md), Traefik ingress and your domain in Cloudflare DNS.
