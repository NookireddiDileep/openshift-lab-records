# ND-07 – The NetworkPolicy test that passed by accident (HostNetwork router, same node)

| Quick facts | |
|---|---|
| **Date and duration** | 2026-12-07, about 30 minutes (part of a 10-layer full-application build) |
| **Platform** | Shared lab OpenShift 4.19, **2 nodes**: `master-0` (control-plane + worker, no taints) and `worker-1`; OVN-Kubernetes; default router published as **HostNetwork** on `master-0`; project `fullapp` |
| **Symptom** | A deny-all ingress NetworkPolicy left the Route working (**200**). Later, with the app moved to the other node, the Route returned **503** even with the standard "allow from the ingress namespace" policy in place |
| **Root cause** | A HostNetwork router reaches pods **from the node**, not from a pod in `openshift-ingress`. Node-to-pod traffic on the **same node** is always allowed (kubelet probes need it), so the first test passed only because the router and one app pod shared a node. Across nodes, the `ingress` namespace label never matches |
| **Fix** | Also allow namespaces labelled `policy-group.network.openshift.io/host-network: ""` – and always test with the app on a **different** node from the router |

> Follow-up to [ND-05](ND-05-deny-all-networkpolicy-timeout.md), which recorded "the router's traffic got through deny-all" as observed behaviour without proving why. This drill proves the mechanism and corrects ND-05's suggested allow rule for HostNetwork routers.

---

## 1. Problem statement

Lock an application down with NetworkPolicy so that **only** the router and pods in its own project can reach it, and **prove** the policy works – including for outside users coming through the Route.

---

## 2. Detailed description of the problem

**What happened (the story).** The app had two replicas: one on `master-0`, one on `worker-1`. A deny-all ingress policy was applied and the HTTPS Route was tested – **200**. A test pod in another project was blocked, so policies were clearly being enforced. Everything looked fine. Only when both app pods were pinned to `worker-1` did the deny-all block the Route (503) – and then adding the usual "allow from the ingress namespace" policy **still** gave 503.

**In plain words.** The router is the building's front door. On this cluster it isn't a normal pod – it runs **in the node's own network** (HostNetwork). When it forwards a request to an app pod on **its own node**, the network treats it as "the node talking to its own pod", which is always allowed – otherwise health checks would break. When the app pod is on **another** node, the request arrives from the router node's IP, and the policy applies. The usual allow rule says "let in pods from the `openshift-ingress` namespace" – but the router's traffic doesn't come from a pod in that namespace, it comes from a node.

**What you need to know to understand it:**

| Term | Simple meaning |
|---|---|
| **NetworkPolicy** | Firewall rules for pods. Once any policy selects a pod, all ingress not explicitly allowed is dropped |
| **Endpoint publishing strategy** | How the router is exposed: `HostNetwork` (bare metal: router on the node's IP), `LoadBalancerService` (cloud), `NodePort` |
| **Same-node host traffic** | Node → its own local pods is always allowed by OVN-Kubernetes (kubelet probes depend on it) |
| **`policy-group.network.openshift.io/ingress`** | Label OpenShift puts on the router's namespace for use in policies |
| **`policy-group.network.openshift.io/host-network`** | Label OpenShift provides to match **host-network** traffic in policies |
| **HAProxy health checks** | The router stops sending to endpoints it can't reach and uses the others |

**Why this problem is tricky:** the first test gives a correct-looking result for the wrong reason. With pods spread across nodes, the router silently uses the pod it can still reach on its own node – every request returns 200. The failure only appears when scheduling changes (scale down, node drain, new rollout) leave no app pod on the router's node: an outage that "can't be caused by the network policy, because we tested it".

---

## 3. Lab setup

```bash
# App (from the full-application build): Deployment web (2 replicas via HPA), Service web:8080,
# edge Route web-tls with its own certificate. Project: fullapp.
TH=$(oc get route web-tls -o jsonpath='{.spec.host}')

# Where is the router, and how is it published?
oc get ingresscontroller default -n openshift-ingress-operator -o jsonpath='{.status.endpointPublishingStrategy.type}{"\n"}'
oc get pods -n openshift-ingress -o wide
oc get pods -n openshift-ingress -o jsonpath='{range .items[*]}{.metadata.name}{" hostNetwork="}{.spec.hostNetwork}{"\n"}{end}'
oc get pods -l app=web -o wide
oc get nodes -o wide | awk '{print $1, $6}'

# 1. Deny-all ingress
cat > np-deny-all.yaml <<'EOF'
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: deny-all-ingress
spec:
  podSelector: {}
  policyTypes: [Ingress]
EOF
oc apply -f np-deny-all.yaml
for i in $(seq 1 10); do curl -sk -m 6 -o /dev/null -w '%{http_code} ' https://$TH/; done; echo

# 2. Move both app pods to the node WITHOUT the router
oc patch deploy web -p '{"spec":{"template":{"spec":{"nodeSelector":{"kubernetes.io/hostname":"worker-1"}}}}}'
oc rollout status deploy/web; oc get pods -l app=web -o wide
for i in 1 2 3; do curl -sk -m 8 -o /dev/null -w '%{http_code} ' https://$TH/; done; echo

# 3. The usual allow rule (router namespace + same namespace)
cat > np-allow.yaml <<'EOF'
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-router-and-same-ns
spec:
  podSelector:
    matchLabels: {app: web}
  policyTypes: [Ingress]
  ingress:
  - from:
    - namespaceSelector:
        matchLabels:
          policy-group.network.openshift.io/ingress: ""
    - podSelector: {}
    ports:
    - port: 8080
EOF
oc apply -f np-allow.yaml
for i in 1 2 3; do curl -sk -m 8 -o /dev/null -w '%{http_code} ' https://$TH/; done; echo

# 4. Fix: also allow host-network traffic
cat > np-allow.yaml <<'EOF'
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-router-and-same-ns
spec:
  podSelector:
    matchLabels: {app: web}
  policyTypes: [Ingress]
  ingress:
  - from:
    - namespaceSelector:
        matchLabels:
          policy-group.network.openshift.io/ingress: ""
    - namespaceSelector:
        matchLabels:
          policy-group.network.openshift.io/host-network: ""
    - podSelector: {}
    ports:
    - port: 8080
EOF
oc apply -f np-allow.yaml
for i in 1 2 3; do curl -sk -m 8 -o /dev/null -w '%{http_code} ' https://$TH/; done; echo

# 5. Undo the pin; confirm other projects are still blocked
oc patch deploy web --type json -p '[{"op":"remove","path":"/spec/template/spec/nodeSelector"}]'
oc rollout status deploy/web
oc run nettest -n other-project --image=registry.access.redhat.com/ubi9/ubi-minimal --rm -i --restart=Never -- \
  curl -s -m 5 -o /dev/null -w 'other project: %{http_code}\n' http://web.fullapp.svc:8080/ ; echo "exit=$?"
```

---

## 4. My lab execution summary

| # | Step | Result |
|---|---|---|
| 1 | Deny-all, app pods on `worker-1` **and** `master-0`, test through the Route | ❌ unexpected **200** |
| 2 | Allow rule (ingress label + same namespace) applied | 200 – looked correct |
| 3 | Pod in another project → Service | `000`, curl exit **28** (timeout) – policies **are** enforced |
| 4 | Inspect the router | `HostNetwork`; router pod `hostNetwork=true`, IP = `master-0`'s node IP; one app pod also on `master-0` |
| 5 | Deny-all only, 10 requests | **10 × 200** – router used the same-node pod |
| 6 | Pin both app pods to `worker-1`, deny-all only | **503 503 503** – now really blocked |
| 7 | Add the usual allow (ingress label) | **Still 503 503 503** |
| 8 | Add the `host-network` policy group to the allow | **200 200 200** |
| 9 | Remove the pin; other project again | `000`, exit 28 – still isolated |

---

## 5. Observations

### 5.1 Policies are enforced – but the Route still works under deny-all
```text
after deny-all: 200
other project: 000
exit=28
```

### 5.2 The router lives on a node, beside one of the app pods
```text
HostNetwork
router-default-…   1/1   Running   <node IP of master-0>   master-0
router-default-… hostNetwork=true
web-…-689jl        1/1   Running   10.129.x.x              worker-1
web-…-j888p        1/1   Running   10.128.x.x              master-0
```

### 5.3 Deny-all only: all 10 requests answered by the same-node pod
```text
200 200 200 200 200 200 200 200 200 200
```

### 5.4 App moved off the router's node: blocked – and the usual allow doesn't help
```text
web-…-9tkz6   1/1   Running   worker-1
web-…-xchmf   1/1   Running   worker-1
503 503 503          ← deny-all only
503 503 503          ← + allow from policy-group.network.openshift.io/ingress
```

### 5.5 With the host-network group allowed
```text
web-…-59fnx   1/1   Running   worker-1
web-…-fntnl   1/1   Running   worker-1
200 200 200
other project: 000   exit=28
```

---

## 6. Lab results

| Test | App pods on | Policy | Route result |
|---|---|---|---|
| A | both nodes (one beside the router) | deny-all | **200** (false pass) |
| B | `worker-1` only | deny-all | 503 |
| C | `worker-1` only | deny-all + allow `ingress` group | **503** |
| D | `worker-1` only | deny-all + allow `ingress` + `host-network` groups | 200 ✅ |
| E | both nodes | final policy | 200; other projects blocked ✅ |

---

## 7. Detailed solution explanation (RCA)

**Root cause.** The default IngressController on this bare-metal cluster is published as **HostNetwork**: HAProxy runs in `master-0`'s network namespace and connects to app pods from the node's IP. OVN-Kubernetes always permits traffic from a node to pods **on that same node** – kubelet probes come from the host and must not be broken by NetworkPolicy. So:

- With an app pod on `master-0`, the router could always reach it, deny-all or not. HAProxy marked the unreachable `worker-1` endpoint down and sent every request to the local one → 200, a **false pass**.
- With both pods on `worker-1`, the router's traffic crossed nodes, arrived from `master-0`'s IP and was subject to policy → 503.
- The usual allow rule selects **namespaces** labelled `policy-group.network.openshift.io/ingress` – i.e. pods running in the router's namespace. A HostNetwork router has no pod-network identity, so the rule never matched → still 503.
- OpenShift provides a separate policy group for host-network traffic, `policy-group.network.openshift.io/host-network`. Allowing it let the router (and other host-network sources) in → 200, while pods in other projects stayed blocked.

**Why it matters in production.** The false pass hides until scheduling changes: a node drain, a scale-down or a rollout leaves no replica on the router's node, and the app goes down "for no reason" days after the policy change.

**Prevention.**
1. Before writing ingress policies, check the publishing strategy: `oc get ingresscontroller default -n openshift-ingress-operator -o jsonpath='{.status.endpointPublishingStrategy.type}'`.
2. On HostNetwork clusters, allow **both** policy groups (`ingress` and `host-network`) in "allow the router" policies.
3. Test policies with the app on a node **without** a router pod (temporary `nodeSelector`), and test from another namespace too.
4. Repeat the outside test several times – a single 200 proves little when one endpoint can still be reached.

---

## 8. Learnings

1. **A passing NetworkPolicy test can be an accident of scheduling.** Know where the router and the app pods run before trusting the result.
2. **HostNetwork routers don't come from `openshift-ingress` pods** – they come from nodes. Allow `policy-group.network.openshift.io/host-network` as well.
3. **Same-node host-to-pod traffic is always allowed** (it's how kubelet probes work).
4. **Timeout (`000`, exit 28) = dropped by policy; 503 = the router had no reachable endpoint.**
5. **The router hides partial failures:** with one reachable endpoint left, users see 200 while half the backends are unreachable.
6. **Read the cluster, not just the YAML:** `oc get ingresscontroller`, `oc get pods -o wide`, `oc get nodes -o wide` decided this drill.

**Interview line:** *"A deny-all policy looked fine because the HostNetwork router shared a node with one replica – node-local traffic isn't filtered. Moving the app off that node showed the real behaviour: even the usual allow-from-ingress rule failed, because a HostNetwork router's traffic comes from the node. Allowing the host-network policy group fixed it. Now I always test policies with the app on a node without a router."*

Related: [ND-05 – deny-all timeout](ND-05-deny-all-networkpolicy-timeout.md) · [network path decoder](../../reference/network-path-decoder.md) · [DO280 scenario bank P38](../../scenarios/DO280-RCA-scenario-bank.md#ch-4--network-security-tls-networkpolicy)
