#!/usr/bin/env bash
# RB-S61: show the HPA targets, its conditions and the CPU request in force. Read-only.
# usage: ./verify.sh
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

echo ">> HPA (TARGETS should be a number like 1%/60%, not <unknown>)"
oc get hpa rca-s61-web
echo ">> HPA conditions"
oc get hpa rca-s61-web -o jsonpath='{range .status.conditions[*]}{.type}={.status} ({.reason}): {.message}{"\n"}{end}'
echo ">> CPU request in force"
oc get deployment rca-s61-web -o jsonpath='{.spec.template.spec.containers[*].resources}{"\n"}'
echo ">> Pod metrics (needs the metrics API)"
oc adm top pods -l app=rca-s61-web || true
