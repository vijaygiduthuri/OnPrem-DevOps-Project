# A fixed public IP per selected node. Unlike the default public IP, it survives
# stop/start, so the kubeconfig, DNS records and URLs keep working.
resource "aws_eip" "this" {
  for_each = var.instance_ids

  domain   = "vpc"
  instance = each.value

  tags = { Name = "${each.key}-eip" }
}
