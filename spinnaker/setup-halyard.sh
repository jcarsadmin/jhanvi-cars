#!/usr/bin/env bash
# Configure and install Spinnaker on EKS with Halyard. Run these INSIDE the Halyard container
# (see docs/jenkins-spinnaker.md, step 3). Edit the variables first. Safe to re-run.
set -euo pipefail

SPINNAKER_VERSION="${SPINNAKER_VERSION:?run 'hal version list' and set SPINNAKER_VERSION to the newest}"
AWS_REGION="${AWS_REGION:-ap-south-1}"
S3_BUCKET="${S3_BUCKET:-jhanvi-cars-spinnaker}"       # created by you beforehand, private, versioning on
KUBECONFIG_FILE="${KUBECONFIG_FILE:-/home/spinnaker/.kube/spinnaker-eks.kubeconfig}"
JENKINS_URL="${JENKINS_URL:-http://jenkins.internal:8080}"   # must be reachable from the EKS pods
JENKINS_USER="${JENKINS_USER:-spinnaker}"
GITHUB_TOKEN_FILE="${GITHUB_TOKEN_FILE:-/home/spinnaker/.secrets/github-token}"  # read-only PAT

# --- Version ----------------------------------------------------------------
hal config version edit --version "$SPINNAKER_VERSION"

# --- Kubernetes account (where apps AND Spinnaker itself run) --------------
hal config provider kubernetes enable
if ! hal config provider kubernetes account get eks-jhanvi -q >/dev/null 2>&1; then
  hal config provider kubernetes account add eks-jhanvi \
    --context eks-jhanvi \
    --kubeconfig-file "$KUBECONFIG_FILE"
fi
hal config deploy edit --type distributed --account-name eks-jhanvi --location spinnaker

# --- Storage (pipelines, applications) --------------------------------------
# Prompts for the IAM access key of a user limited to this bucket.
hal config storage s3 edit --bucket "$S3_BUCKET" --region "$AWS_REGION" \
  --access-key-id "${AWS_ACCESS_KEY_ID:?set AWS_ACCESS_KEY_ID}" --secret-access-key
hal config storage edit --type s3

# --- Artifacts: chart (git/repo) and values-eks.yaml (github/file) ----------
hal config artifact gitrepo enable
hal config artifact gitrepo account get jhanvi-gitrepo -q >/dev/null 2>&1 || \
  hal config artifact gitrepo account add jhanvi-gitrepo        # public repo, no credentials needed

hal config artifact github enable
hal config artifact github account get jhanvi-github -q >/dev/null 2>&1 || \
  hal config artifact github account add jhanvi-github --token-file "$GITHUB_TOKEN_FILE"

# --- Jenkins (CI) -----------------------------------------------------------
hal config ci jenkins enable
if ! hal config ci jenkins master get jenkins -q >/dev/null 2>&1; then
  # Prompts for the Jenkins API token of $JENKINS_USER
  hal config ci jenkins master add jenkins \
    --address "$JENKINS_URL" --username "$JENKINS_USER" --password
fi

# --- Install / upgrade ------------------------------------------------------
hal deploy apply
echo "Spinnaker $SPINNAKER_VERSION applied. Open it with: hal deploy connect  (then http://localhost:9000)"
