# baybe-mcp AWS infrastructure

Terraform for the topology in
[docs/architecture/aws-scaling-proposal.md](../../docs/architecture/aws-scaling-proposal.md):
a stateless ECS Fargate gateway behind an ALB (solves concurrency, works
today), plus an optional CPU/GPU compute-pool split (`enable_compute_pools`,
default `false` — see the comment on that variable in `variables.tf` for why
it's off by default).

## What this does and doesn't include

- **Included:** ALB (internal), ECR, ECS cluster, the gateway service +
  autoscaling, and (behind the flag) the CPU/GPU compute-pool services +
  autoscaling.
- **Not included: a VPC.** This deploys into a pre-existing VPC with exactly
  two private subnets (`vpc_id`, `private_subnet_ids`) — no VPC, public
  subnet, Internet Gateway, or NAT Gateway is created here. Consequently the
  ALB is **internal**, not internet-facing: clients reach it from inside the
  VPC or from whatever's connected to it (peering, Direct Connect, VPN),
  which is managed outside this config. See `network.tf` and `endpoints.tf`.
- **Not included: internet egress.** With no NAT Gateway, tasks have no path
  to the public internet. `endpoints.tf` provisions VPC Interface endpoints
  for ECR and CloudWatch Logs (`create_vpc_endpoints`, default `true`) so
  image pulls and log shipping work anyway — set it to `false` if the
  existing VPC already has them, to avoid duplicates.
- **Not included:** the application-level routing logic in `baybe_mcp` that
  would make the compute pools do anything (inspecting a call's search-space
  size and forwarding it to the right pool), and the custom CloudWatch
  metric publishing the GPU pool's scale-from-zero policy depends on. Until
  that code exists, leave `enable_compute_pools = false`.
- **Not included:** authentication/authorization in front of the MCP
  endpoint. Add this before pointing real credentials at the ALB — see "Open
  questions" in the architecture proposal.

## One-time bootstrap (do this manually, before first `terraform init`)

Terraform can't create the backend it depends on to store its own state, and
CI needs an IAM role to assume — both are created once, outside this config:

1. An S3 bucket for Terraform state (versioning enabled) and a DynamoDB
   table for state locking (partition key `LockID`, string).
2. An IAM role that GitHub Actions can assume via OIDC
   (`token.actions.githubusercontent.com` as the trusted provider, trust
   policy scoped to this repo), with permissions to manage the resources in
   this config (ECS, EC2, ALB, ECR, IAM, CloudWatch, Application
   Auto Scaling, Service Discovery). Store its ARN as the
   `AWS_DEPLOY_ROLE_ARN` GitHub Actions secret.
3. A DNS-validated ACM certificate for whatever hostname will front the ALB.
   Pass its ARN as `acm_certificate_arn`.

## Usage

```bash
cd infra/terraform
terraform init \
  -backend-config="bucket=<state-bucket>" \
  -backend-config="key=baybe-mcp/terraform.tfstate" \
  -backend-config="region=<aws-region>" \
  -backend-config="dynamodb_table=<lock-table>"

cp terraform.tfvars.example terraform.tfvars   # fill in your values
terraform plan
terraform apply
```

CI (`.github/workflows/deploy.yml`) runs the same `plan` on pull requests and
`apply` on merges to `main`, passing `-var image_tag=<git-sha>` so each
deploy pins the exact image it just built.

## Turning on the compute-pool split later

Once `baybe_mcp` has gateway/compute-pool routing and GPU-metric publishing:

1. Implement the routing + metric-publishing application code.
2. Set `enable_compute_pools = true`.
3. Re-tune `gateway_requests_per_target`, the GPU step-scaling thresholds,
   and the routing size threshold (open question #1 in the architecture
   proposal) against real traffic before trusting the defaults here.
