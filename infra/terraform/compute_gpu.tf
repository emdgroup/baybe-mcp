# GPU compute pool. Same caveat as compute_cpu.tf: gated behind
# enable_compute_pools until the gateway can actually route to it. Fargate
# has no GPU support, so this pool runs ECS-on-EC2 with a capacity provider
# that scales the underlying Auto Scaling Group from zero.

resource "aws_launch_template" "gpu" {
  count         = var.enable_compute_pools ? 1 : 0
  name_prefix   = "${local.name}-gpu-"
  image_id      = data.aws_ssm_parameter.ecs_gpu_ami.value
  instance_type = var.gpu_instance_type

  iam_instance_profile {
    arn = aws_iam_instance_profile.gpu_instance[0].arn
  }

  vpc_security_group_ids = [aws_security_group.compute.id]

  user_data = base64encode(<<-EOF
    #!/bin/bash
    echo ECS_CLUSTER=${aws_ecs_cluster.main.name} >> /etc/ecs/ecs.config
    echo ECS_ENABLE_GPU_SUPPORT=true >> /etc/ecs/ecs.config
  EOF
  )

  tag_specifications {
    resource_type = "instance"
    tags          = { Name = "${local.name}-gpu" }
  }

  lifecycle { create_before_destroy = true }
}

resource "aws_autoscaling_group" "gpu" {
  count               = var.enable_compute_pools ? 1 : 0
  name_prefix         = "${local.name}-gpu-"
  vpc_zone_identifier = aws_subnet.private[*].id
  min_size            = 0
  max_size            = var.gpu_pool_max_instances
  desired_capacity    = 0

  launch_template {
    id      = aws_launch_template.gpu[0].id
    version = "$Latest"
  }

  # Required so ECS capacity-provider managed scaling can safely scale this
  # group (it won't terminate an instance that still has tasks on it).
  protect_from_scale_in = true

  tag {
    key                 = "AmazonECSManaged"
    value               = "true"
    propagate_at_launch = true
  }

  lifecycle { create_before_destroy = true }
}

resource "aws_ecs_capacity_provider" "gpu" {
  count = var.enable_compute_pools ? 1 : 0
  name  = "${local.name}-gpu"

  auto_scaling_group_provider {
    auto_scaling_group_arn         = aws_autoscaling_group.gpu[0].arn
    managed_termination_protection = "ENABLED"

    managed_scaling {
      status                    = "ENABLED"
      target_capacity           = 100
      minimum_scaling_step_size = 1
      maximum_scaling_step_size = 1
    }
  }
}

resource "aws_ecs_task_definition" "compute_gpu" {
  count                    = var.enable_compute_pools ? 1 : 0
  family                   = "${local.name}-compute-gpu"
  requires_compatibilities = ["EC2"]
  network_mode             = "awsvpc"
  cpu                      = 4096
  memory                   = 15360
  execution_role_arn       = aws_iam_role.task_execution.arn
  task_role_arn            = aws_iam_role.task.arn

  container_definitions = jsonencode([
    {
      name      = "compute-gpu"
      image     = local.container_image
      essential = true
      portMappings = [
        {
          containerPort = var.container_port
          protocol      = "tcp"
          name          = "mcp"
        }
      ]
      environment = [
        { name = "SERVICE_ROLE", value = "compute-gpu" },
      ]
      resourceRequirements = [
        { type = "GPU", value = "1" }
      ]
      logConfiguration = {
        logDriver = "awslogs"
        options = {
          "awslogs-group"         = aws_cloudwatch_log_group.compute_gpu[0].name
          "awslogs-region"        = var.aws_region
          "awslogs-stream-prefix" = "compute-gpu"
        }
      }
    }
  ])
}

resource "aws_ecs_service" "compute_gpu" {
  count           = var.enable_compute_pools ? 1 : 0
  name            = "${local.name}-compute-gpu"
  cluster         = aws_ecs_cluster.main.id
  task_definition = aws_ecs_task_definition.compute_gpu[0].arn
  # Starts at zero; scaled up from a custom CloudWatch metric the gateway
  # publishes when it routes a call here (see autoscaling.tf). Nothing
  # publishes that metric yet (see enable_compute_pools note).
  desired_count = 0

  capacity_provider_strategy {
    capacity_provider = aws_ecs_capacity_provider.gpu[0].name
    weight            = 1
    base              = 0
  }

  network_configuration {
    subnets         = aws_subnet.private[*].id
    security_groups = [aws_security_group.compute.id]
  }

  service_connect_configuration {
    enabled   = true
    namespace = aws_service_discovery_http_namespace.main.arn

    service {
      port_name      = "mcp"
      discovery_name = "compute-gpu"
      client_alias {
        port = var.container_port
      }
    }
  }

  depends_on = [aws_ecs_cluster_capacity_providers.main]

  lifecycle {
    ignore_changes = [desired_count] # left to Application Auto Scaling
  }
}
