# Security groups (SEC1, SEC2). Every group starts empty: Terraform removes the
# allow-all egress rule AWS adds by default, so only the rules below exist.
# Each rule refers to a line of the flow matrix in docs/matrice-flux.md.
#
#   Internet --443/80--> public_lb --NodePorts--> worker
#   admin --22--> bastion --22--> node
#   bastion --6443--> api_lb --6443--> control_plane
#   node <--> node: kubelet, etcd, Calico VXLAN, metrics

locals {
  groups = {
    bastion       = "Bastion: SSH from administrators, SSH and Kubernetes API towards the cluster."
    public_lb     = "Public load balancer: HTTPS (and HTTP for ACME and redirection) from the Internet."
    api_lb        = "Internal load balancer of the Kubernetes API (port 6443)."
    node          = "Every Kubernetes node: administration and intra-cluster traffic."
    control_plane = "Kubernetes control plane nodes: API server and etcd."
    worker        = "Kubernetes worker nodes: ingress traffic from the public load balancer."
  }

  # Ingress rules. Source: "cidr" (list of ranges) or "source" (another group).
  # allow_bastion_access_from_any_ip exists only for the VAE (access from the exam room)
  # and would not exist in a real deployment: SSH would always be limited to admin_cidrs.
  ingress_rules = merge(
    !var.allow_bastion_access_from_any_ip ? {
      for cidr in var.admin_cidrs : "bastion-ssh-admin-${cidr}" => {
        group       = "bastion", port = 22, to_port = 22, protocol = "tcp", cidr = cidr, source = null
        description = "F3 SSH from an administrator workstation"
      }
      } : {
      bastion-ssh-admin = {
        group       = "bastion", port = 22, to_port = 22, protocol = "tcp", cidr = "0.0.0.0/0", source = null
        description = "F3 SSH from any workstation"
      }
    },
    {
      public-lb-https = {
        group       = "public_lb", port = 443, to_port = 443, protocol = "tcp", cidr = "0.0.0.0/0", source = null
        description = "F1 HTTPS from the Internet"
      }
      public-lb-http = {
        group       = "public_lb", port = 80, to_port = 80, protocol = "tcp", cidr = "0.0.0.0/0", source = null
        description = "F1 HTTP from the Internet (ACME challenge, redirection to HTTPS)"
      }
      worker-ingress-http = {
        group       = "worker", port = var.ingress_http_node_port, to_port = var.ingress_http_node_port, protocol = "tcp", cidr = null, source = "public_lb"
        description = "F2 Ingress controller HTTP NodePort from the public load balancer"
      }
      worker-ingress-https = {
        group       = "worker", port = var.ingress_https_node_port, to_port = var.ingress_https_node_port, protocol = "tcp", cidr = null, source = "public_lb"
        description = "F2 Ingress controller HTTPS NodePort from the public load balancer"
      }
      node-ssh-bastion = {
        group       = "node", port = 22, to_port = 22, protocol = "tcp", cidr = null, source = "bastion"
        description = "F4 SSH administration from the bastion"
      }
      api-lb-bastion = {
        group       = "api_lb", port = 6443, to_port = 6443, protocol = "tcp", cidr = null, source = "bastion"
        description = "F6 Kubernetes API from the bastion"
      }
      api-lb-nodes = {
        group       = "api_lb", port = 6443, to_port = 6443, protocol = "tcp", cidr = null, source = "node"
        description = "F9 Kubernetes API from the nodes (kubelet, kubeadm join)"
      }
      control-plane-api-lb = {
        group       = "control_plane", port = 6443, to_port = 6443, protocol = "tcp", cidr = null, source = "api_lb"
        description = "F6 Kubernetes API from the internal load balancer"
      }
      control-plane-api-nodes = {
        group       = "control_plane", port = 6443, to_port = 6443, protocol = "tcp", cidr = null, source = "node"
        description = "F9 Kubernetes API from the nodes (kubernetes service)"
      }
      control-plane-etcd = {
        group       = "control_plane", port = 2379, to_port = 2380, protocol = "tcp", cidr = null, source = "control_plane"
        description = "F9 etcd client and peer traffic between control plane nodes"
      }
      node-kubelet = {
        group       = "node", port = 10250, to_port = 10250, protocol = "tcp", cidr = null, source = "node"
        description = "F9 kubelet API (API server, metrics)"
      }
      node-calico-vxlan = {
        group       = "node", port = 4789, to_port = 4789, protocol = "udp", cidr = null, source = "node"
        description = "F9 Calico VXLAN pod network"
      }
      node-calico-typha = {
        group       = "node", port = 5473, to_port = 5473, protocol = "tcp", cidr = null, source = "node"
        description = "F9 Calico Typha"
      }
      node-exporter = {
        group       = "node", port = 9100, to_port = 9100, protocol = "tcp", cidr = null, source = "node"
        description = "F9 Prometheus node exporter"
      }
    },
  )

  # Egress rules. Destination: "cidr" or "destination" (another group).
  egress_rules = {
    bastion-ssh-nodes = {
      group       = "bastion", port = 22, to_port = 22, protocol = "tcp", cidr = null, destination = "node"
      description = "F4 SSH to the nodes"
    }
    bastion-api-lb = {
      group       = "bastion", port = 6443, to_port = 6443, protocol = "tcp", cidr = null, destination = "api_lb"
      description = "F6 Kubernetes API through the internal load balancer"
    }
    bastion-https = {
      group       = "bastion", port = 443, to_port = 443, protocol = "tcp", cidr = "0.0.0.0/0", destination = null
      description = "F8 Package updates (HTTPS)"
    }
    bastion-http = {
      group       = "bastion", port = 80, to_port = 80, protocol = "tcp", cidr = "0.0.0.0/0", destination = null
      description = "F8 Package updates (HTTP, signed Ubuntu mirrors)"
    }
    public-lb-http = {
      group       = "public_lb", port = var.ingress_http_node_port, to_port = var.ingress_http_node_port, protocol = "tcp", cidr = null, destination = "worker"
      description = "F2 To the ingress controller HTTP NodePort"
    }
    public-lb-https = {
      group       = "public_lb", port = var.ingress_https_node_port, to_port = var.ingress_https_node_port, protocol = "tcp", cidr = null, destination = "worker"
      description = "F2 To the ingress controller HTTPS NodePort"
    }
    api-lb-control-plane = {
      group       = "api_lb", port = 6443, to_port = 6443, protocol = "tcp", cidr = null, destination = "control_plane"
      description = "F6 To the API servers"
    }
    node-intra-cluster = {
      group       = "node", port = -1, to_port = -1, protocol = "-1", cidr = null, destination = "node"
      description = "F9 Intra-cluster traffic (filtered on ingress above, NetworkPolicies in phase 3)"
    }
    node-api-lb = {
      group       = "node", port = 6443, to_port = 6443, protocol = "tcp", cidr = null, destination = "api_lb"
      description = "F9 Kubernetes API through the internal load balancer"
    }
    node-https = {
      group       = "node", port = 443, to_port = 443, protocol = "tcp", cidr = "0.0.0.0/0", destination = null
      description = "F8 Images, packages, S3 and AWS APIs through the NAT gateway"
    }
    node-http = {
      group       = "node", port = 80, to_port = 80, protocol = "tcp", cidr = "0.0.0.0/0", destination = null
      description = "F8 Package updates (HTTP, signed Ubuntu mirrors)"
    }
    node-smtp = {
      group       = "node", port = 587, to_port = 587, protocol = "tcp", cidr = "0.0.0.0/0", destination = null
      description = "F8 Alert e-mails to Amazon SES (SMTP with STARTTLS)"
    }
  }
}

resource "aws_security_group" "this" {
  for_each = local.groups

  name        = "${var.name}-${replace(each.key, "_", "-")}"
  description = each.value
  vpc_id      = var.vpc_id

  tags = { Name = "${var.name}-${replace(each.key, "_", "-")}" }
}

resource "aws_vpc_security_group_ingress_rule" "this" {
  for_each = local.ingress_rules

  security_group_id            = aws_security_group.this[each.value.group].id
  description                  = each.value.description
  ip_protocol                  = each.value.protocol
  from_port                    = each.value.protocol == "-1" ? null : each.value.port
  to_port                      = each.value.protocol == "-1" ? null : each.value.to_port
  cidr_ipv4                    = each.value.cidr
  referenced_security_group_id = each.value.source == null ? null : aws_security_group.this[each.value.source].id

  tags = { Name = each.key }
}

resource "aws_vpc_security_group_egress_rule" "this" {
  for_each = local.egress_rules

  security_group_id            = aws_security_group.this[each.value.group].id
  description                  = each.value.description
  ip_protocol                  = each.value.protocol
  from_port                    = each.value.protocol == "-1" ? null : each.value.port
  to_port                      = each.value.protocol == "-1" ? null : each.value.to_port
  cidr_ipv4                    = each.value.cidr
  referenced_security_group_id = each.value.destination == null ? null : aws_security_group.this[each.value.destination].id

  tags = { Name = each.key }
}
