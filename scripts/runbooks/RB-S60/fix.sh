#!/usr/bin/env bash
# RB-S60: fix by removing the bad nodeSelector from the Deployment (backup first).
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

echo ">> Backing up the Deployment to rca-s60-deploy-backup.yaml"
oc get deployment rca-s60-web -o yaml > rca-s60-deploy-backup.yaml

echo ">> Removing spec.template.spec.nodeSelector"
oc patch deployment rca-s60-web --type=json -p '[{"op":"remove","path":"/spec/template/spec/nodeSelector"}]'
oc rollout status deployment/rca-s60-web --timeout=180s
