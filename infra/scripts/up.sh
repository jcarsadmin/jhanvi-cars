#!/usr/bin/env bash
# Start a practice session: network, EKS, RDS, Jenkins, controllers, Spinnaker.
# ~25-30 minutes. Stop with infra/scripts/down.sh when you're done — that's what saves credits.
#
#   infra/scripts/up.sh                 # credits mode (default)
#   MODE=production infra/scripts/up.sh
#   REVIEW=1 infra/scripts/up.sh        # show each terraform plan and ask before applying
set -euo pipefail

MODE="${MODE:-credits}"
ROOT="$(git rev-parse --show-toplevel)"
TF="$ROOT/infra/terraform"
start=$(date +%s)

step() { printf '\n\033[1;36m==> %s\033[0m\n' "$*"; }
tf_apply() {
  terraform -chdir="$1" init -input=false >/dev/null
  if [ "${REVIEW:-0}" = "1" ]; then terraform -chdir="$1" apply -input=false
  else terraform -chdir="$1" apply -input=false -auto-approve; fi
}

case "$MODE" in credits|production) ;; *) echo "MODE must be credits or production"; exit 1 ;; esac
for bin in terraform aws kubectl jq; do command -v "$bin" >/dev/null || { echo "missing: $bin"; exit 1; }; done
aws sts get-caller-identity --query Arn --output text

step "1/6  Network, EKS, RDS, Jenkins  (terraform 20-eks, ~20 min)"
tf_apply "$TF/20-eks"
CLUSTER=$(terraform -chdir="$TF/20-eks" output -raw cluster_name)
REGION=$(terraform -chdir="$TF/20-eks" output -raw region)

step "2/6  Controllers: ALB, autoscaler, External Secrets, external-dns, Strimzi  (terraform 30-platform)"
tf_apply "$TF/30-platform"

step "3/6  kubectl access, gp3 storage class, Secrets Manager store, Kafka"
aws eks update-kubeconfig --region "$REGION" --name "$CLUSTER" >/dev/null
kubectl apply -f "$ROOT/infra/k8s/platform/storageclass-gp3.yaml"
kubectl apply -f "$ROOT/infra/k8s/platform/cluster-secret-store.yaml"
kubectl wait --for=condition=Ready clustersecretstore/aws-secrets-manager --timeout=120s

echo "Kafka (Strimzi, 1 KRaft node) ..."
kubectl apply -f "$ROOT/infra/k8s/platform/kafka.yaml"
kubectl -n kafka wait kafka/jhanvi-kafka --for=condition=Ready --timeout=10m
kubectl -n kafka wait kafkatopic/notification-requests --for=condition=Ready --timeout=2m

step "4/6  Spinnaker ($MODE)"
kubectl apply -k "$ROOT/spinnaker/kustomize/overlays/$MODE"
kubectl -n spinnaker wait --for=condition=Ready externalsecret --all --timeout=180s
if [ "$MODE" = "production" ]; then
  kubectl -n spinnaker delete job spinnaker-db-init --ignore-not-found
  kubectl apply -f "$ROOT/spinnaker/kustomize/db-init-job.yml"
  kubectl -n spinnaker wait --for=condition=Complete job/spinnaker-db-init --timeout=300s
fi
for d in $(kubectl -n spinnaker get deploy -o name); do
  kubectl -n spinnaker rollout status "$d" --timeout=15m
done

step "5/6  Jenkins"
JENKINS=$(terraform -chdir="$TF/20-eks" output -raw jenkins_url)
echo "Jenkins:   $JENKINS"
echo "           (first time: aws ssm start-session --target $(terraform -chdir="$TF/20-eks" output -raw jenkins_instance_id)"
echo "            then sudo cat /var/lib/jenkins/secrets/initialAdminPassword)"

step "6/6  Deploy the app"
LATEST=$(git -C "$ROOT" ls-remote --tags --refs origin 'release-*' | sed 's|.*refs/tags/||' | sort -t- -k2 -n | tail -1)
DOMAIN=$(terraform -chdir="$TF/20-eks" output -raw domain_name)
echo "Spinnaker: https://spinnaker.$DOMAIN  (DNS can take a few minutes after the ALB appears)"
if [ -n "$LATEST" ]; then
  echo "Deploy:    Spinnaker > jhanvicars > deploy-eks > Start manual execution > RELEASE_TAG=$LATEST"
else
  echo "Deploy:    no release yet: Jenkins > jhanvi-cars > main > Build with Parameters > SERVICES=all"
fi

mins=$(( ($(date +%s) - start) / 60 ))
printf '\nUp in %d min. Running costs about $0.40/hour in credits mode. Stop with: infra/scripts/down.sh\n' "$mins"
