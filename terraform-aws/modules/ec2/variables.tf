variable "instances" {
  description = "Instances to create, keyed by node name (which also becomes the hostname)."
  type = map(object({
    role               = string
    instance_type      = string
    subnet_id          = string
    private_ip         = string
    security_group_ids = list(string)
    root_volume_size   = number
  }))

  validation {
    condition     = alltrue([for n in values(var.instances) : contains(["master", "worker"], n.role)])
    error_message = "Each instance role must be \"master\" or \"worker\"."
  }

  validation {
    condition     = length(distinct([for n in values(var.instances) : n.private_ip])) == length(var.instances)
    error_message = "Each instance needs a unique private_ip."
  }
}

variable "ami_id" {
  description = "AMI ID (Ubuntu 24.04 LTS amd64)."
  type        = string
}

variable "key_name" {
  description = "EC2 key pair name for SSH."
  type        = string
}
