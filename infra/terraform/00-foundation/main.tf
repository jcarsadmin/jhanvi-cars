# -----------------------------------------------------------------------------
# Foundation: the few things that must SURVIVE `infra/scripts/down.sh`.
# Apply once; never destroyed by the session scripts. About $2/month.
#
#   Route 53 hosted zone   jhanvicars.in (point GoDaddy's nameservers here once)  $0.50/mo
#   ACM certificate        jhanvicars.in, www, spinnaker — validated once, reused   free
#   S3 bucket              Spinnaker's applications + pipelines (front50)           ~$0
#   Secrets Manager        jhanvi-cars/prod/app        app secrets (you fill it)     $0.40/mo each
#                          jhanvi-cars/prod/spinnaker  Spinnaker secrets (you fill it)
#                          jhanvi-cars/prod/rds-master            generated
#                          jhanvi-cars/prod/spinnaker-mysql-master generated (production mode)
#
# Because these never change, nothing in Git or in your secrets needs editing after a rebuild.
# -----------------------------------------------------------------------------

terraform {
  required_version = ">= 1.10"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.59"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
  }

  backend "s3" {
    bucket       = "jhanvi-cars-tfstate"
    key          = "prod/00-foundation.tfstate"
    region       = "ap-south-1"
    encrypt      = true
    use_lockfile = true
  }
}

variable "region" {
  type    = string
  default = "ap-south-1"
}

variable "environment" {
  type    = string
  default = "prod"
}

variable "domain_name" {
  type    = string
  default = "jhanvicars.in"
}

variable "create_route53_zone" {
  description = "true = create the hosted zone here. false = use an existing one (route53_zone_id)."
  type        = bool
  default     = true
}

variable "route53_zone_id" {
  description = "Existing hosted zone, when create_route53_zone = false."
  type        = string
  default     = ""
}

provider "aws" {
  region = var.region
  default_tags {
    tags = { Project = "jhanvi-cars", Environment = var.environment, ManagedBy = "terraform", Stack = "00-foundation" }
  }
}

data "aws_caller_identity" "me" {}

# ------------------------------------------------------------------ DNS -----

resource "aws_route53_zone" "this" {
  count = var.create_route53_zone ? 1 : 0
  name  = var.domain_name
}

locals {
  zone_id = var.create_route53_zone ? aws_route53_zone.this[0].zone_id : var.route53_zone_id
}

# -------------------------------------------------- TLS certificate (ACM) ----

resource "aws_acm_certificate" "this" {
  domain_name               = var.domain_name
  subject_alternative_names = ["www.${var.domain_name}", "spinnaker.${var.domain_name}"]
  validation_method         = "DNS"

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_route53_record" "acm_validation" {
  for_each = { for o in aws_acm_certificate.this.domain_validation_options : o.domain_name => o }

  zone_id         = local.zone_id
  name            = each.value.resource_record_name
  type            = each.value.resource_record_type
  records         = [each.value.resource_record_value]
  ttl             = 300
  allow_overwrite = true
}

# Waits until GoDaddy points at Route 53 and ACM sees the records (can take a while
# the first time; re-run apply if it times out).
resource "aws_acm_certificate_validation" "this" {
  certificate_arn         = aws_acm_certificate.this.arn
  validation_record_fqdns = [for r in aws_route53_record.acm_validation : r.fqdn]
}

# ------------------------------------------------ Spinnaker front50 bucket ---

resource "aws_s3_bucket" "front50" {
  bucket = "jhanvi-cars-spinnaker-${data.aws_caller_identity.me.account_id}"
}

resource "aws_s3_bucket_versioning" "front50" {
  bucket = aws_s3_bucket.front50.id
  versioning_configuration {
    status = "Enabled" # every pipeline edit is recoverable
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "front50" {
  bucket = aws_s3_bucket.front50.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_public_access_block" "front50" {
  bucket                  = aws_s3_bucket.front50.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_lifecycle_configuration" "front50" {
  bucket = aws_s3_bucket.front50.id
  rule {
    id     = "expire-old-versions"
    status = "Enabled"
    filter {}
    noncurrent_version_expiration {
      noncurrent_days = 90
    }
  }
}

# --------------------------------------------------------------- Secrets ----

# Filled by you (docs/platform.md). Terraform never sees the values.
resource "aws_secretsmanager_secret" "app" {
  name        = "jhanvi-cars/${var.environment}/app"
  description = "Jhanvi Cars app secrets (JSON). External Secrets -> jhanvi-cars-secrets."
}

resource "aws_secretsmanager_secret" "spinnaker" {
  name        = "jhanvi-cars/${var.environment}/spinnaker"
  description = "Spinnaker secrets (JSON). External Secrets -> spinnaker-secrets."
}

# Generated master passwords for the RDS instances in ../20-eks. Kept here so a rebuilt
# database gets the same password and nothing else has to change.
resource "random_password" "rds_master" {
  length  = 32
  special = false
}

resource "aws_secretsmanager_secret" "rds_master" {
  name        = "jhanvi-cars/${var.environment}/rds-master"
  description = "Master user of the app's RDS PostgreSQL (db-init Job only)"
}

resource "aws_secretsmanager_secret_version" "rds_master" {
  secret_id     = aws_secretsmanager_secret.rds_master.id
  secret_string = jsonencode({ username = "jhanvi_admin", password = random_password.rds_master.result })
}

resource "random_password" "spinnaker_mysql_master" {
  length  = 32
  special = false
}

resource "aws_secretsmanager_secret" "spinnaker_mysql_master" {
  name        = "jhanvi-cars/${var.environment}/spinnaker-mysql-master"
  description = "Master user of Spinnaker's RDS MySQL, production mode (db-init only)"
}

resource "aws_secretsmanager_secret_version" "spinnaker_mysql_master" {
  secret_id     = aws_secretsmanager_secret.spinnaker_mysql_master.id
  secret_string = jsonencode({ username = "spinadmin", password = random_password.spinnaker_mysql_master.result })
}

# --------------------------------------------------------------- Outputs ----

output "route53_zone_id" {
  description = "route53_zone_id in ../20-eks/terraform.tfvars"
  value       = local.zone_id
}

output "name_servers" {
  description = "Set these as the nameservers of jhanvicars.in at GoDaddy (once)"
  value       = var.create_route53_zone ? aws_route53_zone.this[0].name_servers : []
}

output "acm_certificate_arn" {
  value = aws_acm_certificate_validation.this.certificate_arn
}

output "spinnaker_front50_bucket" {
  description = "spinnaker_front50_bucket in ../20-eks/terraform.tfvars, FRONT50_BUCKET in the Spinnaker secret"
  value       = aws_s3_bucket.front50.bucket
}
