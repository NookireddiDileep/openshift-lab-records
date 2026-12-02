# RB-S53: App crashes with "No space left on device" (PVC full, expand it)

| Field | Value |
|---|---|
| **Scenario** | [S53](../scenarios/DO180-RCA-scenario-bank.md) |
| **Area** | Storage · PVC expansion · monitoring · node-level Linux (Ch 5) |
| **Lab** | 🟡 partly reproducible: the break and the triage run in my own project; the **fix** only works if the StorageClass has `allowVolumeExpansion: true`, and the node-level step needs cluster-admin |
| **Status** | 📋 Ready to run (not yet run on my cluster) |
| **Time** | ~30–45 min (target time to root cause: 20 min) |

> A runbook is a **plan**, not a record. Once I've run it on my lab and captured real output, it becomes `rca/RCA-0NN-*.md` and this status becomes ✅ Done → RCA-0NN.
>
> **EX280 angle:** managing persistent storage (PVCs, StorageClasses, expanding a claim) and reading events and conditions to find out why a workload fails. Part of the habit is knowing which limit you hit: volume, inodes, ephemeral storage, or the node disk.
>
> All command output below is **typical output (illustrative)**, not captured from my cluster.

## 1. The ticket (as it would arrive)

| Field | Value |
|---|---|
| **Severity** | Sev 2 – an internal service is down and keeps restarting; no workaround, the rest of the cluster is fine |
| **Environment** | OpenShift 4.18, bare-metal/UPI-style platform, 3 control-plane + 3 workers, default StorageClass backed by a CSI driver (block, RWO) |
| **Time box** | **20 minutes to root cause** (set a timer; write the case explanation at the end) |

> "Our order-processing worker has been in CrashLoopBackOff since about 02:00. The log says 'No space left on device' but the node has plenty of free disk, we checked. It has run for months without a problem. We did not deploy anything this week."

- **Business impact:** queued orders are not being processed; the backlog grows every hour.
- **Customer already tried:** deleted the pod (it crashes again within seconds), restarted the node's kubelet through their admin, and confirmed the node root filesystem has free space.

## 2. Reproduce safely (🟡)

Work only in my own project; objects are named `rca-s53-*`. Helpers are in [`scripts/runbooks/RB-S53/`](../scripts/runbooks/RB-S53/) and refuse to run in `default`, `openshift-*` or `kube-*`.

```bash
oc new-project rca-s53-lab         # or reuse my own lab project
oc get sc                          # need a (default) StorageClass; note whether it allows expansion
oc get sc -o custom-columns=NAME:.metadata.name,EXPAND:.allowVolumeExpansion,BINDING:.volumeBindingMode
./scripts/runbooks/RB-S53/break.sh # 1Gi PVC + writer app + a runaway 2 GiB fill file
```

By hand, the story is a small claim, an app that appends to a log on it, and one file that grows without limit (think: debug logging switched on and never rotated):

```yaml
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: rca-s53-data
spec:
  accessModes: [ReadWriteOnce]
  resources:
    requests:
      storage: 1Gi        # <-- sized once and never revisited
```

If my StorageClass does **not** allow expansion, the break and the triage still work; in section 6 I practise the fallback path (new bigger PVC and copy) instead of the patch.

## 3. What you'll see

```
$ oc get pods -l app=rca-s53-writer
NAME                              READY   STATUS             RESTARTS      AGE
rca-s53-writer-6d8f7c9b5-xk2lp    0/1     CrashLoopBackOff   4 (30s ago)   3m

$ oc logs deploy/rca-s53-writer --previous
sh: line 2: /data/app.log: No space left on device
FATAL: cannot write /data/app.log

$ oc exec deploy/rca-s53-writer -- df -h /data      # while the container is between restarts
Filesystem      Size  Used Avail Use% Mounted on
/dev/sdb        974M  974M     0 100% /data

$ oc get pvc rca-s53-data
NAME           STATUS   VOLUME      CAPACITY   ACCESS MODES   STORAGECLASS   AGE
rca-s53-data   Bound    pvc-0a1b…   1Gi        RWO            <default-sc>   9m
```

Key observations:

- The **PVC is `Bound` and `1Gi`**: nothing is wrong with binding. "Bound" says nothing about how full it is, and `oc get pvc` never shows usage.
- The error comes **from the application's write syscall** (`ENOSPC`), so it appears in the app log, not in the events. Events often show only `BackOff restarting failed container`.
- The node root disk can be half empty: this is a **different filesystem** (the volume), so the customer's node check proved nothing.
- Exit code 1 here is the app's own `exit 1`. A real app may log the error and keep running while failing every request, so "CrashLoopBackOff" is not guaranteed.

## 4. Triage, outside-in

### Collect data first

For a 20-minute case I collect small and targeted, and escalate only if the problem is not in the project.

| # | Artifact (command) | What it tells you | Where to look |
|---|---|---|---|
| 1 | `oc get co` | Are the storage-related operators (`storage`, `csi-snapshot-controller`) and `monitoring` healthy? All `AVAILABLE=True`, `DEGRADED=False` rules out a cluster-wide storage problem and points back at this one claim. | `storage`, `monitoring` rows |
| 2 | `oc adm inspect ns/rca-s53-lab` | A namespace-scoped dump of pods, PVCs, events and pod logs that I can attach to the case. Much smaller than a must-gather. | `inspect.local.*/namespaces/rca-s53-lab/core/persistentvolumeclaims.yaml`, `events.yaml`, `pods/<pod>/<container>/…/logs/previous.log` |
| 3 | `oc get events -n rca-s53-lab --sort-by=.lastTimestamp` | Mount, attach and resize events. Here I expect only `BackOff`; if I saw `FailedMount` or `FailedAttachVolume` it would be a different case. | Last 10–15 lines |
| 4 | `oc logs deploy/rca-s53-writer --previous` | The exact error and which path failed (`ENOSPC` vs `EACCES` vs `EROFS` are three different problems). | The line before the exit |
| 5 | `oc get pvc,pv` and `oc get sc` | Capacity requested, StorageClass, and whether `allowVolumeExpansion` is true, which decides how I can fix it. | `CAPACITY`, `STORAGECLASS`; `ALLOWVOLUMEEXPANSION` |
| 6 | `oc exec` / `oc rsh` → `df -h`, `df -i`, `du -xh --max-depth=1 /data` | How full the volume is (blocks **and inodes**) and **what** is using the space. | `Use%` of the volume mount; the biggest directory/file |
| 7 | **Metrics (console → Observe → Metrics):** `kubelet_volume_stats_used_bytes`, `kubelet_volume_stats_capacity_bytes`, `kubelet_volume_stats_inodes_free` for the PVC | When the volume filled up and how fast it grew, so I can size the fix. Needs user-workload monitoring for user projects (see section 8). | Graph for `persistentvolumeclaim="rca-s53-data"` |
| 8 | `oc adm must-gather` | Only if several workloads or nodes are affected or the storage operators look unhealthy. Large and slow; not step one. | `cluster-scoped-resources/config.openshift.io/clusteroperators/storage.yaml`, `namespaces/openshift-cluster-csi-drivers/` |
| 9 | **Node-level (optional, admin):** `oc debug node/<node>` → `chroot /host` → `df -h`, `findmnt`, `journalctl -u kubelet`, `journalctl -u crio` | Proves the node root disk is fine and shows the volume as a **separate mount**. Use `sos report` instead when several pods on one node misbehave. | See "Node-level confirmation" below |

### Triage steps

| # | Command | What it tells you |
|---|---|---|
| 1 | `oc get pods -l app=rca-s53-writer` then `oc describe pod <pod>` | `CrashLoopBackOff`, restart count, `Last State: Terminated, Exit Code 1`. **Not** `OOMKilled` (137): this is not memory. The `Volumes:` section shows which PVC is mounted at which path. |
| 2 | `oc logs deploy/rca-s53-writer --previous` | `No space left on device` on a path under the mount: the write hit `ENOSPC`. |
| 3 | `oc get pvc rca-s53-data` | `Bound` and 1Gi: binding is fine; the claim is simply small. |
| 4 | `oc get sc <class> -o jsonpath='{.allowVolumeExpansion}'` | `true` means I can grow the claim in place. Empty/`false` means I need the fallback path. |
| 5 | `oc exec deploy/rca-s53-writer -- df -h /data` (container must be running; retry between restarts, or use `oc debug deploy/rca-s53-writer`, which starts a copy of the pod mounting the same claim) | `Use% 100%`: **blocks** are exhausted. |
| 6 | `oc exec … -- df -i /data` | `IUse%` low: inodes are fine. If `IUse%` were 100% with free blocks, the cause would be millions of tiny files, a different fix. |
| 7 | `oc exec … -- du -xh --max-depth=1 /data \| sort -h \| tail` | One file of ~1 GiB (`rca-s53-fill.bin`) dwarfs the application data. This is **what** filled it, which matters for prevention. |
| 8 | `oc get events` and `oc describe pvc rca-s53-data` | No resize conditions: nobody has tried to expand it yet. |

### Node-level confirmation (optional, needs cluster-admin)

This is the Linux view that separates "the node disk is full" from "this volume is full". It is the strongest "RHEL engineer" move for the interview.

```bash
oc get pod -l app=rca-s53-writer -o wide     # note the node and the pod UID
oc get pod -l app=rca-s53-writer -o jsonpath='{.items[0].metadata.uid}{"\n"}'
oc debug node/<worker-node>
sh-5.1# chroot /host
sh-5.1# df -h /var/lib/kubelet /var/lib/containers   # node filesystems: plenty of space
sh-5.1# findmnt | grep pvc-                          # the volume is its own mount
sh-5.1# df -h /var/lib/kubelet/pods/<pod-uid>/volumes/kubernetes.io~csi/<pv-name>/mount
sh-5.1# journalctl -u kubelet --since "30 min ago" | grep -iE 'volume|resize|space' | tail
```

Typical output (illustrative):

```
Filesystem      Size  Used Avail Use% Mounted on
/dev/sdc        120G   31G   89G  26% /var                       # node: fine
/dev/sdb        974M  974M     0 100% /var/lib/kubelet/pods/…/mount   # the volume: full
```

The node root and `/var` have lots of free space, while the volume device is full. `journalctl -u kubelet` and `-u crio` show only the container restart back-off, which is a useful negative: nothing node-level is wrong. The exact mount path depends on the CSI driver and OpenShift version; I'll check with `findmnt` on my cluster.

### Hypotheses table

| Hypothesis | How it is ruled in or out | Verdict here |
|---|---|---|
| Node root/`/var` disk full (`DiskPressure`) | `oc describe node` conditions; `df -h` on the node; other pods on the node unaffected, no `Evicted` pods | Out |
| Container ephemeral storage / `emptyDir` limit | Eviction message `ephemeral local storage usage exceeds…`; the failing path is **not** on a PVC mount | Out (path is on the PVC) |
| **Volume out of blocks** | `df -h` in the pod shows `Use% 100%` on the PVC mount; `kubelet_volume_stats_available_bytes` is 0 | **In** |
| Inodes exhausted | `df -i` shows `IUse% 100%` while `df -h` has free space | Out (inodes low) |
| Read-only or permission problem | Error text is `Read-only file system` / `Permission denied`, not `No space left` | Out (message is `ENOSPC`) |
| Storage backend or CSI problem | `FailedMount`/`FailedAttachVolume` events, degraded `storage` operator | Out (volume mounted fine) |
| Memory problem | `OOMKilled`, exit 137 | Out (exit 1) |

## 5. Root cause(s)

The **1 GiB volume ran out of blocks**. A single file (`rca-s53-fill.bin`, standing in for an unrotated debug or export file) consumed almost all of it, so the app's `write` returned `ENOSPC` and the app exited. Kubernetes saw only a container that exits non-zero, so it showed `CrashLoopBackOff`.

Contributing causes:

1. The claim was sized once for the data volume at launch and never reviewed.
2. Nothing limited or rotated the growing file (no logrotate, no retention, debug logging left on).
3. **No alert** on volume usage, so the first signal was an outage.
4. Nobody checked whether the StorageClass allowed expansion before the volume was needed.
5. The customer's node check was on the wrong filesystem: `oc get pvc` shows size, never usage.

5 Whys: orders stop → worker crash-loops → write fails with `ENOSPC` → volume 100% full → an unbounded file in a small fixed-size volume with no monitoring.

## 6. Fix

Two steps: **immediate relief** (free space) and **capacity** (expand the claim). Keep the data safe first.

```bash
./scripts/runbooks/RB-S53/fix.sh
# by hand, the same thing:
oc get pvc rca-s53-data -o yaml > rca-s53-pvc-backup.yaml
oc patch pvc rca-s53-data --type=merge -p '{"spec":{"resources":{"requests":{"storage":"2Gi"}}}}'
oc get pvc rca-s53-data -w          # CAPACITY changes to 2Gi when the resize finishes
oc describe pvc rca-s53-data        # Conditions: FileSystemResizePending until the filesystem is grown
```

Then remove the runaway file (with the owner's agreement; it is their data):

```bash
oc exec deploy/rca-s53-writer -- rm -f /data/rca-s53-fill.bin
```

Notes:

- A claim can only **grow**, never shrink, so pick the new size deliberately (data + growth + headroom), not "double it".
- With a CSI driver that supports online expansion the filesystem is grown while the pod runs; some drivers or versions need the pod restarted (`oc rollout restart deploy/…`) before the new size shows in `df`. `FileSystemResizePending` is the hint.
- If I need space **right now** and cannot wait for the resize, deleting or truncating the runaway file frees blocks immediately. If the container is crash-looping, run `oc debug deploy/rca-s53-writer` to get a shell with the volume mounted. For an RWO volume the debug pod must land on the same node, which is usually the case.
- **If the StorageClass does not allow expansion**, `oc patch` is rejected with an error like "only dynamically provisioned pvc can be resized and the storageclass that provisions the pvc must support resize". Options:
  1. A cluster-admin sets `allowVolumeExpansion: true` on the StorageClass (it can be changed on an existing class; the CSI driver must support resize).
  2. Create a bigger PVC, copy the data with a short-lived pod or `oc rsync`, point the Deployment at the new claim, keep the old PV until the data is verified.

## 7. Verify

```bash
./scripts/runbooks/RB-S53/verify.sh
oc get pvc rca-s53-data                                  # CAPACITY 2Gi, Bound
oc get pods -l app=rca-s53-writer                         # 1/1 Running, restarts no longer increasing
oc exec deploy/rca-s53-writer -- df -h /data              # Avail > 0, Use% well below 90
oc exec deploy/rca-s53-writer -- tail -n 3 /data/app.log  # fresh timestamps
```

Typical output (illustrative):

```
>> Space and inodes inside the pod
Filesystem      Size  Used Avail Use% Mounted on
/dev/sdb        1.9G   12M  1.9G   1% /data
>> Last lines of app.log
2026-12-02T10:41:02Z event processed
2026-12-02T10:41:04Z event processed
>> OK
```

I also watch it for a while (the customer's backlog should drain) and confirm the app has resumed normal write behaviour rather than just surviving one write.

## 8. Prevention (what would stop this happening again)

- **Alert on volume usage**: platform monitoring ships a `KubePersistentVolumeFillingUp` alert, but for user projects I need user-workload monitoring enabled and my own `PrometheusRule` on `kubelet_volume_stats_available_bytes` / `kubelet_volume_stats_capacity_bytes` (for example warn at 80%, page at 90%, and a predictive rule with `predict_linear`). I'll confirm what is enabled on my cluster.
- **Cap and rotate** what the application writes: log rotation, retention, no debug logging in production, and a size limit on exports.
- **Right-size with headroom** and review claim sizes at a regular capacity check.
- Choose a **StorageClass with `allowVolumeExpansion: true`** for anything stateful, and test an expansion once before it is needed.
- Use `df -h` **and** `df -i` as the first two commands when a customer says "no space left".
- Put the "volume vs ephemeral storage vs node disk" checklist in the on-call runbook.

## 9. Evidence to capture when I run it (for the RCA)

- [ ] `oc get sc` with the `allowVolumeExpansion` column, and which class my lab uses.
- [ ] `oc get pods` (CrashLoopBackOff) and `oc logs --previous` with the `ENOSPC` line, before the fix.
- [ ] `oc get pvc` showing `Bound` / `1Gi` (to show Bound is not "healthy").
- [ ] `df -h` and `df -i` inside the pod, and the `du` output that identifies the big file.
- [ ] `oc get co` and `oc get events` (negative evidence), and the layout of `oc adm inspect ns/…` with `persistentvolumeclaims.yaml`.
- [ ] If I have admin: the node-level `df -h` / `findmnt` showing the node disk fine and the volume mount full, plus the real mount path on my CSI driver.
- [ ] The metric graph `kubelet_volume_stats_available_bytes` falling to 0 (if user-workload monitoring is on).
- [ ] The `oc patch pvc` result, the `FileSystemResizePending` condition, and how long the resize took; whether the pod had to restart.
- [ ] If expansion is not allowed: the exact error message, and the result of the copy-to-a-new-PVC fallback.
- [ ] How long it took to reach root cause with the timer running, and which step gave it away.

## 10. Interview: "Walk me through how you'd troubleshoot …" (a 60-second answer)

> "A pod crash-loops and the log says 'No space left on device'. First I decide *which* filesystem: it is a path on a PVC mount, so not the node disk or ephemeral storage. I check `oc get sc` and `oc get pvc`, then `df -h` and `df -i` in the pod: blocks at 100%, inodes fine. `du` shows one huge file. I free space for immediate relief, then expand the claim with `oc patch pvc` if the StorageClass allows it, and check the `FileSystemResizePending` condition. If it does not allow expansion, I create a bigger PVC and copy the data over. Prevention is an alert on volume usage, log rotation and headroom in the sizing."

### 2-minute case explanation

> "The customer reported a worker in CrashLoopBackOff since 02:00 with 'No space left on device', and they had already checked that the node had free disk. I started with `oc get co` to rule out a cluster-wide storage problem, and took a targeted `oc adm inspect` of their namespace for the case. The previous-container log showed the write failing on a path under the PVC mount, so this was not the node disk or ephemeral storage. The PVC was Bound at 1Gi, so binding was fine, and the events showed only back-off. Inside the pod, `df -h` showed the volume at 100% and `df -i` showed inodes were fine, and `du` found a single file of about 1 GiB that was never rotated. On the node, I confirmed with `findmnt` and `df` that the volume is its own mount and is full, while the node filesystems had plenty of space; `journalctl -u kubelet` showed only the restart back-off. So the root cause was a small fixed-size volume filled by an unbounded file, with no alert. For the fix, I freed space with the owner's agreement and expanded the claim to 2Gi, since the StorageClass allows expansion, then checked `df` and the app log. For prevention, we recommended a usage alert at 80/90 percent, rotation and retention for that file, and regular sizing reviews."

**Panel follow-up 1: "The StorageClass doesn't allow expansion. Now what?"**
An admin can set `allowVolumeExpansion: true` on the class if the CSI driver supports resize, then I patch the PVC. If that is not possible, I create a larger PVC, copy the data with a short-lived pod or `oc rsync` while the app is stopped, switch the Deployment to the new claim, and keep the old PV until I verify the data.

**Panel follow-up 2: "How do you know it's this volume and not the node's disk or the pod's ephemeral storage?"**
Look at the failing path and the pod's volume list. A path on a PVC mount means the volume. Node `DiskPressure` shows in `oc describe node` and in `Evicted` pods, and ephemeral-storage overuse shows an eviction message about local storage. On the node, `findmnt` shows the volume as its own device, and `df` shows the node filesystems with free space.

### Customer update (to post on the case)

> **Update:** The worker was failing because its 1Gi data volume was 100% full. One file of about 1 GiB that is never rotated used up the space, so every write failed. The node disk was fine; the volume is a separate filesystem.
> **Done:** I removed the runaway file with your agreement and expanded the volume to 2Gi. The pod is Running and the backlog is draining.
> **Next steps:** Please add rotation or a size limit for that file, and an alert at 80% volume usage. I'll keep the case open for 24 hours to confirm the volume stays healthy.

## 11. Clean up

```bash
oc delete deployment rca-s53-writer
oc delete pvc rca-s53-data
rm -f rca-s53-pvc-backup.yaml
# or, if the project was only for this: oc delete project rca-s53-lab
```

Deleting the PVC also deletes the volume (for the default reclaim policy `Delete`), which is what I want for a lab. Check `oc get pv` afterwards to confirm nothing is left behind.

## Sources

- Red Hat OpenShift Container Platform 4.18 documentation: [Expanding persistent volumes](https://docs.redhat.com/ko/documentation/openshift_container_platform/4.18/html/storage/expanding-persistent-volumes) (growing a PVC, `allowVolumeExpansion`, resize conditions, which volume types support it).
- Red Hat OpenShift Container Platform 4.18 documentation, Support: [Gathering data about your cluster](https://docs.redhat.com/en/documentation/openshift_container_platform/4.18/html/support/gathering-cluster-data) (`oc adm must-gather`, `oc adm inspect`, `sos report` on RHCOS nodes).
- Red Hat OpenShift documentation, Monitoring: [Resolving the KubePersistentVolumeFillingUp alert](https://docs.redhat.com/ja/documentation/red_hat_openshift_service_on_aws/4/html/monitoring/resolving-the-kubepersistentvolumefillingup-alert-firing-for-prometheus_troubleshooting-monitoring-issues) (the alert exists for platform components; for user projects I add my own rule).
- Kubernetes docs: [Persistent Volumes](https://kubernetes.io/docs/concepts/storage/persistent-volumes/) (expanding a PVC, `FileSystemResizePending`) and [Node-pressure Eviction](https://kubernetes.io/docs/concepts/scheduling-eviction/node-pressure-eviction/) (to tell node disk pressure from a volume that is full).
- Not verified against official docs, from my own working knowledge: the exact mount path of a CSI volume under `/var/lib/kubelet/pods/…`, the exact wording of the resize error and `ENOSPC` messages, whether a pod restart is needed after expansion on my driver, and the `oc debug deploy/…` behaviour with an RWO volume. I'll replace these with what my cluster shows.
