# Uses a pre-existing VPC with exactly two private subnets. This config
# creates no VPC, no public subnet, no Internet Gateway, and no NAT Gateway
# — everything here (ALB included) is deployed as private-only, reachable
# from within the VPC or whatever's peered/connected to it (VPN, Direct
# Connect, Transit Gateway, peering), which is managed outside this config.
#
# Consequence: without a NAT Gateway, tasks have no path to the public
# internet. Pulling images from ECR and shipping logs to CloudWatch must go
# over VPC endpoints (see endpoints.tf) — either the ones this config
# creates, or ones the existing VPC already has. If the VPC already has
# them, set create_vpc_endpoints = false to avoid duplicates.

data "aws_vpc" "existing" {
  id = var.vpc_id
}

data "aws_subnet" "private" {
  count = length(var.private_subnet_ids)
  id    = var.private_subnet_ids[count.index]
}
