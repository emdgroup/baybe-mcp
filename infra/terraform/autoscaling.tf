# Gateway: scales on ALB request rate -> this is what addresses the primary
# "concurrency" scaling goal.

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

# Outside business hours, pin capacity to 0 (max 0 too, so target tracking
# can't scale it back up); restore the normal range in the morning.
resource "aws_appautoscaling_scheduled_action" "gateway_scale_down" {
  count              = var.business_hours_schedule == null ? 0 : 1
  name               = "${local.name}-gateway-off-hours"
  service_namespace  = aws_appautoscaling_target.gateway.service_namespace
  resource_id        = aws_appautoscaling_target.gateway.resource_id
  scalable_dimension = aws_appautoscaling_target.gateway.scalable_dimension
  schedule           = var.business_hours_schedule.scale_down_cron
  timezone           = var.business_hours_schedule.timezone

  scalable_target_action {
    min_capacity = 0
    max_capacity = 0
  }
}

resource "aws_appautoscaling_scheduled_action" "gateway_scale_up" {
  count              = var.business_hours_schedule == null ? 0 : 1
  name               = "${local.name}-gateway-business-hours"
  service_namespace  = aws_appautoscaling_target.gateway.service_namespace
  resource_id        = aws_appautoscaling_target.gateway.resource_id
  scalable_dimension = aws_appautoscaling_target.gateway.scalable_dimension
  schedule           = var.business_hours_schedule.scale_up_cron
  timezone           = var.business_hours_schedule.timezone

  scalable_target_action {
    min_capacity = var.gateway_min_count
    max_capacity = var.gateway_max_count
  }
}
