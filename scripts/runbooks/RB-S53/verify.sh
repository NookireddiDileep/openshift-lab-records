#!/usr/bin/env bash
# RB-S53: verify the volume has free space and the writer is healthy again.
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

echo ">> PVC"
oc get pvc rca-s53-data
echo ">> Pod"
oc get pods -l app=rca-s53-writer
echo ">> Space and inodes inside the pod"
oc exec deploy/rca-s53-writer -- df -h /data
oc exec deploy/rca-s53-writer -- df -i /data
echo ">> Last lines of app.log"
oc exec deploy/rca-s53-writer -- tail -n 3 /data/app.log

USE=$(oc exec deploy/rca-s53-writer -- df --output=pcent /data | tail -n 1 | tr -dc '0-9')
echo "Use% = ${USE}"
[ "$USE" -lt 90 ] || { echo "Volume is still above 90% full" >&2; exit 1; }
echo ">> OK"
