variable "name" {
  description = "Name prefix of the resources."
  type        = string
}

variable "vpc_id" {
  description = "VPC ID."
  type        = string
}

variable "admin_cidrs" {
  description = "Administrator addresses allowed to reach the bastion over SSH."
  type        = list(string)
}

# VAE only: this option exists solely so that the infrastructure can be reached from
# the exam room, whose public address is not known in advance. It would not exist in a
# real deployment, where SSH to the bastion is limited to admin_cidrs (SEC2).
variable "allow_bastion_access_from_any_ip" {
  description = "VAE only: allow SSH to the bastion from any IP address, for access from the exam room. Would not exist in a real deployment."
  type        = bool
}

variable "ingress_http_node_port" {
  description = "NodePort of the ingress controller for HTTP."
  type        = number
}

variable "ingress_https_node_port" {
  description = "NodePort of the ingress controller for HTTPS."
  type        = number
}
