# All values are set in terraform.tfvars (copy terraform.tfvars.example).

# ---------------------------------------------------------------- general
variable "aws_region" {
  description = "AWS region to deploy into."
  type        = string
}

variable "aws_profile" {
  description = "AWS CLI profile to use (null = default credential chain)."
  type        = string
  default     = null
}

variable "project" {
  description = "Project name, used in resource names and tags."
  type        = string
  default     = "onprem-devops"
}

variable "name_prefix" {
  description = "Override the resource name prefix (default: <project>-<environment>). E.g. \"test\" gives test-vpc, test-cluster, ..."
  type        = string
  default     = null
}

variable "environment" {
  description = "Environment name, used in resource names and tags."
  type        = string
  default     = "dev"
}

# ---------------------------------------------------------------- network
variable "vpc_cidr" {
  description = "VPC CIDR. Must not overlap RKE2's 10.42.0.0/16 (pods) or 10.43.0.0/16 (services)."
  type        = string
  default     = "10.10.0.0/16"
}

variable "public_subnets" {
  description = "Public subnets keyed by name."
  type = map(object({
    cidr              = string
    availability_zone = string
  }))
}

# ---------------------------------------------------------------- access
variable "admin_cidrs" {
  description = "Your public IP(s) as /32 CIDRs: these get ALL traffic to every node (SSH, API, NodePorts, ...)."
  type        = list(string)

  validation {
    condition     = length(var.admin_cidrs) > 0 && !contains(var.admin_cidrs, "0.0.0.0/0") && !contains(var.admin_cidrs, "203.0.113.10/32")
    error_message = "Set admin_cidrs to your own public IP (curl -s https://checkip.amazonaws.com)/32 - not 0.0.0.0/0 and not the example value."
  }
}

variable "public_ingress_cidrs" {
  description = "Who may reach HTTP/HTTPS on the workers (default: everyone)."
  type        = list(string)
  default     = ["0.0.0.0/0"]
}

variable "key_name" {
  description = "Name for the EC2 key pair registered in AWS."
  type        = string
  default     = "onprem-rke2"
}

variable "ssh_public_key_path" {
  description = "Path to YOUR SSH public key (.pub) on this machine."
  type        = string
  default     = "~/.ssh/onprem-rke2.pub"
}

# ---------------------------------------------------------------- nodes
variable "ami_id" {
  description = "Override the AMI. Empty = latest Ubuntu 24.04 LTS amd64 from Canonical's SSM parameter."
  type        = string
  default     = ""
}

variable "nodes" {
  description = "Cluster nodes keyed by name (= hostname = Kubernetes node name)."
  type = map(object({
    role             = string # master | worker
    instance_type    = string
    subnet           = string # key in public_subnets
    private_ip       = string # fixed, so docs and /etc/hosts can use known addresses
    root_volume_size = number # GiB, gp3
  }))

  validation {
    condition     = alltrue([for n in values(var.nodes) : contains(["master", "worker"], n.role)])
    error_message = "Each node role must be \"master\" or \"worker\"."
  }

  validation {
    condition     = length(distinct([for n in values(var.nodes) : n.private_ip])) == length(var.nodes)
    error_message = "Each node needs a unique private_ip."
  }

  validation {
    condition     = alltrue([for n in values(var.nodes) : contains(keys(var.public_subnets), n.subnet)])
    error_message = "Each node's subnet must be a key in public_subnets."
  }
}

variable "elastic_ip_nodes" {
  description = "Nodes that get an Elastic IP (stable public IP): the kubectl endpoint and the ingress node."
  type        = list(string)
  default     = ["rke2-master-1", "rke2-worker-1"]

  validation {
    condition     = alltrue([for n in var.elastic_ip_nodes : contains(keys(var.nodes), n)])
    error_message = "Every name in elastic_ip_nodes must be a key in nodes."
  }
}
