#!/usr/bin/env bash
# End a practice session: back up Jenkins, remove everything that costs money per hour.
# Keeps: ../00-foundation (DNS zone, certificate, secrets, Spinnaker pipelines bucket),
#        the Jenkins backup AMI, and the Terraform state bucket. About $2-3/month in total.
#
#   infra/scripts/down.sh
#   SKIP_JENKINS_BACKUP=1 infra/scripts/down.sh   # faster, but Jenkins changes since the last backup are lost
set -euo pipefail

ROOT="$(git rev-parse --show-toplevel)"
TF="$ROOT/infra/terraform"
step() { printf '\n\033[1;33m==> %s\033[0m\n' "$*"; }

terraform -chdir="$TF/20-eks" init -input=false >/dev/null
CLUSTER=$(terraform -chdir="$TF/20-eks" output -raw cluster_name 2>/dev/null || true)
REGION=$(terraform -chdir="$TF/20-eks" output -raw region 2>/dev/null || echo ap-south-1)

if [ -n "$CLUSTER" ] && aws eks describe-cluster --name "$CLUSTER" --region "$REGION" >/dev/null 2>&1; then
  aws eks update-kubeconfig --region "$REGION" --name "$CLUSTER" >/dev/null

  # Things Kubernetes created outside Terraform must go first, while their controllers still
  # run: the ALB (Ingresses), its DNS records (external-dns) and EBS volumes (PVCs).
  step "1/4  Delete the app and Spinnaker (ALB, DNS records, EBS volumes)"
  kubectl delete namespace jhanvi-cars spinnaker --ignore-not-found --wait=true --timeout=10m || true
  kubectl delete -f "$ROOT/infra/k8s/platform/kafka.yaml" --ignore-not-found --wait=true --timeout=5m || true

  echo "Waiting for the ALB to be deleted..."
  for _ in $(seq 1 60); do
    n=$(aws resourcegroupstaggingapi get-resources --region "$REGION" \
          --resource-type-filters elasticloadbalancing:loadbalancer \
          --tag-filters "Key=elbv2.k8s.aws/cluster,Values=$CLUSTER" \
          --query 'length(ResourceTagMappingList)' --output text)
    [ "$n" = "0" ] && break
    sleep 10
  done
  echo "Giving external-dns a minute to remove the DNS records..."
  sleep 70
else
  echo "Cluster not found: skipping the Kubernetes cleanup."
fi

step "2/4  Back up Jenkins as an AMI"
JID=$(terraform -chdir="$TF/20-eks" output -raw jenkins_instance_id 2>/dev/null || true)
if [ -n "$JID" ] && [ "${SKIP_JENKINS_BACKUP:-0}" != "1" ]; then
  aws ec2 stop-instances --region "$REGION" --instance-ids "$JID" >/dev/null
  aws ec2 wait instance-stopped --region "$REGION" --instance-ids "$JID"
  AMI=$(aws ec2 create-image --region "$REGION" --instance-id "$JID" \
          --name "jhanvi-jenkins-$(date +%Y%m%d-%H%M)" --no-reboot \
          --tag-specifications "ResourceType=image,Tags=[{Key=Role,Value=jhanvi-jenkins-backup}]" \
                               "ResourceType=snapshot,Tags=[{Key=Role,Value=jhanvi-jenkins-backup}]" \
          --query ImageId --output text)
  echo "Creating $AMI ..."
  aws ec2 wait image-available --region "$REGION" --image-ids "$AMI"

  # Keep only the newest backup
  for old in $(aws ec2 describe-images --region "$REGION" --owners self \
                 --filters Name=tag:Role,Values=jhanvi-jenkins-backup \
                 --query "Images[?ImageId!='$AMI'].ImageId" --output text); do
    snaps=$(aws ec2 describe-images --region "$REGION" --image-ids "$old" \
              --query 'Images[0].BlockDeviceMappings[].Ebs.SnapshotId' --output text)
    aws ec2 deregister-image --region "$REGION" --image-id "$old"
    for s in $snaps; do aws ec2 delete-snapshot --region "$REGION" --snapshot-id "$s"; done
    echo "Removed old backup $old"
  done
else
  echo "Skipped."
fi

step "3/4  Controllers  (terraform destroy 30-platform)"
terraform -chdir="$TF/30-platform" init -input=false >/dev/null
terraform -chdir="$TF/30-platform" destroy -input=false -auto-approve

step "4/4  Network, EKS, RDS, Jenkins  (terraform destroy 20-eks, ~15 min)"
terraform -chdir="$TF/20-eks" destroy -input=false -auto-approve

step "Leftover check"
vols=$(aws ec2 describe-volumes --region "$REGION" \
         --filters "Name=tag:ebs.csi.aws.com/cluster,Values=true" "Name=status,Values=available" \
         --query 'Volumes[].VolumeId' --output text 2>/dev/null || true)
lbs=$(aws elbv2 describe-load-balancers --region "$REGION" \
        --query "LoadBalancers[?contains(LoadBalancerName, 'jhanvicar') || contains(LoadBalancerName, 'k8s-')].LoadBalancerName" \
        --output text 2>/dev/null || true)
if [ -n "$vols$lbs" ]; then
  [ -n "$vols" ] && echo "EBS volumes left (delete them to stop charges): $vols"
  [ -n "$lbs" ]  && echo "Load balancers left: $lbs"
  exit 1
fi
echo "Nothing left running. See you next session."
