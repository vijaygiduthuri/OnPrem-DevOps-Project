locals {
  # "10.10.1.11 rke2-master-1" lines for every node, written into each node's /etc/hosts.
  hosts_entries = join("\n", [for name, node in var.instances : "${node.private_ip} ${name}"])
}

resource "aws_instance" "this" {
  for_each = var.instances

  ami                         = var.ami_id
  instance_type               = each.value.instance_type
  subnet_id                   = each.value.subnet_id
  private_ip                  = each.value.private_ip
  vpc_security_group_ids      = each.value.security_group_ids
  key_name                    = var.key_name
  associate_public_ip_address = true

  # Only sets the hostname and /etc/hosts. The OS prep and RKE2 install are done
  # by hand in docs/phase-3-rke2-cluster.md, on purpose.
  user_data = templatefile("${path.module}/templates/cloud-init.yaml.tftpl", {
    hostname      = each.key
    hosts_entries = local.hosts_entries
  })

  # IMDSv2 only (session tokens), the AWS-recommended setting.
  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }

  root_block_device {
    volume_type           = "gp3"
    volume_size           = each.value.root_volume_size
    encrypted             = true
    delete_on_termination = true

    tags = { Name = "${each.key}-root" }
  }

  tags = {
    Name = each.key
    Role = each.value.role
  }

  lifecycle {
    # A newer Ubuntu AMI must not replace running cluster nodes; rebuild deliberately instead.
    ignore_changes = [ami, user_data]
  }
}
