terraform {
  required_version = ">= 1.10"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.59" # terraform-aws-modules/eks v21.30 needs >= 6.59
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
    http = {
      source  = "hashicorp/http"
      version = "~> 3.4"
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

# Run with your AWS credentials (aws configure / AWS_PROFILE). That identity becomes cluster admin.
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
