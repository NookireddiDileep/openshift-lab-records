# RB-S58: Pods Running but 0/1 Ready and the Route gives 503 (readiness probe checks the wrong path)

| Field | Value |
|---|---|
| **Scenario** | [S58](../scenarios/DO180-RCA-scenario-bank.md) |
| **Area** | Probes · Readiness · Endpoints · Routes · node-level Linux (Ch 4/6) |
| **Lab** | 🟢 own project |
| **Status** | 📋 Ready to run (not yet run on my cluster) |
| **Time** | ~30–45 min (target time to root cause: **20 min**) |

> A runbook is a **plan**, not a record. Once I've run it on my lab and captured real output, it becomes `rca/RCA-0NN-*.md` and this status becomes ✅ Done → RCA-0NN.
>
> **EX280 angle:** configuring readiness probes on a Deployment, and reading Service endpoints to see why a Route has no backend, are both standard application-reliability tasks.
>
> All command output below is **typical output (illustrative)**, not captured from my cluster.

## 1. The ticket (as it would arrive)

| Field | Value |
|---|---|
| **Severity** | Sev 2 (customer-facing site down, no workaround, but no data at risk) |
| **Environment** | OCP 4.18, UPI on virtual machines, 3 control-plane + 3 worker nodes, default Ingress Controller |
| **Time box** | **20 min to root cause** (timer on, collect data before touching anything) |

> **Customer:** "We rolled out version 2.4 of the web app this morning and the whole site shows 'Application is not available'. `oc get pods` says both pods are `Running`, nobody restarted anything, and the logs look normal. Yesterday's version worked."
>
> **Business impact:** public storefront unreachable since the rollout, about 40 minutes ago.
>
> **Already tried:** deleted the pods (same result), checked that the Route exists, restarted the browser/cleared cache.

## 2. Reproduce safely (🟢)

Work only in my own project; all objects are named `rca-s58-*`. Helpers are in [`scripts/runbooks/RB-S58/`](../scripts/runbooks/RB-S58/) and refuse to run in `default`, `openshift-*` or `kube-*`.

```bash
oc new-project rca-s58-lab          # or reuse my own lab project
./scripts/runbooks/RB-S58/break.sh  # healthy httpd + Service + Route, but readiness probe asks for /healthz
```

By hand, the interesting part of the Deployment is:

```yaml
containers:
  - name: web
    image: registry.access.redhat.com/ubi9/httpd-24:latest
    args: ["/bin/sh", "-c", "echo 'rca-s58 ok' > /var/www/html/index.html; exec /usr/bin/run-httpd"]
    readinessProbe:
      httpGet: { path: /healthz, port: 8080 }   # this path does not exist -> 404
      periodSeconds: 5
      failureThreshold: 3
```

> If writing to `/var/www/html` fails on my cluster (the log will say so), I check the image's DocumentRoot with `oc rsh` and adjust, and note what worked. A second variant to try afterwards: keep the path right but set the **port** wrong (`8081`) and compare the event text.

## 3. What you'll see

```
$ oc get pods -l app=rca-s58-web
NAME                           READY   STATUS    RESTARTS   AGE
rca-s58-web-6d8b5f7c94-4xk2p   0/1     Running   0          3m
rca-s58-web-6d8b5f7c94-w8t7n   0/1     Running   0          3m

$ oc get endpoints rca-s58-web
NAME          ENDPOINTS   AGE
rca-s58-web   <none>      3m

$ curl -s -o /dev/null -w '%{http_code}\n' http://rca-s58-web-rca-s58-lab.apps.ocp.example.com/
503
```

Key observations:

- `Running` but `0/1`: the container is alive, the kubelet just does not consider it **Ready**.
- **RESTARTS stays 0.** A failing readiness probe never restarts anything; that is the difference from liveness.
- The Service has **no ready endpoints**, so the router has no backend and answers with its own 503 "Application is not available" page.
- `oc logs` looks normal, because the app is fine. The probe is what is wrong.

## 4. Triage, outside-in

### Collect data first

A snapshot first, so I can work from facts and attach them to the case.

| Artifact | Command | What it tells me / where to look |
|---|---|---|
| Project snapshot | `oc adm inspect ns/rca-s58-lab --dest-dir=inspect-s58` | One folder with pods, events, endpoints, services, routes, deployments. Look at `namespaces/<ns>/core/events.yaml` (the probe failures) and `core/endpoints.yaml` (`notReadyAddresses`). As a project admin I may get a partial result if some resources are forbidden; the namespace objects are what matter here. |
| Events | `oc get events --sort-by=.lastTimestamp` | The decisive evidence: `Unhealthy … Readiness probe failed: HTTP probe failed with statuscode: 404`. |
| Pod detail | `oc describe pod <pod>` | Conditions (`Ready False`, `ContainersReady False`), the probe definition, `Restart Count: 0`. |
| Logs | `oc logs <pod>` and `oc logs <pod> --previous` | Normal start-up and access log; `--previous` says "previous terminated container not found", which confirms there was no restart. |
| Platform health | `oc get co` | Rules out "the router or the cluster is broken": ingress, authentication and dns should be `Available=True`, `Degraded=False`. |
| Node view (if the cause is not obvious) | `oc debug node/<node> -- chroot /host curl -s -o /dev/null -w '%{http_code}\n' http://<podIP>:8080/healthz` | Does what the kubelet does, from the node itself: the answer is `404`, so the app is reachable and the path is wrong. Needs a user allowed to debug nodes. |
| Kubelet log (node level) | `oc debug node/<node>` → `chroot /host` → `journalctl -u kubelet --since "30 min ago" \| grep -i readiness` | The kubelet runs the probes, not the router. Probe failures may be logged only at higher verbosity, so I treat events as the reliable source and the journal as a bonus. |
| Full must-gather | `oc adm must-gather` (cluster-admin) | Not needed here. I would attach one only if the symptom pointed at the router or the node: look in `namespaces/openshift-ingress/` for router pods and `cluster-scoped-resources/core/nodes/` for node conditions. `sos report` is for a node that is itself unhealthy, which this is not. |

### Steps

| # | Command | What it tells you |
|---|---|---|
| 1 | `oc get pods -l app=rca-s58-web` | `Running` but `0/1`, restarts 0: alive but not Ready. |
| 2 | `oc get route,svc,endpoints` | Route and Service exist; endpoints `<none>`: the problem is between pods and Service. |
| 3 | `oc get endpoints rca-s58-web -o yaml` | Pod IPs listed under `notReadyAddresses` mean the selector matches and the pods are simply not Ready. An empty object means the selector matches nothing. |
| 4 | `oc get events --sort-by=.lastTimestamp` | `Readiness probe failed: HTTP probe failed with statuscode: 404` names the status code. |
| 5 | `oc get deploy rca-s58-web -o jsonpath='{.spec.template.spec.containers[0].readinessProbe}'` | The path and port being probed (`/healthz`, `8080`). |
| 6 | `oc rsh deploy/rca-s58-web curl -s -o /dev/null -w '%{http_code}\n' localhost:8080/healthz` then the same for `/` | `/healthz` gives 404 and `/` gives 200: the app is healthy, the probe asks the wrong question. |
| 7 | `oc rollout history deploy/rca-s58-web` / `oc diff` against the previous revision | Shows the probe path changed in the new version. |

Typical events (illustrative):

```
Warning  Unhealthy  kubelet  Readiness probe failed: HTTP probe failed with statuscode: 404
```

### Hypotheses

| Hypothesis | Ruled in / out by |
|---|---|
| Router or Ingress Controller broken | **Out:** `oc get co` healthy, other routes in the cluster work. |
| Route points at the wrong Service | **Out:** `oc get route -o yaml` → `spec.to.name` is `rca-s58-web`. |
| Service selector does not match the pod labels ([S27](../scenarios/DO180-RCA-scenario-bank.md)) | **Out:** endpoints are present under `notReadyAddresses`; with a bad selector the endpoints object would be empty. |
| Service `targetPort` ≠ container port ([S28](../scenarios/DO180-RCA-scenario-bank.md)) | **Out:** endpoints would be *ready* and the failure would be a connection refused to the pod port. |
| App crashing / restarting | **Out:** restarts 0, logs clean, `--previous` empty. |
| Liveness probe killing the pod ([S56](../scenarios/DO180-RCA-scenario-bank.md)) | **Out:** no `Killing` events, restart counter flat. |
| **Readiness probe failing** | **In:** `Readiness probe failed … 404` in events, `Ready False` in conditions, and the manual `curl` shows `/healthz` is 404 while `/` is 200. |

## 5. Root cause(s)

The **readiness probe asks for a path the application does not serve** (`/healthz` returns 404), so the kubelet never marks the pods Ready. Pods that are not Ready are kept out of the Service endpoints, the router has no backend, and every request gets a 503. The app itself is fine.

Typical reasons behind this ticket:

1. The probe path was changed in a new release (or copied from a template for another framework) and the app has no such endpoint.
2. The probe port is wrong (for example probing 8081 while the app listens on 8080), which gives `connection refused` instead of 404.
3. The probe needs a scheme, header or auth the app expects (`HTTPS` vs `HTTP`, a 302 redirect, or a 401), and anything outside 200–399 counts as a failure.
4. A probe that checks dependencies (database, queue) fails while the dependency is down; for readiness that is sometimes intended, but it needs to be a deliberate choice.

5 Whys: site down → router has no backend → Service has no ready endpoints → pods not Ready → readiness probe gets 404 → probe path not served by this version → the probe was changed without being tested against the running app, and the pipeline did not wait for the rollout to be healthy.

## 6. Fix

Point the probe at a path the app really serves, or add the endpoint to the app.

```bash
./scripts/runbooks/RB-S58/fix.sh
# by hand, the same thing:
oc set probe deployment/rca-s58-web --readiness --get-url=http://:8080/ \
  --period-seconds=5 --failure-threshold=3
oc rollout status deployment/rca-s58-web
```

Notes:

- Changing the probe changes the pod template, so a **new rollout** starts.
- If the fix is not obvious and a good previous revision exists, `oc rollout undo deployment/<name>` is the fast mitigation. Note that a bad readiness probe normally **stalls** a RollingUpdate and leaves some old pods serving; in this ticket the customer's pod deletion made it worse.
- If the right check is an application health endpoint, ask the developers to add one (for example `/healthz`) and keep it cheap.

## 7. Verify

```bash
oc get pods -l app=rca-s58-web          # 1/1 Ready, restarts 0
oc get endpoints rca-s58-web            # two pod IPs, nothing under notReadyAddresses
curl -s -o /dev/null -w '%{http_code}\n' http://$(oc get route rca-s58-web -o jsonpath='{.spec.host}')/   # 200
./scripts/runbooks/RB-S58/verify.sh     # runs the checks above
```

Typical output (illustrative):

```
NAME                           READY   STATUS    RESTARTS   AGE
rca-s58-web-7b9c6d8f5-h2m9q    1/1     Running   0          40s
rca-s58-web-7b9c6d8f5-r5z8c    1/1     Running   0          40s

NAME          ENDPOINTS                           AGE
rca-s58-web   10.0.0.x:8080,10.0.0.y:8080         6m
```

## 8. Prevention (what would stop this happening again)

- **Test the probe against the running container** (`oc rsh … curl`) before it goes into the manifest.
- **Gate the pipeline on `oc rollout status --timeout=…`**: a rollout whose pods never become Ready fails the release instead of being declared done.
- **Keep readiness (traffic) and liveness (restart) separate**, and keep each cheap; readiness may reflect the app's ability to serve, liveness should check only the process ([S57](../scenarios/DO180-RCA-scenario-bank.md)).
- **Standardise the health endpoint** across services (one path, one port) so templates cannot drift.
- **Alert on `kube_deployment_status_replicas_unavailable > 0` for several minutes**, and on routes with no ready endpoints.
- Use `maxUnavailable: 0` / a sensible `maxSurge` so a bad release stalls instead of replacing healthy pods.

## 9. Evidence to capture when I run it (for the RCA)

- [ ] `oc get pods` showing `Running` / `0/1` with RESTARTS 0
- [ ] `oc get endpoints` with `<none>` and the YAML showing `notReadyAddresses`
- [ ] The Route returning 503 (`curl -s -o /dev/null -w '%{http_code}'`)
- [ ] `oc get events`: the exact `Readiness probe failed` message
- [ ] `oc describe pod` conditions and the probe definition
- [ ] `curl` inside the pod: `/healthz` → 404, `/` → 200
- [ ] Node-level check: `oc debug node/<node>` + `chroot /host curl http://<podIP>:8080/healthz` → 404; note whether `journalctl -u kubelet` shows the probe failure
- [ ] The fix applied and pods reaching 1/1, endpoints populated, Route 200
- [ ] Bonus: wrong **port** variant, and record `connection refused` versus `statuscode: 404`
- [ ] Bonus: `oc adm inspect ns/rca-s58-lab` and note where in the output the events and endpoints live
- [ ] Time to root cause (target 20 min) and which command found it fastest
- [ ] Sanitise per the [checklist](../SANITISE-CHECKLIST.md) before committing

## 10. Interview: "Pods are Running but the Route gives 503. How do you troubleshoot it?"

**60-second answer.** "I work from the outside in. The Route exists, so I look at the Service endpoints: if they're empty, either the selector doesn't match or the pods aren't Ready. `oc get pods` shows `Running 0/1` with zero restarts, so they're alive but not Ready, and the endpoints object lists them under `notReadyAddresses`, which rules out a selector problem. Events then show `Readiness probe failed: HTTP probe failed with statuscode: 404`. I confirm by curling the probe path and `/` from inside the pod: the app is healthy and the probe is asking for a path that doesn't exist. I fix the probe, watch the rollout and check endpoints and the Route. To prevent it, I test probes against the running container and gate the pipeline on rollout status."

### 2-minute case explanation

"The customer reported a 503 on the whole site after a release, with both pods Running. **Symptom:** the router's 'Application is not available' page, pods `Running` but `0/1`, no restarts. **Data collected:** I took an `oc adm inspect` of the project, the events, `oc get co` to rule out the platform, and the endpoints YAML. The endpoints listed both pods under `notReadyAddresses`, so the Service selector was fine and the pods were simply not Ready. **Root cause:** the events said `Readiness probe failed: statuscode 404`; the new release's probe pointed at `/healthz`, which the application doesn't serve. I proved it by curling the path from inside the pod and from the node with `oc debug node` and `chroot /host`: `/healthz` gave 404, `/` gave 200. **Fix:** I changed the probe path to one the app serves and watched the rollout; endpoints filled, the Route returned 200. If we'd had a good previous revision, `oc rollout undo` was the faster mitigation. **Prevention:** test probes against the running container, gate the pipeline on `oc rollout status`, and alert on deployments with unavailable replicas."

**Panel follow-up questions**

1. *"Why didn't the old pods keep serving during the rollout?"* With the default RollingUpdate the new ReplicaSet scales up while the old one scales down only as new pods become Ready. If the new pods never become Ready the rollout stalls and the old pods should keep serving; they only went away here because the customer deleted the pods, or because `maxUnavailable` let old pods be removed. Setting `maxUnavailable: 0` and gating on rollout status protects against it.
2. *"What's the difference between a failing readiness and a failing liveness probe?"* Readiness only removes the pod from Service endpoints (no restart, `RESTARTS` stays 0). Liveness makes the kubelet kill and restart the container, so the counter climbs and I see `Killing` events.

### Customer update (to post on the case)

> **Update:** The 503 is caused by the new release's readiness probe checking `/healthz`, a path the application does not serve (HTTP 404). The pods are healthy but never marked Ready, so the Route has no backend.
> **Action taken:** The probe has been pointed at a path the app serves and the deployment rolled out; both pods are Ready, endpoints are populated and the site returns 200.
> **Next steps:** Please confirm the site from your side. We recommend adding a real health endpoint in the next release, testing probes against a running container before deploy, and gating the pipeline on rollout status. We'll keep the case open for 24 h for monitoring.

## 11. Clean up

```bash
oc delete route/rca-s58-web service/rca-s58-web deployment/rca-s58-web --ignore-not-found
rm -rf inspect-s58
# or, if the project was only for this: oc delete project rca-s58-lab
```

## Sources

- Kubernetes docs: [Liveness, Readiness, and Startup Probes](https://kubernetes.io/docs/concepts/workloads/pods/probes/) (readiness failure removes the pod from Service endpoints; a probe succeeds on HTTP 200–399)
- Kubernetes docs: [Configure Liveness, Readiness and Startup Probes](https://kubernetes.io/docs/tasks/configure-pod-container/configure-liveness-readiness-startup-probes/)
- Kubernetes docs: [Deployments, rolling update](https://kubernetes.io/docs/concepts/workloads/controllers/deployment/#rolling-update-deployment) (`maxUnavailable`, `maxSurge`)
- Red Hat OpenShift Container Platform 4.18 documentation: [docs.redhat.com](https://docs.redhat.com/en/documentation/openshift_container_platform/4.18) (applications → health checks; support → gathering data, `oc adm inspect`, must-gather)
- The exact event wording varies slightly between versions; I'll replace the illustrative output with what my cluster actually prints.
