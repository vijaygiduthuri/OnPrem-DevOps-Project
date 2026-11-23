# Offline tests: a mocked AWS provider, so no account, credentials or cost.
#   cd terraform-aws/environments/dev && terraform init && terraform test

mock_provider "aws" {
  override_data {
    target = data.aws_ssm_parameter.ubuntu_ami
    values = {
      value          = "ami-0123456789abcdef0"
      insecure_value = "ami-0123456789abcdef0"
    }
  }
}

variables {
  aws_region          = "us-east-1"
  admin_cidrs         = ["198.51.100.20/32"]
  ssh_public_key_path = "./tests/fixtures/test-key.pub"
  public_subnets = {
    public-a = { cidr = "10.10.1.0/24", availability_zone = "us-east-1a" }
  }
  nodes = {
    rke2-master-1 = { role = "master", instance_type = "t3.large", subnet = "public-a", private_ip = "10.10.1.11", root_volume_size = 50 }
    rke2-master-2 = { role = "master", instance_type = "t3.large", subnet = "public-a", private_ip = "10.10.1.12", root_volume_size = 50 }
    rke2-worker-1 = { role = "worker", instance_type = "t3.large", subnet = "public-a", private_ip = "10.10.1.21", root_volume_size = 50 }
    rke2-worker-2 = { role = "worker", instance_type = "t3.large", subnet = "public-a", private_ip = "10.10.1.22", root_volume_size = 50 }
    rke2-worker-3 = { role = "worker", instance_type = "t3.large", subnet = "public-a", private_ip = "10.10.1.23", root_volume_size = 50 }
  }
}

run "full_stack" {
  command = apply

  assert {
    condition     = length(output.nodes) == 5
    error_message = "Expected 5 nodes."
  }

  assert {
    condition     = length([for n in values(output.nodes) : n if n.role == "master"]) == 2
    error_message = "Expected 2 masters."
  }

  assert {
    condition     = output.nodes["rke2-master-1"].private_ip == "10.10.1.11" && output.nodes["rke2-worker-3"].private_ip == "10.10.1.23"
    error_message = "Fixed private IPs were not applied."
  }

  assert {
    condition     = output.nodes["rke2-master-1"].elastic_ip && output.nodes["rke2-worker-1"].elastic_ip && !output.nodes["rke2-worker-2"].elastic_ip
    error_message = "Elastic IPs should be on master-1 and worker-1 only."
  }

  assert {
    condition     = output.master1_eip != null && output.worker1_eip != null
    error_message = "EIP outputs are empty."
  }

  assert {
    condition     = strcontains(output.ssh_config, "Host rke2-worker-3") && strcontains(output.ssh_config, "IdentityFile")
    error_message = "ssh_config output is missing hosts."
  }

  assert {
    condition     = output.etc_hosts == "10.10.1.11 rke2-master-1\n10.10.1.12 rke2-master-2\n10.10.1.21 rke2-worker-1\n10.10.1.22 rke2-worker-2\n10.10.1.23 rke2-worker-3"
    error_message = "etc_hosts output is wrong."
  }

  assert {
    condition     = output.ami_id == "ami-0123456789abcdef0"
    error_message = "AMI should come from the SSM parameter when ami_id is empty."
  }
}

run "rejects_ssh_open_to_world" {
  command = plan

  variables {
    admin_cidrs = ["0.0.0.0/0"]
  }

  expect_failures = [var.admin_cidrs]
}

run "rejects_unknown_eip_node" {
  command = plan

  variables {
    elastic_ip_nodes = ["rke2-worker-9"]
  }

  expect_failures = [var.elastic_ip_nodes]
}

run "rejects_duplicate_private_ip" {
  command = plan

  variables {
    nodes = {
      rke2-master-1 = { role = "master", instance_type = "t3.large", subnet = "public-a", private_ip = "10.10.1.11", root_volume_size = 50 }
      rke2-worker-1 = { role = "worker", instance_type = "t3.large", subnet = "public-a", private_ip = "10.10.1.11", root_volume_size = 50 }
    }
    elastic_ip_nodes = ["rke2-master-1"]
  }

  expect_failures = [var.nodes]
}
