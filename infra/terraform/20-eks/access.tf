# -----------------------------------------------------------------------------
# Who can use kubectl.
#
# The IAM user/role that runs `terraform apply` is cluster admin (the module's
# enable_cluster_creator_admin_permissions). Add more people with extra_admin_arns.
# No aws-auth ConfigMap: EKS access entries only.
# -----------------------------------------------------------------------------

resource "aws_eks_access_entry" "admins" {
  for_each = toset(var.extra_admin_arns)

  cluster_name  = module.eks.cluster_name
  principal_arn = each.value
  type          = "STANDARD"
}

resource "aws_eks_access_policy_association" "admins" {
  for_each = toset(var.extra_admin_arns)

  cluster_name  = module.eks.cluster_name
  principal_arn = aws_eks_access_entry.admins[each.key].principal_arn
  policy_arn    = "arn:aws:eks::aws:cluster-access-policy/AmazonEKSClusterAdminPolicy"

  access_scope {
    type = "cluster"
  }
}
