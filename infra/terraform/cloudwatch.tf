resource "aws_cloudwatch_log_group" "gateway" {
  name              = "/ecs/${local.name}/gateway"
  retention_in_days = var.log_retention_days
}

resource "aws_cloudwatch_log_group" "compute_cpu" {
  count             = var.enable_compute_pools ? 1 : 0
  name              = "/ecs/${local.name}/compute-cpu"
  retention_in_days = var.log_retention_days
}

resource "aws_cloudwatch_log_group" "compute_gpu" {
  count             = var.enable_compute_pools ? 1 : 0
  name              = "/ecs/${local.name}/compute-gpu"
  retention_in_days = var.log_retention_days
}
