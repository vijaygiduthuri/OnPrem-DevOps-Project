output "vpc_id" {
  description = "ID of the VPC."
  value       = aws_vpc.this.id
}

output "vpc_cidr" {
  description = "CIDR block of the VPC."
  value       = aws_vpc.this.cidr_block
}

output "public_subnet_ids" {
  description = "Map of public subnet name => subnet ID."
  value       = { for name, subnet in aws_subnet.public : name => subnet.id }
}

output "public_subnet_cidrs" {
  description = "Map of public subnet name => CIDR."
  value       = { for name, subnet in aws_subnet.public : name => subnet.cidr_block }
}
