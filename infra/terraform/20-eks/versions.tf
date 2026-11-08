terraform {
  required_version = ">= 1.10"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }

  backend "s3" {
    bucket       = "jhanvi-cars-tfstate"
    key          = "prod/20-eks.tfstate"
    region       = "ap-south-1"
    encrypt      = true
    use_lockfile = true
  }
}

# Run with credentials for the WORKLOAD account (the one in
# 10-identity-center's workload_account_id).
provider "aws" {
  region = var.region

  default_tags {
    tags = {
      Project     = "jhanvi-cars"
      Environment = var.environment
      ManagedBy   = "terraform"
      Stack       = "20-eks"
    }
  }
}
