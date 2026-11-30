# DO180 interview guide: OpenShift application operations

Questions an interviewer asks about **running and fixing applications on OpenShift** (the DO180 level), with model answers you can say in 1–2 minutes. Every answer ends with **lab evidence** from my own runs on a real OpenShift 4.19 cluster, because "I did this and saw that" beats "the book says".

**How to use it**
1. Read a section, cover the answers, and **say each answer out loud** in under 2 minutes: *what it is → how it works → what I saw in my lab → how it fails / what I'd check*.
2. Questions are ordered **basic → tricky → scenario** inside each section.
3. Deeper reading for each topic: the linked stories, drills, RCAs and runbooks in this repo.

Related: [quick reference (every term in one line)](openshift-quick-reference.md) · [oc command bank](oc-command-bank.md) · [pod failure states decoder](pod-failure-states-decoder.md) · [network path decoder](network-path-decoder.md) · [DO180 RCA scenario bank](../scenarios/DO180-RCA-scenario-bank.md) · [career ladder](openshift-career-ladder.md)

---

## Contents

1. [Platform basics](#1-platform-basics)
2. [Containers, images and pods](#2-containers-images-and-pods)
3. [Deployments, Services and Routes](#3-deployments-services-and-routes)
4. [Configuration and storage](#4-configuration-and-storage)
5. [Reliability: probes, resources, autoscaling](#5-reliability-probes-resources-autoscaling)
6. [Updates, image streams and rollbacks](#6-updates-image-streams-and-rollbacks)
7. [Troubleshooting walkthroughs](#7-troubleshooting-walkthroughs)
8. [Trap questions](#8-trap-questions)
9. [Rapid-fire round](#9-rapid-fire-round)
10. [Two-week practice plan](#10-two-week-practice-plan)

---

## 1. Platform basics

**Q1. What problem do Kubernetes and OpenShift solve?**
You declare the **desired state** ("3 copies of this image, reachable on 8080"); controllers keep comparing it with reality and fix the difference – restart, reschedule, scale – without a human. Kubernetes is that engine; OpenShift is an enterprise distribution on top: web console, builds and an internal registry, Routes, SCC security, monitoring, operator-managed upgrades, all supported together.
*Lab evidence:* deleting a Deployment's pod → a new one was Running within ~20 s; deleting a bare pod → `NotFound`, nothing re-created it. ([OCP-001](../stories/DO180/OCP-001-bare-pod-no-self-heal.md), [OCP-002](../stories/DO180/OCP-002-deployment-self-heal.md))

**Q2. Name the main cluster components and what each does, one line each.**
API server (the only front door), etcd (the cluster's database), scheduler (picks a node), controller manager (reconcile loops), kubelet (node agent, runs pods), CRI-O (container runtime), router (HAProxy for Routes), operators (run platform pieces automatically).
*Lab evidence:* `oc debug node/<n> -- chroot /host systemctl is-active kubelet crio` → `active active`; the console's node *Terminal* tab does the same through a debug pod.

**Q3. What happens when you run `oc create deployment`?**
`oc` sends HTTPS to the API server → authentication (token) → authorization (RBAC) → admission (defaults, SCC) → stored in etcd → the Deployment controller creates a ReplicaSet → the ReplicaSet creates pods → the scheduler binds each pod to a node → kubelet + CRI-O pull the image and start the containers. Nothing calls anything directly; everything watches the API server.

**Q4. What does OpenShift add on top of Kubernetes?**
Projects (namespaces with UID ranges and a requester), Routes, SCCs (stricter pod security by default), builds (S2I, Docker) and image streams, an internal registry, OAuth login, the web console, built-in monitoring, and operators for the platform itself (`oc get co`).

**Q5. How do you check cluster health first thing in the morning?**
`oc get clusterversion` → `oc get co` (anything Degraded or Progressing?) → `oc get nodes` → `oc adm top nodes` → Warning events. Then drill into the failing operator's namespace.
*Lab evidence:* 34 cluster operators all Available; one control-plane node at ~90 % memory – which later explained `Insufficient memory` scheduling failures.

**Q6. Capacity vs allocatable vs requested on a node?**
Capacity = total hardware; allocatable = what pods may use after system reserves (8 CPU → 7.5 CPU in my cluster); requested = the sum of pod **requests** already placed. The scheduler compares **requests with allocatable**, not real usage.

**Q7. Many pods on one node show the same restart count. What does it suggest?**
A **node-level** event (reboot, kubelet restart), not many crashing apps. Correlate with `journalctl`, `systemctl --failed` and node events.
*Lab evidence:* every platform container on a node had exactly 13 restarts (5 containers × 13 = 65 on etcd) → 13 node reboots.

**Q8. How do you get a shell on an RHCOS node?**
No SSH by default: `oc debug node/<name>` starts a debug pod with the host filesystem at `/host`; `chroot /host` gives the node's own `systemctl`, `journalctl`, `crictl`. On shared clusters: read-only.

---

## 2. Containers, images and pods

**Q9. Is a container a small VM?**
No – it's a Linux process with its own **namespaces** (pid, net, mnt…), **cgroup** limits and its own files from the image. It uses the **node's kernel**.
*Lab evidence:* `uname -r` inside the container = the node's kernel; the container's PID 1 was just `sleep`, visible with `ps` on the node; container userland RHEL 9.9 on a RHEL 9.6 node. ([OCP-005](../stories/DO180/OCP-005-container-os-vs-node-kernel.md))

**Q10. What do containers in the same pod share?**
Network (one IP, `localhost` works between them), UTS and IPC namespaces; each has its own filesystem, PID namespace and cgroup. They can also share volumes.
*Lab evidence:* `lsns -p <pid>` on the node; a sidecar reached httpd on `localhost:8080`.

**Q11. ⭐ Why does a Docker Hub image often fail on OpenShift?**
The default SCC **restricted-v2** runs the container as a **random UID** from the project's range with **group 0**, ignoring the image's `USER`. Images that write to root-owned directories or bind ports < 1024 fail. Fix the image: `chgrp -R 0 <dir> && chmod -R g=u <dir>`, use an unprivileged port; grant `anyuid` only to a **dedicated** service account as a last resort.
*Lab evidence:* nginx 1.23 → `mkdir() "/var/cache/nginx/client_temp" failed (13: Permission denied)`; a PHP image → `Permission denied … httpd.pid`; Red Hat MariaDB worked because its data dir is group-0 writable. ([RCA-004](../rca/RCA-004-image-tag-and-root-only-httpd.md))

**Q12. How does OpenShift choose the SCC for a pod?**
From the SCCs the pod's **creator** (user or service account) is allowed to use, it picks the most restrictive one that admits the pod (by priority). Check with the `openshift.io/scc` annotation.
*Lab evidence:* my bare `oc run` pod ran as **root** under `anyuid` (my user may use it); the same image from a Deployment ran as UID `1001250000` under `restricted-v2` (default service account).

**Q13. Tag vs digest?**
A tag is a movable name; a digest (`sha256:…`) is the hash of the image manifest and never changes. Production should deploy by digest (or through image streams that record digests).
*Lab evidence:* see Q50 – one Deployment ended up running two different digests.

**Q14. A pod is in `ImagePullBackOff`. Your steps?**
Events (`oc describe pod`) – `oc logs` is empty because nothing started. `manifest unknown` = wrong tag/repo; `unauthorized` = pull secret; `no such host`/timeout = registry DNS/network. List the real tags (`skopeo list-tags`, `oc get is`).
*Lab evidence:* a short image-stream name with a non-existent tag was rewritten to an internal-registry path → `manifest unknown`.

**Q15. `CrashLoopBackOff` – your steps?**
`oc logs` and `oc logs --previous`, the **exit code** (1 = the app quit itself, 137 = killed, 143 = stopped on SIGTERM), events, then `oc debug pod/<p>` to check user, files and permissions.
*Lab evidence:* MariaDB with no env vars → exit 1, logs listed the required `MYSQL_*` variables.

**Q16. Exit code 137 vs 143?**
137 = 128 + 9 → **SIGKILL** (OOM kill, or the grace period ran out). 143 = 128 + 15 → stopped on **SIGTERM**. Always read `lastState.terminated.reason` too (`OOMKilled` vs `Error`).
*Lab evidence:* a pod that handled SIGTERM exited 143 and deleted in **1.0 s**; one without a handler took **30.6 s** and was SIGKILLed.

**Q17. Why might every pod take 30 seconds to stop?**
The app runs as **PID 1** without a SIGTERM handler; Linux doesn't apply default signal actions to PID 1, so SIGTERM is ignored → the kubelet waits `terminationGracePeriodSeconds` (30) → SIGKILL. Fix: handle SIGTERM in the app or use a tiny init (`tini`, `dumb-init`).
*Lab evidence:* `Killing … will be restarted` event, then `Started` exactly 30 s later, `exitCode 137`.

**Q18. How do you get files into or out of a pod?**
`oc cp` (needs `tar` in the image, runs as the container user), `oc exec … < file`, `oc rsync`. For config use a ConfigMap; for data a volume.
*Lab evidence:* `oc cp` failed with `Permission denied` because the web root wasn't group-0 writable – an image finding, not an `oc` problem.

---

## 3. Deployments, Services and Routes

**Q19. Deployment vs ReplicaSet vs pod?**
The Deployment owns the strategy and history; each version of its pod template gets a **ReplicaSet** that keeps N pods running. Changing the template = a new ReplicaSet and a rolling update.
*Lab evidence:* `oc set env` on a Deployment created a new ReplicaSet; the old one scaled to 0.

**Q20. Deployment vs Job vs CronJob vs DaemonSet vs StatefulSet?**
Deployment = long-running, interchangeable pods; Job = run to completion once; CronJob = Jobs on a schedule; DaemonSet = one pod per node; StatefulSet = stable names, own storage per replica, ordered start (databases). ([OCP-014](../stories/DO180/OCP-014-daemonset-deployment.md), [OCP-022](../stories/DO180/OCP-022-statefulset-3-replicas.md))

**Q21. How does a Service find its pods?**
By **label selector**. Matching pods that are **ready** are listed in the EndpointSlice; the Service's ClusterIP stays stable while pod IPs change.
*Lab evidence:* after re-creating a Deployment, the Service and ClusterIP stayed the same while the EndpointSlice moved to new pod IPs.

**Q22. How does service discovery work inside a pod?**
Every Service gets a DNS name `<svc>.<ns>.svc.cluster.local`; `/etc/resolv.conf` has the search list, so `<svc>` works in the same namespace and `<svc>.<ns>` from another. `ndots:5` makes short names try the search suffixes first.

**Q23. Route vs Ingress?**
Both expose a Service through the router. Ingress is the portable Kubernetes object – OpenShift converts it into a Route. Routes add OpenShift features: edge/passthrough/re-encrypt TLS, router annotations (cookies, timeouts), traffic splitting. ([OCP-016](../stories/DO180/OCP-016-ingress-default-controller.md), [OCP-018](../stories/DO180/OCP-018-traffic-split-canary.md))

**Q24. Why shouldn't apps connect to pod IPs?**
Pod IPs change on every restart or reschedule. A Service gives a stable name/IP and only routes to **ready** pods.

**Q25. Is traffic between projects allowed by default?**
Yes – until a NetworkPolicy selects the pods. Policies are additive (allow-lists).
*Lab evidence:* a pod in a second project reached a database Service across namespaces; a deny-all policy then turned it into a silent timeout. ([network drills](../drills/networking/README.md))

**Q26. Sticky sessions on a Route?**
The router sets a cookie; clients that send it back stay on the same pod. Name it with `router.openshift.io/cookie_name`. Without cookies (plain `curl`), requests spread across ready pods.

**Q27. ⭐ `oc delete all -l app=x` – what's left behind?**
"all" is a fixed list of common types; **Secrets, PVCs, ConfigMaps** (and more) survive. Delete them explicitly.
*Lab evidence:* a template-based MySQL left its Secret and PVC after `oc delete all -l team=red`.

---

## 4. Configuration and storage

**Q28. ConfigMap vs Secret?**
Same mechanism – key/value data delivered as env vars or files. Secrets are for sensitive values and handled more carefully (RBAC, not shown by default), but they're only **base64-encoded**, not encrypted. Real protection: RBAC, etcd encryption at rest, an external vault.

**Q29. Env vars vs mounted files – which updates live?**
A mounted ConfigMap/Secret updates inside running pods after about a minute; env vars are read at start and need a restart. A `subPath` mount never updates. ([RB-S43](../runbooks/RB-S43-configmap-updated-app-still-old-value.md))

**Q30. What happens when you mount a ConfigMap on a directory?**
It **replaces** the whole directory – each key becomes a file, the image's files there are hidden. Text keys go into `data`, binary files into `binaryData` (base64).
*Lab evidence:* mounting over httpd's web root hid the default page; a PNG landed under `binaryData`.

**Q31. A pod is stuck in `CreateContainerConfigError`. Why?**
A referenced ConfigMap or Secret (or a key in it) doesn't exist. `oc describe pod` names it. Create it or fix the key name. ([RB-S42](../runbooks/RB-S42-createcontainerconfigerror-missing-configmap-key.md))

**Q32. PV, PVC, StorageClass – explain the chain.**
The pod's volume names a **PVC**; the PVC names a **StorageClass**; the class's **provisioner** creates a **PV** and binds it; the kubelet mounts it at the container's `mountPath`. Developers ask (PVC), the platform provides (class + provisioner).

**Q33. ⭐ A PVC is `Pending`. Your steps?**
`oc describe pvc` events. Common causes: no class named and **no default** class; class name typo; provisioner can't satisfy the request (selector, access mode, size); `WaitForFirstConsumer` (normal until a pod uses it); quota.
*Lab evidence:* `no storage class is set` (the cluster's default mark had been removed); `storageclass … "nfs-storge" not found`; from the NFS provisioner itself: `claim Selector is not supported`.

**Q34. RWO vs RWX vs RWOP?**
RWO = read-write by **one node** (all pods on that node can share it); RWX = many nodes; RWOP = exactly one pod.
*Lab evidence:* two pods on **different nodes** mounted one RWO claim on NFS – NFS doesn't enforce RWO; block storage would give a *Multi-Attach error*. Don't rely on behaviour the access mode doesn't promise.

**Q35. Reclaim policy Delete vs Retain?**
Delete removes the PV and its data with the PVC; Retain keeps the PV for manual recovery. Use Retain (or backups) for data you can't lose. Deleting a **Deployment** never deletes its PVC. ([RCA-002](../rca/RCA-002-mysql-data-loss-no-persistent-storage.md))

**Q36. Why a StatefulSet for a database instead of a Deployment with a PVC?**
A Deployment's replicas share **one** PVC (two DB engines on the same files = corruption) and have random names. A StatefulSet gives each replica its **own** PVC from a template, stable names (`db-0`, `db-1`), per-pod DNS through a headless Service, and ordered start/stop. It does **not** replicate data – that's the database's job.
*Lab evidence:* `data-dbserver-0` / `data-dbserver-1`; each replica had only its own table; a deleted `dbserver-0` came back with the same name, PVC and data.

---

## 5. Reliability: probes, resources, autoscaling

**Q37. Startup vs readiness vs liveness probe?**
Startup = "finished starting?" (others wait until it passes). Readiness = "send traffic now?" – failing removes the pod from the Service, **no restart**. Liveness = "stuck for good?" – failing **restarts** the container. Give liveness a bigger failure budget than readiness.
*Lab evidence:* readiness hiccup → `0/1`, EndpointSlice `ready=false`, back to `1/1` with RESTARTS 0; liveness failure → `Killing … will be restarted`.

**Q38. ⭐ "Successfully rolled out" but the app refuses connections. Why?**
Without a readiness probe, *Ready* only means "the process started". The rollout finished while the app was still initialising.
*Lab evidence:* MariaDB → `ERROR 2002 … Can't connect` right after "successfully rolled out"; waiting for `mysqladmin ping` fixed it; a startup probe fixes it properly.

**Q39. Requests vs limits?**
Requests are **reservations** used for scheduling; limits are **ceilings** enforced by the kernel. CPU over the limit is throttled; memory over the limit is **killed**. Requests can't be overcommitted on a node; limits can.
*Lab evidence:* node limits at 108 % while requests stayed under 100 %.

**Q40. A pod is `Pending` with `Insufficient memory`, but the node looks idle. Why?**
Scheduling uses **requests**, not usage. The node's requested memory is near allocatable.
*Lab evidence:* both nodes 90 % requested; a 256Gi request → `0/2 nodes are available: 2 Insufficient memory`; 5 × 64Mi raised the node's requested total by exactly 128Mi for the 2 pods placed there.

**Q41. Walk me through an OOMKilled pod.**
The container exceeded its memory limit → the kernel's OOM killer → `reason: OOMKilled`, exit 137 → restarts with CrashLoopBackOff back-off (10 s, 20 s, 40 s … 5 min). Raise the limit only if the app really needs more; a **leak** just takes longer to die. ([RB-S18](../runbooks/RB-S18-oomkilled-memory-limit-too-low.md))
*Lab evidence:* a 1 MiB/s leak under a 35Mi limit lived 24 s per cycle; at 200Mi it kept climbing 21 → 137 Mi.

**Q42. The HPA shows `<unknown>`. Why?**
The HPA measures utilisation **as a percentage of the request** – no request, nothing to divide by (`missing request for cpu`). Or metrics aren't available yet.
*Lab evidence:* exactly that message; with `requests: 25m` it worked.

**Q43. How fast does the HPA scale up and down?**
Up fast but capped per step (it doubled every 15 s in my lab: 2 → 4 → 8 → 16 → 17); down only after a **5-minute stabilisation window** to avoid flapping. Formula: `desired = ceil(current × currentUtil / target)`.
*Lab evidence:* CPU maxed at 400 % = limit 100m ÷ request 25m. ([OCP-023](../stories/DO180/OCP-023-hpa-cpu-autoscaling.md))

**Q44. ⭐ The HPA added 15 pods but the app is still slow. Why?**
Extra pods only help if the **load spreads** across them through the Service. Work stuck inside one pod (a long job, a hot shard, a leak) stays there; the HPA just lowers the average.
*Lab evidence:* the CPU burn stayed in the 2 original pods; 15 new pods sat at 1m CPU.

**Q45. Liveness probe that checks the database – good idea?**
No: if the database goes down, every app pod gets restarted for nothing (restart storm). Liveness checks only the process itself; dependencies belong in readiness – or nowhere. ([RB-S57](../runbooks/RB-S57-liveness-probe-checks-dependency.md), [RB-S56](../runbooks/RB-S56-liveness-probe-kills-slow-starting-app.md))

---

## 6. Updates, image streams and rollbacks

**Q46. How does a rolling update work, and what makes it zero-downtime?**
A new ReplicaSet grows while the old one shrinks, limited by `maxSurge` / `maxUnavailable` (25 % / 25 % by default). New pods only get traffic after their readiness probe passes.
*Lab evidence:* 10 replicas, a client every 0.5 s: 16 × old, 44 × new, **zero failed requests**.

**Q47. RollingUpdate vs Recreate?**
Recreate stops **all** old pods before starting new ones → downtime, but never two versions at once (schema changes, exclusive locks). RollingUpdate runs both side by side.
*Lab evidence:* Recreate on a tiny web server → ~10 s gap: 502, then timeouts, then 503. When new pods couldn't become ready, Recreate caused a **full outage**, while RollingUpdate kept the old pods serving.

**Q48. How do you apply several changes with one restart?**
`oc rollout pause` → change env, image, resources → `oc rollout resume` → one rollout. Or create at 0 replicas, configure, then scale.
*Lab evidence:* a database image change + password change → one new revision.

**Q49. How do you roll back?**
`oc rollout undo` → a rolling update back to the previous ReplicaSet (it still exists, so it's fast). `oc rollout history` shows revisions; undo re-numbers them.

**Q50. ⭐ Does moving a tag in the registry update running pods?**
No. Only **new** pods pull again – scaling, a crash or a drain can then start a different version: one Deployment, two versions.
*Lab evidence:* after moving `latest`, scaling to 2 gave one pod on digest `7b09…` and one on `c686…`.

**Q51. What is an image stream and why use it?**
OpenShift's record of images: each image stream tag stores a **digest**, can import from any registry (also on a schedule), and can trigger redeploys. Deployments using it (local lookup or a trigger) get the **digest** written in → reproducible.

**Q52. How do image change triggers work?**
An annotation on the Deployment says "for container X, follow image stream tag Y". When Y's digest changes, a controller writes the new digest into the container → rollout. Adding a trigger doesn't redeploy until the tag changes.

**Q53. ⭐ You ran `oc rollout undo`, and the bad version came back by itself. Why?**
An image trigger re-applies the image stream tag, which still points to the bad digest. Roll back the **tag** (`oc tag <image>@sha256:<good> is:tag`), or set the trigger to manual during the incident.
*Lab evidence:* undo → old revision (which used `:latest` – itself the bad version) → 20 s later the trigger put the bad digest back; re-tagging to the good digest stuck. ([IR-02](../drills/images-and-registries/IR-02-image-trigger-rollback-undone.md))

**Q54. How would you promote a release?**
Build a fixed tag (`1-234`), test it, then move an **alias** (`oc tag --alias app:1-234 app:1`) or an image stream tag (`:prod`) that triggered Deployments follow. Roll back by moving it back.

**Q55. How does an OpenShift build push to an external registry like Quay?**
`spec.output.to.kind: DockerImage` + `spec.output.pushSecret` (a `dockerconfigjson` Secret, ideally a **robot account** with write permission only on that repository).
*Lab evidence:* login succeeded but push said `unauthorized` until the robot got Write; binary builds needed `dockerfilePath` and `buildArgs` in the BuildConfig. ([IR-01](../drills/images-and-registries/IR-01-build-in-cluster-push-to-quay.md))

---

## 7. Troubleshooting walkthroughs

Answer these as a **method**, not a list: look first, fix one layer, look again.

```text
1 USER VIEW   curl -s -o /dev/null -w '%{http_code}' http://<route>/
2 PODS        oc get pods                         → the status names the layer
3 EVENTS      oc describe pod … | Events          → image / scheduling / probe
4 LOGS        oc logs [--previous]                → app config (exit 1)
5 SERVICE     oc get endpointslices               → empty? selector vs labels
6 ROUTE       oc get route -o jsonpath to/port    → right Service and port?
7 FIX ONE THING, then look again – faults hide behind faults
```

**W1. ⭐ "The app shows *Application is not available*." Walk me through it.**
A router 503 means **no ready endpoint** for that host. Check pods (running? ready?), the Service's EndpointSlice (empty → selector vs labels, or pods not ready), the Route's `to` and `port`, then NetworkPolicies.
*Lab evidence:* a broken app with **six layered faults** – bad image tag → (hidden) missing DB credentials; 64Gi request → (hidden) probe on the wrong port; Service selector typo; Route `targetPort: 8000`. The user saw the same 503 throughout. ([RCA-003](../rca/RCA-003-route-unreachable-three-faults.md), [RB-S28](../runbooks/RB-S28-route-503-service-targetport-mismatch.md), [ND-01](../drills/networking/ND-01-scale-to-zero-503.md), [ND-02](../drills/networking/ND-02-service-selector-typo-503.md))

**W2. "Both pods are Running but the web app can't reach the database."**
The app connects to a **name**: does that Service exist, on that port, with endpoints? Test from inside the web pod (`getent hosts <svc>`, a TCP check). Then credentials, then NetworkPolicy.

**W3. "The pod is Running but never becomes Ready."**
Events → `Readiness probe failed`. `connection refused` = nothing listens on that port (wrong port, app not started); timeout = the app is there but slow; HTTP 4xx/5xx = wrong path or the app's own answer (a stock httpd answers `/` with **403** – a probe on `/` fails).
*Lab evidence:* probe on 8081 vs app on 8080 → `connection refused`; probe on `/` of httpd → 403 → pods never Ready.

**W4. "A new deployment is stuck half-way."**
With `maxUnavailable` the old pods stay until new ones are Ready – a broken update doesn't take the app down. Find why the new pods aren't ready (events, logs), fix the template, or `oc rollout undo`.

**W5. "The database lost its data after a restart."**
No PVC (data lived in the container's writable layer), or a PVC deleted with reclaim policy Delete. Check `oc set volume deploy/db`, the mount path the image really uses, and the PV's reclaim policy. ([RCA-002](../rca/RCA-002-mysql-data-loss-no-persistent-storage.md))

**W6. "We changed the ConfigMap but the app still uses the old value."**
Env vars need a restart; a `subPath` mount never updates; the app may cache the file. Fix: `oc rollout restart`, or mount the whole directory and make the app re-read it. ([RB-S43](../runbooks/RB-S43-configmap-updated-app-still-old-value.md))

---

## 8. Trap questions

| Question | Trap answer | Correct answer |
|---|---|---|
| Is a Secret encrypted? | "Yes" | Base64-encoded only; protect with RBAC + etcd encryption + a vault |
| Does moving `latest` update my pods? | "Yes" | No – only new pods pull; you can end up with mixed versions |
| `oc delete all` deletes everything? | "Yes" | Not Secrets, PVCs, ConfigMaps… |
| RWO means one pod? | "Yes" | One **node** |
| `Running` means the app works? | "Yes" | Only that the process started; readiness decides traffic |
| More pods always fix slowness? | "Yes" | Only if load spreads across them |
| `oc rollout undo` always rolls back? | "Yes" | Not with an image trigger – roll back the image stream tag |
| Pod usage decides scheduling? | "Yes" | Requests do |
| A StatefulSet replicates my database? | "Yes" | No – it gives identity and storage; replication is the DB's job |
| Exit 137 = out of memory? | "Yes" | SIGKILL – OOM **or** grace period expired; read `reason` |
| A failing liveness probe on the DB check is safe? | "Yes" | Causes restart storms when the DB is down |

---

## 9. Rapid-fire round

| Fact | Value |
|---|---|
| Default rolling update | maxSurge 25 %, maxUnavailable 25 % |
| Termination grace period | 30 s |
| CrashLoopBackOff back-off | 10 s, doubling, max 5 min; reset after 10 min OK |
| HPA sync / scale-down window | ~15 s / 5 min |
| Exit 1 / 137 / 143 | app error / SIGKILL / SIGTERM |
| Probe success codes | HTTP 200–399 |
| Probe defaults | period 10 s, timeout 1 s, failureThreshold 3 |
| Deployment `revisionHistoryLimit` | 10 |
| Deployment `progressDeadlineSeconds` | 600 |
| Max pods per node (default) | 250 |
| API server port | 6443 |
| Cluster DNS search | `<ns>.svc.cluster.local svc.cluster.local cluster.local` |
| Restricted-v2 UID | first UID of the project range, GID 0 |
| ConfigMap size limit | 1 MiB |
| Mounted ConfigMap update | ~1 minute (not env, not subPath) |
| Route 503 page | "Application is not available" = no ready backend |

---

## 10. Two-week practice plan

Say answers **out loud**, timed (≤ 2 min). Record yourself once a week and listen back.

| Day | Practise | Then do |
|---|---|---|
| 1 | Q1–Q8 | `oc get co`, `oc adm top nodes`, `oc debug node` |
| 2 | Q9–Q13 | Explain the random-UID rule to someone who's never heard of it |
| 3 | Q14–Q18 | Break a pod 3 ways (bad tag, no env, OOM) and read each status |
| 4 | Q19–Q27 | Trace one request Route → Service → EndpointSlice → pod |
| 5 | Q28–Q36 | Draw the PVC → class → provisioner → PV chain from memory |
| 6 | Q37–Q45 | Explain the three probes with one example each |
| 7 | **Mock 1:** 10 random questions + W1 | Note every hesitation |
| 8 | Q46–Q50 | Explain one Deployment running two versions |
| 9 | Q51–Q55 | Explain the rollback that undid itself |
| 10 | W1–W6 | Solve W1 on a whiteboard in 5 minutes |
| 11 | Trap questions | Answer each in one sentence |
| 12 | Rapid-fire round | Cover the right column, recite |
| 13 | Weakest 10 questions | Redo the matching lab |
| 14 | **Mock 2:** 15 questions + 2 walkthroughs, timed | Compare with mock 1 |

The next level up (cluster administration, networking, upgrades): DO280/EX280 topics – OAuth and RBAC, TLS routes, NetworkPolicy, quotas, operators, updates.
