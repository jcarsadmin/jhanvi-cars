terraform {
  required_version = ">= 1.10"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }

  # S3 native state locking (use_lockfile) needs Terraform >= 1.10 — no DynamoDB table.
  backend "s3" {
    bucket       = "jhanvi-cars-tfstate" # created once, see docs/eks-production.md step 1
    key          = "prod/10-identity-center.tfstate"
    region       = "ap-south-1"
    encrypt      = true
    use_lockfile = true
  }
}

# Run this stack with credentials for the account that owns IAM Identity Center
# (the Organizations management account, or a delegated administrator account).
provider "aws" {
  region = var.sso_region

  default_tags {
    tags = {
      Project   = "jhanvi-cars"
      ManagedBy = "terraform"
      Stack     = "10-identity-center"
    }
  }
}
