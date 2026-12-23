#!/usr/bin/env bash
# RB-S29: make the app listen on all interfaces (BIND_ADDR=0.0.0.0) and wait for the rollout.
# usage: ./fix.sh
# Works only in the CURRENT project.
set -euo pipefail

PROJECT=$(oc project -q)
case "$PROJECT" in
  default | openshift-* | kube-*)
    echo "Refusing to run in project '$PROJECT'. Switch to your own project: oc new-project <name>" >&2
    exit 1
    ;;
esac
echo "Project: $PROJECT"

echo ">> Backing up the Deployment to rca-s29-deployment-backup.yaml"
oc get deployment rca-s29-web -o yaml > rca-s29-deployment-backup.yaml

echo ">> Setting BIND_ADDR=0.0.0.0 (this triggers a new rollout)"
oc set env deployment/rca-s29-web BIND_ADDR=0.0.0.0
oc rollout status deployment/rca-s29-web --timeout=180s
echo ">> Done. Run ./verify.sh"
