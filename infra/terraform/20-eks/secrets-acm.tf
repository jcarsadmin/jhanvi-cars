# -----------------------------------------------------------------------------
# App secrets live in AWS Secrets Manager. External Secrets Operator copies them
# into the Kubernetes Secret `jhanvi-cars-secrets` the chart already expects.
#
# Terraform creates the empty secret only. Put the values in with the CLI
# (docs/eks-production.md step 4) so they never land in Terraform state or Git.
# -----------------------------------------------------------------------------

resource "aws_secretsmanager_secret" "app" {
  name        = "jhanvi-cars/${var.environment}/app"
  description = "Jhanvi Cars app secrets (JSON). Synced to the jhanvi-cars-secrets Kubernetes Secret."

  # 0 = delete immediately on destroy, so the same name can be re-created on the next
  # apply. With 30, the name stays reserved for 30 days and a rebuild fails.
  recovery_window_in_days = var.secret_recovery_window_days
}

# ----------------------------------------------------------- TLS certificate --

resource "aws_acm_certificate" "app" {
  domain_name               = var.domain_name
  subject_alternative_names = ["www.${var.domain_name}"]
  validation_method         = "DNS"

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_route53_record" "acm_validation" {
  for_each = var.route53_zone_id == "" ? {} : {
    for o in aws_acm_certificate.app.domain_validation_options : o.domain_name => o
  }

  zone_id         = var.route53_zone_id
  name            = each.value.resource_record_name
  type            = each.value.resource_record_type
  records         = [each.value.resource_record_value]
  ttl             = 300
  allow_overwrite = true
}

resource "aws_acm_certificate_validation" "app" {
  count = var.route53_zone_id == "" ? 0 : 1

  certificate_arn         = aws_acm_certificate.app.arn
  validation_record_fqdns = [for r in aws_route53_record.acm_validation : r.fqdn]
}
