variable "environment" {
  description = "Deployment environment — used in resource tags and SSM paths"
  default     = "prod"
  # Other values: "dev", "staging"
}

variable "aws_region" {
  description = "AWS region for all resources (except ACM, which is always us-east-1)"
  default     = "us-west-2"
}

variable "app_name" {
  description = "Short kebab-case name used as a prefix for all AWS resources"
  type        = string
  # Example: "my-dashboard", "acme-portal", "ops-console"
}

variable "bucket_name" {
  description = "S3 bucket name for the SPA assets — must be globally unique"
  type        = string
  # Passed via TF_VAR_bucket_name in CI; stored in GitHub Secrets as S3_BUCKET
}

variable "custom_domain" {
  description = "Custom domain to serve the SPA from (must be in your Cloudflare zone)"
  type        = string
  # Example: "app.yourdomain.com"
}

variable "price_class" {
  description = "CloudFront price class — PriceClass_100 (US+EU), PriceClass_200 (+Asia), PriceClass_All"
  default     = "PriceClass_100"
}

variable "ssm_secret_path" {
  description = "SSM Parameter Store path for runtime secrets passed to Lambda"
  type        = string
  # Example: "/my-dashboard/prod/secrets"
  # Value is a JSON blob written by the devops-infra workflow secrets job
}

variable "lambda_runtime" {
  description = "Lambda runtime identifier"
  default     = "python3.12"
  # Other options: nodejs22.x, python3.13, java21, etc.
}

variable "lambda_handler" {
  description = "Lambda handler in the form filename.function_name"
  default     = "handler.handler"
}

variable "lambda_timeout" {
  description = "Lambda timeout in seconds"
  default     = 30
}

variable "lambda_memory_mb" {
  description = "Lambda memory allocation in MB"
  default     = 256
}

variable "lambda_zip_path" {
  description = "Path to the Lambda deployment ZIP, relative to the terraform/ directory"
  default     = "../backend/lambda.zip"
}

variable "log_retention_days" {
  description = "CloudWatch log group retention in days"
  default     = 7
}
