#!/usr/bin/env bash
# RB-S46: verify the claim is Bound and the app writes to the volume.
# usage: ./verify.sh
# Read-only; works only in the CURRENT project.
set -euo pipefail

PROJECT=$(oc project -q)
case "$PROJECT" in
  default | openshift-* | kube-*)
    echo "Refusing to run in project '$PROJECT'. Switch to your own project: oc new-project <name>" >&2
    exit 1
    ;;
esac
echo "Project: $PROJECT"

echo ">> PVC and pod"
oc get pvc rca-s46-data
oc get pods -l app=rca-s46-app
PHASE=$(oc get pvc rca-s46-data -o jsonpath='{.status.phase}')
[ "$PHASE" = "Bound" ] || { echo "PVC is '$PHASE', expected Bound" >&2; exit 1; }
echo ">> Last heartbeat written to the volume"
oc exec deploy/rca-s46-app -- tail -n 2 /data/heartbeat.log
echo ">> OK"
