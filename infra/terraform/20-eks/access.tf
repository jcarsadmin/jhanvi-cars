# -----------------------------------------------------------------------------
# Who can use kubectl: SSO permission-set roles -> EKS access entries
#
#   SSO group            Access policy                        Scope
#   jhanvi-eks-admins    AmazonEKSClusterAdminPolicy          whole cluster
#   jhanvi-eks-editors   AmazonEKSEditPolicy                  namespace jhanvi-cars
#                        AmazonEKSViewPolicy                  whole cluster (read)
#   jhanvi-eks-viewers   AmazonEKSViewPolicy                  whole cluster (read, no Secrets)
#
# IAM Identity Center creates the roles when ../10-identity-center assigns the
# permission sets to this account. Their names end in a random suffix, so we
# look them up. Access entries accept the full role ARN, path included.
# -----------------------------------------------------------------------------

data "aws_iam_roles" "sso" {
  for_each = var.sso_permission_sets

  name_regex  = "^AWSReservedSSO_${each.value}_[0-9a-f]+$"
  path_prefix = "/aws-reserved/sso.amazonaws.com/"
}

locals {
  sso_role_arn = { for k, r in data.aws_iam_roles.sso : k => one(r.arns) }

  policy = {
    cluster_admin = "arn:aws:eks::aws:cluster-access-policy/AmazonEKSClusterAdminPolicy"
    edit          = "arn:aws:eks::aws:cluster-access-policy/AmazonEKSEditPolicy"
    view          = "arn:aws:eks::aws:cluster-access-policy/AmazonEKSViewPolicy"
  }
}

check "sso_roles_exist" {
  assert {
    condition     = alltrue([for arn in values(local.sso_role_arn) : arn != null])
    error_message = "An SSO permission-set role was not found in this account. Apply ../10-identity-center first (it assigns the permission sets here), then re-run."
  }
}

resource "aws_eks_access_entry" "sso" {
  for_each = { for k, arn in local.sso_role_arn : k => arn if arn != null }

  cluster_name  = module.eks.cluster_name
  principal_arn = each.value
  type          = "STANDARD"
  # No custom user_name: the default (assumed-role/<role>/{{SessionName}}) puts the
  # SSO user's email in the audit log, so every kubectl call is traceable to a person.
}

resource "aws_eks_access_policy_association" "admin" {
  count = contains(keys(aws_eks_access_entry.sso), "admin") ? 1 : 0

  cluster_name  = module.eks.cluster_name
  principal_arn = aws_eks_access_entry.sso["admin"].principal_arn
  policy_arn    = local.policy.cluster_admin

  access_scope {
    type = "cluster"
  }
}

resource "aws_eks_access_policy_association" "edit_namespace" {
  count = contains(keys(aws_eks_access_entry.sso), "edit") ? 1 : 0

  cluster_name  = module.eks.cluster_name
  principal_arn = aws_eks_access_entry.sso["edit"].principal_arn
  policy_arn    = local.policy.edit

  access_scope {
    type       = "namespace"
    namespaces = [var.app_namespace]
  }
}

resource "aws_eks_access_policy_association" "edit_view_cluster" {
  count = contains(keys(aws_eks_access_entry.sso), "edit") ? 1 : 0

  cluster_name  = module.eks.cluster_name
  principal_arn = aws_eks_access_entry.sso["edit"].principal_arn
  policy_arn    = local.policy.view

  access_scope {
    type = "cluster"
  }
}

resource "aws_eks_access_policy_association" "view" {
  count = contains(keys(aws_eks_access_entry.sso), "view") ? 1 : 0

  cluster_name  = module.eks.cluster_name
  principal_arn = aws_eks_access_entry.sso["view"].principal_arn
  policy_arn    = local.policy.view

  access_scope {
    type = "cluster"
  }
}

# Optional pipeline / Terraform role (instead of "cluster creator" admin).
resource "aws_eks_access_entry" "terraform" {
  count = var.terraform_admin_role_arn != "" ? 1 : 0

  cluster_name  = module.eks.cluster_name
  principal_arn = var.terraform_admin_role_arn
  type          = "STANDARD"
}

resource "aws_eks_access_policy_association" "terraform" {
  count = var.terraform_admin_role_arn != "" ? 1 : 0

  cluster_name  = module.eks.cluster_name
  principal_arn = aws_eks_access_entry.terraform[0].principal_arn
  policy_arn    = local.policy.cluster_admin

  access_scope {
    type = "cluster"
  }
}
