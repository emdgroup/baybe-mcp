provider "aws" {
  region = var.aws_region

  # Applied to every taggable resource this config creates. Find them all with:
  #   aws resourcegroupstaggingapi get-resources --tag-filters Key=Application,Values=baybemcp
  default_tags {
    tags = merge(var.tags, {
      Application = var.application_tag
      Project     = var.project_name
      ManagedBy   = "terraform"
    })
  }
}
