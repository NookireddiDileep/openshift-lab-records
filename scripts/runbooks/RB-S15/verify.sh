#!/usr/bin/env bash
# RB-S15: check that the app started and wrote its cache.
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

echo ">> Pods (expect 1/1 Running, RESTARTS 0)"
oc get pods -l app=rca-s15-cache
echo ">> UID range of the project and the UID the pod actually got"
oc get ns "$PROJECT" -o jsonpath='{.metadata.annotations.openshift\.io/sa\.scc\.uid-range}{"\n"}'
oc get pods -l app=rca-s15-cache \
  -o jsonpath='{range .items[*]}{.metadata.name}{" scc="}{.metadata.annotations.openshift\.io/scc}{" runAsUser="}{.spec.containers[0].securityContext.runAsUser}{"\n"}{end}'
echo ">> Application log (expect 'cache written')"
oc logs deploy/rca-s15-cache --tail=5
