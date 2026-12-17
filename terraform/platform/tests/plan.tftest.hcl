# Offline tests of the platform stack: "terraform test" with a mocked AWS provider.
# No credentials needed, nothing is created. Run with: make test
# (TF_WORKSPACE=preprod is set by the Makefile, as terraform test runs outside the
# real workspaces.)

mock_provider "aws" {
  mock_data "aws_iam_policy_document" {
    defaults = {
      json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}"
    }
  }
  mock_data "aws_ssm_parameter" {
    defaults = {
      insecure_value = "ami-0123456789abcdef0"
    }
  }
  mock_resource "aws_lb" {
    defaults = {
      arn = "arn:aws:elasticloadbalancing:eu-west-3:123456789012:loadbalancer/net/mock/0123456789abcdef"
    }
  }
  mock_resource "aws_lb_target_group" {
    defaults = {
      arn = "arn:aws:elasticloadbalancing:eu-west-3:123456789012:targetgroup/mock/0123456789abcdef"
    }
  }
  mock_resource "aws_iam_role" {
    defaults = {
      arn = "arn:aws:iam::123456789012:role/vae/mock"
    }
  }
  mock_resource "aws_s3_bucket" {
    defaults = {
      arn = "arn:aws:s3:::mock-bucket"
    }
  }
  mock_data "aws_region" {
    defaults = {
      region = "eu-west-3"
    }
  }
  mock_data "aws_caller_identity" {
    defaults = {
      account_id = "123456789012"
    }
  }
}

variables {
  admin_cidrs    = ["203.0.113.10/32"]
  ssh_public_key = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAITestKeyOnly test"
}

run "preprod_defaults" {
  command = apply # mocked provider: nothing is created

  variables {
    vpc_cidr         = "10.10.0.0/16"
    public_hostnames = ["preprod.example.test"]
  }

  assert {
    condition     = length(module.network.public_subnet_ids) == 3 && length(module.network.private_subnet_ids) == 3
    error_message = "Expected one public and one private subnet per zone."
  }

  assert {
    condition     = module.network.nat_gateway_count == 1
    error_message = "A single NAT gateway is expected by default."
  }

  assert {
    condition     = length(module.compute.control_plane_nodes) == 3 && length(module.compute.worker_nodes) == 3
    error_message = "Expected three control plane and three worker nodes."
  }

  assert {
    condition     = toset([for n in module.compute.control_plane_nodes : n.zone]) == toset(["eu-west-3a", "eu-west-3b", "eu-west-3c"])
    error_message = "Control plane nodes must be spread over the three zones."
  }

  assert {
    condition     = aws_route53_record.api.name == "api.preprod.vae-ambre-bertucci.eu" && aws_route53_record.api.type == "CNAME"
    error_message = "The Kubernetes API needs the stable name api.<environment>.<domain> (kubeadm controlPlaneEndpoint)."
  }
}

run "nat_per_zone" {
  command = plan

  variables {
    vpc_cidr           = "10.20.0.0/16"
    public_hostnames   = ["example.test"]
    nat_gateway_per_az = true
  }

  assert {
    condition     = module.network.nat_gateway_count == 3
    error_message = "nat_gateway_per_az must create one NAT gateway per zone."
  }
}

run "refuse_open_ssh" {
  command = plan

  variables {
    vpc_cidr         = "10.10.0.0/16"
    public_hostnames = ["preprod.example.test"]
    admin_cidrs      = ["0.0.0.0/0"]
  }

  expect_failures = [var.admin_cidrs]
}

run "pipeline_key_in_cloud_init" {
  command = plan

  variables {
    vpc_cidr                = "10.10.0.0/16"
    public_hostnames        = ["preprod.example.test"]
    pipeline_ssh_public_key = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIPipelineKeyOnly vae-pipeline"
  }

  assert {
    condition     = strcontains(module.compute.user_data, "#cloud-config") && strcontains(module.compute.user_data, "vae-pipeline")
    error_message = "The pipeline key must be added to the ubuntu account by cloud-init."
  }
}

run "no_pipeline_key_no_user_data" {
  command = plan

  # Set explicitly: the infra pipeline exports TF_VAR_pipeline_ssh_public_key.
  variables {
    vpc_cidr                = "10.10.0.0/16"
    public_hostnames        = ["preprod.example.test"]
    pipeline_ssh_public_key = ""
  }

  assert {
    condition     = module.compute.user_data == null
    error_message = "Without a pipeline key, the instances get no user data."
  }
}
