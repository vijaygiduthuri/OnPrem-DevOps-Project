variable "instance_ids" {
  description = "Map of node name => instance ID to attach an Elastic IP to."
  type        = map(string)
}
