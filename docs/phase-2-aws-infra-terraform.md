# Phase 2: AWS infrastructure with Terraform

> **Verified configuration**
> Terraform `>= 1.9` (tested with 1.14.8) · AWS provider `6.72.0` · Ubuntu 24.04 LTS amd64 · region `us-east-1`

In this phase Terraform builds everything the cluster runs on: the network, the firewall rules, five EC2 "on-prem VMs" and two Elastic IPs. You run every command yourself; nothing is applied for you.

The code is in [terraform-aws/](../terraform-aws/): reusable **modules** plus one **environment** (`dev`) that holds all the values. Before this guide was written, the code passed `terraform fmt`, `terraform validate` and an offline `terraform test` (a mocked AWS provider applies the whole stack and checks the outputs and safety rules, with no account needed), and a full `apply` on real AWS (eu-west-3): 20 resources created, no drift on a second `plan`, all five nodes reachable over SSH with the right hostnames, `/etc/hosts`, Ubuntu 24.04, 2 vCPU / 8 GB / 50 GB encrypted gp3, IMDSv2 only, internet access and node-to-node traffic, and the hostname kept after a reboot.

---

## Table of contents

- [What gets created](#what-gets-created)
- [Code layout](#code-layout)
- [Step 1: Install the tools](#step-1-install-the-tools)
- [Step 2: AWS credentials and account checks](#step-2-aws-credentials-and-account-checks)
- [Step 3: Create your SSH key](#step-3-create-your-ssh-key)
- [Step 4: Set your values (terraform.tfvars)](#step-4-set-your-values-terraformtfvars)
- [Step 5: Init, validate and test](#step-5-init-validate-and-test)
- [Step 6: Plan and apply](#step-6-plan-and-apply)
- [Step 7: SSH config and first login](#step-7-ssh-config-and-first-login)
- [Step 8: Verify](#step-8-verify)
- [Step 9: Stop, start and destroy](#step-9-stop-start-and-destroy)
- [Changing things later](#changing-things-later)
- [Troubleshooting](#troubleshooting)
- [Reference](#reference)

---

## What gets created

```
                         Internet
                            │
                   ┌────────┴────────┐
                   │ Internet gateway│
                   └────────┬────────┘
  VPC 10.10.0.0/16          │   route 0.0.0.0/0 → IGW
  ┌─────────────────────────┴──────────────────────────────────────────────┐
  │ public subnet 10.10.1.0/24 (us-east-1a)                                │
  │                                                                        │
  │  rke2-master-1  10.10.1.11  [EIP]   SG: cluster                        │
  │  rke2-master-2  10.10.1.12          SG: cluster                        │
  │  rke2-worker-1  10.10.1.21  [EIP]   SG: cluster                        │
  │  rke2-worker-2  10.10.1.22          SG: cluster                        │
  │  rke2-worker-3  10.10.1.23          SG: cluster                        │
  └────────────────────────────────────────────────────────────────────────┘
```

| Resource | Count | Details |
|---|---|---|
| VPC | 1 | `10.10.0.0/16`, DNS hostnames on. Doesn't overlap RKE2's pod (`10.42.0.0/16`) or service (`10.43.0.0/16`) ranges |
| Internet gateway + route table | 1 + 1 | Default route to the internet |
| Public subnet | 1 | `10.10.1.0/24`; instances get a public IP automatically |
| Default security group | 1 | **Locked down** (no rules) so nothing lands in it by accident |
| Security group | 1 | `cluster`, attached to every node, 5 rules (see below) |
| Key pair | 1 | **Your** public key; the private key never leaves your laptop |
| EC2 instances | 5 | Ubuntu 24.04, t3.large, 50 GB gp3 **encrypted**, IMDSv2 only, fixed private IPs |
| Elastic IPs | 2 | `rke2-master-1` (kubectl endpoint) and `rke2-worker-1` (web entry point) |

**20 resources** in total with one admin IP.

### Security group (simple, for a learning lab)

One group, `onprem-devops-dev-cluster`, on every node:

| Inbound rule | From | Ports |
|---|---|---|
| All traffic | **The group itself** (node to node) | All: RKE2 9345, API 6443, etcd 2379-2381, kubelet 10250, Canal VXLAN 8472/udp, NodePorts, … |
| All traffic | **Your IP** (`admin_cidrs`) | All: SSH, Kubernetes API, NodePorts, anything you want to try |
| HTTP, HTTPS | `public_ingress_cidrs` (default: the internet) | 80, 443 |

Outbound: everything (package installs, image pulls, Let's Encrypt, GitHub).

So from your laptop every port is open, and the rest of the internet sees only 80/443. Opening *every* port to the whole internet is deliberately not possible (Terraform refuses `0.0.0.0/0` in `admin_cidrs`): the Kubernetes API, etcd, the kubelet and later OpenBao would face automated scanners within minutes.

Why 80/443 are open to the internet: from Phase 9 on, GitHub-hosted Actions runners push images to Harbor, and Let's Encrypt needs to reach you. Admin UIs (Argo CD, OpenBao, Headlamp) are locked to your IP inside Traefik instead. While you only build the cluster, you can set `public_ingress_cidrs` to your IP too.

### What cloud-init does on each node

Only two things, at first boot (template: [cloud-init.yaml.tftpl](../terraform-aws/modules/ec2/templates/cloud-init.yaml.tftpl)):
1. Sets the **hostname** to the node name (`rke2-master-1`, …), which becomes the Kubernetes node name.
2. Appends all five nodes to **`/etc/hosts`**, so every node resolves every other node by name.

The OS prep and the RKE2 install stay manual, in Phase 3, so you can see each step.

---

## Code layout

```
terraform-aws/
├── modules/
│   ├── vpc/               VPC, IGW, public subnets, route table, locked default SG
│   ├── security-groups/   the cluster security group and its rules
│   ├── key-pair/          registers your public key
│   ├── ec2/               instances (for_each over a map) + cloud-init template
│   └── elastic-ip/        EIPs for selected nodes
└── environments/
    └── dev/
        ├── versions.tf            Terraform + provider versions, local state
        ├── providers.tf           AWS provider, default tags on every resource
        ├── main.tf                wires the modules together
        ├── variables.tf           every input, with validation
        ├── outputs.tf             IPs, SSH config, /etc/hosts block
        ├── terraform.tfvars.example   copy to terraform.tfvars (git-ignored)
        ├── .terraform.lock.hcl    exact provider version (committed)
        └── tests/infra.tftest.hcl offline tests (mocked AWS)
```

To add another environment later (say `prod`), copy `environments/dev` to `environments/prod` and change its `terraform.tfvars`. The modules stay shared.

---

## Step 1: Install the tools

On your laptop (Ubuntu/Debian; for macOS use `brew install terraform awscli jq`).

**Terraform** (HashiCorp's apt repository):

```bash
sudo apt-get update && sudo apt-get install -y gnupg software-properties-common curl jq
wget -O- https://apt.releases.hashicorp.com/gpg | sudo gpg --dearmor -o /usr/share/keyrings/hashicorp-archive-keyring.gpg
echo "deb [signed-by=/usr/share/keyrings/hashicorp-archive-keyring.gpg] https://apt.releases.hashicorp.com $(lsb_release -cs) main" \
  | sudo tee /etc/apt/sources.list.d/hashicorp.list
sudo apt-get update && sudo apt-get install -y terraform
terraform version          # v1.9 or newer
```

**AWS CLI v2:**

```bash
curl -s "https://awscli.amazonaws.com/awscli-exe-linux-x86_64.zip" -o /tmp/awscliv2.zip
unzip -q /tmp/awscliv2.zip -d /tmp && sudo /tmp/aws/install --update
aws --version              # aws-cli/2.x
```

---

## Step 2: AWS credentials and account checks

Use an IAM user or SSO role that can manage **EC2/VPC** and read **SSM parameters** (`ssm:GetParameter`, used to look up the Ubuntu AMI). On a personal lab account, `AdministratorAccess` is the simple choice. Don't use the root user.

```bash
aws configure                     # or: aws configure --profile onprem  /  aws sso login --profile onprem
aws sts get-caller-identity       # shows your account and user/role: credentials work
```

If you use a named profile, set `aws_profile = "onprem"` in `terraform.tfvars` (Step 4), or `export AWS_PROFILE=onprem`.

**Two account limits that break new accounts** (check once):

```bash
# 1. vCPU quota for on-demand standard instances: you need at least 10 (5 x t3.large x 2 vCPU)
aws service-quotas get-service-quota --service-code ec2 --quota-code L-1216C47A \
  --region us-east-1 --query 'Quota.Value'

# 2. Elastic IPs per region: default 5, you need 2 free
aws ec2 describe-addresses --region us-east-1 --query 'length(Addresses)'
```

If the vCPU quota is below 10, request an increase in **Service Quotas → Amazon EC2 → Running On-Demand Standard instances** (it usually takes minutes to hours).

Also check that t3.large is offered in your chosen availability zone:

```bash
aws ec2 describe-instance-type-offerings --region us-east-1 --location-type availability-zone \
  --filters Name=instance-type,Values=t3.large --query 'InstanceTypeOfferings[].Location' --output text
```

---

## Step 3: Create your SSH key

A dedicated key for this project:

```bash
ssh-keygen -t ed25519 -f ~/.ssh/onprem-rke2 -C onprem-rke2
ls ~/.ssh/onprem-rke2 ~/.ssh/onprem-rke2.pub
```

Terraform only reads `~/.ssh/onprem-rke2.pub` (the public half). The private key stays on your laptop and never enters Terraform state.

---

## Step 4: Set your values (terraform.tfvars)

```bash
cd terraform-aws/environments/dev
cp terraform.tfvars.example terraform.tfvars
curl -s https://checkip.amazonaws.com          # your public IP
```

Edit `terraform.tfvars`. You must change at least `admin_cidrs`:

| Variable | Set to | Notes |
|---|---|---|
| `aws_region` | `us-east-1` (or yours) | If you change it, also change `availability_zone` below |
| `aws_profile` | `null` or your profile name | |
| `public_subnets` | keep `10.10.1.0/24` in `us-east-1a` | AZ must offer t3.large (Step 2) |
| `admin_cidrs` | `["<your IP>/32"]` | **Required.** Gets all traffic to every node. Terraform refuses `0.0.0.0/0` and the example IP |
| `public_ingress_cidrs` | `["0.0.0.0/0"]` | HTTP/HTTPS to Traefik |
| `key_name`, `ssh_public_key_path` | `onprem-rke2`, `~/.ssh/onprem-rke2.pub` | From Step 3 |
| `nodes` | keep the 5 defaults | Names, sizes and fixed private IPs; the later guides use these IPs |
| `elastic_ip_nodes` | `["rke2-master-1", "rke2-worker-1"]` | |

`terraform.tfvars` is git-ignored (it has your IP); only the `.example` is committed.

---

## Step 5: Init, validate and test

```bash
terraform init          # downloads the AWS provider at the version in .terraform.lock.hcl (6.72.0)
terraform fmt -check -recursive ../..
terraform validate      # Success! The configuration is valid.
terraform test          # offline: mocked AWS, nothing is created
```

Expected test result:

```
tests/infra.tftest.hcl... in progress
  run "full_stack"... pass
  run "rejects_ssh_open_to_world"... pass
  run "rejects_unknown_eip_node"... pass
  run "rejects_duplicate_private_ip"... pass
tests/infra.tftest.hcl... tearing down
tests/infra.tftest.hcl... pass

Success! 4 passed, 0 failed.
```

What the tests check:
- **full_stack**: 5 nodes, 2 masters, the fixed private IPs, EIPs only on master-1 and worker-1, the SSH config and `/etc/hosts` outputs, and the AMI lookup.
- **rejects_…**: Terraform refuses SSH open to the world, an EIP for a node that doesn't exist, and two nodes with the same private IP.

---

## Step 6: Plan and apply

```bash
terraform plan -out=tfplan
```

Read the plan before applying. Expect:

```
Plan: 20 to add, 0 to change, 0 to destroy.
```

Spot-check a few lines in the plan: the five `aws_instance` names, `instance_type = "t3.large"`, `private_ip = "10.10.1.11"` and so on, and the security-group rules with **your** IP.

```bash
terraform apply tfplan
```

Takes about 1–2 minutes. Then:

```bash
terraform output
```

```
master1_eip = "54.x.x.x"
worker1_eip = "3.x.x.x"
nodes = {
  "rke2-master-1" = { elastic_ip = true,  private_ip = "10.10.1.11", public_ip = "54.x.x.x", role = "master", ... }
  "rke2-master-2" = { elastic_ip = false, private_ip = "10.10.1.12", public_ip = "18.x.x.x", role = "master", ... }
  ...
}
etc_hosts = <<EOT
10.10.1.11 rke2-master-1
...
EOT
```

Note the two Elastic IPs. Later guides call them **`<MASTER1_EIP>`** and **`<WORKER1_EIP>`**:

```bash
terraform output -raw master1_eip
terraform output -raw worker1_eip
```

---

## Step 7: SSH config and first login

Terraform generates an SSH config for all five nodes. Keep it in its own file and include it from your main config, so it can be regenerated without touching anything else:

```bash
terraform output -raw ssh_config > ~/.ssh/onprem-rke2.config
chmod 600 ~/.ssh/onprem-rke2.config

# One time: add an Include line at the TOP of ~/.ssh/config (it must come before any Host block)
touch ~/.ssh/config
if ! grep -q 'onprem-rke2.config' ~/.ssh/config; then
  { printf 'Include ~/.ssh/onprem-rke2.config\n\n'; cat ~/.ssh/config; } > ~/.ssh/config.new
  mv ~/.ssh/config.new ~/.ssh/config
fi
chmod 600 ~/.ssh/config
head -3 ~/.ssh/config
```

The generated file looks like this:

```
Host rke2-master-1
  HostName 54.x.x.x
...
Host rke2-master-1 rke2-master-2 rke2-worker-1 rke2-worker-2 rke2-worker-3
  User ubuntu
  IdentityFile /home/you/.ssh/onprem-rke2
  IdentitiesOnly yes
  StrictHostKeyChecking accept-new
```

`IdentitiesOnly yes` makes SSH use only this key, even if your main config sets other keys. `accept-new` trusts each node's host key the first time without a prompt and still alerts you if it ever changes.

Log in (wait about a minute after `apply` for the instances to boot):

```bash
ssh rke2-master-1
```

---

## Step 8: Verify

**On each node** (cloud-init finished, hostname and hosts file correct):

```bash
for n in rke2-master-1 rke2-master-2 rke2-worker-1 rke2-worker-2 rke2-worker-3; do
  echo "== $n"; ssh $n 'hostname; cloud-init status; getent hosts rke2-worker-3'
done
```

Expected for each node: its own name, `status: done`, and `10.10.1.23   rke2-worker-3`.

**Node-to-node traffic** (proves the self-referencing security-group rule):

```bash
ssh rke2-worker-3 'ping -c 2 rke2-master-1'
```

**From AWS** (all five running, with the right IPs):

```bash
aws ec2 describe-instances --region us-east-1 \
  --filters "Name=tag:Project,Values=onprem-devops" "Name=instance-state-name,Values=running" \
  --query 'Reservations[].Instances[].[Tags[?Key==`Name`]|[0].Value, InstanceType, PrivateIpAddress, PublicIpAddress, State.Name]' \
  --output table
```

**Security from the outside:** port 22 answers from your IP. If you can, try from another network (phone hotspot) and confirm SSH times out:

```bash
nc -zv -w 3 $(terraform output -raw master1_eip) 22
```

**Terraform agrees with AWS** (no drift):

```bash
terraform plan        # No changes. Your infrastructure matches the configuration.
```

✅ The infrastructure is ready. Continue with [Phase 3: RKE2 cluster](phase-3-rke2-cluster.md).

---

## Step 9: Stop, start and destroy

Five t3.large instances cost about **$10/day** (us-east-1) while running. Stopped instances cost only storage (~250 GB gp3 ≈ $0.65/day) and the Elastic IPs ($0.005/hr each).

**Stop everything** (the cluster survives; RKE2 starts again on boot):

```bash
IDS=$(terraform output -json nodes | jq -r '.[].id' | xargs)
aws ec2 stop-instances --instance-ids $IDS
```

**Start again:**

```bash
aws ec2 start-instances --instance-ids $IDS
aws ec2 wait instance-running --instance-ids $IDS

# Nodes without an EIP got new public IPs: refresh Terraform's view and the SSH config
terraform apply -refresh-only -auto-approve
terraform output -raw ssh_config > ~/.ssh/onprem-rke2.config
```

The EIPs (master-1 and worker-1) never change, so your kubeconfig and DNS records keep working.

**Destroy everything** (all data on the nodes is lost):

```bash
terraform plan -destroy        # expect: Plan: 0 to add, 0 to change, 20 to destroy.
terraform destroy
```

Afterwards, delete the old host keys so a rebuilt node isn't rejected: `ssh-keygen -R <ip>` for each public IP, or simply recreate the SSH config in Step 7.

---

## Changing things later

| Change | How | Effect |
|---|---|---|
| Your home IP changed | Update `admin_cidrs`, `terraform apply` | Only the security-group rule is replaced; nodes untouched |
| Open/close HTTP to the world | Change `public_ingress_cidrs`, `terraform apply` | Rules only |
| Add a third master | Add `rke2-master-3` (10.10.1.13) to `nodes`, `terraform apply` | One new instance; see Phase 3 "Adding a third master" |
| Bigger workers | Change `instance_type`, `terraform apply` | AWS stops, resizes and starts that instance (same disk and IPs) |
| Newer Ubuntu AMI | Not automatic: `ami` changes are ignored so nodes are never replaced by surprise. Rebuild a node deliberately with `terraform apply -replace='module.ec2.aws_instance.this["rke2-worker-3"]'` | That node is recreated (data on it is lost) |

Always run `terraform plan` first and read the "to add / to change / to destroy" line.

---

## Troubleshooting

| Symptom | Cause / fix |
|---|---|
| `Set admin_cidrs to your own public IP` | You kept the example or used `0.0.0.0/0`. Use `curl -s https://checkip.amazonaws.com`/32 |
| `no file exists at "~/.ssh/onprem-rke2.pub"` | Step 3 skipped, or a different path: fix `ssh_public_key_path` |
| `No valid credential sources found` / `ExpiredToken` | Run `aws configure` / `aws sso login`, check `aws sts get-caller-identity`, and `aws_profile` |
| `UnauthorizedOperation` / `AccessDenied` on `ssm:GetParameter` | Your IAM identity lacks EC2/VPC or SSM read permissions |
| `InvalidKeyPair.Duplicate` | A key named `onprem-rke2` already exists in this region: delete it in EC2 → Key pairs, or change `key_name` |
| `VcpuLimitExceeded` | vCPU quota below 10: request an increase (Step 2) |
| `AddressLimitExceeded` | Already 5 Elastic IPs in the region: release unused ones |
| `Unsupported: ... t3.large is not supported in your requested Availability Zone` | Pick another AZ from the Step 2 offering check, in `public_subnets` |
| `ssh: connect ... Connection timed out` | Your IP changed (update `admin_cidrs` + apply), the instance is still booting, or you're on a network that blocks outbound 22 |
| `Permission denied (publickey)` | Wrong key: check `IdentityFile` in `~/.ssh/onprem-rke2.config`, and that the `Include` line is at the top of `~/.ssh/config` |
| `REMOTE HOST IDENTIFICATION HAS CHANGED` | The IP now belongs to a rebuilt node: `ssh-keygen -R <ip>` |
| Hostname is `ip-10-10-1-x` | cloud-init didn't finish or failed: `cloud-init status --long`, `sudo tail -50 /var/log/cloud-init-output.log` |
| `Error acquiring the state lock` | A previous run was interrupted. If no other `terraform` is running: `terraform force-unlock <ID>` |
| Lost `terraform.tfstate` | Terraform no longer knows the resources. Delete them in the console (filter by tag `Project=onprem-devops`), or `terraform import` them. Back up the state file |

---

## Reference

### Inputs (environments/dev/variables.tf)

| Variable | Default | Description |
|---|---|---|
| `aws_region` | (required) | Region |
| `aws_profile` | `null` | AWS CLI profile |
| `project`, `environment` | `onprem-devops`, `dev` | Names and tags (`onprem-devops-dev-*`) |
| `name_prefix` | `null` | Override the name prefix, e.g. `"test"` gives `test-vpc`, `test-cluster`, … (for a throwaway test stack) |
| `vpc_cidr` | `10.10.0.0/16` | VPC range |
| `public_subnets` | (required) | `{ name = { cidr, availability_zone } }` |
| `admin_cidrs` | (required) | Your IP(s): all traffic to every node |
| `public_ingress_cidrs` | `["0.0.0.0/0"]` | Who reaches 80/443 |
| `key_name` | `onprem-rke2` | Key pair name in AWS |
| `ssh_public_key_path` | `~/.ssh/onprem-rke2.pub` | Your public key |
| `ami_id` | `""` | Empty = latest Ubuntu 24.04 amd64 (Canonical SSM parameter) |
| `nodes` | (required) | `{ name = { role, instance_type, subnet, private_ip, root_volume_size } }` |
| `elastic_ip_nodes` | `["rke2-master-1", "rke2-worker-1"]` | Nodes with a fixed public IP |

### Outputs

| Output | Use |
|---|---|
| `master1_eip` | `<MASTER1_EIP>`: kubectl endpoint, SSH |
| `worker1_eip` | `<WORKER1_EIP>`: DNS records point here (Phase 4) |
| `nodes` | Every node's role, private/public IP, instance ID |
| `ssh_config` | `terraform output -raw ssh_config > ~/.ssh/onprem-rke2.config` |
| `etc_hosts` | The hosts block cloud-init wrote on every node |
| `vpc_id`, `security_group_id`, `ami_id` | For the console and debugging |

### Tags on every resource

`Project=onprem-devops`, `Environment=dev`, `ManagedBy=terraform`, `Repository=OnPrem-DevOps-Project/terraform-aws`. In the console, **Resource Groups → Tag Editor** with `Project=onprem-devops` lists everything this phase created, and the billing console can filter costs by these tags.

### State

State is in `terraform-aws/environments/dev/terraform.tfstate` on your laptop and is **git-ignored**. It contains resource IDs and IPs, not your private key. Back it up; for team use, move to an S3 backend with `use_lockfile = true`.

---

**Next:** [Phase 3](phase-3-rke2-cluster.md), installing RKE2 on these five nodes.
