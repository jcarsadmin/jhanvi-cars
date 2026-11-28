# -----------------------------------------------------------------------------
# Cluster platform: the controllers the app and Spinnaker need before Spinnaker
# can deploy anything.
#
#   aws-load-balancer-controller  Ingress -> ALB (TLS via ACM, /api rewrite)
#   cluster-autoscaler            adds/removes nodes in the managed node group
#   external-secrets              AWS Secrets Manager -> Kubernetes Secrets
#   external-dns                  Route 53 records for the Ingress hosts -> ALB
#   strimzi                       Kafka operator (cluster: infra/k8s/platform/kafka.yaml)
#
# Spinnaker itself is installed with kubectl apply -k spinnaker/kustomize/overlays/<mode>.
#
# Their IAM roles + Pod Identity associations are in ../20-eks/pod-identity.tf.
# Versions: pin each chart to an exact version after the first apply
# (helm list -A) and bump deliberately.
# -----------------------------------------------------------------------------

terraform {
  required_version = ">= 1.10"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
    helm = {
      source  = "hashicorp/helm"
      version = "~> 3.0"
    }
  }

  backend "s3" {
    bucket       = "jhanvi-cars-tfstate"
    key          = "prod/30-platform.tfstate"
    region       = "ap-south-1"
    encrypt      = true
    use_lockfile = true
  }
}

data "terraform_remote_state" "eks" {
  backend = "s3"
  config = {
    bucket = "jhanvi-cars-tfstate"
    key    = "prod/20-eks.tfstate"
    region = "ap-south-1"
  }
}

locals {
  eks = data.terraform_remote_state.eks.outputs
}

provider "aws" {
  region = local.eks.region
}

provider "helm" {
  kubernetes = {
    host                   = local.eks.cluster_endpoint
    cluster_ca_certificate = base64decode(local.eks.cluster_certificate_authority_data)
    exec = {
      api_version = "client.authentication.k8s.io/v1beta1"
      command     = "aws"
      args        = ["eks", "get-token", "--cluster-name", local.eks.cluster_name, "--region", local.eks.region]
    }
  }
}

variable "cluster_autoscaler_image_tag" {
  description = "Must match the cluster's Kubernetes minor version (1.35 -> v1.35.x)."
  type        = string
  default     = "v1.35.0"
}

# ------------------------------------------------------ AWS LB Controller ----

resource "helm_release" "aws_load_balancer_controller" {
  name       = "aws-load-balancer-controller"
  namespace  = "kube-system"
  repository = "https://aws.github.io/eks-charts"
  chart      = "aws-load-balancer-controller"
  version    = ">= 1.14.1" # 1.14.1 (controller v2.14.1) added ALB URL rewrite (transforms)

  values = [yamlencode({
    clusterName  = local.eks.cluster_name
    region       = local.eks.region
    vpcId        = local.eks.vpc_id
    replicaCount = 2
    serviceAccount = {
      create = true
      name   = "aws-load-balancer-controller" # Pod Identity association uses this name
    }
    podDisruptionBudget = { maxUnavailable = 1 }
  })]
}

# ------------------------------------------------------ cluster-autoscaler ---

resource "helm_release" "cluster_autoscaler" {
  name       = "cluster-autoscaler"
  namespace  = "kube-system"
  repository = "https://kubernetes.github.io/autoscaler"
  chart      = "cluster-autoscaler"
  version    = ">= 9.43.0"

  values = [yamlencode({
    awsRegion     = local.eks.region
    autoDiscovery = { clusterName = local.eks.cluster_name }
    image         = { tag = var.cluster_autoscaler_image_tag }
    rbac = {
      serviceAccount = { create = true, name = "cluster-autoscaler" }
    }
    extraArgs = {
      "balance-similar-node-groups"   = true
      "skip-nodes-with-local-storage" = false
      "expander"                      = "least-waste"
      "scale-down-unneeded-time"      = "10m"
    }
  })]
}

# ------------------------------------------------------ External Secrets -----

resource "helm_release" "external_secrets" {
  name             = "external-secrets"
  namespace        = "external-secrets"
  create_namespace = true
  repository       = "https://charts.external-secrets.io"
  chart            = "external-secrets"
  version          = ">= 0.17.0" # serves the external-secrets.io/v1 API used below

  values = [yamlencode({
    installCRDs = true
    serviceAccount = {
      create = true
      name   = "external-secrets" # Pod Identity association uses this name
    }
  })]
}

# ------------------------------------------------------ external-dns ---------
# Route 53 records for every Ingress host (jhanvicars.in, www, spinnaker) -> the ALB.
# The ALB gets a new hostname on every rebuild; this keeps DNS pointing at it.
# policy "sync" also deletes the records when the Ingresses go away (down.sh).

resource "helm_release" "external_dns" {
  count = local.eks.route53_zone_id == "" ? 0 : 1

  name       = "external-dns"
  namespace  = "kube-system"
  repository = "https://kubernetes-sigs.github.io/external-dns/"
  chart      = "external-dns"
  version    = ">= 1.15.0"

  values = [yamlencode({
    provider      = { name = "aws" }
    env           = [{ name = "AWS_DEFAULT_REGION", value = local.eks.region }]
    policy        = "sync"
    registry      = "txt"
    txtOwnerId    = local.eks.cluster_name
    domainFilters = [local.eks.domain_name]
    extraArgs     = ["--zone-id-filter=${local.eks.route53_zone_id}"]
    sources       = ["ingress"]
    serviceAccount = {
      create = true
      name   = "external-dns" # Pod Identity association uses this name
    }
  })]

  depends_on = [helm_release.aws_load_balancer_controller]
}

# ------------------------------------------------------ Strimzi (Kafka) ------
# The operator only. The Kafka cluster and topics are Kubernetes resources in
# infra/k8s/platform/kafka.yaml (applied by infra/scripts/up.sh), because their CRDs
# don't exist until this release is installed.

resource "helm_release" "strimzi" {
  name             = "strimzi"
  namespace        = "kafka"
  create_namespace = true
  repository       = "oci://quay.io/strimzi-helm"
  chart            = "strimzi-kafka-operator"
  version          = var.strimzi_version

  values = [yamlencode({
    # Watch only its own namespace, where the Kafka cluster lives
    watchAnyNamespace = false
    resources = {
      requests = { cpu = "100m", memory = "256Mi" }
      limits   = { memory = "384Mi" }
    }
  })]
}

variable "strimzi_version" {
  description = "Strimzi operator chart (1.3.x runs Kafka 4.3 in KRaft mode, API kafka.strimzi.io/v1)."
  type        = string
  default     = "1.3.1"
}
