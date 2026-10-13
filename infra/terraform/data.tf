data "aws_availability_zones" "available" {
  state = "available"
}

data "aws_caller_identity" "current" {}

# ECS-optimized AMI with GPU drivers preinstalled, for the GPU compute pool's
# Auto Scaling Group.
data "aws_ssm_parameter" "ecs_gpu_ami" {
  name = "/aws/service/ecs/optimized-ami/amazon-linux-2/gpu/recommended/image_id"
}

locals {
  azs             = slice(data.aws_availability_zones.available.names, 0, var.az_count)
  name            = var.project_name
  namespace_name  = "${var.project_name}.local"
  ecr_repository  = aws_ecr_repository.app.repository_url
  container_image = "${local.ecr_repository}:${var.image_tag}"
}
