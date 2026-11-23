output "key_name" {
  description = "Name of the registered key pair."
  value       = aws_key_pair.this.key_name
}
