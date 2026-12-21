#!/usr/bin/env bash
# RB-S11: deploy an app whose image is in a PRIVATE registry repository, with NO pull secret.
# Needs: RB_S11_IMAGE = full reference of a private image I own, e.g. quay.io/<my-user>/rca-s11-app:1.0
#        (any small image that contains 'sleep', for example a copy of ubi-minimal, pushed to a private repo).
# Works only in the CURRENT project. Objects are named rca-s11-*.
set -euo pipefail

PROJECT=$(oc project -q)
case "$PROJECT" in
  default | openshift-* | kube-*)
    echo "Refusing to run in project '$PROJECT'. Switch to your own project: oc new-project <name>" >&2
    exit 1
    ;;
esac
echo "Project: $PROJECT"

: "${RB_S11_IMAGE:?Set RB_S11_IMAGE to the private image reference, e.g. quay.io/<my-user>/rca-s11-app:1.0}"

echo ">> Creating Deployment rca-s11-app with image $RB_S11_IMAGE (no imagePullSecrets anywhere)"
oc apply -f - <<YAML
apiVersion: apps/v1
kind: Deployment
metadata:
  name: rca-s11-app
spec:
  replicas: 1
  selector:
    matchLabels:
      app: rca-s11-app
  template:
    metadata:
      labels:
        app: rca-s11-app
    spec:
      containers:
        - name: app
          image: ${RB_S11_IMAGE}
          command: ["sleep", "infinity"]
YAML

echo ">> Done. Wait ~30 s, then look at the symptom:"
echo "   oc get pods"
echo "   oc describe pod -l app=rca-s11-app | tail -n 12"
