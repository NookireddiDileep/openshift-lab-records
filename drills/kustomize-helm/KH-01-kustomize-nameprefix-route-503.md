# KH-01 – The Route that `namePrefix` broke (Kustomize + OpenShift Route)

| Quick facts | |
|---|---|
| **Date and duration** | 2026-12-02, about 30 minutes |
| **Platform** | Shared lab OpenShift 4.19, project `kustomize-lab`, `oc` built-in Kustomize (`oc kustomize`, `oc apply -k`) |
| **Symptom** | App deployed with a Kustomize overlay returns **503 "Application is not available"**; pod `1/1 Running`, Service present |
| **Root cause** | `namePrefix: dev-` renamed the Route and the Service, but **not** the Route's `spec.to.name` – Kustomize doesn't know that an OpenShift Route refers to a Service |
| **Fix** | A `nameReference` configuration in the base: *"a Route's `spec/to/name` refers to a Service"* |

---

## 1. Problem statement

Deploy one app to two environments (**dev** and **prod**) from a single Kustomize base, **including its Route**, so that each environment is reachable at its own URL.

---

## 2. Detailed description of the problem

**What happened (the story).** The app was first deployed with Kustomize and exposed by hand (`oc expose`) – it worked. Then the Route was moved into the base YAML so the whole app comes from Git. After `oc apply -k overlays/dev`, the URL returned **503**. Nothing was crashing.

**In plain words.** Kustomize adds `dev-` in front of every object name: the Service `web` becomes `dev-web`, the Route `web` becomes `dev-web`. It also fixes **references** it knows about – for example the Deployment's link to its ConfigMap. But a Route is an OpenShift type, and Kustomize's built-in list of "who refers to whom" doesn't include it. So the Route kept saying *"send traffic to Service `web`"* – and no Service called `web` exists any more.

**What you need to know to understand it:**

| Term | Simple meaning |
|---|---|
| **Base / overlay** | The app written once / the differences for one environment ([concepts](#8-learnings)) |
| **`namePrefix`** | Adds text in front of every object's name in the overlay |
| **Name reference** | A field in one object that holds another object's name (Route `spec.to.name` → Service) |
| **`nameReference` configuration** | Tells Kustomize about a reference it doesn't know, so it renames that field too |
| **Router 503** | The router has a Route for the host but no ready backend to send it to |

**Why this problem is tricky:** every step reports success – `route … created`, pod `Running`, rollout complete. The broken link is one field in one object, and `oc kustomize | grep` output easily cuts off just before it.

---

## 3. Lab setup

**Folder layout**
```text
kustomize-lab/
├── base/          deployment.yaml  service.yaml  route.yaml  index.html  kustomization.yaml
└── overlays/
    ├── dev/       kustomization.yaml  index.html                       (namePrefix dev-,  env=dev)
    └── prod/      kustomization.yaml  index.html  resources-patch.yaml (namePrefix prod-, env=prod, 2 replicas, more memory)
```

**All commands**

```bash
oc new-project kustomize-lab
mkdir -p ~/kustomize-lab/{base,overlays/dev,overlays/prod} && cd ~/kustomize-lab

# ---------- base ----------
cat > base/deployment.yaml <<'EOF'
apiVersion: apps/v1
kind: Deployment
metadata:
  name: web
spec:
  replicas: 1
  selector:
    matchLabels: {app: web}
  template:
    metadata:
      labels: {app: web}
    spec:
      containers:
      - name: web
        image: registry.access.redhat.com/ubi9/httpd-24
        ports: [{containerPort: 8080}]
        resources:
          requests: {cpu: 10m, memory: 32Mi}
          limits: {memory: 128Mi}
        volumeMounts: [{name: html, mountPath: /var/www/html}]
      volumes:
      - name: html
        configMap: {name: web-html}
EOF
cat > base/service.yaml <<'EOF'
apiVersion: v1
kind: Service
metadata:
  name: web
spec:
  selector: {app: web}
  ports: [{port: 8080, targetPort: 8080}]
EOF
cat > base/route.yaml <<'EOF'
apiVersion: route.openshift.io/v1
kind: Route
metadata:
  name: web
spec:
  to: {kind: Service, name: web}
  port: {targetPort: 8080}
EOF
echo "Hello from BASE" > base/index.html
cat > base/kustomization.yaml <<'EOF'
resources:
- deployment.yaml
- service.yaml
- route.yaml
configMapGenerator:
- name: web-html
  files: [index.html]
EOF

# ---------- dev overlay ----------
echo "Hello from DEV v2" > overlays/dev/index.html
cat > overlays/dev/kustomization.yaml <<'EOF'
resources:
- ../../base
namePrefix: dev-
labels:
- pairs: {env: dev}
  includeSelectors: true
configMapGenerator:
- name: web-html
  behavior: replace
  files: [index.html]
EOF

# ---------- prod overlay ----------
echo "Hello from PROD v1" > overlays/prod/index.html
cat > overlays/prod/resources-patch.yaml <<'EOF'
apiVersion: apps/v1
kind: Deployment
metadata:
  name: web
spec:
  template:
    spec:
      containers:
      - name: web
        resources:
          requests: {memory: 64Mi}
          limits: {memory: 256Mi}
EOF
cat > overlays/prod/kustomization.yaml <<'EOF'
resources:
- ../../base
namePrefix: prod-
labels:
- pairs: {env: prod}
  includeSelectors: true
replicas:
- name: web
  count: 2
patches:
- path: resources-patch.yaml
configMapGenerator:
- name: web-html
  behavior: replace
  files: [index.html]
EOF

# ---------- break: deploy with the Route in the base ----------
oc apply -k overlays/dev
H=$(oc get route dev-web -o jsonpath='{.spec.host}')
curl -s -o /dev/null -w '%{http_code}\n' http://$H/

# ---------- diagnose ----------
oc get pods -l env=dev
oc get svc
oc get route dev-web -o jsonpath='{.spec.to.name}{" : "}{.spec.port.targetPort}{"\n"}'

# ---------- fix ----------
cat > base/route-nameref.yaml <<'EOF'
nameReference:
- kind: Service
  version: v1
  fieldSpecs:
  - kind: Route
    path: spec/to/name
EOF
cat >> base/kustomization.yaml <<'EOF'
configurations:
- route-nameref.yaml
EOF
oc kustomize overlays/dev | grep -A12 "kind: Route" | grep -A2 "to:"
oc apply -k overlays/dev && oc apply -k overlays/prod
sleep 10
oc get route dev-web prod-web -o custom-columns=NAME:.metadata.name,TO:.spec.to.name,PORT:.spec.port.targetPort
for E in dev prod; do H=$(oc get route $E-web -o jsonpath='{.spec.host}')
  echo "$E: $(curl -s -o /dev/null -w '%{http_code}' http://$H/)  $(curl -s http://$H/ | head -1)"; done

# ---------- cleanup ----------
oc delete -k overlays/dev; oc delete -k overlays/prod
oc delete cm -l 'env in (dev,prod)'          # orphaned ConfigMaps from earlier content changes
```

---

## 4. My lab execution summary

| # | Step | Result |
|---|---|---|
| 1 | Route added to the base, `oc kustomize overlays/dev` | Route renamed to `dev-web`, `env: dev` label added (target name not visible – `grep -A8` cut off at `to:`) |
| 2 | `oc apply -k overlays/dev` | `route … dev-web created`, other objects `unchanged` |
| 3 | `curl` status | ❌ **503** |
| 4 | Diagnose: pods / Services / Route target | Pod `1/1 Running` · Services `dev-web`, `prod-web` · Route target **`web : 8080`** |
| 5 | Add `nameReference` config to the base, apply | `route … dev-web configured` – but an immediate `curl` still **503** |
| 6 | Check the render and the live object, wait 10 s | Render `name: dev-web` · live `TO` = `dev-web` / `prod-web` |
| 7 | `curl` both environments | ✅ `dev: 200 Hello from DEV v2` · `prod: 200 Hello from PROD v1` |

---

## 5. Observations

### 5.1 The symptom – healthy app, router says 503
```text
route.route.openshift.io/dev-web created
503
NAME                       READY   STATUS    RESTARTS   AGE
dev-web-8467dfff49-72fx8   1/1     Running   0          3m34s
```

### 5.2 The evidence – the Route points to a Service that doesn't exist
```text
NAME       TYPE        CLUSTER-IP     EXTERNAL-IP   PORT(S)    AGE
dev-web    ClusterIP   172.30.x.x     <none>        8080/TCP   4m13s
prod-web   ClusterIP   172.30.x.x     <none>        8080/TCP   2m31s

$ oc get route dev-web -o jsonpath='{.spec.to.name}{" : "}{.spec.port.targetPort}'
web : 8080
```
The Route's own name was prefixed (`dev-web`); its target was not (`web`).

### 5.3 "configured" is a clue – the fix did change something
```text
route.route.openshift.io/dev-web configured
503                                   ← curl in the same second as the apply
```
`oc apply` says `unchanged` when nothing differs. `configured` meant `spec.to.name` had changed. The 503 that followed was the **router reload delay** (about 1–5 seconds), not a failed fix.

### 5.4 After the fix
```text
  to:
    kind: Service
    name: dev-web
NAME       TO         PORT
dev-web    dev-web    8080
prod-web   prod-web   8080
dev: 200  Hello from DEV v2
prod: 200  Hello from PROD v1
```

### 5.5 Cleanup showed the orphans
`oc delete -k` removed only the ConfigMaps the overlay **currently** generates. The ConfigMap from an earlier content version (`dev-web-html-<old-hash>`) was removed only by the label delete.

---

## 6. Lab results

| Check | Before fix | After fix |
|---|---|---|
| Route name | `dev-web` | `dev-web` |
| Route `spec.to.name` | `web` ❌ | `dev-web` ✅ |
| `curl` dev | 503 | 200 `Hello from DEV v2` |
| `curl` prod | – | 200 `Hello from PROD v1` |
| Base change needed in overlays? | – | No – the `configurations:` in the base reached both overlays |

---

## 7. Detailed solution explanation (RCA)

**Root cause.** Kustomize renames objects (`namePrefix`) and then walks a built-in table of **name references** to update every field that points at a renamed object – e.g. a Pod template's `configMap.name`, an Ingress's backend Service name. The table covers standard Kubernetes types only. An OpenShift **Route** is a custom type (`route.openshift.io/v1`), so its `spec.to.name` was left as `web`. The router then had a Route for the host with no Service behind it and answered **503**.

**Why it wasn't caught earlier.** Before the Route was in the base, it was created by `oc expose svc/dev-web`, which used the already-prefixed name – so the gap was invisible.

**Fix.** Extend the reference table with a `configurations:` file:
```yaml
nameReference:
- kind: Service          # the object that gets renamed
  version: v1
  fieldSpecs:
  - kind: Route          # the object that refers to it
    path: spec/to/name   # the field holding the name
```
Kustomize now renames that field together with the Service. Placing it in the **base** is enough – every overlay that builds on the base inherits it.

**Same family of bug.** Any field outside Kustomize's table that holds a name: Route `spec.alternateBackends[].name`, custom resources referencing a Secret or ConfigMap, Argo CD/Operator CRs. The fix pattern is the same – a `nameReference` (or `varReference`) configuration.

**Prevention.**
1. Always **render and read** before applying: `oc kustomize <overlay> | grep -A15 "kind: Route"`.
2. After `apply -k`, compare references with reality: `oc get route -o custom-columns=NAME:.metadata.name,TO:.spec.to.name` vs `oc get svc`.
3. Wait a few seconds (or retry curl) before judging a Route change.

---

## 8. Learnings

1. **Kustomize = base + overlays, no templates.** Write the app once; each environment lists only its differences (`namePrefix`, `labels`, `replicas`, `patches`, generators). `oc` has it built in: `oc kustomize` (render), `oc diff -k` (compare with live, including server defaults), `oc apply -k`, `oc delete -k`.
2. **Renaming is only as good as the reference table.** Kustomize updates references for standard Kubernetes types; OpenShift types like Route need a `nameReference` configuration.
3. **Generated ConfigMaps get a content hash.** Changing the content gives a new name, which changes the Deployment and triggers a rollout automatically – unlike editing a ConfigMap in place, which never restarts pods. Old versions are left behind (orphaned) until cleaned up by label.
4. **Patches merge, they don't replace.** The prod patch changed memory; the base's `cpu: 10m` request stayed.
5. **`includeSelectors: true` changes selectors**, which are immutable on an existing Deployment – fine for new apps, a trap for labels added later.
6. **`configured` vs `unchanged`** from `oc apply` tells you whether the object really changed – read it before re-debugging.
7. **Router updates are not instant.** A 503 straight after changing a Route can just be the reload delay.

**Interview line:** *"With `namePrefix`, Kustomize doesn't rewrite a Route's `spec.to.name`, so the Route points to a Service that doesn't exist and the router returns 503. I add a `nameReference` configuration for `Route spec/to/name` in the base, render to confirm, then apply."*

Related: [playbook SOP-01 – Route 503](../../reference/L2-L3-operations-playbook.md#sop-01--the-app-shows-application-is-not-available-route-503) · [network path decoder](../../reference/network-path-decoder.md) · [ND-02 – Service selector typo 503](../networking/ND-02-service-selector-typo-503.md)
