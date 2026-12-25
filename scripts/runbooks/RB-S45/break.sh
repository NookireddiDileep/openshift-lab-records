#!/usr/bin/env bash
# RB-S45: mount a ConfigMap over a whole directory (/etc/httpd/conf.modules.d) so the image's own
# files in that directory are hidden and the new pod fails. Works only in the CURRENT project;
# all objects are named rca-s45-*. Needs no cluster-admin rights.
set -euo pipefail

PROJECT=$(oc project -q)
case "$PROJECT" in
  default | openshift-* | kube-*)
    echo "Refusing to run in project '$PROJECT'. Switch to your own project: oc new-project <name>" >&2
    exit 1
    ;;
esac
echo "Project: $PROJECT"

if ! oc get configmap rca-s45-config >/dev/null 2>&1; then
  echo ">> Creating ConfigMap rca-s45-config (one extra Apache snippet, 99-custom.conf)"
  oc create configmap rca-s45-config --from-literal=99-custom.conf='ServerSignature Off'
fi

echo ">> Creating Deployment rca-s45-web: the ConfigMap is mounted over the WHOLE directory /etc/httpd/conf.modules.d"
oc apply -f - <<'YAML'
apiVersion: apps/v1
kind: Deployment
metadata:
  name: rca-s45-web
spec:
  replicas: 1
  selector:
    matchLabels:
      app: rca-s45-web
  template:
    metadata:
      labels:
        app: rca-s45-web
    spec:
      containers:
        - name: web
          image: registry.access.redhat.com/ubi9/httpd-24:latest
          ports:
            - containerPort: 8080
          volumeMounts:
            - name: extra
              mountPath: /etc/httpd/conf.modules.d
      volumes:
        - name: extra
          configMap:
            name: rca-s45-config
YAML

echo ">> Done. Watch it fail (the old state, if any, keeps serving during a rolling update):"
echo "   oc get pods -l app=rca-s45-web -w"
echo "   oc logs deployment/rca-s45-web --previous"
