locals {
  # Defaults to the VPC's own CIDR so anything inside the VPC can reach the
  # gateway; widen with allowed_ingress_cidr_blocks for connected networks
  # (peered VPCs, on-prem over Direct Connect/VPN) that should also reach
  # this internal ALB.
  alb_ingress_cidr_blocks = length(var.allowed_ingress_cidr_blocks) > 0 ? var.allowed_ingress_cidr_blocks : [data.aws_vpc.existing.cidr_block]
}

resource "aws_security_group" "alb" {
  name_prefix = "${local.name}-alb-"
  description = "Internal ALB ingress (no public exposure: see network.tf)"
  vpc_id      = data.aws_vpc.existing.id

  ingress {
    description = "HTTPS from the VPC / connected networks"
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = local.alb_ingress_cidr_blocks
  }

  ingress {
    description = "HTTP from the VPC / connected networks (redirected to HTTPS)"
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = local.alb_ingress_cidr_blocks
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  lifecycle { create_before_destroy = true }
  tags = { Name = "${local.name}-alb-sg" }
}

resource "aws_security_group" "gateway" {
  name_prefix = "${local.name}-gateway-"
  description = "MCP gateway tasks"
  vpc_id      = data.aws_vpc.existing.id

  ingress {
    description     = "From ALB"
    from_port       = var.container_port
    to_port         = var.container_port
    protocol        = "tcp"
    security_groups = [aws_security_group.alb.id]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  lifecycle { create_before_destroy = true }
  tags = { Name = "${local.name}-gateway-sg" }
}

resource "aws_security_group" "compute" {
  name_prefix = "${local.name}-compute-"
  description = "CPU/GPU compute-pool tasks, reachable only from the gateway"
  vpc_id      = data.aws_vpc.existing.id

  ingress {
    description     = "From gateway (Service Connect)"
    from_port       = var.container_port
    to_port         = var.container_port
    protocol        = "tcp"
    security_groups = [aws_security_group.gateway.id]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  lifecycle { create_before_destroy = true }
  tags = { Name = "${local.name}-compute-sg" }
}

resource "aws_security_group" "vpc_endpoints" {
  count       = var.create_vpc_endpoints ? 1 : 0
  name_prefix = "${local.name}-vpce-"
  description = "Interface VPC endpoints (ECR, CloudWatch Logs), reachable from gateway/compute tasks"
  vpc_id      = data.aws_vpc.existing.id

  ingress {
    description     = "HTTPS from gateway tasks"
    from_port       = 443
    to_port         = 443
    protocol        = "tcp"
    security_groups = [aws_security_group.gateway.id, aws_security_group.compute.id]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  lifecycle { create_before_destroy = true }
  tags = { Name = "${local.name}-vpce-sg" }
}
