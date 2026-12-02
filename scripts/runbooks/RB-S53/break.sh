#!/usr/bin/env bash
# RB-S53: a small PVC (1Gi) is mounted by a writer app; a runaway file fills it, so writes fail with
# "No space left on device" and the app exits (CrashLoopBackOff).
# usage: ./break.sh
# Works only in the CURRENT project. Objects are all named rca-s53-*. Needs a default StorageClass.
set -euo pipefail

PROJECT=$(oc project -q)
case "$PROJECT" in
  default | openshift-* | kube-*)
    echo "Refusing to run in project '$PROJECT'. Switch to your own project: oc new-project <name>" >&2
    exit 1
    ;;
esac
echo "Project: $PROJECT"

echo ">> Creating PVC rca-s53-data (1Gi, default StorageClass) and Deployment rca-s53-writer"
oc apply -f - <<'YAML'
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: rca-s53-data
spec:
  accessModes:
    - ReadWriteOnce
  resources:
    requests:
      storage: 1Gi
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: rca-s53-writer
spec:
  replicas: 1
  strategy:
    type: Recreate
  selector:
    matchLabels:
      app: rca-s53-writer
  template:
    metadata:
      labels:
        app: rca-s53-writer
    spec:
      containers:
        - name: writer
          image: registry.access.redhat.com/ubi9/ubi-minimal:latest
          command: ["/bin/sh", "-c"]
          args:
            - |
              while true; do
                echo "$(date -u +%FT%TZ) event processed" >> /data/app.log || { echo "FATAL: cannot write /data/app.log" >&2; exit 1; }
                sleep 2
              done
          volumeMounts:
            - name: data
              mountPath: /data
      volumes:
        - name: data
          persistentVolumeClaim:
            claimName: rca-s53-data
YAML

oc rollout status deployment/rca-s53-writer --timeout=180s

echo ">> The mistake: a runaway file (think: debug logging that is never rotated) fills the whole volume"
# dd is expected to stop with "No space left on device", so its exit status is ignored.
oc exec deploy/rca-s53-writer -- sh -c 'dd if=/dev/zero of=/data/rca-s53-fill.bin bs=1M count=2048 2>&1 | tail -n 2' || true
oc exec deploy/rca-s53-writer -- df -h /data || true
echo ">> Done. Within a few seconds the app cannot append to app.log and the pod goes into CrashLoopBackOff."
echo "   Try: oc get pods -l app=rca-s53-writer ; oc logs deploy/rca-s53-writer --previous"
