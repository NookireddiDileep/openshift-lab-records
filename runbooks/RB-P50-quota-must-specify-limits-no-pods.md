# RB-P50: Deployment created but no pods appear (`FailedCreate`: quota requires explicit requests and limits)

| Field | Value |
|---|---|
| **Scenario** | [P50](../scenarios/DO280-RCA-scenario-bank.md) |
| **Area** | Quotas · Admission · Developer self-service · ReplicaSet events |
| **Lab** | 🟡 partly reproducible: everything is in my own project, but creating a `ResourceQuota` needs cluster-admin on most clusters (the project `admin` role can only view quotas). I ask the admin for one quota, or run that one step with admin rights. |
| **Status** | 📋 Ready to run (not yet run on my cluster) |
| **Time** | ~30 min · **target time to root cause: 15 min** |

> A runbook is a **plan**, not a record. Once I've run it on my lab and captured real output, it becomes `rca/RCA-0NN-*.md` and this status becomes ✅ Done → RCA-0NN.
>
> **EX280 angle:** manage resource quotas and limit ranges for a project; read `oc describe quota`; explain why a workload is refused at admission, and tell that apart from a scheduling problem ([RB-S59](RB-S59-pod-pending-insufficient-cpu.md)).
>
> All command output below is **typical output (illustrative)**, not captured from my cluster.

## 1. The ticket (as it would arrive)

| Field | Value |
|---|---|
| **Case** | Support case drill (mock) |
| **Severity** | **Sev 3**: a new team service cannot start in a new project; nothing in production is affected, but the team's go-live date is at risk |
| **Environment** | OpenShift Container Platform 4.18, bare-metal UPI, 3 control-plane + 3 worker nodes, RHCOS, OVN-Kubernetes. The project was created from the platform team's project template, which adds a compute `ResourceQuota`. |
| **Time box** | **15 min to root cause**, 25 min including the customer update. Start a timer. |

**Symptom, in the customer's words:**

> "We created the Deployment in our new project and `oc get deploy` says 0/1. There are no pods at all, not even a Pending one, so `oc logs` and `oc describe pod` give us nothing. The same YAML works in our old project. Is the cluster scheduler broken?"

**Business impact:** the team's new service cannot start; go-live is planned in two days. No user impact today.

**What the customer already tried:** deleted and re-applied the Deployment, scaled it to 0 and back to 1, checked `oc get nodes` (all Ready), and looked for pod logs.

## 2. Reproduce safely (🟡)

Work only in my own project; objects are named `rca-p50-*`. Helpers are in [`scripts/runbooks/RB-P50/`](../scripts/runbooks/RB-P50/) and refuse to run in `default`, `openshift-*` or `kube-*`.

**Step A: the quota (needs cluster-admin, so I ask for it or do it with admin rights).** A quota that tracks requests *and* limits is what makes explicit values mandatory:

```yaml
apiVersion: v1
kind: ResourceQuota
metadata:
  name: rca-p50-quota
spec:
  hard:
    pods: "5"
    requests.cpu: "1"
    requests.memory: 1Gi
    limits.cpu: "2"
    limits.memory: 2Gi
```

```bash
oc new-project rca-p50-lab
oc apply -f rca-p50-quota.yaml -n rca-p50-lab     # admin step
oc get limitrange -n rca-p50-lab                  # expect: No resources found (no defaults injected)
```

**Step B: the mistake (own project, no admin needed).**

```bash
./scripts/runbooks/RB-P50/break.sh      # Deployment with NO resources block
```

The Deployment is a plain UBI httpd container. The only mistake is that its container has no `resources:` section, while the project quota says every container must declare requests and limits.

## 3. What you'll see

```
$ oc get deploy,rs,pods -l app=rca-p50-web
NAME                          READY   UP-TO-DATE   AVAILABLE   AGE
deployment.apps/rca-p50-web   0/1     0            0           3m

NAME                                     DESIRED   CURRENT   READY   AGE
replicaset.apps/rca-p50-web-5d9c7b6f8d   1         0         0       3m

No resources found   (pods)

$ oc describe rs rca-p50-web-5d9c7b6f8d | sed -n '/Conditions/,$p'
Conditions:
  Type             Status  Reason
  ----             ------  ------
  ReplicaFailure   True    FailedCreate
Events:
  Type     Reason        Age                From                   Message
  ----     ------        ----               ----                   -------
  Warning  FailedCreate  10s (x12 over 3m)  replicaset-controller  Error creating: pods "rca-p50-web-5d9c7b6f8d-" is forbidden: failed quota: rca-p50-quota: must specify limits.cpu for: web; limits.memory for: web; requests.cpu for: web; requests.memory for: web
```

Key observations:

- **No pod exists.** The request was refused at **admission** (inside the API server, before the scheduler or any node is involved). So there is no `Pending` pod, no `describe pod`, no logs. The evidence lives on the **ReplicaSet**.
- The Deployment itself looks fine; the failure shows as `ReplicaFailure=True` on the ReplicaSet and as `FailedCreate` events, retried with growing back-off (the `x12`).
- The message names the quota and lists exactly which values are missing, per container.
- Compare with [RB-S59](RB-S59-pod-pending-insufficient-cpu.md): there a pod exists and is `Pending` (scheduling). Here no pod exists (admission). That one distinction decides which object I read.

## 4. Triage, outside-in

### Collect data first (before I change anything)

Goal: capture the admission rejection and the quota/limit picture. About 4 minutes. This is an API/admission question, so I stay at project level and do not open a node shell unless the evidence says otherwise.

| # | Artifact | Command | What it tells me / where to look |
|---|---|---|---|
| 1 | Targeted inspect of the project | `oc adm inspect ns/rca-p50-lab` | In the output folder: the ReplicaSet YAML (`namespaces/rca-p50-lab/apps/replicasets.yaml`, `status.conditions` → `ReplicaFailure`), `core/events.yaml` (the `FailedCreate` history) and the quota and LimitRange objects (`core/resourcequotas.yaml`, `core/limitranges.yaml`; file names can vary a little by version). One folder gives me the whole story to attach to the case. |
| 2 | Cluster health | `oc get co` | All `Available=True, Degraded=False` rules out a platform fault (for example `kube-apiserver` or `kube-controller-manager` degraded). |
| 3 | Events | `oc get events -n rca-p50-lab --sort-by=.lastTimestamp` | `FailedCreate` from `replicaset-controller` with the quota message. This is the key line. |
| 4 | ReplicaSet conditions | `oc describe rs -l app=rca-p50-web` | `ReplicaFailure=True` and the full admission message. |
| 5 | Quota state | `oc describe quota -n rca-p50-lab` | `Used` vs `Hard` for each resource. Shows whether the quota is also *full*, and which resources it tracks (that list decides what a pod must declare). |
| 6 | Defaults in force | `oc get limitrange -n rca-p50-lab -o yaml` | If a LimitRange with `default`/`defaultRequest` exists, pods get values injected and this error cannot happen. If none, nothing fills the gap. |
| 7 | Controller-side proof (only if the events are missing or odd) | `oc logs -n openshift-kube-controller-manager <kube-controller-manager-pod> -c kube-controller-manager \| grep rca-p50` (needs admin) | The same error as the ReplicaSet controller saw it. Confirms the rejection came from the API, not from a node. |
| 8 | Node-level view (escalation only) | `oc debug node/<node>` → `chroot /host` → `journalctl -u kubelet --since "-30min" \| grep rca-p50` | Expected: **nothing**. No pod was ever bound to a node, so the kubelet and CRI-O never heard of it. An empty result is itself evidence: it rules out kubelet, CRI-O, disk and network on the node. |
| 9 | Full bundle (only if I suspected the control plane) | `oc adm must-gather` | In it: `namespaces/openshift-kube-apiserver/` and `…/openshift-kube-controller-manager/` logs, and `cluster-scoped-resources/` for the project and quota definitions. Too heavy for a plain quota case; no sosreport needed. |

### Triage steps

| # | Command | What it tells you |
|---|---|---|
| 1 | `oc get deploy,rs,pods` | `0/1`, ReplicaSet `CURRENT 0`, no pods: the ReplicaSet could not create the pod. Not a scheduling or crash problem. |
| 2 | `oc describe rs <name>` → Events | `FailedCreate … forbidden: failed quota: …` or `exceeded quota`, or `maximum cpu usage per Container is …` (LimitRange) or `unable to validate against any security context constraint` (SCC). The text names the gate that said no. |
| 3 | `oc get quota` / `oc describe quota` | Which resources are tracked and how full they are. |
| 4 | `oc get deploy rca-p50-web -o jsonpath='{.spec.template.spec.containers[*].resources}{"\n"}'` | `{}`: the container declares nothing. |
| 5 | `oc get limitrange` | No defaults in the project. |
| 6 | `oc auth can-i create resourcequota -n rca-p50-lab` | Whether *I* may change the quota; usually `no` for a project admin, so the platform team owns that decision. |
| 7 | `oc get project rca-p50-lab -o yaml \| grep -i template` and `oc get template -n openshift-config` | Whether the quota came from the project template (explains why the old project, created without it, works). |

**Hypotheses and how each is ruled in or out:**

| Hypothesis | Rule in | Rule out |
|---|---|---|
| **A. Quota tracks requests/limits and the container declares none (no LimitRange defaults)** | Message `must specify … for: web`; quota `Hard` lists `requests.*`/`limits.*`; container `resources: {}`; no LimitRange | Container has values, or a LimitRange default exists |
| B. The quota is simply full | `oc describe quota` shows `Used` = `Hard`; message says `exceeded quota … requested: … used: … limited: …` | Message says `must specify`; usage is well below `Hard` |
| C. A LimitRange `max`/`min` rejects the values | Message `maximum memory usage per Container is …` or `minimum …` | No LimitRange, or values inside its range |
| D. SCC or Pod Security admission refuses the pod | Message `unable to validate against any security context constraint` or a PodSecurity warning/denial | Message is a quota message |
| E. Pod exists but cannot be scheduled | A `Pending` pod with `FailedScheduling` | **No pod exists** (this case) |
| F. Control-plane fault | `oc get co` shows kube-apiserver/kube-controller-manager degraded; no ReplicaSet events | Clear, repeatable `FailedCreate` events from `replicaset-controller` |

Linux note: the `limits` values I will set become kernel limits on the node (`limits.memory` → the cgroup `memory.max`; `limits.cpu` → CFS quota), and `requests` drive the scheduler and the CPU shares. That is why the quota insists on them: without a limit, one container could take all of a node's memory, and the kernel OOM killer would pick the victim instead of the platform team's policy.

## 5. Root cause(s)

The project has a `ResourceQuota` that tracks `requests.cpu`, `requests.memory`, `limits.cpu` and `limits.memory`. When a quota tracks those, **every container must declare them**, and the quota admission check rejects any pod that does not. The Deployment's container had no `resources` block, and the project had no LimitRange to inject defaults, so every pod the ReplicaSet tried to create was refused with `must specify …`. No pod was created, which is why there was nothing to describe or log.

Contributing causes:

1. The quota came from the project template, so the old project (no quota) accepted the same YAML.
2. No LimitRange with `default`/`defaultRequest` in the template to make a missing block harmless.
3. The failure is shown on the ReplicaSet, not on the Deployment or a pod, so people look in the wrong place.
4. The manifest was never validated against the project's rules before apply.

5 Whys: service not starting → no pod exists → ReplicaSet gets `FailedCreate` → quota admission demands explicit requests/limits → manifest has none → no defaults in the project and no review of resource values.

## 6. Fix

Preferred, in the developer's own scope: **give the container explicit values** that fit the quota.

```bash
./scripts/runbooks/RB-P50/fix.sh
# by hand, the same thing:
oc get deployment rca-p50-web -o yaml > backup.yaml
oc set resources deployment/rca-p50-web \
  --requests=cpu=100m,memory=128Mi --limits=cpu=500m,memory=256Mi
oc rollout status deployment/rca-p50-web
```

Notes:

- The ReplicaSet controller keeps retrying with back-off, so a changed pod template is picked up on the next attempt; `oc set resources` also creates a new ReplicaSet, which makes it immediate.
- **Platform-side option (needs admin; a design choice, not a quick fix):** add a `LimitRange` with `default` and `defaultRequest` (and a `max`) to the project template, so a missing block gets safe defaults instead of a rejection. I propose it on the case; I don't change shared templates on my own.
- Do **not** ask for the quota to be removed: the quota is the platform's guard-rail. If the numbers really are too small (hypothesis B), the project owner requests a larger quota, with justification, through the normal request path.
- Check the arithmetic before applying: the values multiplied by the replica count (and by the surge during a rolling update) must fit the `Hard` limits.

## 7. Verify

```bash
./scripts/runbooks/RB-P50/verify.sh
oc get deploy,rs,pods -l app=rca-p50-web
oc describe quota              # Used now shows the pod's requests and limits
```

Typical output (illustrative):

```
>> Quota usage (Used vs Hard)
Name:            rca-p50-quota
Resource         Used   Hard
--------         ----   ----
limits.cpu       500m   2
limits.memory    256Mi  2Gi
pods             1      5
requests.cpu     100m   1
requests.memory  128Mi  1Gi
>> Deployment, ReplicaSet and pods (healthy = 1/1 and one Running pod)
deployment.apps/rca-p50-web   1/1     1            1           6m
pod/rca-p50-web-7c8d5b9f4-q2m7x   1/1   Running   0   40s
```

## 8. Prevention (what would stop this happening again)

- **LimitRange with defaults and a max in the project template**, next to the quota: a missing `resources` block then gets safe defaults, and absurd values are refused with a clear message.
- **Document the quota** in the onboarding page and in the template's project description (what is tracked, how big, how to ask for more).
- **Validate manifests before apply:** a CI step that fails when a container has no requests/limits, or a server-side dry run (`oc apply --dry-run=server`) against a project with the same quota.
- **Alert on `FailedCreate`:** a rule on ReplicaSets with `ReplicaFailure=True` longer than a few minutes (and on quota usage above ~80%) so the team hears from monitoring before the deadline.
- **Teach the first move:** Deployment 0/1 and no pods → `oc describe rs` events, not the pod.

## 9. Evidence to capture when I run it (for the RCA)

- [ ] `oc get quota` / `oc describe quota` before the break (Used and Hard).
- [ ] `oc get limitrange` showing none.
- [ ] `oc get deploy,rs,pods` showing `0/1` and no pods.
- [ ] `oc describe rs` with the exact `FailedCreate` message (names sanitised).
- [ ] The container `resources` before and after the fix.
- [ ] `oc describe quota` after the fix (Used values).
- [ ] Experiment 1: set only requests (no limits) and note the new message; set only limits and see whether the quota accepts it (a quota on both needs both).
- [ ] Experiment 2 (admin or a second project): add a LimitRange with `default`/`defaultRequest` and re-create the original no-resources Deployment; the pod should now start with injected values (check `oc get pod -o yaml` for `resources` and the `openshift.io/…`/LimitRanger annotation).
- [ ] Experiment 3: ask for more than the quota allows (for example `limits.memory=3Gi`) and compare the `exceeded quota … requested/used/limited` message.
- [ ] If I have admin: `oc adm inspect ns/rca-p50-lab` and a look inside the output folder; `oc debug node/<node>` + `journalctl -u kubelet | grep rca-p50` returning nothing.
- [ ] Time to root cause with the timer on, and any difference from the illustrative output above.

## 10. Interview: "Walk me through how you'd troubleshoot …" (a 60-second answer)

> "Deployment 0/1 and no pods at all tells me the failure is before scheduling, so I go to the ReplicaSet, not the pod. `oc describe rs` shows `FailedCreate` and the admission message: the project's ResourceQuota tracks requests and limits and requires every container to declare them. I confirm with `oc describe quota` and `oc get limitrange`: no defaults. I rule out a full quota, a LimitRange max, an SCC refusal and a control-plane fault by the wording of the message and `oc get co`. The fix in the developer's scope is explicit requests and limits with `oc set resources`; the platform-side improvement is a LimitRange with defaults in the project template. No node action is needed, because the kubelet never saw the pod."

### The 2-minute case explanation (to a senior support engineer)

- **Symptom:** a new Deployment in a new project showed 0/1 with no pods at all; the same YAML worked in an older project. No pod meant no logs and no `describe pod`.
- **Data collected:** a targeted `oc adm inspect` of the project, `oc get co` (healthy), the events and the ReplicaSet conditions, `oc describe quota`, the LimitRange list (empty), and the Deployment's resources. A node check (`journalctl -u kubelet`) returns nothing for this workload, which confirms it never reached a node. No must-gather or sosreport was needed.
- **Root cause:** the project template added a ResourceQuota on requests and limits. With such a quota, every container must declare them. The manifest declared none and the project had no LimitRange defaults, so the API server refused each pod the ReplicaSet tried to create: `must specify limits.cpu … requests.memory`.
- **Fix:** set explicit requests and limits that fit the quota, rolled out, and checked that the pod runs and the quota usage rose by exactly those values. Proposed a LimitRange with defaults for the project template.
- **Prevention:** LimitRange defaults and max next to the quota, a manifest check in CI or a server-side dry run, and an alert on ReplicaSets with `ReplicaFailure` for more than a few minutes.

**Follow-up questions a panel might ask:**

1. *"What is the difference between this and a Pending pod with `Insufficient memory`?"* Here the API server refused to create the pod (admission): there is no pod, the evidence is on the ReplicaSet, and the fix is in the manifest or the quota. With `Insufficient memory` the pod exists but the scheduler found no node with enough *requested* capacity; the evidence is in the pod's events and the fix is about node capacity or the request size.
2. *"The values are set and the quota is not full, but pods are still rejected with a LimitRange message. Why?"* A LimitRange can set `min`, `max` and a max limit/request ratio per container or pod. A value outside that range is refused even when the quota has room. I read `oc describe limitrange` and adjust the values (or ask the admin to change the range) so they fall inside it.

### Customer update (to post on the case)

> **Update:** We found why no pods appear. Your project has a resource quota that requires every container to declare CPU and memory requests and limits; the Deployment had none, so the platform refused to create the pods. The scheduler and nodes are fine.
> **Done:** we added requests (100m CPU, 128Mi) and limits (500m CPU, 256Mi) to the Deployment; the pod is now Running and the quota shows the matching usage.
> **Next:** please add resource values to your other manifests (a template is attached). We suggest the platform team adds default limits to the project template so this cannot block a team again; tell us if you need a larger quota for go-live.

## 11. Clean up

```bash
./scripts/runbooks/RB-P50/cleanup.sh        # removes the rca-p50-web Deployment
rm -f rca-p50-web.backup.yaml backup.yaml
rm -rf inspect.local.*                      # the oc adm inspect output, if I collected it
# admin: oc delete resourcequota rca-p50-quota -n rca-p50-lab
# or, if the project was only for this: oc delete project rca-p50-lab
```

## Sources

- Red Hat OpenShift Container Platform 4.18 documentation, Building applications: [Quotas](https://docs.redhat.com/en/documentation/openshift_container_platform/4.18/html/building_applications/quotas#quotas-setting-per-project) (a quota on requests or limits requires every container to declare them; creating quotas; usage recalculation; project admins cannot change cluster-level quotas)
- Kubernetes docs: [Resource Quotas](https://kubernetes.io/docs/concepts/policy/resource-quotas/) (compute quota behaviour and the "must specify" requirement)
- Kubernetes docs: [Limit Ranges](https://kubernetes.io/docs/concepts/policy/limit-range/) (default requests/limits, min/max)
- Kubernetes docs: [Resource Management for Pods and Containers](https://kubernetes.io/docs/concepts/configuration/manage-resources-containers/) (limits become cgroup settings; requests drive scheduling)
- Red Hat OpenShift Container Platform 4.18 documentation, Support: [Gathering data about your cluster](https://docs.redhat.com/en/documentation/openshift_container_platform/4.18/html/support/gathering-cluster-data) (`oc adm inspect`, must-gather)
- The exact admission message wording, the file names inside `oc adm inspect` output, and the claim that a project `admin` can only view quotas come from my own working knowledge and the quota page above; I will confirm them on my cluster (`oc auth can-i create resourcequota`) and replace the illustrative text with what it shows.
