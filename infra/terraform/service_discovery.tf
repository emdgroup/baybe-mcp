# HTTP namespace used by ECS Service Connect so the gateway can reach the
# compute pools at stable DNS-like names (e.g. "compute-cpu", "compute-gpu")
# without a separate internal load balancer.
resource "aws_service_discovery_http_namespace" "main" {
  name = local.namespace_name
}
