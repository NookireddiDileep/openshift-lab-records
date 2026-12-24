# Story-07 — Deploy nginx with the latest Helm chart, 2 replicas, resources and an Ingress

**Ticket:** KAN-10 · **Chart:** `openshift-helm-charts/redhat-nginx-template` **0.0.2** (latest) with local edits · **nginx:** 1.24 (latest on the cluster) · **Project:** `story07-helm`

Follows [Story-06](../story-06-helm-nginx-pinned/README.md), which pinned the older chart 0.0.1 and explains the S2I builder namespace issue.

## 1. Problem statement

1. Create an nginx application through Helm with the latest version.
2. Run 2 replicas.
3. Set resources: `requests.cpu=20m`, `requests.memory=80Mi`, `limits.cpu=100m`, `limits.memory=200Mi`.
4. Make the application reachable through an **Ingress**.

## 2. Detailed description of the problem

Helm can only change what a chart's templates expose as **values**. A value the templates never read is silently ignored: `--set replicas=2` installs without error and still runs 1 pod.

So the first job is to check whether the latest chart can meet all four requirements, before installing anything.

| Requirement | What chart 0.0.2 offers | Gap |
| --- | --- | --- |
| Latest version | 0.0.2 is the newest `redhat-nginx-template` (`redhat-nginx-imagestreams` only creates image streams) | none |
| 2 replicas | `replicas: 1` hard-coded in `deployment.yaml` | no value |
| Resources | only `memory_limit` → `limits.memory` | no CPU, no requests |
| Ingress | creates a **Route**, no Ingress | no template |

Options considered:

- **Patch with `oc` after install.** Rejected: Helm's record no longer matches the cluster, and the next `helm upgrade` undoes the change.
- **`helm create` a new chart.** Possible, but it would no longer be the latest version of the existing nginx chart.
- **Pull the latest chart, add the missing values and an Ingress template, install from the local copy.** Chosen: still chart 0.0.2, and every setting stays managed by Helm.

On OpenShift, an Ingress does not reach the router directly:

```text
Ingress nginx-example ──(ingress-to-route controller, openshift-route-controller-manager)──► Route nginx-example-<random>
                                                                                              │ owned by the Ingress
HAProxy router (default IngressController) reads Routes ◄─────────────────────────────────────┘
        │
        ▼
Service nginx-example :8080 ──► 2 pods
```

## 3. Lab setup with all commands

```bash
oc new-project story07-helm
helm repo update
helm search repo nginx -l
helm show values openshift-helm-charts/redhat-nginx-template                 # latest = 0.0.2
helm template web openshift-helm-charts/redhat-nginx-template \
  | grep -n -i -E 'kind:|replicas|resources|cpu|memory|ingress'              # replicas: 1, memory only, Route only

# pull the latest chart locally
mkdir -p ~/story07 && cd ~/story07
helm pull openshift-helm-charts/redhat-nginx-template --version 0.0.2 --untar
cd redhat-nginx-template

# edit 1 + 2: replicas and resources from values
cp templates/deployment.yaml /tmp/deployment.yaml.orig
sed -i 's/^  replicas: 1$/  replicas: {{ .Values.replicas | default 1 }}/' templates/deployment.yaml
sed -i '59,60c\          {{- toYaml .Values.resources | nindent 10 }}' templates/deployment.yaml
diff /tmp/deployment.yaml.orig templates/deployment.yaml

# edit 3: Ingress template
cat > templates/ingress.yaml <<'YAML'
{{- if .Values.ingress.enabled }}
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: {{ .Values.name }}
  labels:
    app: {{ .Values.name }}
spec:
  rules:
  - host: {{ .Values.ingress.host }}
    http:
      paths:
      - path: /
        pathType: Prefix
        backend:
          service:
            name: {{ .Values.name }}
            port:
              number: 8080
{{- end }}
YAML

# edit 4: safe defaults, so an install without a values file still renders
cat >> values.yaml <<'YAML'
replicas: 1
resources:
  limits:
    memory: 512Mi
ingress:
  enabled: false
  host: ""
YAML

# Story-07 values
cd ~/story07
cat > story07-values.yaml <<'YAML'
nginx_version: 1.24-ubi9
replicas: 2
resources:
  requests:
    cpu: 20m
    memory: 80Mi
  limits:
    cpu: 100m
    memory: 200Mi
ingress:
  enabled: true
  host: story07-nginx.apps.<cluster-domain>
YAML

# check, fix the builder tag, install
helm lint ./redhat-nginx-template -f story07-values.yaml
helm template web ./redhat-nginx-template -f story07-values.yaml | grep -n -A9 -E 'replicas:|resources:|kind: Ingress'
oc tag openshift/nginx:1.24-ubi9 story07-helm/nginx:1.24-ubi9
helm install web ./redhat-nginx-template -f story07-values.yaml -n story07-helm --dry-run=server
helm install web ./redhat-nginx-template -f story07-values.yaml -n story07-helm

# verify
oc wait --for=condition=Complete build/nginx-example-1 --timeout=300s
oc get deploy nginx-example ; oc get pods -l name=nginx-example -o wide
oc get deploy nginx-example -o jsonpath='{.spec.template.spec.containers[0].resources}{"\n"}'
oc get ingress ; oc get route
oc get route <generated-route> -o jsonpath='{.metadata.ownerReferences[0].kind}/{.metadata.ownerReferences[0].name}{"\n"}'
curl -s -o /dev/null -w '%{http_code}\n' http://story07-nginx.apps.<cluster-domain>
oc rsh deploy/nginx-example nginx -v
helm list ; helm get values web
```

## 4. My lab execution summary

1. Inspected the latest chart before installing: hard-coded 1 replica, memory limit only, a Route but no Ingress.
2. Pulled chart 0.0.2 locally and made three template changes: `replicas` from values, the whole `resources` block from values, a new `ingress.yaml`. Added defaults to `values.yaml`.
3. Wrote `story07-values.yaml` with the four requirements and the newest nginx tag on the cluster, `1.24-ubi9`. The chart's default `1.24-ubi8` does not exist here.
4. `helm lint` passed; `helm template` showed `replicas: 2`, the correct resources and the Ingress.
5. Created the local builder tag with `oc tag` **before** installing (the chart's BuildConfig still has no builder namespace, see Story-06), so build #1 started immediately and completed in 18 s.
6. Installed release `web`; the Deployment reached 2/2, the Ingress got the router address, and `curl` returned 200.

## 5. Observations

- `toYaml` writes keys in alphabetical order, so `limits` appears before `requests`. Kubernetes doesn't care about the order.
- The two pods landed on different nodes (`worker-1` and `master-0`); in this 2-node cluster the master also runs app pods.
- `oc get route` showed **two** routes:
  - `nginx-example`: from the chart, default host `nginx-example-story07-helm.apps…`
  - `nginx-example-znphn`: with the Ingress host, path `/`, port `web`, created by OpenShift
- `ownerReferences` of the generated route: `Ingress/nginx-example`. Deleting the Ingress deletes the route; editing the generated route directly is reverted by the controller.
- The Ingress has `CLASS <none>`. OpenShift still converts it, because Ingresses with no class (or class `openshift-default`) are handled by the default IngressController.
- `oc get builds -w` blocks until its timeout, so the commands after it in a paste waited. `oc wait --for=condition=Complete` returns as soon as the build finishes.
- `helm list` reports chart `0.0.2` even though the templates were edited locally.

## 6. Lab results

```text
helm list:   web  story07-helm  rev 1  deployed  redhat-nginx-template-0.0.2  0.0.2
build:       nginx-example-1  Git@111351e  Complete  18s
deploy:      nginx-example  2/2   (pods on worker-1 and master-0)
resources:   {"limits":{"cpu":"100m","memory":"200Mi"},"requests":{"cpu":"20m","memory":"80Mi"}}
ingress:     nginx-example  host story07-nginx.apps.<cluster-domain>  address router-default.apps.<cluster-domain>
route:       nginx-example-znphn  owner Ingress/nginx-example
nginx -v:    nginx/1.24.0
curl:        200
```

## 7. Detailed solution explanation (RCA)

**Why the chart could not be used as-is:** the latest chart fixes replicas at 1, exposes only a memory limit, and publishes the app with a Route. Helm values cannot change parts of a template that don't read a value, so the requirements could only be met by changing the templates.

**Fix:** keep the latest chart (0.0.2) but extend it:

- `replicas: {{ .Values.replicas | default 1 }}`
- `resources:` filled from `{{ toYaml .Values.resources | nindent 10 }}`, so any requests or limits can be set from values
- a conditional `templates/ingress.yaml` pointing at Service `nginx-example` port 8080
- defaults in `values.yaml`, so the chart still installs without a values file

All four settings live in one values file, and `helm get values web` shows exactly what was asked for.

**Carried-over issue:** the BuildConfig's builder ImageStreamTag has no namespace, so a local tag was created with `oc tag` first (RCA in Story-06).

**Caveat:** the installed chart is 0.0.2 *plus local edits* but still reports version 0.0.2. In a team setting, mark the fork by bumping the version (for example `0.0.2-local.1`) and keeping the chart in Git, or contribute the values upstream.

## 8. Learnings

- Check a chart before installing it: `helm show values` and `helm template … | grep` reveal what can and can't be configured.
- Helm ignores values that no template reads; an install can succeed without doing what you asked.
- `toYaml … | nindent N` is the standard way to pass a whole block (resources, nodeSelector, tolerations) from values into a template.
- Never fix a Helm-managed object with `oc edit`; change the chart or values and `helm upgrade`.
- On OpenShift an Ingress is turned into a Route by the ingress-to-route controller; the router serves Routes. The generated Route is owned by the Ingress, so change the Ingress, not the Route.
- `oc wait --for=condition=…` is better than `-w` in scripts and in the exam.
- A locally modified chart should get its own version, or `helm list` hides that it differs from upstream.
