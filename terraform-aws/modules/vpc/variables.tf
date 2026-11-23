variable "name" {
  description = "Name prefix for all VPC resources (e.g. onprem-devops-dev)."
  type        = string
}

variable "vpc_cidr" {
  description = "VPC CIDR. Must not overlap the RKE2 pod (10.42.0.0/16) or service (10.43.0.0/16) ranges."
  type        = string

  validation {
    condition     = can(cidrhost(var.vpc_cidr, 0))
    error_message = "vpc_cidr must be a valid IPv4 CIDR, e.g. 10.10.0.0/16."
  }
}

variable "public_subnets" {
  description = "Public subnets keyed by a short name, e.g. { public-a = { cidr = \"10.10.1.0/24\", availability_zone = \"us-east-1a\" } }."
  type = map(object({
    cidr              = string
    availability_zone = string
  }))
}
