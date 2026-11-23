variable "name" {
  description = "Name prefix for the security groups."
  type        = string
}

variable "vpc_id" {
  description = "VPC to create the security groups in."
  type        = string
}

variable "admin_cidrs" {
  description = "CIDRs allowed ALL traffic to every node (SSH, Kubernetes API, NodePorts, ...). Use your public IP as x.x.x.x/32."
  type        = list(string)

  validation {
    condition     = length(var.admin_cidrs) > 0 && alltrue([for c in var.admin_cidrs : can(cidrhost(c, 0)) && c != "0.0.0.0/0"])
    error_message = "admin_cidrs must contain at least one valid CIDR and must not be 0.0.0.0/0 (that would open every port to the internet)."
  }
}

variable "public_ingress_cidrs" {
  description = "CIDRs allowed to reach HTTP/HTTPS (80/443) on the nodes."
  type        = list(string)
  default     = ["0.0.0.0/0"]
}
