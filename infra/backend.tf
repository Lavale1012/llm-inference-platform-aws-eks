# Remote state backend for the main infra config.
#
# The bucket is created by the separate ./bootstrap config (its own local state,
# gitignored). Uses S3 native locking (use_lockfile) — supported by AWS
# provider >= 5, so no DynamoDB table is required.

terraform {
  backend "s3" {
    bucket       = "aws-llm-tfstate-us-east-1"
    key          = "infra/terraform.tfstate"
    region       = "us-east-1"
    encrypt      = true
    use_lockfile = true
  }
}
