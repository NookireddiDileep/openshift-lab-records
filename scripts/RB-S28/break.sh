#!/usr/bin/env bash
# RB-S28: deploy an httpd app (listens on 8080) behind a Service whose targetPort is wrong (8081),
# plus a Route. Pods are Running and Endpoints exist, but the Route returns 503.
# usage: ./break.sh
# Works only in the CURRENT project. Objects are all named rca-s28-*.
set -euo pipefail

PROJECT=$(oc project -q)
case "$PROJECT" in
  default | openshift-* | kube-*)
    echo "Refusing to run in project '$PROJECT'. Switch to your own project: oc new-project <name>" >&2
    exit 1
    ;;
esac
echo "Project: $PROJECT"

echo ">> Creating Deployment rca-s28-web (container listens on 8080)"
oc apply -f - <<'YAML'
apiVersion: apps/v1
kind: Deployment
metadata:
  name: rca-s28-web
spec:
  replicas: 2
  selector:
    matchLabels:
      app: rca-s28-web
  template:
    metadata:
      labels:
        app: rca-s28-web
    spec:
      containers:
        - name: web
          image: registry.access.redhat.com/ubi9/httpd-24:latest
          ports:
            - containerPort: 8080
---
apiVersion: v1
kind: Service
metadata:
  name: rca-s28-web
spec:
  selector:
    app: rca-s28-web
  ports:
    - name: http
      port: 8080
      targetPort: 8081
YAML

echo ">> The mistake: Service targetPort is 8081 but the container listens on 8080"
oc rollout status deployment/rca-s28-web --timeout=180s
oc get route rca-s28-web >/dev/null 2>&1 || oc expose service/rca-s28-web
echo ">> Done. Try: curl -sk -o /dev/null -w '%{http_code}\n' http://\$(oc get route rca-s28-web -o jsonpath='{.spec.host}')/"
echo "   Expect 503 although the pods are Running and 'oc get endpoints rca-s28-web' lists addresses."
