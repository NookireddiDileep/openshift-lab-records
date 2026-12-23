#!/usr/bin/env bash
# RB-S29: deploy a small Python web server that binds to 127.0.0.1 (loopback) instead of 0.0.0.0,
# behind a correct Service and a Route. curl localhost inside the pod works; the Service and Route do not.
# usage: ./break.sh
# Works only in the CURRENT project. Objects are all named rca-s29-*.
set -euo pipefail

PROJECT=$(oc project -q)
case "$PROJECT" in
  default | openshift-* | kube-*)
    echo "Refusing to run in project '$PROJECT'. Switch to your own project: oc new-project <name>" >&2
    exit 1
    ;;
esac
echo "Project: $PROJECT"

echo ">> Creating Deployment rca-s29-web (listens on 8080, but only on BIND_ADDR=127.0.0.1)"
oc apply -f - <<'YAML'
apiVersion: apps/v1
kind: Deployment
metadata:
  name: rca-s29-web
spec:
  replicas: 2
  selector:
    matchLabels:
      app: rca-s29-web
  template:
    metadata:
      labels:
        app: rca-s29-web
    spec:
      containers:
        - name: web
          image: registry.access.redhat.com/ubi9/python-311:latest
          command: ["/bin/sh", "-c"]
          args:
            - exec python3 -m http.server 8080 --bind "${BIND_ADDR:-127.0.0.1}"
          env:
            - name: BIND_ADDR
              value: "127.0.0.1"
          ports:
            - name: http-web
              containerPort: 8080
---
apiVersion: v1
kind: Service
metadata:
  name: rca-s29-web
spec:
  selector:
    app: rca-s29-web
  ports:
    - name: http
      port: 8080
      targetPort: http-web
YAML

oc rollout status deployment/rca-s29-web --timeout=180s
oc get route rca-s29-web >/dev/null 2>&1 || oc expose service/rca-s29-web
echo ">> Done. The Service and Route are correct; the app only listens on loopback."
echo "   Try: curl -s -o /dev/null -w '%{http_code}' http://\$(oc get route rca-s29-web -o jsonpath='{.spec.host}')/   (expect 503)"
