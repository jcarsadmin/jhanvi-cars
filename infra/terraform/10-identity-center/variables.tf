variable "sso_region" {
  description = "Region where IAM Identity Center is enabled."
  type        = string
  default     = "ap-south-1"
}

variable "workload_account_id" {
  description = "AWS account that runs the EKS cluster. The permission sets are assigned here."
  type        = string
}

variable "create_groups" {
  description = <<-EOT
    true  = create the three groups in the Identity Center directory (built-in directory).
    false = groups already exist (synced from Google Workspace / Entra ID / Okta via SCIM);
            they are looked up by display name instead.
  EOT
  type        = bool
  default     = true
}

variable "group_names" {
  description = "Display names of the three access groups."
  type = object({
    admin = string
    edit  = string
    view  = string
  })
  default = {
    admin = "jhanvi-eks-admins"
    edit  = "jhanvi-eks-editors"
    view  = "jhanvi-eks-viewers"
  }
}

variable "users" {
  description = <<-EOT
    Optional: users to create in the built-in directory and add to one group.
    Only used when create_groups = true. Leave empty to manage people in the console / your IdP.
    access must be one of: admin, edit, view.
  EOT
  type = map(object({
    given_name  = string
    family_name = string
    email       = string
    access      = string
  }))
  default = {}

  validation {
    condition     = alltrue([for u in values(var.users) : contains(["admin", "edit", "view"], u.access)])
    error_message = "Each user's access must be admin, edit or view."
  }
}

variable "cluster_name" {
  description = "EKS cluster name, used to scope the EKS IAM permissions."
  type        = string
  default     = "jhanvi-cars-prod"
}

variable "cluster_region" {
  description = "Region of the EKS cluster."
  type        = string
  default     = "ap-south-1"
}
