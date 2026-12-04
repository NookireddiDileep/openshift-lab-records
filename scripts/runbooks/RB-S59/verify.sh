#!/usr/bin/env bash
# RB-S59: show the requests in force, the pod phase, the node it landed on and recent scheduling events.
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

echo ">> Resources configured"
oc get deployment rca-s59-web -o jsonpath='{.spec.template.spec.containers[0].resources}{"\n"}'
echo ">> Pods (expect 1/1 Running; no Pending pods left)"
oc get pods -l app=rca-s59-web -o wide
echo ">> Pending pods, if any, with the scheduler message"
oc get pods -l app=rca-s59-web --field-selector=status.phase=Pending \
  -o jsonpath='{range .items[*]}{.metadata.name}{": "}{.status.conditions[?(@.type=="PodScheduled")].message}{"\n"}{end}'
echo ">> Recent scheduling events"
oc get events --field-selector=involvedObject.kind=Pod --sort-by=.lastTimestamp | tail -5
