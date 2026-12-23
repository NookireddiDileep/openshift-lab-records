# RB-S29: `curl localhost` works inside the pod, but the Service and Route don't (app bound to `127.0.0.1`)

| Field | Value |
|---|---|
| **Scenario** | [S29](../scenarios/DO180-RCA-scenario-bank.md) |
| **Area** | Pod networking · Services · Routes · Endpoints · node-level Linux (Ch 4) |
| **Lab** | 🟢 own project (the optional node-level step in section 4 needs cluster-admin) |
| **Status** | 📋 Ready to run (not yet run on my cluster) |
| **Time** | ~30–45 min (target time to root cause: 20 min) |

> A runbook is a **plan**, not a record. Once I've run it on my lab and captured real output, it becomes `rca/RCA-0NN-*.md` and this status becomes ✅ Done → RCA-0NN.
>
> **EX280 angle:** exposing an application through a Service and a Route, and finding out why it is not reachable, is core application-networking work. This case is the sibling of [RB-S28](RB-S28-route-503-service-targetport-mismatch.md): same 503, different layer. Being able to tell the two apart in two commands is the skill.
>
> All command output below is **typical output (illustrative)**, not captured from my cluster.

## 1. The ticket (as it would arrive)

| Field | Value |
|---|---|
| **Severity** | Sev 2 – an internal API used by other teams is down, no workaround, the rest of the cluster is fine |
| **Environment** | OpenShift 4.18, bare-metal/UPI-style platform, 3 control-plane + 3 workers, OVN-Kubernetes, default IngressController |
| **Time box** | **20 minutes to root cause** (set a timer; write the case explanation at the end) |

> "We moved our reporting service from a plain VM to OpenShift. The pods are Running and Ready. If I `oc rsh` into a pod and `curl localhost:8080`, I get the page. But through the Service name from another pod, and through the Route, it fails. The Route shows 'Application is not available'. The Service and Route YAML are the same as our other apps, and those work."

- **Business impact:** dependent teams cannot fetch their reports; the nightly export is blocked.
- **Customer already tried:** deleted the pods, recreated the Route, checked the Service selector (endpoints exist), and ran `oc port-forward` (which works, so they believe "the app is fine").

## 2. Reproduce safely (🟢)

Work only in my own project; objects are named `rca-s29-*`. Helpers are in [`scripts/runbooks/RB-S29/`](../scripts/runbooks/RB-S29/) and refuse to run in `default`, `openshift-*` or `kube-*`.

```bash
oc new-project rca-s29-lab        # or reuse my own lab project
./scripts/runbooks/RB-S29/break.sh         # 2-replica Python web server on 8080, bound to 127.0.0.1 + correct Service + Route
```

The mistake is one setting in the application, not in any OpenShift object. The container starts a web server on port 8080, but the bind address comes from an environment variable that is set to loopback:

```yaml
containers:
  - name: web
    image: registry.access.redhat.com/ubi9/python-311:latest
    command: ["/bin/sh", "-c"]
    args:
      - exec python3 -m http.server 8080 --bind "${BIND_ADDR:-127.0.0.1}"
    env:
      - name: BIND_ADDR
        value: "127.0.0.1"        # <-- the mistake: listen on loopback only
    ports:
      - name: http-web
        containerPort: 8080
```

The Service (`port: 8080`, `targetPort: http-web`) is correct, so endpoints exist. Then `oc expose service/rca-s29-web` creates the Route.

## 3. What you'll see

```
$ oc get pods -l app=rca-s29-web
NAME                           READY   STATUS    RESTARTS   AGE
rca-s29-web-5d8c7b9f6-hx2vd    1/1     Running   0          3m
rca-s29-web-5d8c7b9f6-q9n4k    1/1     Running   0          3m

$ oc get endpoints rca-s29-web
NAME          ENDPOINTS                           AGE
rca-s29-web   10.0.0.15:8080,10.0.0.22:8080   3m

$ oc rsh deploy/rca-s29-web
sh-5.1$ curl -s -o /dev/null -w '%{http_code}\n' http://localhost:8080/
200
sh-5.1$ curl -s -o /dev/null -w '%{http_code}\n' --max-time 5 http://10.0.0.15:8080/
000            # curl: (7) Failed to connect ... Connection refused

$ curl -s -o /dev/null -w '%{http_code}\n' http://rca-s29-web-rca-s29-lab.apps.ocp.example.com/
503
```

Key observations:

- The **endpoint port is right** (`:8080`). That is the difference from [S28](../scenarios/DO180-RCA-scenario-bank.md), where the endpoints showed the wrong port.
- `localhost:8080` works and `<pod-ip>:8080` is **refused**. Same port, different address: the answer is in the listening address.
- Pods are Ready because there is no readiness probe, so nothing ever tests the pod IP.
- The app log is clean (the app never saw the request) and there are no warning events.
- `oc port-forward` works, because it connects to `localhost` inside the pod's network namespace. That is why "port-forward works" is **not** proof that the Service path works.

## 4. Triage, outside-in

### Collect data first

For a 20-minute case I collect small and targeted first, and escalate only if the problem does not sit in the project.

| # | Artifact (command) | What it tells you | Where to look |
|---|---|---|---|
| 1 | `oc get co` | Are ingress, network and DNS healthy? All `AVAILABLE=True`, `DEGRADED=False` points back at this one app instead of the platform. | `ingress`, `network`, `dns` rows |
| 2 | `oc adm inspect ns/rca-s29-lab` | A namespace-scoped dump (pods, Services, Endpoints, Routes, events, pod logs) to attach to the case. Much smaller than a must-gather. | `inspect.local.*/namespaces/rca-s29-lab/core/` → `services.yaml`, `endpoints.yaml`, `pods/`; `…/route.openshift.io/routes.yaml` |
| 3 | `oc get events -n rca-s29-lab --sort-by=.lastTimestamp` | Probe, scheduling or image warnings. I expect **none**: the platform believes the app is healthy. | Last 10–15 lines |
| 4 | `oc logs deploy/rca-s29-web` and `--previous` | The app's start-up banner. Many servers print the address they bind to (here: `Serving HTTP on 127.0.0.1 port 8080`), which can give the answer immediately. | First lines |
| 5 | `oc get pod -l app=rca-s29-web -o wide` | Pod IPs and nodes, needed for the pod-IP test and for the node-level step. | `IP`, `NODE` columns |
| 6 | `oc adm must-gather` | Only if the cause is **not** inside the project (several apps affected, operators degraded). Large and slow, so not step one. | `cluster-scoped-resources/config.openshift.io/clusteroperators/`, `namespaces/openshift-ingress/`, `namespaces/openshift-ovn-kubernetes/` |
| 7 | **Node-level (optional, admin):** `oc debug node/<node>` → `chroot /host` → `crictl ps`, `crictl inspect`, `nsenter -t <pid> -n ss -ltnp`, `journalctl -u crio`, `journalctl -u kubelet` | What is really listening inside the pod's network namespace. Use `sos report` instead only when several pods on one node are affected. | See "Node-level confirmation" below |

### Triage steps

| # | Command | What it tells you |
|---|---|---|
| 1 | `oc get route rca-s29-web -o yaml` | `spec.to.name`, `spec.port.targetPort`, and `status.ingress[].conditions` `Admitted=True`. The Route points to the right Service. |
| 2 | `oc get svc rca-s29-web -o yaml` | `spec.selector` and `targetPort` (here the port name `http-web`). Check it resolves to a container port that really exists. |
| 3 | `oc get endpoints rca-s29-web` | Endpoints exist **and** show `:8080`. So it is neither the selector ([S27](../scenarios/DO180-RCA-scenario-bank.md)) nor the targetPort ([S28](../scenarios/DO180-RCA-scenario-bank.md)). |
| 4 | `oc rsh deploy/rca-s29-web curl -s -o /dev/null -w '%{http_code}\n' http://localhost:8080/` | The app is alive and serves on 8080 locally. |
| 5 | `oc rsh deploy/rca-s29-web curl -sv --max-time 5 http://<pod-ip>:8080/` | **Connection refused on the pod IP while localhost works.** This is the decisive test: the process listens on loopback only. Test the *other* replica's IP from a pod too, to prove it is not one bad pod. |
| 6 | `oc rsh deploy/rca-s29-web ss -ltnp` (if `ss` exists in the image; else `cat /proc/net/tcp`) | `127.0.0.1:8080` instead of `0.0.0.0:8080` or `*:8080`. |
| 7 | `oc get deploy rca-s29-web -o yaml` (look at `env`, `args`, `command`) | Where the bind address comes from: an env var, a config file or a command-line flag. This is what I change. |

If the image has no `curl` or `ss`, I use what is there: `python3 -c "import urllib.request as u; print(u.urlopen('http://<pod-ip>:8080/', timeout=5).status)"`, or start a throw-away client pod from another image.

### Node-level confirmation (optional, needs cluster-admin)

This is the Linux view that proves the listener address without trusting any YAML. It is also the strongest "RHEL engineer" move in the interview.

```bash
oc get pod -l app=rca-s29-web -o wide        # note the node of one pod
oc debug node/<worker-node>
sh-5.1# chroot /host
sh-5.1# crictl ps --name web                  # container ID
sh-5.1# PID=$(crictl inspect --output go-template --template '{{.info.pid}}' <container-id>)
sh-5.1# nsenter -t "$PID" -n ss -ltnp         # sockets in the POD's network namespace
```

Typical output (illustrative):

```
State   Recv-Q  Send-Q   Local Address:Port   Peer Address:Port  Process
LISTEN  0       5            127.0.0.1:8080        0.0.0.0:*     users:(("python3",pid=...))
```

`127.0.0.1:8080` means only processes inside that network namespace can connect. Traffic from the router or another pod arrives on the pod's `eth0` address (`10.0.0.15`), where nothing is listening, so the kernel answers with a TCP reset. `journalctl -u crio` and `journalctl -u kubelet` stay quiet, which is a useful negative: nothing node-level is wrong.

### Hypotheses table

| Hypothesis | How it is ruled in or out | Verdict here |
|---|---|---|
| Wrong Route host / DNS | A 503 page *from the router* proves the request reached it; `oc get route` host matches the URL | Out |
| Route → wrong Service or wrong Route port | `oc get route -o yaml` matches the Service | Out |
| Service selector ≠ pod labels | `oc get endpoints` shows `<none>` | Out (endpoints exist) |
| Service `targetPort` ≠ container port ([S28](RB-S28-route-503-service-targetport-mismatch.md)) | Endpoint ports equal the container port (`:8080`) | Out |
| Pods not Ready | `oc get pods` is 1/1; no `Unhealthy` events | Out |
| NetworkPolicy blocks the router or other pods | A NetworkPolicy drop gives a **timeout**, not a fast "connection refused"; `oc get networkpolicy` | Out (refused, fast) |
| Router / ingress operator broken | `oc get co ingress`; other apps' routes work | Out |
| **App listens on `127.0.0.1` only** | `localhost` works, pod IP refused; `ss` shows `127.0.0.1:8080`; env/args show the loopback bind | **In** |

## 5. Root cause(s)

The application binds its listening socket to **`127.0.0.1` (loopback)** instead of **`0.0.0.0`** (all interfaces). Inside the pod's network namespace, the loopback address is reachable only from the pod itself. The Service, the router and every other pod reach the pod through its cluster IP on `eth0`, where nothing listens, so the connection is refused. The router turns a refused backend connection into a 503.

Contributing causes:

1. The app was written or configured for a single-host use (VM or developer laptop), where a loopback bind is a harmless default (many frameworks default to it for safety).
2. The bind address was not configurable or not reviewed in the migration checklist.
3. No readiness probe: kubelet probes the **pod IP**, so a probe would have failed immediately and kept the pod out of the endpoints.
4. The only test used was `localhost` and `oc port-forward`; both reach loopback inside the pod and cannot reveal this problem.

5 Whys: users get 503 → router cannot connect to the backend → pod IP:8080 refuses connections → the process listens on 127.0.0.1 only → the bind address default was kept during the migration and nothing tested the pod IP.

## 6. Fix

Make the application listen on all interfaces. This is an application setting, so the fix depends on the app. Here it is an environment variable:

```bash
./scripts/runbooks/RB-S29/fix.sh
# by hand, the same thing (backup first):
oc get deploy rca-s29-web -o yaml > rca-s29-deployment-backup.yaml
oc set env deployment/rca-s29-web BIND_ADDR=0.0.0.0
oc rollout status deployment/rca-s29-web
```

In real apps the same fix looks like: `--host 0.0.0.0` or `host='0.0.0.0'` (Flask, Django `runserver 0.0.0.0:8080`), `server.address=0.0.0.0` (Spring Boot), `listen(port, '0.0.0.0')` (Node.js), `bind 0.0.0.0` / `listen 8080;` in the web-server config. The fix needs a rollout because the setting is read at start (same lesson as [RB-S43](RB-S43-configmap-updated-app-still-old-value.md)). I do **not** "fix" this by changing the Service or Route: they were correct.

## 7. Verify

```bash
./scripts/runbooks/RB-S29/verify.sh      # checks BIND_ADDR, endpoints, pod-IP test and the Route status code
curl -s -o /dev/null -w '%{http_code}\n' http://$(oc get route rca-s29-web -o jsonpath='{.spec.host}')/    # 200
```

Typical output (illustrative):

```
>> BIND_ADDR in the Deployment
0.0.0.0
>> Pod IP test from inside one pod; expect 200 after the fix
200
>> Route status code (expect 200)
http://rca-s29-web-rca-s29-lab.apps.ocp.example.com/ -> 200
>> OK
```

Optional node-level check: `nsenter … ss -ltnp` now shows `0.0.0.0:8080` (or `*:8080`).

## 8. Prevention (what would stop this happening again)

- Add a **readiness probe** (`tcpSocket` or `httpGet` on the serving port). Kubelet probes the pod IP, so a loopback-only app fails the probe, stays `0/1`, and is never added to the endpoints; the problem then shows up at deploy time as a rollout that does not complete, instead of as a 503 in production (see [RB-S58](RB-S58-readiness-probe-wrong-path-route-503.md)).
- Add a **migration checklist item**: "listens on 0.0.0.0, port above 1024, reads config from env/ConfigMap".
- Test through the **pod IP or the Service** (from a second pod), not only `localhost` or `oc port-forward`.
- Add a **post-deploy smoke test** through the Route expecting 200.
- Keep the bind address in a ConfigMap/env var so it can be changed without rebuilding the image (and remember that env changes need a rollout).
- Alert on router backend 5xx or on `kube_deployment_status_replicas_unavailable`.

## 9. Evidence to capture when I run it (for the RCA)

- [ ] `oc get pods` (1/1 Running), `oc get endpoints` (correct `:8080`), and the Route `curl` returning 503, all before the fix.
- [ ] In-pod tests: `localhost:8080` → 200, `<pod-ip>:8080` → refused, and the Service name → refused.
- [ ] `oc logs` start-up line showing the bind address, if the server prints one.
- [ ] `ss -ltnp` inside the pod and the node-level `nsenter … ss -ltnp` output showing `127.0.0.1:8080` (if I have admin on the lab).
- [ ] Confirm that `oc port-forward` to the pod works before the fix (I expect it does) and write down what that means.
- [ ] `oc get co` (all healthy) and `oc get events` (no warnings), as the negative evidence.
- [ ] Layout of the `oc adm inspect ns/…` output and where `endpoints.yaml` is inside it.
- [ ] An extra experiment: add a `tcpSocket` readiness probe **before** the fix and record that the pods go `0/1` and the endpoints become empty.
- [ ] After the fix: `0.0.0.0:8080`, pod-IP test 200, Route 200.
- [ ] How long it took to reach root cause with the timer running, and which step gave it away.

## 10. Interview: "Walk me through how you'd troubleshoot …" (a 60-second answer)

> "Pods are Ready, endpoints exist, but the Route gives 503, and the customer says `curl localhost` inside the pod works. I go outside-in: Route, Service, endpoints. The Route is admitted, the Service selector is fine, and the endpoint port equals the container port, so it's not S27 or the targetPort case. Then I test the same port on two addresses from inside a pod: `localhost:8080` answers, `<pod-ip>:8080` is refused fast, so it's not a NetworkPolicy, which would time out. `ss -ltnp` confirms the process listens on `127.0.0.1`. Loopback is private to the pod's network namespace, so the router and other pods can't reach it. I set the app to bind `0.0.0.0` and roll out. Prevention is a readiness probe, because kubelet probes the pod IP and would have caught it."

### 2-minute case explanation

> "The customer migrated a reporting service from a VM and got a 503 on the Route, with pods Ready and endpoints present. They said `localhost` inside the pod works. I checked `oc get co` first to rule out the router and network operators, then took a targeted `oc adm inspect` of the namespace to attach Services, Endpoints, Routes and events to the case. Events were clean and the app log was quiet, so the platform believed everything was fine. The Route was admitted and pointed at the right Service; the endpoints showed the correct port, which ruled out the selector and `targetPort` causes. From inside a pod, `localhost:8080` returned 200 but the pod IP on the same port was refused immediately; a NetworkPolicy would have timed out, so that was out. `ss -ltnp` showed the listener on `127.0.0.1:8080`, and on the node, `nsenter` into the pod's network namespace showed the same. The root cause was an application bind address of loopback, which the router and other pods cannot reach. I changed the bind address to `0.0.0.0` through the env var, rolled out, and verified the pod-IP test and a 200 on the Route. To prevent it, I recommended a readiness probe, since kubelet probes the pod IP and would have kept the pods out of the endpoints, plus a migration checklist and a post-deploy smoke test."

**Panel follow-up 1: "The customer says `oc port-forward` works, so how can the app be unreachable?"**
`oc port-forward` connects to `localhost` inside the pod's network namespace, so it reaches a loopback-bound listener. The Service and router connect to the pod IP, which only works if the app listens on `0.0.0.0` or that IP. I'd confirm this on my cluster, but the reasoning explains why port-forward is not a valid test of the Service path.

**Panel follow-up 2: "How do you tell this apart from a NetworkPolicy blocking traffic?"**
By the failure mode and the location. A NetworkPolicy drop gives a **timeout**; a closed or loopback-only port gives an immediate **connection refused**. Then I confirm with `ss -ltnp` (`127.0.0.1` vs `0.0.0.0`). To rule a policy out for good, I'd check `oc get networkpolicy` and test from a pod in an allowed namespace.

### Customer update (to post on the case)

> **Update:** The 503 was caused by the application listening on `127.0.0.1` (loopback) only. That works for `localhost` and `oc port-forward`, but the Service and Route reach the pod on its cluster IP, where nothing was listening. The Service and Route were correct.
> **Done:** I set the bind address to `0.0.0.0` (via the `BIND_ADDR` setting), rolled the Deployment out, and confirmed the pod IP and the Route now return 200.
> **Next steps:** Please add a readiness probe on port 8080 and make `0.0.0.0` the default bind address in your image or config. I will keep the case open for 24 hours to confirm stability.

## 11. Clean up

```bash
oc delete route rca-s29-web
oc delete service rca-s29-web
oc delete deployment rca-s29-web
rm -f rca-s29-deployment-backup.yaml
# or, if the project was only for this: oc delete project rca-s29-lab
```

## Sources

- Kubernetes docs: [Service](https://kubernetes.io/docs/concepts/services-networking/service/) (Services forward to pod IP and port) and [probes](https://kubernetes.io/docs/tasks/configure-pod-container/configure-liveness-readiness-startup-probes/) (the probe `host` defaults to the pod IP, so a readiness probe fails when the app listens only on loopback).
- Kubernetes docs: [`kubectl port-forward`](https://kubernetes.io/docs/reference/kubectl/generated/kubectl_port-forward/) and [Use Port Forwarding to Access Applications in a Cluster](https://kubernetes.io/docs/tasks/access-application-cluster/port-forward-access-application-cluster/). That port-forward reaches a loopback-bound listener is my understanding of how it works (it connects inside the pod's network namespace); I will confirm it on my cluster.
- Red Hat OpenShift Container Platform 4.18 documentation: [docs.redhat.com](https://docs.redhat.com/en/documentation/openshift_container_platform/4.18) (networking → Routes; support → gathering data with `oc adm must-gather` and `oc adm inspect`; nodes → `oc debug node` and `chroot /host`).
- `nsenter -n` into the container's PID (from `crictl inspect`) to run `ss` in the pod's network namespace is standard Linux practice; the exact `crictl inspect` JSON field (`.info.pid`) should be checked on my cluster's CRI-O version.
- The exact start-up banner of `python3 -m http.server` and whether the UBI Python image ships `curl` and `ss` must be confirmed on my lab; the runbook has a Python `urllib` fallback.
