# Architecture Proposal: Scaling baybe-mcp on AWS

**Status:** Draft / for discussion
**Author:** Daniel Weber
**Scope:** Deployment topology only — no changes to the MCP protocol surface
(tools/resources) described in the project [README](../../README.md).

**Amendment (2026-10-14):** the implementation (`infra/terraform/`) deploys
into a **pre-existing VPC with exactly two private subnets** — it creates no
VPC, no public subnet, no Internet Gateway, and no NAT Gateway. The ALB
described below is therefore **internal**, not internet-facing, and ECR/
CloudWatch Logs access goes over VPC Interface endpoints instead of a NAT
Gateway. The rest of this document (the gateway/CPU/GPU split, the
reasoning, the open questions) is unaffected — only the "public ALB +
NAT Gateway" framing below is superseded. See the current diagram:
[aws-architecture.drawio](aws-architecture.drawio) /
[aws-architecture.drawio.png](aws-architecture.drawio.png), and
`infra/terraform/README.md` for the concrete inputs (`vpc_id`,
`private_subnet_ids`).

**Scope of this branch (2026-10-14):** `feature/hosted-mcp-server` implements
**only the concurrency problem** (section 1 below) — the gateway, internal
ALB, and its autoscaling. The per-call compute variance problem (section 2:
the CPU/GPU pool split in "Proposed architecture" below) remains a
**proposal only** here; its Terraform (`compute_cpu.tf`, `compute_gpu.tf`,
the GPU Auto Scaling Group/capacity provider, the routing env vars, Service
Connect) lives on a separate branch, `feature/compute-pool-autoscaling`,
branched off this one. Everything below this point describes the full
proposed design (both problems) as originally written; treat the CPU/GPU
portions as the design this branch deliberately does not implement yet.

## Problem

The current deployment model runs the MCP transport and the actual BayBE
compute (surrogate fitting, SHAP explanations) as one process on one machine.
This has two distinct scaling failure modes:

1. **Concurrency.** A single process serving `streamable-http` can only
   handle so many simultaneous tool calls before requests queue up behind
   each other.
2. **Per-call compute variance.** `recommend` / `predict` /
   `parameter_importance` cost varies enormously by search-space size, batch
   size, and whether SHAP is involved. Some calls are cheap enough for a
   small CPU core; others would benefit from a GPU-backed PyTorch/GPyTorch
   backend. A single fixed-size instance type is wrong for most calls either
   way.

## Goals

- Scale horizontally to serve many concurrent MCP clients.
- Route individual compute-heavy calls to right-sized hardware (CPU vs GPU)
  without changing the synchronous request/response shape MCP clients
  expect.
- Preserve the project's stateless design (no server-side Campaign state) —
  this is what makes horizontal scaling tractable without session affinity
  or shared mutable state.
- Keep the resource cache (`.baybe_mcp_cache/`) fast and consistent across
  replicas.

## Non-goals

- Changing tool call semantics to an async job/poll model (discussed as a
  future alternative below, not proposed now).
- Multi-region deployment.
- Authentication/authorization design — called out as an open item, not
  solved here.

## Proposed architecture

```
                         ┌─────────────────────┐
 MCP clients  ───TLS───▶ │   ALB (public)       │
                         └──────────┬───────────┘
                                    │
                         ┌──────────▼───────────┐
                         │  MCP Gateway service   │   ECS Fargate
                         │  (stateless, protocol  │   Service Auto Scaling
                         │  handling + routing)   │   on RequestCountPerTarget
                         └────┬──────────────┬────┘
                   cheap/small│              │large/GPU-eligible
                   calls      │              │calls
                         ┌────▼─────┐   ┌─────▼──────┐
                         │ CPU pool │   │  GPU pool   │
                         │ ECS      │   │  ECS on EC2 │
                         │ Fargate  │   │  (g5/g4dn)  │
                         │ Service  │   │  Service    │
                         │ Connect  │   │  Connect    │
                         └──────────┘   └─────────────┘
```

### 1. MCP Gateway (ECS Fargate, stateless)

- Terminates `streamable-http`, validates requests, serves the cheap
  knowledge tools/resources directly (`list_types`, `get_schema`,
  `list_concepts`, `list_recipes`, `get_docs_links` — these only read the
  pre-built cache, no model fitting).
- For the four compute tools (`validate` is cheap and stays here too;
  `recommend`, `predict`, `parameter_importance` are the expensive ones), it
  applies a routing heuristic and forwards the call internally (via ECS
  Service Connect / internal NLB) to the CPU or GPU compute service.
- Scales via **Application Auto Scaling** on the ALB's
  `RequestCountPerTarget` metric — this is what absorbs concurrency. Keep a
  floor of 2 tasks across AZs for availability.

**Routing heuristic** (illustrative, to be tuned against real data): combine
search-space cardinality (`len(parameters) × avg(values per parameter)` for
discrete spaces), `batch_size`, number of measurement rows, and whether
`parameter_importance` (SHAP) is requested. Above a configurable threshold,
route to the GPU pool; otherwise CPU. This threshold should be an
environment variable, not hardcoded, so it can be tuned post-deployment.

### 2. CPU compute pool (ECS Fargate)

- Runs the same `baybe_mcp` package, invoked over an internal API instead of
  stdio/HTTP-from-client.
- Scales on `CPUUtilization` target tracking. This handles the bulk of
  traffic — most search spaces in practice are small.

### 3. GPU compute pool (ECS on EC2, `g5`/`g4dn`)

- Fargate doesn't support GPU, so this pool runs ECS on an EC2 Auto Scaling
  Group (or an EKS GPU node group managed by Karpenter, if the team already
  runs EKS elsewhere).
- **Scale-to-zero when idle** is important here — GPU instances are
  expensive and most calls won't need them. Use a custom CloudWatch metric
  (in-flight GPU-routed request count) to scale the ASG from 0, accepting a
  cold-start delay that the already-generous `MCP_TOOL_TIMEOUT` absorbs.
- PyTorch/GPyTorch (BayBE's surrogate backend) already supports CUDA, so no
  BayBE-side code changes are needed beyond ensuring the container image has
  GPU-enabled torch and the task definition requests the GPU resource.

### Resource cache handling

`.baybe_mcp_cache/` is version-guarded and portable (per the README), which
makes it a good fit to **bake into the container image at build time**:
run `python -m baybe_mcp.server build` as a Docker build step, keyed to the
pinned BayBE version in the image. This avoids any shared-storage dependency
(EFS, S3-at-startup) and keeps every replica — gateway and both compute
pools — fully stateless and identical. Rebuilding the image is the
cache-invalidation mechanism; no runtime cache-staleness logic is needed.

### Networking / security

- ALB with ACM-issued TLS cert; internal traffic (gateway → compute pools)
  stays inside the VPC via ECS Service Connect, not exposed publicly.
- Authentication/authorization at the ALB or gateway layer is an **open
  item** — the README explicitly flags that production remote deployments
  need this added; not addressed by this proposal.
- Standard CloudWatch Logs/Metrics for all three services; consider X-Ray
  for tracing gateway → compute hops if debugging cross-service latency
  becomes necessary.

## Alternative considered: SageMaker Asynchronous Inference

AWS has a purpose-built managed pattern for "variable-cost ML inference that
sometimes needs a GPU": **SageMaker Asynchronous Inference**. Requests are
queued (backed by SQS internally), results land in S3, and endpoint variants
can be CPU or GPU with autoscaling down to zero instances.

This is arguably the more idiomatic AWS-native solution and needs
less custom infrastructure (no hand-rolled routing heuristic or two ECS
services to operate) — but it requires changing the interaction model from
"synchronous tool call returns a result" to "submit job → poll/receive
callback," which is a real change to how MCP clients would use `recommend`/
`predict`/`parameter_importance`. Given the goal stated above (preserve the
synchronous tool shape clients already expect), this proposal recommends the
ECS-based design now and flags SageMaker Async Inference as the fallback
path if call latencies grow large enough that an async job model becomes
worth the client-side change.

## Cost considerations

- CPU pool: standard Fargate pricing, scales with concurrency; keep a small
  warm floor (1-2 tasks) to avoid cold-start latency on every call.
- GPU pool: only costs money while scaled above zero; the scale-to-zero
  policy is the primary cost control. Monitor how often calls actually route
  to GPU before committing to a non-zero minimum.
- Gateway: minimal cost (no model fitting), cheap to overprovision for
  availability.

## Open questions

1. What's the actual threshold (search-space size / batch size) above which
   GPU meaningfully helps? Needs benchmarking against real BayBE workloads
   before the routing heuristic can be tuned with confidence.
2. Authentication/authorization approach for the ALB endpoint (now internal
   per the amendment above, but still unauthenticated).
3. Whether the team already operates EKS elsewhere (would favor an EKS +
   Karpenter GPU node group over a second ECS-on-EC2 service, to reuse
   existing operational tooling).
