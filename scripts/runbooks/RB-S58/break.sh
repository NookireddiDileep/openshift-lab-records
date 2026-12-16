#!/usr/bin/env bash
# RB-S58: deploy a healthy web app whose READINESS probe points at a path that does not exist (/healthz),
# plus a Service and a Route. Result: pod Running but 0/1 Ready, no endpoints, Route gives 503.
# usage: ./break.sh
# Works only in the CURRENT project. Objects are all named rca-s58-*.
set -euo pipefail

PROJECT=$(oc project -q)
case "$PROJECT" in
  default | openshift-* | kube-*)
    echo "Refusing to run in project '$PROJECT'. Switch to your own project: oc new-project <name>" >&2
    exit 1
    ;;
esac
echo "Project: $PROJECT"

echo ">> Creating Deployment rca-s58-web (httpd serves / fine; readiness probe asks for /healthz -> 404)"
oc apply -f - <<'YAML'
apiVersion: apps/v1
kind: Deployment
metadata:
  name: rca-s58-web
spec:
  replicas: 2
  selector:
    matchLabels:
      app: rca-s58-web
  template:
    metadata:
      labels:
        app: rca-s58-web
    spec:
      containers:
        - name: web
          image: registry.access.redhat.com/ubi9/httpd-24:latest
          args: ["/bin/sh", "-c", "echo 'rca-s58 ok' > /var/www/html/index.html; exec /usr/bin/run-httpd"]
          ports:
            - containerPort: 8080
          readinessProbe:
            httpGet:
              path: /healthz
              port: 8080
            periodSeconds: 5
            failureThreshold: 3
YAML

echo ">> Creating Service and Route"
oc apply -f - <<'YAML'
apiVersion: v1
kind: Service
metadata:
  name: rca-s58-web
spec:
  selector:
    app: rca-s58-web
  ports:
    - port: 8080
      targetPort: 8080
YAML
oc get route rca-s58-web >/dev/null 2>&1 || oc expose service/rca-s58-web

echo ">> Done. Watch:  oc get pods -l app=rca-s58-web -w   and   oc get endpoints rca-s58-web"
