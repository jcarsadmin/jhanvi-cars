# Pod Identity roles: each controller gets its own least-privilege IAM role,
# bound to one ServiceAccount. No access keys, no node-role permissions.

module "ebs_csi_pod_identity" {
  source  = "terraform-aws-modules/eks-pod-identity/aws"
  version = "~> 2.0"

  name                      = "${var.cluster_name}-ebs-csi"
  attach_aws_ebs_csi_policy = true
  # association is made by the aws-ebs-csi-driver add-on (eks.tf)
}

module "lb_controller_pod_identity" {
  source  = "terraform-aws-modules/eks-pod-identity/aws"
  version = "~> 2.0"

  name                            = "${var.cluster_name}-aws-lbc"
  attach_aws_lb_controller_policy = true

  associations = {
    this = {
      cluster_name    = module.eks.cluster_name
      namespace       = "kube-system"
      service_account = "aws-load-balancer-controller"
    }
  }
}

module "cluster_autoscaler_pod_identity" {
  source  = "terraform-aws-modules/eks-pod-identity/aws"
  version = "~> 2.0"

  name                             = "${var.cluster_name}-cluster-autoscaler"
  attach_cluster_autoscaler_policy = true
  cluster_autoscaler_cluster_names = [module.eks.cluster_name]

  associations = {
    this = {
      cluster_name    = module.eks.cluster_name
      namespace       = "kube-system"
      service_account = "cluster-autoscaler"
    }
  }
}

# External Secrets Operator may read ONLY the Jhanvi Cars app and Spinnaker secrets.
module "external_secrets_pod_identity" {
  source  = "terraform-aws-modules/eks-pod-identity/aws"
  version = "~> 2.0"

  name                           = "${var.cluster_name}-external-secrets"
  attach_external_secrets_policy = true
  external_secrets_secrets_manager_arns = concat(
    # all in ../00-foundation
    [
      data.aws_secretsmanager_secret.app.arn,
      data.aws_secretsmanager_secret.rds_master.arn,
      data.aws_secretsmanager_secret.spinnaker.arn,
      data.aws_secretsmanager_secret.spinnaker_mysql_master.arn,
    ],
  )
  external_secrets_create_permission = false

  associations = {
    this = {
      cluster_name    = module.eks.cluster_name
      namespace       = "external-secrets"
      service_account = "external-secrets"
    }
  }
}

# external-dns: keeps Route 53 records for the Ingress hosts (jhanvicars.in, www, spinnaker)
# pointed at the ALB, which gets a new hostname on every rebuild. Only with a Route 53 zone.
module "external_dns_pod_identity" {
  source  = "terraform-aws-modules/eks-pod-identity/aws"
  version = "~> 2.0"

  create = var.route53_zone_id != ""

  name                          = "${var.cluster_name}-external-dns"
  attach_external_dns_policy    = true
  external_dns_hosted_zone_arns = var.route53_zone_id == "" ? [] : ["arn:aws:route53:::hostedzone/${var.route53_zone_id}"]

  associations = {
    this = {
      cluster_name    = module.eks.cluster_name
      namespace       = "kube-system"
      service_account = "external-dns"
    }
  }
}
