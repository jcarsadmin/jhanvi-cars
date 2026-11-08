output "cluster_name" {
  value = module.eks.cluster_name
}

output "region" {
  value = var.region
}

output "vpc_id" {
  value = module.vpc.vpc_id
}

output "cluster_endpoint" {
  value = module.eks.cluster_endpoint
}

output "cluster_certificate_authority_data" {
  value = module.eks.cluster_certificate_authority_data
}

output "sso_role_arns" {
  description = "IAM roles behind the SSO permission sets, and their EKS access entries."
  value       = local.sso_role_arn
}

output "rds_endpoint" {
  description = "Host for DATABASE_URL / AUTH_DATABASE_URL and the chart's externalDatabase.host."
  value       = aws_db_instance.postgres.address
}

output "rds_master_secret_arn" {
  description = "Put this in the chart: externalDatabase.masterSecretKey (values-eks.yaml)."
  value       = aws_db_instance.postgres.master_user_secret[0].secret_arn
}

output "app_secret_name" {
  value = aws_secretsmanager_secret.app.name
}

output "acm_certificate_arn" {
  description = "Put this in the chart: ingress.alb.certificateArn (values-eks.yaml)."
  value       = aws_acm_certificate.app.arn
}

output "acm_validation_records" {
  description = "Create these CNAMEs at your DNS provider if route53_zone_id is empty."
  value = [for o in aws_acm_certificate.app.domain_validation_options : {
    name  = o.resource_record_name
    type  = o.resource_record_type
    value = o.resource_record_value
  }]
}

output "kubeconfig_commands" {
  description = "Run after `aws sso login --profile <profile>`."
  value = {
    for k in ["admin", "edit", "view"] :
    k => "aws eks update-kubeconfig --region ${var.region} --name ${module.eks.cluster_name} --alias jhanvi-${k} --profile jhanvi-${k}"
  }
}
