#!/usr/bin/env bash
# RB-S61: give the container a CPU request (100m) and limit (200m) so the HPA can compute a percentage.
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

echo ">> Setting requests cpu=100m,memory=64Mi and limits cpu=200m,memory=128Mi (rolls the pods)"
oc set resources deployment/rca-s61-web --requests=cpu=100m,memory=64Mi --limits=cpu=200m,memory=128Mi
oc rollout status deployment/rca-s61-web --timeout=180s
echo ">> Give the HPA about a minute to read metrics from the new pods, then run verify.sh"
