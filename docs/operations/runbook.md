# baybe-mcp: Operations Runbook

Companion to [deployment.md](deployment.md) (what's deployed and why) and
[docs/architecture/aws-scaling-proposal.md](../architecture/aws-scaling-proposal.md)
(design rationale). This doc is procedures only — copy/paste commands for
common tasks and incidents.

All commands assume `infra/terraform/terraform.tfvars` is filled in (for
local Terraform commands) and your shell is authenticated to the right AWS
account (`aws sts get-caller-identity` to confirm before anything
destructive).

## Quick reference

```bash
CLUSTER=baybe-mcp
GATEWAY_SERVICE=baybe-mcp-gateway
LOG_GROUP=/ecs/baybe-mcp/gateway
```

Or pull live values instead of hardcoding:
```bash
cd infra/terraform
terraform output
```

## Routine tasks

### Check current deployment status

```bash
aws ecs describe-services --cluster "$CLUSTER" --services "$GATEWAY_SERVICE" \
  --query 'services[0].{status:status,running:runningCount,desired:desiredCount,deployments:deployments[*].{status:status,taskDef:taskDefinition,rolloutState:rolloutState}}'
```

`rolloutState: COMPLETED` means the last deploy finished cleanly.
`IN_PROGRESS` with a stuck `runningCount < desiredCount` for several minutes
means new tasks aren't passing health checks — see "Gateway tasks
failing to start" below.

### Tail logs

```bash
aws logs tail "$LOG_GROUP" --follow --since 10m
```

### Deploy a new version

Normal path: merge to `main`. CI builds, pushes, and applies automatically
(see deployment.md). To watch it:

```bash
gh run watch   # or: open the Actions tab on the PR/commit
```

### Manual deploy

Use only if CI is broken or you're intentionally testing before merge.

```bash
# 1. Build and push the image
aws ecr get-login-password --region "$AWS_REGION" | \
  docker login --username AWS --password-stdin "<account-id>.dkr.ecr.$AWS_REGION.amazonaws.com"
IMAGE_TAG=$(git rev-parse --short HEAD)
docker build -t "<account-id>.dkr.ecr.$AWS_REGION.amazonaws.com/baybe-mcp:$IMAGE_TAG" .
docker push "<account-id>.dkr.ecr.$AWS_REGION.amazonaws.com/baybe-mcp:$IMAGE_TAG"

# 2. Apply
cd infra/terraform
terraform init \
  -backend-config="bucket=$TF_STATE_BUCKET" \
  -backend-config="key=baybe-mcp/terraform.tfstate" \
  -backend-config="region=$AWS_REGION" \
  -backend-config="dynamodb_table=$TF_LOCK_TABLE"
terraform apply -var "image_tag=$IMAGE_TAG"
```

### Roll back to a previous image

ECR tags are immutable and CI tags every build with the git SHA, so rollback
is: find the last-known-good SHA, redeploy it.

```bash
# Find candidate tags
aws ecr describe-images --repository-name baybe-mcp \
  --query 'sort_by(imageDetails,& imagePushedAt)[-10:].{tag:imageTags[0],pushed:imagePushedAt}'

cd infra/terraform
terraform apply -var "image_tag=<good-sha>"
```

This goes through the same rolling deployment as a forward deploy — no
separate rollback mechanism, which is intentional (one code path to trust).

### Force-restart the gateway without a new image

E.g. to recover from a bad in-memory state without a code change:

```bash
aws ecs update-service --cluster "$CLUSTER" --service "$GATEWAY_SERVICE" \
  --force-new-deployment
```

### Scale the gateway manually (override autoscaling temporarily)

Application Auto Scaling normally owns `desiredCount` (Terraform sets
`lifecycle { ignore_changes = [desired_count] }` for exactly this reason —
manual changes here won't be reverted by the next `terraform apply`).

```bash
aws ecs update-service --cluster "$CLUSTER" --service "$GATEWAY_SERVICE" \
  --desired-count 6
```

Revert by either waiting for the autoscaling policy to retarget it, or
setting it back explicitly.

### Check ALB target health

```bash
TG_ARN=$(aws elbv2 describe-target-groups --names baybe-mcp-gateway --query 'TargetGroups[0].TargetGroupArn' --output text)
aws elbv2 describe-target-health --target-group-arn "$TG_ARN"
```

## Incident playbooks

### ALB returning 5xx / targets unhealthy

1. Check target health (above). If targets are `unhealthy`, check the
   reason (`describe-target-health` includes `TargetHealth.Reason`, e.g.
   `Target.Timeout`, `Target.FailedHealthChecks`).
2. Tail logs for the failing tasks (above) — look for startup errors,
   unhandled exceptions, or OOM kills.
3. Check recent deploys: `aws ecs describe-services ...` (above) — is a bad
   rollout in progress? If so, roll back (above) rather than waiting it out.
4. Remember the health check caveat in deployment.md: it accepts any HTTP
   2xx-4xx response, so a container that's technically up but wedged can
   still look "healthy" to the ALB. If the ALB says healthy but clients
   report errors, the problem is likely application-level (BayBE exception,
   bad config from a client), not infra — check logs for the actual MCP
   tool error, not just task/ALB health.

### Gateway tasks failing to start / crash-looping

1. `aws ecs describe-services --cluster "$CLUSTER" --services "$GATEWAY_SERVICE"`
   — check `events` at the bottom of the output for ECS-level failure
   reasons (common ones: image pull failure, task definition resource
   limits too low, no capacity in subnets).
2. If it's an image pull failure: check the execution role
   (`baybe-mcp-task-execution`) still has `AmazonECSTaskExecutionRolePolicy`
   attached, and that the image tag in the task definition actually exists
   in ECR (`aws ecr describe-images --repository-name baybe-mcp --image-ids imageTag=<tag>`).
3. If tasks start but immediately exit: tail logs (above) for a Python
   traceback. A missing/corrupt baked resource cache (`.baybe_mcp_cache`)
   would show up here as a startup error from `baybe_mcp.server run
   --use-cache` — this would mean the Docker build step
   (`python -m baybe_mcp.server build`) failed silently or the image was
   built without it; rebuild and redeploy.
4. If tasks start but the ALB never marks them healthy: likely a networking
   issue — confirm the gateway security group still allows ingress from the
   ALB security group on the container port. There's no NAT Gateway in this
   VPC, so image pulls and log delivery go over the VPC Interface endpoints
   in `infra/terraform/endpoints.tf` — if those endpoints are missing,
   misconfigured, or their security group doesn't allow the gateway security
   group on 443, tasks can fail to pull the image or go healthy at all.
   Check `aws ec2 describe-vpc-endpoints` for endpoint state, and confirm
   `create_vpc_endpoints` wasn't set to `false` without the existing VPC
   actually providing equivalents.

### High latency / clients timing out on `recommend`/`predict`/`parameter_importance`

This is compute latency, not infra concurrency — autoscaling more gateway
tasks won't help a single slow call. Options, in order of effort:

1. Confirm it's not simply a large search space / large `batch_size` /
   SHAP-heavy call — check the CloudWatch Container Insights CPU/memory for
   the task handling it; if it's pegged at 100% CPU for the task's lifetime,
   that's expected behavior for a large GP fit, not a bug.
2. Bump `gateway_cpu`/`gateway_memory` in `terraform.tfvars` and redeploy if
   tasks are memory/CPU constrained even for normal-sized calls.
3. If this becomes a recurring problem, that's the signal to prioritize
   building the CPU/GPU compute-pool split (see deployment.md "Known gaps" #5
   and `feature/compute-pool-autoscaling`) rather than working around it
   here.

### Terraform apply fails in CI with a state lock error

Someone's `terraform apply`/`plan` didn't exit cleanly (killed mid-run, CI
job cancelled).

```bash
cd infra/terraform
terraform init -backend-config=... # as usual
terraform force-unlock <lock-id>   # lock ID is in the error message
```

Confirm no one else is actually running Terraform before force-unlocking.

### Suspected drift (manual console changes, or apply partially failed)

```bash
cd infra/terraform
terraform plan
```

Review the diff carefully before applying — if someone made an emergency
manual change (e.g. a manual `update-service --desired-count` during an
incident), Terraform will generally leave `desired_count` alone
(`ignore_changes`), but other manual changes will show up as drift to be
reverted on the next apply. Reconcile by either applying (if the manual
change should be discarded) or updating the `.tf` files to match (if the
manual change should be kept).

## Suggested alarms to add (not yet implemented)

These aren't wired up yet (see deployment.md "Known gaps" #3) — listed here
so whoever adds them doesn't have to rediscover what matters:

- ALB `HTTPCode_Target_5XX_Count` > 0 sustained for 5 min
- ALB `UnHealthyHostCount` > 0
- ECS service `RunningTaskCount` < `DesiredCount` for > 5 min
- Target group `TargetResponseTime` p99 above whatever SLA is agreed (note:
  this will naturally be high/variable for `recommend`/`parameter_importance`
  calls — consider alarming on the knowledge-tool paths separately if
  possible, or accept a high threshold)
