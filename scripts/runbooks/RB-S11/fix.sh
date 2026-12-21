#!/usr/bin/env bash
# RB-S11 fix: create a docker-registry pull secret, link it to the ServiceAccount, recreate the pod.
# Needs: RB_S11_SERVER (e.g. quay.io), RB_S11_USER (a robot account with READ on the repo), RB_S11_PASS.
# The password is read from the environment and never printed.
# Works only in the CURRENT project. Only project-level rights are used.
set -euo pipefail

PROJECT=$(oc project -q)
case "$PROJECT" in
  default | openshift-* | kube-*)
    echo "Refusing to run in project '$PROJECT'. Switch to your own project." >&2
    exit 1
    ;;
esac
echo "Project: $PROJECT"

: "${RB_S11_SERVER:?Set RB_S11_SERVER, e.g. quay.io}"
: "${RB_S11_USER:?Set RB_S11_USER (robot account name)}"
: "${RB_S11_PASS:?Set RB_S11_PASS (robot token)}"

echo ">> Creating pull secret rca-s11-pull for $RB_S11_SERVER (credentials not printed)"
oc create secret docker-registry rca-s11-pull \
  --docker-server="$RB_S11_SERVER" \
  --docker-username="$RB_S11_USER" \
  --docker-password="$RB_S11_PASS" \
  --dry-run=client -o yaml | oc apply -f -

echo ">> Linking it to ServiceAccount 'default' for pulls"
oc secrets link default rca-s11-pull --for=pull

echo ">> Recreating the pod (a running pod keeps the pull secrets it was admitted with)"
oc rollout restart deployment/rca-s11-app
oc rollout status deployment/rca-s11-app --timeout=180s
