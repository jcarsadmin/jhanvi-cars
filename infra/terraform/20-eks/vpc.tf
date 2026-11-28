data "aws_availability_zones" "available" {
  filter {
    name   = "opt-in-status"
    values = ["opt-in-not-required"]
  }
}

locals {
  azs = slice(data.aws_availability_zones.available.names, 0, 3)
}

# 3 AZs. Pods take real VPC IPs (VPC CNI), so the private subnets are large (/19 = 8,187 IPs each).
#   public   10.20.0.0/24  .1.0/24  .2.0/24     ALB, NAT gateways
#   private  10.20.32.0/19 .64.0/19 .96.0/19    nodes + pods
#   database 10.20.8.0/24  .9.0/24  .10.0/24    RDS only, no route to the internet
module "vpc" {
  source  = "terraform-aws-modules/vpc/aws"
  version = "~> 6.0"

  name = "${var.cluster_name}-vpc"
  cidr = var.vpc_cidr
  azs  = local.azs

  public_subnets   = [for i in range(3) : cidrsubnet(var.vpc_cidr, 8, i)]
  database_subnets = [for i in range(3) : cidrsubnet(var.vpc_cidr, 8, i + 8)]
  private_subnets  = [for i in range(3) : cidrsubnet(var.vpc_cidr, 3, i + 1)]

  enable_nat_gateway     = var.enable_nat_gateway
  one_nat_gateway_per_az = var.enable_nat_gateway && !var.single_nat_gateway # prod: no single point of failure for egress
  single_nat_gateway     = var.enable_nat_gateway && var.single_nat_gateway

  # No NAT (credits mode): nodes run in the public subnets with public IPs for outbound
  # traffic (Docker Hub, AWS APIs). Inbound is still closed by the node security group.
  map_public_ip_on_launch = !var.enable_nat_gateway

  enable_dns_hostnames = true
  enable_dns_support   = true

  create_database_subnet_group       = true
  create_database_subnet_route_table = true

  # The AWS Load Balancer Controller picks subnets by these tags.
  public_subnet_tags = {
    "kubernetes.io/role/elb" = 1
  }
  private_subnet_tags = {
    "kubernetes.io/role/internal-elb" = 1
  }

  # VPC flow logs for security investigations.
  enable_flow_log                                 = var.enable_flow_logs
  create_flow_log_cloudwatch_log_group            = var.enable_flow_logs
  create_flow_log_cloudwatch_iam_role             = var.enable_flow_logs
  flow_log_cloudwatch_log_group_retention_in_days = 30
}

# Keep ECR/S3 image pulls and STS calls off the NAT gateways (cheaper, and still
# works if a NAT gateway has an outage).
module "vpc_endpoints" {
  source  = "terraform-aws-modules/vpc/aws//modules/vpc-endpoints"
  version = "~> 6.0"

  vpc_id = module.vpc.vpc_id

  create_security_group      = var.enable_interface_endpoints
  security_group_name_prefix = "${var.cluster_name}-vpce-"
  security_group_rules = {
    https_from_vpc = {
      description = "HTTPS from the VPC"
      cidr_blocks = [module.vpc.vpc_cidr_block]
    }
  }

  endpoints = merge(
    {
      # Free: S3 traffic (ECR image layers live in S3) skips the NAT gateway.
      s3 = {
        service         = "s3"
        service_type    = "Gateway"
        route_table_ids = module.vpc.private_route_table_ids
      }
    },
    var.enable_interface_endpoints ? {
      sts = {
        service             = "sts"
        private_dns_enabled = true
        subnet_ids          = module.vpc.private_subnets
      }
      ecr_api = {
        service             = "ecr.api"
        private_dns_enabled = true
        subnet_ids          = module.vpc.private_subnets
      }
      ecr_dkr = {
        service             = "ecr.dkr"
        private_dns_enabled = true
        subnet_ids          = module.vpc.private_subnets
      }
      secretsmanager = {
        service             = "secretsmanager"
        private_dns_enabled = true
        subnet_ids          = module.vpc.private_subnets
      }
    } : {}
  )
}
