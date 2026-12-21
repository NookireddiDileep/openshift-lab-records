#!/usr/bin/env bash
# RB-S11 cleanup: remove the lab objects and unlink the pull secret. Current project only.
set -euo pipefail

PROJECT=$(oc project -q)
case "$PROJECT" in
  default | openshift-* | kube-*)
    echo "Refusing to run in project '$PROJECT'." >&2
    exit 1
    ;;
esac
echo "Project: $PROJECT"

oc delete deployment rca-s11-app --ignore-not-found
oc secrets unlink default rca-s11-pull 2>/dev/null || true
oc delete secret rca-s11-pull --ignore-not-found
echo ">> Cleaned. Also delete the private test repository / robot account in the registry UI if no longer needed."
