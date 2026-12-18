output "alb_dns_name" {
  description = "Internal DNS name of the ALB (not internet-resolvable). Point MCP clients inside the VPC / connected network at https://<this>/mcp, or a private Route 53 record aliased to it."
  value       = aws_lb.main.dns_name
}

output "service_url" {
  description = "MCP endpoint URL, if domain_name is set."
  value       = var.domain_name == null ? null : "https://${var.domain_name}/mcp"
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
