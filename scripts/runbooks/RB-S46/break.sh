#!/usr/bin/env bash
# RB-S46: a PVC asks for a StorageClass that does not exist (typo), so it stays Pending and the pod that
# mounts it never starts.
# usage: ./break.sh
# Works only in the CURRENT project. Objects are all named rca-s46-*. No cluster-admin actions.
set -euo pipefail

PROJECT=$(oc project -q)
case "$PROJECT" in
  default | openshift-* | kube-*)
    echo "Refusing to run in project '$PROJECT'. Switch to your own project: oc new-project <name>" >&2
    exit 1
    ;;
esac
echo "Project: $PROJECT"

echo ">> Creating PVC rca-s46-data with storageClassName 'rca-s46-fast-ssd' (does not exist) and Deployment rca-s46-app"
oc apply -f - <<'YAML'
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: rca-s46-data
spec:
  accessModes:
    - ReadWriteOnce
  storageClassName: rca-s46-fast-ssd
  resources:
    requests:
      storage: 1Gi
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: rca-s46-app
spec:
  replicas: 1
  strategy:
    type: Recreate
  selector:
    matchLabels:
      app: rca-s46-app
  template:
    metadata:
      labels:
        app: rca-s46-app
    spec:
      containers:
        - name: app
          image: registry.access.redhat.com/ubi9/ubi-minimal:latest
          command: ["/bin/sh", "-c", "while true; do date -u +%FT%TZ >> /data/heartbeat.log; sleep 5; done"]
          volumeMounts:
            - name: data
              mountPath: /data
      volumes:
        - name: data
          persistentVolumeClaim:
            claimName: rca-s46-data
YAML

echo ">> Done. The PVC stays Pending and the pod stays Pending (not ContainerCreating)."
echo "   Try: oc get pvc,pods ; oc describe pvc rca-s46-data ; oc get events --sort-by=.lastTimestamp"
