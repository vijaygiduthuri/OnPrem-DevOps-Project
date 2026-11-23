output "public_ips" {
  description = "Map of node name => Elastic IP."
  value       = { for name, eip in aws_eip.this : name => eip.public_ip }
}
