# CPU compute pool. See the note on enable_compute_pools in variables.tf:
# this is provisioned infrastructure that nothing calls yet, pending the
# gateway-side routing logic described in the architecture proposal.

resource "aws_ecs_task_definition" "compute_cpu" {
  count                    = var.enable_compute_pools ? 1 : 0
  family                   = "${local.name}-compute-cpu"
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = var.compute_cpu_cpu
  memory                   = var.compute_cpu_memory
  execution_role_arn       = aws_iam_role.task_execution.arn
  task_role_arn            = aws_iam_role.task.arn

  container_definitions = jsonencode([
    {
      name      = "compute-cpu"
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
        { name = "SERVICE_ROLE", value = "compute-cpu" },
      ]
      logConfiguration = {
        logDriver = "awslogs"
        options = {
          "awslogs-group"         = aws_cloudwatch_log_group.compute_cpu[0].name
          "awslogs-region"        = var.aws_region
          "awslogs-stream-prefix" = "compute-cpu"
        }
      }
    }
  ])
}

resource "aws_ecs_service" "compute_cpu" {
  count           = var.enable_compute_pools ? 1 : 0
  name            = "${local.name}-compute-cpu"
  cluster         = aws_ecs_cluster.main.id
  task_definition = aws_ecs_task_definition.compute_cpu[0].arn
  desired_count   = var.compute_cpu_min_count
  launch_type     = "FARGATE"

  network_configuration {
    subnets         = aws_subnet.private[*].id
    security_groups = [aws_security_group.compute.id]
  }

  service_connect_configuration {
    enabled   = true
    namespace = aws_service_discovery_http_namespace.main.arn

    service {
      port_name      = "mcp"
      discovery_name = "compute-cpu"
      client_alias {
        port = var.container_port
      }
    }
  }

  lifecycle {
    ignore_changes = [desired_count] # left to Application Auto Scaling
  }
}
