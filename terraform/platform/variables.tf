# Sizes default to the reduced, self-funded values. The design document values are
# given in each description and can be set per environment in environments/*.tfvars.

variable "region" {
  description = "AWS region of the project (Paris)."
  type        = string
  default     = "eu-west-3"
}

variable "project" {
  description = "Short project name, used in resource names and tags."
  type        = string
  default     = "vae-plateforme-logistique"
}

variable "domain" {
  description = "Domain whose Route 53 hosted zone is managed by the foundation stack."
  type        = string
  default     = "vae-ambre-bertucci.eu"
}

# --- Network --------------------------------------------------------------------------

variable "availability_zones" {
  description = "Availability zones used, one node of each kind per zone (HA2)."
  type        = list(string)
  default     = ["eu-west-3a", "eu-west-3b", "eu-west-3c"]

  validation {
    condition     = length(var.availability_zones) == 3
    error_message = "The design requires exactly three availability zones (etcd quorum, HA2)."
  }
}

variable "vpc_cidr" {
  description = "VPC address range. Use a different range per environment."
  type        = string
}

variable "nat_gateway_per_az" {
  description = "One NAT gateway per zone (design, production) instead of a single shared one (default, cost)."
  type        = bool
  default     = false
}

# --- Access -----------------------------------------------------------------------------

variable "admin_cidrs" {
  description = "Addresses allowed to reach the bastion over SSH. Set by the Makefile to the current public IP."
  type        = list(string)

  validation {
    condition     = length(var.admin_cidrs) > 0 && !contains(var.admin_cidrs, "0.0.0.0/0")
    error_message = "admin_cidrs must list explicit addresses; 0.0.0.0/0 is refused (SEC2)."
  }
}

# VAE only: this option exists solely so that the infrastructure can be reached from
# the exam room, whose public address is not known in advance. It would not exist in a
# real deployment, where SSH to the bastion is limited to admin_cidrs (SEC2).
variable "allow_bastion_access_from_any_ip" {
  description = "VAE only: allow SSH to the bastion from any IP address, for access from the exam room. Would not exist in a real deployment."
  type        = bool
  default     = false
}

variable "ssh_public_key" {
  description = "Administrator SSH public key installed on every instance. Set by the Makefile."
  type        = string

  validation {
    condition     = can(regex("^(ssh-ed25519|ecdsa-sha2-nistp256|ssh-rsa) ", var.ssh_public_key))
    error_message = "ssh_public_key must be an OpenSSH public key."
  }
}

variable "pipeline_ssh_public_key" {
  description = "SSH public key of the GitHub Actions pipelines, added to the ubuntu account by cloud-init (empty: none). Set by the Makefile and the infra pipeline."
  type        = string
  default     = ""

  validation {
    condition     = var.pipeline_ssh_public_key == "" || can(regex("^(ssh-ed25519|ecdsa-sha2-nistp256|ssh-rsa) ", var.pipeline_ssh_public_key))
    error_message = "pipeline_ssh_public_key must be empty or an OpenSSH public key."
  }
}

# --- Compute ----------------------------------------------------------------------------

variable "control_plane_instance_type" {
  description = "Control plane node type. Design: t3.medium."
  type        = string
  default     = "t3.small"
}

variable "worker_instance_type" {
  description = "Worker node type. Design: t3.large."
  type        = string
  default     = "t3.small"
}

variable "bastion_instance_type" {
  description = "Bastion type. Design: t3.nano."
  type        = string
  default     = "t3.nano"
}

variable "node_root_volume_size" {
  description = "Root volume size of the Kubernetes nodes, in GiB."
  type        = number
  default     = 20
}

variable "cpu_credits" {
  description = "Burstable instance credit mode. \"standard\" never bills extra CPU credits."
  type        = string
  default     = "standard"

  validation {
    condition     = contains(["standard", "unlimited"], var.cpu_credits)
    error_message = "cpu_credits must be \"standard\" or \"unlimited\"."
  }
}

# --- Load balancing ---------------------------------------------------------------------

variable "public_hostnames" {
  description = "DNS names pointing to the public load balancer."
  type        = list(string)
}

variable "ingress_http_node_port" {
  description = "NodePort of the ingress controller for HTTP (ACME challenge and redirection)."
  type        = number
  default     = 30080
}

variable "ingress_https_node_port" {
  description = "NodePort of the ingress controller for HTTPS."
  type        = number
  default     = 30443
}

# --- Storage ----------------------------------------------------------------------------

variable "backup_retention_days" {
  description = "Recovery window of the database backups, in days (design: 30). Applied by the Barman Cloud plugin; the bucket expires files a week later."
  type        = number
  default     = 30
}

variable "ebs_snapshots_enabled" {
  description = "Daily snapshots of the volumes tagged Snapshot=daily (BF6)."
  type        = bool
  default     = true
}

variable "ebs_snapshot_retention" {
  description = "Number of daily EBS snapshots kept per volume."
  type        = number
  default     = 7
}
