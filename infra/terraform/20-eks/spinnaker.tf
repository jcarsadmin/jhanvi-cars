# -----------------------------------------------------------------------------
# Spinnaker's state.
#
#   front50 (applications, pipelines)  S3 bucket from ../00-foundation. Always.
#                                      It outlives `terraform destroy` of this stack, so your
#                                      Spinnaker pipelines survive credits-mode teardowns.
#   clouddriver, orca                  production (spinnaker_external_state = true):
#   (caches, executions, work queue)     RDS MySQL 8.4 + ElastiCache Redis, below.
#                                      credits (false): in-cluster Redis (lost on teardown,
#                                      which is fine: it only holds caches and run history).
#
# Spinnaker's own secrets (Jenkins/GitHub tokens, OAuth app, DB passwords) live in the Secrets
# Manager secret jhanvi-cars/<env>/spinnaker (../00-foundation); External Secrets copies them
# into the spinnaker namespace.
# -----------------------------------------------------------------------------

locals {
  spin_ext = var.spinnaker_external_state ? 1 : 0
}

# ---------------------------------------------------- front50 -> S3 bucket ----

data "aws_s3_bucket" "front50" { # from ../00-foundation
  bucket = var.spinnaker_front50_bucket
}

resource "aws_iam_role" "front50" {
  name_prefix = "${var.cluster_name}-front50-"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "pods.eks.amazonaws.com" }
      Action    = ["sts:AssumeRole", "sts:TagSession"]
    }]
  })
}

resource "aws_iam_role_policy" "front50_s3" {
  name = "front50-s3"
  role = aws_iam_role.front50.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["s3:ListBucket", "s3:GetBucketLocation", "s3:ListBucketVersions", "s3:GetBucketVersioning"]
        Resource = data.aws_s3_bucket.front50.arn
      },
      {
        Effect   = "Allow"
        Action   = ["s3:GetObject", "s3:GetObjectVersion", "s3:PutObject", "s3:DeleteObject"]
        Resource = "${data.aws_s3_bucket.front50.arn}/*"
      },
    ]
  })
}

resource "aws_eks_pod_identity_association" "front50" {
  cluster_name    = module.eks.cluster_name
  namespace       = "spinnaker"
  service_account = "front50"
  role_arn        = aws_iam_role.front50.arn
}

# ------------------------------------------------- MySQL (production only) ----

resource "aws_security_group" "spinnaker_mysql" {
  count       = local.spin_ext
  name_prefix = "${var.cluster_name}-spin-mysql-"
  description = "Spinnaker MySQL from EKS nodes/pods only"
  vpc_id      = module.vpc.vpc_id

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_vpc_security_group_ingress_rule" "spinnaker_mysql_from_nodes" {
  count                        = local.spin_ext
  security_group_id            = aws_security_group.spinnaker_mysql[0].id
  description                  = "MySQL from EKS nodes (pods use the node SG)"
  ip_protocol                  = "tcp"
  from_port                    = 3306
  to_port                      = 3306
  referenced_security_group_id = module.eks.node_security_group_id
}

resource "aws_db_parameter_group" "spinnaker_mysql" {
  count       = local.spin_ext
  name_prefix = "${var.cluster_name}-spin-mysql84-"
  family      = "mysql8.4"

  # Spinnaker's SQL backends expect READ-COMMITTED (as in spinnaker-kustomize components/mysql)
  parameter {
    name  = "transaction_isolation"
    value = "READ-COMMITTED"
  }
  parameter {
    name  = "require_secure_transport"
    value = "1"
  }

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_db_instance" "spinnaker_mysql" {
  count          = local.spin_ext
  identifier     = "${var.cluster_name}-spinnaker"
  engine         = "mysql"
  engine_version = "8.4"
  instance_class = var.spinnaker_db_instance_class

  username = local.spinnaker_mysql_master.username
  password = local.spinnaker_mysql_master.password # from ../00-foundation

  allocated_storage     = 20
  max_allocated_storage = 100
  storage_type          = "gp3"
  storage_encrypted     = true

  multi_az               = var.spinnaker_db_multi_az
  db_subnet_group_name   = module.vpc.database_subnet_group_name
  vpc_security_group_ids = [aws_security_group.spinnaker_mysql[0].id]
  publicly_accessible    = false
  parameter_group_name   = aws_db_parameter_group.spinnaker_mysql[0].name
  ca_cert_identifier     = "rds-ca-rsa2048-g1"

  backup_retention_period   = 7
  backup_window             = "20:00-21:00" # 01:30-02:30 IST
  maintenance_window        = "sun:22:30-sun:23:30"
  copy_tags_to_snapshot     = true
  deletion_protection       = var.db_deletion_protection
  skip_final_snapshot       = var.db_skip_final_snapshot
  final_snapshot_identifier = var.db_skip_final_snapshot ? null : "${var.cluster_name}-spinnaker-final"

  auto_minor_version_upgrade   = true
  performance_insights_enabled = false
  apply_immediately            = false
}

# ------------------------------------------------- Redis (production only) ----

resource "random_password" "spinnaker_redis_auth" {
  length  = 40
  special = false
}

resource "aws_security_group" "spinnaker_redis" {
  count       = local.spin_ext
  name_prefix = "${var.cluster_name}-spin-redis-"
  description = "Spinnaker Redis from EKS nodes/pods only"
  vpc_id      = module.vpc.vpc_id

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_vpc_security_group_ingress_rule" "spinnaker_redis_from_nodes" {
  count                        = local.spin_ext
  security_group_id            = aws_security_group.spinnaker_redis[0].id
  description                  = "Redis from EKS nodes (pods use the node SG)"
  ip_protocol                  = "tcp"
  from_port                    = 6379
  to_port                      = 6379
  referenced_security_group_id = module.eks.node_security_group_id
}

resource "aws_elasticache_subnet_group" "spinnaker" {
  count      = local.spin_ext
  name       = "${var.cluster_name}-spinnaker"
  subnet_ids = module.vpc.database_subnets
}

resource "aws_elasticache_parameter_group" "spinnaker" {
  count  = local.spin_ext
  name   = "${var.cluster_name}-spinnaker-redis7"
  family = "redis7"

  # Gate's login sessions need keyspace notifications; ElastiCache blocks Gate from
  # setting them itself (overlays/production: redis.configuration.secure: true).
  parameter {
    name  = "notify-keyspace-events"
    value = "gxE"
  }
}

# Cluster mode disabled: Spinnaker doesn't support Redis cluster mode.
resource "aws_elasticache_replication_group" "spinnaker" {
  count                = local.spin_ext
  replication_group_id = "${var.cluster_name}-spin"
  description          = "Spinnaker Redis"
  engine               = "redis"
  engine_version       = "7.1"
  node_type            = var.spinnaker_redis_node_type
  port                 = 6379

  num_cache_clusters         = var.spinnaker_redis_nodes
  automatic_failover_enabled = var.spinnaker_redis_nodes > 1
  multi_az_enabled           = var.spinnaker_redis_nodes > 1

  subnet_group_name    = aws_elasticache_subnet_group.spinnaker[0].name
  security_group_ids   = [aws_security_group.spinnaker_redis[0].id]
  parameter_group_name = aws_elasticache_parameter_group.spinnaker[0].name

  at_rest_encryption_enabled = true
  transit_encryption_enabled = true
  auth_token                 = random_password.spinnaker_redis_auth.result

  snapshot_retention_limit = var.spinnaker_redis_nodes > 1 ? 3 : 0
  snapshot_window          = "19:00-20:00"
  maintenance_window       = "sun:23:30-mon:00:30"
  apply_immediately        = true
}
