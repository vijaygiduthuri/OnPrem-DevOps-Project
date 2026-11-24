# Phase 2: AWS infrastructure with Terraform

Terraform creates the network and five Ubuntu 24.04 VMs for the cluster.

**What you get:** 1 VPC, 1 public subnet, 1 security group, 5 × t3.large (50 GB gp3), 2 Elastic IPs: **20 resources**.

| Node | Private IP | Elastic IP |
|---|---|---|
| rke2-master-1 | 10.10.1.11 | yes |
| rke2-master-2 | 10.10.1.12 | |
| rke2-worker-1 | 10.10.1.21 | yes |
| rke2-worker-2 | 10.10.1.22 | |
| rke2-worker-3 | 10.10.1.23 | |

```mermaid
flowchart LR
    you(["👩‍💻 You<br/>terraform apply"]):::person
    tf["Terraform<br/>terraform-aws/"]:::infra
    net(["🌐 Internet"]):::person

    subgraph AWS["AWS · VPC 10.10.0.0/16"]
        igw["Internet gateway<br/>+ route table"]:::infra
        subgraph SUB["Subnet 10.10.1.0/24"]
            subgraph M["Masters"]
                m1["rke2-master-1<br/>10.10.1.11 · Elastic IP"]:::platform
                m2["rke2-master-2<br/>10.10.1.12"]:::platform
            end
            subgraph W["Workers"]
                w1["rke2-worker-1<br/>10.10.1.21 · Elastic IP"]:::app
                w2["rke2-worker-2<br/>10.10.1.22"]:::app
                w3["rke2-worker-3<br/>10.10.1.23"]:::app
            end
        end
    end

    you --> tf
    tf -- "creates" --> AWS
    net --> igw
    igw --> SUB

    style AWS fill:#FF99001A,stroke:#FF9900
    style SUB fill:#37474F1A,stroke:#37474F
    style M   fill:#5E35B11A,stroke:#5E35B1
    style W   fill:#2E7D321A,stroke:#2E7D32

    classDef person   fill:#FFE0B2,stroke:#E65100,color:#1a1a1a
    classDef github   fill:#C5CAE9,stroke:#283593,color:#1a1a1a
    classDef dns      fill:#FFF59D,stroke:#F9A825,color:#1a1a1a
    classDef infra    fill:#CFD8DC,stroke:#37474F,color:#1a1a1a
    classDef edge     fill:#B2EBF2,stroke:#00838F,color:#1a1a1a
    classDef platform fill:#D1C4E9,stroke:#4527A0,color:#1a1a1a
    classDef secret   fill:#F8BBD0,stroke:#AD1457,color:#1a1a1a
    classDef app      fill:#C8E6C9,stroke:#2E7D32,color:#1a1a1a
```

**Security group:** all traffic between the nodes, all traffic from your IP, ports 80/443 from the internet.

**Cost:** about $10/day while running. Destroy or stop when not in use.

---

## 1. Prerequisites

```bash
terraform version                 # >= 1.9
aws --version                     # AWS CLI v2
aws sts get-caller-identity       # credentials work
```

Create the SSH key:

```bash
ssh-keygen -t ed25519 -f ~/.ssh/onprem-rke2 -C onprem-rke2
```

---

## 2. Configure

```bash
cd terraform-aws/environments/dev
cp terraform.tfvars.example terraform.tfvars
curl -s https://checkip.amazonaws.com        # your public IP
```

Edit `terraform.tfvars`:

```hcl
aws_region  = "us-east-1"
admin_cidrs = ["<YOUR_IP>/32"]

public_subnets = {
  public-a = { cidr = "10.10.1.0/24", availability_zone = "us-east-1a" }
}
```

Everything else can stay as it is.

---

## 3. Create

```bash
terraform init
terraform validate
terraform plan -out=tfplan        # expect: Plan: 20 to add, 0 to change, 0 to destroy
terraform apply tfplan
```

---

## 4. Outputs

```bash
terraform output                       # everything
terraform output nodes                 # all nodes with IPs
terraform output -raw master1_eip      # <MASTER1_EIP>  (kubectl endpoint)
terraform output -raw worker1_eip      # <WORKER1_EIP>  (DNS records point here)
```

---

## 5. SSH

```bash
terraform output -raw ssh_config > ~/.ssh/onprem-rke2.config

# one time: include it at the top of ~/.ssh/config
touch ~/.ssh/config
if ! grep -q 'onprem-rke2.config' ~/.ssh/config; then
  { printf 'Include ~/.ssh/onprem-rke2.config\n\n'; cat ~/.ssh/config; } > ~/.ssh/config.new
  mv ~/.ssh/config.new ~/.ssh/config
fi
chmod 600 ~/.ssh/config

ssh rke2-master-1
```

---

## 6. Verify

```bash
for n in rke2-master-1 rke2-master-2 rke2-worker-1 rke2-worker-2 rke2-worker-3; do
  ssh $n 'echo "$(hostname): $(cloud-init status)"'
done
```

Expected: each node prints its own name and `status: done`.

```bash
ssh rke2-worker-3 'ping -c 2 rke2-master-1'      # node-to-node works
terraform plan                                   # No changes
```

✅ Done. Continue with [Phase 3: RKE2 cluster](phase-3-rke2-cluster.md).

---

## 7. Stop / start (save money)

```bash
IDS=$(terraform output -json nodes | jq -r '.[].id' | xargs)

aws ec2 stop-instances  --instance-ids $IDS
aws ec2 start-instances --instance-ids $IDS

# after start: nodes without an Elastic IP have new public IPs
terraform apply -refresh-only -auto-approve
terraform output -raw ssh_config > ~/.ssh/onprem-rke2.config
```

---

## 8. Destroy

```bash
terraform plan -destroy          # expect: 20 to destroy
terraform destroy
```

---

## Useful Terraform commands

| Command | What it does |
|---|---|
| `terraform init` | Download providers, set up the folder (run once, or after changing modules/providers) |
| `terraform init -upgrade` | Upgrade providers within the allowed version range |
| `terraform fmt -recursive` | Format all `.tf` files |
| `terraform validate` | Check syntax and references |
| `terraform test` | Run the offline tests (mocked AWS, nothing created) |
| `terraform plan` | Show what would change |
| `terraform plan -out=tfplan` | Save the plan to apply exactly that |
| `terraform apply tfplan` | Apply a saved plan |
| `terraform apply` | Plan and apply (asks for confirmation) |
| `terraform apply -refresh-only` | Update state from AWS without changing anything (e.g. new public IPs) |
| `terraform output` | Show all outputs |
| `terraform output -raw <name>` | One output as plain text (for scripts) |
| `terraform output -json` | All outputs as JSON |
| `terraform state list` | List all resources Terraform manages |
| `terraform state show '<address>'` | Details of one resource, e.g. `'module.ec2.aws_instance.this["rke2-master-1"]'` |
| `terraform apply -replace='<address>'` | Recreate one resource (e.g. a broken node) |
| `terraform plan -target='<address>'` | Plan only one resource (use sparingly) |
| `terraform destroy` | Delete everything |
| `terraform destroy -target='<address>'` | Delete one resource |
| `terraform workspace list / new / select` | Separate state for a test stack |
| `terraform force-unlock <ID>` | Remove a stuck state lock (only if no other run is active) |
| `terraform providers` | Show providers in use |
| `terraform version` | Terraform and provider versions |

---

## Common changes

| Change | Edit in `terraform.tfvars`, then `terraform apply` |
|---|---|
| Your IP changed | `admin_cidrs` |
| Bigger instances | `instance_type` of a node |
| Elastic IP on more nodes | `elastic_ip_nodes` |
| Add a third master | add `rke2-master-3` (10.10.1.13) to `nodes` |
| Test stack with other names | `name_prefix = "test"` (use a separate workspace) |

---

## Troubleshooting

| Error | Fix |
|---|---|
| `Set admin_cidrs to your own public IP` | Put your IP in `admin_cidrs` |
| `no file exists at "~/.ssh/onprem-rke2.pub"` | Create the SSH key (step 1) |
| `No valid credential sources found` | `aws configure` |
| `VcpuLimitExceeded` / `AddressLimitExceeded` / `VpcLimitExceeded` | Region quota full: use another region or free up resources |
| `InvalidKeyPair.Duplicate` | Key `onprem-rke2` already exists in the region: delete it or change `key_name` |
| SSH timeout | Your IP changed (`admin_cidrs`), or the node is still booting |
| `REMOTE HOST IDENTIFICATION HAS CHANGED` | `ssh-keygen -R <ip>` |
| `Error acquiring the state lock` | `terraform force-unlock <ID>` |

---

**Files:** modules in `terraform-aws/modules/` (vpc, security-groups, key-pair, ec2, elastic-ip), values in `terraform-aws/environments/dev/`. State (`terraform.tfstate`) and `terraform.tfvars` stay on your laptop and are git-ignored.
