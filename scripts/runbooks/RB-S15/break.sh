#!/usr/bin/env bash
# RB-S15: deploy an app that writes its cache under a root-owned directory (/opt), so it fails
# under the random UID that restricted-v2 assigns.
# usage: ./break.sh
# Works only in the CURRENT project. Objects are all named rca-s15-*.
set -euo pipefail

PROJECT=$(oc project -q)
case "$PROJECT" in
  default | openshift-* | kube-*)
    echo "Refusing to run in project '$PROJECT'. Switch to your own project: oc new-project <name>" >&2
    exit 1
    ;;
esac
echo "Project: $PROJECT"

echo ">> Creating Deployment rca-s15-cache: the container tries to create /opt/app-cache at start."
echo "   /opt is root:root 0755 in the image, and the pod runs with a random UID (group 0), so the write is denied."
oc apply -f - <<'YAML'
apiVersion: apps/v1
kind: Deployment
metadata:
  name: rca-s15-cache
spec:
  replicas: 1
  selector:
    matchLabels:
      app: rca-s15-cache
  template:
    metadata:
      labels:
        app: rca-s15-cache
    spec:
      containers:
        - name: app
          image: registry.access.redhat.com/ubi9/ubi-minimal:latest
          command:
            - /bin/sh
            - -c
            - |
              echo "starting as uid=$(id -u) gid=$(id -g) groups=$(id -G)"
              mkdir -p /opt/app-cache
              echo warm > /opt/app-cache/cache.dat
              echo "cache written"
              exec sleep 3600
YAML

echo ">> Done. Watch with:  oc get pods -l app=rca-s15-cache -w   then   oc logs deploy/rca-s15-cache --previous"
