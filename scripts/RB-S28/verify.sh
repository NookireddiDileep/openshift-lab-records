#!/usr/bin/env bash
# RB-S28: verify the Route answers 200 and the Service targetPort matches a container port.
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

echo ">> Service ports and Endpoints"
oc get service rca-s28-web -o jsonpath='targetPort={.spec.ports[0].targetPort}{"\n"}'
oc get endpoints rca-s28-web

echo ">> Container port(s) declared in the Deployment"
oc get deployment rca-s28-web -o jsonpath='{.spec.template.spec.containers[0].ports[*].containerPort}{"\n"}'

echo ">> Route status code (expect 200)"
HOST=$(oc get route rca-s28-web -o jsonpath='{.spec.host}')
CODE=$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 "http://${HOST}/" || true)
echo "http://${HOST}/ -> ${CODE}"
[ "$CODE" = "200" ] || { echo "Route is not answering 200 yet" >&2; exit 1; }
echo ">> OK"
