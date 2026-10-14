# Without a NAT Gateway (see network.tf), tasks have no route to the public
# internet, so pulling images from ECR and shipping logs to CloudWatch must
# go over VPC endpoints instead. Set create_vpc_endpoints = false if the
# existing VPC already provides these (avoids duplicate endpoints).

resource "aws_vpc_endpoint" "ecr_api" {
  count               = var.create_vpc_endpoints ? 1 : 0
  vpc_id              = data.aws_vpc.existing.id
  service_name        = "com.amazonaws.${var.aws_region}.ecr.api"
  vpc_endpoint_type   = "Interface"
  subnet_ids          = var.private_subnet_ids
  security_group_ids  = [aws_security_group.vpc_endpoints[0].id]
  private_dns_enabled = true
}

resource "aws_vpc_endpoint" "ecr_dkr" {
  count               = var.create_vpc_endpoints ? 1 : 0
  vpc_id              = data.aws_vpc.existing.id
  service_name        = "com.amazonaws.${var.aws_region}.ecr.dkr"
  vpc_endpoint_type   = "Interface"
  subnet_ids          = var.private_subnet_ids
  security_group_ids  = [aws_security_group.vpc_endpoints[0].id]
  private_dns_enabled = true
}

resource "aws_vpc_endpoint" "logs" {
  count               = var.create_vpc_endpoints ? 1 : 0
  vpc_id              = data.aws_vpc.existing.id
  service_name        = "com.amazonaws.${var.aws_region}.logs"
  vpc_endpoint_type   = "Interface"
  subnet_ids          = var.private_subnet_ids
  security_group_ids  = [aws_security_group.vpc_endpoints[0].id]
  private_dns_enabled = true
}

# ECR image layers are stored in S3; the dkr endpoint handles layer pulls in
# most regions today, but a Gateway endpoint is free and removes any doubt.
# Needs the private subnets' route table IDs, which this config doesn't own
# (existing VPC) -- supply them via private_route_table_ids if the existing
# VPC doesn't already have an S3 gateway endpoint.
resource "aws_vpc_endpoint" "s3" {
  count             = var.create_vpc_endpoints && length(var.private_route_table_ids) > 0 ? 1 : 0
  vpc_id            = data.aws_vpc.existing.id
  service_name      = "com.amazonaws.${var.aws_region}.s3"
  vpc_endpoint_type = "Gateway"
  route_table_ids   = var.private_route_table_ids
}
