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

output "rds_endpoint" {
  description = "Host for DATABASE_URL / AUTH_DATABASE_URL and the chart's externalDatabase.host."
  value       = aws_db_instance.postgres.address
}

output "kubeconfig_command" {
  value = "aws eks update-kubeconfig --region ${var.region} --name ${module.eks.cluster_name}"
}

# ------------------------------------------------------------------ Spinnaker --

output "spinnaker_external_state" {
  value = var.spinnaker_external_state
}

output "spinnaker_mysql_host" {
  description = "MYSQL_HOST in the Spinnaker secret (production mode only)"
  value       = one(aws_db_instance.spinnaker_mysql[*].address)
}

output "spinnaker_redis_url" {
  description = "REDIS_URL in the Spinnaker secret (production mode only; contains the AUTH token)"
  value       = var.spinnaker_external_state ? "rediss://:${random_password.spinnaker_redis_auth.result}@${aws_elasticache_replication_group.spinnaker[0].primary_endpoint_address}:6379" : null
  sensitive   = true
}

output "route53_zone_id" {
  value = var.route53_zone_id
}

output "domain_name" {
  value = var.domain_name
}

# -------------------------------------------------------------------- Jenkins --

output "jenkins_url" {
  value = "https://${local.jenkins_host}"
}

output "jenkins_public_ip" {
  description = "Point jenkins.<domain> here (A record) if the zone isn't in Route 53"
  value       = aws_eip.jenkins.public_ip
}

output "jenkins_internal_url" {
  description = "JENKINS_URL in the Spinnaker secret (igor, from inside the VPC)"
  value       = "http://${aws_instance.jenkins.private_ip}:8080"
}

output "jenkins_instance_id" {
  description = "aws ssm start-session --target <id>; initial password: sudo cat /var/lib/jenkins/secrets/initialAdminPassword"
  value       = aws_instance.jenkins.id
}
