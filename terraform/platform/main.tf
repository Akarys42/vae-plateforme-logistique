# One environment (preprod or prod) per Terraform workspace, same code for both (C5).

locals {
  environment = terraform.workspace
  name        = "${var.project}-${local.environment}"
  # Load balancer and target group names are limited to 32 characters.
  short_name = "vae-${local.environment}"
}

# Refuse to run outside the two expected workspaces (the default workspace has no
# tfvars and its state would sit outside the pipelines' env/ prefix).
resource "terraform_data" "workspace_guard" {
  lifecycle {
    precondition {
      condition     = contains(["preprod", "prod"], terraform.workspace)
      error_message = "Select the preprod or prod workspace (make up ENV=preprod)."
    }
  }
}

data "aws_route53_zone" "domain" {
  name         = var.domain
  private_zone = false
}

module "network" {
  source = "./modules/network"

  name               = local.name
  vpc_cidr           = var.vpc_cidr
  availability_zones = var.availability_zones
  nat_gateway_per_az = var.nat_gateway_per_az
}

module "security" {
  source = "./modules/security"

  name                             = local.name
  vpc_id                           = module.network.vpc_id
  admin_cidrs                      = var.admin_cidrs
  allow_bastion_access_from_any_ip = var.allow_bastion_access_from_any_ip # VAE only (exam room access), see variables.tf
  ingress_http_node_port           = var.ingress_http_node_port
  ingress_https_node_port          = var.ingress_https_node_port
}

module "storage" {
  source = "./modules/storage"

  name                   = local.name
  project                = var.project
  environment            = local.environment
  backup_retention_days  = var.backup_retention_days
  ebs_snapshots_enabled  = var.ebs_snapshots_enabled
  ebs_snapshot_retention = var.ebs_snapshot_retention
}

module "compute" {
  source = "./modules/compute"

  name                        = local.name
  availability_zones          = var.availability_zones
  public_subnet_ids           = module.network.public_subnet_ids
  private_subnet_ids          = module.network.private_subnet_ids
  bastion_security_group_id   = module.security.bastion_security_group_id
  node_security_group_id      = module.security.node_security_group_id
  control_plane_sg_id         = module.security.control_plane_security_group_id
  worker_sg_id                = module.security.worker_security_group_id
  ssh_public_key              = var.ssh_public_key
  pipeline_ssh_public_key     = var.pipeline_ssh_public_key
  control_plane_instance_type = var.control_plane_instance_type
  worker_instance_type        = var.worker_instance_type
  bastion_instance_type       = var.bastion_instance_type
  node_root_volume_size       = var.node_root_volume_size
  cpu_credits                 = var.cpu_credits
  backup_bucket_arn           = module.storage.backup_bucket_arn
}

module "load_balancing" {
  source = "./modules/load_balancing"

  name                        = local.name
  short_name                  = local.short_name
  vpc_id                      = module.network.vpc_id
  public_subnet_ids           = module.network.public_subnet_ids
  private_subnet_ids          = module.network.private_subnet_ids
  public_lb_security_group_id = module.security.public_lb_security_group_id
  api_lb_security_group_id    = module.security.api_lb_security_group_id
  control_plane_instance_ids  = module.compute.control_plane_instance_ids
  worker_instance_ids         = module.compute.worker_instance_ids
  ingress_http_node_port      = var.ingress_http_node_port
  ingress_https_node_port     = var.ingress_https_node_port
  zone_id                     = data.aws_route53_zone.domain.zone_id
  public_hostnames            = var.public_hostnames
}

# Stable name of the internal API load balancer: kubeadm controlPlaneEndpoint and API
# server certificate name (phase 2). The record is public but resolves to private
# addresses only, reachable from the VPC.
resource "aws_route53_record" "api" {
  zone_id = data.aws_route53_zone.domain.zone_id
  name    = "api.${local.environment}.${var.domain}"
  type    = "CNAME"
  ttl     = 60
  records = [module.load_balancing.api_lb_dns_name]
}

# Stable name for the bastion, used by administrators and by the pipelines.
resource "aws_route53_record" "bastion" {
  zone_id = data.aws_route53_zone.domain.zone_id
  name    = "bastion.${local.environment}.${var.domain}"
  type    = "A"
  ttl     = 60
  records = [module.compute.bastion_public_ip]
}
