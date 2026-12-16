# CE-004 — OpenShift controllers from scratch

> **In one sentence:** a controller is a small program that never stops asking "does reality match what was written down?", and fixes the difference whenever it finds one. Every feature of OpenShift, from restarting a pod to upgrading the whole cluster, is a controller doing exactly this.

**Who this is for:** anyone, from complete beginners to engineers preparing for senior and architect roles. Sections 1–3 need no prior knowledge. Sections 4–8 are the engineering. Sections 9–11 are the lab, troubleshooting and architect view.

**Builds on:** [CE-003 – OpenShift objects from scratch](CE-003-openshift-objects-from-scratch.md) (what an object is) and the control-loop idea in [CE-001](CE-001-what-kubernetes-and-openshift-solve.md#the-one-idea-desired-state-and-control-loops). Which component runs where is in the [OpenShift architecture reference](../reference/openshift-architecture.md).

---

## 1. The idea in plain words

Think of the **thermostat** in a room.

- You set what you want: **22 °C**. That's the written-down wish.
- The thermostat **measures** the room: 19 °C.
- It **compares** the two: 3 degrees too cold.
- It **acts**: switches the heater on.
- Then it **measures again**, and again, forever. When the room reaches 22 °C it switches the heater off. If someone opens a window, it notices and switches it back on.

The thermostat never remembers "I already turned the heater on, so the job is done". It only cares about **the gap between the wish and reality, right now**. That's what makes it reliable.

An OpenShift controller is that thermostat:

| Thermostat | OpenShift controller |
| --- | --- |
| The setting (22 °C) | The object's **`spec`** (for example `replicas: 3`) |
| The room's real temperature | What actually exists (how many pods are running) |
| Measure → compare → act, forever | The **control loop**, also called **reconcile** |
| The display showing "19 °C, heating" | The object's **`status`**, which the controller writes |
| One thermostat per room | One controller per **kind** of object |

### Coming from RHEL?

You already know the idea. Controllers are the same pattern as tools you use, made continuous and automatic:

| RHEL world | OpenShift controller world |
| --- | --- |
| `systemd` with `Restart=always`, keeping one service up | A controller keeping every object true, cluster-wide |
| An Ansible playbook you re-run until it reports "ok, 0 changed" | A controller re-checks by itself, all the time, with no one pressing run |
| A cron job running an "ensure" script every 5 minutes | A controller reacts within moments to every change, plus regular re-checks |
| `systemctl status` | The object's `status` and **conditions** |
| `/var/log/messages` | **Events** on the object and the controller's own **logs** |

The big difference: on RHEL, *you* decide when to run the fix. On OpenShift, **nobody runs anything**. Hundreds of controllers are always running, each watching its own kind of object.

---

## 2. Two rules that explain almost everything

**Rule 1: controllers never talk to each other. They only read and write objects.**

The Deployment controller doesn't call the scheduler. The scheduler doesn't call the kubelet. Each one reads objects from the API server and writes objects back. The objects are the **shared noticeboard**, and every controller does its one job when it sees a notice it cares about.

```mermaid
flowchart TB
  API[("API server + etcd<br/>the shared noticeboard")]
  DC[Deployment controller] <-->|reads Deployments<br/>writes ReplicaSets| API
  RC[ReplicaSet controller] <-->|reads ReplicaSets<br/>writes Pods| API
  SCH[Scheduler] <-->|reads unscheduled Pods<br/>writes the chosen node| API
  KL[kubelet on each node] <-->|reads Pods for its node<br/>writes Pod status| API
  EP[EndpointSlice controller] <-->|reads Services + ready Pods<br/>writes EndpointSlices| API
```

That's why the whole system is so robust: any controller can restart at any time and simply pick up from what's on the noticeboard.

**Rule 2: controllers are level-triggered, not edge-triggered.**

- **Edge-triggered** = a doorbell. If you miss the ring, you miss the visitor.
- **Level-triggered** = a thermostat. It doesn't care what happened; it looks at **the current level** and fixes the gap.

Controllers are thermostats. If a controller was down for 10 minutes and missed 50 changes, it doesn't matter: when it comes back, it compares the current wish with the current reality and fixes the gap. This is the single most important design idea in Kubernetes.

---

## 3. Minute by minute: what happens after one command

You run:

```bash
oc create deployment web --image=registry.access.redhat.com/ubi9/httpd-24 --replicas=2
```

```mermaid
sequenceDiagram
  autonumber
  participant You as You (oc)
  participant API as API server + etcd
  participant DC as Deployment controller
  participant RC as ReplicaSet controller
  participant S as Scheduler
  participant K as kubelet (node)
  participant E as EndpointSlice controller
  You->>API: create Deployment web (replicas 2)
  API-->>You: "deployment.apps/web created" (only a record!)
  API-->>DC: watch event: new Deployment
  DC->>API: create ReplicaSet web-<hash> (replicas 2, owner = web)
  API-->>RC: watch event: new ReplicaSet
  RC->>API: create Pod 1 and Pod 2 (owner = ReplicaSet, nodeName empty)
  API-->>S: watch event: 2 pods with no node
  S->>API: bind each pod to the best-fitting node
  API-->>K: watch event: a pod is assigned to my node
  K->>K: pull image, create walls/meter/files/network, start container
  K->>API: pod status: Running, then Ready
  API-->>E: watch event: pod became Ready
  E->>API: add the pod IP to the Service's EndpointSlice (if a Service selects it)
  API-->>DC: watch event: ReplicaSet status changed
  DC->>API: Deployment status: 2 available, condition Available=True
```

| Step | What happens, in plain words | What you can see |
| --- | --- | --- |
| 1–2 | The API server checks you're allowed, validates the form and files it. **"Created" only means "filed"** | `oc get deploy web` → `0/2` at first |
| 3–4 | The Deployment controller sees a Deployment with no ReplicaSet and creates one, recording itself as the owner | `oc get rs` → `web-<hash>` |
| 5–6 | The ReplicaSet controller sees 0 of 2 pods and creates 2, with no node chosen yet | `oc get pods` → `Pending` |
| 7–8 | The scheduler picks a node for each pod and writes it into the pod | `oc get pods -o wide` → a node appears |
| 9–11 | The kubelet on that node starts the container (the Linux layers from [container internals](https://github.com/NookireddiDileep/kubernetes-labs/tree/main/06-container-internals)) and reports back | `ContainerCreating` → `Running` → `1/1` |
| 12–13 | Once a pod is Ready, the EndpointSlice controller adds it as a backend for any Service that selects it | `oc get endpoints <svc>` |
| 14–15 | The Deployment controller sees its ReplicaSet is complete and writes the Deployment's status | `oc get deploy web` → `2/2` |

Every arrow is a **write to the API server** followed by a **watch event** to the next controller. Nobody called anybody.

See the same story told by the controllers themselves:

```bash
oc get events --sort-by=.lastTimestamp | tail -15
```

You'll see `ScalingReplicaSet` (from the Deployment controller), `SuccessfulCreate` (ReplicaSet controller), `Scheduled` (scheduler), then `Pulling`, `Pulled`, `Created`, `Started` (kubelet). In `oc describe`, the **From** column names the controller that wrote each event.

---

## 4. Inside a controller: how it really works

Every controller, whether built into Kubernetes or written by a vendor as an operator, has the same five parts:

```mermaid
flowchart LR
  A[("API server")] -- "1. watch<br/>(a live stream of changes)" --> I["2. Informer + local cache<br/>a copy of the objects it cares about"]
  I -- "3. object key<br/>namespace/name" --> Q["Work queue<br/>duplicates merged"]
  Q --> R["4. Reconcile(key)<br/>compare spec vs reality<br/>act to close the gap"]
  R -- "5. write children / status" --> A
  R -- "error or not done yet:<br/>requeue with back-off" --> Q
```

| Part | Plain meaning | Why it exists |
| --- | --- | --- |
| **1. Watch** | A permanent subscription: "tell me whenever an object of this kind changes" | No polling. The controller hears about changes within moments |
| **2. Informer + cache** | The controller keeps its **own copy** of the objects it watches, kept fresh by the watch | Reading from memory is fast and saves the API server from millions of reads |
| **3. Work queue** | A to-do list of **object names**, not events. If 50 changes arrive for the same object, it's one entry | The controller handles each object once, with its **latest** state (level-triggered) |
| **4. Reconcile** | The core function: look at the object, look at reality, make one step towards the wish | It must be **idempotent**: running it twice changes nothing the second time |
| **5. Write and requeue** | Create, update or delete child objects; update `status`; if not finished, try again later with growing delays | Failures heal by themselves; nothing is "fire and forget" |

Controllers also re-check every object periodically, even with no changes. That catches anything the watch might have missed.

**The SME detail: the cache can be a moment old.** A controller decides based on its cached copy. If that copy is stale, its write is rejected (see section 6) and it simply tries again with fresh data. Correctness doesn't depend on the cache being perfect, only on never writing over newer data.

---

## 5. How a controller reports back: status, generation, conditions and events

You read a controller's work in four places.

**`generation` vs `observedGeneration`: "has the controller even seen my change?"**

| Field | Written by | Meaning |
| --- | --- | --- |
| `metadata.generation` | API server | Goes up by 1 every time **you** change the `spec` |
| `status.observedGeneration` | The controller | The last `generation` the controller has **acted on** |

If `observedGeneration` is lower than `generation`, the controller hasn't processed your latest change yet: it's busy, slow, stuck or down. Many people check `status` without checking this first and read an old answer.

`generation` counts **real** changes to the spec, not commands. Re-applying a value that's already set (for example running the same `oc set env` twice) changes nothing, so the generation doesn't move.

```bash
oc get deploy web -o jsonpath='{.metadata.generation} {.status.observedGeneration}{"\n"}'
```

**Conditions: short, standard verdicts**

| Object | Conditions | What to watch for |
| --- | --- | --- |
| Deployment | `Available`, `Progressing` | `Progressing=False` with reason `ProgressDeadlineExceeded`: the rollout made no progress for `progressDeadlineSeconds` (default 600) |
| Pod | `PodScheduled`, `Initialized`, `ContainersReady`, `Ready` | Which step it's stuck at |
| Node | `Ready`, `MemoryPressure`, `DiskPressure`, `PIDPressure` | Pressure conditions lead to evictions |
| ClusterOperator | `Available`, `Progressing`, `Degraded`, `Upgradeable` | `Degraded=True` means that part of the platform needs attention |

**Events: the controllers' diary**

Events are short-lived notes (kept for hours, not days) written by whichever controller did something: `ScalingReplicaSet`, `SuccessfulCreate`, `FailedCreate`, `FailedScheduling`, `BackOff`. They're the fastest way to see **which controller acted and what went wrong**.

**Logs: the controller's own story**

When events and status aren't enough, read the controller's logs. Built-in controllers run in `openshift-kube-controller-manager`; each operator runs in its own `openshift-*` namespace.

---

## 6. Ownership, adoption and clean-up

[CE-003](CE-003-openshift-objects-from-scratch.md#6-how-objects-connect) shows ownership as one of the three ways objects connect. Here's what controllers do with it.

**A controller marks what it creates.** Every ReplicaSet the Deployment controller creates carries an `ownerReference` pointing at the Deployment, with `controller: true`. That marker says "this one is mine; only I manage it".

**Adoption.** A ReplicaSet controller manages **every** pod that matches its selector and has no other controlling owner, not only the pods it created. Start a stray pod by hand with the right labels, and the ReplicaSet **adopts** it, then deletes a pod because it now has one too many.

**Clean-up: the garbage collector.** The garbage collector is itself a controller. When an owner is deleted, it deletes the children. You choose how with `--cascade`:

| `--cascade=` | What happens | When to use it |
| --- | --- | --- |
| `background` (default) | The owner is deleted at once; children are cleaned up afterwards | Normal deletes |
| `foreground` | Children are deleted first; the owner waits in "deleting" until they're gone | When something must not exist without its children |
| `orphan` | Only the owner is deleted; children stay, with the ownership removed | Replacing a parent without restarting its pods |

**Finalizers** are a controller saying "don't delete this yet; I have clean-up to do". The object gets a `deletionTimestamp` but stays until every finalizer is removed. If the controller responsible is gone or broken, the object waits forever: the classic **stuck in Terminating**. Removing a finalizer by hand skips that clean-up, so first find out which controller owns it and why it's stuck.

---

## 7. When controllers disagree

Many controllers, and many people, write to the same objects. Three mechanisms keep that safe, and one situation still causes real outages.

**1. Optimistic concurrency: no silent overwrites.** Every object has a `resourceVersion`. A write must be based on the latest version, otherwise it's rejected:

```text
Operation cannot be fulfilled on deployments.apps "web": the object has been modified;
please apply your changes to the latest version and try again
```

Controllers see this all the time; they simply re-read and retry. Humans see it when someone else edited the object while they had `oc edit` open.

**2. Field ownership (server-side apply).** The API server records **which manager last set each field** in `metadata.managedFields`. It's hidden by default:

```bash
oc get deploy web -o yaml --show-managed-fields | less
```

That's how you find out who keeps changing a field: you, `oc scale`, an HPA, Argo CD or an operator. Each entry carries a **manager**, an **operation** and a **time**, so it doubles as a timeline of every writer.

**3. One owner per object.** Only the controller named in `ownerReferences` with `controller: true` manages an object. Change a ReplicaSet that a Deployment owns, and the Deployment controller puts it back.

**What still goes wrong: fighting controllers.** Two writers that both believe they own the same field will undo each other forever:

| Fight | What you see | Fix |
| --- | --- | --- |
| An **HPA** scales a Deployment, while **GitOps** (Argo CD) keeps resetting `replicas` to the value in Git | Replicas flapping; Argo CD always "OutOfSync" | Leave `replicas` out of Git, or tell Argo CD to ignore that field |
| You edit a config an **operator** manages (anything in an `openshift-*` namespace) | Your change disappears within moments | Change the operator's own configuration object instead (for example the `IngressController`, not the router Deployment) |
| A person runs `oc scale` on a GitOps-managed app | The change is reverted at the next sync | Change Git, not the cluster |

Rule of thumb: **if a change "won't stick", something else owns that field.** Find it with `managedFields` and `ownerReferences`.

---

## 8. Where the controllers run in OpenShift, and who watches them

| Controller group | What it handles | Where it runs |
| --- | --- | --- |
| **kube-controller-manager** | Deployments, ReplicaSets, StatefulSets, DaemonSets, Jobs, garbage collection, namespaces, nodes, EndpointSlices, HPA, quotas, service accounts | `openshift-kube-controller-manager` (static pods on control-plane nodes) |
| **kube-scheduler** | Choosing a node for every new pod | `openshift-kube-scheduler` |
| **kubelet** | Running and reporting the pods on its own node | Every node, as a system service (not a pod) |
| **openshift-controller-manager** | Builds, image imports, image-change triggers, registry pull secrets | `openshift-controller-manager` |
| **route-controller-manager** | Turning Kubernetes Ingress objects into Routes | `openshift-route-controller-manager` |
| **Platform operators** | Each part of the platform itself (ingress, DNS, networking, monitoring, authentication, node configuration…) | One `openshift-*` namespace each |
| **Cluster Version Operator (CVO)** | Keeping every platform operator at the cluster's version; drives upgrades | `openshift-cluster-version` |

Details of each component: [OpenShift architecture](../reference/openshift-architecture.md).

### The full list: every controller, in plain words

**Inside kube-controller-manager** (one program, about 30 controllers; each can be switched on or off). OpenShift 4.19 runs the standard set with a few changes, from its own configuration:

```text
"controllers":["*", "-ttl", "-bootstrapsigner", "-tokencleaner", "selinux-warning-controller"]
```

`*` = every controller that's on by default; `-name` = switched off; a name without `-` = switched on although it's normally off.


| Controller | What it does, in plain words |
| --- | --- |
| **Workloads** | |
| `deployment` | Rolls a Deployment from one ReplicaSet to the next; keeps old ones for rollback |
| `replicaset` / `replicationcontroller` | Keeps exactly N matching pods: creates or deletes pods |
| `statefulset` | Pods with stable names and their own storage, started and stopped in order |
| `daemonset` | One pod on every (matching) node |
| `job` | Runs pods until a task completes the required number of times |
| `cronjob` | Creates a Job on a schedule |
| `ttl-after-finished` | Deletes finished Jobs after their time-to-live |
| `horizontal-pod-autoscaling` | Changes a workload's replica count from metrics (HPA) |
| `disruption` | Works out how many pods a PodDisruptionBudget still allows to be disrupted |
| **Clean-up and life cycle** | |
| `garbage-collector` | Deletes children whose owner is gone (cascading delete, section 6) |
| `namespace` | Empties a namespace being deleted, then removes it |
| `podgc` | Removes leftover pods: finished ones above a limit, and pods on nodes that no longer exist |
| **Nodes** | |
| `node-lifecycle` | Watches node heartbeats; marks a node `NotReady` / unreachable and taints it |
| `taint-eviction` | Evicts pods from tainted nodes once their tolerations run out |
| `node-ipam` | Gives each node a range of pod IP addresses (depends on the network plugin; OVN-Kubernetes does this itself) |
| `ttl` | Tells kubelets how long they may cache objects, based on cluster size. **Switched off on OpenShift** |
| **Networking** | |
| `endpointslice` | Builds the list of Ready pod IPs behind each Service |
| `endpoints` | The same, in the older `Endpoints` format |
| `endpointslice-mirroring` | Copies hand-made `Endpoints` into EndpointSlices |
| **Storage** | |
| `persistentvolume-binder` | Matches PVCs with PVs; asks the storage driver to create new volumes |
| `attachdetach` | Attaches volumes to the node a pod runs on, and detaches them afterwards |
| `persistentvolume-expander` | Grows a volume when its PVC asks for more space |
| `pvc-protection` / `pv-protection` | Stops a PVC or PV being deleted while it's still in use (they're finalizers) |
| `ephemeral-volume` | Creates a PVC for each pod that asks for a temporary volume |
| **Identity and security** | |
| `serviceaccount` | Creates the `default` ServiceAccount in every namespace |
| `serviceaccount-token` / `legacy-serviceaccount-token-cleaner` | Manages, and cleans up, old-style token Secrets |
| `root-ca-cert-publisher` | Puts the cluster's CA certificate (`kube-root-ca.crt`) in every namespace |
| `csrsigning` / `csrapproving` / `csrcleaner` | Signs, approves and tidies certificate requests (for example kubelet certificates) |
| `clusterrole-aggregation` | Builds the `admin`, `edit` and `view` roles from smaller pieces |
| `selinux-warning` | Warns when pods sharing a volume use different SELinux labels. **Off by default upstream, switched on by OpenShift** |
| `bootstrapsigner` / `tokencleaner` | Bootstrap tokens for joining new nodes. **Switched off on OpenShift**, which joins nodes its own way |
| **Quotas and devices** | |
| `resourcequota` | Counts usage against each ResourceQuota |
| `resourceclaim` | Dynamic Resource Allocation: hands devices such as GPUs to pods (newer versions) |

**Added by OpenShift**

| Controller | Where it runs | What it does |
| --- | --- | --- |
| **cluster-policy-controller** | Inside the kube-controller-manager pods | Gives every namespace its **UID and SELinux ranges** (the source of the random UIDs under the `restricted-v2` SCC); counts ClusterResourceQuotas; sets Pod Security labels on namespaces |
| **openshift-controller-manager** | `openshift-controller-manager` | Runs builds; imports images into ImageStreams; redeploys on image change (triggers); creates registry pull secrets for service accounts; DeploymentConfigs (deprecated); template instances; wakes idled apps on traffic |
| **route-controller-manager** | `openshift-route-controller-manager` | Turns Kubernetes `Ingress` objects into Routes |
| **kube-scheduler** | `openshift-kube-scheduler` | Binds every new pod to a node |

**On every node** (agents that run the same loop for their own node):

| Agent | What it reconciles |
| --- | --- |
| **kubelet** | The pods assigned to its node: starts containers through CRI-O, runs probes, restarts, evicts under pressure, reports status |
| **ovnkube-node** (OVN-Kubernetes) | The node's pod networking: interfaces, routes, Services, NetworkPolicies |
| **machine-config-daemon** | The node's operating-system configuration, from MachineConfigs (and reboots the node when needed) |

**The 34 cluster operators** (from `oc get co` on an OpenShift 4.19 cluster):

| Area | Operators, and what each one keeps running |
| --- | --- |
| **Control plane** | `kube-apiserver`, `openshift-apiserver` (OpenShift's own types: routes, builds, projects), `kube-controller-manager`, `kube-scheduler`, `openshift-controller-manager`, `etcd` (the database, its members and certificates), `kube-storage-version-migrator` (rewrites stored objects to newer API versions) |
| **Nodes and machines** | `machine-config` (node OS configuration and updates), `machine-api` (creates and deletes machines), `machine-approver` (approves new nodes' certificate requests), `control-plane-machine-set`, `cluster-autoscaler`, `node-tuning` (tuned profiles), `baremetal` |
| **Networking** | `network` (OVN-Kubernetes), `dns` (cluster DNS), `ingress` (the routers) |
| **Security and identity** | `authentication` (the OAuth login server), `service-ca` (certificates for internal services), `cloud-credential` |
| **Storage** | `storage` (storage drivers and default StorageClass), `csi-snapshot-controller` (volume snapshots), `image-registry` (the internal registry) |
| **Cloud** | `cloud-controller-manager` (cloud integration: nodes, load balancers) |
| **Add-on software** | `olm` (OLM v1), `operator-lifecycle-manager`, `operator-lifecycle-manager-catalog`, `operator-lifecycle-manager-packageserver`, `marketplace` (OperatorHub catalogs) |
| **Everything else** | `config-operator` (cluster-wide configuration types), `console`, `monitoring` (Prometheus and Alertmanager), `insights` (health reports to Red Hat), `openshift-samples` (sample images and templates) |

See them on your own cluster:

```bash
oc get co                                                                      # every cluster operator
oc get cm config -n openshift-kube-controller-manager -o jsonpath='{.data.config\.yaml}' | tr ',' '\n' | grep -i -A6 controllers   # which controllers are switched on or off
```

**Leader election: three copies, one in charge.** The control plane runs each controller on all three control-plane nodes, but only **one copy is active** at a time. The active copy keeps renewing a **Lease** object; if it stops (node down, crash), another copy takes the lease after a few seconds and carries on. Because controllers are level-triggered (section 2), the new leader needs no hand-over: it just reads the noticeboard.

```bash
oc get lease -A | grep -i -E 'controller|scheduler'
```

On OpenShift 4.19, the kube-controller-manager's lease is `kube-system/kube-controller-manager` and the scheduler's is `openshift-kube-scheduler/kube-scheduler`; the **HOLDER** column names the control-plane node currently in charge. Every OpenShift and add-on operator has a lease of its own.

**What happens if the controllers stop?** Running pods **keep running**: the kubelet keeps the containers up. But nothing heals, scales, schedules or rolls out until a controller is back. Stopped controllers are a quiet failure: everything looks fine until something needs to change.

### Operators: controllers for new kinds of objects

An **operator** = a **new object type** (a CustomResourceDefinition) **+ a controller that understands it**. Think of hiring a specialist technician who knows a new kind of form, for example "a PostgreSQL cluster with 3 members and nightly backups".

OpenShift itself is built this way:

- The **CVO** reads one object, `ClusterVersion`, and makes sure every **cluster operator** (34 on an OpenShift 4.19 cluster) runs at that version.
- Each cluster operator reconciles one part of the platform and reports **`Available / Progressing / Degraded`**.
- Add-on operators (GitOps, logging, storage) are installed through **OLM**: a `Subscription` leads to an `InstallPlan`, which installs a `ClusterServiceVersion` (the operator itself).

```bash
oc get clusterversion
oc get co                                     # every platform operator and its health
oc describe co <name>                         # the conditions explain a Degraded operator
```

---

## 9. Try it yourself

Use a test project on a lab cluster (CRC, a sandbox or a training cluster). Keep a second terminal open running `oc get pods -w` to watch the controllers work live.

```bash
oc new-project ctrl-lab
oc create deployment web --image=registry.access.redhat.com/ubi9/httpd-24 --replicas=2
oc rollout status deploy/web
```

**E1. Self-healing: delete a pod**

```bash
oc delete $(oc get pod -l app=web -o name | head -1) --wait=false
oc get pods -w                     # a replacement appears almost at once
```

The ReplicaSet controller saw 1 of 2 and created a pod. Nobody asked it to.

**E2. Read the controllers' diary**

```bash
oc get events --sort-by=.lastTimestamp | tail -12
oc describe rs -l app=web | sed -n '/Events/,$p'
```

Find `ScalingReplicaSet`, `SuccessfulCreate`, `Scheduled`, `Started`, and note the **From** column.

**E3. Fight a controller, and lose**

```bash
RS=$(oc get rs -l app=web -o name | head -1)
oc scale $RS --replicas=5
oc get rs -l app=web -w            # climbs to 5, then the Deployment controller puts it back to 2
```

The ReplicaSet is owned by the Deployment, so the Deployment's `replicas: 2` wins.

**E4. Has the controller seen my change?**

```bash
oc get deploy web -o jsonpath='{.metadata.generation} {.status.observedGeneration}{"\n"}'
oc set env deploy/web DEMO=1
oc get deploy web -o jsonpath='{.metadata.generation} {.status.observedGeneration}{"\n"}'
oc get rs -l app=web               # a new ReplicaSet for the new template; the old one at 0, kept for rollback
```

**E5. A rollout that can't finish**

```bash
oc patch deploy web -p '{"spec":{"progressDeadlineSeconds":60}}'
oc set image deploy/web httpd-24=registry.access.redhat.com/ubi9/httpd-24:does-not-exist
oc get pods                        # new pod in ImagePullBackOff; the old pods keep serving
sleep 75; oc get deploy web -o jsonpath='{range .status.conditions[*]}{.type}={.status} {.reason}{"\n"}{end}'
oc rollout undo deploy/web
```

After 60 seconds without progress, `Progressing=False` with reason `ProgressDeadlineExceeded`. The rolling update never took the old pods away, so the app stayed up.

**E6. The error is on the child, not the parent**

```bash
oc create quota pods-limit --hard=pods=2
oc scale deploy/web --replicas=4
oc get deploy web                  # stuck at 2/4
oc describe deploy web | grep -i -A4 conditions
oc describe rs -l app=web | grep -i -A2 failedcreate
oc delete quota pods-limit
oc scale deploy/web --replicas=2
```

The Deployment only shows a summary: `ReplicaFailure=True FailedCreate`. The **reason** (`exceeded quota`) is only in the **ReplicaSet's** events, because the ReplicaSet controller is the one that was refused. Security denials (SCC) show up the same way. **The parent tells you *that* it failed; the child tells you *why*.**

**E7. Orphan and adopt**

```bash
oc scale deploy/web --replicas=2
oc delete deploy web --cascade=orphan
oc get rs,pods -l app=web          # the ReplicaSet and pods are still running
oc get rs -l app=web -o jsonpath='{.items[*].metadata.ownerReferences}{"\n"}'   # empty: no owner now
oc create deployment web --image=registry.access.redhat.com/ubi9/httpd-24 --replicas=2
oc get rs -l app=web -o jsonpath='{.items[*].metadata.ownerReferences[*].kind}{"\n"}'
```

The orphaned ReplicaSets and pods keep running with no owner. The new Deployment **adopts every ReplicaSet its selector matches**, then reconciles them to **its own** template. If an existing ReplicaSet has the same template (same `pod-template-hash`), it's reused; if not, a rolling update starts. To recreate a parent without touching its pods, its template must match theirs exactly.

**E8. A finalizer holding a delete**

```bash
oc create configmap hold --from-literal=a=b
oc patch configmap hold --type=merge -p '{"metadata":{"finalizers":["example.com/cleanup"]}}'
oc delete configmap hold --wait=false
oc get configmap hold -o jsonpath='{.metadata.deletionTimestamp}{"\n"}'    # set, but the object is still there
oc patch configmap hold --type=merge -p '{"metadata":{"finalizers":null}}'  # no controller owns this finalizer, so remove it
oc get configmap hold              # now gone
```

**E9. The platform's own controllers**

```bash
oc get co
oc get lease -A | grep -i -E 'controller|scheduler'
oc get pods -n openshift-kube-controller-manager
```

**Clean up**

```bash
oc delete project ctrl-lab
```

### My lab results (OpenShift 4.19, multi-node lab cluster)

All nine experiments, run on a real cluster. What each one showed, and the detail that's easy to miss:

| # | Result | The detail worth noticing |
| --- | --- | --- |
| E1 | Deleted pod replaced; `Pending` → `Running` in **about 3 s** | The replacement was created **in the same second** the old pod started terminating: a terminating pod no longer counts. The old pod ended as `Completed`: httpd exited cleanly on SIGTERM. Three `Pending` lines = three writes (created → node chosen → picked up by the kubelet) |
| E2 | Events from `replicaset-controller`, `default-scheduler`, `kubelet` | `AddedInterface … from ovn-kubernetes` shows the network plugin wiring the pod. The image had no tag, so the pull policy was `Always`: the replacement pulled again (2.2 s instead of 21 s, layers cached), so pods can't start if the registry is down |
| E3 | ReplicaSet scaled to 5, back to 2 before the watch even started | The ReplicaSet's events show it **created 3 pods and deleted the same 3 in the same second**: two controllers raced. It removed the **newest** pods and kept the settled ones. Editing a child is reverted, but not free |
| E4 | New ReplicaSet for the new template; the old one kept at 0 | `managedFields` showed every writer with a timestamp: `kubectl-create`, `kubectl-set`, then `kube-controller-manager` writing status 7 s later. A repeated `set env` with the same value left `generation` unchanged |
| E5 | Bad image: one new pod in `ImagePullBackOff`, both old pods kept serving | With 2 replicas, `maxSurge` 25 % rounds **up** to 1 and `maxUnavailable` 25 % rounds **down** to 0, so no old pod was removed. After 60 s: `Progressing=False ProgressDeadlineExceeded`, `Available=True`. **No automatic rollback**: `oc rollout undo` did it |
| E6 | Quota of 2 pods, scaled to 4: stuck at `2/4` | The Deployment showed `ReplicaFailure=True` and `Available=False` (4 desired needs at least 3 available). The reason, `exceeded quota: pods-limit`, appeared **only** on the ReplicaSet, retried 10+ times in 6 s and then merged as "combined from similar events" |
| E7 | Orphaned: 3 ReplicaSets and 2 pods kept running, owner removed | The new Deployment **adopted all three**, then, because its template had no `DEMO=1`, reused the very first ReplicaSet (**same `pod-template-hash`**) and started rolling back to it |
| E8 | `configmap "hold" deleted`, yet still there with a `deletionTimestamp` | Gone the instant the finalizer was removed. "Deleted" in `oc` output means the request was accepted, not that the object is gone |
| E9 | 34 cluster operators, all `Available`, none `Degraded` | Leases showed the kube-controller-manager and scheduler leaders both on control-plane node 0; every operator, including add-ons, had its own lease |

---

## 10. Troubleshooting: find the loop that isn't converging

Every "it isn't working" in OpenShift is **one controller that can't close its gap**. The method:

1. **Find the object whose `status` doesn't match its `spec`.**
2. **Check `observedGeneration`.** Has the controller even seen the change?
3. **Read the conditions and events on the object *and its children*.**
4. **Name the responsible controller**: the event's **From**, `ownerReferences`, `managedFields`, or the operator for that namespace.
5. **Read that controller's logs** if steps 1–4 don't explain it.

| Symptom | Loop that isn't converging | Where to look |
| --- | --- | --- |
| Pod stays `Pending` | Scheduler | `oc describe pod` → `FailedScheduling` (resources, taints, affinity, PVC) |
| Deployment stuck at `2/4`, shows `ReplicaFailure` | ReplicaSet controller refused | The reason is on the child: `oc describe rs` → `FailedCreate` (quota, SCC, admission) |
| Rollout never finishes | Deployment controller waiting on new pods | Conditions → `ProgressDeadlineExceeded`; new pods' events (image pull, probes) |
| Service has no endpoints | EndpointSlice controller has no Ready matching pods | Labels vs selector; pod readiness |
| Object stuck in `Terminating` | The controller that owns a finalizer | `metadata.finalizers`; that controller's health and logs |
| Pods don't move off a dead node | Node lifecycle controller, waiting out its timers | `oc get nodes`; pods are evicted only after the not-ready grace and toleration periods |
| A change keeps reverting | Another controller owns the field | `--show-managed-fields`; `ownerReferences`; the operator for that namespace |
| `ClusterOperator ... Degraded=True` | That platform operator | `oc describe co <name>`; logs in its `openshift-*` namespace |
| Nothing at all happens to any object | Controllers down, or lost leader election | `oc get pods -n openshift-kube-controller-manager`; `oc get lease -A` |

---

## 11. Architect and SME view

- **Level-triggered, eventually consistent.** The cluster never "executes a plan"; it converges. Design and monitor for **convergence time**, not for steps. An alert on "status ≠ spec for longer than X" catches more failures than alerts on individual errors.
- **The API server is the only channel, so it's the scaling limit.** Every controller watches through it. Many CRDs, very large objects, broad `list` calls and chatty custom operators all load the API server and etcd. Large clusters fail here before they fail on CPU.
- **Rules for any controller you build or buy:** reconcile must be idempotent; write only objects you own (with `ownerReferences`); write `status` separately from `spec`; use finalizers only when there's external clean-up; back off on errors; never assume the cache is current.
- **GitOps is a controller of controllers.** Argo CD reconciles Git into the cluster, and the in-cluster controllers reconcile the cluster into reality. Decide up front **which writer owns which field** (Git, HPA, operator or human), or they'll fight.
- **Operators move operational knowledge into code.** Prefer an operator when software needs day-2 actions (failover, backup, upgrade order); prefer plain manifests or Helm when it's only "install and forget". Judge an operator by its **status and conditions**: if it can't report clearly, you can't run it.
- **Failure domains.** Losing the control plane freezes change but not running workloads. Losing a controller is silent. Monitor the controllers themselves: ClusterOperator conditions, controller-manager health, lease renewals.
- **Upgrades are reconciliation too.** An OpenShift upgrade is the CVO changing one desired version and every operator converging to it in order. A stuck upgrade is, again, one loop that isn't converging. Find it with `oc get co`.

### Interview questions you should be able to answer

1. **What does "level-triggered" mean, and why does it matter?** Controllers act on the current difference between desired and actual state, not on individual events, so missed events or restarts don't cause wrong results.
2. **How does a pod get created from a Deployment?** Deployment controller → ReplicaSet → ReplicaSet controller → Pods → scheduler binds → kubelet runs. All through the API server; no component calls another.
3. **What does `observedGeneration` tell you?** Whether the controller has processed the latest `spec`. If it's behind `generation`, the status is stale.
4. **A Deployment is stuck at 2/4 with `ReplicaFailure`. Where do you find the reason?** In the ReplicaSet's events (`FailedCreate`): quota, SCC or admission refusals are recorded on the child; the Deployment only shows a summary.
5. **You change a setting in an `openshift-*` namespace and it reverts. Why?** An operator owns it and reconciles it back. Change the operator's configuration object instead.
6. **How do three controller-manager replicas avoid acting twice?** Leader election through a Lease; only the holder acts. Level-triggered design makes takeover safe.
7. **What happens to running apps if all controllers stop?** They keep running (the kubelet keeps containers up), but nothing heals, scales or rolls out.
8. **What is an operator?** A custom object type plus a controller that reconciles it, used to automate day-2 operations of complex software, and of OpenShift itself.

---

## Glossary

| Term | Meaning |
| --- | --- |
| **Controller** | A program that watches objects and works to make reality match their `spec` |
| **Reconcile** | One pass of a controller: compare desired and actual, take a step, report |
| **Level-triggered** | Acting on the current state, not on individual change events |
| **Watch** | A live subscription to changes on a kind of object |
| **Informer / cache** | A controller's local, watch-updated copy of the objects it cares about |
| **Work queue** | The controller's to-do list of object names, with duplicates merged |
| **Idempotent** | Doing it twice has the same result as doing it once |
| **generation / observedGeneration** | How many times the `spec` changed / the last change the controller acted on |
| **Condition** | A standard status verdict such as `Available`, `Progressing`, `Degraded` |
| **ownerReference** | A note on an object naming the parent that controls it |
| **Adoption** | A controller taking charge of a matching object that has no controlling owner |
| **Garbage collector** | The controller that deletes children when their owner is deleted |
| **Finalizer** | A clean-up step that must finish before an object can be deleted |
| **managedFields** | The record of which manager last set each field |
| **Leader election / Lease** | How one of several controller replicas is chosen to act |
| **Operator** | A custom object type plus the controller that manages it |
| **CVO** | Cluster Version Operator: keeps all platform operators at the cluster's version |
| **OLM** | Operator Lifecycle Manager: installs and upgrades add-on operators |

## Hands-on evidence in this repo

- [Story-01 — declarative deploy](../jira-stories/story-01-declarative-deploy/): the Deployment controller creating a new ReplicaSet and keeping the old one at 0; an EndpointSlice left empty by a failing readiness probe
- [CE-003 — OpenShift objects from scratch](CE-003-openshift-objects-from-scratch.md): the objects every controller reads and writes
- [OpenShift architecture](../reference/openshift-architecture.md): where each controller and operator runs
- [GitOps Lab 1](../gitops/): Argo CD as a controller that reconciles Git into the cluster
- [Pod failure states decoder](../reference/pod-failure-states-decoder.md): pod states and the loops behind them
