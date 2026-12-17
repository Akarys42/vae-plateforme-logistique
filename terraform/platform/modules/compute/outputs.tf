output "bastion_public_ip" {
  description = "Public IP address of the bastion."
  value       = aws_instance.bastion.public_ip
}

output "control_plane_instance_ids" {
  description = "Control plane instance IDs by node name."
  value       = { for k, n in aws_instance.node : k => n.id if local.nodes[k].role == "control-plane" }
}

output "worker_instance_ids" {
  description = "Worker instance IDs by node name."
  value       = { for k, n in aws_instance.node : k => n.id if local.nodes[k].role == "worker" }
}

output "control_plane_nodes" {
  description = "Control plane nodes: name => { private_ip, zone }."
  value = {
    for k, n in aws_instance.node : k => { private_ip = n.private_ip, zone = n.availability_zone }
    if local.nodes[k].role == "control-plane"
  }
}

output "worker_nodes" {
  description = "Worker nodes: name => { private_ip, zone }."
  value = {
    for k, n in aws_instance.node : k => { private_ip = n.private_ip, zone = n.availability_zone }
    if local.nodes[k].role == "worker"
  }
}

output "user_data" {
  description = "cloud-init configuration given to every instance (null without a pipeline key)."
  value       = local.user_data
}
