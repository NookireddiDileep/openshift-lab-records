#!/usr/bin/env bash
# RB-S11 verify: pod Running, secret linked to the ServiceAccount, secret present in the pod spec.
set -euo pipefail

PROJECT=$(oc project -q)
case "$PROJECT" in
  default | openshift-* | kube-*)
    echo "Refusing to run in project '$PROJECT'." >&2
    exit 1
    ;;
esac
echo "Project: $PROJECT"

echo ">> Pods"
oc get pods -l app=rca-s11-app
echo ">> imagePullSecrets on ServiceAccount default (names only)"
oc get sa default -o jsonpath='{range .imagePullSecrets[*]}{.name}{"\n"}{end}'
echo ">> imagePullSecrets in the running pod spec (names only)"
oc get pod -l app=rca-s11-app -o jsonpath='{range .items[0].spec.imagePullSecrets[*]}{.name}{"\n"}{end}'
echo ">> Pulled events"
oc get events --field-selector reason=Pulled --sort-by=.lastTimestamp | tail -n 3
READY=$(oc get deployment rca-s11-app -o jsonpath='{.status.readyReplicas}')
if [ "${READY:-0}" -ge 1 ]; then echo ">> OK"; else echo ">> NOT READY" >&2; exit 1; fi
