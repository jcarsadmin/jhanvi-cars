variable "region" {
  type    = string
  default = "ap-south-1"
}

variable "environment" {
  type    = string
  default = "prod"
}

variable "cluster_name" {
  type    = string
  default = "jhanvi-cars-prod"
}

variable "kubernetes_version" {
  description = "Use the newest version in EKS standard support: aws eks describe-cluster-versions"
  type        = string
  default     = "1.36"
}

variable "vpc_cidr" {
  type    = string
  default = "10.20.0.0/16"
}

variable "public_api_cidrs" {
  description = "Who may reach the public Kubernetes API endpoint (office / VPN egress IPs). Never 0.0.0.0/0 in prod."
  type        = list(string)
}

variable "node_instance_types" {
  description = <<-EOT
    Tried in this order (On-Demand). t3a.medium (AMD, 2 vCPU / 4 GiB) is about 45% cheaper
    than t3.medium in ap-south-1; t3.medium is the fallback if t3a capacity runs out.
    Both are x86_64, so the existing Docker Hub images run unchanged.
  EOT
  type        = list(string)
  default     = ["t3a.medium", "t3.medium"]
}

variable "node_max_pods" {
  description = <<-EOT
    Pods per node. With prefix delegation EKS would allow 110, but the kubelet reserves
    memory per possible pod (~11 MiB each), which on a 4 GiB node leaves little for apps.
    35 fits what a t3(a).medium can really run.
  EOT
  type        = number
  default     = 35
}

variable "node_group_size" {
  type = object({
    min     = number
    desired = number
    max     = number
  })
  default = { min = 3, desired = 3, max = 9 }
}

variable "app_namespace" {
  description = "Namespace the Helm chart deploys into. Editors get write access here only."
  type        = string
  default     = "jhanvi-cars"
}

variable "sso_permission_sets" {
  description = "Permission set names from ../10-identity-center."
  type = object({
    admin = string
    edit  = string
    view  = string
  })
  default = {
    admin = "JhanviEKSAdmin"
    edit  = "JhanviEKSEdit"
    view  = "JhanviEKSView"
  }
}

variable "terraform_admin_role_arn" {
  description = <<-EOT
    Optional IAM role used by Terraform / the platform pipeline. It gets a ClusterAdmin
    access entry so ../30-platform can install Helm charts. Leave empty to rely on
    enable_cluster_creator_admin_permissions instead.
  EOT
  type        = string
  default     = ""
}

variable "domain_name" {
  type    = string
  default = "jhanvicars.in"
}

variable "route53_zone_id" {
  description = "Hosted zone for domain_name. Empty = DNS is elsewhere; create the ACM validation records by hand (see outputs)."
  type        = string
  default     = ""
}

variable "db_instance_class" {
  type    = string
  default = "db.t4g.medium"
}

variable "db_allocated_storage" {
  type    = number
  default = 50
}

variable "db_multi_az" {
  type    = bool
  default = true
}

# ---------------------------------------------------------------------------
# Cost switches. Defaults = production. budget.tfvars.example flips them for
# AWS free credits / learning (see docs/eks-production.md "Running on credits").
# ---------------------------------------------------------------------------

variable "single_nat_gateway" {
  description = "true = one NAT gateway for all AZs (~$41/mo) instead of one per AZ (~$123/mo). Egress depends on one AZ."
  type        = bool
  default     = false
}

variable "enable_interface_endpoints" {
  description = "STS, ECR, Secrets Manager interface endpoints (~$90/mo for 4 × 3 AZs). The S3 gateway endpoint is free and always on."
  type        = bool
  default     = true
}

variable "enable_flow_logs" {
  type    = bool
  default = true
}

variable "log_retention_days" {
  description = "CloudWatch retention for control-plane logs."
  type        = number
  default     = 90
}

variable "node_capacity_type" {
  description = "ON_DEMAND or SPOT. Spot is ~65% cheaper; nodes can be reclaimed with 2 minutes' notice."
  type        = string
  default     = "ON_DEMAND"

  validation {
    condition     = contains(["ON_DEMAND", "SPOT"], var.node_capacity_type)
    error_message = "node_capacity_type must be ON_DEMAND or SPOT."
  }
}

variable "db_deletion_protection" {
  description = "false lets `terraform destroy` remove RDS (needed if you tear the lab down every night)."
  type        = bool
  default     = true
}

variable "db_skip_final_snapshot" {
  type    = bool
  default = false
}

variable "budget_alert_email" {
  description = "Email for AWS Budgets alerts at 50/80/100% of monthly_budget_usd. Empty = no budget."
  type        = string
  default     = ""
}

variable "monthly_budget_usd" {
  type    = number
  default = 100
}

variable "secret_recovery_window_days" {
  description = "Days Secrets Manager keeps a deleted secret. 0 = immediate (needed for daily destroy/rebuild); 7-30 for prod."
  type        = number
  default     = 30
}
