# --- Gateway: scales on ALB request rate -> this is what addresses the ---
# --- primary "concurrency" scaling goal, and works today.               --

resource "aws_appautoscaling_target" "gateway" {
  service_namespace  = "ecs"
  resource_id        = "service/${aws_ecs_cluster.main.name}/${aws_ecs_service.gateway.name}"
  scalable_dimension = "ecs:service:DesiredCount"
  min_capacity       = var.gateway_min_count
  max_capacity       = var.gateway_max_count
}

resource "aws_appautoscaling_policy" "gateway_requests" {
  name               = "${local.name}-gateway-requests"
  policy_type        = "TargetTrackingScaling"
  service_namespace  = aws_appautoscaling_target.gateway.service_namespace
  resource_id        = aws_appautoscaling_target.gateway.resource_id
  scalable_dimension = aws_appautoscaling_target.gateway.scalable_dimension

  target_tracking_scaling_policy_configuration {
    predefined_metric_specification {
      predefined_metric_type = "ALBRequestCountPerTarget"
      resource_label         = "${aws_lb.main.arn_suffix}/${aws_lb_target_group.gateway.arn_suffix}"
    }
    target_value       = var.gateway_requests_per_target
    scale_in_cooldown  = 120
    scale_out_cooldown = 30
  }
}

# --- CPU compute pool: scales on CPU utilization --------------------------

resource "aws_appautoscaling_target" "compute_cpu" {
  count              = var.enable_compute_pools ? 1 : 0
  service_namespace  = "ecs"
  resource_id        = "service/${aws_ecs_cluster.main.name}/${aws_ecs_service.compute_cpu[0].name}"
  scalable_dimension = "ecs:service:DesiredCount"
  min_capacity       = var.compute_cpu_min_count
  max_capacity       = var.compute_cpu_max_count
}

resource "aws_appautoscaling_policy" "compute_cpu_utilization" {
  count              = var.enable_compute_pools ? 1 : 0
  name               = "${local.name}-compute-cpu-utilization"
  policy_type        = "TargetTrackingScaling"
  service_namespace  = aws_appautoscaling_target.compute_cpu[0].service_namespace
  resource_id        = aws_appautoscaling_target.compute_cpu[0].resource_id
  scalable_dimension = aws_appautoscaling_target.compute_cpu[0].scalable_dimension

  target_tracking_scaling_policy_configuration {
    predefined_metric_specification {
      predefined_metric_type = "ECSServiceAverageCPUUtilization"
    }
    target_value       = 60
    scale_in_cooldown  = 120
    scale_out_cooldown = 60
  }
}

# --- GPU compute pool: scales from zero on a custom metric ----------------
#
# Target tracking doesn't fit a "mostly idle, scale from zero" workload well,
# so this uses step scaling driven by a custom CloudWatch metric
# (BaybeMcp/compute-gpu/PendingRequests) that the gateway's routing logic
# must publish (see the IAM policy in iam.tf granting PutMetricData under
# the "BaybeMcp" namespace). Nothing publishes this metric until that
# application code exists — see the enable_compute_pools note.

resource "aws_appautoscaling_target" "compute_gpu" {
  count              = var.enable_compute_pools ? 1 : 0
  service_namespace  = "ecs"
  resource_id        = "service/${aws_ecs_cluster.main.name}/${aws_ecs_service.compute_gpu[0].name}"
  scalable_dimension = "ecs:service:DesiredCount"
  min_capacity       = 0
  max_capacity       = var.gpu_pool_max_tasks
}

resource "aws_appautoscaling_policy" "compute_gpu_scale_out" {
  count              = var.enable_compute_pools ? 1 : 0
  name               = "${local.name}-compute-gpu-scale-out"
  policy_type        = "StepScaling"
  service_namespace  = aws_appautoscaling_target.compute_gpu[0].service_namespace
  resource_id        = aws_appautoscaling_target.compute_gpu[0].resource_id
  scalable_dimension = aws_appautoscaling_target.compute_gpu[0].scalable_dimension

  step_scaling_policy_configuration {
    adjustment_type         = "ChangeInCapacity"
    cooldown                = 120
    metric_aggregation_type = "Maximum"

    step_adjustment {
      scaling_adjustment          = 1
      metric_interval_lower_bound = 0
    }
  }
}

resource "aws_appautoscaling_policy" "compute_gpu_scale_in" {
  count              = var.enable_compute_pools ? 1 : 0
  name               = "${local.name}-compute-gpu-scale-in"
  policy_type        = "StepScaling"
  service_namespace  = aws_appautoscaling_target.compute_gpu[0].service_namespace
  resource_id        = aws_appautoscaling_target.compute_gpu[0].resource_id
  scalable_dimension = aws_appautoscaling_target.compute_gpu[0].scalable_dimension

  step_scaling_policy_configuration {
    adjustment_type         = "ExactCapacity"
    cooldown                = 300
    metric_aggregation_type = "Maximum"

    step_adjustment {
      scaling_adjustment          = 0
      metric_interval_upper_bound = 0
    }
  }
}

resource "aws_cloudwatch_metric_alarm" "gpu_pending_requests_high" {
  count               = var.enable_compute_pools ? 1 : 0
  alarm_name          = "${local.name}-gpu-pending-requests-high"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 1
  threshold           = 0
  period              = 60
  statistic           = "Maximum"
  namespace           = "BaybeMcp"
  metric_name         = "PendingRequests"
  dimensions          = { Pool = "compute-gpu" }
  treat_missing_data  = "notBreaching"

  alarm_actions = [aws_appautoscaling_policy.compute_gpu_scale_out[0].arn]
}

resource "aws_cloudwatch_metric_alarm" "gpu_pending_requests_idle" {
  count               = var.enable_compute_pools ? 1 : 0
  alarm_name          = "${local.name}-gpu-pending-requests-idle"
  comparison_operator = "LessThanOrEqualToThreshold"
  evaluation_periods  = 5
  threshold           = 0
  period              = 60
  statistic           = "Maximum"
  namespace           = "BaybeMcp"
  metric_name         = "PendingRequests"
  dimensions          = { Pool = "compute-gpu" }
  treat_missing_data  = "notBreaching"

  alarm_actions = [aws_appautoscaling_policy.compute_gpu_scale_in[0].arn]
}
