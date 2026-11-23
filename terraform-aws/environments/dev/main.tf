locals {
  # Resource name prefix: "onprem-devops-dev" by default, or name_prefix if set (e.g. "test").
  name = coalesce(var.name_prefix, "${var.project}-${var.environment}")

  instances = {
    for name, node in var.nodes : name => {
      role               = node.role
      instance_type      = node.instance_type
      subnet_id          = module.vpc.public_subnet_ids[node.subnet]
      private_ip         = node.private_ip
      security_group_ids = [module.security_groups.cluster_sg_id]
      root_volume_size   = node.root_volume_size
    }
  }

  # insecure_value: an AMI ID is not a secret, so don't let it be marked sensitive.
  ami_id = var.ami_id != "" ? var.ami_id : data.aws_ssm_parameter.ubuntu_ami.insecure_value
}

# Canonical publishes the current Ubuntu AMI IDs as public SSM parameters.
data "aws_ssm_parameter" "ubuntu_ami" {
  name = "/aws/service/canonical/ubuntu/server/24.04/stable/current/amd64/hvm/ebs-gp3/ami-id"
}

module "vpc" {
  source = "../../modules/vpc"

  name           = local.name
  vpc_cidr       = var.vpc_cidr
  public_subnets = var.public_subnets
}

module "security_groups" {
  source = "../../modules/security-groups"

  name                 = local.name
  vpc_id               = module.vpc.vpc_id
  admin_cidrs          = var.admin_cidrs
  public_ingress_cidrs = var.public_ingress_cidrs
}

module "key_pair" {
  source = "../../modules/key-pair"

  key_name   = var.key_name
  public_key = trimspace(file(pathexpand(var.ssh_public_key_path)))
}

module "ec2" {
  source = "../../modules/ec2"

  instances = local.instances
  ami_id    = local.ami_id
  key_name  = module.key_pair.key_name
}

module "elastic_ip" {
  source = "../../modules/elastic-ip"

  instance_ids = { for name in var.elastic_ip_nodes : name => module.ec2.instance_ids[name] }
}
