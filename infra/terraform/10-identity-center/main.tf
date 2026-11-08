# -----------------------------------------------------------------------------
# IAM Identity Center (SSO) for the Jhanvi Cars EKS cluster
#
#   Group                Permission set     -> IAM role in workload account   -> EKS access
#   jhanvi-eks-admins    JhanviEKSAdmin        AWSReservedSSO_JhanviEKSAdmin_*    ClusterAdmin
#   jhanvi-eks-editors   JhanviEKSEdit         AWSReservedSSO_JhanviEKSEdit_*     Edit (app namespace)
#   jhanvi-eks-viewers   JhanviEKSView         AWSReservedSSO_JhanviEKSView_*     View (cluster)
#
# The Kubernetes side (access entries) lives in ../20-eks/access.tf, which finds
# these roles by name after this stack has been applied.
# -----------------------------------------------------------------------------

data "aws_ssoadmin_instances" "this" {}

locals {
  instance_arn      = tolist(data.aws_ssoadmin_instances.this.arns)[0]
  identity_store_id = tolist(data.aws_ssoadmin_instances.this.identity_store_ids)[0]
  cluster_arn       = "arn:aws:eks:${var.cluster_region}:${var.workload_account_id}:cluster/${var.cluster_name}"

  access_levels = {
    admin = {
      permission_set = "JhanviEKSAdmin"
      description    = "Jhanvi Cars EKS cluster administrators"
      session        = "PT4H"
    }
    edit = {
      permission_set = "JhanviEKSEdit"
      description    = "Jhanvi Cars EKS developers (edit in app namespace)"
      session        = "PT8H"
    }
    view = {
      permission_set = "JhanviEKSView"
      description    = "Jhanvi Cars EKS read-only"
      session        = "PT8H"
    }
  }
}

# ---------------------------------------------------------------- groups -----

resource "aws_identitystore_group" "this" {
  for_each = var.create_groups ? local.access_levels : {}

  identity_store_id = local.identity_store_id
  display_name      = var.group_names[each.key]
  description       = each.value.description
}

data "aws_identitystore_group" "existing" {
  for_each = var.create_groups ? {} : local.access_levels

  identity_store_id = local.identity_store_id

  alternate_identifier {
    unique_attribute {
      attribute_path  = "DisplayName"
      attribute_value = var.group_names[each.key]
    }
  }
}

locals {
  group_ids = var.create_groups ? {
    for k, g in aws_identitystore_group.this : k => g.group_id
    } : {
    for k, g in data.aws_identitystore_group.existing : k => g.group_id
  }
}

# ----------------------------------------------------------------- users -----

resource "aws_identitystore_user" "this" {
  for_each = var.create_groups ? var.users : {}

  identity_store_id = local.identity_store_id
  user_name         = each.value.email
  display_name      = "${each.value.given_name} ${each.value.family_name}"

  name {
    given_name  = each.value.given_name
    family_name = each.value.family_name
  }

  emails {
    value   = each.value.email
    primary = true
  }
}

resource "aws_identitystore_group_membership" "this" {
  for_each = var.create_groups ? var.users : {}

  identity_store_id = local.identity_store_id
  group_id          = local.group_ids[each.value.access]
  member_id         = aws_identitystore_user.this[each.key].user_id
}

# -------------------------------------------------------- permission sets -----

resource "aws_ssoadmin_permission_set" "this" {
  for_each = local.access_levels

  instance_arn     = local.instance_arn
  name             = each.value.permission_set
  description      = each.value.description
  session_duration = each.value.session
}

# Everyone needs to find the cluster and get a kubeconfig. Without
# eks:DescribeCluster, `aws eks update-kubeconfig` fails before Kubernetes is reached.
data "aws_iam_policy_document" "eks_connect" {
  statement {
    sid       = "ListClusters"
    actions   = ["eks:ListClusters", "eks:DescribeAddonVersions"]
    resources = ["*"]
  }

  statement {
    sid = "ConnectAndViewInConsole"
    actions = [
      "eks:DescribeCluster",
      "eks:AccessKubernetesApi",
      "eks:ListNodegroups",
      "eks:DescribeNodegroup",
      "eks:ListAddons",
      "eks:DescribeAddon",
      "eks:ListAccessEntries",
      "eks:ListPodIdentityAssociations",
      "eks:ListUpdates",
      "eks:DescribeUpdate",
      "eks:ListInsights",
      "eks:DescribeInsight",
    ]
    resources = [local.cluster_arn, "${local.cluster_arn}/*", "arn:aws:eks:${var.cluster_region}:${var.workload_account_id}:nodegroup/${var.cluster_name}/*", "arn:aws:eks:${var.cluster_region}:${var.workload_account_id}:addon/${var.cluster_name}/*"]
  }
}

# Admins additionally manage the cluster itself (node groups, add-ons, upgrades,
# access entries) and can read the rest of the account to troubleshoot (ALB, EC2, RDS, logs).
data "aws_iam_policy_document" "eks_admin" {
  source_policy_documents = [data.aws_iam_policy_document.eks_connect.json]

  statement {
    sid     = "ManageThisCluster"
    actions = ["eks:*"]
    resources = [
      local.cluster_arn,
      "arn:aws:eks:${var.cluster_region}:${var.workload_account_id}:nodegroup/${var.cluster_name}/*",
      "arn:aws:eks:${var.cluster_region}:${var.workload_account_id}:addon/${var.cluster_name}/*",
      "arn:aws:eks:${var.cluster_region}:${var.workload_account_id}:access-entry/${var.cluster_name}/*",
      "arn:aws:eks:${var.cluster_region}:${var.workload_account_id}:podidentityassociation/${var.cluster_name}/*",
    ]
  }

  statement {
    sid       = "AssociateAccessPolicies"
    actions   = ["eks:AssociateAccessPolicy", "eks:DisassociateAccessPolicy", "eks:ListAccessPolicies"]
    resources = ["*"]
  }

  # Node-group changes need to pass the node IAM role to EKS — and only to EKS.
  statement {
    sid       = "PassRolesToEKSOnly"
    actions   = ["iam:PassRole"]
    resources = ["arn:aws:iam::${var.workload_account_id}:role/*"]

    condition {
      test     = "StringEquals"
      variable = "iam:PassedToService"
      values   = ["eks.amazonaws.com"]
    }
  }

  statement {
    sid       = "ReadAppSecretsMetadataOnly"
    actions   = ["secretsmanager:DescribeSecret", "secretsmanager:ListSecrets"]
    resources = ["*"]
  }
}

resource "aws_ssoadmin_permission_set_inline_policy" "this" {
  for_each = local.access_levels

  instance_arn       = local.instance_arn
  permission_set_arn = aws_ssoadmin_permission_set.this[each.key].arn
  inline_policy      = each.key == "admin" ? data.aws_iam_policy_document.eks_admin.json : data.aws_iam_policy_document.eks_connect.json
}

# Admins get AWS-wide read-only (no secret values, no S3 object reads beyond list)
# so they can troubleshoot load balancers, nodes, RDS and CloudWatch.
resource "aws_ssoadmin_managed_policy_attachment" "admin_readonly" {
  instance_arn       = local.instance_arn
  permission_set_arn = aws_ssoadmin_permission_set.this["admin"].arn
  managed_policy_arn = "arn:aws:iam::aws:policy/ReadOnlyAccess"
}

# Editors can read CloudWatch logs and metrics of the app.
resource "aws_ssoadmin_managed_policy_attachment" "edit_cloudwatch" {
  instance_arn       = local.instance_arn
  permission_set_arn = aws_ssoadmin_permission_set.this["edit"].arn
  managed_policy_arn = "arn:aws:iam::aws:policy/CloudWatchReadOnlyAccess"
}

# ---------------------------------------------------------- assignments -----
# Assigning a permission set to the workload account is what creates the
# AWSReservedSSO_<name>_<suffix> IAM role there. Keep these assignments in place:
# deleting all of them deletes the role, and a new one gets a new suffix.

resource "aws_ssoadmin_account_assignment" "this" {
  for_each = local.access_levels

  instance_arn       = local.instance_arn
  permission_set_arn = aws_ssoadmin_permission_set.this[each.key].arn
  principal_type     = "GROUP"
  principal_id       = local.group_ids[each.key]
  target_type        = "AWS_ACCOUNT"
  target_id          = var.workload_account_id

  depends_on = [
    aws_ssoadmin_permission_set_inline_policy.this,
    aws_ssoadmin_managed_policy_attachment.admin_readonly,
    aws_ssoadmin_managed_policy_attachment.edit_cloudwatch,
  ]
}
