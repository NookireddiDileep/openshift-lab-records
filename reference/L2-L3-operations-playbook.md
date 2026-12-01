# OpenShift L2/L3 operations playbook: step-by-step procedures

How an L2/L3 OpenShift engineer works a real ticket queue: **what the ticket says → the exact commands, in order → how to read the output → the fix → how to verify → when to escalate.** Written so I can **practise every procedure on a lab cluster**.

- The story of the role (ownership, a typical day, incidents): [CE-002 – A day in the life](../core-engineering/CE-002-day-in-the-life-openshift-platform-engineer.md)
- Command syntax by object type: [oc command bank](oc-command-bank.md) · every pod state: [pod failure states decoder](pod-failure-states-decoder.md) · every network hop: [network path decoder](network-path-decoder.md)
- Break-it-yourself scripts: [runbooks](../runbooks/README.md) · [drills](../drills/) · interview angle: [DO180 interview guide](DO180-interview-guide.md)

---

## Contents

0. [L2 vs L3, and the safety legend](#0-l2-vs-l3-and-the-safety-legend)
1. [Start-of-shift health check](#1-start-of-shift-health-check)
2. [L2 procedures – application tickets](#2-l2-procedures--application-tickets) (SOP-01 to SOP-12)
3. [L2 procedures – service requests](#3-l2-procedures--service-requests) (SOP-13 to SOP-17)
4. [L3 procedures – platform and nodes](#4-l3-procedures--platform-and-nodes) (SOP-18 to SOP-25)
5. [Writing the ticket update](#5-writing-the-ticket-update)
6. [Practice plan on a lab cluster](#6-practice-plan-on-a-lab-cluster)

---

## 0. L2 vs L3, and the safety legend

| | L2 (application / namespace level) | L3 (platform / cluster level) |
|---|---|---|
| Typical tickets | App down, pod crashing, deploy failed, quota, access, certificates on routes | Node NotReady, cluster operator degraded, etcd, upgrades, cluster certificates, capacity |
| Scope | One or a few namespaces | Whole cluster, nodes, operators |
| Escalates to | L3 when the cause is below the namespace | Red Hat support (with must-gather), infrastructure teams |
| Main skill | Fast, correct triage with `oc` | Root cause across layers; safe change on shared infrastructure |

**Safety legend – read before running anything on a shared cluster**

| Mark | Meaning | On a shared lab |
|---|---|---|
| 🟢 | Read-only | Run anywhere, any time |
| 🟡 | Changes things **in your own namespace** | Run only in your own project |
| 🔴 | Changes things **cluster-wide** or on nodes | **Read-only on a shared lab.** Practise the read steps; do the change only on your own cluster or with approval |

Set these once per shell:
```bash
NS=<your-project>; APP=<deployment-name>
H=$(oc get route $APP -n $NS -o jsonpath='{.spec.host}' 2>/dev/null)
```

---

## 1. Start-of-shift health check

**Goal:** in 5 minutes, know whether anything in the cluster is broken *before* users tell you. All 🟢.

```bash
# 1. Version and update state
oc get clusterversion
oc adm upgrade | head -5

# 2. Platform operators – anything not Available, or Progressing/Degraded?
oc get co | awk 'NR==1 || $3!="True" || $4!="False" || $5!="False"'

# 3. Nodes – all Ready? any pressure? how full?
oc get nodes
oc adm top nodes
oc describe nodes | grep -E "^Name:|MemoryPressure|DiskPressure|PIDPressure" | paste - - - -

# 4. Machine config pools – nodes updating or degraded?
oc get mcp

# 5. Pods that aren't healthy, cluster-wide
oc get pods -A --field-selector=status.phase!=Running,status.phase!=Succeeded | head -30
oc get pods -A | awk '$5 > 10' | head -20          # restart counts > 10

# 6. Pending certificate requests (new/rebooted nodes)
oc get csr | grep -i pending

# 7. Recent Warning events
oc get events -A --field-selector type=Warning --sort-by=.lastTimestamp | tail -20

# 8. Firing alerts (if you can read the monitoring stack)
oc -n openshift-monitoring exec -c prometheus prometheus-k8s-0 -- \
  curl -s 'http://localhost:9090/api/v1/alerts' | python3 -c 'import json,sys;[print(a["labels"].get("severity"),a["labels"]["alertname"]) for a in json.load(sys.stdin)["data"]["alerts"] if a["state"]=="firing"]' | sort | uniq -c
```

**Read it**

| What you see | Means | Next |
|---|---|---|
| A cluster operator `Degraded=True` | A platform component is broken | [SOP-19](#sop-19--cluster-operator-degraded) |
| A node `NotReady` | Node lost contact or kubelet is down | [SOP-18](#sop-18--node-notready) |
| MCP `DEGRADED=True` or stuck `UPDATING` | A node can't apply its config | L3 – check `oc describe mcp` and the machine-config-daemon logs |
| Many restarts on one node only | Node problem, not the apps | [SOP-20](#sop-20--node-pressure-disk-memory-pids) |
| CSRs `Pending` | A node is waiting to join or renew | L3 – approve only after checking the node is expected |
| Same Warning repeating across namespaces | Shared dependency (DNS, storage, registry) | Check that operator first |

> The alert-list one-liner works if your user can exec into Prometheus; otherwise use the console: **Observe → Alerting**.

---

## 2. L2 procedures – application tickets

### SOP-01 · "The app shows *Application is not available*" (Route 503)

```bash
curl -s -o /dev/null -w '%{http_code}\n' http://$H/                          # 🟢 1. confirm the symptom
oc get pods -n $NS -l app=$APP -o wide                                       # 🟢 2. running? READY 1/1?
oc get endpointslices -n $NS -l kubernetes.io/service-name=$APP              # 🟢 3. any ready endpoints?
oc get svc $APP -n $NS -o jsonpath='{.spec.selector}{"  ports: "}{.spec.ports}{"\n"}'
oc get pods -n $NS --show-labels | head                                      # 🟢 4. selector matches labels?
oc get route $APP -n $NS -o jsonpath='{.spec.to.name}{" : "}{.spec.port.targetPort}{"\n"}'   # 🟢 5. route → right svc/port?
oc get networkpolicy -n $NS                                                  # 🟢 6. anything blocking the router?
```

| Finding | Fix (🟡) |
|---|---|
| 0 pods / scaled to 0 | `oc scale deploy/$APP --replicas=2 -n $NS` |
| Pods `0/1` | Readiness failing → [SOP-04](#sop-04--pod-running-but-0-1-never-ready) |
| Endpoints empty, pods Ready | Selector typo → `oc patch svc $APP -p '{"spec":{"selector":{"app":"<real-label>"}}}'` |
| Route points to wrong service/port | `oc patch route $APP -p '{"spec":{"to":{"name":"<svc>"},"port":{"targetPort":<port>}}}'` |
| Deny-all NetworkPolicy | Add an allow-from-ingress policy ([network path decoder](network-path-decoder.md)) |

**Verify:** `curl` returns 200 (or the app's normal code) several times in a row.
**Escalate to L3 when:** all routes on the cluster return 503 (router pods), or the endpoints are fine and the router still fails.
**Practise:** [ND-01](../drills/networking/ND-01-scale-to-zero-503.md) · [ND-02](../drills/networking/ND-02-service-selector-typo-503.md) · [RB-S28](../runbooks/RB-S28-route-503-service-targetport-mismatch.md) · [RCA-003](../rca/RCA-003-route-unreachable-three-faults.md)

---

### SOP-02 · "Pod is in CrashLoopBackOff"

```bash
P=$(oc get pods -n $NS -l app=$APP -o name | head -1)
oc get $P -n $NS -o jsonpath='{.status.containerStatuses[0].lastState.terminated}{"\n"}'   # 🟢 exit code + reason
oc logs $P -n $NS --previous --tail=50                                                   # 🟢 why it died last time
oc logs $P -n $NS --tail=50                                                              # 🟢 current attempt
oc describe $P -n $NS | sed -n '/^Events:/,$p'                                           # 🟢 probe kills? OOM?
oc set env deploy/$APP -n $NS --list                                                     # 🟢 env / secret refs
oc debug $P -n $NS -- sh -c 'id; ls -ld /path/the/app/writes'                            # 🟢 user + permissions
```

| Exit / reason | Means | Fix |
|---|---|---|
| 1, logs show a config error | App quit by itself (missing env, bad config) | `oc set env deploy/$APP --from secret/<s> -n $NS` or fix the ConfigMap (🟡) |
| 137 + `OOMKilled` | Memory limit hit | [SOP-05](#sop-05--pod-oomkilled--keeps-restarting) |
| 137 + `Error`, events show *Liveness probe failed* | Probe kills it (too early / wrong check) | Fix the probe ([SOP-04](#sop-04--pod-running-but-0-1-never-ready)) |
| `Permission denied` in logs | Image not OpenShift-friendly (random UID, group 0) | Fix the image (`chgrp -R 0 && chmod -R g=u`), or dedicated SA + SCC – L3 approval |

**Verify:** `RESTARTS` stops increasing for 5 minutes. **Escalate when:** the same image works elsewhere and the node looks involved.
**Practise:** [RCA-004](../rca/RCA-004-image-tag-and-root-only-httpd.md) · [RB-S56](../runbooks/RB-S56-liveness-probe-kills-slow-starting-app.md)

---

### SOP-03 · "Pod stuck in ImagePullBackOff / ErrImagePull"

```bash
oc describe pod -n $NS -l app=$APP | sed -n '/^Events:/,$p' | tail -5          # 🟢 the exact error
oc get deploy $APP -n $NS -o jsonpath='{.spec.template.spec.containers[*].image}{"\n"}'
skopeo list-tags docker://<registry>/<repo> | tail                              # 🟢 does the tag exist?
oc get is -n $NS; oc get secret -n $NS --field-selector type=kubernetes.io/dockerconfigjson   # 🟢
oc get sa default -n $NS -o jsonpath='{.imagePullSecrets}{"\n"}'                # 🟢 pull secret linked?
```

| Error text | Means | Fix (🟡) |
|---|---|---|
| `manifest unknown` / `not found` | Wrong tag or repo | `oc set image deploy/$APP <container>=<correct image>` |
| `unauthorized` / `authentication required` | No or wrong pull secret | `oc create secret docker-registry …` + `oc secrets link default <secret> --for=pull` |
| `no such host` / `i/o timeout` | Registry DNS / network / proxy | L3 – cluster proxy, mirror config, egress |
| `toomanyrequests` | Docker Hub rate limit | Mirror the image to your own registry |

**Practise:** [IR-01](../drills/images-and-registries/IR-01-build-in-cluster-push-to-quay.md) · [OCP-009](../stories/DO180/OCP-009-copy-images-to-registry.md)

---

### SOP-04 · "Pod Running but 0/1, never Ready"

```bash
oc describe pod -n $NS -l app=$APP | grep -E "Readiness|Liveness|Startup"      # 🟢 what is probed
oc get events -n $NS --field-selector reason=Unhealthy --sort-by=.lastTimestamp | tail -5   # 🟢
P=$(oc get pods -n $NS -l app=$APP -o name | head -1)
oc exec $P -n $NS -- sh -c 'curl -s -o /dev/null -w "%{http_code}\n" localhost:<port><path>'   # 🟢 probe by hand
```

| Probe message | Means | Fix (🟡) |
|---|---|---|
| `connection refused` | Nothing listens on that port | Correct the port: `oc set probe deploy/$APP --readiness --get-url http://:<port>/<path>` |
| `context deadline exceeded` | App there but slow | Raise `--timeout-seconds`, add a startup probe |
| `HTTP probe failed with statuscode: 403/404` | Wrong path (stock httpd answers `/` with 403) | Use a real health path, or `--open-tcp <port>` |

**Practise:** [ND-04](../drills/networking/ND-04-failing-readiness-probe-rollout.md) · [RB-S57](../runbooks/RB-S57-liveness-probe-checks-dependency.md)

---

### SOP-05 · "Pod OOMKilled / keeps restarting"

```bash
P=$(oc get pods -n $NS -l app=$APP -o name | head -1)
oc get $P -n $NS -o jsonpath='{.status.containerStatuses[0].lastState.terminated.reason}{" "}{.status.containerStatuses[0].restartCount}{"\n"}'
oc get deploy $APP -n $NS -o jsonpath='{.spec.template.spec.containers[0].resources}{"\n"}'   # 🟢 requests/limits
oc adm top pods -n $NS -l app=$APP --containers                                              # 🟢 real usage
```
**Decide:** usage climbs steadily until killed → **leak** (raise the limit only as a stopgap, send to developers); usage stable but above the limit → **limit too low**: `oc set resources deploy/$APP --limits memory=<n>Mi --requests memory=<m>Mi -n $NS` (🟡).
**Verify:** no `OOMKilled` in `lastState` for a full load cycle.
**Practise:** [RB-S18](../runbooks/RB-S18-oomkilled-memory-limit-too-low.md)

---

### SOP-06 · "Pod Pending"

```bash
oc describe pod -n $NS -l app=$APP | sed -n '/^Events:/,$p' | tail -3     # 🟢 FailedScheduling reason
oc describe nodes | grep -A8 "Allocated resources"                        # 🟢 requested vs allocatable
oc get pvc -n $NS                                                         # 🟢 unbound claims?
oc describe quota -n $NS                                                  # 🟢 quota exhausted?
```

| Reason | Fix |
|---|---|
| `Insufficient memory/cpu` | Lower the request if it's wrong (🟡), else L3 capacity |
| `unbound immediate PersistentVolumeClaims` | [SOP-07](#sop-07--pvc-pending--storage-full) |
| `node(s) had untolerated taint` / affinity | Fix the toleration/selector, or L3 |
| `exceeded quota` (event on the ReplicaSet) | Request a quota change ([SOP-14](#sop-14--quota-increase-request)) |

---

### SOP-07 · "PVC Pending" / "volume full"

```bash
oc get pvc -n $NS; oc describe pvc <pvc> -n $NS | sed -n '/^Events:/,$p'     # 🟢
oc get sc                                                                   # 🟢 class exists? default marked?
oc exec deploy/$APP -n $NS -- df -h <mount-path>                            # 🟢 how full
```

| Event | Fix |
|---|---|
| `no storage class is set` | Name the class: `storageClassName: <class>` (🟡) |
| `storageclass … not found` | Fix the class name (🟡) |
| `claim Selector is not supported` / provisioning failed | Remove the selector or use a static PV; L3 for provisioner issues |
| `WaitForFirstConsumer` | Normal until a pod uses the claim |
| Volume 100 % full | Expand if the class allows (`allowVolumeExpansion`): `oc patch pvc <pvc> -p '{"spec":{"resources":{"requests":{"storage":"5Gi"}}}}'` (🟡); else clean up / migrate |

**Practise:** [OCP-019](../stories/DO180/OCP-019-static-pv-pvc-nfs.md) · [OCP-020](../stories/DO180/OCP-020-dynamic-storage-etherpad.md)

---

### SOP-08 · "The new deployment broke the app – roll it back"

```bash
oc rollout status deploy/$APP -n $NS --timeout=10s                         # 🟢 stuck?
oc rollout history deploy/$APP -n $NS                                      # 🟢
oc get rs -n $NS -l app=$APP                                               # 🟢 old vs new ReplicaSet
oc get deploy $APP -n $NS -o jsonpath='{.metadata.annotations.image\.openshift\.io/triggers}{"\n"}'   # 🟢 image trigger?
```
**Fix (🟡):**
- No image trigger: `oc rollout undo deploy/$APP -n $NS` (or `--to-revision=N`).
- **With an image trigger:** roll back the **image stream tag**, or the trigger puts the bad version back: `oc tag <registry>/<repo>@sha256:<good-digest> <is>:<tag> -n $NS`.

**Verify:** `rollout status` complete, the app answers, `oc get deploy -o wide` shows the good image/digest.
**Practise:** [IR-02](../drills/images-and-registries/IR-02-image-trigger-rollback-undone.md) · [OCP-017](../stories/DO180/OCP-017-blue-green-deployment.md)

---

### SOP-09 · "App is slow / high CPU"

```bash
oc adm top pods -n $NS --sort-by=cpu | head                                # 🟢
oc get deploy $APP -n $NS -o jsonpath='{.spec.template.spec.containers[0].resources}{"\n"}'
oc get hpa -n $NS                                                          # 🟢 at max replicas?
oc describe hpa $APP -n $NS | sed -n '/^Events:/,$p'
```
CPU at exactly `limit` → **throttled** (raise the limit or add replicas); HPA `<unknown>` → missing requests; HPA at `max` → raise max if the cluster has room (check `oc adm top nodes`); one pod hot, others idle → load not spreading (sticky sessions, one long job).
**Fix (🟡):** `oc set resources …`, `oc autoscale deploy/$APP --min 2 --max 6 --cpu-percent=70`.
**Practise:** [OCP-023](../stories/DO180/OCP-023-hpa-cpu-autoscaling.md)

---

### SOP-10 · "App can't reach the database / another service"

```bash
P=$(oc get pods -n $NS -l app=$APP -o name | head -1)
oc exec $P -n $NS -- getent hosts <svc>.<target-ns>.svc.cluster.local           # 🟢 DNS
oc exec $P -n $NS -- timeout 3 bash -c '</dev/tcp/<svc>.<target-ns>/<port>' && echo open   # 🟢 TCP
oc get endpointslices -n <target-ns> -l kubernetes.io/service-name=<svc>        # 🟢 backends
oc get networkpolicy -n <target-ns> -o yaml | grep -A10 "podSelector"           # 🟢 policies
```
DNS fails → wrong name/namespace; TCP `refused` → no backend listening / wrong port; TCP **timeout** → NetworkPolicy or egress firewall; TCP ok but app errors → credentials/config.
**Practise:** [ND-05](../drills/networking/ND-05-deny-all-networkpolicy-timeout.md) · [ND-03](../drills/networking/ND-03-wrong-targetport-connection-refused.md)

---

### SOP-11 · "We changed config, the app still uses the old value"

```bash
oc get cm <cm> -n $NS -o yaml | head -20                                    # 🟢 the change is there?
oc get deploy $APP -n $NS -o jsonpath='{.spec.template.spec.containers[0].env}{"\n"}{.spec.template.spec.containers[0].volumeMounts}{"\n"}'
```
Env var → read only at start → `oc rollout restart deploy/$APP -n $NS` (🟡). Mounted with `subPath` → never updates → restart. Mounted directory → updates in ~1 minute; app may cache → restart.
**Practise:** [RB-S43](../runbooks/RB-S43-configmap-updated-app-still-old-value.md) · [RB-S42](../runbooks/RB-S42-createcontainerconfigerror-missing-configmap-key.md) · [RB-S44](../runbooks/RB-S44-secret-password-newline-or-double-base64.md)

---

### SOP-12 · "Collect evidence for the vendor / developers"

```bash
oc adm inspect ns/$NS --dest-dir=/tmp/inspect-$NS                          # 🟢 YAML + logs + events for one namespace
oc logs deploy/$APP -n $NS --all-containers --since=1h > /tmp/$APP.log      # 🟢
oc get events -n $NS --sort-by=.lastTimestamp > /tmp/$NS-events.txt         # 🟢
du -sh /tmp/inspect-$NS                                                     # check size; never commit it
```
🔴 `oc adm must-gather` collects the **whole cluster** (what Red Hat support asks for) – L3, large, may contain sensitive data. On a shared lab, use `oc adm inspect` on your own namespace instead.

---

## 3. L2 procedures – service requests

### SOP-13 · Onboard a new team project (🟡 project-level)

```bash
T=team-a
oc new-project $T --display-name="Team A" --description="Owner: team-a"
oc create quota $T-quota -n $T --hard=requests.cpu=2,requests.memory=4Gi,limits.memory=8Gi,pods=20,persistentvolumeclaims=5
cat <<EOF | oc apply -n $T -f -
apiVersion: v1
kind: LimitRange
metadata: {name: defaults}
spec:
  limits:
  - type: Container
    default:        {cpu: 500m, memory: 512Mi}
    defaultRequest: {cpu: 50m,  memory: 128Mi}
EOF
oc adm policy add-role-to-group edit $T-devs -n $T            # group must exist (identity provider / oc adm groups)
oc adm policy add-role-to-group view $T-viewers -n $T
oc describe quota -n $T; oc get limitrange -n $T; oc get rolebindings -n $T
```
**Verify:** `oc auth can-i create deployments -n $T --as=<user-in-group> --as-group=$T-devs` → yes.
On a shared lab: use your own user, your own project and test groups named after you.

### SOP-14 · Quota increase request

```bash
oc describe quota -n $NS                                                    # 🟢 used vs hard
oc adm top pods -n $NS --sum                                                # 🟢 real usage
oc patch quota <quota> -n $NS -p '{"spec":{"hard":{"requests.memory":"8Gi"}}}'   # 🟡 after approval
```
Check the cluster has room first (`oc adm top nodes`, node *Allocated resources*). Raising quota beyond cluster capacity just moves the failure to `Pending`.

### SOP-15 · Access request ("give X edit on project Y")

```bash
oc get rolebindings -n $NS -o wide                                          # 🟢 who has what
oc adm policy who-can delete pods -n $NS | head -20                         # 🟢
oc adm policy add-role-to-user edit <user> -n $NS                           # 🟡 least privilege: view < edit < admin
oc auth can-i create deployment -n $NS --as=<user>                          # 🟢 verify
oc adm policy remove-role-from-user edit <user> -n $NS                      # 🟡 revoke
```
Never `cluster-admin` for an application request; prefer **groups** over individual users.

### SOP-16 · Expose an app over HTTPS (edge route with a certificate)

```bash
openssl req -x509 -newkey rsa:2048 -nodes -days 90 -keyout tls.key -out tls.crt \
  -subj "/CN=$APP-$NS.apps.<cluster-domain>"                                # self-signed for the lab
oc create route edge $APP-tls --service=$APP --cert=tls.crt --key=tls.key \
  --hostname=$APP-$NS.apps.<cluster-domain> -n $NS                          # 🟡
oc get route $APP-tls -n $NS
curl -sk -o /dev/null -w '%{http_code}\n' https://$APP-$NS.apps.<cluster-domain>/
echo | openssl s_client -connect $APP-$NS.apps.<cluster-domain>:443 -servername $APP-$NS.apps.<cluster-domain> 2>/dev/null | openssl x509 -noout -subject -dates
rm -f tls.key                                                               # never keep/commit private keys
```
Edge = TLS ends at the router; passthrough = TLS goes to the pod; re-encrypt = router → pod TLS again. (DO280 chapter 4.)

### SOP-17 · Certificate expiry check on routes (🟢)

```bash
for R in $(oc get route -n $NS -o jsonpath='{range .items[?(@.spec.tls)]}{.spec.host}{"\n"}{end}'); do
  echo -n "$R  "; echo | openssl s_client -connect $R:443 -servername $R 2>/dev/null | openssl x509 -noout -enddate
done
```
Anything expiring within 30 days → renew and replace the route's certificate before it breaks.

---

## 4. L3 procedures – platform and nodes

> On a shared lab these are **🟢 read-only practice**. The change steps (🔴) are listed so you know them – do them only on your own cluster.

### SOP-18 · Node NotReady

```bash
oc get nodes; oc describe node <node> | sed -n '/Conditions:/,/Addresses:/p'          # 🟢 which condition, since when
oc get pods -A -o wide --field-selector spec.nodeName=<node> | head                   # 🟢 what runs there
oc debug node/<node> -- chroot /host systemctl is-active kubelet crio                 # 🟢 if the node still answers
oc debug node/<node> -- chroot /host journalctl -u kubelet --since "30 min ago" --no-pager | tail -40
oc debug node/<node> -- chroot /host df -h / /var /var/lib/containers                 # 🟢 disk
oc get csr | grep -i pending                                                          # 🟢 certificate renewal stuck?
```
🔴 Fixes: restart kubelet (`systemctl restart kubelet`), free disk, approve a **verified** CSR (`oc adm certificate approve <csr>`), reboot via the machine API or infrastructure team. If the node doesn't answer `oc debug` at all → console/BMC/hypervisor (infrastructure team).

### SOP-19 · Cluster operator Degraded

```bash
oc get co <name>; oc describe co <name> | sed -n '/Conditions:/,/Extension:/p'         # 🟢 the message
oc get co <name> -o jsonpath='{.status.relatedObjects}' | tr ',' '\n' | grep namespace # 🟢 where it lives
oc get pods -n openshift-<name>; oc logs -n openshift-<name>-operator deploy/<name>-operator --tail=50
oc get events -n openshift-<name> --sort-by=.lastTimestamp | tail
```
The condition **message** usually names the broken object. Common: a node not ready (operators wait for it), certificates, a bad config change (e.g. OAuth identity provider typo – roll back the config). 🔴 Open a support case with `oc adm must-gather` if the cause isn't clear.

### SOP-20 · Node pressure (disk, memory, PIDs)

```bash
oc describe node <node> | grep -E "Pressure|Allocated" -A6                             # 🟢
oc adm top node <node>; oc adm top pods -A --sort-by=memory | head                     # 🟢
oc debug node/<node> -- chroot /host sh -c 'df -h /var/lib/containers; crictl images | wc -l; crictl ps -a --state exited | wc -l'
```
Kubelet evicts pods under pressure (`Evicted`). 🔴 Fixes: let image garbage collection run / `crictl rmi --prune`, remove exited containers, move noisy workloads, add capacity. Fix the **cause** (a pod without limits, logs filling `/var`) or it returns.

### SOP-21 · etcd health (read-only)

```bash
oc get pods -n openshift-etcd -l app=etcd -o wide                                      # 🟢 one per control-plane node
oc get co etcd
E=$(oc get pods -n openshift-etcd -l app=etcd -o name | head -1)
oc rsh -n openshift-etcd -c etcdctl $E etcdctl endpoint health -w table                # 🟢
oc rsh -n openshift-etcd -c etcdctl $E etcdctl endpoint status -w table                # 🟢 leader, DB size
```
Watch: unhealthy members, DB size growing, frequent leader changes (slow disks). 🔴 Backup: `/usr/local/bin/cluster-backup.sh /home/core/backup` on a control-plane node; restore is a DR procedure – own cluster only. ([etcd quorum](etcd-quorum.md))

### SOP-22 · Pre-upgrade readiness (read-only)

```bash
oc get clusterversion; oc adm upgrade                                                  # 🟢 channel, available updates
oc get co | awk '$3!="True" || $4!="False" || $5!="False"'                             # 🟢 all healthy first
oc get mcp; oc get nodes                                                               # 🟢
oc get pdb -A | awk 'NR==1 || $4==0'                                                   # 🟢 PDBs that block drains (ALLOWED DISRUPTIONS 0)
oc get csv -A | grep -v Succeeded | head                                               # 🟢 operators healthy
```
🔴 The upgrade itself (`oc adm upgrade --to=<version>`), channel changes and pausing MCPs are change-controlled – never on a shared lab. (DO280 chapter 9.)

### SOP-23 · Node maintenance (cordon, drain, uncordon)

```bash
oc get pods -A -o wide --field-selector spec.nodeName=<node> | wc -l                   # 🟢 what will move
oc get pdb -A                                                                          # 🟢 what may block
# 🔴 own cluster only:
oc adm cordon <node>
oc adm drain <node> --ignore-daemonsets --delete-emptydir-data --timeout=10m
# … maintenance …
oc adm uncordon <node>
```
A drain stuck forever = a PDB with 0 allowed disruptions or a pod without a controller.

### SOP-24 · Capacity report

```bash
oc adm top nodes                                                                       # 🟢 real usage
for N in $(oc get nodes -o name); do echo "== $N"; oc describe $N | grep -A6 "Allocated resources" | grep -E "cpu|memory"; done
oc get pods -A --no-headers | wc -l; oc get nodes -o jsonpath='{range .items[*]}{.metadata.name}{" maxPods="}{.status.allocatable.pods}{"\n"}{end}'
```
Report **requests vs allocatable** (scheduling capacity) *and* real usage. Above ~80 % requested → new pods start failing with `Insufficient …`.

### SOP-25 · "Who changed this?" (audit)

```bash
oc get deploy $APP -n $NS -o jsonpath='{.metadata.managedFields[*].manager}{"\n"}'     # 🟢 which tool/user wrote fields
oc rollout history deploy/$APP -n $NS                                                  # 🟢
oc get events -n $NS --sort-by=.lastTimestamp | tail -20
# 🔴 API audit logs (cluster-admin, large):
oc adm node-logs --role=master --path=kube-apiserver/ | head
```

---

## 5. Writing the ticket update

Every L2/L3 ticket update has the same five lines – they're what makes you look senior:

```text
Impact:       who/what is affected, since when (first failing timestamp)
Findings:     the evidence – exact status, event or log line (copy it)
Root cause:   one sentence; "not yet known" is allowed
Action taken: the commands/changes, with time
Verification: how you proved it's fixed (curl 200 ×10, RESTARTS stable 15 min, …)
Next / prevention: follow-up for developers or L3; how to stop it happening again
```

Example (from a lab incident): *Impact: route returned 503 for 6 min. Findings: Service selector `app=quotes-database`, pods labelled `app=quotes-db`, EndpointSlice empty. Root cause: selector typo in the Service manifest. Action: patched the selector 17:21. Verification: endpoint present, 10/10 requests 200. Prevention: deploy Services from the same template as Deployments.*

---

## 6. Practice plan on a lab cluster

Work in **your own project**. Break things on purpose, then run the matching SOP **without looking at the fix** – time yourself.

| Week | Practise | Break it yourself (🟡 own project) |
|---|---|---|
| 1 | §1 health check daily (5 min, 🟢) | — |
| 1 | SOP-01, SOP-10 | Scale to 0; typo in a Service selector; wrong `targetPort`; deny-all NetworkPolicy ([network drills](../drills/networking/README.md)) |
| 2 | SOP-02, SOP-03, SOP-04, SOP-05 | Wrong image tag; missing env var; probe on the wrong port; 35Mi memory limit on a leaking app |
| 2 | SOP-06, SOP-07 | 64Gi request; PVC with a class typo |
| 3 | SOP-08, SOP-11 | Bad image + image trigger → roll back by tag; change a ConfigMap used as env |
| 3 | SOP-13 – SOP-16 | Onboard a test project with quota, LimitRange, role bindings, an edge route |
| 4 | SOP-18 – SOP-25 **read steps only** | — (shared cluster: observe, don't change) |
| 4 | Mock incident | Ask someone to break 3 things in your project; fix with SOPs + write the §5 ticket update |

**Done when:** each L2 SOP is solved in under 10 minutes without notes, and you can explain each L3 SOP's read steps and its 🔴 change steps out loud.
