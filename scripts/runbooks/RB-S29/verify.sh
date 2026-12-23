#!/usr/bin/env bash
# RB-S29: verify the listener address, the pod-IP test and the Route status code.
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

echo ">> BIND_ADDR in the Deployment"
oc get deployment rca-s29-web -o jsonpath='{.spec.template.spec.containers[0].env[?(@.name=="BIND_ADDR")].value}{"\n"}'

echo ">> Endpoints"
oc get endpoints rca-s29-web

echo ">> Pod IP test from inside one pod (python urllib, no curl needed); expect 200 after the fix"
POD=$(oc get pod -l app=rca-s29-web -o jsonpath='{.items[0].metadata.name}')
POD_IP=$(oc get pod "$POD" -o jsonpath='{.status.podIP}')
oc exec "$POD" -- python3 -c "import sys,urllib.request as u; print(u.urlopen('http://${POD_IP}:8080/', timeout=5).status)" || echo "pod IP test failed"

echo ">> Route status code (expect 200)"
HOST=$(oc get route rca-s29-web -o jsonpath='{.spec.host}')
CODE=$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 "http://${HOST}/" || true)
echo "http://${HOST}/ -> ${CODE}"
[ "$CODE" = "200" ] || { echo "Route is not answering 200 yet" >&2; exit 1; }
echo ">> OK"
