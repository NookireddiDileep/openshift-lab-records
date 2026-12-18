#!/usr/bin/env bash
# RB-P50: show the current state: quota usage, Deployment readiness, pods, and recent ReplicaSet events.
# usage: ./verify.sh
# Read-only. Works only in the CURRENT project.
set -euo pipefail

PROJECT=$(oc project -q)
case "$PROJECT" in
  default | openshift-* | kube-*)
    echo "Refusing to run in project '$PROJECT'. Switch to your own project: oc new-project <name>" >&2
    exit 1
    ;;
esac
echo "Project: $PROJECT"

echo ">> Quota usage (Used vs Hard)"
oc describe resourcequota
echo ">> Deployment, ReplicaSet and pods (healthy = 1/1 and one Running pod)"
oc get deploy,rs,pods -l app=rca-p50-web
echo ">> Latest ReplicaSet events"
oc get events --field-selector involvedObject.kind=ReplicaSet --sort-by=.lastTimestamp | tail -n 5
