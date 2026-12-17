# Pre-production: built first, same code as production (C5).
# Reduced sizes (self-funded project); design document values in comments.

vpc_cidr           = "10.10.0.0/16"
nat_gateway_per_az = false # design: one NAT gateway in pre-production

# VAE only: SSH to the bastion from any address, to reach the infrastructure from the
# exam room. Would not exist in a real deployment (see variables.tf).
allow_bastion_access_from_any_ip = true

control_plane_instance_type = "t3.medium" # design: t3.medium
worker_instance_type        = "t3.medium" # design: t3.large (t3.medium if memory runs short)
bastion_instance_type       = "t3.small"

public_hostnames = [
  "preprod.vae-ambre-bertucci.eu",
  "*.preprod.vae-ambre-bertucci.eu",
]

backup_retention_days = 30
ebs_snapshots_enabled = true
