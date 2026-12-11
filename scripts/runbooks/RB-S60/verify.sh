#!/usr/bin/env bash
# RB-S60: show the scheduling state and the reason the scheduler gave.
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

echo ">> nodeSelector in the pod template (empty after the fix)"
oc get deployment rca-s60-web -o jsonpath='{.spec.template.spec.nodeSelector}{"\n"}'

echo ">> Pods and the nodes they landed on"
oc get pods -l app=rca-s60-web -o wide

echo ">> Latest scheduling events"
oc get events --field-selector reason=FailedScheduling --sort-by=.lastTimestamp | tail -n 3 || true

READY=$(oc get deployment rca-s60-web -o jsonpath='{.status.readyReplicas}')
[ "${READY:-0}" = "2" ] || { echo "Not all replicas Ready yet (ready=${READY:-0})" >&2; exit 1; }
echo ">> OK: 2/2 replicas Ready"
