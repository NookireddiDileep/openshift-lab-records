# RB-S59: The new pod has been Pending for 20 minutes (`Insufficient cpu`, requests larger than any node can offer)

| Field | Value |
|---|---|
| **Scenario** | [S59](../scenarios/DO180-RCA-scenario-bank.md) |
| **Area** | Scheduling · Resource requests · Node allocatable · Node-level Linux |
| **Lab** | 🟢 own project (the node-level steps in section 4 need cluster-admin; I read them as a walkthrough if I don't have it) |
| **Status** | 📋 Ready to run (not yet run on my cluster) |
| **Time** | ~30 min · **target time to root cause: 15 min** |

> A runbook is a **plan**, not a record. Once I've run it on my lab and captured real output, it becomes `rca/RCA-0NN-*.md` and this status becomes ✅ Done → RCA-0NN.
>
> **EX280 angle:** setting requests/limits with `oc set resources`, reading quota and LimitRange effects, and explaining why a pod is Pending are core resource-management skills.
>
> All command output below is **typical output (illustrative)**, not captured from my cluster.

## 1. The ticket (as it would arrive)

| Field | Value |
|---|---|
| **Case** | Support case drill (mock) |
| **Severity** | **Sev 3**: a new release cannot start; the old version still serves users, so no outage yet |
| **Environment** | OpenShift Container Platform 4.18, bare-metal UPI, 3 control-plane + 3 worker nodes (each 8 vCPU / 32 GiB), RHCOS, OVN-Kubernetes |
| **Time box** | **15 min to root cause**, 25 min including the customer update. Start a timer. |

**Symptom, in the customer's words:**

> "We deployed version 2 of our web service and the new pod has been Pending for 20 minutes. Nothing in the logs. The cluster looks idle, CPU is at maybe 10% on every node, so this makes no sense. It worked on our old cluster."

**Business impact:** the release is blocked; a security fix inside it is waiting. No user impact yet.

**What the customer already tried:** deleted the pod (a new one is Pending again), scaled the deployment down and up, checked `oc adm top nodes` (low usage), and asked whether the nodes need a reboot.

## 2. Reproduce safely (🟢)

Work only in my own project; objects are named `rca-s59-*`. Helpers are in [`scripts/runbooks/RB-S59/`](../scripts/runbooks/RB-S59/) and refuse to run in `default`, `openshift-*` or `kube-*`.

```bash
oc new-project rca-s59-lab        # or reuse my own lab project
./scripts/runbooks/RB-S59/break.sh         # Deployment with a CPU request of 100 cores
```

The workload is a plain UBI httpd container. The mistake is only in the resources (a `cpu: "100"` that was probably meant as `100m`):

```yaml
resources:
  requests: { cpu: "100", memory: 128Mi }   # 100 whole cores; no node has that
  limits:   { cpu: "100", memory: 256Mi }
```

Nothing is consumed on the cluster; the pod simply cannot be placed. If my project has a `ResourceQuota` or `LimitRange`, the result may differ (a quota or max limit gives `FailedCreate` on the ReplicaSet and **no pod at all**; see hypothesis C below).

## 3. What you'll see

```
$ oc get pods -l app=rca-s59-web
NAME                           READY   STATUS    RESTARTS   AGE
rca-s59-web-6d8f7c9b54-x2k9p   0/1     Pending   0          2m

$ oc describe pod rca-s59-web-6d8f7c9b54-x2k9p | grep -A6 Events
Events:
  Type     Reason            Age   From               Message
  ----     ------            ----  ----               -------
  Warning  FailedScheduling  2m    default-scheduler  0/6 nodes are available: 3 Insufficient cpu, 3 node(s) had untolerated taint {node-role.kubernetes.io/master: }. preemption: 0/6 nodes are available: 3 No preemption victims found for incoming pod, 3 Preemption is not helpful for scheduling.
```

Key observations:

- The pod is **Pending, not CrashLoopBackOff**: no container ever started, so there are no logs. `oc logs` is the wrong tool here; **events** are the right one.
- The message splits the nodes into groups. The 3 control-plane nodes are excluded by their taint (normal); the 3 workers fail on `Insufficient cpu`.
- The cluster looks idle because **the scheduler does not look at usage**. It adds up the *requests* of pods already on a node and compares that with the node's *allocatable*.

## 4. Triage, outside-in

### Collect data first (before I change anything)

Goal: capture the scheduler's own explanation and the node capacity picture. Time spent: about 4 minutes. A Pending pod is a **control-plane/scheduler** question first, so I don't open a node shell until the numbers say it is node-level.

| # | Artifact | Command | What it tells me / where to look |
|---|---|---|---|
| 1 | Targeted inspect of the project | `oc adm inspect ns/rca-s59-lab` | In the output folder: `namespaces/rca-s59-lab/pods/<pod>/<pod>.yaml` → `status.conditions` (`PodScheduled=False`, reason `Unschedulable`, with the scheduler message) and `spec…resources`. `…/core/events.yaml` has the `FailedScheduling` history. |
| 2 | Cluster health | `oc get co` | All `Available=True, Degraded=False` rules out a platform fault (for example a broken scheduler operator). |
| 3 | Events | `oc get events --sort-by=.lastTimestamp` | `FailedScheduling` with the node-by-node reason. This is the single most useful line in the case. |
| 4 | Node capacity vs requests | `oc describe node <worker>` → **Capacity / Allocatable / Allocated resources** | Allocatable cpu (for example `7500m` on an 8-vCPU node) and how much is already *requested* (`Allocated resources: cpu 3200m (42%)`). Shows what is free **for scheduling**. |
| 5 | Actual usage (for contrast) | `oc adm top nodes` | Low usage next to high requests is the "idle but full" paradox. Usage is not what the scheduler uses. |
| 6 | Node-level view (needs admin; only if the numbers look wrong, for example Allocatable much lower than expected) | `oc debug node/<node>` → `chroot /host` → `cat /etc/kubernetes/kubelet.conf` (look at `systemReserved`, `kubeReserved`, `evictionHard`) and `cat /etc/node-sizing.env` if present; `journalctl -u kubelet --since "-30min"` | Shows how much the **kubelet reserves** for the OS and itself before offering the rest to pods. That reserve explains why Allocatable < Capacity. `journalctl -u kubelet` confirms the node is healthy and not reporting pressure. |
| 7 | Full bundle, only if the scheduler itself is suspected | `oc adm must-gather` | In it: `cluster-scoped-resources/core/nodes/` (conditions, allocatable), `namespaces/openshift-kube-scheduler/` (scheduler pod logs). Too heavy for a plain Pending pod. |
| 8 | Node bundle (escalations only) | `oc debug node/<node>` → `chroot /host` → `toolbox` → `sos report` | OS-level evidence if a node's real memory/CPU doesn't match what the API reports. Not needed here. |

I would **not** run a must-gather or sosreport for this: the event already names the reason, and I only escalate if the data contradicts the event.

### Triage steps

| # | Command | What it tells you |
|---|---|---|
| 1 | `oc get pods -l app=rca-s59-web` | `Pending`, `0/1`, restarts 0: the pod was never placed. Rules out image pull and crash problems. |
| 2 | `oc describe pod <pod>` → Events | `FailedScheduling` and the reason per node group: `Insufficient cpu`, `Insufficient memory`, `didn't match Pod's node affinity/selector`, `untolerated taint`, `had volume node affinity conflict`. |
| 3 | `oc get deploy rca-s59-web -o jsonpath='{.spec.template.spec.containers[*].resources}{"\n"}'` | The CPU request in force: `100` cores. Compare with the biggest node's allocatable. |
| 4 | `oc get nodes -o custom-columns=NAME:.metadata.name,CPU:.status.allocatable.cpu,MEM:.status.allocatable.memory` | What each node can offer at most. A request above the largest value can **never** schedule, whatever the load. |
| 5 | `oc describe node <worker> \| sed -n '/Allocated resources/,/Events/p'` | Already requested on that node. If the request fits on an empty node but not on this one, the problem is **fragmentation or a busy cluster**, not a typo. |
| 6 | `oc get limitrange,resourcequota -n rca-s59-lab` | Whether a LimitRange injected the value (check `default`/`defaultRequest`) or a quota is involved. |
| 7 | `oc get nodes` and `oc describe node <worker> \| grep -A8 Conditions` | Workers `Ready`, no `MemoryPressure`/`DiskPressure`/`PIDPressure`; none `SchedulingDisabled` (cordoned). Rules out nodes removed from scheduling. |

**Hypotheses and how each is ruled in or out:**

| Hypothesis | Rule in | Rule out |
|---|---|---|
| **A. The request is bigger than any node's allocatable (typo or copied value)** | Event says `Insufficient cpu` on every schedulable node; requested cpu > the largest allocatable cpu | Request fits on an empty node |
| B. The cluster really is full of *requests* (over-reserved, low real usage) | Request fits an empty node, but each worker shows high `Allocated resources`; many pods with generous requests | Plenty of unrequested room on at least one node |
| C. A quota or LimitRange is the blocker | `FailedCreate` on the **ReplicaSet** with "exceeded quota" / "maximum cpu usage per Container", and **no pod exists** | A pod exists and is `Pending` with `FailedScheduling` (this is a scheduling problem, not an admission one). See [S64/S65](../scenarios/DO180-RCA-scenario-bank.md). |
| D. Placement constraints (nodeSelector, affinity, taints) | Event mentions `node affinity/selector` or `untolerated taint` for all workers | Event says `Insufficient cpu` for the workers |
| E. Nodes unavailable (cordoned, NotReady, MachineConfig update in progress) | `SchedulingDisabled` or `NotReady` in `oc get nodes` | All workers `Ready` and schedulable |
| F. Scheduler or control-plane fault | `oc get co kube-scheduler` degraded; no `FailedScheduling` event at all and pod has no node and no message | A clear `FailedScheduling` message exists (the scheduler is working) |

## 5. Root cause(s)

The Deployment asked for **100 CPU cores** per pod (`cpu: "100"`, almost certainly meant as `100m`). The scheduler places a pod only on a node whose **allocatable CPU minus the sum of already-requested CPU** is at least the pod's request. No worker has 100 cores, so every worker is filtered out with `Insufficient cpu`, and the pod stays Pending until the request changes. Real CPU usage is irrelevant, which is why the cluster looked idle.

Contributing causes:

1. A unit mix-up (cores vs millicores) went unnoticed because nothing validated the manifest.
2. Allocatable is lower than Capacity (the kubelet reserves some CPU and memory for the OS and itself), so even a request "equal to the node size" would not fit.
3. Only the Pending event shows the reason; teams look at logs, which don't exist for an unscheduled pod.
4. The old pod kept running, so the problem looked harmless until the release was needed.

5 Whys: release blocked → new pod Pending → scheduler found no node with 100 free CPU → request set to 100 cores → unit typo in the manifest → no review or policy checks request sizes.

## 6. Fix

Correct the request to match real need (measure it; in the lab I use small values).

```bash
./scripts/runbooks/RB-S59/fix.sh
# by hand, the same thing:
oc set resources deployment/rca-s59-web \
  --requests=cpu=100m,memory=128Mi --limits=cpu=500m,memory=256Mi
oc rollout status deployment/rca-s59-web
```

Notes:

- If hypothesis B had been true (the request is reasonable but the cluster is full of requests), the options are: lower over-generous requests of other workloads (check real usage with `oc adm top pods` and metrics), add a worker node (MachineSet scale-up on a platform that has one), or make room by removing unneeded workloads. I would not "fix" it by dropping the request to zero, because that changes the QoS class and the pod can be starved or evicted.
- Do not cordon, reboot or delete nodes: the nodes are healthy.
- Check the quota before raising anything (`oc describe quota`).

## 7. Verify

```bash
./scripts/runbooks/RB-S59/verify.sh
oc get pods -l app=rca-s59-web -o wide        # 1/1 Running, with a node assigned
oc describe node <that-node> | sed -n '/Allocated resources/,/Events/p'   # cpu requests include the new 100m
```

Typical output (illustrative):

```
>> Resources configured
{"limits":{"cpu":"500m","memory":"256Mi"},"requests":{"cpu":"100m","memory":"128Mi"}}
>> Pods (expect 1/1 Running; no Pending pods left)
NAME                           READY   STATUS    RESTARTS   AGE   IP           NODE
rca-s59-web-7b5c6d8f9-m4q2z    1/1     Running   0          40s   10.0.0.x     worker-1.ocp.example.com
```

## 8. Prevention (what would stop this happening again)

- **Review and validate resources in CI:** a policy check (for example a LimitRange `max`, or an admission policy) that rejects absurd requests before they reach the cluster.
- **LimitRange with `max` and defaults** per project, so one typo cannot ask for more than a sensible ceiling; a `ResourceQuota` to cap the project total.
- **Right-size from data:** base requests on observed usage, not guesses; review them after each release.
- **Alert on stuck pods:** Pending longer than 10 minutes (`kube_pod_status_phase{phase="Pending"}`) and `FailedScheduling` events, so the team hears about it from monitoring, not from the release deadline.
- **Capacity view:** watch requested vs allocatable per node (not just usage) and keep a buffer so a rolling update (surge pods) can always schedule.
- **Runbook note for on-call:** "Pending + no logs → read the event, then compare request with node allocatable."

## 9. Evidence to capture when I run it (for the RCA)

- [ ] `oc get pods` showing `Pending`, with age.
- [ ] `oc describe pod` Events with the exact `FailedScheduling` message (node names sanitised).
- [ ] The resources JSON before and after the fix.
- [ ] `oc get nodes -o custom-columns` output with allocatable CPU per node.
- [ ] `oc describe node` Capacity vs Allocatable vs Allocated resources for one worker.
- [ ] `oc adm top nodes` to show low usage next to the failure.
- [ ] If I have admin: `/etc/kubernetes/kubelet.conf` reserved settings (and `/etc/node-sizing.env` if it exists) from `oc debug node` → `chroot /host`, to tie Capacity − reserved = Allocatable.
- [ ] Experiment: set the request to a value just below the largest allocatable and compare the message (fits an empty node vs. busy one).
- [ ] How long it took me to reach the root cause with the timer on.
- [ ] Any difference from the illustrative output above.

## 10. Interview: "Walk me through how you'd troubleshoot …" (a 60-second answer)

> "A pod that stays Pending was never scheduled, so there are no logs; I go to the events. `oc describe pod` shows `FailedScheduling`, and the message tells me why per node: here `Insufficient cpu` on every worker, and the control-plane nodes excluded by taint. I compare the pod's CPU request with each node's allocatable: the request was 100 cores, the biggest node offers about 7.5. The cluster looked idle because the scheduler works from requests, not from real usage. I rule out quotas (those fail at the ReplicaSet with no pod), node selectors and taints, and cordoned or NotReady nodes. The fix is to correct the request, for example 100m, and watch the pod get scheduled. To prevent it: LimitRange max values, checks in CI, and an alert for pods Pending longer than ten minutes."

### The 2-minute case explanation (to a senior support engineer)

- **Symptom:** after a release the new pod stayed Pending for 20 minutes with no logs, while the cluster showed about 10% CPU usage. The old version still served users.
- **Data collected:** a targeted `oc adm inspect` of the project, `oc get co` (healthy), the `FailedScheduling` event, the Deployment's resources, per-node allocatable and allocated resources, and `oc adm top nodes` for contrast. I would only open a node shell (`oc debug node` → `chroot /host`, `journalctl -u kubelet`, kubelet reserved settings) if the allocatable numbers looked wrong; no must-gather or sosreport was needed.
- **Root cause:** the container requested 100 CPU cores (a `100` where `100m` was meant). The scheduler compares requests with allocatable, not usage, so no worker qualified and the pod stayed Pending with `Insufficient cpu`. Quota, taints, selectors and cordoned nodes were ruled out.
- **Fix:** set the request to 100m with a 500m limit, rolled out, and confirmed the pod was scheduled and Running.
- **Prevention:** LimitRange max and a ResourceQuota, a CI check on resource values, and an alert on pods Pending longer than ten minutes, plus monitoring requested-vs-allocatable capacity per node.

**Follow-up questions a panel might ask:**

1. *"Why is Allocatable lower than Capacity on a node?"* The kubelet subtracts reserved resources for the operating system and system daemons (`systemReserved`, `kubeReserved`) and, for memory, the hard eviction threshold. What is left is what pods can request. OpenShift can size the system reservation automatically from the node's size, so bigger nodes reserve more in absolute terms.
2. *"The pod is Pending and the event says Insufficient memory, but `oc adm top nodes` shows free memory. Why?"* The scheduler counts the *requested* memory of pods already on the node, not what is in use. Over-generous requests can fill a node on paper while real use is low. I'd check `Allocated resources` on the node and right-size the requests (or add capacity) instead of looking at usage graphs.

### Customer update (to post on the case)

> **Update:** We found why the new pod is Pending. Its Deployment requests 100 CPU cores per pod; the largest worker offers about 7.5 allocatable, so the scheduler cannot place it. The low CPU usage you see is not used by the scheduler, which works from requests.
> **Done:** we corrected the CPU request to 100m (limit 500m); the pod was scheduled and is Running. The nodes were healthy and no node action was needed.
> **Next:** please confirm the release works. We recommend a LimitRange with maximum values for the project and a check on resource values in your pipeline, plus an alert for pods Pending longer than ten minutes.

## 11. Clean up

```bash
oc delete deployment rca-s59-web
# or, if the project was only for this: oc delete project rca-s59-lab
rm -rf inspect.local.*      # the oc adm inspect output, if I collected it
```

## Sources

- Kubernetes docs: [Resource Management for Pods and Containers](https://kubernetes.io/docs/concepts/configuration/manage-resources-containers/) (the scheduler uses requests; CPU units such as `100m`)
- Kubernetes docs: [Reserve Compute Resources for System Daemons](https://kubernetes.io/docs/tasks/administer-cluster/reserve-compute-resources/) (Allocatable = Capacity − kube-reserved − system-reserved − eviction threshold)
- Kubernetes docs: [Troubleshooting Applications: Debugging Pods](https://kubernetes.io/docs/tasks/debug/debug-application/debug-pods/) (Pending pods and `FailedScheduling`)
- Red Hat OpenShift Container Platform 4.18 documentation, Nodes: [Allocating resources for nodes](https://docs.redhat.com/en/documentation/openshift_container_platform/4.18/html/nodes/nodes-nodes-resources-configuring) (automatic and manual system reservation)
- Red Hat OpenShift Container Platform 4.18 documentation, Support: [Gathering data about your cluster](https://docs.redhat.com/en/documentation/openshift_container_platform/4.18/html/support/gathering-cluster-data) (`oc adm must-gather`, `oc adm inspect`, sosreport/toolbox)
- The exact scheduler message wording, the `/etc/node-sizing.env` file name and its contents, and paths inside `oc adm inspect` output are from my own working knowledge and vary by version; I'll replace them with what my cluster actually shows.
