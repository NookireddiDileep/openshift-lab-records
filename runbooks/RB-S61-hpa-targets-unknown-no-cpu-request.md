# RB-S61: HPA isn't scaling, TARGETS shows `<unknown>/60%` (no CPU request on the container)

| Field | Value |
|---|---|
| **Scenario** | [S61](../scenarios/DO180-RCA-scenario-bank.md) |
| **Area** | Autoscaling · HPA · Resource requests · Metrics API |
| **Lab** | 🟢 own project (reading the metrics stack in `openshift-monitoring` needs cluster-admin; I treat that part as a walkthrough if I don't have it) |
| **Status** | 📋 Ready to run (not yet run on my cluster) |
| **Time** | ~30 min · **target time to root cause: 15 min** |

> A runbook is a **plan**, not a record. Once I've run it on my lab and captured real output, it becomes `rca/RCA-0NN-*.md` and this status becomes ✅ Done → RCA-0NN.
>
> **EX280 angle:** configuring an HPA, setting requests/limits with `oc set resources`, and explaining why autoscaling does not react are core application-scaling skills. Related story: [OCP-023](../stories/DO180/OCP-023-hpa-cpu-autoscaling.md) (the working version of this setup).
>
> All command output below is **typical output (illustrative)**, not captured from my cluster.

## 1. The ticket (as it would arrive)

| Field | Value |
|---|---|
| **Case** | Support case drill (mock) |
| **Severity** | **Sev 2**: the app slows down at peak because it does not scale; users are affected at busy times, not an outage |
| **Environment** | OpenShift Container Platform 4.18, bare-metal UPI, 3 control-plane + 3 worker nodes (each 8 vCPU / 32 GiB), RHCOS, OVN-Kubernetes |
| **Time box** | **15 min to root cause**, 25 min including the customer update. Start a timer. |

**Symptom, in the customer's words:**

> "We set up autoscaling for our web service, 2 to 5 pods at 60% CPU. During yesterday's sale the service was crawling and it stayed at 2 pods the whole time. `oc get hpa` says `<unknown>/60%`. The cluster has plenty of capacity. Is autoscaling broken on this cluster?"

**Business impact:** slow responses at peak load; the next promotion is in three days.

**What the customer already tried:** deleted and recreated the HPA, changed the target from 60% to 50%, checked that `oc adm top pods` works (it does), and scaled manually to 4 pods during the sale as a stop-gap.

## 2. Reproduce safely (🟢)

Work only in my own project; objects are named `rca-s61-*`. Helpers are in [`scripts/runbooks/RB-S61/`](../scripts/runbooks/RB-S61/) and refuse to run in `default`, `openshift-*` or `kube-*`.

```bash
oc new-project rca-s61-lab        # or reuse my own lab project
./scripts/runbooks/RB-S61/break.sh         # Deployment WITHOUT a CPU request + HPA (min 2, max 5, 60% CPU)
```

The Deployment is a plain UBI httpd container with **no `resources.requests`**. The HPA is valid in every other way:

```yaml
metrics:
  - type: Resource
    resource:
      name: cpu
      target: { type: Utilization, averageUtilization: 60 }
```

If my project has a LimitRange with `defaultRequest.cpu`, pods get a request injected and the problem will **not** reproduce; that is itself a useful finding (see hypothesis C).

## 3. What you'll see

```
$ oc get hpa rca-s61-web
NAME          REFERENCE                TARGETS              MINPODS   MAXPODS   REPLICAS   AGE
rca-s61-web   Deployment/rca-s61-web   <unknown>/60%        2         5         2          3m

$ oc describe hpa rca-s61-web | sed -n '/Conditions/,$p'
Conditions:
  Type           Status  Reason                   Message
  ----           ------  ------                   -------
  AbleToScale    True    SucceededGetScale        the HPA controller was able to get the target's current scale
  ScalingActive  False   FailedGetResourceMetric  the HPA was unable to compute the replica count: failed to get cpu utilization: missing request for cpu in container web of Pod rca-s61-web-5c9d7b8f6-abcde
Events:
  Warning  FailedGetResourceMetric  ...  horizontal-pod-autoscaler  failed to get cpu utilization: missing request for cpu in container web of Pod rca-s61-web-5c9d7b8f6-abcde
```

Key observations:

- `<unknown>` means the HPA **could not compute a number**; it does not mean "zero". The **condition message** tells you why. Read `oc describe hpa`, not just the table.
- `ScalingActive=False` with `missing request for cpu` points at the **workload**. A different message (`unable to get metrics for resource cpu: no metrics returned from resource metrics API`) points at the **metrics pipeline**. Those are two different cases.
- `oc adm top pods` can work fine and the HPA can still be `<unknown>`: `top` shows raw usage; the HPA needs usage **divided by the request**.

## 4. Triage, outside-in

### Collect data first (before I change anything)

Goal: decide in a few minutes whether this is a **workload** problem (no request) or a **platform** problem (no metrics). About 4 minutes. This is an application-level question, so I do not open a node shell unless the metrics path turns out to be broken.

| # | Artifact | Command | What it tells me / where to look |
|---|---|---|---|
| 1 | The HPA, in full | `oc describe hpa rca-s61-web` and `oc get hpa rca-s61-web -o yaml` | `status.conditions` (`ScalingActive`, `AbleToScale`, `ScalingLimited`) with the exact message; `spec.metrics`; `status.currentMetrics` (empty when unknown). **This one object usually names the root cause.** |
| 2 | Targeted inspect of the project | `oc adm inspect ns/rca-s61-lab` | In the output folder: `namespaces/rca-s61-lab/autoscaling/horizontalpodautoscalers.yaml` (conditions), `…/apps/deployments.yaml` (`resources` of every container), `…/core/events.yaml`. Good as an attachment for the case. |
| 3 | Cluster health | `oc get co` | `monitoring` and `kube-apiserver` should be `Available=True, Degraded=False`. A degraded `monitoring` operator would point at the metrics path. |
| 4 | Is the resource-metrics API served? | `oc get apiservice v1beta1.metrics.k8s.io` and `oc adm top pods -n rca-s61-lab` | `AVAILABLE=True` and numbers from `top` mean the pipeline works. If `top` fails or the APIService is `False`, go platform-side. |
| 5 | The metrics backend (needs admin) | `oc get pods -n openshift-monitoring` and `oc logs -n openshift-monitoring deploy/<metrics-backend> --tail=50` | The component that serves `metrics.k8s.io` runs here (the name depends on the OCP version; I look at what `oc get apiservice v1beta1.metrics.k8s.io -o yaml` says about the backing Service). Errors here mean no metrics for anyone, not just my app. |
| 6 | Per-container requests | `oc get deploy rca-s61-web -o jsonpath='{range .spec.template.spec.containers[*]}{.name}{"\t"}{.resources}{"\n"}{end}'` | **Every** container in the pod needs a CPU request, sidecars and init-style helpers included. One container without it is enough to give `<unknown>`. |
| 7 | Node-level check (only if metrics are missing for pods on one node) | `oc debug node/<node>` → `chroot /host` → `systemctl status kubelet crio`, `journalctl -u kubelet --since "-30min" \| grep -i -E "stats|cadvisor|metrics"`, `crictl stats` | The kubelet is the source of container CPU numbers (cAdvisor). If the kubelet or CRI-O is unhealthy on that node, pods there have no metrics. `crictl stats` shows what the runtime itself sees. |
| 8 | Full bundle (escalation only) | `oc adm must-gather` | In it: `namespaces/openshift-monitoring/` (pod logs of the metrics components), `cluster-scoped-resources/apiregistration.k8s.io/apiservices/`. Too heavy for a missing-request case. |
| 9 | Node bundle (escalation only) | `oc debug node/<node>` → `chroot /host` → `toolbox` → `sos report` | OS evidence if a node's kubelet misbehaves. Not needed here. |

I would **not** collect a must-gather or sosreport for this unless steps 3–4 show the platform is at fault: the HPA condition already states the reason.

### Triage steps

| # | Command | What it tells you |
|---|---|---|
| 1 | `oc get hpa` | `TARGETS` `<unknown>/60%` with `REPLICAS` stuck at the minimum. A number such as `3%/60%` would mean the HPA works and the app is simply idle. |
| 2 | `oc describe hpa rca-s61-web` | The condition message: `missing request for cpu in container web` (workload) vs `no metrics returned from resource metrics API` / `unable to get metrics` (platform) vs `the server could not find the requested resource` (wrong `scaleTargetRef`). |
| 3 | `oc get deploy rca-s61-web -o jsonpath='{.spec.template.spec.containers[*].resources}{"\n"}'` | `{}` means no request. This is the usual culprit. |
| 4 | `oc get limitrange,resourcequota -n rca-s61-lab` | Whether a LimitRange could inject defaults (`defaultRequest`) and whether a quota will block the extra pods once scaling works. |
| 5 | `oc adm top pods -l app=rca-s61-web` | Usage numbers appear, so the metrics API is fine. This rules out the platform in one command. |
| 6 | `oc get apiservice v1beta1.metrics.k8s.io` | `Available=True`. Confirms the aggregated API is registered and healthy. |
| 7 | `oc get pods -l app=rca-s61-web` | Pods `Running` and `Ready`. HPA ignores pods that are not Ready or are still starting; brand-new pods can show `<unknown>` for a minute or two. |
| 8 | `oc get hpa rca-s61-web -o jsonpath='{.spec.scaleTargetRef}{"\n"}'` | Name and kind match the real Deployment. A typo gives a different error (`FailedGetScale`). |

**Hypotheses and how each is ruled in or out:**

| Hypothesis | Rule in | Rule out |
|---|---|---|
| **A. A container has no CPU request** | Condition says `missing request for cpu in container X`; `resources: {}` in the Deployment | Every container has `requests.cpu` |
| B. The metrics pipeline is down | `oc adm top pods` fails; APIService not `Available`; HPA message `no metrics returned from resource metrics API` for **every** HPA in the cluster | `top` shows numbers for my pods |
| C. A LimitRange or admission rule changes the picture | LimitRange `defaultRequest` exists but the Deployment was created before it (old pods have no request), or a quota blocks scale-out | No LimitRange; or pods show a request in `oc get pod -o yaml` |
| D. Just started: no metric samples yet | Pods are a minute or two old; message says `did not receive metrics for targeted pods (pods might be unready)` | Pods have been Ready for many minutes and the message persists |
| E. The metric is the wrong kind for this workload | HPA on `memory` for an app whose memory never drops, or `type: Utilization` without a request | HPA uses CPU and the app has a CPU request |
| F. HPA points at the wrong target | `FailedGetScale` / `the server could not find the requested resource` | `AbleToScale=True` |
| G. App is truly idle and HPA works | `TARGETS` shows a real number below the target | `<unknown>` |

## 5. Root cause(s)

The Deployment's container has **no CPU request**. For a CPU `Utilization` target, the HPA computes `average(pod CPU usage ÷ pod CPU request)`. With no request there is no denominator, so the HPA reports `<unknown>`, sets `ScalingActive=False`, and keeps the replica count unchanged. The metrics API was healthy the whole time (`oc adm top pods` worked), which is why the customer assumed "autoscaling is broken".

Contributing causes:

1. `oc adm top` shows usage, so it looked as if everything the HPA needs was present; the request is a separate requirement.
2. The manifest was copied from a dev environment where a LimitRange injected a default request; production has none.
3. Nobody read the HPA's conditions, only the one-line table.
4. No alert on `ScalingActive=False`, so the HPA was silently inactive for weeks.

5 Whys: slow service at peak → stayed at 2 pods → HPA could not compute utilization → no CPU request on the container → manifest relied on an environment default → no review or alert covered HPA health.

## 6. Fix

Give every container a realistic CPU request (and a limit). In the lab I use small values.

```bash
./scripts/runbooks/RB-S61/fix.sh
# by hand, the same thing:
oc set resources deployment/rca-s61-web \
  --requests=cpu=100m,memory=64Mi --limits=cpu=200m,memory=128Mi
oc rollout status deployment/rca-s61-web
oc get hpa rca-s61-web -w        # wait for a number to replace <unknown> (about a minute)
```

Notes:

- The percentage is relative to the **request**, so choose it from measured usage. A request that is too low makes the HPA scale out too eagerly; too high, and it never reaches the target. A target of 60% on a 100m request means "scale when pods average about 60m".
- Changing resources rolls the pods, which is fine for a stateless web app; I would pick a quiet moment for a production service.
- Setting the request does **not** need a change to the HPA object. Do not delete and recreate it.
- If the cause had been hypothesis B (metrics pipeline), the fix is in the platform (restore the metrics components in `openshift-monitoring`), not in the application.
- During the incident, a manual `oc scale deploy/rca-s61-web --replicas=4` is a valid stop-gap; the HPA will take over again once it can read metrics (it respects its min/max).

## 7. Verify

```bash
./scripts/runbooks/RB-S61/verify.sh
```

Typical output (illustrative):

```
>> HPA (TARGETS should be a number like 1%/60%, not <unknown>)
NAME          REFERENCE                TARGETS      MINPODS   MAXPODS   REPLICAS   AGE
rca-s61-web   Deployment/rca-s61-web   1%/60%       2         5         2          9m
>> HPA conditions
AbleToScale=True (ReadyForNewScale): recommended size matches current size
ScalingActive=True (ValidMetricFound): the HPA was able to successfully calculate a replica count from cpu resource utilization (percentage of request)
ScalingLimited=True (TooFewReplicas): the desired replica count is less than the minimum replica count
```

Then prove that it scales: burn CPU in one pod for a couple of minutes and watch `oc get hpa -w` (the same method as [OCP-023](../stories/DO180/OCP-023-hpa-cpu-autoscaling.md): `oc exec <pod> -- sh -c 'timeout 180 sha256sum /dev/zero'` is enough, with a 200m limit). Replicas should rise above 2 and fall back after the 5-minute scale-down stabilization window.

## 8. Prevention (what would stop this happening again)

- **Requests are mandatory for anything with an HPA.** Put the request in the same manifest or Helm/Kustomize base as the HPA, never rely on a LimitRange default being there.
- **Project defaults:** a LimitRange with `defaultRequest`/`default` and `max`, so forgotten values get a sane default instead of nothing (and a typo cannot ask for 100 cores; see [RB-S59](RB-S59-pod-pending-insufficient-cpu.md)).
- **CI check:** fail the pipeline if a Deployment referenced by an HPA has a container without `requests.cpu`.
- **Alerting:** alert on HPA conditions (`ScalingActive=False` for more than 10 minutes) and on HPAs stuck at max replicas, using the cluster monitoring metrics for HPA status (`kube_horizontalpodautoscaler_status_condition`).
- **Load test before launches:** a short CPU burn in staging proves the whole chain (request → metric → scale-out) works.
- **Runbook note for on-call:** "HPA `<unknown>` → read the condition message; `missing request` = workload, `no metrics` = platform."

## 9. Evidence to capture when I run it (for the RCA)

- [ ] `oc get hpa` showing `<unknown>/60%` and the replica count.
- [ ] `oc describe hpa` Conditions and Events with the exact message (names sanitised).
- [ ] `oc adm top pods` working at the same time (proves the metrics API is healthy).
- [ ] `oc get apiservice v1beta1.metrics.k8s.io` output.
- [ ] The Deployment's `resources` before and after the fix.
- [ ] `oc get hpa` after the fix with a real percentage, and the conditions with `ScalingActive=True`.
- [ ] A scale-out under a short CPU burn, with timings.
- [ ] Experiment 1: add a second container (sidecar) with no request and see `<unknown>` again; this is a very common real cause.
- [ ] Experiment 2 (if I have admin): look at which pods in `openshift-monitoring` back the metrics API.
- [ ] How long it took me to reach the root cause with the timer on.
- [ ] Any difference from the illustrative output above.

## 10. Interview: "Walk me through how you'd troubleshoot …" (a 60-second answer)

> "`<unknown>` on an HPA means it couldn't compute a value, so I read the HPA's conditions with `oc describe hpa`. The message tells me which side is at fault: `missing request for cpu` is the workload, `no metrics returned from the resource metrics API` is the platform. I confirm the platform side with `oc adm top pods` and `oc get apiservice v1beta1.metrics.k8s.io`; both were fine. Then I look at the Deployment: no CPU request on the container. CPU utilization is usage divided by request, so without a request the HPA can't scale. I set a request and limit with `oc set resources`, and within about a minute the target shows a real percentage and ScalingActive turns True. I'd confirm with a short CPU burn. To prevent it: requests in the same manifest as the HPA, a LimitRange with defaults, and an alert on ScalingActive being False."

### The 2-minute case explanation (to a senior support engineer)

- **Symptom:** a service with an HPA (2–5 pods, 60% CPU) stayed at 2 pods during a traffic peak and was slow. `oc get hpa` showed `<unknown>/60%`.
- **Data collected:** `oc describe hpa` (conditions and events), a targeted `oc adm inspect` of the project, `oc get co`, `oc adm top pods` and the `metrics.k8s.io` APIService status, the Deployment's resources, and the LimitRange and quota in the project. I would only go to the node (`oc debug node` → `chroot /host`, `journalctl -u kubelet`, `crictl stats`) if metrics were missing for pods on a single node; a must-gather and sosreport were not needed.
- **Root cause:** the container had no CPU request. The HPA calculates utilization as usage divided by request, so it reported `<unknown>` and `ScalingActive=False` and never changed the replica count. The metrics API worked normally.
- **Fix:** set a CPU request and limit on the Deployment; the HPA then showed a real percentage and scaled under a test load. As a stop-gap during the incident, the replicas were scaled manually.
- **Prevention:** requests shipped with the HPA manifest, a LimitRange with defaults and maximums, a CI check, and an alert on HPAs with `ScalingActive=False`.

**Follow-up questions a panel might ask:**

1. *"The HPA shows `<unknown>` for every application in the cluster, not just this one. What do you check?"* That points at the platform. I check `oc adm top pods` and the `v1beta1.metrics.k8s.io` APIService, then the monitoring operator (`oc get co monitoring`) and the pods in `openshift-monitoring` that serve the resource-metrics API, including their logs. If a single node is the common factor, I check the kubelet on that node (`oc debug node` → `chroot /host` → `journalctl -u kubelet`).
2. *"Why does the HPA keep 5 replicas for several minutes after the load has gone?"* That is the scale-down stabilization window (5 minutes by default): the controller uses the highest recommendation from that window so it does not flap. It is expected behaviour, not a fault, and it can be tuned with the `behavior` field of the HPA.

### Customer update (to post on the case)

> **Update:** We found why autoscaling did not react. The HPA could not calculate CPU utilization because the application's container has no CPU request, so it reported `<unknown>` and did nothing. The cluster's metrics were healthy.
> **Done:** we set a CPU request and limit on the Deployment; the HPA now reports a real percentage and scaled out under a test load.
> **Next:** please review the request value against your real usage before the promotion. We recommend shipping requests together with the HPA manifest, a LimitRange with defaults, and an alert for HPAs that are not active.

## 11. Clean up

```bash
oc delete hpa rca-s61-web
oc delete deployment rca-s61-web
# or, if the project was only for this: oc delete project rca-s61-lab
rm -rf inspect.local.*      # the oc adm inspect output, if I collected it
```

## Sources

- Kubernetes docs: [Horizontal Pod Autoscaling](https://kubernetes.io/docs/tasks/run-application/horizontal-pod-autoscale/) (utilization is relative to the request; scale-down stabilization; `behavior`)
- Kubernetes docs: [Resource metrics pipeline](https://kubernetes.io/docs/tasks/debug/debug-cluster/resource-metrics-pipeline/) (`metrics.k8s.io` and `kubectl top`)
- Red Hat Knowledge Base: [The HPA was unable to compute the replica count: missing request for cpu on container](https://access.redhat.com/solutions/5102451) (the condition message; requires a Red Hat login to read in full)
- Red Hat OpenShift Container Platform 4.18 documentation, Nodes: [Automatically scaling pods with the horizontal pod autoscaler](https://docs.redhat.com/en/documentation/openshift_container_platform/4.18/html/nodes/nodes-pods-autoscaling)
- Red Hat OpenShift Container Platform 4.18 documentation, Support: [Gathering data about your cluster](https://docs.redhat.com/en/documentation/openshift_container_platform/4.18/html/support/gathering-cluster-data) (`oc adm must-gather`, `oc adm inspect`, sosreport/toolbox)
- Exact message wording, the name of the component that serves the metrics API in `openshift-monitoring` for a given OCP version, and paths inside `oc adm inspect` output are from my own working knowledge and vary by version; I'll replace them with what my cluster actually shows.
