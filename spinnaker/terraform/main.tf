# Spinnaker's external state for production: RDS MySQL 8.4 and ElastiCache Redis, in the EKS VPC,
# reachable only from the EKS nodes.
#
#   cd spinnaker/terraform
#   cp terraform.tfvars.example terraform.tfvars   # fill in VPC, subnets, node security group
#   terraform init && terraform plan && terraform apply
#
# Outputs feed spinnaker/kustomize/secrets.env. The RDS master password is kept in AWS Secrets
# Manager (manage_master_user_password); fetch it once to run db-init-job.yml.

terraform {
  required_version = ">= 1.5"
  required_providers {
    aws    = { source = "hashicorp/aws", version = "~> 5.0" }
    random = { source = "hashicorp/random", version = "~> 3.6" }
  }
  # Recommended: keep state in S3 like the rest of your infra, e.g.
  # backend "s3" {
  #   bucket = "jhanvi-terraform-state"
  #   key    = "spinnaker/terraform.tfstate"
  #   region = "ap-south-1"
  # }
}

provider "aws" {
  region = var.region
  default_tags {
    tags = { Project = "jhanvi-cars", Component = "spinnaker", ManagedBy = "terraform" }
  }
}

variable "region" {
  type    = string
  default = "ap-south-1"
}

variable "name" {
  type    = string
  default = "jhanvi-spinnaker"
}

variable "vpc_id" {
  description = "VPC of the EKS cluster"
  type        = string
}

variable "private_subnet_ids" {
  description = "Private subnets in at least two AZs"
  type        = list(string)
}

variable "eks_node_security_group_id" {
  description = "Security group of the EKS worker nodes (where Spinnaker pods run)"
  type        = string
}

variable "mysql_instance_class" {
  type    = string
  default = "db.t4g.medium"
}

variable "redis_node_type" {
  type    = string
  default = "cache.t4g.small"
}

# ---------------------------------------------------------------------------
# RDS MySQL
# ---------------------------------------------------------------------------
resource "aws_security_group" "mysql" {
  name        = "${var.name}-mysql"
  description = "Spinnaker MySQL, from EKS nodes only"
  vpc_id      = var.vpc_id
}

resource "aws_vpc_security_group_ingress_rule" "mysql_from_eks" {
  security_group_id            = aws_security_group.mysql.id
  referenced_security_group_id = var.eks_node_security_group_id
  ip_protocol                  = "tcp"
  from_port                    = 3306
  to_port                      = 3306
  description                  = "MySQL from EKS nodes"
}

resource "aws_db_subnet_group" "mysql" {
  name       = var.name
  subnet_ids = var.private_subnet_ids
}

resource "aws_db_parameter_group" "mysql" {
  name   = "${var.name}-mysql84"
  family = "mysql8.4"

  # Spinnaker's SQL backends expect READ-COMMITTED (as in spinnaker-kustomize components/mysql)
  parameter {
    name  = "transaction_isolation"
    value = "READ-COMMITTED"
  }
  parameter {
    name  = "require_secure_transport"
    value = "1"
  }
}

resource "aws_db_instance" "mysql" {
  identifier     = var.name
  engine         = "mysql"
  engine_version = "8.4"
  instance_class = var.mysql_instance_class

  allocated_storage     = 50
  max_allocated_storage = 200
  storage_type          = "gp3"
  storage_encrypted     = true

  username                    = "admin"
  manage_master_user_password = true

  db_subnet_group_name   = aws_db_subnet_group.mysql.name
  vpc_security_group_ids = [aws_security_group.mysql.id]
  parameter_group_name   = aws_db_parameter_group.mysql.name
  publicly_accessible    = false
  multi_az               = true

  backup_retention_period    = 7
  backup_window              = "20:00-21:00" # 01:30–02:30 IST
  maintenance_window         = "sun:21:30-sun:22:30"
  auto_minor_version_upgrade = true
  copy_tags_to_snapshot      = true

  deletion_protection       = true
  skip_final_snapshot       = false
  final_snapshot_identifier = "${var.name}-final"

  performance_insights_enabled = true
}

# ---------------------------------------------------------------------------
# ElastiCache Redis (cluster mode disabled — Spinnaker doesn't support cluster mode)
# ---------------------------------------------------------------------------
resource "random_password" "redis_auth" {
  length  = 40
  special = false
}

resource "aws_security_group" "redis" {
  name        = "${var.name}-redis"
  description = "Spinnaker Redis, from EKS nodes only"
  vpc_id      = var.vpc_id
}

resource "aws_vpc_security_group_ingress_rule" "redis_from_eks" {
  security_group_id            = aws_security_group.redis.id
  referenced_security_group_id = var.eks_node_security_group_id
  ip_protocol                  = "tcp"
  from_port                    = 6379
  to_port                      = 6379
  description                  = "Redis from EKS nodes"
}

resource "aws_elasticache_subnet_group" "redis" {
  name       = var.name
  subnet_ids = var.private_subnet_ids
}

resource "aws_elasticache_parameter_group" "redis" {
  name   = "${var.name}-redis7"
  family = "redis7"

  # Gate's Spring Session needs keyspace notifications; ElastiCache won't let Gate set them itself
  parameter {
    name  = "notify-keyspace-events"
    value = "gxE"
  }
}

resource "aws_elasticache_replication_group" "redis" {
  replication_group_id = var.name
  description          = "Spinnaker Redis"
  engine               = "redis"
  engine_version       = "7.1"
  node_type            = var.redis_node_type
  port                 = 6379

  num_cache_clusters         = 2
  automatic_failover_enabled = true
  multi_az_enabled           = true

  subnet_group_name    = aws_elasticache_subnet_group.redis.name
  security_group_ids   = [aws_security_group.redis.id]
  parameter_group_name = aws_elasticache_parameter_group.redis.name

  at_rest_encryption_enabled = true
  transit_encryption_enabled = true
  auth_token                 = random_password.redis_auth.result

  snapshot_retention_limit = 3
  snapshot_window          = "19:00-20:00"
  maintenance_window       = "sun:22:30-sun:23:30"
  apply_immediately        = false
}

# ---------------------------------------------------------------------------
# Outputs → spinnaker/kustomize/secrets.env
# ---------------------------------------------------------------------------
output "mysql_host" {
  description = "MYSQL_HOST"
  value       = aws_db_instance.mysql.address
}

output "mysql_master_secret_arn" {
  description = "Secrets Manager secret with the RDS master password (for db-init-job.yml)"
  value       = aws_db_instance.mysql.master_user_secret[0].secret_arn
}

output "redis_url" {
  description = "REDIS_URL"
  value       = "rediss://:${random_password.redis_auth.result}@${aws_elasticache_replication_group.redis.primary_endpoint_address}:6379"
  sensitive   = true
}
