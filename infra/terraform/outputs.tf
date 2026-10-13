output "alb_dns_name" {
  description = "Public DNS name of the ALB. Point your MCP client at https://<this>/mcp (or a CNAME to it)."
  value       = aws_lb.main.dns_name
}

output "ecr_repository_url" {
  description = "Push images here; CI tags with the git SHA and passes it as -var image_tag."
  value       = aws_ecr_repository.app.repository_url
}

output "ecs_cluster_name" {
  value = aws_ecs_cluster.main.name
}

output "gateway_service_name" {
  value = aws_ecs_service.gateway.name
}

output "compute_cpu_service_name" {
  value = var.enable_compute_pools ? aws_ecs_service.compute_cpu[0].name : null
}

output "compute_gpu_service_name" {
  value = var.enable_compute_pools ? aws_ecs_service.compute_gpu[0].name : null
}

output "service_discovery_namespace" {
  value = aws_service_discovery_http_namespace.main.name
}
