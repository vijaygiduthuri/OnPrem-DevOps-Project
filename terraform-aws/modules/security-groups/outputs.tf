output "cluster_sg_id" {
  description = "Security group attached to every node."
  value       = aws_security_group.cluster.id
}
