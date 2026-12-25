#!/usr/bin/env bash
# RB-S45: mount ONLY the one file (subPath) into /etc/httpd/conf.d instead of replacing a whole directory.
# Works only in the CURRENT project; touches only rca-s45-* objects. No cluster-admin rights needed.
set -euo pipefail

PROJECT=$(oc project -q)
case "$PROJECT" in
  default | openshift-* | kube-*)
    echo "Refusing to run in project '$PROJECT'. Switch to your own project: oc new-project <name>" >&2
    exit 1
    ;;
esac
echo "Project: $PROJECT"

echo ">> Replacing the volume mount: single file via subPath, so the image's own files stay visible"
oc patch deployment rca-s45-web --type=json -p '[
  {"op":"replace","path":"/spec/template/spec/containers/0/volumeMounts","value":[
    {"name":"extra","mountPath":"/etc/httpd/conf.d/99-custom.conf","subPath":"99-custom.conf"}
  ]}
]'
oc rollout status deployment/rca-s45-web --timeout=180s
