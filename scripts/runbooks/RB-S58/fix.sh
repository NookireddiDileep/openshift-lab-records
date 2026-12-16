#!/usr/bin/env bash
# RB-S58: point the readiness probe at a path the app really serves (/), then wait for the rollout.
# usage: ./fix.sh
# Works only in the CURRENT project; touches only deployment/rca-s58-web.
set -euo pipefail

PROJECT=$(oc project -q)
case "$PROJECT" in
  default | openshift-* | kube-*)
    echo "Refusing to run in project '$PROJECT'. Switch to your own project: oc new-project <name>" >&2
    exit 1
    ;;
esac
echo "Project: $PROJECT"

echo ">> Setting readiness probe to GET / :8080"
oc set probe deployment/rca-s58-web --readiness --get-url=http://:8080/ --period-seconds=5 --failure-threshold=3
echo ">> Waiting for the rollout"
oc rollout status deployment/rca-s58-web --timeout=180s
