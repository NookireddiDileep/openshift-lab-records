#!/usr/bin/env bash
# RB-P50: fix by giving the container explicit requests and limits that fit inside the project quota.
# usage: ./fix.sh
# Works only in the CURRENT project. Uses oc set resources (no cluster-admin needed).
set -euo pipefail

PROJECT=$(oc project -q)
case "$PROJECT" in
  default | openshift-* | kube-*)
    echo "Refusing to run in project '$PROJECT'. Switch to your own project: oc new-project <name>" >&2
    exit 1
    ;;
esac
echo "Project: $PROJECT"

echo ">> Backup of the Deployment before the change"
oc get deployment rca-p50-web -o yaml > rca-p50-web.backup.yaml
echo "   saved rca-p50-web.backup.yaml"

echo ">> Setting requests (100m / 128Mi) and limits (500m / 256Mi)"
oc set resources deployment/rca-p50-web \
  --requests=cpu=100m,memory=128Mi --limits=cpu=500m,memory=256Mi
oc rollout status deployment/rca-p50-web --timeout=180s
