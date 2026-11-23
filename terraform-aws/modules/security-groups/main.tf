# One security group for every node, kept simple for a learning lab:
#   1. all traffic between the nodes themselves
#   2. all traffic from your IP(s)             -> SSH, Kubernetes API, NodePorts, anything
#   3. HTTP/HTTPS from the internet            -> Traefik (GitHub Actions -> Harbor, Let's Encrypt)
# Everything else from the internet is blocked.

resource "aws_security_group" "cluster" {
  name        = "${var.name}-cluster"
  description = "RKE2 lab nodes: all traffic between nodes and from admin IPs, HTTP/HTTPS from the internet"
  vpc_id      = var.vpc_id

  tags = { Name = "${var.name}-cluster" }
}

# 1. Node-to-node: RKE2 supervisor 9345, API 6443, etcd 2379-2381, kubelet 10250,
#    Canal VXLAN 8472/udp, Canal health 9099, NodePorts... all covered by one rule.
resource "aws_vpc_security_group_ingress_rule" "self" {
  security_group_id            = aws_security_group.cluster.id
  description                  = "All traffic between cluster nodes"
  ip_protocol                  = "-1"
  referenced_security_group_id = aws_security_group.cluster.id
}

# 2. Your laptop can reach every port on every node.
resource "aws_vpc_security_group_ingress_rule" "admin_all" {
  for_each = toset(var.admin_cidrs)

  security_group_id = aws_security_group.cluster.id
  description       = "All traffic from admin"
  ip_protocol       = "-1"
  cidr_ipv4         = each.value
}

# 3. The public web entry point.
locals {
  public_web_rules = {
    for pair in setproduct(var.public_ingress_cidrs, [80, 443]) :
    "${pair[0]}-${pair[1]}" => { cidr = pair[0], port = pair[1] }
  }
}

resource "aws_vpc_security_group_ingress_rule" "web" {
  for_each = local.public_web_rules

  security_group_id = aws_security_group.cluster.id
  description       = "HTTP/HTTPS to Traefik"
  ip_protocol       = "tcp"
  from_port         = each.value.port
  to_port           = each.value.port
  cidr_ipv4         = each.value.cidr
}

resource "aws_vpc_security_group_egress_rule" "all" {
  security_group_id = aws_security_group.cluster.id
  description       = "All outbound: packages, images, Lets Encrypt, GitHub"
  ip_protocol       = "-1"
  cidr_ipv4         = "0.0.0.0/0"
}
