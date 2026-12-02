#!/usr/bin/env bash
# RB-S53: expand the PVC to 2Gi (needs a StorageClass with allowVolumeExpansion=true) and remove the
# runaway file once the pod can be reached. No cluster-admin actions.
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

SC=$(oc get pvc rca-s53-data -o jsonpath='{.spec.storageClassName}')
EXPAND=$(oc get storageclass "$SC" -o jsonpath='{.allowVolumeExpansion}' 2>/dev/null || true)
echo ">> StorageClass '$SC' allowVolumeExpansion=${EXPAND:-<unset>}"
if [ "$EXPAND" != "true" ]; then
  echo "This StorageClass does not allow expansion. Options: ask an admin to enable it, or create a bigger PVC," >&2
  echo "copy the data over and switch the Deployment to it. See runbook section 6." >&2
  exit 1
fi

echo ">> Backing up the PVC to rca-s53-pvc-backup.yaml"
oc get pvc rca-s53-data -o yaml > rca-s53-pvc-backup.yaml

echo ">> Requesting 2Gi (volumes can grow, never shrink)"
oc patch pvc rca-s53-data --type=merge -p '{"spec":{"resources":{"requests":{"storage":"2Gi"}}}}'

echo ">> Waiting for the new capacity to show in status (up to ~2 min)"
for _ in $(seq 1 24); do
  CAP=$(oc get pvc rca-s53-data -o jsonpath='{.status.capacity.storage}')
  [ "$CAP" = "2Gi" ] && break
  sleep 5
done
oc get pvc rca-s53-data
oc get pvc rca-s53-data -o jsonpath='{range .status.conditions[*]}{.type}={.status} {.message}{"\n"}{end}'

echo ">> Removing the runaway file (best effort; the pod may be between restarts)"
oc exec deploy/rca-s53-writer -- rm -f /data/rca-s53-fill.bin || echo "   could not exec now; retry in a few seconds"
echo ">> Done. Run ./verify.sh"
