locals {
  name            = var.project_name
  ecr_repository  = aws_ecr_repository.app.repository_url
  container_image = "${local.ecr_repository}:${var.image_tag}"
}
