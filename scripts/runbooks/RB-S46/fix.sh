#!/usr/bin/env bash
# RB-S46: recreate the PVC without the wrong StorageClass (so the cluster default is used).
# storageClassName of an existing PVC is immutable, so the claim must be deleted and recreated; this is
# safe here only because the claim is Pending and holds no data. No cluster-admin actions.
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

DEFAULT_SC=$(oc get storageclass -o jsonpath='{range .items[?(@.metadata.annotations.storageclass\.kubernetes\.io/is-default-class=="true")]}{.metadata.name}{"\n"}{end}' | head -n 1)
if [ -z "$DEFAULT_SC" ]; then
  echo "This cluster has no default StorageClass. Name an existing one in the PVC instead (oc get sc)." >&2
  exit 1
fi
echo ">> Default StorageClass: $DEFAULT_SC"

PHASE=$(oc get pvc rca-s46-data -o jsonpath='{.status.phase}')
if [ "$PHASE" != "Pending" ]; then
  echo "PVC is '$PHASE', not Pending. Refusing to delete a claim that may hold data." >&2
  exit 1
fi

echo ">> Backing up the PVC and scaling the app to 0"
oc get pvc rca-s46-data -o yaml > rca-s46-pvc-backup.yaml
oc scale deployment/rca-s46-app --replicas=0
oc delete pvc rca-s46-data --wait=true

echo ">> Recreating the PVC with no storageClassName (default class is applied at creation)"
oc apply -f - <<'YAML'
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: rca-s46-data
spec:
  accessModes:
    - ReadWriteOnce
  resources:
    requests:
      storage: 1Gi
YAML
oc scale deployment/rca-s46-app --replicas=1
oc rollout status deployment/rca-s46-app --timeout=180s
