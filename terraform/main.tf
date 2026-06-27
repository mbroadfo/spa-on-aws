terraform {
  required_version = ">= 1.6"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }

  # Remote state — bootstrap.sh creates the bucket before first apply.
  # Partial backend config: bucket/key/region are passed at init time by devops-infra.yml.
  backend "s3" {}
}

provider "aws" {
  region = var.aws_region
}

# ACM certificates for CloudFront must always be in us-east-1
provider "aws" {
  alias  = "us_east_1"
  region = "us-east-1"
}

locals {
  app  = var.app_name
  tags = {
    Project     = var.app_name
    Environment = var.environment
    ManagedBy   = "terraform"
  }
}
