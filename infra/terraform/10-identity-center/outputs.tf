output "permission_set_names" {
  description = "Pass these to ../20-eks (variable sso_permission_sets). They are already the defaults there."
  value       = { for k, v in aws_ssoadmin_permission_set.this : k => v.name }
}

output "group_ids" {
  value = local.group_ids
}

output "sso_start_url_hint" {
  description = "Users sign in at your AWS access portal URL (IAM Identity Center > Settings)."
  value       = "https://<your-subdomain>.awsapps.com/start"
}
