# -----------------------------------------------------------------------------
# Secrets and the TLS certificate live in ../00-foundation, which is never torn down.
# This stack only looks them up by name.
#
#   jhanvi-cars/<env>/app                     -> External Secrets -> jhanvi-cars-secrets
#   jhanvi-cars/<env>/spinnaker               -> External Secrets -> spinnaker-secrets
#   jhanvi-cars/<env>/rds-master              -> RDS PostgreSQL master password (below)
#   jhanvi-cars/<env>/spinnaker-mysql-master  -> Spinnaker RDS MySQL master password
#
# The ALB finds the ACM certificate for jhanvicars.in / www / spinnaker by hostname,
# so no ARN is needed anywhere.
# -----------------------------------------------------------------------------

data "aws_secretsmanager_secret" "app" {
  name = "jhanvi-cars/${var.environment}/app"
}

data "aws_secretsmanager_secret" "spinnaker" {
  name = "jhanvi-cars/${var.environment}/spinnaker"
}

data "aws_secretsmanager_secret" "rds_master" {
  name = "jhanvi-cars/${var.environment}/rds-master"
}

data "aws_secretsmanager_secret_version" "rds_master" {
  secret_id = data.aws_secretsmanager_secret.rds_master.id
}

data "aws_secretsmanager_secret" "spinnaker_mysql_master" {
  name = "jhanvi-cars/${var.environment}/spinnaker-mysql-master"
}

data "aws_secretsmanager_secret_version" "spinnaker_mysql_master" {
  secret_id = data.aws_secretsmanager_secret.spinnaker_mysql_master.id
}

locals {
  rds_master             = jsondecode(data.aws_secretsmanager_secret_version.rds_master.secret_string)
  spinnaker_mysql_master = jsondecode(data.aws_secretsmanager_secret_version.spinnaker_mysql_master.secret_string)
}
