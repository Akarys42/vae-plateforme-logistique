output "public_lb_dns_name" {
  description = "DNS name of the public load balancer."
  value       = aws_lb.public.dns_name
}

output "api_lb_dns_name" {
  description = "DNS name of the internal Kubernetes API load balancer."
  value       = aws_lb.api.dns_name
}
