# KH-02 – The Helm upgrade that failed but didn't roll back

| Quick facts | |
|---|---|
| **Date and duration** | 2026-12-02, about 40 minutes |
| **Platform** | Shared lab OpenShift 4.19, project `helm-lab`, Helm **4.1.1**, own chart `web-chart` (httpd, ConfigMap, Service, Route) |
| **Symptom** | `helm upgrade … --wait` → `UPGRADE FAILED … context deadline exceeded`; release revision `failed`; new pod `ErrImagePull` – but the app still answers 200 |
| **Root cause** | Bad image tag in the upgrade. Helm marked the revision **failed** and stopped – it does **not** undo anything unless asked. The Deployment was left half-rolled-out; only the rolling-update strategy kept the old pod serving |
| **Fix** | `helm rollback <release> <good-revision>`; prevent with `--rollback-on-failure` (Helm 4; `--atomic` in Helm 3) and values kept in Git, not `--set` |

---

## 1. Problem statement

Package a small web app as a Helm chart, deploy it as **dev** and **prod** releases from the same chart, ship a config change, then ship a **bad release** and get back to the last good version.

---

## 2. Detailed description of the problem

**What happened (the story).** A config-only upgrade (new message text) rolled out cleanly. The next upgrade also changed the image tag to one that doesn't exist. `helm upgrade --wait` waited 60 seconds and failed. The app kept working – which made it tempting to ignore the failure. But the cluster was now in a state nobody had chosen: the Deployment's spec was the **bad** version, stuck mid-rollout, and Helm's history said `failed`.

**In plain words.** Helm is like `dnf` for Kubernetes: a **chart** is the package, **values** are your settings, a **release** is one installed copy, and every install/upgrade/rollback adds a numbered **revision**. When an upgrade fails, Helm writes "failed" in its notebook – it does not put the old version back by itself.

**What you need to know to understand it:**

| Term | Simple meaning |
|---|---|
| **Chart / values / release / revision** | Package / settings / installed copy / numbered change |
| **`--wait --timeout`** | Helm waits until the resources are ready; if not, the revision is `failed` |
| **`--rollback-on-failure`** | On failure, Helm rolls back automatically (Helm 3 name: `--atomic`) |
| **Release Secret** | `sh.helm.release.v1.<name>.v<N>` – one Secret per revision in the namespace; Helm's memory |
| **`checksum/config` annotation** | Hash of the ConfigMap in the pod template, so config changes trigger a rollout |
| **Rolling update** | New pods start before old ones stop; with 1 replica, the old pod stays until a new one is Ready |

**Why this problem is tricky:** the app keeps working, so the failure looks harmless. The next person to run `helm upgrade` or scale the Deployment inherits a broken spec, and with a `Recreate` strategy the same release would have been an outage.

---

## 3. Lab setup

**Chart layout**
```text
helm-lab/
├── web-chart/
│   ├── Chart.yaml
│   ├── values.yaml                 defaults: 1 replica, httpd image, message, resources, route.enabled
│   └── templates/  configmap.yaml  deployment.yaml (checksum/config)  service.yaml  route.yaml (if enabled)
├── values-dev.yaml                 message: "Hello from DEV v1"
└── values-prod.yaml                2 replicas, more memory, "Hello from PROD v1"
```

**All commands**

```bash
oc new-project helm-lab
mkdir -p ~/helm-lab/web-chart/templates && cd ~/helm-lab

cat > web-chart/Chart.yaml <<'EOF'
apiVersion: v2
name: web-chart
version: 0.1.0
appVersion: "1.0"
EOF

cat > web-chart/values.yaml <<'EOF'
replicaCount: 1
image:
  repository: registry.access.redhat.com/ubi9/httpd-24
  tag: latest
message: "Hello from Helm (default)"
resources:
  requests: {cpu: 10m, memory: 32Mi}
  limits: {memory: 128Mi}
route:
  enabled: true
EOF

cat > web-chart/templates/configmap.yaml <<'EOF'
apiVersion: v1
kind: ConfigMap
metadata:
  name: {{ .Release.Name }}-web-html
data:
  index.html: |
    {{ .Values.message }}
EOF

cat > web-chart/templates/deployment.yaml <<'EOF'
apiVersion: apps/v1
kind: Deployment
metadata:
  name: {{ .Release.Name }}-web
  labels: {app: {{ .Release.Name }}-web}
spec:
  replicas: {{ .Values.replicaCount }}
  selector:
    matchLabels: {app: {{ .Release.Name }}-web}
  template:
    metadata:
      labels: {app: {{ .Release.Name }}-web}
      annotations:
        checksum/config: {{ include (print $.Template.BasePath "/configmap.yaml") . | sha256sum }}
    spec:
      containers:
      - name: web
        image: "{{ .Values.image.repository }}:{{ .Values.image.tag }}"
        ports: [{containerPort: 8080}]
        resources: {{- toYaml .Values.resources | nindent 10 }}
        volumeMounts: [{name: html, mountPath: /var/www/html}]
      volumes:
      - name: html
        configMap: {name: {{ .Release.Name }}-web-html}
EOF

cat > web-chart/templates/service.yaml <<'EOF'
apiVersion: v1
kind: Service
metadata:
  name: {{ .Release.Name }}-web
spec:
  selector: {app: {{ .Release.Name }}-web}
  ports: [{port: 8080, targetPort: 8080}]
EOF

cat > web-chart/templates/route.yaml <<'EOF'
{{- if .Values.route.enabled }}
apiVersion: route.openshift.io/v1
kind: Route
metadata:
  name: {{ .Release.Name }}-web
spec:
  to: {kind: Service, name: {{ .Release.Name }}-web}
  port: {targetPort: 8080}
{{- end }}
EOF

printf 'message: "Hello from DEV v1"\n' > values-dev.yaml
cat > values-prod.yaml <<'EOF'
replicaCount: 2
message: "Hello from PROD v1"
resources:
  requests: {cpu: 10m, memory: 64Mi}
  limits: {memory: 256Mi}
EOF

# render and install
helm lint ./web-chart
helm template dev ./web-chart -f values-dev.yaml | grep -E "name:|replicas:|Hello|checksum|image:"
helm install dev ./web-chart -f values-dev.yaml --wait --timeout 2m
H=$(oc get route dev-web -o jsonpath='{.spec.host}'); sleep 5; curl -s http://$H/

# config-only upgrade
helm upgrade dev ./web-chart -f values-dev.yaml --set message="Hello from DEV v2" --wait --timeout 2m
helm history dev; oc get pods -l app=dev-web; curl -s http://$H/

# break: bad image tag
helm upgrade dev ./web-chart -f values-dev.yaml --set message="Hello from DEV v2" --set image.tag=does-not-exist --wait --timeout 60s
helm history dev; oc get pods -l app=dev-web
curl -s -o /dev/null -w '%{http_code}\n' http://$H/

# fix
helm rollback dev 2 --wait
helm history dev; oc get pods -l app=dev-web; curl -s http://$H/

# inspect + second environment
helm get values dev; helm get values dev --all | head
oc get secrets -l owner=helm
helm install prod ./web-chart -f values-prod.yaml --wait --timeout 2m
oc get deploy -o wide

# cleanup
helm uninstall dev prod
```

---

## 4. My lab execution summary

| # | Step | Result |
|---|---|---|
| 1 | `helm lint` + `helm template` | 0 failed; names `dev-web…`, message filled in, `checksum/config` present, Route `to: dev-web` |
| 2 | `helm install dev` (run twice by mistake) | rev 1 deployed; second run: `cannot reuse a name that is still in use`; `Hello from DEV v1` |
| 3 | Config-only upgrade | rev 2 deployed, **new pod (3 s old)**, `Hello from DEV v2` |
| 4 | Upgrade with bad image tag | ❌ `UPGRADE FAILED … not ready. status: InProgress, message: Pending termination: 1 … context deadline exceeded`; rev 3 `failed` |
| 5 | State after failure | new pod `ErrImagePull`, old pod `1/1 Running`, curl **200** |
| 6 | `helm rollback dev 2` | rev 4 `deployed` "Rollback to 2", bad pod Terminating, `Hello from DEV v2` |
| 7 | Inspect | user values: only `message: Hello from DEV v2`; Secrets `…dev.v1` – `v4` |
| 8 | `helm install prod` | `prod-web 2/2`, `Hello from PROD v1` |
| 9 | `helm uninstall dev prod` | objects and release Secrets removed |

---

## 5. Observations

### 5.1 A config change restarted the pod – because of the checksum
```text
REVISION  STATUS      DESCRIPTION
1         superseded  Install complete
2         deployed    Upgrade complete
NAME                       READY   STATUS      AGE
dev-web-57757f6fbd-gnbmh   0/1     Completed   3m21s
dev-web-854556c676-plb5f   1/1     Running     3s
Hello from DEV v2
```

### 5.2 The failed upgrade – Helm 4 waits on real rollout status
```text
level=WARN msg="upgrade failed" name=dev error="resource Deployment/helm-lab/dev-web not ready. status: InProgress, message: Pending termination: 1\ncontext deadline exceeded"
Error: UPGRADE FAILED: resource Deployment/helm-lab/dev-web not ready. status: InProgress, message: Pending termination: 1
3   failed   Upgrade "dev" failed: resource Deployment/helm-lab/dev-web not ready ...
```

### 5.3 Failed – but still serving
```text
NAME                       READY   STATUS         RESTARTS   AGE
dev-web-554679d8-2t9nl     0/1     ErrImagePull   0          60s
dev-web-854556c676-plb5f   1/1     Running        0          95s
200
```

### 5.4 Rollback is a new revision
```text
3   failed      Upgrade "dev" failed: ...
4   deployed    Rollback to 2
```

### 5.5 `--set` overrode the values file
```text
USER-SUPPLIED VALUES:
message: Hello from DEV v2          ← values-dev.yaml said "DEV v1"; --set won
```

### 5.6 Helm's memory
```text
sh.helm.release.v1.dev.v1   helm.sh/release.v1   1   5m38s
sh.helm.release.v1.dev.v2   helm.sh/release.v1   1   2m21s
sh.helm.release.v1.dev.v3   helm.sh/release.v1   1   105s
sh.helm.release.v1.dev.v4   helm.sh/release.v1   1   11s
```

---

## 6. Lab results

| Check | Result |
|---|---|
| Config-only change rolls out | ✅ via `checksum/config` |
| Bad release detected by `--wait` | ✅ rev 3 `failed` after 60 s |
| User impact during bad release | None (old pod kept serving) – thanks to rolling update, not Helm |
| Cluster state after failure | ❌ Deployment spec = bad image, rollout stuck |
| Recovery | ✅ `helm rollback dev 2` → rev 4, `Hello from DEV v2` |
| Same chart, second environment | ✅ `prod` 2/2 from `values-prod.yaml` |

---

## 7. Detailed solution explanation (RCA)

**Root cause.** The upgrade set `image.tag=does-not-exist`. Helm rendered the templates, applied the new Deployment spec and waited. The new pod could never pull its image, so the rollout never completed; after the 60-second timeout Helm marked revision 3 **failed** and exited. Helm does not reverse applied changes on failure unless told to – so the Deployment kept the bad spec, with the rollout stuck.

**Why users weren't affected.** The Deployment's default `RollingUpdate` strategy with 1 replica keeps the old pod until a new one is Ready (`maxUnavailable` 25 % of 1 rounds down to 0). That protection came from Kubernetes, not Helm. With `strategy: Recreate`, the old pod would have been stopped first – a full outage.

**Fix.** `helm rollback dev 2` re-applies revision 2's rendered manifests as a **new** revision (4). The Deployment returns to the good image, the stuck pod is removed.

**Prevention.**
1. `helm upgrade … --wait --timeout <t> --rollback-on-failure` (Helm 4; `--atomic` in Helm 3) – failure undoes itself.
2. Render first: `helm template` / `helm upgrade --dry-run` and check the image tag exists (`skopeo inspect`).
3. Keep every setting in a **values file in Git**. `--set` overrides win over `-f` files and are easy to forget at the next upgrade.
4. Use `helm upgrade --install` in scripts – `helm install` fails if the release name already exists.
5. Check versions in the cluster (`oc get deploy -o wide`), not `helm list` – `APP VERSION` is only text from `Chart.yaml`.

---

## 8. Learnings

1. **Helm = package manager for Kubernetes:** chart (package), values (settings), release (installed copy), revision (each change). Revisions are stored as Secrets in the namespace.
2. **Failed ≠ undone.** A failed upgrade leaves the cluster with the new, broken spec. Roll back yourself, or use `--rollback-on-failure`.
3. **Rollback adds a revision**, it never rewrites history – good for audit.
4. **Rolling updates hide bad releases** with enough replicas; don't treat "still 200" as "fine".
5. **Config changes need a trigger** – the `checksum/config` annotation is Helm's equivalent of Kustomize's hashed ConfigMap names.
6. **Value precedence:** chart defaults < `-f` files (left to right) < `--set`.
7. **Helm builds names from `.Release.Name`**, so Route → Service references stay correct (compare [KH-01](KH-01-kustomize-nameprefix-route-503.md)).

**Interview line:** *"A failed `helm upgrade --wait` only marks the revision failed – the cluster keeps the broken spec. I roll back with `helm rollback`, which creates a new revision, and in pipelines I use `--rollback-on-failure` with values kept in Git."*

Related: [KH-03 – the public chart OpenShift refused](KH-03-helm-public-chart-restricted-scc.md) · [IR-02 – the rollback that undid itself](../images-and-registries/IR-02-image-trigger-rollback-undone.md) · [playbook SOP-03, SOP-08](../../reference/L2-L3-operations-playbook.md)
