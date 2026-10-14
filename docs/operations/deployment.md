# baybe-mcp: Deployment Documentation

This describes what's actually deployed on AWS, how it's configured, and how
to change it. For the design rationale and open questions, see
[docs/architecture/aws-scaling-proposal.md](../architecture/aws-scaling-proposal.md).
For step-by-step incident/operational procedures, see
[runbook.md](runbook.md).

## What's running

| Component | AWS resource | Purpose |
|---|---|---|
| Entrypoint (internal) | ALB `baybe-mcp-alb` | TLS termination, routes to the gateway — **internal**, not internet-facing |
| MCP server | ECS Fargate service `baybe-mcp-gateway` | Stateless MCP server, horizontally autoscaled |
| Image registry | ECR repo `baybe-mcp` | Tagged by git SHA, immutable tags |
| Cluster | ECS cluster `baybe-mcp` | Container Insights enabled |
| Logs | CloudWatch Logs `/ecs/baybe-mcp/gateway` | 30-day retention |
| Egress replacement | VPC Interface endpoints (ECR, Logs) | Image pulls and log shipping, since there's no NAT Gateway |

This deploys into a **pre-existing VPC with exactly two private subnets**
(`vpc_id`, `private_subnet_ids`) — this config creates no VPC, no public
subnet, no Internet Gateway, and no NAT Gateway. Clients reach the gateway's
ALB from inside the VPC or from whatever's connected to it (peering, Direct
Connect, VPN) — not from the public internet. See
[aws-architecture.drawio.png](../architecture/aws-architecture.drawio.png)
for the current diagram and `infra/terraform/network.tf` /
`infra/terraform/endpoints.tf` for the details.

**CPU/GPU compute pools** (`baybe-mcp-compute-cpu`, `baybe-mcp-compute-gpu`)
are defined in Terraform but **not deployed** — they're gated behind the
`enable_compute_pools` variable (default `false`) because the gateway-side
routing logic they depend on doesn't exist in `baybe_mcp` yet. Until that
changes, the gateway alone handles all traffic. See
`infra/terraform/README.md` for what's needed to turn them on.

There is currently **no authentication** in front of the ALB. Being internal
to the VPC is not a substitute for auth — treat this as a known gap, not an
oversight — see "Open questions" in the architecture proposal.

## Configuration

All configuration lives in `infra/terraform/variables.tf`. The values
actually used for a given environment come from two places:

- `infra/terraform/terraform.tfvars` (gitignored, local manual applies) —
  copy from `terraform.tfvars.example`.
- GitHub Actions repo variables/secrets (CI applies) — see the table below.

| Name | Where | Purpose |
|---|---|---|
| `AWS_REGION` | repo variable | Target region |
| `TF_STATE_BUCKET` | repo variable | Terraform state S3 bucket |
| `TF_LOCK_TABLE` | repo variable | Terraform state lock DynamoDB table |
| `ACM_CERTIFICATE_ARN` | repo variable | Cert for the ALB's HTTPS listener |
| `AWS_DEPLOY_ROLE_ARN` | repo secret | IAM role GitHub Actions assumes via OIDC |

None of these resources (state bucket, lock table, OIDC role, ACM cert) are
created by this Terraform config — they're bootstrap prerequisites, created
once manually. See `infra/terraform/README.md` for exact steps.

## How a deploy happens

1. A PR touching `baybe_mcp/**`, `Dockerfile`, or `infra/terraform/**` runs
   tests and `terraform plan` (read-only, no apply) — see
   `.github/workflows/deploy.yml`.
2. On merge to `main`: tests run again, then the image is built (baking the
   BayBE resource cache in at build time) and pushed to ECR tagged with the
   commit SHA, then `terraform apply` runs with `-var image_tag=<sha>` behind
   a GitHub Environment (`production`) that should have required reviewers
   configured in repo settings — this is your deploy approval gate.
3. `terraform apply` updates the gateway's ECS task definition to point at
   the new image tag, which triggers a standard ECS rolling deployment
   (`deployment_minimum_healthy_percent = 100`,
   `deployment_maximum_percent = 200`, so capacity never drops during a
   deploy).

There is no separate "promote to prod" step — merging to `main` is the
deploy trigger. If you need a staging environment, duplicate the Terraform
backend config/state key and variables for a second workspace; this config
doesn't currently parameterize that.

## Manual deploy (bypassing CI)

Only do this if CI is broken or you're deliberately testing infra changes
before merge. See [runbook.md](runbook.md#manual-deploy) for exact commands.

## Scaling behavior today

- **Gateway**: Application Auto Scaling target-tracks ALB requests-per-target
  (`gateway_requests_per_target`, default 500/min), between
  `gateway_min_count` (default 2) and `gateway_max_count` (default 10).
  This is the mechanism that addresses concurrency — it works with the
  current single-process server, no app changes required.
- **CPU/GPU pools**: inert (see above).

## Observability

- **Container Insights** is enabled on the ECS cluster — CPU/memory/network
  per service and per task are in CloudWatch under the `ECS/ContainerInsights`
  namespace.
- **Logs**: `/ecs/baybe-mcp/gateway` in CloudWatch Logs, stream prefix
  `gateway`.
- **ALB target health**: visible on the `baybe-mcp-gateway` target group in
  the EC2/Load Balancing console, or via
  `aws elbv2 describe-target-health`.
- There are no CloudWatch Alarms wired to a notification channel (SNS,
  PagerDuty, etc.) yet — this is a gap worth closing before relying on this
  in production; see runbook "Suggested alarms to add" section.

## Known gaps (tracked, not yet addressed)

1. No auth in front of the ALB (internal-only is not a substitute for auth).
2. No staging/pre-prod environment — merges to `main` go straight to the
   environment this config targets.
3. No alarms wired to a notification channel.
4. The ALB health check matches any HTTP response in the 200-499 range
   (there's no dedicated `/healthz` route in `baybe_mcp.server`) — a
   container that's up but stuck could still pass health checks. See
   `infra/terraform/alb.tf` for the exact matcher.
5. CPU/GPU compute-pool routing is unimplemented application code (see
   above) — the Terraform exists but is dormant.
