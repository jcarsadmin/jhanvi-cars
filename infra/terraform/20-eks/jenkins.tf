# -----------------------------------------------------------------------------
# Jenkins (CI) on one EC2 instance in a public subnet.
#
#   https://jenkins.<domain>   Caddy (Let's Encrypt) -> Jenkins :8080
#                              allowed from jenkins_admin_cidrs and GitHub's webhook IPs
#   http://<private-ip>:8080   Spinnaker's igor polls Jenkins here, from the EKS nodes only
#
# No SSH: connect with SSM Session Manager (aws ssm start-session --target <instance-id>).
#
# Survives teardowns: infra/scripts/down.sh saves the instance as an AMI tagged
# jhanvi-jenkins-backup before destroying; the next apply starts from the newest one, so
# plugins, jobs, credentials and build history come back. Without a backup: fresh Ubuntu.
# Builds run Docker on this instance (Jenkinsfile: agent label "docker").
# -----------------------------------------------------------------------------

data "aws_ami" "ubuntu_2404" {
  most_recent = true
  owners      = ["099720109477"] # Canonical

  filter {
    name   = "name"
    values = ["ubuntu/images/hvm-ssd-gp3/ubuntu-noble-24.04-amd64-server-*"]
  }
  filter {
    name   = "architecture"
    values = ["x86_64"]
  }
}

# Newest Jenkins backup made by infra/scripts/down.sh, if any
data "aws_ami_ids" "jenkins_backup" {
  owners     = ["self"]
  sort_ascending = false

  filter {
    name   = "tag:Role"
    values = ["jhanvi-jenkins-backup"]
  }
}

# GitHub's webhook source ranges (IPv4), so pushes reach Jenkins without opening it to everyone
data "http" "github_meta" {
  url             = "https://api.github.com/meta"
  request_headers = { Accept = "application/json" }
}

locals {
  jenkins_ami          = length(data.aws_ami_ids.jenkins_backup.ids) > 0 ? data.aws_ami_ids.jenkins_backup.ids[0] : data.aws_ami.ubuntu_2404.id
  jenkins_host         = "jenkins.${var.domain_name}"
  github_hook_cidrs    = [for c in jsondecode(data.http.github_meta.response_body).hooks : c if !strcontains(c, ":")]
  jenkins_admin_cidrs  = length(var.jenkins_admin_cidrs) > 0 ? var.jenkins_admin_cidrs : var.public_api_cidrs
  jenkins_https_cidrs  = distinct(concat(local.jenkins_admin_cidrs, local.github_hook_cidrs))
}

# ------------------------------------------------------------- networking ----

resource "aws_security_group" "jenkins" {
  name_prefix = "${var.cluster_name}-jenkins-"
  description = "Jenkins: HTTPS from admins + GitHub hooks, 8080 from EKS nodes"
  vpc_id      = module.vpc.vpc_id

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_vpc_security_group_ingress_rule" "jenkins_https" {
  for_each = toset(local.jenkins_https_cidrs)

  security_group_id = aws_security_group.jenkins.id
  description       = "HTTPS (admins / GitHub webhooks)"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  cidr_ipv4         = each.value
}

# Let's Encrypt HTTP-01 challenge; Caddy redirects every other request to HTTPS.
resource "aws_vpc_security_group_ingress_rule" "jenkins_http_acme" {
  security_group_id = aws_security_group.jenkins.id
  description       = "HTTP for Let's Encrypt (redirects to HTTPS)"
  ip_protocol       = "tcp"
  from_port         = 80
  to_port           = 80
  cidr_ipv4         = "0.0.0.0/0"
}

resource "aws_vpc_security_group_ingress_rule" "jenkins_from_eks" {
  security_group_id            = aws_security_group.jenkins.id
  description                  = "Spinnaker igor -> Jenkins API"
  ip_protocol                  = "tcp"
  from_port                    = 8080
  to_port                      = 8080
  referenced_security_group_id = module.eks.node_security_group_id
}

resource "aws_vpc_security_group_egress_rule" "jenkins_all" {
  security_group_id = aws_security_group.jenkins.id
  description       = "Docker Hub, GitHub, npm, OS updates"
  ip_protocol       = "-1"
  cidr_ipv4         = "0.0.0.0/0"
}

# ------------------------------------------------------------------- IAM -----

resource "aws_iam_role" "jenkins" {
  name_prefix = "${var.cluster_name}-jenkins-"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "ec2.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy_attachment" "jenkins_ssm" {
  role       = aws_iam_role.jenkins.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_instance_profile" "jenkins" {
  name_prefix = "${var.cluster_name}-jenkins-"
  role        = aws_iam_role.jenkins.name
}

# -------------------------------------------------------------- instance -----

resource "aws_instance" "jenkins" {
  ami                    = local.jenkins_ami
  instance_type          = var.jenkins_instance_type
  subnet_id              = module.vpc.public_subnets[0]
  private_ip             = cidrhost(module.vpc.public_subnets_cidr_blocks[0], 10) # fixed, so JENKINS_URL never changes
  vpc_security_group_ids = [aws_security_group.jenkins.id]
  iam_instance_profile   = aws_iam_instance_profile.jenkins.name

  metadata_options {
    http_tokens   = "required" # IMDSv2 only
    http_endpoint = "enabled"
  }

  root_block_device {
    volume_size           = 60
    volume_type           = "gp3"
    encrypted             = true
    delete_on_termination = true
  }

  user_data_replace_on_change = false
  user_data = <<-EOT
    #!/bin/bash
    set -euxo pipefail
    export DEBIAN_FRONTEND=noninteractive

    # Restored from a backup AMI: everything is installed already, just (re)start Caddy.
    if [ -d /var/lib/jenkins/jobs ] && systemctl is-enabled jenkins >/dev/null 2>&1; then
      docker rm -f caddy || true
      docker run -d --name caddy --restart unless-stopped --network host \
        -v caddy_data:/data -v caddy_config:/config \
        caddy:2 caddy reverse-proxy --from ${local.jenkins_host} --to localhost:8080
      exit 0
    fi

    apt-get update
    apt-get install -y fontconfig openjdk-21-jre git python3 docker.io curl

    # Jenkins LTS (repository key rotated Dec 2025: jenkins.io-2026.key)
    install -d -m 0755 /etc/apt/keyrings
    curl -fsSL https://pkg.jenkins.io/debian-stable/jenkins.io-2026.key -o /etc/apt/keyrings/jenkins-keyring.asc
    echo "deb [signed-by=/etc/apt/keyrings/jenkins-keyring.asc] https://pkg.jenkins.io/debian-stable binary/" \
      > /etc/apt/sources.list.d/jenkins.list
    apt-get update
    apt-get install -y jenkins

    usermod -aG docker jenkins
    systemctl enable --now docker
    systemctl restart jenkins

    # HTTPS in front of Jenkins. Caddy gets a Let's Encrypt certificate as soon as
    # ${local.jenkins_host} resolves to this instance's Elastic IP.
    docker rm -f caddy || true
    docker run -d --name caddy --restart unless-stopped --network host \
      -v caddy_data:/data -v caddy_config:/config \
      caddy:2 caddy reverse-proxy --from ${local.jenkins_host} --to localhost:8080
  EOT

  tags = {
    Name = "${var.cluster_name}-jenkins"
  }

  lifecycle {
    ignore_changes = [ami] # don't replace a running Jenkins when a newer AMI appears
  }
}

resource "aws_eip" "jenkins" {
  domain   = "vpc"
  instance = aws_instance.jenkins.id

  tags = {
    Name = "${var.cluster_name}-jenkins"
  }
}

resource "aws_route53_record" "jenkins" {
  count = var.route53_zone_id == "" ? 0 : 1

  zone_id = var.route53_zone_id
  name    = local.jenkins_host
  type    = "A"
  ttl     = 300
  records = [aws_eip.jenkins.public_ip]
}
