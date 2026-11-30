# RB-S28: Route returns 503 although pods are Running and the Service has endpoints (Service targetPort ≠ container port)

| Field | Value |
|---|---|
| **Scenario** | [S28](../scenarios/DO180-RCA-scenario-bank.md) |
| **Area** | Services · Routes · Endpoints · Pod networking · node-level Linux (Ch 4) |
| **Lab** | 🟢 own project (the optional node-level step in section 4 needs cluster-admin) |
| **Status** | 📋 Ready to run (not yet run on my cluster) |
| **Time** | ~30–45 min (target time to root cause: 20 min) |

> A runbook is a **plan**, not a record. Once I've run it on my lab and captured real output, it becomes `rca/RCA-0NN-*.md` and this status becomes ✅ Done → RCA-0NN.
>
> **EX280 angle:** exposing a Service through a Route and troubleshooting "route exists but the app is not reachable" is core application-networking work. Reading Service → Endpoints → pod port is the habit that makes it fast.
>
> All command output below is **typical output (illustrative)**, not captured from my cluster.

## 1. The ticket (as it would arrive)

| Field | Value |
|---|---|
| **Severity** | Sev 2 – a customer-facing app is down, no workaround, the rest of the cluster is fine |
| **Environment** | OpenShift 4.18, bare-metal/UPI-style platform, 3 control-plane + 3 workers, OVN-Kubernetes, default IngressController |
| **Time box** | **20 minutes to root cause** (set a timer; write the case explanation at the end) |

> "We deployed the new version of our web app this afternoon. `oc get pods` shows everything Running and Ready, and the Service even lists endpoints, but the URL gives the red 'Application is not available' page (HTTP 503). It worked in the test project last week. Nothing changed on the router that we know of."

- **Business impact:** the customer portal is unreachable for external users.
- **Customer already tried:** deleted the pods (new ones came up, same 503), recreated the Route (same result), checked the Route host spelling.

## 2. Reproduce safely (🟢)

Work only in my own project; objects are named `rca-s28-*`. Helpers are in [`scripts/runbooks/RB-S28/`](../scripts/runbooks/RB-S28/) and refuse to run in `default`, `openshift-*` or `kube-*`.

```bash
oc new-project rca-s28-lab        # or reuse my own lab project
./scripts/runbooks/RB-S28/break.sh         # 2-replica httpd app + Service with the wrong targetPort + Route
```

By hand, the mistake is one number in the Service. The container (UBI httpd image) listens on **8080**:

```yaml
apiVersion: v1
kind: Service
metadata:
  name: rca-s28-web
spec:
  selector:
    app: rca-s28-web      # selector is correct, so endpoints DO exist
  ports:
    - name: http
      port: 8080
      targetPort: 8081    # <-- the mistake: nothing listens on 8081
```

Then `oc expose service/rca-s28-web` to create the Route.

## 3. What you'll see

```
$ oc get pods -l app=rca-s28-web
NAME                           READY   STATUS    RESTARTS   AGE
rca-s28-web-7c9d5b8f4-4zq2m    1/1     Running   0          4m
rca-s28-web-7c9d5b8f4-m8k7t    1/1     Running   0          4m

$ oc get endpoints rca-s28-web
NAME          ENDPOINTS                           AGE
rca-s28-web   10.0.0.15:8081,10.0.0.22:8081   4m

$ curl -s -o /dev/null -w '%{http_code}\n' http://rca-s28-web-rca-s28-lab.apps.ocp.example.com/
503
```

Key observations:

- Pods are **Ready and have no restarts**: with no readiness probe, "Running" only means the process started. Nothing checks the port.
- The Service **does have endpoints**, so this is not the selector problem of [S27](../scenarios/DO180-RCA-scenario-bank.md) (`<none>`). The tell is in the *port* of each endpoint: `:8081`, while the container serves on `8080`.
- The 503 comes from the **router**: it picked a backend (`10.0.0.15:8081`), the connection was refused, and HAProxy answered with the "Application is not available" page.
- `oc logs` for the app is clean: the app never received a request.

## 4. Triage, outside-in

### Collect data first

For a 20-minute case I collect small and targeted first, and escalate only if the problem does not sit in the project.

| # | Artifact (command) | What it tells you | Where to look |
|---|---|---|---|
| 1 | `oc get co` | Are the ingress, network and DNS operators healthy? All `AVAILABLE=True`, `DEGRADED=False` rules out "the router is broken" and points back at this one app. | `ingress`, `network`, `dns` rows |
| 2 | `oc adm inspect ns/rca-s28-lab` | A namespace-scoped dump of pods, Services, Endpoints, Routes, events and pod logs that I can attach to the case. Much smaller than a full must-gather. | `inspect.local.*/namespaces/rca-s28-lab/core/` → `services.yaml`, `endpoints.yaml`, `pods/`; `…/route.openshift.io/routes.yaml` |
| 3 | `oc adm inspect ns/openshift-ingress` | The router Deployment, pods and their logs, only if step 1 or the symptoms suggest the router itself. | `…/openshift-ingress/pods/router-default-*/` |
| 4 | `oc get events -n rca-s28-lab --sort-by=.lastTimestamp` | Warnings such as failed probes, scheduling or image problems. For this case I expect **no** warnings, which is itself a clue: the platform thinks everything is fine. | Last 10–15 lines |
| 5 | `oc logs deploy/rca-s28-web` and `--previous` | Is the app up and what port does it say it listens on? Is it receiving requests at all? | First lines (start-up banner), then any access log |
| 6 | `oc adm must-gather` | Only if the cause is **not** inside the project (several apps affected, operators degraded). It is large and slow, so it is not step one. | `cluster-scoped-resources/config.openshift.io/clusteroperators/`, `namespaces/openshift-ingress/`, `namespaces/openshift-ovn-kubernetes/` |
| 7 | **Node-level (optional, admin):** `oc debug node/<node>` → `chroot /host` → `crictl ps`, `ss`, `journalctl -u crio`, `journalctl -u kubelet` | What is *really* listening inside the pod's network namespace, independent of what YAML says. Use `sos report` instead when the problem looks node-wide (several pods on one node affected). | See "Node-level confirmation" below |

### Triage steps

| # | Command | What it tells you |
|---|---|---|
| 1 | `oc get route rca-s28-web -o yaml` | `spec.host`, `spec.to.name` (which Service) and `spec.port.targetPort` (a Service *port name or number*, not a container port). Confirms the Route points to the Service I think it does. `status.ingress[].conditions` should say `Admitted=True`. |
| 2 | `oc get svc rca-s28-web -o yaml` | `spec.selector`, `spec.ports[].port` and `targetPort`. Note the `targetPort`: this is where traffic is sent **inside the pod**. |
| 3 | `oc get endpoints rca-s28-web` (or `oc get endpointslice -l kubernetes.io/service-name=rca-s28-web`) | Endpoints exist, so the selector and readiness are OK. Compare their **ports** with what the container listens on. |
| 4 | `oc get pods -l app=rca-s28-web -o jsonpath='{.items[0].spec.containers[0].ports}'` | The port the author *declared*. This is documentation only: it does not open anything, so it can also be wrong. |
| 5 | `oc rsh deploy/rca-s28-web curl -s -o /dev/null -w '%{http_code}\n' http://localhost:8080/` | The app answers on 8080 from inside its own pod: the application is healthy. |
| 6 | `oc rsh deploy/rca-s28-web curl -s -o /dev/null -w '%{http_code}\n' http://<pod-ip>:8080/` (pod IP from `oc get pod -o wide`) | The app answers on the pod IP too, so it is **not** bound only to `127.0.0.1`. This separates this case from [S29](../scenarios/DO180-RCA-scenario-bank.md). |
| 7 | `oc rsh deploy/rca-s28-web curl -sv --max-time 5 http://rca-s28-web:8080/` | Through the Service ClusterIP the request is refused, while step 6 succeeded. **That difference is the root cause**: the Service forwards to the wrong pod port. |

### Node-level confirmation (optional, needs cluster-admin)

This is the Linux view that proves what the pod is really listening on, without trusting any YAML. It is also the strongest "RHEL engineer" move for the interview.

```bash
oc get pod -l app=rca-s28-web -o wide        # note the node of one pod
oc debug node/<worker-node>
sh-5.1# chroot /host
sh-5.1# crictl ps --name web                  # container ID
sh-5.1# PID=$(crictl inspect --output go-template --template '{{.info.pid}}' <container-id>)
sh-5.1# nsenter -t "$PID" -n ss -ltnp         # sockets in the POD's network namespace
```

Typical output (illustrative):

```
State   Recv-Q  Send-Q   Local Address:Port   Peer Address:Port  Process
LISTEN  0       511            0.0.0.0:8080        0.0.0.0:*     users:(("httpd",pid=...))
```

Only `8080` is listening. There is no `8081`, so every connection the Service sends to `:8081` is answered with a TCP reset (connection refused). `journalctl -u crio` and `journalctl -u kubelet` are quiet for this case, which is a useful negative: nothing node-level is wrong.

### Hypotheses table

| Hypothesis | How it is ruled in or out | Verdict here |
|---|---|---|
| Wrong Route host / DNS | `oc get route` host matches the URL; `dig`/`curl` reach the router (a 503 page *from the router* proves the request got that far) | Out |
| Route points to the wrong Service or Route `targetPort` wrong | `oc get route -o yaml`: `spec.to.name` and `spec.port.targetPort` match the Service port name/number | Out |
| Service selector ≠ pod labels | `oc get endpoints` shows `<none>` | Out (endpoints exist) |
| Pods not Ready / readiness failing | `oc get pods` shows 1/1; no `Unhealthy` events | Out |
| App bound to `127.0.0.1` | `curl <pod-ip>:8080` from another pod fails while `localhost` works | Out (pod IP works) |
| NetworkPolicy blocking the router | Timeouts instead of *refused*; `oc get networkpolicy` in the project | Out (refused, fast) |
| Router / ingress operator broken | `oc get co ingress`; other apps' routes still work | Out |
| **Service `targetPort` ≠ container port** | Endpoint ports (`:8081`) differ from the listening port (`8080`); Service ClusterIP refuses while pod IP:8080 answers | **In** |

## 5. Root cause(s)

The Service's **`targetPort` (8081) does not match the port the container listens on (8080)**. Endpoints are built from the selector and readiness only, so they were created normally with the pod IPs and the wrong port. The router sent traffic to `pod-ip:8081`, the kernel in the pod's network namespace replied with a reset, and HAProxy turned that into a 503.

Contributing causes:

1. The Service was copied from another app (or the app's port changed between versions) and `targetPort` was not updated.
2. No readiness probe, so the platform could not notice that the advertised port was dead; the pods stayed Ready.
3. `containerPort` in the pod spec is only documentation, so nothing validated it against the Service.
4. The release process had no smoke test through the Route after deploy.

5 Whys: users get 503 → router cannot connect to the backend → the Service forwards to `:8081` → `targetPort` was wrong → the port was hard-coded as a number in two places that drifted apart.

## 6. Fix

Point `targetPort` at the real container port, ideally by **name** so it cannot drift again.

```bash
./scripts/runbooks/RB-S28/fix.sh
# by hand, the same thing (backup first):
oc get svc rca-s28-web -o yaml > rca-s28-service-backup.yaml
oc patch svc rca-s28-web --type=json -p '[{"op":"replace","path":"/spec/ports/0/targetPort","value":8080}]'
```

The more robust version names the container port and refers to it by name:

```yaml
# Deployment container
ports:
  - name: http-web
    containerPort: 8080
# Service
ports:
  - name: http
    port: 8080
    targetPort: http-web
```

No pod restart is needed: Endpoints are recalculated within seconds, and the router picks up the change on its next reload.

## 7. Verify

```bash
./scripts/runbooks/RB-S28/verify.sh                       # checks targetPort, endpoints and the Route status code
oc get endpoints rca-s28-web                     # now ...:8080
curl -s -o /dev/null -w '%{http_code}\n' http://$(oc get route rca-s28-web -o jsonpath='{.spec.host}')/    # 200
```

Typical output (illustrative):

```
>> Service ports and Endpoints
targetPort=8080
NAME          ENDPOINTS                           AGE
rca-s28-web   10.0.0.15:8080,10.0.0.22:8080   9m
>> Route status code (expect 200)
http://rca-s28-web-rca-s28-lab.apps.ocp.example.com/ -> 200
```

## 8. Prevention (what would stop this happening again)

- Use **named ports** (`containerPort` name + Service `targetPort` by name) so a port change happens in one place.
- Add a **readiness probe** on the real serving port (`httpGet`/`tcpSocket`), so a pod that does not serve on the expected port is never Ready (see [RB-S57](RB-S57-liveness-probe-checks-dependency.md) for what probes should and should not check).
- Add a **post-deploy smoke test** through the Route (`curl` expecting 200) to the pipeline.
- Keep Service and Deployment in the **same manifest set or Helm/Kustomize template** and review the port fields together.
- Alert on HAProxy backend 5xx rate or on the Route's error ratio, so a 503 pages someone before users report it.
- Teach the team the Route → Service → Endpoints → pod port checklist as a standard first response.

## 9. Evidence to capture when I run it (for the RCA)

- [ ] `oc get pods` (1/1 Running), `oc get endpoints` (with `:8081`) and the `curl` returning 503, all before the fix.
- [ ] `oc get svc -o yaml` showing `targetPort: 8081` and the container port 8080.
- [ ] The in-pod tests: `localhost:8080` OK, `<pod-ip>:8080` OK, `rca-s28-web:8080` refused.
- [ ] The node-level `nsenter … ss -ltnp` output showing only 8080 (if I have admin on the lab).
- [ ] `oc get co` (all healthy) and `oc get events` (no warnings), to show the negative evidence.
- [ ] The size and layout of the `oc adm inspect ns/…` output and where `endpoints.yaml` is inside it.
- [ ] After the fix: endpoints with `:8080` and the Route returning 200.
- [ ] How long it took to reach root cause with the timer running, and which step gave it away.
- [ ] The exact 503 page text and any difference from the illustrative output above.

## 10. Interview: "Walk me through how you'd troubleshoot …" (a 60-second answer)

> "Pods are Running, endpoints exist, but the Route gives 503. I go outside-in: Route → Service → Endpoints → pod. The Route is admitted and points to the right Service, and the endpoints exist, so it's not the selector. Then I compare the endpoint ports with the port the app really listens on. Inside a pod I curl `localhost:8080` and the pod IP on 8080, both fine, but the Service name is refused. The Service `targetPort` was 8081 while the container listens on 8080. I patch it, use a named port to stop it drifting, and verify endpoints and a 200 from the Route. Prevention is a readiness probe on the real port and a smoke test after deploy."

### 2-minute case explanation

> "The customer reported a 503 on their portal after a release, with all pods Ready. I started with `oc get co` to rule out the router and network operators, and took a targeted `oc adm inspect` of their namespace so I had Services, Endpoints, Routes and events to attach to the case. Events had no warnings and the app logs were clean, which told me the platform believed everything was healthy. The Route was admitted and pointed at the right Service, and the Service had endpoints, so I ruled out the selector. But the endpoints showed port 8081. From inside a pod, `localhost:8080` and the pod IP on 8080 both answered, while the Service name was refused. On the node I confirmed with `nsenter` into the pod's network namespace and `ss -ltnp` that only 8080 was listening. So the root cause was a Service `targetPort` of 8081 against a container serving on 8080; the router tried 8081, got a TCP reset, and returned 503. I corrected the `targetPort`, switched to a named port, and verified endpoints and a 200 through the Route. To prevent it, we recommended a readiness probe on the real port, a post-deploy smoke test, and keeping Service and Deployment ports in one template."

**Panel follow-up 1: "Why does the Service have endpoints and the pods stay Ready if the port is wrong?"**
Endpoints are built from the selector plus pod readiness, not from port reachability. With no readiness probe, Ready means only "the container started", so the port is never tested.

**Panel follow-up 2: "How do you tell this apart from an app bound to 127.0.0.1?"**
Call the pod IP on the container port from another pod. If that works, the app listens on all interfaces and the Service port is the problem. If only `localhost` works and the pod IP is refused, the app is bound to loopback; `ss -ltnp` then shows `127.0.0.1:8080` instead of `0.0.0.0:8080`.

### Customer update (to post on the case)

> **Update:** The 503 was caused by the Service `targetPort` (8081) not matching the port your container listens on (8080). The pods were healthy, but the router was sending traffic to a closed port.
> **Done:** I corrected the `targetPort` and switched it to a named port; the Route now returns 200.
> **Next steps:** Please add a readiness probe on port 8080 and a smoke test after deploy, and keep the Service and Deployment ports in the same template. I will keep the case open for 24 hours to confirm stability.

## 11. Clean up

```bash
oc delete route rca-s28-web
oc delete service rca-s28-web
oc delete deployment rca-s28-web
rm -f rca-s28-service-backup.yaml
# or, if the project was only for this: oc delete project rca-s28-lab
```

## Sources

- Kubernetes docs: [Service](https://kubernetes.io/docs/concepts/services-networking/service/) (`port` vs `targetPort`, named ports) and [EndpointSlices](https://kubernetes.io/docs/concepts/services-networking/endpoint-slices/) (endpoints come from the selector and pod readiness).
- Red Hat OpenShift Container Platform 4.18 documentation: [docs.redhat.com](https://docs.redhat.com/en/documentation/openshift_container_platform/4.18) (networking → Routes; support → gathering data with `oc adm must-gather` and `oc adm inspect`; nodes → `oc debug node` and `chroot /host`).
- `nsenter -n` into the container's PID (from `crictl inspect`) to run `ss` inside the pod's network namespace is standard Linux practice; the exact `crictl inspect` JSON field (`.info.pid`) should be checked on my cluster's CRI-O version.
- The 503 "Application is not available" behaviour on a refused backend connection is HAProxy router behaviour I know from experience; I will confirm the exact page text on my cluster. Layout of directories inside `must-gather` and `inspect` output may differ slightly between versions.
