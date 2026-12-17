variable "aws_region" {
  type        = string
  description = "AWS region"
  default     = "us-east-1"
}

variable "project_name" {
  type        = string
  description = "Name of the project"
  default     = "aws-llm"
}

variable "cluster_name" {
  type        = string
  description = "Name of the EKS cluster"
  default     = "aws-llm-eks"
}

variable "alert_email" {
  type        = string
  description = "Email address subscribed to the monitoring alarms SNS topic"
  default     = "lavale889@gmail.com"
}

variable "github_repository" {
  type        = string
  description = "GitHub repo (owner/name) allowed to assume the CI/CD OIDC role"
  default     = "Lavale1012/llm-inference-platform-aws-eks"
}

variable "gpu_desired_size" {
  type        = number
  description = "Desired GPU (g5) node count. Use 0 to bring the stack up without GPUs, e.g. while the 'Running On-Demand G and VT instances' vCPU quota is still 0/pending."
  default     = 1
}

variable "github_apply_environment" {
  type        = string
  description = "GitHub Environment the gated terraform apply job runs in; only that job can assume the apply role"
  default     = "production-infra"
}

variable "admin_iam_user_names" {
  type        = list(string)
  description = <<-EOT
    IAM user names (in the deploying account) granted EKS cluster-admin, KMS key
    admin and ECR push. Set explicitly so these grants don't follow whoever runs
    Terraform: otherwise a CI apply would replace your own cluster access with
    the CI role's.
  EOT
  default     = ["lavale1012"]
}

variable "ecr_push_role_arns" {
  type        = list(string)
  description = "Extra IAM role ARNs granted push access to the ECR repository (in addition to the CI/CD role, which is added automatically)"
  default     = []
}

