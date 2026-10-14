variable "project_name" {
  description = "Name prefix for all resources."
  type        = string
  default     = "baybe-mcp"
}

variable "aws_region" {
  description = "AWS region to deploy into."
  type        = string
}

variable "tags" {
  description = "Extra tags applied to all resources."
  type        = map(string)
  default     = {}
}

# --- Networking: this config uses a pre-existing VPC, not one it creates --

variable "vpc_id" {
  description = "ID of the existing VPC to deploy into. This config creates no VPC, no public subnet, no Internet Gateway, and no NAT Gateway — see network.tf."
  type        = string
}

variable "private_subnet_ids" {
  description = "The existing VPC's two private subnets. Every resource here (including the ALB, which is internal) is placed in these."
  type        = list(string)

  validation {
    condition     = length(var.private_subnet_ids) == 2
    error_message = "Exactly two private subnet IDs are expected (the existing VPC has only two)."
  }
}

variable "allowed_ingress_cidr_blocks" {
  description = "CIDR blocks allowed to reach the internal ALB. Defaults to the VPC's own CIDR; widen for connected networks (peered VPCs, on-prem via Direct Connect/VPN) that also need access."
  type        = list(string)
  default     = []
}

variable "create_vpc_endpoints" {
  description = "Create Interface VPC endpoints for ECR/CloudWatch Logs. There's no NAT Gateway, so tasks need these (or equivalents the existing VPC already has) to pull images and ship logs. Set to false if the existing VPC already provides them."
  type        = bool
  default     = true
}

variable "private_route_table_ids" {
  description = "Route table IDs for the two private subnets, used only to attach an S3 Gateway endpoint (free, backs ECR image layers). Leave empty to skip it if the existing VPC already has one."
  type        = list(string)
  default     = []
}

# --- Container image ------------------------------------------------------

variable "image_tag" {
  description = "Tag of the image in ECR to deploy (set by CI to the git SHA)."
  type        = string
}

variable "container_port" {
  description = "Port the baybe-mcp server listens on inside the container."
  type        = number
  default     = 8000
}

# --- TLS -----------------------------------------------------------------

variable "acm_certificate_arn" {
  description = "ARN of a pre-existing, DNS-validated ACM certificate for the ALB's HTTPS listener."
  type        = string
}

# --- Gateway (this is the entire compute tier in this branch's scope) ----

variable "gateway_cpu" {
  description = "Fargate vCPU units for the gateway task (1024 = 1 vCPU)."
  type        = number
  default     = 1024
}

variable "gateway_memory" {
  description = "Fargate memory (MiB) for the gateway task."
  type        = number
  default     = 2048
}

variable "gateway_min_count" {
  description = "Minimum number of gateway tasks (floor for availability/latency)."
  type        = number
  default     = 2
}

variable "gateway_max_count" {
  description = "Maximum number of gateway tasks under load."
  type        = number
  default     = 10
}

variable "gateway_requests_per_target" {
  description = "Target ALB requests-per-minute per gateway task for autoscaling (tune against real traffic)."
  type        = number
  default     = 500
}

variable "log_retention_days" {
  description = "CloudWatch Logs retention for all services."
  type        = number
  default     = 30
}
