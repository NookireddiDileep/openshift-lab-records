# RB-S46: PVC stuck in Pending (StorageClass name does not exist / no default class)

| Field | Value |
|---|---|
| **Scenario** | [S46](../scenarios/DO180-RCA-scenario-bank.md) |
| **Area** | Storage · StorageClass · PVC binding · events (Ch 5) |
| **Lab** | 🟢 own project: a PVC naming a StorageClass that does not exist; the fix needs only project-level rights (the default StorageClass is read with `oc get sc`, which any user can do) |
| **Status** | 📋 Ready to run (not yet run on my cluster) |
| **Time** | ~25–35 min (target time to root cause: 15 min) |

> A runbook is a **plan**, not a record. Once I've run it on my lab and captured real output, it becomes `rca/RCA-0NN-*.md` and this status becomes ✅ Done → RCA-0NN.
>
> **EX280 angle:** configuring and consuming persistent storage: StorageClasses, the default class, PVC binding modes, and reading events to find why a claim does not bind.
>
> All command output below is **typical output (illustrative)**, not captured from my cluster.

## 1. The ticket (as it would arrive)

| Field | Value |
|---|---|
| **Severity** | Sev 3 – a new internal service cannot start; no production traffic affected, no workaround for the new service |
| **Environment** | OpenShift 4.18, bare-metal/UPI-style platform, 3 control-plane + 3 workers, CSI-backed block StorageClass |
| **Time box** | **15 minutes to root cause** (set a timer; write the case explanation at the end) |

> "We deployed our new reporting service from the same manifests that worked on our other cluster. The pod has been Pending for 20 minutes and the claim says Pending too. There are no errors in the pod log because there is no log. Nothing is crashing, it just never starts."

- **Business impact:** the new reporting service cannot be released; the launch is blocked.
- **Customer already tried:** deleting and re-applying the manifests (same result), and scaling the node pool (the pod still did not schedule).

## 2. Reproduce safely (🟢)

Work only in my own project; objects are named `rca-s46-*`. Helpers are in [`scripts/runbooks/RB-S46/`](../scripts/runbooks/RB-S46/) and refuse to run in `default`, `openshift-*` or `kube-*`.

```bash
oc new-project rca-s46-lab         # or reuse my own lab project
oc get sc                          # note the names, which one is (default), and the binding mode
./scripts/runbooks/RB-S46/break.sh # PVC with storageClassName 'rca-s46-fast-ssd' + a pod that mounts it
```

By hand, the whole fault is one line copied from another cluster:

```yaml
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: rca-s46-data
spec:
  accessModes: [ReadWriteOnce]
  storageClassName: rca-s46-fast-ssd   # <-- exists on the other cluster, not on this one
  resources:
    requests:
      storage: 1Gi
```

A second variant to practise afterwards: a cluster with **no default StorageClass** and a PVC that omits `storageClassName`. I will not remove the default on a shared cluster; I only read about it and describe it in the interview.

## 3. What you'll see

```
$ oc get pvc,pods
NAME                                 STATUS    VOLUME   CAPACITY   ACCESS MODES   STORAGECLASS       AGE
persistentvolumeclaim/rca-s46-data   Pending                                      rca-s46-fast-ssd   4m

NAME                              READY   STATUS    RESTARTS   AGE
pod/rca-s46-app-5c9d7b8f4-q7hzn   0/1     Pending   0          4m

$ oc describe pvc rca-s46-data | tail -n 5
Events:
  Type     Reason              Age                From                         Message
  ----     ------              ----               ----                         -------
  Warning  ProvisioningFailed  8s (x14 over 4m)   persistentvolume-controller  storageclass.storage.k8s.io "rca-s46-fast-ssd" not found

$ oc describe pod rca-s46-app-5c9d7b8f4-q7hzn | tail -n 4
Events:
  Warning  FailedScheduling  4m  default-scheduler  0/6 nodes are available: pod has unbound immediate PersistentVolumeClaims. ...
```

Key observations:

- The pod is **`Pending`, not `ContainerCreating`**: it never got a node, because the scheduler cannot place a pod whose claim is not bound. That points at storage, not at the node or the image.
- There is **no log** (the container never existed), so the answer is in **events**, on the PVC first and then on the pod.
- Adding nodes did nothing: the problem is not capacity.
- The PVC event names the missing class exactly. A *different* event, `no persistent volumes available for this claim and no storage class is set`, appears when a claim names no class and the cluster has no default; that is the second variant of this ticket.

## 4. Triage, outside-in

### Collect data first

For a 15-minute case I stay inside the project and use events first. I only escalate to cluster data if the problem is not the claim itself.

| # | Artifact (command) | What it tells you | Where to look |
|---|---|---|---|
| 1 | `oc get pvc,pods` | Which object is stuck: the claim (`Pending`) and the pod (`Pending`). A pod `Pending` *because of* a claim is always a storage question. | `STATUS`, `STORAGECLASS` columns |
| 2 | `oc describe pvc <name>` | The controller's reason, in the Events block. This is the single most useful artifact for this case. | `Events:` at the bottom; `StorageClass:` and `Status:` at the top |
| 3 | `oc get events -n rca-s46-lab --sort-by=.lastTimestamp` | The same story in time order, plus the scheduler's `FailedScheduling` on the pod. | Last 10–15 lines |
| 4 | `oc get sc` and `oc get sc -o custom-columns=NAME:.metadata.name,PROVISIONER:.provisioner,BINDING:.volumeBindingMode,EXPAND:.allowVolumeExpansion` | Which classes exist, which is `(default)`, the provisioner and the binding mode. Tells me whether the requested class exists and what I can use instead. | `(default)` marker; `VOLUMEBINDINGMODE` |
| 5 | `oc get pvc <name> -o yaml` | The exact `storageClassName` requested (an empty string `""` is different from "not set"). | `spec.storageClassName`, `status.phase` |
| 6 | `oc get co` | Are `storage` and `csi-snapshot-controller` healthy? All `AVAILABLE=True`, `DEGRADED=False` rules out a cluster-wide storage problem. | `storage` row |
| 7 | `oc adm inspect ns/rca-s46-lab` | A namespace dump (PVC, pod, events) that I can attach to the case. | `inspect.local.*/namespaces/rca-s46-lab/core/persistentvolumeclaims.yaml`, `events.yaml` |
| 8 | **Only if the class exists but still does not bind (admin):** `oc get pods -n openshift-cluster-csi-drivers`, `oc logs` of the controller pod, `oc adm must-gather` | Provisioner crashed, back-end unreachable or credentials expired. Not step one: here the class does not exist at all. | `namespaces/openshift-cluster-csi-drivers/`, `cluster-scoped-resources/storage.k8s.io/storageclasses/` |
| 9 | **Node-level (not needed here):** `oc debug node/<node>` → `chroot /host` → `journalctl -u kubelet` / `-u crio` | I would reach for this only once the claim is Bound and the pod is stuck in `ContainerCreating` (mount or attach failure). For a `Pending` pod with an unbound claim, the node has not been involved yet, which is itself a useful negative. | n/a for this case |

### Triage steps

| # | Command | What it tells you |
|---|---|---|
| 1 | `oc get pods` | `Pending`, 0 restarts, no node assigned. Not an image or crash problem. |
| 2 | `oc describe pod <pod>` (Events) | `FailedScheduling … unbound immediate PersistentVolumeClaims`: the scheduler is waiting for the claim. |
| 3 | `oc get pvc` | `Pending`, with the `STORAGECLASS` column filled in. The claim is the real problem. |
| 4 | `oc describe pvc rca-s46-data` | `storageclass.storage.k8s.io "rca-s46-fast-ssd" not found`. Root cause visible in one line. |
| 5 | `oc get sc` | No class by that name; the available names (for example a `…-csi` class marked `(default)`). |
| 6 | `oc get sc <default> -o jsonpath='{.volumeBindingMode}'` | `Immediate` or `WaitForFirstConsumer`. With `WaitForFirstConsumer`, a **healthy** claim also shows `Pending` until a pod is scheduled (a different ticket, S48); here the event text says "not found", so this is not that. |
| 7 | `oc get pvc rca-s46-data -o jsonpath='{.spec.storageClassName}'` | Confirms the requested name character by character (typo, wrong case, class from another cluster). |

### Hypotheses table

| Hypothesis | How it is ruled in or out | Verdict here |
|---|---|---|
| **Requested StorageClass does not exist** (typo or manifest from another cluster) | `oc describe pvc` event `storageclass … not found`; name absent from `oc get sc` | **In** |
| No default StorageClass and the claim names none | Event `no persistent volumes available for this claim and no storage class is set`; `oc get sc` shows no `(default)`; `spec.storageClassName` empty | Out (the claim names a class) |
| `WaitForFirstConsumer` and no pod scheduled yet (normal) | Class exists with that binding mode; PVC event says `waiting for first consumer to be created before binding` | Out (class missing; a pod exists but cannot schedule) |
| Class exists but access mode not supported (for example RWX on a block class) | Provisioner error in the PVC event, class exists | Out (class missing) |
| Provisioner or back-end down | `oc get co storage`, CSI controller pods not running, `ProvisioningFailed` with a back-end error | Out (operators healthy, error is "not found") |
| Quota blocks the claim (`requests.storage`) | `exceeded quota` error on create; `oc describe quota` | Out (the claim was created) |
| Static PV expected but none matches | Class `""` / no class, `oc get pv` shows no `Available` volume that fits size and access mode | Out (dynamic class requested) |

## 5. Root cause(s)

The PVC asked for **a StorageClass name that does not exist on this cluster**. The manifests were copied from another cluster where `rca-s46-fast-ssd` is defined. Dynamic provisioning cannot start without a class, so the claim stayed `Pending`; the scheduler will not place a pod whose `Immediate`-mode claim is unbound, so the pod stayed `Pending` too, with no log.

Contributing causes:

1. The manifest hard-codes an environment-specific StorageClass name.
2. Nobody read the PVC event; the team looked at the pod and the nodes instead (and scaled the node pool).
3. No pre-deploy check that the class exists on the target cluster.
4. A `storageClassName` is **immutable** on an existing claim, so re-applying the same manifest could never help.

5 Whys: service not starting → pod Pending → claim unbound → class not found → manifest assumed an environment.

## 6. Fix

`spec.storageClassName` cannot be changed on an existing claim, so the **Pending claim is deleted and recreated** (safe because it was never bound and holds no data). Never do this to a Bound claim.

```bash
./scripts/runbooks/RB-S46/fix.sh
# by hand, the same thing:
oc get sc                                                    # pick the class: the (default) or a named one
oc get pvc rca-s46-data -o yaml > rca-s46-pvc-backup.yaml
oc scale deployment/rca-s46-app --replicas=0
oc delete pvc rca-s46-data
# recreate it WITHOUT storageClassName (the default class is applied at creation), or name a real class:
oc apply -f - <<'YAML'
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: rca-s46-data
spec:
  accessModes: [ReadWriteOnce]
  resources:
    requests:
      storage: 1Gi
YAML
oc scale deployment/rca-s46-app --replicas=1
```

Notes:

- **Leaving the field out** uses the default class; **setting `storageClassName: ""`** means "no dynamic provisioning, bind only to a PV with no class". They are not the same, and mixing them up is a classic cause of a claim that never binds.
- If the customer genuinely needs the class from the other cluster (for example a faster tier), the right fix is for a **cluster-admin to create that StorageClass**, not for me to rename it in the manifest. That is a change request, not a break-fix.
- If the cluster has no default class, a cluster-admin marks one with the annotation `storageclass.kubernetes.io/is-default-class: "true"`. Kubernetes can then pick up claims that were created without a class, but I still verify, not assume.

## 7. Verify

```bash
./scripts/runbooks/RB-S46/verify.sh
oc get pvc rca-s46-data           # STATUS Bound, STORAGECLASS = the default class
oc get pods                       # 1/1 Running
oc exec deploy/rca-s46-app -- tail -n 2 /data/heartbeat.log   # fresh timestamps
```

Typical output (illustrative):

```
>> PVC and pod
NAME           STATUS   VOLUME      CAPACITY   ACCESS MODES   STORAGECLASS      AGE
rca-s46-data   Bound    pvc-7c1e…   1Gi        RWO            <default-class>   40s
NAME                          READY   STATUS    RESTARTS   AGE
rca-s46-app-6f5b9c7d8-m2xkp   1/1     Running   0          35s
>> Last heartbeat written to the volume
2026-12-14T09:41:12Z
2026-12-14T09:41:17Z
>> OK
```

I also confirm that the data survives a pod restart (`oc delete pod …`, then `tail` again), because "Running" only proves the mount, not persistence.

## 8. Prevention (what would stop this happening again)

- **Do not hard-code StorageClass names** in shared manifests: omit the field, or make it a Kustomize/Helm value per environment.
- A **pre-deploy check** in the pipeline: `oc get sc <name>` (or a dry run in a staging project) before applying claims.
- Keep a **default StorageClass** on every cluster and document which class is for which workload tier.
- Train the team on the order of checks: **pod Pending → describe pod → describe PVC → `oc get sc`**, before touching nodes.
- Alert on claims stuck in `Pending` for more than a few minutes (kube-state-metrics `kube_persistentvolumeclaim_status_phase{phase="Pending"}`; in user projects this needs user-workload monitoring and my own rule).

## 9. Evidence to capture when I run it (for the RCA)

- [ ] `oc get sc` before the break (names, `(default)`, binding mode, provisioner).
- [ ] `oc get pvc,pods` showing both `Pending`, and `oc describe pvc` with the `not found` event.
- [ ] `oc describe pod` with the `FailedScheduling` message (exact text on my 4.x version).
- [ ] The `oc adm inspect ns/…` layout (`persistentvolumeclaims.yaml`, `events.yaml`).
- [ ] `oc get co` (negative evidence for the storage operators).
- [ ] The result of trying `oc patch pvc … storageClassName` (to show it is rejected as immutable) and the exact error.
- [ ] After the fix: `Bound`, the pod Running, and the heartbeat file surviving a pod delete.
- [ ] Time to root cause with the timer running, and which command gave it away.
- [ ] Optional, only if I have a lab cluster where changing defaults is allowed: what the event looks like with **no default class and no `storageClassName`**.

## 10. Interview: "Walk me through how you'd troubleshoot …" (a 60-second answer)

> "A pod is Pending and the claim is Pending. A Pending pod has no logs, so I go to events. `oc describe pod` says the scheduler is waiting for an unbound PVC, so I describe the PVC. The event says the StorageClass is not found. `oc get sc` confirms the name does not exist here, and I check which class is the default and its binding mode. Because `storageClassName` is immutable, I delete the Pending claim, which holds no data, and recreate it without the field so the default class is used, or with a real class name. Then I check it is Bound and the pod runs. Prevention is not hard-coding class names and checking that the class exists before deploying."

### 2-minute case explanation

> "The customer said their new reporting pod had been Pending for 20 minutes, and they had already scaled the node pool without any change. A Pending pod has no logs, so I did not start on the nodes. I ran `oc get pvc,pods` and saw that both the claim and the pod were Pending. `oc describe pod` showed the scheduler waiting for an unbound claim, and `oc describe pvc` gave the actual error: the StorageClass `rca-s46-fast-ssd` was not found. To rule out a platform problem I checked `oc get co` for the storage operators, which were healthy, and `oc get sc` showed the cluster had a different default class and no class of that name. I did not need node-level data here, because the pod had never reached a node; had the claim been Bound and the pod stuck in ContainerCreating, I would have used `oc debug node` with `journalctl -u kubelet` and `crio`. So the root cause was a manifest copied from another cluster that named a StorageClass which does not exist here. Since the field is immutable, the fix was to delete the unbound claim, which held no data, and recreate it with the default class; it bound within seconds and the pod started. For prevention, I recommended removing environment-specific class names from shared manifests, a pre-deploy check that the class exists, and an alert for claims that stay Pending."

**Panel follow-up 1: "The PVC is Pending but the StorageClass exists and there is no error. Is that broken?"**
Not necessarily. If the class uses `volumeBindingMode: WaitForFirstConsumer`, the claim stays Pending until a pod that uses it is scheduled; the event says it is waiting for the first consumer. I would check for a pod that references it, and only investigate further if a scheduled pod exists and the claim still does not bind.

**Panel follow-up 2: "Can you just edit the PVC and fix the class name in place?"**
No. `storageClassName` is immutable on an existing claim. If the claim is Pending and empty, I delete and recreate it. If it were Bound with data, I would not delete it; I would create a new claim in the right class and migrate the data, keeping the old PV until verified.

### Customer update (to post on the case)

> **Update:** The claim for the reporting service asks for a StorageClass named `rca-s46-fast-ssd`, which does not exist on this cluster, so it could not bind and the pod could not be scheduled. Adding nodes would not help.
> **Done:** I recreated the (empty) claim using this cluster's default StorageClass. It is Bound and the pod is Running.
> **Next steps:** Please remove the hard-coded class from the shared manifests, or tell us if you need the faster tier, which we would request as a separate change. I'll keep the case open until you confirm the service starts correctly.

## 11. Clean up

```bash
oc delete deployment rca-s46-app
oc delete pvc rca-s46-data
rm -f rca-s46-pvc-backup.yaml
# or, if the project was only for this: oc delete project rca-s46-lab
```

Check `oc get pv` afterwards to confirm no volume is left behind (with the default reclaim policy `Delete`, removing the claim removes the volume).

## Sources

- Red Hat knowledge base: [Provisioning a PVC in OpenShift does not work: "storageclass.storage.k8s.io not found"](https://access.redhat.com/node/3508821) and [no persistent volumes available for this claim and no storage class is set](https://access.redhat.com/node/7059910) (both event messages exist in OpenShift; I only confirmed the titles, not the full articles).
- Red Hat OpenShift Container Platform 4.18 documentation, Storage: [Dynamic provisioning](https://docs.redhat.com/en/documentation/openshift_container_platform/4.18/html/storage/dynamic-provisioning) (StorageClasses, default class annotation; page not opened this session, check the URL).
- Red Hat OpenShift Container Platform 4.18 documentation, Support: [Gathering data about your cluster](https://docs.redhat.com/en/documentation/openshift_container_platform/4.18/html/support/gathering-cluster-data) (`oc adm must-gather`, `oc adm inspect`, `sos report`).
- Kubernetes docs: [Persistent Volumes](https://kubernetes.io/docs/concepts/storage/persistent-volumes/) (`storageClassName` and the empty string, default class behaviour) and [Storage Classes](https://kubernetes.io/docs/concepts/storage/storage-classes/) (`volumeBindingMode`).
- Not verified against official docs, from my own working knowledge: the exact `FailedScheduling` wording on OpenShift 4.18, whether a Pending claim blocks deletion through the `pvc-protection` finalizer, and the behaviour of claims created before a default class existed. I'll replace these with what my cluster shows.
