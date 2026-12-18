#!/usr/bin/env bash
# RB-P50: deploy a web app WITHOUT resource requests/limits into a project that has a compute ResourceQuota,
# so the quota admission check rejects every pod ("must specify limits.memory ...") and no pod ever exists.
# usage: ./break.sh
# Works only in the CURRENT project. Object is named rca-p50-web.
# Needs a ResourceQuota that tracks requests/limits to already exist in the project (creating one needs
# cluster-admin on most clusters; see the runbook, section 2). This script does not create it.
set -euo pipefail

PROJECT=$(oc project -q)
case "$PROJECT" in
  default | openshift-* | kube-*)
    echo "Refusing to run in project '$PROJECT'. Switch to your own project: oc new-project <name>" >&2
    exit 1
    ;;
esac
echo "Project: $PROJECT"

echo ">> Checking that a compute quota exists (requests/limits tracked)"
HARD=$(oc get resourcequota -o jsonpath='{range .items[*]}{.spec.hard}{"\n"}{end}')
if ! grep -Eq 'limits\.(cpu|memory)|requests\.(cpu|memory)' <<<"$HARD"; then
  echo "No ResourceQuota with requests.*/limits.* found in '$PROJECT'." >&2
  echo "Ask the cluster admin to create rca-p50-quota (manifest in runbooks/RB-P50, section 2), then re-run." >&2
  exit 1
fi

echo ">> Creating rca-p50-web with NO resources block (the mistake)"
oc apply -f - <<'YAML'
apiVersion: apps/v1
kind: Deployment
metadata:
  name: rca-p50-web
spec:
  replicas: 1
  selector:
    matchLabels:
      app: rca-p50-web
  template:
    metadata:
      labels:
        app: rca-p50-web
    spec:
      containers:
        - name: web
          image: registry.access.redhat.com/ubi9/httpd-24:latest
          ports:
            - containerPort: 8080
YAML

echo ">> Done. Expected: Deployment 0/1, no pods, FailedCreate on the ReplicaSet:"
echo "   oc get deploy,rs,pods -l app=rca-p50-web"
echo "   oc describe rs -l app=rca-p50-web | grep -A4 Events"
