# Data protection of an environment (BF6, HA8, SEC3):
#   - S3 bucket for the database backups (CloudNativePG WAL archive and base backups,
#     phase 5), encrypted, versioned, TLS only;
#   - daily EBS snapshot policy for the volumes tagged Snapshot=daily (database volumes
#     created by the EBS CSI driver, phase 3).
# The container registry (ECR) is part of the foundation stack: images survive the
# destruction of the environments.

data "aws_caller_identity" "current" {}

# --- Backup bucket ----------------------------------------------------------------------

resource "aws_s3_bucket" "backups" {
  # Name pattern required by the infra-apply pipeline role: <project>-env-*.
  bucket = "${var.project}-env-${var.environment}-backups-${data.aws_caller_identity.current.account_id}"

  # The environment is destroyed after each work session and its test data is reloaded
  # at the next creation, so the backups go with it.
  force_destroy = true
}

resource "aws_s3_bucket_ownership_controls" "backups" {
  bucket = aws_s3_bucket.backups.id
  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_public_access_block" "backups" {
  bucket                  = aws_s3_bucket.backups.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_versioning" "backups" {
  bucket = aws_s3_bucket.backups.id
  versioning_configuration {
    status = "Enabled"
  }
}

# SSE-S3: free, unlike a customer managed KMS key (1 USD per month).
resource "aws_s3_bucket_server_side_encryption_configuration" "backups" {
  bucket = aws_s3_bucket.backups.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

# The retention itself is applied by the Barman Cloud plugin (phase 5): it keeps every
# base backup and WAL file needed to restore to any point of the last
# backup_retention_days, which means files slightly older than that. Expiring them at
# exactly backup_retention_days would break the oldest restores, so the bucket rule is
# only a safety net, one week later, for files the plugin would have missed.
resource "aws_s3_bucket_lifecycle_configuration" "backups" {
  bucket = aws_s3_bucket.backups.id

  rule {
    id     = "retention"
    status = "Enabled"
    filter {}

    expiration {
      days = var.backup_retention_days + 7
    }

    noncurrent_version_expiration {
      noncurrent_days = 7
    }

    abort_incomplete_multipart_upload {
      days_after_initiation = 1
    }
  }

  depends_on = [aws_s3_bucket_versioning.backups]
}

data "aws_iam_policy_document" "backups_tls_only" {
  statement {
    sid       = "DenyNonTLS"
    effect    = "Deny"
    actions   = ["s3:*"]
    resources = [aws_s3_bucket.backups.arn, "${aws_s3_bucket.backups.arn}/*"]
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

resource "aws_s3_bucket_policy" "backups" {
  bucket     = aws_s3_bucket.backups.id
  policy     = data.aws_iam_policy_document.backups_tls_only.json
  depends_on = [aws_s3_bucket_public_access_block.backups]
}

# --- EBS snapshot policy (Data Lifecycle Manager) ---------------------------------------

data "aws_iam_policy_document" "dlm_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["dlm.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "dlm" {
  count = var.ebs_snapshots_enabled ? 1 : 0

  name               = "${var.name}-dlm"
  path               = "/vae/"
  description        = "Data Lifecycle Manager: daily EBS snapshots."
  assume_role_policy = data.aws_iam_policy_document.dlm_assume.json
}

resource "aws_iam_role_policy_attachment" "dlm" {
  count = var.ebs_snapshots_enabled ? 1 : 0

  role       = aws_iam_role.dlm[0].name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSDataLifecycleManagerServiceRole"
}

resource "aws_dlm_lifecycle_policy" "daily" {
  count = var.ebs_snapshots_enabled ? 1 : 0

  description        = "${var.name} daily volume snapshots"
  execution_role_arn = aws_iam_role.dlm[0].arn
  state              = "ENABLED"

  policy_details {
    resource_types = ["VOLUME"]

    target_tags = {
      Snapshot    = "daily"
      Environment = var.environment
    }

    schedule {
      name      = "daily"
      copy_tags = true

      create_rule {
        interval      = 24
        interval_unit = "HOURS"
        times         = ["02:00"]
      }

      retain_rule {
        count = var.ebs_snapshot_retention
      }

      # Snapshots outlive the policy: the tag makes scripts/check-billable.sh report
      # them after "make down".
      tags_to_add = {
        Lifecycle = "ephemeral"
        Project   = var.project
      }
    }
  }
}
