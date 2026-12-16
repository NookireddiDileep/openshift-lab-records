#!/usr/bin/env bash
# RB-S58: check pods are Ready, endpoints are populated and the Route answers 200.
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

echo ">> Pods (expect 2/2 pods 1/1 Ready, RESTARTS 0)"
oc get pods -l app=rca-s58-web
echo ">> Endpoints (expect two pod IPs, no notReadyAddresses)"
oc get endpoints rca-s58-web
oc get endpoints rca-s58-web -o jsonpath='{.subsets[*].notReadyAddresses}{"\n"}'
echo ">> Route"
HOST=$(oc get route rca-s58-web -o jsonpath='{.spec.host}')
echo "host: $HOST"
curl -s -o /dev/null -w 'HTTP %{http_code}\n' "http://$HOST/" || true
