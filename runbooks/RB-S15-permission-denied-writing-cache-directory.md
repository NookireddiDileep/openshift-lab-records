# RB-S15: The app crashes writing its cache: "Permission denied" on a directory in the image (random UID, directory not writable for group 0)

| Field | Value |
|---|---|
| **Scenario** | [S15](../scenarios/DO180-RCA-scenario-bank.md) |
| **Area** | Pods · SCC (restricted-v2) · Image permissions · Node-level Linux (UID/GID, SELinux, CRI-O) |
| **Lab** | 🟢 own project (the node-level steps in section 4 need cluster-admin; I read them as a walkthrough if I don't have it) |
| **Status** | 📋 Ready to run (not yet run on my cluster) |
| **Time** | ~30 min · **target time to root cause: 20 min** |

> A runbook is a **plan**, not a record. Once I've run it on my lab and captured real output, it becomes `rca/RCA-0NN-*.md` and this status becomes ✅ Done → RCA-0NN.
>
> **EX280 angle:** security context constraints, why pods get a random UID from the project's range, and how to fix a workload with a least-privilege change (not by granting `anyuid`) are core EX280 topics.
>
> All command output below is **typical output (illustrative)**, not captured from my cluster.

## 1. The ticket (as it would arrive)

| Field | Value |
|---|---|
| **Case** | Support case drill (mock) |
| **Severity** | **Sev 3**: a migrated application cannot start in the new environment; the old environment still serves users |
| **Environment** | OpenShift Container Platform 4.18, bare-metal UPI, 3 control-plane + 3 worker nodes, RHCOS, OVN-Kubernetes. Application image built in-house, previously run on plain Docker hosts. |
| **Time box** | **20 min to root cause**, 30 min including the customer update. Start a timer. |

**Symptom, in the customer's words:**

> "We moved our service from a Docker host to OpenShift. The pod keeps restarting and the log says `Permission denied` when the app tries to create its cache directory under `/opt`. The same image works perfectly with `docker run`. The directory is definitely there and the permissions look fine to us."

**Business impact:** the migration cutover is blocked. No impact on existing users.

**What the customer already tried:** redeployed three times, ran `docker run` locally (works), and asked whether OpenShift has a "permissions bug" with their image. They have not changed any SCC settings.

## 2. Reproduce safely (🟢)

Work only in my own project; objects are named `rca-s15-*`. Helpers are in [`scripts/runbooks/RB-S15/`](../scripts/runbooks/RB-S15/) and refuse to run in `default`, `openshift-*` or `kube-*`.

```bash
oc new-project rca-s15-lab        # or reuse my own lab project
./scripts/runbooks/RB-S15/break.sh         # app that writes under /opt at start
```

The workload is a UBI minimal container whose start command is the "application":

```sh
echo "starting as uid=$(id -u) gid=$(id -g) groups=$(id -G)"
mkdir -p /opt/app-cache          # /opt is root:root 0755 in the image
echo warm > /opt/app-cache/cache.dat
exec sleep 3600
```

No special privileges are used. The restricted-v2 SCC (the default for ordinary users) runs the container with a UID taken from the project's range, and the group 0 (root group) as primary group. `/opt` is owned by `root:root` with mode `0755`, so neither the random UID nor group 0 may create anything in it.

## 3. What you'll see

```
$ oc get pods -l app=rca-s15-cache
NAME                             READY   STATUS             RESTARTS      AGE
rca-s15-cache-5c9d7b8f6d-t7k2m   0/1     CrashLoopBackOff   3 (28s ago)   90s

$ oc logs deploy/rca-s15-cache --previous
starting as uid=1000680000 gid=0 groups=0,1000680000
mkdir: cannot create directory '/opt/app-cache': Permission denied
```

Key observations:

- It is a **CrashLoopBackOff** with a log, so the container did start; this is not an image pull or scheduling problem. `--previous` shows the failed attempt, because the current container may be too young to have output.
- The log line (added by the app's start script) shows the **UID: a large number** such as `1000680000`, and `gid=0`. The customer's Docker run used UID 0 (or a UID defined in their Dockerfile), which is why it worked there.
- `Permission denied` here is plain Linux file permission (DAC), not a missing file, and not an OpenShift "block". That distinction decides the next steps.

## 4. Triage, outside-in

### Collect data first (before I change anything)

Goal: capture the failure, the identity the container really ran as, and what the project allowed. Time spent: about 5 minutes. This is a container-identity problem, so I start at the API and only use a node shell to confirm what the runtime applied.

| # | Artifact | Command | What it tells me / where to look |
|---|---|---|---|
| 1 | Targeted inspect of the project | `oc adm inspect ns/rca-s15-lab` | In the output folder: `namespaces/rca-s15-lab/pods/<pod>/<pod>.yaml` → `metadata.annotations."openshift.io/scc"` (which SCC admitted the pod), `spec.containers[].securityContext` (the UID that was injected), `status.containerStatuses[].lastState.terminated` (exit code, reason). `…/core/events.yaml` has `BackOff` events. `…/namespaces/rca-s15-lab/rca-s15-lab.yaml` (the namespace object) has the `openshift.io/sa.scc.*` range annotations. |
| 2 | Cluster health | `oc get co` | All `Available=True, Degraded=False` rules out a platform fault; this case is about one workload. |
| 3 | Pod log of the failed attempt | `oc logs <pod> --previous` | The exact failing path and error text: `Permission denied` (DAC) vs `Read-only file system` vs `No such file or directory`: three different problems. |
| 4 | Pod events | `oc describe pod <pod>` → Events, `Last State` | `Exit Code: 1` (the app's own failure), not `137`/`OOMKilled`. `BackOff` events only confirm the loop. |
| 5 | Identity and permissions from inside the same SCC | `oc debug deploy/rca-s15-cache` → `id`, `ls -ld /opt /opt/app-cache`, `touch /opt/x` | `oc debug` starts a copy of the pod with a shell and the **same** security context, so I can reproduce the exact error and see owner, group and mode. This is the quickest proof. |
| 6 | Node-level confirmation (needs admin; only if the API view is not enough) | `oc debug node/<node>` → `chroot /host` → `crictl ps -a --name app` then `crictl inspect <id> \| jq '.info.runtimeSpec.process.user'`; `journalctl -u crio --since "-15min"`; `journalctl -u kubelet --since "-15min"` | Shows the `uid`, `gid` and `additionalGids` CRI-O really passed to the container, and any runtime errors. `ps -eZ` for the process shows the SELinux label (`container_t` with an `s0:cNNN,cNNN` category pair), useful to rule out SELinux. |
| 7 | SELinux denials (needs admin) | in `chroot /host`: `ausearch -m avc -ts recent` (or `journalctl -t audit \| grep AVC`) | **No AVC** for the pod's label means the denial is ordinary file permissions. An AVC means a label problem, typically on a volume. |
| 8 | Full bundle, only if the platform is suspected | `oc adm must-gather` | In it: `cluster-scoped-resources/security.openshift.io/securitycontextconstraints/`, `namespaces/<ns>/…`. Heavy for one crash-looping pod; I would not run it here. |
| 9 | Node bundle (escalation only) | `oc debug node/<node>` → `chroot /host` → `toolbox` → `sos report` | OS-level evidence if several unrelated pods fail on one node. Not needed here. |

### Triage steps

| # | Command | What it tells you |
|---|---|---|
| 1 | `oc get pods -l app=rca-s15-cache` | `CrashLoopBackOff` with `RESTARTS` rising: the container starts and exits. Rules out pull, scheduling and probe problems at once. |
| 2 | `oc logs deploy/rca-s15-cache --previous` | `Permission denied` on a named path. The path is the lead. |
| 3 | `oc get pod <pod> -o jsonpath='{.metadata.annotations.openshift\.io/scc}{"\n"}'` | `restricted-v2`: the default, non-root SCC admitted the pod. If it said `anyuid` the story would differ. |
| 4 | `oc get pod <pod> -o jsonpath='{.spec.containers[0].securityContext}{"\n"}'` | `runAsUser: 1000680000` (injected at admission), `capabilities.drop: [ALL]`, `allowPrivilegeEscalation: false`. The platform chose the UID, not the image. |
| 5 | `oc get ns rca-s15-lab -o jsonpath='{.metadata.annotations.openshift\.io/sa\.scc\.uid-range}{"\n"}'` | `1000680000/10000`: the UID is inside the project's range. The same annotation family has `sa.scc.supplemental-groups` and `sa.scc.mcs`. |
| 6 | `oc debug deploy/rca-s15-cache -- ls -ld /opt` | `drwxr-xr-x root root`: others (and the group) have no write bit. The failure is explained without guessing. |
| 7 | `oc debug deploy/rca-s15-cache -- sh -c 'id; touch /opt/x'` | Same UID, same error, in a shell I control. Confirms the fault is the identity vs the directory mode, not the app code. |
| 8 | `oc get deploy rca-s15-cache -o yaml \| grep -nE 'runAsUser\|securityContext\|serviceAccountName\|volumeMounts'` | Whether anyone pinned `runAsUser: 0` (rejected under restricted-v2) or mounted a volume over the path. |
| 9 | `oc auth can-i use scc/anyuid --as=system:serviceaccount:rca-s15-lab:default` | `no`: confirms the pod is not allowed to run as root. Tells me not to expect a "run as root" quick fix, and not to grant one. |

**Hypotheses and how each is ruled in or out:**

| Hypothesis | Rule in | Rule out |
|---|---|---|
| **A. The image assumes root/a fixed UID; the directory is not writable for group 0** | `id` shows a large UID and `gid=0`; `ls -ld` shows `root:root 0755`; `touch` fails the same way in `oc debug` | The directory is `g+w` and group-owned by `0`, and the write still fails |
| B. SELinux label mismatch (usually on a mounted volume) | An AVC for `container_t` in the audit log; error appears only on a volume path | No AVC, and the failing path is on the image layer (as here) |
| C. Read-only root filesystem | Error text says `Read-only file system` | Text says `Permission denied` and the container's `readOnlyRootFilesystem` is not set |
| D. A volume (PVC/NFS) with wrong ownership or no `fsGroup` handling | The failing path is a mountpoint; `ls -ldZ` on it shows another owner or label | The path is not a mountpoint (compare with `oc get deploy -o yaml` volumeMounts) |
| E. A different SCC than expected was applied | The `openshift.io/scc` annotation is not `restricted-v2` | The annotation says `restricted-v2` |
| F. Wrong command/args or missing directory (not a permission problem) | Error is `No such file or directory` or the process exits 0 | Error is `Permission denied` on a path that exists |

## 5. Root cause(s)

The image expects to run as **root** (or as a UID fixed in the Dockerfile) and relies on being able to create `/opt/app-cache`. On OpenShift the default **restricted-v2 SCC** ignores the image's `USER` and starts the container with an **arbitrary UID from the project's range** (for example `1000680000`), with **group 0** as the primary group and all capabilities dropped. `/opt` is `root:root 0755`, so that identity has no write permission. Docker allowed it because the process was root.

Contributing causes:

1. The image was never tested with a random UID; the permissions were designed for one specific user.
2. Group 0 has no write access to the application's directories, although the OpenShift convention is that anything the app writes must be **group-owned by 0 and group-writable** (`chgrp -R 0 <dir> && chmod -R g=u <dir>`), since the random UID is not in `/etc/passwd` but is always in group 0.
3. The failure is logged by the app as `Permission denied` without printing the UID, so it looks like an OpenShift bug.
4. A tempting wrong fix is to grant `anyuid` to the ServiceAccount, which widens privileges for every pod using it (compare the audit scenario S24).

5 Whys: migration blocked → pod crash-looping → app cannot create `/opt/app-cache` → container runs as a random non-root UID → the image's directories are writable only by root → the image was built for "run as root" and never tested under restricted-v2.

## 6. Fix

**Permanent fix: in the image.** Make every path the application writes to group-owned by 0 and group-writable, and avoid hard-coded UIDs.

```dockerfile
# Containerfile (excerpt)
RUN mkdir -p /opt/app-cache \
 && chgrp -R 0 /opt/app-cache \
 && chmod -R g=u /opt/app-cache
USER 1001        # any non-root UID; OpenShift replaces it, and group 0 still applies
```

(`g=u` copies the owner permissions to the group, so whatever the owner can do, group 0 can do.)

**Workaround for the lab / quick unblock: give the app a writable volume.** An `emptyDir` is writable for the pod's group (OpenShift sets `fsGroup` from the project range), and the cache is disposable anyway.

```bash
./scripts/runbooks/RB-S15/fix.sh
# by hand, the same thing:
oc set volume deployment/rca-s15-cache --add --name=cache \
  --type=emptyDir --mount-path=/opt/app-cache
oc rollout status deployment/rca-s15-cache
```

If the data must survive restarts, use a PVC instead of an `emptyDir` (see [S50](../scenarios/DO180-RCA-scenario-bank.md) and [RCA-002](../rca/RCA-002-mysql-data-loss-no-persistent-storage.md)).

What I would **not** do:

- Grant `anyuid` or `privileged` to the ServiceAccount to "make it run as root". It works, but it removes the protection for every workload that uses that ServiceAccount.
- Set `runAsUser: 0` in the Deployment: restricted-v2 rejects it (`must be in the ranges`) and it does not fix the real defect.
- `chmod 777` in the image: it hides the ownership problem and is flagged by security scans.

## 7. Verify

```bash
./scripts/runbooks/RB-S15/verify.sh
oc logs deploy/rca-s15-cache                  # "cache written"
oc rsh deploy/rca-s15-cache ls -ld /opt/app-cache
```

Typical output (illustrative):

```
>> Pods (expect 1/1 Running, RESTARTS 0)
NAME                             READY   STATUS    RESTARTS   AGE
rca-s15-cache-7d6f8c5b9-q8w4n    1/1     Running   0          45s
>> UID range of the project and the UID the pod actually got
1000680000/10000
rca-s15-cache-7d6f8c5b9-q8w4n scc=restricted-v2 runAsUser=1000680000
>> Application log (expect 'cache written')
starting as uid=1000680000 gid=0 groups=0,1000680000
cache written
```

Key check: the SCC is **still `restricted-v2`** after the fix. The fix changed the workload, not the platform security.

## 8. Prevention (what would stop this happening again)

- **Build images for arbitrary UIDs:** group-0 ownership and `g=u` permissions on every writable path; no reliance on a particular UID or on a `/etc/passwd` entry; non-root `USER` in the Containerfile.
- **Test under the real policy before cutover:** run the image in a restricted project (or with `podman run --user 1000680000:0`) as a CI step, and use `oc debug` against the first deploy.
- **Prefer Red Hat's OpenShift-ready base images** (UBI-based images like the `ubi9/httpd-24` family are built for this) and keep writable data on volumes.
- **Keep SCC changes out of app teams' hands:** require review for any `oc adm policy add-scc-to-*`; periodically list who can use `anyuid` (`oc adm policy who-can use scc anyuid`).
- **Log the identity at start** (`id` in the entrypoint) so the next ticket states the UID in the first line.
- **Migration checklist item:** "runs as non-root with an arbitrary UID".

## 9. Evidence to capture when I run it (for the RCA)

- [ ] `oc get pods` showing `CrashLoopBackOff` and the restart count.
- [ ] `oc logs --previous` with the `uid=…, gid=0` line and the `Permission denied` message.
- [ ] The `openshift.io/scc` annotation and the injected `runAsUser` of the pod.
- [ ] The project's `openshift.io/sa.scc.uid-range` annotation (sanitised if needed) and the match with the pod UID.
- [ ] `oc debug deploy/…` output of `id` and `ls -ld /opt`.
- [ ] If I have admin: `crictl inspect` → `process.user` (uid/gid/additionalGids) and the `ausearch -m avc` result (no AVC expected), from `oc debug node` → `chroot /host`.
- [ ] Output after the fix, with the SCC still `restricted-v2`.
- [ ] Optional: build the image fix (Containerfile with `chgrp -R 0` / `chmod -R g=u`) with a BuildConfig or podman and note that it runs **without** the emptyDir.
- [ ] How long it took me to reach the root cause with the timer on.
- [ ] Any difference from the illustrative output above.

## 10. Interview: "Walk me through how you'd troubleshoot …" (a 60-second answer)

> "CrashLoopBackOff with `Permission denied` and 'it works with docker run' is a classic arbitrary-UID problem. I read the previous log to get the path, then check which SCC admitted the pod; it is `restricted-v2`, and the pod got a UID like 1000680000 from the project's range, with group 0. Then I look at the directory: `root:root 0755`, so neither that UID nor group 0 can write. I confirm it with `oc debug` on the same deployment, which gives me a shell with the same identity. On the node I could check what CRI-O actually passed with `crictl inspect` and rule out SELinux by looking for AVC denials. The proper fix is in the image: `chgrp -R 0` and `chmod -R g=u` on writable paths. The quick fix is an emptyDir or a PVC at that path. I would not grant `anyuid`; that widens privileges to fix a file mode."

### The 2-minute case explanation (to a senior support engineer)

- **Symptom:** a migrated service crash-looped with `Permission denied` creating a directory under `/opt`; the same image worked on a Docker host. No platform alarms.
- **Data collected:** a targeted `oc adm inspect` of the project, `oc get co` (healthy), the previous-container log, the pod's `openshift.io/scc` annotation and injected `runAsUser`, the namespace's UID range, and a shell from `oc debug` showing `id` and `ls -ld`. Node level, if needed: `crictl inspect` for uid/gid/additionalGids, `journalctl -u crio` and `-u kubelet`, and `ausearch -m avc` to rule out SELinux. No must-gather or sosreport was needed.
- **Root cause:** restricted-v2 starts the container with a random UID from the project range and group 0. The image's directory was `root:root 0755`, so the write was denied. Docker had run it as root, which hid the problem.
- **Fix:** workload-side, with the SCC unchanged: an `emptyDir` at the cache path to unblock now, and the permanent change in the image (`chgrp -R 0`, `chmod -R g=u`, non-root `USER`). No `anyuid` grant.
- **Prevention:** build and test images for arbitrary UIDs, a migration checklist item for non-root, review of any SCC grant, and logging the identity at startup.

**Follow-up questions a panel might ask:**

1. *"Why group 0 and not just a fixed UID?"* The UID is chosen per project at admission, so the image can't know it. The container's UID is not in `/etc/passwd`, but its primary group is always 0, so making directories group-0 and group-writable works for any UID the platform assigns. (Volumes also get the project's `fsGroup`, so they are group-writable without an image change.)
2. *"The customer insists on running as root. What do you tell them?"* Explain the risk, and first try to fix the image. If a vendor image truly needs it, create a dedicated ServiceAccount, grant it only the narrowest SCC that works (often `nonroot-v2` or a custom SCC, `anyuid` as the last resort), use it only for that Deployment, and record the exception. Never grant it to `default` or at project or cluster level.

### Customer update (to post on the case)

> **Update:** We found why the pod fails. OpenShift runs your container with a random non-root UID (here in the 1000680000 range, group 0), and `/opt` in your image is writable only by root. On Docker the process ran as root, so it worked. This is by design and not a platform fault.
> **Done:** to unblock you we mounted a writable volume at the cache path; the pod is now Running under the same restricted security policy. We did not grant any extra privileges.
> **Next:** please update the image so that the directories your app writes to are group-owned by 0 and group-writable (`chgrp -R 0 <dir> && chmod -R g=u <dir>`) and keep a non-root `USER`. We can review the Containerfile with you if helpful.

## 11. Clean up

```bash
oc delete deployment rca-s15-cache
# or, if the project was only for this: oc delete project rca-s15-lab
rm -rf inspect.local.*      # the oc adm inspect output, if I collected it
```

## Sources

- Red Hat OpenShift Container Platform 4.18 documentation, Authentication and authorization: [Managing security context constraints](https://docs.redhat.com/en/documentation/openshift_container_platform/4.18/html/authentication_and_authorization/managing-pod-security-policies) (restricted-v2, UID ranges from the project, `anyuid`)
- Red Hat Developer: [Adapting Docker and Kubernetes containers to run on Red Hat OpenShift Container Platform](https://developers.redhat.com/blog/2020/10/26/adapting-docker-and-kubernetes-containers-to-run-on-red-hat-openshift-container-platform) (arbitrary UID, group 0, `chgrp -R 0` / `chmod -R g=u`)
- Red Hat OpenShift Container Platform 4.18 documentation, Support: [Gathering data about your cluster](https://docs.redhat.com/en/documentation/openshift_container_platform/4.18/html/support/gathering-cluster-data) (`oc adm must-gather`, `oc adm inspect`, sosreport/toolbox)
- Kubernetes docs: [Debug Running Pods](https://kubernetes.io/docs/tasks/debug/debug-application/debug-running-pod/) and [Configure a Security Context for a Pod or Container](https://kubernetes.io/docs/tasks/configure-pod-container/security-context/) (`fsGroup`, `runAsUser`)
- The exact UID range, the `crictl inspect` JSON path, file names inside `oc adm inspect` output and the wording of the SCC rejection message are from my own working knowledge and vary by version; I'll replace them with what my cluster actually shows.
