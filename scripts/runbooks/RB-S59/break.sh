#!/usr/bin/env bash
# RB-S59: deploy a small web app whose CPU *request* (100 cores) is larger than any node can offer,
# so the scheduler leaves the pod Pending with "Insufficient cpu". Nothing is actually consumed.
# usage: ./break.sh
# Works only in the CURRENT project. Object is named rca-s59-web.
set -euo pipefail

PROJECT=$(oc project -q)
case "$PROJECT" in
  default | openshift-* | kube-*)
    echo "Refusing to run in project '$PROJECT'. Switch to your own project: oc new-project <name>" >&2
    exit 1
    ;;
esac
echo "Project: $PROJECT"

echo ">> Creating rca-s59-web with a CPU request of 100 cores (the mistake; real use is a few millicores)"
oc apply -f - <<'YAML'
apiVersion: apps/v1
kind: Deployment
metadata:
  name: rca-s59-web
spec:
  replicas: 1
  selector:
    matchLabels:
      app: rca-s59-web
  template:
    metadata:
      labels:
        app: rca-s59-web
    spec:
      containers:
        - name: web
          image: registry.access.redhat.com/ubi9/httpd-24:latest
          resources:
            requests:
              cpu: "100"
              memory: 128Mi
            limits:
              cpu: "100"
              memory: 256Mi
YAML

echo ">> Done. The pod stays Pending:"
echo "   oc get pods -l app=rca-s59-web"
echo "   oc describe pod -l app=rca-s59-web | grep -A4 Events"
