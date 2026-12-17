output "bastion_security_group_id" {
  description = "Security group of the bastion."
  value       = aws_security_group.this["bastion"].id
}

output "public_lb_security_group_id" {
  description = "Security group of the public load balancer."
  value       = aws_security_group.this["public_lb"].id
}

output "api_lb_security_group_id" {
  description = "Security group of the internal Kubernetes API load balancer."
  value       = aws_security_group.this["api_lb"].id
}

output "node_security_group_id" {
  description = "Security group shared by every Kubernetes node."
  value       = aws_security_group.this["node"].id
}

output "control_plane_security_group_id" {
  description = "Security group of the control plane nodes."
  value       = aws_security_group.this["control_plane"].id
}

output "worker_security_group_id" {
  description = "Security group of the worker nodes."
  value       = aws_security_group.this["worker"].id
}
