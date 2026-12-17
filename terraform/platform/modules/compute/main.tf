# Empty Ubuntu servers, configured later by Ansible (phase 2): one control plane node
# and one worker node per zone, plus a bastion, the only instance with a public address
# (SEC1, SEC2). The Role tag drives the Ansible dynamic inventory (aws_ec2 plugin).

locals {
  zone_suffix = { for az in var.availability_zones : az => substr(az, length(az) - 1, 1) }

  nodes = merge(
    {
      for az in var.availability_zones : "control-plane-${local.zone_suffix[az]}" => {
        role            = "control-plane"
        zone            = az
        instance_type   = var.control_plane_instance_type
        security_groups = [var.node_security_group_id, var.control_plane_sg_id]
      }
    },
    {
      for az in var.availability_zones : "worker-${local.zone_suffix[az]}" => {
        role            = "worker"
        zone            = az
        instance_type   = var.worker_instance_type
        security_groups = [var.node_security_group_id, var.worker_sg_id]
      }
    },
  )
}

# The pipelines (phase 6) connect with a key of their own, distinct from the
# administrator key of the key pair: it can be revoked alone, and sshd logs tell them
# apart. cloud-init adds it to the ubuntu account at first boot, so that the config
# pipeline can configure an environment the infra pipeline has just created. Ansible
# (role common) installs it as well on existing servers.
locals {
  user_data = var.pipeline_ssh_public_key == "" ? null : join("\n", [
    "#cloud-config",
    yamlencode({ ssh_authorized_keys = [var.pipeline_ssh_public_key] }),
  ])
}

# Ubuntu 24.04 LTS, latest image published by Canonical in the region.
data "aws_ssm_parameter" "ubuntu" {
  name = "/aws/service/canonical/ubuntu/server/24.04/stable/current/amd64/hvm/ebs-gp3/ami-id"
}

resource "aws_key_pair" "admin" {
  key_name   = var.name
  public_key = var.ssh_public_key
}

# --- Bastion ----------------------------------------------------------------------------

resource "aws_instance" "bastion" {
  ami                         = data.aws_ssm_parameter.ubuntu.insecure_value
  instance_type               = var.bastion_instance_type
  subnet_id                   = var.public_subnet_ids[var.availability_zones[0]]
  vpc_security_group_ids      = [var.bastion_security_group_id]
  key_name                    = aws_key_pair.admin.key_name
  associate_public_ip_address = true
  ebs_optimized               = true
  user_data                   = local.user_data

  credit_specification {
    cpu_credits = var.cpu_credits
  }

  metadata_options {
    http_tokens                 = "required" # IMDSv2 only
    http_put_response_hop_limit = 1
  }

  root_block_device {
    volume_type           = "gp3"
    volume_size           = 8
    encrypted             = true
    delete_on_termination = true
  }

  # A new Ubuntu image must not replace a running bastion, nor a new pipeline key stop
  # and restart it (cloud-init would not rerun anyway): both are picked up at the next
  # creation of the environment.
  lifecycle {
    ignore_changes = [ami, user_data]
  }

  tags = {
    Name = "${var.name}-bastion"
    Role = "bastion"
  }
}

# --- Kubernetes nodes -------------------------------------------------------------------

resource "aws_instance" "node" {
  for_each = local.nodes

  ami                    = data.aws_ssm_parameter.ubuntu.insecure_value
  instance_type          = each.value.instance_type
  availability_zone      = each.value.zone
  subnet_id              = var.private_subnet_ids[each.value.zone]
  vpc_security_group_ids = each.value.security_groups
  key_name               = aws_key_pair.admin.key_name
  iam_instance_profile   = aws_iam_instance_profile.node.name

  # Private address only (SEC1).
  associate_public_ip_address = false
  ebs_optimized               = true
  user_data                   = local.user_data

  credit_specification {
    cpu_credits = var.cpu_credits
  }

  metadata_options {
    http_tokens = "required" # IMDSv2 only
    # 2 hops: pods such as the EBS CSI driver read the instance metadata.
    http_put_response_hop_limit = 2
  }

  root_block_device {
    volume_type           = "gp3"
    volume_size           = var.node_root_volume_size
    encrypted             = true
    delete_on_termination = true
  }

  # Same as the bastion: image and pipeline key changes wait for the next creation.
  lifecycle {
    ignore_changes = [ami, user_data]
  }

  tags = {
    Name = "${var.name}-${each.key}"
    Role = each.value.role
  }
}

# --- Node IAM role ----------------------------------------------------------------------
# Under the /vae/ path, the only one the infra-apply pipeline role may manage.

data "aws_iam_policy_document" "ec2_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "node" {
  name               = "${var.name}-node"
  path               = "/vae/"
  description        = "Kubernetes nodes: EBS volumes, ECR images, database backups."
  assume_role_policy = data.aws_iam_policy_document.ec2_assume.json
}

resource "aws_iam_role_policy_attachment" "node" {
  for_each = {
    ebs_csi  = "arn:aws:iam::aws:policy/service-role/AmazonEBSCSIDriverPolicy"
    ecr_pull = "arn:aws:iam::aws:policy/AmazonEC2ContainerRegistryPullOnly"
  }

  role       = aws_iam_role.node.name
  policy_arn = each.value
}

data "aws_iam_policy_document" "backups" {
  statement {
    sid       = "ListBackupBucket"
    actions   = ["s3:ListBucket", "s3:GetBucketLocation"]
    resources = [var.backup_bucket_arn]
  }

  statement {
    sid       = "ReadWriteBackups"
    actions   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
    resources = ["${var.backup_bucket_arn}/*"]
  }
}

resource "aws_iam_role_policy" "backups" {
  name   = "database-backups"
  role   = aws_iam_role.node.id
  policy = data.aws_iam_policy_document.backups.json
}

resource "aws_iam_instance_profile" "node" {
  name = "${var.name}-node"
  path = "/vae/"
  role = aws_iam_role.node.name
}
