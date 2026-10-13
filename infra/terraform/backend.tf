# Partial backend configuration: bucket/key/region/dynamodb_table are
# supplied at `terraform init` time via -backend-config, so the same config
# can be reused across environments without editing this file.
#
#   terraform init \
#     -backend-config="bucket=<state-bucket>" \
#     -backend-config="key=baybe-mcp/terraform.tfstate" \
#     -backend-config="region=<aws-region>" \
#     -backend-config="dynamodb_table=<lock-table>"
#
# The state bucket, lock table, and the OIDC IAM role used by CI/CD are
# bootstrap resources created once, outside this config (see README.md) —
# Terraform can't create the backend it depends on to run.
terraform {
  backend "s3" {
    encrypt = true
  }
}
