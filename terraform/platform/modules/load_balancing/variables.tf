variable "name" {
  description = "Name prefix of the resources."
  type        = string
}

variable "short_name" {
  description = "Short name prefix for load balancers and target groups (32 characters at most)."
  type        = string
}

variable "vpc_id" {
  description = "VPC ID."
  type        = string
}

variable "public_subnet_ids" {
  description = "Public subnet IDs by zone."
  type        = map(string)
}

variable "private_subnet_ids" {
  description = "Private subnet IDs by zone."
  type        = map(string)
}

variable "public_lb_security_group_id" {
  description = "Security group of the public load balancer."
  type        = string
}

variable "api_lb_security_group_id" {
  description = "Security group of the internal API load balancer."
  type        = string
}

variable "control_plane_instance_ids" {
  description = "Control plane instance IDs by node name."
  type        = map(string)
}

variable "worker_instance_ids" {
  description = "Worker instance IDs by node name."
  type        = map(string)
}

variable "ingress_http_node_port" {
  description = "NodePort of the ingress controller for HTTP."
  type        = number
}

variable "ingress_https_node_port" {
  description = "NodePort of the ingress controller for HTTPS."
  type        = number
}

variable "zone_id" {
  description = "Route 53 hosted zone ID."
  type        = string
}

variable "public_hostnames" {
  description = "DNS names pointing to the public load balancer."
  type        = list(string)
}
