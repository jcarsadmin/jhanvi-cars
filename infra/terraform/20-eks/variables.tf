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
  type    = list(string)
  default = ["m6i.large", "m5.large"]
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
