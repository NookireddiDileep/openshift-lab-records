# AL-101: Same app three ways (YAML, Kustomize, Helm)

| Level | Area | Tier | OpenShift version | Exam link | Time box | Status |
|---|---|---|---|---|---|---|
| L1 | App delivery | T1 | _fill in: `oc get clusterversion`_ | EX280: declarative resource management, deploy applications | ~4 h total; each break-fix under 15 min | ⚪ |

> **Ticket:** "We need the same web app in dev and prod. Dev runs 1 replica, prod runs 3, and prod must be pinned to a tested image. We also need a safe way to roll back."

## 1. Problem statement
Deliver one application to two environments with different settings, in a repeatable way, and be able to roll back a bad release.

## 2. Detailed description of the problem
Teams copy and edit YAML by hand for each environment. The copies drift, nobody knows which settings run where, and a bad change can't be undone quickly. The platform team must pick a standard way to package and deliver apps.

This lab builds the same app three ways (plain YAML, Kustomize overlays, a Helm chart), breaks each one on purpose, and ends with a recommendation.

## 3. Lab setup with all commands

### 3.0 Prepare
```bash
oc whoami && oc get clusterversion
helm version          # Helm 3 and Helm 4 differ in some flags (see section 7 hints)
mkdir -p ~/al-101 && cd ~/al-101
# Find a real, specific image tag to use for "prod" (also practice for AL-119)
skopeo list-tags docker://registry.access.redhat.com/ubi9/httpd-24 | tail -n 15
# Note one specific tag here: PROD_TAG=<tag>
```

### 3.1 Way 1: plain YAML
```bash
oc new-project al-101-yaml
mkdir -p yaml && cd yaml
```
`deployment.yaml`
```yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: web
  labels:
    app: web
spec:
  replicas: 1
  selector:
    matchLabels:
      app: web
  template:
    metadata:
      labels:
        app: web
    spec:
      containers:
      - name: httpd
        image: registry.access.redhat.com/ubi9/httpd-24:latest
        ports:
        - containerPort: 8080
        readinessProbe:
          httpGet:
            path: /
            port: 8080
        resources:
          requests:
            cpu: 50m
            memory: 64Mi
          limits:
            memory: 128Mi
```
`service.yaml`
```yaml
apiVersion: v1
kind: Service
metadata:
  name: web
spec:
  selector:
    app: web
  ports:
  - port: 8080
    targetPort: 8080
```
`route.yaml`
```yaml
apiVersion: route.openshift.io/v1
kind: Route
metadata:
  name: web
spec:
  to:
    kind: Service
    name: web
  port:
    targetPort: 8080
  tls:
    termination: edge
```
```bash
oc apply -f deployment.yaml -f service.yaml -f route.yaml
oc rollout status deployment/web
curl -sk https://$(oc get route web -o jsonpath='{.spec.host}') | head -n 5

# Change something and look at the diff before applying
sed -i 's/replicas: 1/replicas: 2/' deployment.yaml
oc diff -f deployment.yaml
oc apply -f deployment.yaml
oc rollout history deployment/web
cd ..
```

### 3.2 Way 2: Kustomize base and overlays
```bash
mkdir -p kustomize/base kustomize/overlays/dev kustomize/overlays/prod
cp yaml/deployment.yaml yaml/service.yaml yaml/route.yaml kustomize/base/
sed -i 's/replicas: 2/replicas: 1/' kustomize/base/deployment.yaml
```
`kustomize/base/kustomization.yaml`
```yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
resources:
- deployment.yaml
- service.yaml
- route.yaml
configMapGenerator:
- name: web-config
  literals:
  - ENVIRONMENT=base
```
`kustomize/overlays/dev/kustomization.yaml`
```yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
namespace: al-101-dev
resources:
- ../../base
configMapGenerator:
- name: web-config
  behavior: merge
  literals:
  - ENVIRONMENT=dev
```
`kustomize/overlays/prod/kustomization.yaml`
```yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
namespace: al-101-prod
resources:
- ../../base
replicas:
- name: web
  count: 3
images:
- name: registry.access.redhat.com/ubi9/httpd-24
  newTag: "<PROD_TAG>"     # the specific tag you noted in 3.0
configMapGenerator:
- name: web-config
  behavior: merge
  literals:
  - ENVIRONMENT=prod
```
```bash
oc new-project al-101-dev
oc new-project al-101-prod
oc kustomize kustomize/overlays/prod | less        # preview first
oc apply -k kustomize/overlays/dev
oc apply -k kustomize/overlays/prod
oc get deploy -n al-101-dev; oc get deploy -n al-101-prod
oc get deploy web -n al-101-prod -o jsonpath='{.spec.template.spec.containers[0].image}{"\n"}'
oc get cm -n al-101-prod      # note the hash suffix on web-config: why is it there?
```

### 3.3 Way 3: Helm chart
```bash
oc new-project al-101-helm
mkdir -p helm/web/templates
```
`helm/web/Chart.yaml`
```yaml
apiVersion: v2
name: web
version: 0.1.0
appVersion: "1.0"
```
`helm/web/values.yaml`
```yaml
replicaCount: 1
image:
  repository: registry.access.redhat.com/ubi9/httpd-24
  tag: latest
```
`helm/web/templates/deployment.yaml`
```yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: {{ .Release.Name }}
  labels:
    app: {{ .Release.Name }}
spec:
  replicas: {{ .Values.replicaCount }}
  selector:
    matchLabels:
      app: {{ .Release.Name }}
  template:
    metadata:
      labels:
        app: {{ .Release.Name }}
    spec:
      containers:
      - name: httpd
        image: "{{ .Values.image.repository }}:{{ .Values.image.tag }}"
        ports:
        - containerPort: 8080
        readinessProbe:
          httpGet:
            path: /
            port: 8080
```
`helm/web/templates/service.yaml`
```yaml
apiVersion: v1
kind: Service
metadata:
  name: {{ .Release.Name }}
spec:
  selector:
    app: {{ .Release.Name }}
  ports:
  - port: 8080
    targetPort: 8080
```
```bash
helm lint helm/web
helm template web helm/web | less                     # preview
helm install web helm/web -n al-101-helm
helm upgrade web helm/web -n al-101-helm --set replicaCount=3
helm history web -n al-101-helm
helm rollback web 1 -n al-101-helm
helm history web -n al-101-helm
```

### Break it (failures injected)
| # | What I broke | How | Symptom I expected |
|---|---|---|---|
| 1 | Kustomize resource path | In `kustomize/base/kustomization.yaml`, change `deployment.yaml` to `deploymnt.yaml`, then `oc apply -k kustomize/overlays/dev` | Kustomize error, nothing applied |
| 2 | Helm release with a bad value | `helm upgrade web helm/web -n al-101-helm --set image.tag=does-not-exist --wait --timeout 2m` | Pods in `ImagePullBackOff`, release marked failed |
| 3 | Service selector | In `al-101-yaml`: `oc patch svc web -p '{"spec":{"selector":{"app":"web-x"}}}'` | Route returns 503, Service has no endpoints |

For each one: start a timer, find the root cause from the cluster (not from memory), fix it, and write the RCA in section 7.

## 4. My lab execution summary
_Fill in after running: what I did, in order, and how long each part took._

## 5. Observations
_Fill in: the key outputs (sanitised) and what each one told me._

## 6. Lab results
_Fill in: final state of all four projects, and the verification commands with output._

## 7. Detailed solution explanation (RCA)
_Fill in one RCA block per injected failure, using the template (symptom, data collected, root cause, why, fix, verification, prevention, time to root cause)._

<details>
<summary>Self-check hints (open only after writing your own RCA)</summary>

- **Break 1:** the error names the missing file. Nothing reaches the cluster because Kustomize builds everything first. Prevention: run `oc kustomize` (or `kustomize build`) in CI before any apply.
- **Break 2:** `--wait` makes Helm wait for readiness, so the release is marked failed instead of "deployed but broken". Look at `helm history`, the pod events and `oc describe pod`. Fix with `helm rollback`. Prevention: pin tags or digests in values, and make a failed upgrade roll back by itself: `--rollback-on-failure` in Helm 4 (the older `--atomic` still works but is deprecated). Check your version with `helm version` first.
- **Break 3:** nothing errors. The Service just selects no pods. Check `oc get endpointslices -l kubernetes.io/service-name=web` (or `oc get endpoints web`) and compare the Service selector with the pod labels (`oc get pods --show-labels`). Prevention: generate labels from one place (Kustomize `labels`, or Helm helpers).
</details>

## 8. Learnings
_Fill in 3–5 points._

## 9. Architect view
_Fill in, then compare with the questions below._
- **At scale:** which method would 30 teams use, and who owns the base and charts?
- **Options considered:** raw YAML vs Kustomize vs Helm vs OpenShift templates.
- **Decision and reason:**
- **Risks and what I would monitor:** drift, untested values, image tags that move.
- **Interview answer (2 minutes):** "Your Helm upgrade half-applied. How do you recover, and how do you stop it happening again?"

## Cleanup
```bash
helm uninstall web -n al-101-helm
oc delete project al-101-yaml al-101-dev al-101-prod al-101-helm
```

## References
- OpenShift 4.18 documentation: Building applications → Working with Helm charts; Managing resources with Kustomize
- Kubernetes documentation: Declarative management of objects using Kustomize
