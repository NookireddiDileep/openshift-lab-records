#!/usr/bin/env bash
# RB-S45: read-only checks that the image's own files AND the custom file are both present.
# Works only in the CURRENT project.
set -euo pipefail

PROJECT=$(oc project -q)
case "$PROJECT" in
  default | openshift-* | kube-*)
    echo "Refusing to run in project '$PROJECT'. Switch to your own project: oc new-project <name>" >&2
    exit 1
    ;;
esac
echo "Project: $PROJECT"

echo "== Pod status"
oc get pods -l app=rca-s45-web
echo "== Mounts of the container (look for the directory vs the single file)"
oc get deployment rca-s45-web -o jsonpath='{.spec.template.spec.containers[0].volumeMounts}{"\n"}'
echo "== Image's own files still present in conf.d"
oc exec deployment/rca-s45-web -- ls -l /etc/httpd/conf.d
echo "== Custom file content"
oc exec deployment/rca-s45-web -- cat /etc/httpd/conf.d/99-custom.conf
echo "== Image's module files still present in conf.modules.d"
oc exec deployment/rca-s45-web -- ls /etc/httpd/conf.modules.d
