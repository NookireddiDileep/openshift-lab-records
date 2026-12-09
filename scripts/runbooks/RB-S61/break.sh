#!/usr/bin/env bash
# RB-S61: deploy a small web app WITHOUT any CPU request and put a CPU-based HPA on it, so the HPA
# shows TARGETS <unknown>/60% and never scales. Nothing heavy runs; the app is idle.
# usage: ./break.sh
# Works only in the CURRENT project. Objects are named rca-s61-*.
set -euo pipefail

PROJECT=$(oc project -q)
case "$PROJECT" in
  default | openshift-* | kube-*)
    echo "Refusing to run in project '$PROJECT'. Switch to your own project: oc new-project <name>" >&2
    exit 1
    ;;
esac
echo "Project: $PROJECT"

echo ">> Creating Deployment rca-s61-web (2 replicas, NO resource requests) and its HPA (min 2, max 5, 60% CPU)"
oc apply -f - <<'YAML'
apiVersion: apps/v1
kind: Deployment
metadata:
  name: rca-s61-web
spec:
  replicas: 2
  selector:
    matchLabels:
      app: rca-s61-web
  template:
    metadata:
      labels:
        app: rca-s61-web
    spec:
      containers:
        - name: web
          image: registry.access.redhat.com/ubi9/httpd-24:latest
          ports:
            - containerPort: 8080
          # The mistake: no resources.requests.cpu, so there is nothing to calculate a percentage from.
YAML
oc rollout status deployment/rca-s61-web --timeout=180s
oc apply -f - <<'YAML'
apiVersion: autoscaling/v2
kind: HorizontalPodAutoscaler
metadata:
  name: rca-s61-web
spec:
  scaleTargetRef:
    apiVersion: apps/v1
    kind: Deployment
    name: rca-s61-web
  minReplicas: 2
  maxReplicas: 5
  metrics:
    - type: Resource
      resource:
        name: cpu
        target:
          type: Utilization
          averageUtilization: 60
YAML
echo ">> Done. Wait about a minute, then: oc get hpa rca-s61-web ; oc describe hpa rca-s61-web"
