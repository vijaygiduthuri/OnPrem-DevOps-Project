# Phase 2: RKE2 cluster on EC2 (2 masters, 3 workers) and the app on it

> **Verified configuration**
> RKE2 `v1.36.4+rke2r1` · Kubernetes `v1.36.4` · Ubuntu 24.04 LTS (amd64) · AWS EC2
> 2 servers (control plane + etcd) + 3 agents (workers) · Canal CNI · no packaged ingress

In this phase you build the cluster by hand, then run the Phase 1 images on it with plain manifests in [k8s/phase2/](../k8s/phase2/). There's no Harbor yet, so the images are copied to the workers and imported into containerd directly. The app is reached through a NodePort, `http://<worker-1-ip>:30080`.

The manifests were tested on a k3s v1.36.4 cluster before this guide was written: the images import with `ctr`, all pods reach Running with 0 restarts, the PVC binds, and the visitor count survives deleting `postgres-0`.

---

## Table of contents

- [Architecture](#architecture)
- [Instance plan and cost](#instance-plan-and-cost)
- [Part 1: Security group](#part-1-security-group-do-this-first)
- [Part 2: Launch the instances](#part-2-launch-the-instances)
- [Part 3: Prepare all five nodes](#part-3-prepare-all-five-nodes)
- [Part 4: Install master-1](#part-4-install-master-1)
- [Part 5: Join master-2](#part-5-join-master-2)
- [Part 6: Join the workers](#part-6-join-the-workers)
- [Part 7: Verify the cluster](#part-7-verify-the-cluster)
- [Part 8: Cross-node networking test](#part-8-cross-node-networking-test)
- [Part 9: kubectl from your laptop](#part-9-kubectl-from-your-laptop)
- [Part 10: Storage class (local-path)](#part-10-storage-class-local-path)
- [Part 11: Deploy Mini Status Hub](#part-11-deploy-mini-status-hub)
- [Part 12: Why 2 masters is not HA (demo)](#part-12-why-2-masters-is-not-ha-demo)
- [Adding a third master](#adding-a-third-master)
- [Backup and restore](#backup-and-restore)
- [Troubleshooting](#troubleshooting)
- [Build order (checklist)](#build-order-checklist)
- [Reference](#reference)

---

## Architecture

```
            your laptop (kubectl, ssh)                     browser
                    │ 6443 (master-1 EIP)                     │ 30080 now, 80 from phase 3
                    ▼                                         ▼
  ┌──────────────────────────┐   ┌──────────────────────────┐
  │ rke2-master-1   t3.large │   │ rke2-master-2   t3.large │
  │ control-plane + etcd     │◄─►│ control-plane + etcd     │   etcd: 2 members
  │ API :6443  sup :9345     │   │ API :6443  sup :9345     │   (quorum = 2)
  │ Elastic IP               │   │                          │
  └────────────┬─────────────┘   └────────────┬─────────────┘
               └──────────────┬───────────────┘
        ┌─────────────────────┼─────────────────────┐
        │                     │                     │
 ┌──────┴────────┐    ┌───────┴───────┐    ┌────────┴──────┐
 │ rke2-worker-1 │    │ rke2-worker-2 │    │ rke2-worker-3 │   all t3.large
 │ Elastic IP    │    │               │    │               │
 │ (ingress node │    │               │    │               │
 │  in phase 3)  │    │               │    │               │
 └───────────────┘    └───────────────┘    └───────────────┘
   mini-status-hub pods run only on the workers (masters are tainted)
```

> ⚠️ **Two masters are not highly available, and are actually less available than one.**
> etcd needs a majority (quorum) to work. With 2 members the quorum is 2, so losing **either** master stops the whole control plane. You get two machines that can fail instead of one. [Part 12](#part-12-why-2-masters-is-not-ha-demo) demonstrates this, and [Adding a third master](#adding-a-third-master) fixes it with one more instance.

---

## Instance plan and cost

| Name | Type | vCPU / RAM | Disk | Role | Elastic IP |
|---|---|---|---|---|---|
| `rke2-master-1` | t3.large | 2 / 8 GB | 50 GB gp3 | Control plane + etcd | **yes**: stable kubectl endpoint |
| `rke2-master-2` | t3.large | 2 / 8 GB | 50 GB gp3 | Control plane + etcd | no |
| `rke2-worker-1` | t3.large | 2 / 8 GB | 50 GB gp3 | Worker; ingress node from phase 3 | **yes**: public entry point |
| `rke2-worker-2` | t3.large | 2 / 8 GB | 50 GB gp3 | Worker | no |
| `rke2-worker-3` | t3.large | 2 / 8 GB | 50 GB gp3 | Worker | no |

- **AMI:** Ubuntu Server 24.04 LTS, **64-bit (x86)**. Don't pick arm64/Graviton (t4g): the images from Phase 1 are built for amd64.
- **Workers are t3.large, not t3.medium,** because Harbor, Jenkins and OpenBao land on them in Phase 3. Together they need about 6–8 GB.
- **Don't use t2.** It throttles to its baseline once CPU credits run out, and a control plane uses credits continuously.
- **Why Elastic IPs:** a normal public IP changes every time you stop and start an instance. That breaks your kubeconfig and, later, every URL. An EIP survives stop/start.
- **Same VPC, same subnet, same security group** for all five.

**Cost (us-east-1, approximate):** 5 × t3.large ≈ **$0.42/hr (~$10/day)**, plus 250 GB gp3 ≈ $20/month, plus public IPv4 ≈ $0.005/hr per IP. **Stop the instances when you're not recording.** EBS volumes and EIPs keep billing while stopped, but compute doesn't.

---

## Part 1: Security group (do this first)

Most multi-node setups fail here, so get it right before installing anything.

Create **one** security group, `rke2-nodes`, in the same VPC. All five instances use it.

### Inbound from your IP (`<MY_IP>/32`)

| Port | Protocol | Purpose |
|---|---|---|
| 22 | TCP | SSH |
| 6443 | TCP | Kubernetes API (kubectl from your laptop) |
| 30000-32767 | TCP | NodePort: the app on 30080 in this phase |
| 80, 443 | TCP | Traefik ingress (used from phase 3) |

Find your IP with `curl -s https://checkip.amazonaws.com`. Restricting 80/443 to your IP keeps Jenkins, OpenBao and Harbor off the public internet while you build. Open them wider later only if you need to.

### Inbound from the security group itself (node-to-node)

Recommended for this project: **one** rule.

| Type | Protocol | Port range | Source |
|---|---|---|---|
| All traffic | All | All | `sg-xxxxxxxx` (this same group) |

To add it: AWS console → Security Groups → `rke2-nodes` → **Edit inbound rules** → **Add rule** → Type *All traffic* → Source *Custom* → type `sg-` and pick **this** group.

This means "any instance in this group can reach any port on any other". The group still blocks everything from outside. If you'd rather show strict rules, use this list instead (from the [RKE2 requirements](https://docs.rke2.io/install/requirements#inbound-network-rules)):

| Port | Protocol | Purpose |
|---|---|---|
| 6443 | TCP | Kubernetes API |
| 9345 | TCP | RKE2 supervisor: nodes register here |
| 10250 | TCP | kubelet: `kubectl logs/exec`, metrics |
| 2379-2381 | TCP | etcd client, peer, metrics (between masters) |
| 8472 | **UDP** | Canal VXLAN: pod-to-pod across nodes |
| 9099 | TCP | Canal health checks |
| 30000-32767 | TCP | NodePort between nodes |

> ⚠️ **8472 must be UDP.** With it blocked, every node still shows `Ready` and every system pod runs, yet pods on different nodes can't talk and DNS fails intermittently. Kubernetes reports nothing wrong, because AWS is dropping the packets. [Part 8](#part-8-cross-node-networking-test) catches this.

---

## Part 2: Launch the instances

In the EC2 console: **Launch instances**, once for the masters (2) and once for the workers (3):

1. **Name:** `rke2-master-1` (rename the second one to `rke2-master-2` after launch). Same for the workers.
2. **AMI:** Ubuntu Server 24.04 LTS, 64-bit (x86).
3. **Instance type:** t3.large.
4. **Key pair:** your existing key (for example `onprem-key`).
5. **Network:** same VPC and **same subnet** for all; **Auto-assign public IP: Enable**; security group **`rke2-nodes`**.
6. **Storage:** 50 GiB **gp3**.

Then **Elastic IPs → Allocate** two addresses and **Associate** one with `rke2-master-1` and one with `rke2-worker-1`.

### Fill in your values

Write these down. Every later command uses them.

| Placeholder | Where to find it | Your value |
|---|---|---|
| `<MASTER1_EIP>` | EIP on rke2-master-1 | |
| `<MASTER1_PRIVATE_IP>` | Instance details → Private IPv4 | |
| `<MASTER2_PRIVATE_IP>` | | |
| `<WORKER1_EIP>` | EIP on rke2-worker-1 | |
| `<WORKER1/2/3_PRIVATE_IP>` | | |

### SSH config on your laptop

Add this to `~/.ssh/config` so you can type `ssh rke2-master-1`:

```
Host rke2-master-1
  HostName <MASTER1_EIP>
Host rke2-master-2
  HostName <MASTER2_PUBLIC_IP>
Host rke2-worker-1
  HostName <WORKER1_EIP>
Host rke2-worker-2
  HostName <WORKER2_PUBLIC_IP>
Host rke2-worker-3
  HostName <WORKER3_PUBLIC_IP>
Host rke2-*
  User ubuntu
  IdentityFile ~/.ssh/onprem-key.pem
```

Nodes without an EIP get a new public IP after each stop/start, so update those two lines when that happens.

---

## Part 3: Prepare all five nodes

Run this on **every** node. Only the hostname line changes. Five terminal tabs in parallel works well.

```bash
# 1. Update (reboot afterwards if a new kernel was installed: ls /var/run/reboot-required)
sudo apt-get update && sudo apt-get upgrade -y

# 2. Hostname: CHANGE THIS PER NODE
sudo hostnamectl set-hostname rke2-master-1     # rke2-master-2 / rke2-worker-1 / -2 / -3
# Stop cloud-init from resetting it to ip-172-31-x-x on reboot
echo "preserve_hostname: true" | sudo tee /etc/cloud/cloud.cfg.d/99-preserve-hostname.cfg

# 3. Let every node resolve every other node by name: USE YOUR PRIVATE IPs
sudo tee -a /etc/hosts <<EOF
<MASTER1_PRIVATE_IP> rke2-master-1
<MASTER2_PRIVATE_IP> rke2-master-2
<WORKER1_PRIVATE_IP> rke2-worker-1
<WORKER2_PRIVATE_IP> rke2-worker-2
<WORKER3_PRIVATE_IP> rke2-worker-3
EOF

# 4. Disable swap (EC2 Ubuntu has none by default; this makes sure)
sudo swapoff -a
sudo sed -i '/ swap / s/^/#/' /etc/fstab

# 5. Kernel modules
sudo tee /etc/modules-load.d/rke2.conf <<EOF
overlay
br_netfilter
EOF
sudo modprobe overlay
sudo modprobe br_netfilter

# 6. Sysctls
sudo tee /etc/sysctl.d/99-rke2.conf <<EOF
net.bridge.bridge-nf-call-iptables  = 1
net.bridge.bridge-nf-call-ip6tables = 1
net.ipv4.ip_forward                 = 1
fs.inotify.max_user_instances       = 8192
fs.inotify.max_user_watches         = 524288
EOF
sudo sysctl --system

# 7. Host firewall off (the AWS security group does the filtering)
sudo ufw disable

# 8. Reload the shell so the prompt shows the new hostname
exec bash
```

**What each step does:**

- **Hostname:** Kubernetes uses it as the node name. Set it **before** installing RKE2, because renaming later orphans the node object. Hostnames must be unique, or two nodes fight over one node object and it flickers between `Ready` and `NotReady`.
- **preserve_hostname:** without it, cloud-init on EC2 can put back the `ip-172-31-…` name after a reboot. We also pin `node-name` in the RKE2 config, belt and braces.
- **/etc/hosts:** makes `rke2-master-1` and friends resolvable on every node. These are **private** IPs.
- **Swap off:** the kubelet refuses to start with swap on.
- **overlay:** the layered filesystem containerd uses for images.
- **br_netfilter + bridge sysctls:** let iptables see bridged pod traffic. Services and NetworkPolicies (phase 4) need this.
- **ip_forward:** lets the node route packets for pods.
- **inotify limits:** prevent `too many open files` errors under load.
- **ufw off:** it fights with the iptables rules that kube-proxy and Canal manage.

**Verify the prep:**

```bash
hostname                                   # rke2-master-1 etc.
lsmod | grep -E 'overlay|br_netfilter'
sysctl net.ipv4.ip_forward                 # = 1
swapon --show                              # no output
getent hosts rke2-master-1                 # resolves to the private IP
```

---

## Part 4: Install master-1

SSH into `rke2-master-1`.

```bash
export RKE2_VERSION=v1.36.4+rke2r1

# Install the server binaries and systemd unit (does not start it)
curl -sfL https://get.rke2.io | sudo INSTALL_RKE2_VERSION=$RKE2_VERSION sh -

# Config: replace the three placeholders
sudo mkdir -p /etc/rancher/rke2
sudo tee /etc/rancher/rke2/config.yaml <<EOF
node-name: rke2-master-1
write-kubeconfig-mode: "0644"
tls-san:
  - "<MASTER1_EIP>"
  - "<MASTER1_PRIVATE_IP>"
  - "<MASTER2_PRIVATE_IP>"
  - "rke2-master-1"
  - "rke2-master-2"
cni: canal
ingress-controller: none
node-taint:
  - "CriticalAddonsOnly=true:NoExecute"
etcd-snapshot-schedule-cron: "0 */6 * * *"
etcd-snapshot-retention: 10
EOF

# Start
sudo systemctl enable --now rke2-server.service
```

⏳ **3–5 minutes.** RKE2 generates a certificate authority, bootstraps etcd, pulls the control-plane images and deploys its bundled Helm charts. Watch it in a second session:

```bash
sudo journalctl -u rke2-server -f
```

### What each config key does

| Key | Why |
|---|---|
| `node-name` | Pins the node name even if the hostname is ever reset |
| `write-kubeconfig-mode: "0644"` | Lets the `ubuntu` user read `/etc/rancher/rke2/rke2.yaml` without sudo (fine for a lab) |
| `tls-san` | Extra names and IPs on the API server certificate. **The EIP is required** because your laptop connects to it. The master-2 entries let you point kubectl at master-2 too |
| `cni: canal` | Canal (Calico policy + Flannel VXLAN). This is the default; it's written out so it's visible. It enforces the NetworkPolicies in phase 4 |
| `ingress-controller: none` | **Important.** Since v1.36, RKE2 installs its own Traefik by default (it replaced the retired ingress-nginx). We install Traefik with Helm in phase 3, and two Traefiks would fight over port 80. Older RKE2 versions used `disable: rke2-ingress-nginx` instead |
| `node-taint: CriticalAddonsOnly=true:NoExecute` | Keeps app pods (and Harbor/Jenkins later) off the masters. RKE2's own components tolerate this taint |
| `etcd-snapshot-*` | An etcd snapshot every 6 h, keeping the last 10 |

> ⚠️ Missing the EIP from `tls-san` causes `x509: certificate is valid for 172.31.x.x, not 54.x.x.x` from your laptop. You can add SANs later: edit `config.yaml`, then `sudo systemctl restart rke2-server`.

### kubectl on the master

```bash
cat >> ~/.bashrc <<'EOF'

# RKE2
export PATH=$PATH:/var/lib/rancher/rke2/bin
export KUBECONFIG=/etc/rancher/rke2/rke2.yaml
alias k=kubectl
EOF
source ~/.bashrc

kubectl get nodes
```

Expected: `rke2-master-1   Ready   control-plane,etcd   …   v1.36.4+rke2r1`

```bash
kubectl get pods -A        # everything Running/Completed; coredns may be Pending until a worker joins
```

### 📌 Save the join token

```bash
sudo cat /var/lib/rancher/rke2/server/node-token
```

It's a long string starting with `K10…`. Treat it like a password: don't commit it, and don't paste it into chat. The `K10<hash>::` prefix carries the cluster CA hash, so joining nodes verify they're talking to the real master.

---

## Part 5: Join master-2

SSH into `rke2-master-2` (Part 3 prep done).

```bash
export RKE2_VERSION=v1.36.4+rke2r1
curl -sfL https://get.rke2.io | sudo INSTALL_RKE2_VERSION=$RKE2_VERSION sh -

sudo mkdir -p /etc/rancher/rke2
sudo tee /etc/rancher/rke2/config.yaml <<EOF
server: https://<MASTER1_PRIVATE_IP>:9345
token: <NODE_TOKEN>
node-name: rke2-master-2
write-kubeconfig-mode: "0644"
tls-san:
  - "<MASTER1_EIP>"
  - "<MASTER1_PRIVATE_IP>"
  - "<MASTER2_PRIVATE_IP>"
  - "rke2-master-1"
  - "rke2-master-2"
cni: canal
ingress-controller: none
node-taint:
  - "CriticalAddonsOnly=true:NoExecute"
etcd-snapshot-schedule-cron: "0 */6 * * *"
etcd-snapshot-retention: 10
EOF

sudo systemctl enable --now rke2-server.service
sudo journalctl -u rke2-server -f        # Ctrl-C once it settles
```

Compared with master-1 there are only two extra lines: `server:` and `token:`. Everything else **must match** master-1. Cluster-wide settings (`cni`, `ingress-controller`, CIDRs) differing between servers is a classic join failure.

Back on master-1, wait until both show `Ready`:

```bash
kubectl get nodes
# rke2-master-1   Ready   control-plane,etcd
# rke2-master-2   Ready   control-plane,etcd
```

Add the same `~/.bashrc` lines from Part 4 on master-2 if you want kubectl there too.

---

## Part 6: Join the workers

On each of `rke2-worker-1`, `rke2-worker-2`, `rke2-worker-3` (Part 3 prep done). **Change `node-name` per worker.**

```bash
export RKE2_VERSION=v1.36.4+rke2r1
# INSTALL_RKE2_TYPE="agent" installs the agent unit, not the server unit
curl -sfL https://get.rke2.io | sudo INSTALL_RKE2_TYPE="agent" INSTALL_RKE2_VERSION=$RKE2_VERSION sh -

sudo mkdir -p /etc/rancher/rke2
sudo tee /etc/rancher/rke2/config.yaml <<EOF
server: https://<MASTER1_PRIVATE_IP>:9345
token: <NODE_TOKEN>
node-name: rke2-worker-1
EOF

sudo systemctl enable --now rke2-agent.service
sudo journalctl -u rke2-agent -f
```

| Detail | Why |
|---|---|
| **Port 9345, not 6443** | 9345 is the supervisor (registration). Pointing at 6443 fails with a confusing TLS error |
| **Private IP** | Traffic stays inside the VPC: faster, free, and it doesn't change on stop/start |
| **`rke2-agent.service`** | A different systemd unit from `rke2-server.service` |
| **The `server:` address is only for registration** | After joining, each agent learns **all** server addresses and load-balances across them itself. A worker keeps working if master-1 is down, as long as etcd still has quorum |

Workers join in **60–90 seconds**. Join them **one at a time** and check `kubectl get nodes` before starting the next one. If one fails, you know exactly where.

---

## Part 7: Verify the cluster

On master-1:

```bash
kubectl get nodes -o wide
```

Expected:

```
NAME            STATUS   ROLES                AGE   VERSION          INTERNAL-IP
rke2-master-1   Ready    control-plane,etcd   20m   v1.36.4+rke2r1   172.31.x.10
rke2-master-2   Ready    control-plane,etcd   14m   v1.36.4+rke2r1   172.31.x.11
rke2-worker-1   Ready    <none>               6m    v1.36.4+rke2r1   172.31.x.20
rke2-worker-2   Ready    <none>               4m    v1.36.4+rke2r1   172.31.x.21
rke2-worker-3   Ready    <none>               2m    v1.36.4+rke2r1   172.31.x.22
```

Label the workers. The `worker` role is cosmetic. `ingress-ready=true` on worker-1 is **not** cosmetic: Phase 3 pins Traefik to that node because it holds the public EIP.

```bash
for w in rke2-worker-1 rke2-worker-2 rke2-worker-3; do
  kubectl label node $w node-role.kubernetes.io/worker=true
done
kubectl label node rke2-worker-1 ingress-ready=true
kubectl get nodes -L ingress-ready
```

Check the taints on the masters:

```bash
kubectl describe nodes rke2-master-1 rke2-master-2 | grep -A1 Taints
# Taints: CriticalAddonsOnly=true:NoExecute
```

**CNI on every node:** five `rke2-canal-*` pods, one per node. A node without its Canal pod never gets pod networking.

```bash
kubectl get pods -n kube-system -o wide | grep canal
```

**etcd has 2 members.** The etcd image has no shell, so call `etcdctl` directly:

```bash
kubectl -n kube-system exec etcd-rke2-master-1 -- etcdctl \
  --cacert /var/lib/rancher/rke2/server/tls/etcd/server-ca.crt \
  --cert   /var/lib/rancher/rke2/server/tls/etcd/server-client.crt \
  --key    /var/lib/rancher/rke2/server/tls/etcd/server-client.key \
  member list -w table
```

Expected: two rows, `rke2-master-1-…` and `rke2-master-2-…`, both `started`. Add `endpoint status --cluster -w table` (in place of `member list`) to see which one is the leader.

**Overall health:**

```bash
kubectl get pods -A                       # all Running / Completed
kubectl get --raw='/readyz?verbose' | tail -3
kubectl top nodes                         # metrics-server ships with RKE2
```

---

## Part 8: Cross-node networking test

> **Five `Ready` nodes don't prove networking works.** `Ready` means the kubelet reaches the API server and the CNI started locally. Neither checks whether a pod on worker-1 can reach a pod on worker-3; that goes over the VXLAN overlay, which can be broken while everything else looks healthy.

```bash
# 6 replicas spread across the 3 workers
kubectl create deployment web --image=nginx:alpine --replicas=6
kubectl expose deployment web --port=80
kubectl rollout status deployment web
kubectl get pods -l app=web -o wide          # NODE column: all three workers
```

```bash
# Hit the Service 10 times from a pod; requests cross node boundaries
kubectl run tester --rm -it --image=busybox:1.37 --restart=Never -- \
  sh -c 'for i in $(seq 1 10); do wget -qO- http://web | grep -o "<title>.*</title>"; done'
```

**Ten `<title>Welcome to nginx!</title>` lines mean the overlay works across nodes.**

Stricter: pod IP to pod IP, no Service involved:

```bash
kubectl get pods -l app=web -o wide
kubectl exec <web-pod-on-worker-1> -- wget -qO- -T 3 http://<pod-ip-on-worker-3> | head -4
```

> ❌ If either test hangs, UDP 8472 is almost certainly blocked in the security group.

Clean up:

```bash
kubectl delete service,deployment web
```

---

## Part 9: kubectl from your laptop

From here on, you run everything from your laptop, in the project folder.

**Install kubectl** (match the cluster version):

```bash
curl -LO "https://dl.k8s.io/release/v1.36.4/bin/linux/amd64/kubectl"
curl -LO "https://dl.k8s.io/release/v1.36.4/bin/linux/amd64/kubectl.sha256"
echo "$(cat kubectl.sha256)  kubectl" | sha256sum --check
sudo install -m 0755 kubectl /usr/local/bin/kubectl && rm kubectl kubectl.sha256
kubectl version --client
```

(On a Mac use `darwin/arm64` or `darwin/amd64` in the URLs, and `shasum -a 256 -c` instead of `sha256sum --check`.)

**Copy the kubeconfig and point it at the EIP:**

```bash
mkdir -p ~/.kube
scp rke2-master-1:/etc/rancher/rke2/rke2.yaml ~/.kube/rke2-onprem.yaml
sed -i 's#https://127.0.0.1:6443#https://<MASTER1_EIP>:6443#' ~/.kube/rke2-onprem.yaml   # macOS: sed -i ''
chmod 600 ~/.kube/rke2-onprem.yaml

export KUBECONFIG=~/.kube/rke2-onprem.yaml     # add to ~/.bashrc to make it permanent
kubectl get nodes
```

The kubeconfig holds cluster-admin credentials. Keep it in `~/.kube`, **outside** the repo (the `.gitignore` also blocks `kubeconfig*` just in case).

> There's no load balancer in front of the API, so kubectl talks to master-1 only. With 2 masters that doesn't matter: if master-1 is down, etcd has lost quorum anyway (Part 12). Once you have 3 masters, you can reach master-2 through worker-1's EIP with an SSH tunnel. `127.0.0.1` is always in the API certificate:
> ```bash
> ssh -N -L 6443:<MASTER2_PRIVATE_IP>:6443 rke2-worker-1 &
> kubectl --server https://127.0.0.1:6443 get nodes
> ```
> The proper fix is an NLB in front of the masters. It's on the enhancement list.

---

## Part 10: Storage class (local-path)

RKE2 ships **no** StorageClass, so the postgres StatefulSet's PVC would stay `Pending` forever. Install Rancher's local-path-provisioner. It creates each volume as a directory on the node that runs the pod.

```bash
kubectl apply -f https://raw.githubusercontent.com/rancher/local-path-provisioner/v0.0.37/deploy/local-path-storage.yaml
kubectl -n local-path-storage rollout status deploy/local-path-provisioner

# Make it the default, so charts that don't name a class (Harbor, Jenkins in phase 3) use it
kubectl patch storageclass local-path \
  -p '{"metadata":{"annotations":{"storageclass.kubernetes.io/is-default-class":"true"}}}'
kubectl get storageclass
# local-path (default)   rancher.io/local-path   Delete   WaitForFirstConsumer
```

- This is a `kubectl apply` of the official manifest, because the project doesn't publish a Helm repository. Everything from phase 3 on is Helm.
- Data lives in `/opt/local-path-provisioner/` on the node's root disk. **A volume is tied to its node:** if that node dies, the pod can't move. That's fine for a lab, and it's why Longhorn is on the enhancement list.

---

## Part 11: Deploy Mini Status Hub

### 11.1 Build the images (laptop)

```bash
cd app
APP_VERSION=0.1.0 docker compose build          # tags mini-status-hub/{frontend,api,stats}:0.1.0
docker images 'mini-status-hub/*:0.1.0'
```

> 🍎 On an Apple Silicon Mac, build for the EC2 architecture:
> `DOCKER_DEFAULT_PLATFORM=linux/amd64 APP_VERSION=0.1.0 docker compose build`

### 11.2 Copy the images into each worker's containerd

There's no registry yet (Harbor comes in phase 3), so you hand the images to containerd directly. The pods use `imagePullPolicy: IfNotPresent`, so the kubelet uses the local copy and never tries to pull.

```bash
docker save mini-status-hub/frontend:0.1.0 mini-status-hub/api:0.1.0 mini-status-hub/stats:0.1.0 \
  -o /tmp/msh-0.1.0.tar                           # ~250 MB

for w in rke2-worker-1 rke2-worker-2 rke2-worker-3; do
  echo "== $w"
  scp /tmp/msh-0.1.0.tar $w:/tmp/
  ssh $w 'sudo /var/lib/rancher/rke2/bin/ctr --address /run/k3s/containerd/containerd.sock \
            -n k8s.io images import /tmp/msh-0.1.0.tar && rm /tmp/msh-0.1.0.tar'
done
```

Check on any worker:

```bash
ssh rke2-worker-1 'sudo /var/lib/rancher/rke2/bin/crictl \
  --runtime-endpoint unix:///run/k3s/containerd/containerd.sock images | grep mini-status-hub'
# docker.io/mini-status-hub/api        0.1.0   ...
# docker.io/mini-status-hub/frontend   0.1.0   ...
# docker.io/mini-status-hub/stats      0.1.0   ...
```

- **`-n k8s.io`** is the containerd namespace the kubelet uses. Images imported anywhere else are invisible to Kubernetes.
- **`/run/k3s/containerd/containerd.sock`**: RKE2 runs its own containerd and shares k3s's socket path.
- `mini-status-hub/api:0.1.0` is stored as `docker.io/mini-status-hub/api:0.1.0`, which is exactly what the manifest's short name resolves to.
- Alternative: drop the tar into `/var/lib/rancher/rke2/agent/images/` and RKE2 imports it the next time `rke2-agent` starts.

### 11.3 Apply the manifests (laptop, repo root)

```bash
cd ..                                              # back to the repo root
kubectl apply -f k8s/phase2/00-namespace.yaml

# The DB password lives only in the cluster, never in git
kubectl -n mini-status-hub create secret generic postgres-credentials \
  --from-literal=password="$(openssl rand -hex 16)"

kubectl apply -f k8s/phase2/
kubectl -n mini-status-hub rollout status statefulset/postgres
kubectl -n mini-status-hub rollout status deploy/stats
kubectl -n mini-status-hub rollout status deploy/api
kubectl -n mini-status-hub rollout status deploy/frontend
```

What gets created:

| File | Objects |
|---|---|
| `00-namespace.yaml` | Namespace `mini-status-hub` |
| `10-postgres.yaml` | StatefulSet `postgres` with a 2 Gi PVC (`local-path`); Service `postgres-headless` (the pod's stable DNS identity); Service `postgres` (ClusterIP, used by clients) |
| `20-stats.yaml` | ServiceAccount, Role and RoleBinding (`list pods` in this namespace only); Deployment ×2; Service |
| `30-api.yaml` | Deployment ×2; Service |
| `40-frontend.yaml` | Deployment ×2; Service **NodePort 30080** |

### 11.4 Verify

```bash
kubectl -n mini-status-hub get pods -o wide        # pods spread over the workers, none on masters
kubectl -n mini-status-hub get pvc                 # data-postgres-0   Bound   2Gi   local-path

SKIP_OPENBAO=1 ./app/scripts/smoke-test.sh http://<WORKER1_EIP>:30080
```

Expected:

```
  [PASS] GET / (frontend page)              HTTP 200
  [PASS] GET /api/healthz                   HTTP 200
  [PASS] api -> stats reachable             api=api-6b87f47dc4-4g6hs stats=stats-56fd9db777-m7dxb
  [PASS] stats -> PostgreSQL                visitors=0
  [SKIP] stats -> OpenBao secret            SKIP_OPENBAO=1 (source=env)
  [PASS] visitor counter increments         1 -> 2
Kubernetes: {"namespace":"mini-status-hub","count":7}
RESULT: all checks passed
```

Open **http://\<WORKER1_EIP\>:30080** in your browser. NodePorts listen on every node, so any worker IP works. Compared with Phase 1:
- The **Kubernetes** card is green and the **Pods** table lists all 7 pods and their nodes.
- **Served by** shows pod names, and they change between refreshes as the Services load-balance.
- The **OpenBao** card is red (source `env`). That's expected: OpenBao arrives in phase 3, and phase 4 wires up Kubernetes auth.

### 11.5 Demo checks (good for the video)

```bash
# Self-healing: delete a pod, watch the Deployment replace it
kubectl -n mini-status-hub delete pod -l app.kubernetes.io/name=api --wait=false
kubectl -n mini-status-hub get pods -w

# The StatefulSet keeps its data: the counter survives the DB pod being recreated
curl -s http://<WORKER1_EIP>:30080/api/status | jq .stats.database.visitors
kubectl -n mini-status-hub delete pod postgres-0
kubectl -n mini-status-hub wait --for=condition=Ready pod/postgres-0 --timeout=120s
curl -s http://<WORKER1_EIP>:30080/api/status | jq .stats.database.visitors   # same number

# Scaling: watch the Pods table and "Served by" in the browser
kubectl -n mini-status-hub scale deploy/api --replicas=4

# The stats ServiceAccount can list pods, and nothing else
kubectl auth can-i list pods   -n mini-status-hub --as=system:serviceaccount:mini-status-hub:stats   # yes
kubectl auth can-i delete pods -n mini-status-hub --as=system:serviceaccount:mini-status-hub:stats   # no
kubectl auth can-i list pods   -n kube-system     --as=system:serviceaccount:mini-status-hub:stats   # no
```

Leave the app running. Phase 3 doesn't touch it, and phase 4 replaces these manifests with the Helm chart.

---

## Part 12: Why 2 masters is not HA (demo)

This makes the quorum problem visible on camera. It's safe: the cluster recovers when the master comes back.

```bash
# Laptop: watch the API in one terminal
while true; do date +%T; kubectl get nodes --request-timeout=3s 2>&1 | tail -n +2 | head -5; sleep 3; done
```

In the **EC2 console, stop `rke2-master-2`** (not master-1: your kubeconfig points at master-1).

What happens:
- Within a few seconds `kubectl` starts failing or timing out, **even though master-1 is still running**. etcd on master-1 is alone, 1 of 2 members isn't a majority, so etcd refuses writes and reads, and the API server goes unhealthy.
- **The app keeps serving** on `http://<WORKER1_EIP>:30080`. Running pods, kube-proxy rules and containerd don't need the control plane. Nothing can be *changed* though: no scheduling, no self-healing, no scaling.

On master-1 you can see it directly:

```bash
sudo journalctl -u rke2-server -n 30 --no-pager | grep -i -E 'quorum|leader|etcd'
```

**Start `rke2-master-2` again.** Its public IP changes, so update `~/.ssh/config`. etcd regains quorum and kubectl recovers within a minute or two.

> The lesson: with 2 masters, **either** one failing stops the control plane, so it's twice the failure surface of 1 master. Use 1, 3 or 5 servers.

---

## Adding a third master

This is the fix: one more t3.large (`rke2-master-3`, same security group, 50 GB gp3).

1. Run the [Part 3](#part-3-prepare-all-five-nodes) prep on it, and add its line to `/etc/hosts` on **all** nodes.
2. On master-1 and master-2, add `<MASTER3_PRIVATE_IP>` and `rke2-master-3` to `tls-san` in `/etc/rancher/rke2/config.yaml`, then restart them **one at a time**, waiting for `Ready` in between:
   `sudo systemctl restart rke2-server`
3. Install master-3 exactly like [Part 5](#part-5-join-master-2), with `node-name: rke2-master-3` and the extended `tls-san` list.
4. Verify that `etcdctl … member list -w table` shows **3** members.
5. Repeat the Part 12 demo: stop any one master. kubectl keeps working (as long as it isn't the one your kubeconfig points at), because 2 of 3 is still a majority.

---

## Backup and restore

All cluster state lives in etcd on the masters. RKE2 takes snapshots on the schedule set in `config.yaml` (every 6 h here).

```bash
# On a master
sudo rke2 etcd-snapshot list
sudo rke2 etcd-snapshot save --name manual-$(date +%Y%m%d-%H%M)
sudo rke2 etcd-snapshot delete <name>
```

Snapshots land in `/var/lib/rancher/rke2/server/db/snapshots/` on the same EBS volume as everything else. Copy them off-node: `scp rke2-master-1:/var/lib/rancher/rke2/server/db/snapshots/<name> ./backups/` (git-ignore that folder). Later enhancement: push them to S3 or MinIO with the `etcd-s3-*` options.

**Restore** (multi-server, per the [RKE2 docs](https://docs.rke2.io/datastore/backup_restore)):

```bash
# 1. Stop RKE2 on BOTH masters
sudo systemctl stop rke2-server                # on master-1 and master-2

# 2. master-1: reset the cluster to the snapshot (single-member etcd)
sudo rke2 server --cluster-reset \
  --cluster-reset-restore-path=/var/lib/rancher/rke2/server/db/snapshots/<name>
sudo systemctl start rke2-server

# 3. master-2: drop its old etcd data and rejoin
sudo rm -rf /var/lib/rancher/rke2/server/db
sudo systemctl start rke2-server
```

**Workers hold no cluster state.** If one dies, remove it and join a fresh one with Part 6. One catch here: local-path volumes on that node are gone too.

```bash
kubectl drain rke2-worker-2 --ignore-daemonsets --delete-emptydir-data
kubectl delete node rke2-worker-2
```

---

## Troubleshooting

| Symptom | Check | Usual cause |
|---|---|---|
| master-2 or a worker never appears | `sudo journalctl -u rke2-server` / `rke2-agent -n 50` on that node | Wrong token, wrong IP, or 9345 blocked |
| `connection refused` on join | `nc -zv <MASTER1_PRIVATE_IP> 9345` from the node | Self-referencing SG rule missing |
| master-2 fails with a config mismatch error | Diff both `config.yaml` files | `cni` / `ingress-controller` / CIDRs differ between servers |
| A node goes `NotReady` after joining | `kubectl describe node <node>` | Canal failing: check 8472/udp and the `rke2-canal` pod logs |
| Pods can't reach pods on other nodes | Part 8 pod-IP test | **UDP 8472 blocked** |
| `kubectl logs/exec` fails for pods on workers | `nc -zv <worker-ip> 10250` from master-1 | 10250 blocked |
| DNS works in some pods, not others | `kubectl exec <pod> -- nslookup kubernetes.default` | CoreDNS reachable only on its own node: cross-node traffic broken |
| Node flickers Ready/NotReady, or a duplicate node | `hostname` on every node | Two nodes share a hostname |
| `x509: certificate is valid for …` from the laptop | `openssl s_client -connect <MASTER1_EIP>:6443` | EIP missing from `tls-san` |
| kubectl times out from the laptop | `curl -k https://<MASTER1_EIP>:6443/healthz` | 6443 not open to your current IP (home IPs change) |
| App pods stuck `ErrImageNeverPulled` / `ErrImagePull` | `crictl images` on that worker | Image not imported on that node, or not into the `k8s.io` namespace |
| `exec format error` in app pods | `docker image inspect --format '{{.Architecture}}' mini-status-hub/api:0.1.0` | Built on Apple Silicon without `DOCKER_DEFAULT_PLATFORM=linux/amd64` |
| `data-postgres-0` PVC `Pending` | `kubectl get sc` | local-path not installed (Part 10) |
| Pods `Pending` with "untolerated taint" | `kubectl describe pod` | All workers down or full. Masters are tainted on purpose |
| kubectl dead after one master stops | etcd member count | Expected with 2 masters: see Part 12 |

From a node:

```bash
sudo systemctl status rke2-server            # or rke2-agent
sudo journalctl -u rke2-agent -f
nc -zv <MASTER1_PRIVATE_IP> 9345
nc -zv <MASTER1_PRIVATE_IP> 6443
```

From master-1:

```bash
sudo journalctl -u rke2-server -n 200 --no-pager
kubectl describe node <node-name>
kubectl get events -A --sort-by=.lastTimestamp | tail -20
echo | openssl s_client -connect 127.0.0.1:6443 2>/dev/null \
  | openssl x509 -noout -text | grep -A1 "Subject Alternative Name"
```

Remove a node completely:

```bash
kubectl drain <node> --ignore-daemonsets --delete-emptydir-data   # laptop / master
kubectl delete node <node>
sudo /usr/local/bin/rke2-uninstall.sh                             # on a master
sudo /usr/local/bin/rke2-agent-uninstall.sh                       # on a worker
```

---

## Build order (checklist)

1. ☐ Security group `rke2-nodes`: your-IP rules plus the self-referencing rule
2. ☐ Launch 5 × t3.large Ubuntu 24.04 x86; allocate and associate 2 EIPs (master-1, worker-1)
3. ☐ Fill in the IP table; add the `~/.ssh/config` entries
4. ☐ Part 3 prep on all 5 (parallel tabs)
5. ☐ master-1: install, `Ready`, save the token
6. ☐ master-2: join, both `Ready`, **etcd 2 members**
7. ☐ Workers one at a time; label them; `ingress-ready=true` on worker-1
8. ☐ **Cross-node networking test** (the real validation)
9. ☐ Laptop kubectl via `<MASTER1_EIP>`
10. ☐ local-path StorageClass (default)
11. ☐ Import the images, apply `k8s/phase2/`, smoke test passes, UI in the browser
12. ☐ Part 12 quorum demo (optional)

---

## Reference

### Key paths

| Path | Contents |
|---|---|
| `/etc/rancher/rke2/config.yaml` | Node configuration |
| `/etc/rancher/rke2/rke2.yaml` | Admin kubeconfig (masters) |
| `/etc/rancher/rke2/registries.yaml` | Registry mirrors/auth: Harbor goes here in phase 3 |
| `/var/lib/rancher/rke2/bin/` | `kubectl`, `crictl`, `ctr` |
| `/var/lib/rancher/rke2/server/node-token` | Join token (masters) |
| `/var/lib/rancher/rke2/server/db/snapshots/` | etcd snapshots (masters) |
| `/var/lib/rancher/rke2/server/manifests/` | Auto-applied manifests (masters) |
| `/var/lib/rancher/rke2/agent/images/` | Image tarballs auto-imported at start |
| `/run/k3s/containerd/containerd.sock` | RKE2's containerd socket |
| `/opt/local-path-provisioner/` | local-path PV data |

### Default network ranges

| Range | Default | Purpose |
|---|---|---|
| Cluster CIDR | `10.42.0.0/16` | Pod IPs |
| Service CIDR | `10.43.0.0/16` | ClusterIP Service IPs |
| Cluster DNS | `10.43.0.10` | CoreDNS |
| Cluster domain | `cluster.local` | Internal DNS suffix |

The default AWS VPC is `172.31.0.0/16`, so there's no overlap. If your VPC uses `10.42.x` or `10.43.x`, set `cluster-cidr` and `service-cidr` in **both** masters' `config.yaml` before the first start.

### systemd units

| Node type | Unit |
|---|---|
| Server (master) | `rke2-server.service` |
| Agent (worker) | `rke2-agent.service` |

### Official documentation

- [RKE2 documentation](https://docs.rke2.io)
- [Requirements and ports](https://docs.rke2.io/install/requirements)
- [High availability](https://docs.rke2.io/install/ha)
- [Server configuration reference](https://docs.rke2.io/reference/server_config)
- [Backup and restore](https://docs.rke2.io/datastore/backup_restore)
- [RKE2 v1.36.4+rke2r1 release notes](https://github.com/rancher/rke2/releases/tag/v1.36.4%2Brke2r1)
- [local-path-provisioner](https://github.com/rancher/local-path-provisioner)

---

**Next:** Phase 3, the platform layer with Helm (Traefik, MetalLB, OpenBao, Harbor, Jenkins).
