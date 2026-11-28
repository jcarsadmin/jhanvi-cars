module "eks" {
  source  = "terraform-aws-modules/eks/aws"
  version = "~> 21.0"

  name               = var.cluster_name
  kubernetes_version = var.kubernetes_version

  vpc_id                   = module.vpc.vpc_id
  subnet_ids               = module.vpc.private_subnets
  control_plane_subnet_ids = module.vpc.private_subnets

  # API endpoint: reachable inside the VPC, and from the internet only from allowed CIDRs.
  endpoint_private_access      = true
  endpoint_public_access       = true
  endpoint_public_access_cidrs = var.public_api_cidrs

  # Access entries only. No aws-auth ConfigMap.
  authentication_mode = "API"

  # The identity that runs `terraform apply` is cluster admin (kubectl, ../30-platform).
  enable_cluster_creator_admin_permissions = true

  # Control-plane logs to CloudWatch: who did what (audit), who logged in (authenticator).
  # (CloudWatch ingestion is billed per GB; audit logs are the big one. Off in credits mode.)
  enabled_log_types                      = var.control_plane_log_types
  create_cloudwatch_log_group            = length(var.control_plane_log_types) > 0
  cloudwatch_log_group_retention_in_days = var.log_retention_days

  # Kubernetes Secrets are envelope-encrypted with a KMS key the module creates.
  # (enabled by default; listed here so it is explicit)
  encryption_config = {
    resources = ["secrets"]
  }

  addons = {
    vpc-cni = {
      before_compute = true
      most_recent    = true
      configuration_values = jsonencode({
        enableNetworkPolicy = "true"
        env = {
          # /28 prefixes per ENI slot: many more pods per node, fewer IP-exhaustion surprises
          ENABLE_PREFIX_DELEGATION = "true"
          WARM_PREFIX_TARGET       = "1"
        }
      })
    }
    eks-pod-identity-agent = {
      before_compute = true
      most_recent    = true
    }
    kube-proxy = {
      most_recent = true
    }
    coredns = {
      most_recent = true
    }
    aws-ebs-csi-driver = {
      most_recent = true
      pod_identity_association = [{
        role_arn        = module.ebs_csi_pod_identity.iam_role_arn
        service_account = "ebs-csi-controller-sa"
      }]
    }
    metrics-server = {
      most_recent = true
    }
  }

  eks_managed_node_groups = {
    general = {
      ami_type       = "AL2023_x86_64_STANDARD"
      instance_types = var.node_instance_types
      capacity_type  = var.node_capacity_type

      min_size     = var.node_group_size.min
      desired_size = var.node_group_size.desired
      max_size     = var.node_group_size.max

      # Spread across 3 AZs: private subnets behind NAT, or public subnets in no-NAT credits mode
      subnet_ids = var.enable_nat_gateway ? module.vpc.private_subnets : module.vpc.public_subnets

      # disk_size is ignored with the module's launch template; set the root volume here.
      block_device_mappings = {
        xvda = {
          device_name = "/dev/xvda"
          ebs = {
            volume_size           = 50
            volume_type           = "gp3"
            encrypted             = true
            delete_on_termination = true
          }
        }
      }

      # Rolling node upgrades: replace one node at a time (PDBs are respected).
      update_config = {
        max_unavailable = 1
      }

      labels = {
        "jhanvi.in/pool" = "general"
      }

      # Cap pods per node so kubelet's memory reservation stays small on 4 GiB nodes.
      cloudinit_pre_nodeadm = [{
        content_type = "application/node.eks.aws"
        content      = <<-EOT
          ---
          apiVersion: node.eks.aws/v1alpha1
          kind: NodeConfig
          spec:
            kubelet:
              config:
                maxPods: ${var.node_max_pods}
        EOT
      }]

      # SSM Session Manager instead of SSH keys.
      iam_role_additional_policies = {
        ssm = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
      }
    }
  }

  # The RDS security group (rds.tf) allows PostgreSQL from this node security group.
  node_security_group_tags = {
    "karpenter.sh/discovery" = var.cluster_name # ready if you add Karpenter later
  }
}
