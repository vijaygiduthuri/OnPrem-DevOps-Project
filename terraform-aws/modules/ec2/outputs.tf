output "instances" {
  description = "Map of node name => details."
  value = {
    for name, instance in aws_instance.this : name => {
      id         = instance.id
      role       = instance.tags["Role"]
      private_ip = instance.private_ip
      public_ip  = instance.public_ip
      az         = instance.availability_zone
    }
  }
}

output "instance_ids" {
  description = "Map of node name => instance ID."
  value       = { for name, instance in aws_instance.this : name => instance.id }
}
