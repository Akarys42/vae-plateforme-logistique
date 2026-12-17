variable "name" {
  description = "Name prefix of the resources."
  type        = string
}

variable "availability_zones" {
  description = "Availability zones, one control plane and one worker node in each."
  type        = list(string)
}

variable "public_subnet_ids" {
  description = "Public subnet IDs by zone (bastion)."
  type        = map(string)
}

variable "private_subnet_ids" {
  description = "Private subnet IDs by zone (Kubernetes nodes)."
  type        = map(string)
}

variable "bastion_security_group_id" {
  description = "Security group of the bastion."
  type        = string
}

variable "node_security_group_id" {
  description = "Security group shared by every Kubernetes node."
  type        = string
}

variable "control_plane_sg_id" {
  description = "Security group of the control plane nodes."
  type        = string
}

variable "worker_sg_id" {
  description = "Security group of the worker nodes."
  type        = string
}

variable "ssh_public_key" {
  description = "Administrator SSH public key."
  type        = string
}

variable "control_plane_instance_type" {
  description = "Control plane node instance type."
  type        = string
}

variable "worker_instance_type" {
  description = "Worker node instance type."
  type        = string
}

variable "bastion_instance_type" {
  description = "Bastion instance type."
  type        = string
}

variable "node_root_volume_size" {
  description = "Root volume size of the Kubernetes nodes, in GiB."
  type        = number
}

variable "cpu_credits" {
  description = "Burstable instance credit mode."
  type        = string
}

variable "backup_bucket_arn" {
  description = "ARN of the backup bucket the nodes may write to (CloudNativePG)."
  type        = string
}

variable "pipeline_ssh_public_key" {
  description = "SSH public key of the pipelines, added to the ubuntu account at first boot (empty: none)."
  type        = string
  default     = ""
}
