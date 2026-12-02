# KH-03 – The public Helm chart that OpenShift refused (restricted SCC)

| Quick facts | |
|---|---|
| **Date and duration** | 2026-12-02, about 30 minutes |
| **Platform** | Shared lab OpenShift 4.19, project `helm-lab`, Helm **4.1.1**, the default chart from `helm create` |
| **Symptom** | `helm install` hangs on `--wait`; pod `CrashLoopBackOff`; logs: `mkdir() "/var/cache/nginx/client_temp" failed (13: Permission denied)` |
| **Root cause** | The chart's image (`nginx:1.16.0`) expects to start as **root** on port 80. OpenShift's `restricted-v2` SCC runs it as a **random non-root UID**, which can't write to root-owned folders |
| **Fix** | Values only: an image built for arbitrary UIDs (`nginxinc/nginx-unprivileged`) on port **8080** – **not** granting the `anyuid` SCC |

---

## 1. Problem statement

Install a standard, unmodified Helm chart – the kind you get from `helm create` or a public repository – on OpenShift, and get it serving traffic **without weakening cluster security**.

---

## 2. Detailed description of the problem

**What happened (the story).** `helm install demo ./mychart --wait` sat waiting. After Ctrl+C the release showed `failed: context canceled`, and a second `helm install` refused: the name was still in use. The pod was in `CrashLoopBackOff`. The image had pulled fine – the container started and died within a second, every time.

**In plain words.** On plain Kubernetes, most containers run as **root** unless told otherwise. OpenShift does the opposite: every pod gets a **random user ID** from the project's range and no root privileges. That's the **restricted-v2 SCC** (Security Context Constraints). An image that assumes it is root – and tries to create folders that only root can write – fails on OpenShift even though it works on almost any other Kubernetes.

**What you need to know to understand it:**

| Term | Simple meaning |
|---|---|
| **SCC (Security Context Constraints)** | OpenShift's rules for what a pod may do (which user, which privileges, which volumes) |
| **`restricted-v2`** | The default SCC: random non-root UID, all Linux capabilities dropped, no privilege escalation |
| **UID range** | Each project gets a range (annotation `openshift.io/sa.scc.uid-range`); pods get the first UID in it |
| **Group 0 (root group)** | OpenShift always adds the process to group 0 – a *group*, not root privileges |
| **`anyuid` SCC** | Allows running as any UID, including root – a security exception |
| **`nginx-unprivileged`** | nginx image built to run as any UID: listens on 8080, folders writable by group 0 |

**Why this problem is tricky:** the same chart works on EKS, AKS, kind or minikube. The image pull succeeds, the scheduler is happy, and the first log line is only a *warning*. The real error is one `[emerg]` line further down.

---

## 3. Lab setup

```bash
cd ~/helm-lab
helm create mychart
grep -n -A3 "^image:\|^service:\|^securityContext\|^podSecurityContext" mychart/values.yaml
grep -n "containerPort\|image:" mychart/templates/deployment.yaml

# render, then install unchanged (the break)
helm template demo ./mychart | grep -E "name: demo|image:|containerPort|port:|runAsUser|securityContext"
helm install demo ./mychart --wait --timeout 90s
helm history demo

# diagnose
oc get pods -l app.kubernetes.io/instance=demo
P=$(oc get pods -l app.kubernetes.io/instance=demo -o name | head -1)
oc describe $P | sed -n '/^Events:/,$p' | tail -8
oc logs $P --tail=15
oc get $P -o jsonpath='{.metadata.annotations.openshift\.io/scc}{"\n"}'
oc get $P -o jsonpath='{.spec.containers[0].securityContext}{"\n"}'
oc get ns helm-lab -o jsonpath='{.metadata.annotations.openshift\.io/sa\.scc\.uid-range}{"\n"}'

# fix – values only
cat > values-openshift.yaml <<'EOF'
image:
  repository: docker.io/nginxinc/nginx-unprivileged
  tag: "1.27"
service:
  port: 8080
EOF
helm template demo ./mychart -f values-openshift.yaml | grep -E "image:|containerPort|port:"
helm upgrade --install demo ./mychart -f values-openshift.yaml --wait --timeout 2m
helm history demo
P=$(oc get pods -l app.kubernetes.io/instance=demo --field-selector=status.phase=Running -o name | head -1)
oc exec $P -- id
oc exec $P -- ls -ld /var/cache/nginx /tmp
oc expose svc/demo-mychart
sleep 5; curl -s http://$(oc get route demo-mychart -o jsonpath='{.spec.host}')/ | grep -i "<title>"

# cleanup
helm uninstall demo; oc delete route demo-mychart
```

---

## 4. My lab execution summary

| # | Step | Result |
|---|---|---|
| 1 | `helm template` (default chart) | image `nginx:1.16.0`, `containerPort: 80`, service port 80, no `runAsUser`; extra `image: busybox` = the chart's `helm test` pod |
| 2 | `helm install --wait`, stopped with Ctrl+C | rev 1 `failed: context canceled` – objects already created |
| 3 | `helm install` again | `cannot reuse a name that is still in use` |
| 4 | Diagnose | `CrashLoopBackOff` (4 restarts in 2 min); image pulled OK; `Permission denied` on `/var/cache/nginx/client_temp`; SCC `restricted-v2`; `runAsUser: 1001030000` |
| 5 | `helm upgrade --install … -f values-openshift.yaml` | Worked on a release whose only revision had failed; rev 3 `deployed` |
| 6 | Verify | `1/1 Running`, `uid=1001030000 gid=0(root)`, `/var/cache/nginx` = `drwxrwxr-x nginx root`, `<title>Welcome to nginx!</title>` |

---

## 5. Observations

### 5.1 Ctrl+C doesn't cancel the install – it only stops the waiting
```text
^CRelease demo has been cancelled.
Error: INSTALLATION FAILED: context canceled
1   failed   mychart-0.1.0   1.16.0   Release "demo" failed: context canceled
level=ERROR msg="release name check failed" error="cannot reuse a name that is still in use"
```

### 5.2 Image fine, container dies
```text
demo-mychart-869c64ff97-64bzd   0/1   CrashLoopBackOff   4 (25s ago)   2m5s
Normal   Pulled    Successfully pulled image "nginx:1.16.0" in 7.247s
Normal   Started   25s (x5 over 117s)   Started container mychart
Warning  BackOff   12s (x14 over 116s)  Back-off restarting failed container mychart
```

### 5.3 The root-cause line
```text
nginx: [warn] the "user" directive makes sense only if the master process runs with super-user privileges, ignored
nginx: [emerg] mkdir() "/var/cache/nginx/client_temp" failed (13: Permission denied)
```

### 5.4 What OpenShift did to the pod
```text
restricted-v2
{"allowPrivilegeEscalation":false,"capabilities":{"drop":["ALL"]},"runAsNonRoot":true,"runAsUser":1001030000}
```

### 5.5 Why the unprivileged image works
```text
uid=1001030000(1001030000) gid=0(root) groups=0(root),1001030000
drwxrwxr-x. 1 nginx root   6 Apr 16  2025 /var/cache/nginx
drwxrwxrwt. 1 root  root 115 Dec  2 11:01 /tmp
<title>Welcome to nginx!</title>
```
Owner `nginx`, **group `root` with write (`rwx`)** – and the random UID is in group 0.

### 5.6 Kubernetes-first chart, other signs
- `APP VERSION` in `helm history` stayed `1.16.0` after the fix (it is text from `Chart.yaml`; the running image was `1.27`).
- The chart's NOTES suggest `kubectl port-forward` – on OpenShift you expose a Route.

---

## 6. Lab results

| Check | Default chart | With `values-openshift.yaml` |
|---|---|---|
| Image | `nginx:1.16.0` | `nginxinc/nginx-unprivileged:1.27` |
| Port | 80 | 8080 |
| SCC | `restricted-v2` | `restricted-v2` (unchanged – no exception needed) |
| UID | `1001030000` | `1001030000` |
| Pod | `CrashLoopBackOff` | `1/1 Running` |
| HTTP | – | `Welcome to nginx!` |

---

## 7. Detailed solution explanation (RCA)

**Root cause.** The stock `nginx` image is built to start as root: its cache folders under `/var/cache/nginx` are writable only by their owner, and it listens on port 80. OpenShift admitted the pod under `restricted-v2`, which ran it as UID `1001030000` (the first UID in the project's range) with all capabilities dropped. nginx tried to create `/var/cache/nginx/client_temp`, got `Permission denied`, and exited. Kubernetes restarted it with growing back-off → `CrashLoopBackOff`. Helm's `--wait` never saw a Ready pod.

**Why the fix works.** OpenShift always runs the process with **group 0**. Images built for OpenShift make their writable folders **group-owned by 0 with group write** (`chgrp -R 0 <dir> && chmod -R g=u <dir>`) and listen on a port above 1024. `nginx-unprivileged` follows that pattern, so it runs under the default SCC with any UID. Only chart **values** changed – nothing on the cluster.

**Why not `anyuid`.** `oc adm policy add-scc-to-user anyuid -z <serviceaccount>` would make the original chart work – by letting it run as real root (UID 0). That widens the blast radius of any container escape, is flagged by security and compliance reviews, and is an invisible cluster-side exception the next engineer won't know about. Use it only for vetted cases with an owner and a reason.

**Recovering the failed install.** A failed (or Ctrl+C'd) install still owns the release name. `helm upgrade --install` upgraded it directly (Helm 4 accepted a release whose only revision was `failed`); `helm uninstall` and a fresh install is the alternative.

**Prevention.**
1. Before installing any public chart on OpenShift: `helm template` and check image, `runAsUser`, ports < 1024, `hostPath`, privileged settings.
2. Prefer charts/images certified for OpenShift (Red Hat, vendor "OpenShift" values) or with `securityContext` values you can set.
3. Keep an OpenShift values file per chart in Git.

---

## 8. Learnings

1. **Kubernetes charts ≠ OpenShift charts.** Random UID + group 0 + no capabilities breaks images that assume root.
2. **Read past the first log line.** The `[warn]` was noise; the `[emerg] … Permission denied` was the cause.
3. **Check the SCC and UID the pod actually got:** annotation `openshift.io/scc`, `spec.containers[].securityContext`, `oc exec -- id`.
4. **Fix the app, not the security:** values (image, port, `securityContext`) over `anyuid`.
5. **OpenShift-friendly image recipe:** writable dirs `chgrp 0` + `chmod g=u`, port > 1024, no `USER root` needed at runtime.
6. **Ctrl+C during `helm install --wait` leaves a failed release** that still holds the name; recover with `helm upgrade --install` or `helm uninstall`.
7. **`helm list`/`history` APP VERSION is metadata**, not the running image.

**Interview line:** *"A public nginx chart crash-looped on OpenShift with Permission denied: restricted-v2 runs it as a random UID in group 0 and the image needs root. I fixed it through values – an unprivileged image on 8080 whose folders are group-0 writable – rather than granting anyuid."*

Related: [KH-02 – failed upgrade that didn't roll back](KH-02-helm-failed-upgrade-no-rollback.md) · [RCA-004 – image tag and root-only httpd](../../rca/RCA-004-image-tag-and-root-only-httpd.md) · [playbook SOP-02](../../reference/L2-L3-operations-playbook.md) · [pod failure states decoder](../../reference/pod-failure-states-decoder.md)
