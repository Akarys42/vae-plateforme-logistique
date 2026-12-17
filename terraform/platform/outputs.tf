# Consumed by Ansible (phase 2) through "make outputs", which writes them to
# ansible/inventories/generated/<environment>.json.

output "environment" {
  description = "Environment (Terraform workspace)."
  value       = local.environment
}

output "vpc_cidr" {
  description = "VPC address range (local firewall of the nodes, Ansible)."
  value       = var.vpc_cidr
}

output "vpc_id" {
  description = "VPC ID."
  value       = module.network.vpc_id
}

output "nat_gateway_count" {
  description = "Number of NAT gateways (1 by default, 3 with nat_gateway_per_az)."
  value       = module.network.nat_gateway_count
}

output "bastion_public_ip" {
  description = "Public IP address of the bastion."
  value       = module.compute.bastion_public_ip
}

output "bastion_hostname" {
  description = "DNS name of the bastion."
  value       = aws_route53_record.bastion.fqdn
}

output "control_plane_nodes" {
  description = "Control plane nodes: name => { private_ip, zone }."
  value       = module.compute.control_plane_nodes
}

output "worker_nodes" {
  description = "Worker nodes: name => { private_ip, zone }."
  value       = module.compute.worker_nodes
}

output "kubernetes_api_endpoint" {
  description = "Internal load balancer in front of the API servers (kubeadm controlPlaneEndpoint)."
  value       = "${aws_route53_record.api.fqdn}:6443"
}

output "public_lb_dns_name" {
  description = "DNS name of the public load balancer."
  value       = module.load_balancing.public_lb_dns_name
}

output "public_hostnames" {
  description = "Application DNS names."
  value       = var.public_hostnames
}

output "ingress_node_ports" {
  description = "NodePorts the ingress controller must expose (phase 3)."
  value       = { http = var.ingress_http_node_port, https = var.ingress_https_node_port }
}

output "backup_bucket" {
  description = "S3 bucket of the database backups (CloudNativePG, phase 5)."
  value       = module.storage.backup_bucket_name
}

output "ssh_config" {
  description = "OpenSSH configuration snippet to reach the nodes through the bastion."
  value       = <<-EOT
    Host vae-${local.environment}-bastion
      HostName ${aws_route53_record.bastion.fqdn}
      User ubuntu
    Host ${join(".", slice(split(".", cidrhost(var.vpc_cidr, 0)), 0, 2))}.*
      User ubuntu
      ProxyJump vae-${local.environment}-bastion
  EOT
}
