# RB-S45: ConfigMap mounted over a directory hides the image's own files (new pods crash)

| Field | Value |
|---|---|
| **Scenario** | [S45](../scenarios/DO180-RCA-scenario-bank.md) |
| **Area** | Configuration · ConfigMap volumes · `subPath` · Rollouts · node-level Linux (mount namespaces) |
| **Lab** | 🟢 own project |
| **Status** | 📋 Ready to run (not yet run on my cluster) |
| **Time** | ~30–45 min (time box to root cause: **20 min**) |

> A runbook is a **plan**, not a record. Once I've run it on my lab and captured real output, it becomes `rca/RCA-0NN-*.md` and this status becomes ✅ Done → RCA-0NN.
>
> **EX280 angle:** injecting a ConfigMap into an application as a volume, and choosing between a whole-directory mount and a single-file `subPath` mount, is core application-configuration work.
>
> All command output below is **typical output (illustrative)**, not captured from my cluster. The exact error text depends on the image version, so I'll record the real one when I run it.

## 1. The ticket (as it would arrive)

| | |
|---|---|
| **Case** | Mock support case (Sev 3) |
| **Severity** | **Sev 3**: a release is blocked, the previous version is still serving, no outage |
| **Environment** | OpenShift 4.18, UPI on VMware, 3 control-plane + 3 worker nodes (RHCOS), application `web` in project `shop-stage` |
| **Time box** | **20 minutes** to root cause. Practise it with a timer. |

> "We wanted to add one extra Apache setting, so we put it in a ConfigMap and mounted it at `/etc/httpd/conf.modules.d`. Since that change, the new pod never becomes Ready and keeps restarting. The old pod is still up, so the site works, but we can't release. The app 'can't find its default files'. Nothing else changed."

- **Business impact:** the release is blocked and a fix scheduled for it is waiting; no customer-facing outage yet. It becomes Sev 2 if the old pod is lost (node drain, crash).
- **Already tried:** deleted the pod (same result), re-applied the Deployment, checked that the ConfigMap exists and contains the file. They did not look at the logs of the previous container.

## 2. Reproduce safely (🟢)

Work only in my own project; every object is named `rca-s45-*`. Helpers are in [`scripts/runbooks/RB-S45/`](../scripts/runbooks/RB-S45/) and refuse to run in `default`, `openshift-*` or `kube-*`. They use no cluster-admin rights.

```bash
oc new-project rca-s45-lab        # or reuse my own lab project

# 0. BEFORE: what does the image ship in that directory? (this is my "known good" baseline)
oc run rca-s45-peek --image=registry.access.redhat.com/ubi9/httpd-24:latest \
  --restart=Never --command -- sleep 600
oc wait --for=condition=Ready pod/rca-s45-peek --timeout=120s
oc exec rca-s45-peek -- ls -l /etc/httpd/conf.modules.d /etc/httpd/conf.d
oc delete pod rca-s45-peek

# 1. Break it
./scripts/runbooks/RB-S45/break.sh
```

By hand, the essential part is a ConfigMap volume mounted on a **directory** that already has files in the image:

```yaml
volumeMounts:
  - name: extra
    mountPath: /etc/httpd/conf.modules.d     # whole directory
volumes:
  - name: extra
    configMap:
      name: rca-s45-config                   # only key: 99-custom.conf
```

Bonus variant (quieter failure): mount it at `/etc/httpd/conf.d` instead. The pod may still start, but the welcome/autoindex snippets from the image are gone, so the page behaviour changes without a crash. A silent version of the same mistake.

## 3. What you'll see

```
$ oc get pods -l app=rca-s45-web
NAME                           READY   STATUS             RESTARTS      AGE
rca-s45-web-6f7c9d8b5d-x2k4q   0/1     CrashLoopBackOff   4 (25s ago)   2m

$ oc logs deployment/rca-s45-web --previous
AH00526: Syntax error on line 124 of /etc/httpd/conf/httpd.conf:
Invalid command 'Require', perhaps misspelled or defined by a module not included in the server configuration

$ oc exec <old-or-debug-pod> -- ls /etc/httpd/conf.modules.d
00-base.conf  00-mpm.conf  00-optional.conf  ...        <- what the image ships
```

Key observations:

- The application fails **at startup**, in its own config parser. The error names a directive "defined by a module not included". That is a hint that the module-loading files are gone.
- The ConfigMap is fine, the Deployment is fine, the image is fine. Each is correct on its own; the **combination** is the fault.
- In a rolling update the new pod never becomes Ready, so the old pod keeps serving. That's why the customer sees "site works, release stuck".

## 4. Triage, outside-in

### Collect data first (before changing anything)

| Artifact | Command | What it tells me / where to look |
|---|---|---|
| Rollout state | `oc rollout status deployment/web` · `oc get rs,pods -l app=web` | New ReplicaSet with 0 Ready, old one still scaled: a stuck rollout, not an outage. |
| Events | `oc get events --sort-by=.lastTimestamp \| tail -20` | `BackOff restarting failed container` confirms a crash loop (not scheduling, not image pull). |
| **Previous-container logs** | `oc logs <pod> --previous` | **The key artifact.** The current container may have no logs yet; the previous one holds the crash message. |
| Pod description | `oc describe pod <pod>` | `Last State: Terminated`, exit code (1 = app error), `Mounts:` and `Volumes:` showing the ConfigMap on a directory. |
| Pod YAML | `oc get deployment web -o yaml` → `volumeMounts` | `mountPath` is a directory and there is no `subPath`. |
| Project snapshot | `oc adm inspect ns/shop-stage --dest-dir=inspect-shop-stage` | Everything for the namespace in one folder to hand to support: `namespaces/shop-stage/pods/<pod>/<pod>.yaml`, `.../core/events.yaml`, pod logs under `pods/<pod>/<container>/logs/` (`current.log`, `previous.log`). Needs only project-level read rights. |
| Cluster health | `oc get co` · `oc get nodes` | Rules out a platform problem: all operators `Available`, nodes `Ready`. If these are clean, stay in the namespace. |
| Node level *(cluster-admin, optional)* | `oc debug node/<node>` → `chroot /host` → `crictl ps -a \| grep web` → `crictl inspect <id> \| jq '.status.mounts'` · `journalctl -u kubelet --since "10 min ago" \| grep web` · `journalctl -u crio --since "10 min ago"` | `crictl inspect` shows the mount list: a bind mount with `containerPath: /etc/httpd/conf.modules.d` sourced from `/var/lib/kubelet/pods/<uid>/volumes/kubernetes.io~configmap/…`. On the host, `ls` that source directory: only `99-custom.conf`. kubelet and CRI-O logs show the container being created and exiting, with no runtime fault. |
| Full `must-gather` | `oc adm must-gather` | Not needed here (no cluster-wide symptom). I'd mention I'd use it, and `sos report` on a node, only if node-level evidence pointed at the host. |

### Triage steps and hypotheses

1. `oc get pods` → `CrashLoopBackOff`, `RESTARTS` increasing: the container starts and exits, so it is **not** an image pull, scheduling or quota problem.
2. `oc logs --previous` → the app's own config error. Read it literally: *which file*, *which directive*.
3. `oc describe pod` → exit code and the `Mounts:` section: is a volume mounted over a path the image uses?
4. Compare **baseline** and **mounted**: `oc debug deployment/web -- ls /etc/httpd/conf.modules.d` (still has the mount) against `oc run … ubi9/httpd-24 … ls` (the image alone). Different contents = shadowing.

| Hypothesis | How it is ruled in or out |
|---|---|
| Bad image / wrong tag | `oc describe pod`: image pulled, container *started* and exited. Ruled out. |
| Typo in the new config snippet | Error would name `99-custom.conf`. The error names `/etc/httpd/conf/httpd.conf` and a missing module. Ruled out. |
| Missing ConfigMap or key | That gives `CreateContainerConfigError` (see [RB-S42](RB-S42-createcontainerconfigerror-missing-configmap-key.md)), not a running-then-crashing container. Ruled out. |
| SCC / random UID cannot read the files | Would be `Permission denied`; see [RB-S15](RB-S15-permission-denied-writing-cache-directory.md). Ruled out by the log text. |
| Probe killing a healthy app | Events would show `Liveness probe failed`; here the process itself exits with code 1. Ruled out. |
| **Mount hides the image's directory** | **Ruled in:** a ConfigMap on a whole directory, `ls` inside differs from the image baseline, error refers to missing module config. |

## 5. Root cause(s)

A **ConfigMap volume mounted on a directory replaces what the image has at that path.** The container sees a fresh volume containing only the ConfigMap's keys; the image's original files in that directory are still in the image layer, but they are hidden by the mount. Apache loads its modules from `/etc/httpd/conf.modules.d/*.conf`; with only `99-custom.conf` present, no `LoadModule` lines run, `httpd.conf` then uses directives (such as `Require`) that need those modules, and it exits with a syntax error. The Deployment's rolling update never marks the new pod Ready, so it stalls while the old pod serves.

5 Whys: release stuck → new pod crash-loops → httpd fails to parse its config → module-loading files are missing → the ConfigMap volume was mounted over the whole directory → the team wanted to *add* one file but mounted a volume that *replaces* the directory.

## 6. Fix

Mount **only the one file** with `subPath`, into a directory the application merges (`conf.d`), so the image's other files stay visible:

```yaml
volumeMounts:
  - name: extra
    mountPath: /etc/httpd/conf.d/99-custom.conf
    subPath: 99-custom.conf
```

```bash
./scripts/runbooks/RB-S45/fix.sh      # patches the Deployment and waits for the rollout
```

Alternatives, when `subPath` is not enough:

- **Project selected keys** with `items:` and `subPath`, or use a **projected** volume to combine several sources into one directory.
- **Let the application read an extra directory** (an `Include /extra/*.conf` line or an environment variable), and mount the ConfigMap on a new, empty directory such as `/extra`. This keeps hot updates.
- **Bake the file into the image** if it never changes.

Trade-off to say out loud: a `subPath` mount **never receives ConfigMap updates** ([RB-S43](RB-S43-configmap-updated-app-still-old-value.md)), so config changes need `oc rollout restart`.

## 7. Verify

```bash
oc get pods -l app=rca-s45-web                                   # 1/1 Running, RESTARTS 0
oc exec deployment/rca-s45-web -- ls /etc/httpd/conf.d            # image's files AND 99-custom.conf
oc exec deployment/rca-s45-web -- ls /etc/httpd/conf.modules.d    # module files are back
oc rollout status deployment/rca-s45-web
./scripts/runbooks/RB-S45/verify.sh                               # runs the above
```

Typical output (illustrative):

```
== Image's own files still present in conf.d
-rw-r--r--. 1 root root 400 ... autoindex.conf
-rw-r--r--. 1 root root  19 ... 99-custom.conf
-rw-r--r--. 1 root root 392 ... welcome.conf
```

## 8. Prevention (what would stop this happening again)

- **Rule of thumb in reviews:** a ConfigMap `mountPath` that ends in a directory the image owns (`/etc/...`, `/app/config`, `/usr/share/...`) needs a second look. A new, empty directory or a `subPath` file is safe.
- **Check the image's directory first** (`podman run --rm <image> ls <dir>` or a throwaway pod) before choosing a `mountPath`.
- **Test the release in a stage project** and make `oc rollout status` with a timeout a gate in the pipeline, so a stuck rollout fails the pipeline instead of lingering.
- **Readiness probe** so a broken new pod never takes traffic (it already protected this case, because the old pod kept serving).
- **Document** which directories the application merges (`conf.d`) and which are owned by the image.
- Consider `readOnly: true` on config mounts and `defaultMode` for file permissions.

## 9. Evidence to capture when I run it (for the RCA)

- [ ] Baseline `ls -l` of both directories from the image alone
- [ ] `oc get pods` showing `CrashLoopBackOff` and the old pod still serving
- [ ] `oc logs --previous` with the real error text (and the image digest I used)
- [ ] `oc describe pod`: exit code, `Mounts:`/`Volumes:`
- [ ] `ls` of the directory from `oc debug deployment/…` showing only `99-custom.conf`
- [ ] If I have cluster-admin: `oc debug node/<node>` → `chroot /host` → `crictl inspect` mounts, and the kubelet volume directory contents
- [ ] The fix, the new rollout, and `ls` showing both sets of files
- [ ] Bonus: the `/etc/httpd/conf.d` whole-directory variant: what changes without a crash
- [ ] Bonus: change the ConfigMap after the `subPath` fix and record that the file stays stale until a restart
- [ ] Time to root cause (target 20 min) and which command found it
- [ ] Sanitise per the [checklist](../SANITISE-CHECKLIST.md) before committing

## 10. Interview: "A new pod crash-loops after a ConfigMap was mounted. Walk me through it."

**60-second answer.** "I first separate the failure type: `CrashLoopBackOff` means the container starts and exits, so it isn't scheduling, image pull or a missing ConfigMap. I read `oc logs --previous`, which has the real error, then `oc describe pod` for the exit code and mounts. If the mount path is a directory the image owns, I compare the directory in the running pod with the image alone. A ConfigMap volume replaces that directory's contents, hiding the image's files. The fix is to mount just the file with `subPath`, or to use a new directory the app also reads. I'd remind them `subPath` doesn't hot-update, and prevent it by checking the image's layout before choosing a mount path."

### 2-minute case explanation

"The ticket was a Sev 3: a release was blocked because the new pod of `web` crash-looped after the team mounted a ConfigMap at `/etc/httpd/conf.modules.d`; the old pod was still serving, so no outage. I collected the data first: rollout status and events, which showed `BackOff` restarts, then the **previous container's logs**, which showed a config syntax error in `httpd.conf` about a directive from a module that wasn't loaded, plus `oc describe pod` for the exit code and the mounts. `oc get co` and the nodes were healthy, so I stayed in the namespace; I took an `oc adm inspect ns/…` so the evidence was in one folder. My hypotheses were bad image, typo in the new snippet, missing ConfigMap key, SCC or UID, and a probe killing the app. The log text and the container state ruled those out. Then I compared the directory in the pod with a throwaway pod from the same image, and only `99-custom.conf` was there; on the node, `crictl inspect` showed the bind mount from the kubelet's configmap volume directory. The root cause: the ConfigMap volume was mounted over the whole directory, hiding the image's module files, so Apache couldn't start. I fixed it by mounting just the one file with `subPath` into `conf.d`, and verified the rollout, both sets of files and zero restarts. To prevent it: check the image's layout first, don't mount over image-owned directories, gate the pipeline on `rollout status`, and note that `subPath` needs a restart for config changes."

**Panel follow-up 1: "Why did the site stay up while the release was broken?"**
Rolling update with a readiness check: the new pod never became Ready, so the Deployment didn't scale the old ReplicaSet down below `maxUnavailable`. Old pod kept serving. Risk: a single replica with no PDB is fragile if its node drains.

**Panel follow-up 2: "What does `subPath` cost you? What else would you do?"**
A `subPath` mount isn't updated when the ConfigMap changes, so I need `rollout restart` or a hashed ConfigMap name. Otherwise I'd mount the ConfigMap on a new directory and have the app include it, which keeps hot updates, or bake the file into the image.

### Customer update (to post on the case)

> **Update:** Found the cause. The ConfigMap was mounted over the entire `/etc/httpd/conf.modules.d` directory, which hid the image's module files, so Apache fails at startup. The old pod was never affected.
> **Action:** Changed the mount to the single file `99-custom.conf` (via `subPath`) under `/etc/httpd/conf.d`; new pod is Ready with 0 restarts and the rollout completed.
> **Next steps:** Note that future edits to that ConfigMap need `oc rollout restart` to take effect; we recommend a hashed ConfigMap name and a rollout-status gate in your pipeline. Please confirm the new setting behaves as expected, then we can close the case.

## 11. Clean up

```bash
./scripts/runbooks/RB-S45/cleanup.sh
# or: oc delete deployment rca-s45-web; oc delete configmap rca-s45-config
# or, if the project was only for this: oc delete project rca-s45-lab
```

## Sources

- Kubernetes docs: [ConfigMaps](https://kubernetes.io/docs/concepts/configuration/configmap/) (ConfigMap as a volume; mounted ConfigMaps update, `subPath` mounts do not)
- Kubernetes docs: [Volumes: configMap](https://kubernetes.io/docs/concepts/storage/volumes/#configmap) and [subPath](https://kubernetes.io/docs/concepts/storage/volumes/#using-subpath)
- Kubernetes docs: [Debug Pods](https://kubernetes.io/docs/tasks/debug/debug-application/debug-pods/) and [Determine the reason for Pod failure](https://kubernetes.io/docs/tasks/debug/debug-application/determine-reason-pod-failure/) (previous-container logs, exit codes)
- Red Hat OpenShift Container Platform 4.18 documentation: [docs.redhat.com](https://docs.redhat.com/en/documentation/openshift_container_platform/4.18) (config maps; gathering data with `oc adm inspect` and `must-gather`; `oc debug node`)
- Image directory layout (`conf.modules.d`, `conf.d`) and the exact httpd error text are from my knowledge of RHEL's httpd packaging; I'll confirm both on the real image when I run it.
