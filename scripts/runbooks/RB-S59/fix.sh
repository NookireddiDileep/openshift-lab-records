#!/usr/bin/env bash
# RB-S59: replace the 100-core CPU request with a realistic one (100m request, 500m limit).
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

echo ">> Setting requests cpu=100m,memory=128Mi and limits cpu=500m,memory=256Mi"
oc set resources deployment/rca-s59-web --requests=cpu=100m,memory=128Mi --limits=cpu=500m,memory=256Mi
oc rollout status deployment/rca-s59-web --timeout=120s
