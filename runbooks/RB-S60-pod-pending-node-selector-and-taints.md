# RB-S60: New pods stay Pending: `didn't match Pod's node affinity/selector` (nodeSelector with no matching node, taints without tolerations)

| Field | Value |
|---|---|
| **Scenario** | [S60](../scenarios/DO180-RCA-scenario-bank.md) |
| **Area** | Scheduling · node labels and taints · node-level Linux (Ch 6) |
| **Lab** | 🟢 own project (the node label and taint checks in section 4 need only read access to nodes; changing node labels or taints needs cluster-admin and is not part of the repro) |
| **Status** | 📋 Ready to run (not yet run on my cluster) |
| **Time** | ~30–40 min (target time to root cause: 15–20 min) |

> A runbook is a **plan**, not a record. Once I've run it on my lab and captured real output, it becomes `rca/RCA-0NN-*.md` and this status becomes ✅ Done → RCA-0NN.
>
> **EX280 angle:** scheduling control (node selectors, taints and tolerations, labels on nodes) and reading `oc describe pod` events are routine admin tasks. Telling "the scheduler said no" apart from "the pod was never created" ([S59](RB-S59-pod-pending-insufficient-cpu.md), [S64/S65](../scenarios/DO180-RCA-scenario-bank.md)) is the habit being practised.
>
> All command output below is **typical output (illustrative)**, not captured from my cluster.

## 1. The ticket (as it would arrive)

| Field | Value |
|---|---|
| **Severity** | Sev 3 – a new release cannot start, the old version is still serving; no data at risk |
| **Environment** | OpenShift 4.18, bare-metal/UPI-style platform, 3 control-plane + 3 workers, OVN-Kubernetes |
| **Time box** | **20 minutes to root cause** (set a timer; write the case explanation at the end) |

> "We moved our app to the new cluster and applied the same YAML we used on the old one. The Deployment says 0/2 and both pods have been Pending for 15 minutes. There are three workers and they look idle, so it can't be a lack of capacity. Nothing shows in the logs."

- **Business impact:** the migrated service is not running yet; the cutover planned for tonight is at risk.
- **Customer already tried:** deleted the pods (new ones are also Pending), scaled the Deployment to 1 (still Pending), checked that the workers are `Ready`.

## 2. Reproduce safely (🟢)

Work only in my own project; objects are named `rca-s60-*`. Helpers are in [`scripts/runbooks/RB-S60/`](../scripts/runbooks/RB-S60/) and refuse to run in `default`, `openshift-*` or `kube-*`. They never label or taint a node.

```bash
oc new-project rca-s60-lab        # or reuse my own lab project
./scripts/runbooks/RB-S60/break.sh         # 2-replica httpd Deployment with a nodeSelector no node satisfies
```

By hand, the mistake is a label that exists on the old cluster's nodes but not on this one:

```yaml
spec:
  template:
    spec:
      nodeSelector:
        disktype: nvme-rca     # <-- no node carries this label
```

Optional second variant (needs a lab where I may taint a node I own, never a shared cluster): taint one worker `dedicated=batch:NoSchedule` and remove the selector; pods without the toleration will avoid that node, which explains "only some nodes are used". Revert with `oc adm taint node <node> dedicated-`.

## 3. What you'll see

```
$ oc get pods -l app=rca-s60-web
NAME                           READY   STATUS    RESTARTS   AGE
rca-s60-web-6d8f7b9c5-8xk2p    0/1     Pending   0          6m
rca-s60-web-6d8f7b9c5-q4w7n    0/1     Pending   0          6m

$ oc get deploy rca-s60-web
NAME          READY   UP-TO-DATE   AVAILABLE   AGE
rca-s60-web   0/2     2            0           6m

$ oc describe pod rca-s60-web-6d8f7b9c5-8xk2p | tail -6
Events:
  Type     Reason            Age   From               Message
  ----     ------            ----  ----               -------
  Warning  FailedScheduling  6m    default-scheduler  0/6 nodes are available: 3 node(s) didn't match Pod's node affinity/selector, 3 node(s) had untolerated taint {node-role.kubernetes.io/master: }. preemption: 0/6 nodes are available: 6 Preemption is not helpful for scheduling.
```

Key observations:

- The pods **exist** and are `Pending`, so admission was fine (a quota or SCC problem would show `FailedCreate` on the ReplicaSet with **no pod**). The scheduler looked at every node and said no.
- The message is a **per-node tally** of why each node was rejected. Read it as a sum: here 3 control-plane nodes are out because of their taint, and 3 workers are out because of the selector. Idle workers do not matter if the pod is not allowed on them.
- Nothing is wrong with CPU or memory, so this is not [S59](RB-S59-pod-pending-insufficient-cpu.md) (`Insufficient cpu`). The pod has no node, so `oc logs` has nothing to show; that explains "nothing in the logs".

## 4. Triage, outside-in

### Collect data first

For a 20-minute case I collect small and targeted first. The scheduler's decision is recorded as an event, so most of what I need is one `describe` away.

| # | Artifact (command) | What it tells you | Where to look |
|---|---|---|---|
| 1 | `oc get co` | Is `kube-scheduler` (and `kube-apiserver`) healthy? If the scheduler operator is Degraded, pods would be Pending **without** a `FailedScheduling` event. Healthy operators plus an event with a reason points at this workload. | `kube-scheduler`, `kube-apiserver` rows |
| 2 | `oc describe pod <pod>` | The scheduler's verdict (`FailedScheduling`) with the per-node tally, plus the pod's own `Node-Selectors:` and `Tolerations:` lines. | `Node-Selectors:`, `Tolerations:`, `Events:` |
| 3 | `oc get events -n rca-s60-lab --sort-by=.lastTimestamp` | Whether the same warning repeats on every pod, and whether there is any other warning (image, quota). | Last 10–15 lines |
| 4 | `oc get nodes --show-labels` and `oc get nodes -o custom-columns=NAME:.metadata.name,TAINTS:.spec.taints[*].key` | Which labels the nodes really carry and which taints they have. This is the other half of the comparison. | Labels column; taint keys |
| 5 | `oc adm inspect ns/rca-s60-lab` | A namespace dump (Deployment, ReplicaSet, pods, events) I can attach to the case. | `inspect.local.*/namespaces/rca-s60-lab/` → `apps/deployments.yaml`, `core/pods.yaml`, `core/events.yaml` |
| 6 | `oc adm must-gather` | Only if several workloads are Pending or the scheduler operator is unhealthy. Large and slow, so not step one. | `namespaces/openshift-kube-scheduler/` (scheduler pod logs), `cluster-scoped-resources/core/nodes/` (labels, taints, `spec.unschedulable`, conditions) |
| 7 | **Node-level (optional, admin):** `oc debug node/<node>` → `chroot /host` → `systemctl status kubelet`, `journalctl -u kubelet --since "30 min ago"`, `cat /etc/kubernetes/kubelet.conf` | Whether the kubelet registered labels and taints on startup (kubelet `--node-labels` and `registerWithTaints` come from its config; the control-plane taint is applied by the Machine Config). Use `sos report` instead if a node itself looks sick. | kubelet journal around "Successfully registered node" |

### Triage steps

| # | Command | What it tells you |
|---|---|---|
| 1 | `oc get pods -l app=rca-s60-web -o wide` | `Pending`, and the `NODE` column is `<none>`: **no node was chosen**. Rules out image-pull, probe and crash problems, which all happen *after* scheduling. |
| 2 | `oc describe pod <pod>` | Read the `FailedScheduling` message as a tally. "didn't match Pod's node affinity/selector" = labels; "untolerated taint" = taints; "Insufficient cpu/memory" = capacity; "persistentvolumeclaim ... not found / unbound" = storage; "had volume node affinity conflict" = a PV pinned to a zone/node. |
| 3 | `oc get deploy rca-s60-web -o jsonpath='{.spec.template.spec.nodeSelector}{"\n"}{.spec.template.spec.affinity}{"\n"}{.spec.template.spec.tolerations}{"\n"}'` | What the pod **asks** for: the nodeSelector, any (anti-)affinity, any tolerations. |
| 4 | `oc get nodes -l disktype=nvme-rca` | **Empty result** = no node carries the selector's label. This is the decisive check. Try the other keys the Deployment uses too. |
| 5 | `oc get nodes --show-labels \| tr ',' '\n' \| grep -i disk` | Whether a *similar* label exists (typo, different value, different key). Compare exactly: keys and values are case-sensitive. |
| 6 | `oc get nodes -o json \| jq -r '.items[] \| [.metadata.name, ([.spec.taints[]? \| "\(.key)=\(.value // ""):\(.effect)"] \| join(","))] \| @tsv'` | Every node's taints. Workers normally have none; control-plane nodes carry `node-role.kubernetes.io/master:NoSchedule`. A worker with an unexpected taint explains "only some workers are used". |
| 7 | `oc get nodes` (look at `STATUS`) and `oc describe node <worker> \| grep -E 'Unschedulable\|Taints'` | `SchedulingDisabled` means the node is cordoned (`spec.unschedulable`); the event then says "node(s) were unschedulable". Rules cordon in or out. |
| 8 | `oc auth can-i get nodes` | If this says `no`, I cannot see labels as a developer. Then I ask the cluster admin for the label list (or for `oc adm inspect` of the nodes), and say so on the case. |

### Hypotheses table

| Hypothesis | How it is ruled in or out | Verdict here |
|---|---|---|
| Not enough CPU/memory | Event says `Insufficient cpu/memory`; `oc describe node` shows allocatable vs requests | Out (event names the selector) |
| Quota or LimitRange blocking creation | `FailedCreate` on the ReplicaSet and no pod. Here pods exist | Out |
| Taints without tolerations | Event says `untolerated taint`; compare node taints with the pod's tolerations | Partly in: control-plane nodes are *expected* to be excluded; workers have no taint |
| Node cordoned or NotReady | `oc get nodes` shows `SchedulingDisabled`/`NotReady`; event says `unschedulable` / `not-ready` taint | Out (all workers `Ready`, schedulable) |
| PVC unbound or volume node affinity conflict | Event mentions the PVC or `volume node affinity conflict` | Out (no volumes) |
| Scheduler operator unhealthy | `oc get co kube-scheduler` Degraded; Pending pods with **no** scheduling event | Out |
| **nodeSelector (label) matches no node** | `oc get nodes -l <key>=<value>` is empty; event counts the workers as "didn't match Pod's node affinity/selector" | **In** |

## 5. Root cause(s)

The Deployment's pod template has `nodeSelector: disktype=nvme-rca`, and **no node in this cluster has that label**. The scheduler filters nodes by labels, taints and capacity; every worker failed the label filter and the control-plane nodes failed the taint filter, so no node was feasible and the pods stay `Pending`. The workers are idle because the pod is not *allowed* there.

Contributing causes:

1. The manifest was copied from the old cluster, where an admin had labelled the nodes by hand; that label is a hidden dependency that is not in Git.
2. A `nodeSelector` is a hard requirement. Nothing warns at `apply` time that no node matches.
3. The customer looked for the reason in the application logs, but a pod that is not scheduled has no container and no logs.
4. Nobody owns node labels as configuration (they are not set by a MachineConfig or MachineSet in this cluster).

5 Whys: pods Pending → scheduler found no feasible node → selector has a label no node carries → the label existed only on the old cluster → node labels were applied by hand and never documented with the app.

## 6. Fix

Two valid fixes; which one depends on the intent.

**A. The workload does not really need that node type**: remove the selector (what the script does).

```bash
./scripts/runbooks/RB-S60/fix.sh
# by hand, the same thing (backup first):
oc get deployment rca-s60-web -o yaml > rca-s60-deploy-backup.yaml
oc patch deployment rca-s60-web --type=json -p '[{"op":"remove","path":"/spec/template/spec/nodeSelector"}]'
```

**B. The workload does need that node type** (for example fast disks): label the right nodes, which needs cluster-admin. The durable way is a MachineSet / MachineConfigPool label so it survives node replacement; a one-off `oc label node` is lost when the node is rebuilt.

```bash
oc label node <worker-1> disktype=nvme-rca        # admin only; note every change so it can be reverted
```

If a taint is the blocker instead, either add a matching **toleration** to the pod (when the node is meant for it) or remove the taint (`oc adm taint node <node> key:effect-`), and remember that a toleration only *permits* a node; combine it with a nodeSelector/affinity to *attract* the pod to it.

The pods are rescheduled within seconds; no pod restart is needed.

## 7. Verify

```bash
./scripts/runbooks/RB-S60/verify.sh               # selector empty, pods Running with a NODE, 2/2 Ready
oc get pods -l app=rca-s60-web -o wide
```

Typical output (illustrative):

```
>> nodeSelector in the pod template (empty after the fix)

>> Pods and the nodes they landed on
NAME                           READY   STATUS    RESTARTS   AGE   IP           NODE
rca-s60-web-5c7b9d6f8-2m9tz    1/1     Running   0          40s   10.0.0.31    worker-1.ocp.example.com
rca-s60-web-5c7b9d6f8-vh6c4    1/1     Running   0          40s   10.0.0.47    worker-2.ocp.example.com
>> OK: 2/2 replicas Ready
```

## 8. Prevention (what would stop this happening again)

- Keep node labels and taints as **code**: set them through MachineSets / MachineConfigPools (or a documented admin procedure), not by hand, and keep the list next to the app's requirements.
- Prefer **soft** preferences (`preferredDuringSchedulingIgnoredDuringExecution` node affinity) when a node type is "nice to have", so a missing label does not block the whole release.
- Add a **pre-deploy check** to the pipeline: `oc get nodes -l <selector> --no-headers | wc -l` must be greater than 0 before applying.
- Alert on pods `Pending` longer than 10 minutes (`kube_pod_status_phase{phase="Pending"}` in the monitoring stack), so the cause is found before the cutover window.
- Teach the team to start with `oc describe pod` when a pod is Pending: the scheduler's message already contains the answer.
- Review `nodeSelector`, `affinity` and `tolerations` as part of migration checklists between clusters.

## 9. Evidence to capture when I run it (for the RCA)

- [ ] `oc get pods -o wide` showing `Pending` and `NODE <none>`, and `oc get deploy` at `0/2`.
- [ ] The exact `FailedScheduling` message from `oc describe pod`, including the per-node tally (the node count and wording may differ from the illustration).
- [ ] `oc get nodes -l disktype=nvme-rca` returning nothing, and `oc get nodes --show-labels` for comparison.
- [ ] The node taints listing (control-plane taint key as shown on my cluster version).
- [ ] The Deployment's `nodeSelector` and the pod's `Node-Selectors:` / `Tolerations:` lines.
- [ ] `oc get co` (scheduler healthy) and `oc get events` to show the negative evidence.
- [ ] The layout of `oc adm inspect ns/…` and where the events file is inside it.
- [ ] After the fix: pods Running with real `NODE` values.
- [ ] How long it took to reach root cause with the timer running, and which step gave it away.

## 10. Interview: "Walk me through how you'd troubleshoot …" (a 60-second answer)

> "A pod is Pending. First I check whether it was scheduled: `oc get pods -o wide` shows no node. Then `oc describe pod` and I read the `FailedScheduling` event as a tally per node: selector, taint, capacity, volume, or cordon. Here it said the workers didn't match the node selector. I compare what the pod asks for, the `nodeSelector` in the Deployment, with what the nodes have, `oc get nodes -l key=value`, and it returns nothing. So the label doesn't exist. Depending on intent I either remove the selector or have an admin label the right nodes, through a MachineSet so it survives rebuilds. Then I check the pods get a node. Prevention is node labels managed as code, soft affinity where possible, and an alert on long-Pending pods."

### 2-minute case explanation

> "The customer's migrated app had two pods Pending for fifteen minutes on a cluster with idle workers. I first looked at `oc get co` to be sure the scheduler and API server operators were healthy, and then at `oc describe pod`. The pods had no node assigned and the scheduler had recorded a `FailedScheduling` event: three nodes didn't match the node affinity or selector, and three had an untolerated taint. The taints were the control-plane nodes, which is normal. For the workers I compared the Deployment's `nodeSelector`, `disktype=nvme-rca`, with `oc get nodes --show-labels`. No node had it, and `oc get nodes -l` returned nothing. On a node I could also confirm in the kubelet journal that the labels registered at startup do not include that one. So the root cause was a hard node selector copied from the old cluster, where an admin had labelled nodes by hand. With the customer's agreement that the workload did not need special disks, I removed the selector and both pods scheduled within seconds. For prevention I recommended managing node labels through MachineSets, using preferred rather than required affinity where it's only a preference, a pre-deploy check that the selector matches at least one node, and an alert on pods Pending for more than ten minutes."

**Panel follow-up 1: "What is the difference between a nodeSelector, node affinity and a toleration?"**
A `nodeSelector` is a simple hard label match. Node affinity is the richer version (operators like `In`/`NotIn`, and required or preferred). A toleration does not attract a pod anywhere: it only allows the pod onto nodes that carry a matching taint. To dedicate nodes you need both a taint (to repel others) and a selector or affinity (to attract your pods).

**Panel follow-up 2: "The pod is Pending but there is no FailedScheduling event. What now?"**
Check whether a scheduler is really processing it: `oc get co kube-scheduler`, the scheduler pod logs in `openshift-kube-scheduler`, and whether `spec.schedulerName` names a scheduler that doesn't exist (the pod then sits Pending silently). Also check that the pod really exists (a quota or SCC rejection shows `FailedCreate` on the ReplicaSet instead).

### Customer update (to post on the case)

> **Update:** Your pods were Pending because the Deployment requires nodes labelled `disktype=nvme-rca`, and no node in this cluster has that label. The workers were healthy and idle, but the scheduler is not allowed to use them.
> **Done:** With your confirmation I removed the node selector; both pods are now Running and Ready on separate workers.
> **Next steps:** If this workload needs fast disks, please tell us and we will label the right nodes through a MachineSet. We also recommend using preferred affinity and a pre-deploy check for node labels. I will keep the case open for 24 hours.

## 11. Clean up

```bash
oc delete deployment rca-s60-web
rm -f rca-s60-deploy-backup.yaml
# if I used the optional taint variant: oc adm taint node <node> dedicated-
# or, if the project was only for this: oc delete project rca-s60-lab
```

## Sources

- Kubernetes docs: [Assigning Pods to Nodes](https://kubernetes.io/docs/concepts/scheduling-eviction/assign-pod-node/) (nodeSelector, affinity) and [Taints and Tolerations](https://kubernetes.io/docs/concepts/scheduling-eviction/taint-and-toleration/).
- Red Hat OpenShift Container Platform 4.18 documentation: [docs.redhat.com](https://docs.redhat.com/en/documentation/openshift_container_platform/4.18) (nodes → controlling pod placement using node selectors and taints; support → gathering data with `oc adm must-gather` and `oc adm inspect`; nodes → `oc debug node` and `chroot /host`).
- The exact wording and node counts of the `FailedScheduling` message, and the control-plane taint key, depend on the Kubernetes/OpenShift version; I will confirm them on my cluster. The `must-gather` / `inspect` directory layout may differ slightly between versions.
