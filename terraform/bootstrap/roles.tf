# One IAM role per pipeline (SEC4). Each role can only be assumed by this repository,
# and only from its intended context (subject of the GitHub OIDC token):
#   - infra-plan: pull requests, and the main branch outside any environment
#     (read-only, computes the plan);
#   - infra-apply: the GitHub environments <env>-infra only, which require a manual
#     approval: the most powerful role is never reached without a human decision;
#   - config, app: the GitHub environments preprod and prod (prod requires approval).
# The environments and their protection rules are created by scripts/setup-github.sh.

locals {
  environment_subjects = [for e in var.environments : "${local.oidc_subject_prefix}:environment:${e}"]
  infra_subjects       = [for e in var.environments : "${local.oidc_subject_prefix}:environment:${e}-infra"]

  pipeline_roles = {
    infra-plan = {
      description = "Infra pipeline: terraform plan on pull requests and on main (read-only)."
      subjects = [
        "${local.oidc_subject_prefix}:pull_request",
        "${local.oidc_subject_prefix}:ref:refs/heads/main",
      ]
    }
    infra-apply = {
      description = "Infra pipeline: terraform apply and destroy, after approval."
      subjects    = local.infra_subjects
    }
    config = {
      description = "Config pipeline: Ansible dynamic inventory and runner access to the bastion."
      subjects    = local.environment_subjects
    }
    app = {
      description = "App pipeline: pushes images to ECR and deploys through the bastion."
      subjects    = local.environment_subjects
    }
  }
}

data "aws_iam_policy_document" "trust" {
  for_each = local.pipeline_roles

  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [aws_iam_openid_connect_provider.github.arn]
    }

    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"
      values   = each.value.subjects
    }
  }
}

resource "aws_iam_role" "pipeline" {
  for_each = local.pipeline_roles

  name                 = "${var.project}-${each.key}"
  path                 = "/pipelines/"
  description          = each.value.description
  assume_role_policy   = data.aws_iam_policy_document.trust[each.key].json
  max_session_duration = 3600
}

# --- Terraform state access (infra-plan and infra-apply) ----------------------------

data "aws_iam_policy_document" "state_access" {
  statement {
    sid       = "ListStateBucket"
    actions   = ["s3:ListBucket"]
    resources = [aws_s3_bucket.state.arn]
  }

  # Environment states only: the foundation state (bootstrap/) stays out of reach of
  # the pipelines, so they cannot change their own permissions.
  statement {
    sid       = "ReadWriteEnvironmentStates"
    actions   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
    resources = ["${aws_s3_bucket.state.arn}/env/*"]
  }
}

resource "aws_iam_policy" "state_access" {
  name        = "${var.project}-terraform-state"
  path        = "/pipelines/"
  description = "Read and write the environments' Terraform state, lock file included."
  policy      = data.aws_iam_policy_document.state_access.json
}

resource "aws_iam_role_policy_attachment" "state_access" {
  for_each   = toset(["infra-plan", "infra-apply"])
  role       = aws_iam_role.pipeline[each.key].name
  policy_arn = aws_iam_policy.state_access.arn
}

# --- infra-plan: read-only -----------------------------------------------------------

resource "aws_iam_role_policy_attachment" "infra_plan_read_only" {
  role       = aws_iam_role.pipeline["infra-plan"].name
  policy_arn = "arn:aws:iam::aws:policy/ReadOnlyAccess"
}

# --- infra-apply: create and destroy the environments --------------------------------
# Broad permissions on the services the environments use, but IAM is restricted to the
# /vae/ path: the pipeline can neither touch the pipeline roles nor create more
# powerful ones.

data "aws_iam_policy_document" "infra_apply" {
  statement {
    sid = "EnvironmentServices"
    actions = [
      "ec2:*",
      "elasticloadbalancing:*",
      "autoscaling:*",
      "ecr:*",
      "dlm:*",
      "acm:*",
      "cloudwatch:*",
      "logs:*",
      "ssm:GetParameter",
      "ssm:GetParameters",
      "sts:GetCallerIdentity",
      # scripts/check-billable.sh after a destroy by the pipeline.
      "tag:GetResources",
    ]
    resources = ["*"]
    condition {
      test     = "StringEquals"
      variable = "aws:RequestedRegion"
      values   = [var.region]
    }
  }

  statement {
    sid       = "ProjectBuckets"
    actions   = ["s3:*"]
    resources = ["arn:aws:s3:::${var.project}-env-*", "arn:aws:s3:::${var.project}-env-*/*"]
  }

  statement {
    sid = "ZoneRecords"
    actions = [
      "route53:ChangeResourceRecordSets",
      "route53:GetHostedZone",
      "route53:ListResourceRecordSets",
      "route53:ListTagsForResource",
    ]
    resources = [data.aws_route53_zone.domain.arn]
  }

  statement {
    sid       = "DnsReadOnly"
    actions   = ["route53:ListHostedZones", "route53:ListHostedZonesByName", "route53:GetChange"]
    resources = ["*"]
  }

  statement {
    sid = "IamRestrictedToVaePath"
    actions = [
      "iam:CreateRole", "iam:DeleteRole", "iam:GetRole", "iam:TagRole", "iam:UntagRole",
      "iam:UpdateRole", "iam:UpdateAssumeRolePolicy", "iam:ListRolePolicies",
      "iam:ListAttachedRolePolicies", "iam:PutRolePolicy", "iam:GetRolePolicy",
      "iam:DeleteRolePolicy", "iam:AttachRolePolicy", "iam:DetachRolePolicy",
      "iam:CreatePolicy", "iam:DeletePolicy", "iam:GetPolicy", "iam:GetPolicyVersion",
      "iam:CreatePolicyVersion", "iam:DeletePolicyVersion", "iam:ListPolicyVersions",
      "iam:TagPolicy", "iam:UntagPolicy",
      "iam:CreateInstanceProfile", "iam:DeleteInstanceProfile", "iam:GetInstanceProfile",
      "iam:AddRoleToInstanceProfile", "iam:RemoveRoleFromInstanceProfile",
      "iam:TagInstanceProfile", "iam:UntagInstanceProfile", "iam:ListInstanceProfilesForRole",
      "iam:PassRole",
    ]
    resources = [
      "arn:aws:iam::${local.account_id}:role/vae/*",
      "arn:aws:iam::${local.account_id}:policy/vae/*",
      "arn:aws:iam::${local.account_id}:instance-profile/vae/*",
    ]
  }

  statement {
    sid       = "ServiceLinkedRoles"
    actions   = ["iam:CreateServiceLinkedRole"]
    resources = ["*"]
    condition {
      test     = "StringEquals"
      variable = "iam:AWSServiceName"
      values = [
        "elasticloadbalancing.amazonaws.com",
        "autoscaling.amazonaws.com",
        "spot.amazonaws.com",
      ]
    }
  }
}

resource "aws_iam_policy" "infra_apply" {
  name        = "${var.project}-infra-apply"
  path        = "/pipelines/"
  description = "Create and destroy the preprod and prod environments."
  policy      = data.aws_iam_policy_document.infra_apply.json
}

resource "aws_iam_role_policy_attachment" "infra_apply" {
  role       = aws_iam_role.pipeline["infra-apply"].name
  policy_arn = aws_iam_policy.infra_apply.arn
}

# --- config: Ansible dynamic inventory (aws_ec2 plugin) ------------------------------

data "aws_iam_policy_document" "config" {
  statement {
    sid       = "Ec2Inventory"
    actions   = ["ec2:DescribeInstances", "ec2:DescribeTags", "ec2:DescribeRegions"]
    resources = ["*"]
  }
}

resource "aws_iam_role_policy" "config" {
  name   = "inventory"
  role   = aws_iam_role.pipeline["config"].id
  policy = data.aws_iam_policy_document.config.json
}

# --- app: push images to ECR ---------------------------------------------------------

data "aws_iam_policy_document" "app" {
  statement {
    sid       = "EcrToken"
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"]
  }

  statement {
    sid = "PushImages"
    actions = [
      "ecr:BatchCheckLayerAvailability",
      "ecr:BatchGetImage",
      "ecr:CompleteLayerUpload",
      "ecr:DescribeImages",
      "ecr:DescribeImageScanFindings",
      "ecr:GetDownloadUrlForLayer",
      "ecr:InitiateLayerUpload",
      "ecr:PutImage",
      "ecr:UploadLayerPart",
    ]
    resources = ["arn:aws:ecr:${var.region}:${local.account_id}:repository/vae/*"]
  }

  statement {
    sid       = "FindBastion"
    actions   = ["ec2:DescribeInstances"]
    resources = ["*"]
  }
}

resource "aws_iam_role_policy" "app" {
  name   = "image-push"
  role   = aws_iam_role.pipeline["app"].id
  policy = data.aws_iam_policy_document.app.json
}

# --- config and app: temporary SSH access of the runner to the bastion (flow F5) -----
# GitHub publishes thousands of address ranges for its runners, far more than the 60
# rules of a security group: each job adds the address of its own runner to the
# bastion group, then removes it (scripts/ci/runner-access.sh). Only the bastion
# groups of this project can be changed, and only their ingress rules.

data "aws_iam_policy_document" "runner_access" {
  statement {
    sid       = "ReadSecurityGroups"
    actions   = ["ec2:DescribeSecurityGroups", "ec2:DescribeSecurityGroupRules"]
    resources = ["*"]
  }

  statement {
    sid = "BastionIngressOnly"
    actions = [
      "ec2:AuthorizeSecurityGroupIngress",
      "ec2:RevokeSecurityGroupIngress",
    ]
    resources = ["arn:aws:ec2:${var.region}:${local.account_id}:security-group/*"]
    condition {
      test     = "StringEquals"
      variable = "aws:ResourceTag/Project"
      values   = [var.project]
    }
    condition {
      test     = "StringLike"
      variable = "aws:ResourceTag/Name"
      values   = ["${var.project}-*-bastion"]
    }
  }

  # The rule created by AuthorizeSecurityGroupIngress is a resource of its own.
  statement {
    sid       = "BastionIngressRules"
    actions   = ["ec2:AuthorizeSecurityGroupIngress", "ec2:RevokeSecurityGroupIngress"]
    resources = ["arn:aws:ec2:${var.region}:${local.account_id}:security-group-rule/*"]
  }
}

resource "aws_iam_policy" "runner_access" {
  name        = "${var.project}-runner-access"
  path        = "/pipelines/"
  description = "Add and remove the address of a GitHub runner on the bastion security group."
  policy      = data.aws_iam_policy_document.runner_access.json
}

resource "aws_iam_role_policy_attachment" "runner_access" {
  for_each   = toset(["config", "app"])
  role       = aws_iam_role.pipeline[each.key].name
  policy_arn = aws_iam_policy.runner_access.arn
}
