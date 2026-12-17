# Two Network Load Balancers spread over the three zones (BF4, HA1, HA6):
#   - public: TCP 443 and 80 to the ingress controller NodePorts on the workers.
#     TLS ends in NGINX Ingress with cert-manager certificates, so the load balancer
#     passes TCP through and needs no ACM certificate;
#   - internal: TCP 6443 to the API servers, reachable from the private network only.

locals {
  public_listeners = {
    https = { port = 443, node_port = var.ingress_https_node_port }
    http  = { port = 80, node_port = var.ingress_http_node_port }
  }

  worker_targets = {
    for pair in setproduct(keys(local.public_listeners), keys(var.worker_instance_ids)) :
    "${pair[0]}-${pair[1]}" => { listener = pair[0], instance_id = var.worker_instance_ids[pair[1]] }
  }
}

# --- Public load balancer ---------------------------------------------------------------

resource "aws_lb" "public" {
  name               = "${var.short_name}-public"
  load_balancer_type = "network"
  internal           = false
  subnets            = values(var.public_subnet_ids)
  security_groups    = [var.public_lb_security_group_id]

  # Each load balancer node may forward to a worker in another zone: losing a worker
  # does not leave its zone's entry point without a target (HA2).
  enable_cross_zone_load_balancing = true

  tags = { Name = "${var.name}-public" }
}

resource "aws_lb_target_group" "ingress" {
  for_each = local.public_listeners

  name                 = "${var.short_name}-${each.key}"
  port                 = each.value.node_port
  protocol             = "TCP"
  target_type          = "instance"
  vpc_id               = var.vpc_id
  deregistration_delay = 30

  health_check {
    protocol            = "TCP"
    interval            = 10
    healthy_threshold   = 3
    unhealthy_threshold = 3
  }
}

resource "aws_lb_target_group_attachment" "ingress" {
  for_each = local.worker_targets

  target_group_arn = aws_lb_target_group.ingress[each.value.listener].arn
  target_id        = each.value.instance_id
}

resource "aws_lb_listener" "public" {
  for_each = local.public_listeners

  load_balancer_arn = aws_lb.public.arn
  port              = each.value.port
  protocol          = "TCP"

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.ingress[each.key].arn
  }
}

resource "aws_route53_record" "public" {
  for_each = toset(var.public_hostnames)

  zone_id = var.zone_id
  name    = each.value
  type    = "A"

  alias {
    name                   = aws_lb.public.dns_name
    zone_id                = aws_lb.public.zone_id
    evaluate_target_health = true
  }
}

# --- Internal Kubernetes API load balancer ----------------------------------------------

resource "aws_lb" "api" {
  name               = "${var.short_name}-api"
  load_balancer_type = "network"
  internal           = true
  subnets            = values(var.private_subnet_ids)
  security_groups    = [var.api_lb_security_group_id]

  enable_cross_zone_load_balancing = true

  tags = { Name = "${var.name}-api" }
}

resource "aws_lb_target_group" "api" {
  name                 = "${var.short_name}-api"
  port                 = 6443
  protocol             = "TCP"
  target_type          = "instance"
  vpc_id               = var.vpc_id
  deregistration_delay = 30

  # Without this, a control plane node calling the API through the load balancer can
  # be routed to itself and the connection hangs (NLB hairpinning). The targets then
  # see the load balancer address, allowed through its security group.
  preserve_client_ip = false

  health_check {
    protocol            = "HTTPS"
    path                = "/readyz"
    port                = "6443"
    interval            = 10
    healthy_threshold   = 2
    unhealthy_threshold = 2
  }
}

resource "aws_lb_target_group_attachment" "api" {
  for_each = var.control_plane_instance_ids

  target_group_arn = aws_lb_target_group.api.arn
  target_id        = each.value
}

resource "aws_lb_listener" "api" {
  load_balancer_arn = aws_lb.api.arn
  port              = 6443
  protocol          = "TCP"

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.api.arn
  }
}
