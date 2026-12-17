# Production: same code as pre-production, created in phase 9 only.
# Reduced sizes (self-funded project); design document values in comments.

vpc_cidr           = "10.20.0.0/16"
nat_gateway_per_az = false # design: true (one NAT gateway per zone, about 100 USD/month more)

# VAE only (exam room access); kept false in production, would not exist in a real deployment.
allow_bastion_access_from_any_ip = false

control_plane_instance_type = "t3.medium" # design: t3.medium
worker_instance_type        = "t3.medium" # design: t3.large
bastion_instance_type       = "t3.small"

public_hostnames = [
  "vae-ambre-bertucci.eu",
  "www.vae-ambre-bertucci.eu",
  "grafana.vae-ambre-bertucci.eu",
  "prometheus.vae-ambre-bertucci.eu",
  "alertmanager.vae-ambre-bertucci.eu",
]

backup_retention_days = 30
ebs_snapshots_enabled = true
