#!/usr/bin/env bash
# RB-S45: delete everything this runbook created. Works only in the CURRENT project.
set -euo pipefail

PROJECT=$(oc project -q)
case "$PROJECT" in
  default | openshift-* | kube-*)
    echo "Refusing to run in project '$PROJECT'. Switch to your own project: oc new-project <name>" >&2
    exit 1
    ;;
esac
echo "Project: $PROJECT"

oc delete deployment rca-s45-web --ignore-not-found
oc delete configmap rca-s45-config --ignore-not-found
