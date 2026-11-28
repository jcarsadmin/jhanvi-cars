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
  default     = "1.35" # standard support until 27 Mar 2027; practise the upgrade to 1.36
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
    Tried in this order. Spinnaker runs in the same cluster as the app, and its JVM services
    need about 14 GiB (production) or 8 GiB (credits mode) on top of the app, so nodes are
    t3a.xlarge (4 vCPU / 16 GiB) here and t3a.large (8 GiB) in budget.tfvars.example.
    t3a (AMD) is ~10% cheaper than t3; t3 is the fallback. All x86_64.
  EOT
  type        = list(string)
  default     = ["t3a.xlarge", "t3.xlarge"]
}

variable "node_max_pods" {
  description = <<-EOT
    Pods per node. With prefix delegation EKS would allow 110, but the kubelet reserves
    memory per possible pod (~11 MiB each). 58 fits a t3(a).xlarge; use 35 on .large nodes.
  EOT
  type        = number
  default     = 58
}

variable "node_group_size" {
  type = object({
    min     = number
    desired = number
    max     = number
  })
  default = { min = 3, desired = 3, max = 9 }
}

variable "extra_admin_arns" {
  description = "More IAM users/roles that get cluster admin (the identity running Terraform always has it)."
  type        = list(string)
  default     = []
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
# AWS free credits / learning (see docs/platform.md, "Two modes").
# ---------------------------------------------------------------------------

variable "control_plane_log_types" {
  description = "EKS control-plane logs sent to CloudWatch (billed per GB ingested). [] = none."
  type        = list(string)
  default     = ["api", "audit", "authenticator", "controllerManager", "scheduler"]
}

variable "enable_nat_gateway" {
  description = <<-EOT
    true  = nodes in private subnets, outbound through NAT (production)
    false = no NAT gateway (~$45/month saved): nodes in public subnets with public IPs,
            inbound still blocked by security groups. Fine for practice.
  EOT
  type    = bool
  default = true
}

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

# ------------------------------------------------------------------ Spinnaker --

variable "spinnaker_front50_bucket" {
  description = "S3 bucket for Spinnaker's applications and pipelines (terraform output in ../00-foundation)."
  type        = string
}

variable "spinnaker_external_state" {
  description = <<-EOT
    true  = RDS MySQL + ElastiCache Redis for clouddriver/orca (production overlay)
    false = in-cluster Redis only (credits overlay): nothing extra to pay for
  EOT
  type        = bool
  default     = true
}

variable "spinnaker_db_instance_class" {
  description = "RDS MySQL for Spinnaker. db.t4g.small is the floor (micro has too few connections)."
  type        = string
  default     = "db.t4g.medium"
}

variable "spinnaker_db_multi_az" {
  type    = bool
  default = true
}

variable "spinnaker_redis_node_type" {
  type    = string
  default = "cache.t4g.small"
}

variable "spinnaker_redis_nodes" {
  description = "2 = primary + replica with automatic failover (production); 1 = single node (credits)."
  type        = number
  default     = 2
}

# -------------------------------------------------------------------- Jenkins --

variable "jenkins_instance_type" {
  description = "Builds run here (docker build of up to 9 images in parallel)."
  type        = string
  default     = "t3a.large"
}

variable "jenkins_admin_cidrs" {
  description = "Who may open the Jenkins UI over HTTPS. Empty = same as public_api_cidrs. GitHub webhook IPs are always allowed."
  type        = list(string)
  default     = []
}
