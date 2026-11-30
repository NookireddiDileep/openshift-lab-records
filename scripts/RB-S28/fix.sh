#!/usr/bin/env bash
# RB-S28: fix the Service targetPort so it matches the container port (8080).
# usage: ./fix.sh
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

echo ">> Backing up the Service to rca-s28-service-backup.yaml"
oc get service rca-s28-web -o yaml > rca-s28-service-backup.yaml

echo ">> Pointing targetPort at the container port by name would be even safer; here we use 8080"
oc patch service rca-s28-web --type=json \
  -p '[{"op":"replace","path":"/spec/ports/0/targetPort","value":8080}]'
oc get service rca-s28-web -o jsonpath='{.spec.ports[0]}{"\n"}'
echo ">> Done. Run ./verify.sh"
