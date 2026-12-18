#!/usr/bin/env bash
# RB-P50: remove the objects this runbook created in the current project (the quota is left for the admin).
# usage: ./cleanup.sh
set -euo pipefail

PROJECT=$(oc project -q)
case "$PROJECT" in
  default | openshift-* | kube-*)
    echo "Refusing to run in project '$PROJECT'. Switch to your own project: oc new-project <name>" >&2
    exit 1
    ;;
esac
echo "Project: $PROJECT"
oc delete deployment rca-p50-web --ignore-not-found
