#!/usr/bin/env bash
# Print a kubeconfig for the spinnaker-deployer service account (token auth, no AWS CLI needed
# inside Spinnaker). Run with your normal EKS kubeconfig after: kubectl apply -f spinnaker/rbac.yaml
#
#   ./spinnaker/make-kubeconfig.sh > spinnaker-eks.kubeconfig
#
# The file holds a cluster token: keep it out of Git (it is in .gitignore).
set -euo pipefail

NS=spinnaker
SECRET=spinnaker-deployer-token
CONTEXT=eks-jhanvi

server=$(kubectl config view --minify -o jsonpath='{.clusters[0].cluster.server}')
ca=$(kubectl -n "$NS" get secret "$SECRET" -o jsonpath='{.data.ca\.crt}')
token=$(kubectl -n "$NS" get secret "$SECRET" -o jsonpath='{.data.token}' | base64 -d)

cat <<EOF
apiVersion: v1
kind: Config
clusters:
  - name: ${CONTEXT}
    cluster:
      server: ${server}
      certificate-authority-data: ${ca}
users:
  - name: spinnaker-deployer
    user:
      token: ${token}
contexts:
  - name: ${CONTEXT}
    context:
      cluster: ${CONTEXT}
      user: spinnaker-deployer
current-context: ${CONTEXT}
EOF
