variable "project_name" {
  description = "Name prefix for all resources."
  type        = string
  default     = "baybe-mcp"
}

variable "aws_region" {
  description = "AWS region to deploy into."
  type        = string
}

variable "application_tag" {
  description = "Value of the Application tag put on every resource, used to find everything this stack created."
  type        = string
  default     = "baybemcp"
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

variable "cpu_architecture" {
  description = "Fargate CPU architecture; the image must be built for the same platform. ARM64 builds natively on Apple Silicon and is ~20% cheaper."
  type        = string
  default     = "ARM64"

  validation {
    condition     = contains(["ARM64", "X86_64"], var.cpu_architecture)
    error_message = "cpu_architecture must be ARM64 or X86_64."
  }
}

variable "container_port" {
  description = "Port the baybe-mcp server listens on inside the container."
  type        = number
  default     = 8000
}

# --- TLS -----------------------------------------------------------------

variable "acm_certificate_arn" {
  description = "Existing ACM certificate for the ALB's HTTPS listener. Leave null to have Terraform request one for domain_name, validated in route53_zone_id."
  type        = string
  default     = null
}

variable "domain_name" {
  description = "Hostname clients use, e.g. baybe-mcp.hpc-ecr.dev.uptimize.merckgroup.com. Gets an alias record to the internal ALB."
  type        = string
  default     = null
}

variable "route53_zone_id" {
  description = "Route 53 zone that owns domain_name; used for the certificate's DNS validation and the alias record."
  type        = string
  default     = null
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

variable "alb_idle_timeout_seconds" {
  description = "ALB idle timeout. Must exceed the longest expected tool call."
  type        = number
  default     = 900
}

variable "business_hours_schedule" {
  description = "Scale the gateway to 0 outside business hours. Set to null to keep it running around the clock."
  type = object({
    timezone        = string
    scale_up_cron   = string
    scale_down_cron = string
  })
  default = {
    timezone        = "Europe/Berlin"
    scale_up_cron   = "cron(0 7 ? * MON-FRI *)"
    scale_down_cron = "cron(0 19 ? * MON-FRI *)"
  }
}

variable "log_retention_days" {
  description = "CloudWatch Logs retention for all services."
  type        = number
  default     = 30
}
