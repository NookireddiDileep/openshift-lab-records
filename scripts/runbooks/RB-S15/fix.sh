#!/usr/bin/env bash
# RB-S15: workaround fix - mount an emptyDir at the path the app writes to (writable for the pod's group via fsGroup).
# The permanent fix is in the image (chgrp -R 0 <dir> && chmod -R g=u <dir>); see the runbook, section 6.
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

echo ">> Mounting an emptyDir volume 'cache' at /opt/app-cache on deployment/rca-s15-cache"
oc set volume deployment/rca-s15-cache --add --name=cache --type=emptyDir --mount-path=/opt/app-cache
oc rollout status deployment/rca-s15-cache --timeout=120s
