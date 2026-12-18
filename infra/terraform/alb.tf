resource "aws_lb" "main" {
  name               = "${local.name}-alb"
  internal           = true
  load_balancer_type = "application"
  security_groups    = [aws_security_group.alb.id]
  subnets            = var.private_subnet_ids

  # recommend/parameter_importance calls can run for minutes with no bytes on
  # the wire; the 60s default would cut them off.
  idle_timeout = var.alb_idle_timeout_seconds
}

resource "aws_lb_target_group" "gateway" {
  name        = "${local.name}-gateway"
  port        = var.container_port
  protocol    = "HTTP"
  vpc_id      = data.aws_vpc.existing.id
  target_type = "ip"

  health_check {
    protocol = "HTTP"
    path     = "/"
    # The MCP streamable-http endpoint doesn't currently expose a dedicated
    # health-check route, so any HTTP response (even a 4xx from a GET
    # against the MCP endpoint) is treated as "the process is alive". Add a
    # real /healthz route to baybe_mcp.server and tighten this matcher
    # before relying on it for production traffic.
    matcher             = "200-499"
    interval            = 30
    healthy_threshold   = 2
    unhealthy_threshold = 3
  }
}

resource "aws_lb_listener" "http" {
  load_balancer_arn = aws_lb.main.arn
  port              = 80
  protocol          = "HTTP"

  default_action {
    type = "redirect"
    redirect {
      port        = "443"
      protocol    = "HTTPS"
      status_code = "HTTP_301"
    }
  }
}

resource "aws_lb_listener" "https" {
  load_balancer_arn = aws_lb.main.arn
  port              = 443
  protocol          = "HTTPS"
  ssl_policy        = "ELBSecurityPolicy-TLS13-1-2-2021-06"
  certificate_arn   = local.certificate_arn

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.gateway.arn
  }
}
