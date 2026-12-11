#!/usr/bin/env bash
# RB-S60: deploy an app whose pod template has a nodeSelector that no node satisfies.
# The pod stays Pending with FailedScheduling ("didn't match Pod's node affinity/selector").
# usage: ./break.sh
# Works only in the CURRENT project. Objects are all named rca-s60-*. No node is labelled or tainted.
set -euo pipefail

PROJECT=$(oc project -q)
case "$PROJECT" in
  default | openshift-* | kube-*)
    echo "Refusing to run in project '$PROJECT'. Switch to your own project: oc new-project <name>" >&2
    exit 1
    ;;
esac
echo "Project: $PROJECT"

echo ">> Creating Deployment rca-s60-web with nodeSelector disktype=nvme-rca (no node has this label)"
oc apply -f - <<'YAML'
apiVersion: apps/v1
kind: Deployment
metadata:
  name: rca-s60-web
spec:
  replicas: 2
  selector:
    matchLabels:
      app: rca-s60-web
  template:
    metadata:
      labels:
        app: rca-s60-web
    spec:
      nodeSelector:
        disktype: nvme-rca
      containers:
        - name: web
          image: registry.access.redhat.com/ubi9/httpd-24:latest
          ports:
            - containerPort: 8080
          resources:
            requests:
              cpu: 50m
              memory: 64Mi
YAML

echo ">> Done. Try: oc get pods -l app=rca-s60-web   (Pending)"
echo "   and: oc describe pod -l app=rca-s60-web | grep -A3 Events"
