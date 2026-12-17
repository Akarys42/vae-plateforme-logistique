variable "name" {
  description = "Name prefix of the resources."
  type        = string
}

variable "vpc_cidr" {
  description = "VPC address range (a /16 is expected)."
  type        = string
}

variable "availability_zones" {
  description = "Availability zones, one public and one private subnet in each."
  type        = list(string)
}

variable "nat_gateway_per_az" {
  description = "One NAT gateway per zone instead of a single shared one."
  type        = bool
}
