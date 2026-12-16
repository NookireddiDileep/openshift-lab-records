# CE-005 — OVN-Kubernetes from scratch

> **In one sentence:** OVN-Kubernetes (**OVN = Open Virtual Network**) is OpenShift's network: it gives every pod an IP address, carries traffic between pods on any node, turns Services and NetworkPolicies into rules inside a virtual switch, and controls how traffic leaves the cluster, all without kube-proxy.

**Who this is for:** beginners (sections 1–2), engineers (sections 3–7) and anyone preparing for senior or architect roles (sections 8–11).

**Builds on:** [CE-004 – controllers](CE-004-openshift-controllers-from-scratch.md) (OVN-Kubernetes is a set of controllers), and the hand-built network in [container internals Lab 04](https://github.com/NookireddiDileep/kubernetes-labs/blob/main/06-container-internals/labs/lab-04-container-networking/README.md). The short reference is the [OVN-Kubernetes chapter](../reference/openshift-architecture.md#-ovn-kubernetes) of the architecture notes.

### The names, in full

| Short name | Full form | Plain meaning |
| --- | --- | --- |
| **OVN** | **Open Virtual Network** | An open-source project that builds virtual switches, routers, load balancers and firewalls in software |
| **OVN-Kubernetes** | OVN adapted for Kubernetes | The network plugin (CNI) that turns Kubernetes pods, Services and policies into an OVN network. OpenShift's only network plugin since 4.17 |
| **OVS** | **Open vSwitch** | The software switch on every node that OVN drives; it moves the actual packets |
| **CNI** | **Container Network Interface** | The standard way a runtime asks a network plugin to wire up a pod |
| **Geneve** | **Generic Network Virtualization Encapsulation** | The tunnel format that carries pod traffic between nodes |
| **NAT / SNAT / DNAT** | **Network Address Translation** / **Source** NAT / **Destination** NAT | Rewriting the sender's (SNAT) or receiver's (DNAT) address on a packet |
| **ACL** | **Access Control List** | An allow-or-drop rule; how NetworkPolicies are enforced |
| **MTU** | **Maximum Transmission Unit** | The largest packet a network link carries in one piece |
| **nbdb / sbdb** | **Northbound / Southbound database** | OVN's logical map / the low-level flows built from it |

---

## 1. The idea in plain words

Think of a **city's road network**.

- Every **house** has an address. → Every **pod** gets an IP address.
- Every **neighbourhood** has its own block of addresses. → Every **node** gets its own block of pod IPs (a `/23`).
- Streets inside a neighbourhood connect neighbours directly. → A **virtual switch on each node** connects pods on that node.
- A **motorway tunnel** links neighbourhoods. → A **Geneve tunnel** carries pod traffic from one node to another, wrapped inside normal node-to-node packets.
- A **company switchboard number** reaches whichever employee is free. → A **Service** IP reaches one of its pods.
- **Security gates** decide who may enter a street. → **NetworkPolicies** decide which pods may talk to which.
- The **city exit** onto the national road network. → Traffic leaving the cluster goes out through the node, under the node's own address.

Nobody drives the roads by hand. A **city planning office** draws the map (OVN's databases), and **road crews on every street** paint the lines (Open vSwitch on every node).

### Coming from Lab 04? You've already built a small version

In [Lab 04](https://github.com/NookireddiDileep/kubernetes-labs/blob/main/06-container-internals/labs/lab-04-container-networking/README.md) you wired two network namespaces together by hand. OVN-Kubernetes does the same jobs, automatically and across many nodes:

| What you built by hand in Lab 04 | What OVN-Kubernetes uses |
| --- | --- |
| `ip netns add red` | One network namespace per pod, created by the runtime |
| veth pair `veth-red` ↔ `veth-red-br` | A veth pair per pod: `eth0` inside, a long hashed name on the host |
| Linux bridge `br0` | **Open vSwitch bridge `br-int`** (integration bridge), one per node |
| `10.10.0.0/24`, gateway `10.10.0.1` on `br0` | The node's pod subnet (for example `10.129.0.0/23`), gateway `.1` on a virtual router |
| Nothing (one host only) | **Geneve tunnels** between nodes |
| `ip route add default via 10.10.0.1` | The same default route, put inside every pod automatically |
| `iptables … MASQUERADE` | **SNAT to the node's IP** inside OVN's gateway router, out through `br-ex` |
| Nothing | **Services** as OVN load balancers, and **NetworkPolicies** as OVN access rules |

---

## 2. The parts, and who does what

```mermaid
flowchart TB
  subgraph CP[Control plane]
    CM["ovnkube-control-plane<br/>cluster manager:<br/>gives each node its pod subnet"]
  end
  subgraph N1["Every node: ovnkube-node pod (8 containers)"]
    OC["ovnkube-controller<br/>turns pods, Services, policies<br/>into OVN's logical map"]
    NB[("nbdb<br/>northbound DB:<br/>the logical map")]
    ND["northd<br/>translates the map<br/>into flows"]
    SB[("sbdb<br/>southbound DB:<br/>the flows")]
    OVC["ovn-controller<br/>programs Open vSwitch"]
    OVS["Open vSwitch on the host<br/>br-int and br-ex"]
    OC --> NB --> ND --> SB --> OVC --> OVS
  end
  API[("API server")] --> CM
  API --> OC
```

| Part | Plain meaning | Runs where |
| --- | --- | --- |
| **ovnkube-control-plane** (cluster manager) | The town planner: hands each node its address block and its tunnel address | `openshift-ovn-kubernetes`, on control-plane nodes |
| **ovnkube-controller** | Watches pods, Services, NetworkPolicies and nodes; writes them as a **logical network** into the node's own database | Inside `ovnkube-node`, on every node |
| **nbdb** (northbound database) | The **logical map**: switches, routers, load balancers, access rules, in network terms | Inside `ovnkube-node` |
| **northd** | Translates the logical map into low-level **flows** | Inside `ovnkube-node` |
| **sbdb** (southbound database) | The flows, ready to be installed | Inside `ovnkube-node` |
| **ovn-controller** | Installs the flows into Open vSwitch on this node | Inside `ovnkube-node` |
| **Open vSwitch** (`ovs-vswitchd`) | The actual switch that moves every packet | On the host itself, as a system service |
| Other containers | `ovn-acl-logging` (logs for policies with logging), two `kube-rbac-proxy` containers (secure metrics) | Inside `ovnkube-node` |

**Interconnect mode (OpenShift 4.14 and later).** Every node runs its **own** set of OVN databases and only knows its own part of the network in detail. Nodes are joined by a **transit switch**. That's why `ovnkube-node` has 8 containers, and why one node's database problem doesn't stop the whole cluster's network.

The whole thing is a set of **controllers** ([CE-004](CE-004-openshift-controllers-from-scratch.md)): Kubernetes objects in, logical network out, flows into the switch. Level-triggered, like everything else.

---

## 3. The address plan

Three separate address ranges, all chosen at install time and hard to change afterwards:

| Network | OpenShift default | Used for |
| --- | --- | --- |
| **Cluster (pod) network** | `10.128.0.0/14`, one `/23` per node | Pod IPs (about 510 per node) |
| **Service network** | `172.30.0.0/16` | ClusterIP addresses. These never exist on any interface: they're only rules |
| **Machine network** | Your own node subnet | Node IPs, and the outer addresses of Geneve tunnels |

OVN also uses internal ranges you'll see in its map and inside pods: `100.64.0.0/16` (the "join" network between routers), `100.88.0.0/16` (the transit switch between nodes) and a **masquerade** range (`169.254.0.0/17` on recent versions) for traffic between the node itself and OVN. They must not overlap your real networks.

**MTU.** Geneve wraps every pod packet in an extra header of **100 bytes**. On a normal 1500-byte network, pods therefore get **1400**. Get this wrong and you see the classic symptom: **small requests work, large ones hang**.

```bash
oc get network.config cluster -o jsonpath='{.spec.clusterNetwork}{"\n"}{.spec.serviceNetwork}{"\n"}{.status.clusterNetworkMTU}{"\n"}'
oc get node <node> -o jsonpath='{.metadata.annotations.k8s\.ovn\.org/node-subnets}{"\n"}'
```

---

## 4. The logical network: OVN's map

`ovnkube-controller` draws this map in `nbdb`. It's virtual, but it behaves exactly like real switches and routers:

```text
   pods on node A                              pods on node B
   (10.129.0.0/23)                             (10.128.0.0/23)
        │                                            │
 ┌──────┴───────┐                             ┌──────┴───────┐
 │ switch nodeA │                             │ switch nodeB │      one logical switch per node
 └──────┬───────┘                             └──────┬───────┘
 ┌──────┴────────────┐   transit switch   ┌──────────┴────────┐
 │ ovn_cluster_router│◄══(Geneve tunnel)══►│ ovn_cluster_router│     routes between nodes
 └──────┬────────────┘   100.88.0.0/16    └──────────┬────────┘
        │ join switch (100.64.0.0/16)                │
 ┌──────┴──────┐                             ┌──────┴──────┐
 │  GR_nodeA   │  gateway router:            │  GR_nodeB   │
 │  SNAT to    │  traffic leaving            │             │
 │  node IP    │  the cluster                │             │
 └──────┬──────┘                             └──────┬──────┘
   ext_nodeA (external switch)                 ext_nodeB
     br-ex → node NIC → outside world           br-ex → node NIC
```

| Piece | Plain meaning |
| --- | --- |
| **Node switch** (named after the node) | The street: every pod on the node plugs in here |
| **ovn_cluster_router** | The junction that routes between this node's pods and other nodes |
| **Transit switch** | The motorway between nodes. Packets on it really travel inside **Geneve tunnels** (UDP port 6081) between node IPs |
| **Join switch** | A small internal link between the cluster router and the gateway router |
| **Gateway router `GR_<node>`** | The city exit: translates pod IPs to the node's IP (SNAT) for traffic leaving the cluster |
| **External switch `ext_<node>`** | Connects the gateway router to `br-ex`, and so to the node's real network card |
| **br-int** | The Open vSwitch bridge where every pod's veth plugs in, and where nearly all OVN flows live |
| **br-ex** | The Open vSwitch bridge holding the node's real network card; the way in and out of the node |
| **ovn-k8s-mp0** | The "management port": how the node itself (host processes, the kubelet's health checks) reaches pods. It takes the `.2` address of the node's pod subnet; the router has `.1` |

**Each node's map shows only its own part.** In interconnect mode, a node's `nbdb` holds its own switch, routers and gateway, plus the shared `transit_switch`. Other nodes' switches don't appear: they're reached through the transit switch.

**A pod's MAC address is its IP.** OVN-Kubernetes builds every pod's MAC from `0a:58` plus the IP in hex: `0a:58:0a:81:00:86` = `10.129.0.134`. No MAC look-ups are ever needed.

---

## 5. Five packet walks, step by step

### Walk 1: pod → pod, same node

```text
pod A eth0 ──veth──► br-int (node switch) ──veth──► pod B eth0
```

Same `/23`, so no routing: the node switch delivers it directly. Nothing leaves the node.

### Walk 2: pod → pod, different nodes

```mermaid
sequenceDiagram
  autonumber
  participant A as Pod A (node 1)
  participant S1 as br-int node 1<br/>(switch + router)
  participant T as Geneve tunnel<br/>UDP 6081, node IP → node IP
  participant S2 as br-int node 2<br/>(router + switch)
  participant B as Pod B (node 2)
  A->>S1: packet to 10.128.0.20 (not my /23)
  S1->>S1: node switch → ovn_cluster_router → transit switch
  S1->>T: wrap inside Geneve (adds 100 bytes)
  T->>S2: arrives at node 2's IP
  S2->>S2: unwrap → router → node 2's switch
  S2->>B: delivered to Pod B's veth
```

On the physical network you'd only see **UDP 6081 between the two node IPs**. The pod IPs are hidden inside.

### Walk 3: pod → Service (and why there's no kube-proxy)

```text
pod A ──► "172.30.45.10:8080" ──► br-int: OVN load balancer picks a pod (DNAT to 10.129.0.33:8080)
                                   └──► then Walk 1 or Walk 2 to that pod
```

- The Service's ClusterIP **exists nowhere**: no interface, no process. It's only a **load-balancer rule inside Open vSwitch**, applied the moment the packet leaves the pod.
- **There is no kube-proxy and there are no `KUBE-SVC` iptables chains on OpenShift.** Engineers coming from other Kubernetes setups often look for them while troubleshooting. They won't find them.
- The backends are the Service's **EndpointSlices**, so a pod that isn't Ready is simply not in the rule ([CE-003 / Story-01](CE-003-openshift-objects-from-scratch.md#6-how-objects-connect)).

### Walk 4: pod → the internet

```text
pod ──► node switch ──► ovn_cluster_router ──► join switch ──► GR_<node>: SNAT 10.129.0.33 → node IP
                                                                  └──► br-ex ──► node NIC ──► internet
```

The outside world sees the **node's IP**, not the pod's. That's Lab 04's MASQUERADE, done inside OVN. If you need a **fixed, predictable** source address (for a partner's firewall, say), use an **EgressIP** (section 6).

### Walk 5: outside → Route → pod

```text
client ──► node IP :443 ──► router pod (HAProxy on the node's network)
                              └──► straight to a pod IP from the Service's endpoints
                                   (via ovn-k8s-mp0 → br-int → pod)
```

The OpenShift router reads the **endpoints** behind a Route's Service and connects **directly to pod IPs**, not to the ClusterIP. That's why a Route returns 503 when the endpoints are empty, even though the Service exists.

---

## 6. Policies and egress: the security gates

### NetworkPolicy → OVN access rules (ACLs)

| Rule | Plain meaning |
| --- | --- |
| No policy selects a pod | Everything allowed, in and out |
| A policy selects a pod for **Ingress** | Now **only** what that policy allows can come in. Everything else is dropped |
| Several policies select the same pod | Their allowances **add up**; they never cancel each other |
| A policy denies egress | Remember **DNS** (UDP/TCP 53 to `openshift-dns`), or every name lookup fails |

`ovnkube-controller` turns each policy into **ACLs on port groups** (groups of pod ports) in `nbdb`. Dropped packets are dropped inside Open vSwitch, at the pod's own port, so there's no single firewall box to look at.

Cluster administrators can also set **AdminNetworkPolicy** and **BaselineAdminNetworkPolicy** in recent OpenShift versions: cluster-wide rules that namespaces can't override (or a baseline they can).

### Controlling traffic that leaves the cluster

| Object | What it does |
| --- | --- |
| **EgressIP** | All traffic from chosen namespaces leaves with **one fixed IP**, hosted on nodes labelled `k8s.ovn.org/egress-assignable` |
| **EgressFirewall** | Per-namespace allow and deny list for destinations outside the cluster. One per namespace, and it must be named `default` |

---

## 7. Multus: more than one network per pod

**Multus** is always installed. A pod can get **extra interfaces** besides `eth0` by naming a `NetworkAttachmentDefinition`: for storage networks, telco workloads, VMs (OpenShift Virtualization) or high-speed GPU networks. `eth0` always stays on the OVN-Kubernetes network.

### User-Defined Networks (UDNs)

Recent OpenShift versions can give a namespace (or a set of namespaces) **its own isolated network** instead of the shared cluster network: a **UserDefinedNetwork** or **ClusterUserDefinedNetwork**. Each one gets its own logical switch, gateway router and external switch in OVN's map, and its own patch ports between `br-int` and `br-ex`. They're used for strong tenant isolation and for virtual machines that need a stable network. On a shared cluster you'll see them in `ovs-vsctl show` and `ovn-nbctl ls-list` as names ending in `.udn` or `.cudn`.

---

## 8. Try it yourself

You need cluster-admin on a lab cluster (`oc auth can-i '*' '*'` → `yes`). Everything below **reads**, except the test project.

```bash
oc new-project ovn-lab
oc create deployment web --image=registry.access.redhat.com/ubi9/httpd-24 --replicas=2
oc expose deployment web --port=8080
oc rollout status deploy/web
oc get pods -o wide                                    # note each pod's IP and NODE
```

**L1. The address plan on your cluster**

```bash
oc get network.config cluster -o jsonpath='{.spec.clusterNetwork}{"\n"}{.spec.serviceNetwork}{"\n"}{.status.clusterNetworkMTU}{"\n"}'
for n in $(oc get nodes -o name); do echo "$n $(oc get $n -o jsonpath='{.metadata.annotations.k8s\.ovn\.org/node-subnets}')"; done
```

Which `/23` belongs to which node? Do the pod IPs fit?

**L2. Inside a pod's network namespace** (the Lab 01 and Lab 05 technique)

```bash
POD=$(oc get pod -l app=web -o name | head -1); NODE=$(oc get $POD -o jsonpath='{.spec.nodeName}')
oc debug node/$NODE -- chroot /host bash -c '
  CID=$(crictl ps --label io.kubernetes.pod.namespace=ovn-lab -q | head -1)
  PID=$(crictl inspect --output go-template --template "{{.info.pid}}" $CID)
  nsenter -t $PID -n ip -br addr
  nsenter -t $PID -n ip route
  nsenter -t $PID -n ip link show eth0
  ip -o link | grep "^$(nsenter -t $PID -n ip -o link show eth0 | sed -E "s/.*@if([0-9]+).*/\1/"):"
  ip -br addr show ovn-k8s-mp0'
```

Look for `eth0@ifN`, the `/23`, the default route via `.1`, MTU 1400, and the node's end of the same cable (`master ovs-system`).

> ⚠️ `nsenter -t $PID -n cat /sys/class/net/eth0/mtu` **fails** with "No such file". `-n` switches only the **network** namespace; `/sys` belongs to the **mount** namespace, which is still the node's (and the node has no `eth0`). Ask through netlink instead: `ip link show eth0`.

**L3. Open vSwitch on the node**

```bash
oc debug node/$NODE -- chroot /host ovs-vsctl show | grep -i -B1 -A4 -E 'Bridge|genev|ovn-k8s-mp0'
```

Find `br-int`, `br-ex`, the pods' veth ports, `ovn-k8s-mp0`, and a Geneve port with `remote_ip` set to the **other** node's IP.

**L4. OVN's logical map**

```bash
OVNPOD=$(oc get pods -n openshift-ovn-kubernetes -l app=ovnkube-node --field-selector spec.nodeName=$NODE -o name | head -1)
oc get $OVNPOD -n openshift-ovn-kubernetes -o jsonpath='{range .spec.containers[*]}{.name}{"\n"}{end}'
oc exec -n openshift-ovn-kubernetes $OVNPOD -c nbdb -- ovn-nbctl show | head -60
```

Match it to section 4: the node switch, `ovn_cluster_router`, `GR_<node>`, the join and transit switches.

**L5. A Service with no kube-proxy**

```bash
CIP=$(oc get svc web -o jsonpath='{.spec.clusterIP}'); echo $CIP
oc exec -n openshift-ovn-kubernetes $OVNPOD -c nbdb -- ovn-nbctl lb-list | grep $CIP
oc get endpointslices -l kubernetes.io/service-name=web
oc debug node/$NODE -- chroot /host bash -c 'iptables-save | grep -c KUBE-SVC'
```

The ClusterIP appears as an **OVN load balancer** whose backends are the pod IPs from the EndpointSlice. The `KUBE-SVC` count should be **0** (`oc debug` then reports a non-zero exit code, only because `grep -c` exits with 1 when it counts nothing).

**L6. NetworkPolicy: break and fix**

```bash
oc run client --image=registry.access.redhat.com/ubi9/ubi --restart=Never -- sleep 3600
oc wait --for=condition=Ready pod/client
oc exec client -- curl -s -o /dev/null -w '%{http_code}\n' --max-time 5 http://web:8080      # expect 403 (httpd test page) = reachable

cat <<'EOF' | oc apply -f -
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata: {name: deny-all-ingress}
spec:
  podSelector: {}
  policyTypes: [Ingress]
EOF
oc exec client -- curl -s -o /dev/null -w '%{http_code}\n' --max-time 5 http://web:8080 || echo "blocked (timeout)"

cat <<'EOF' | oc apply -f -
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata: {name: allow-from-client}
spec:
  podSelector: {matchLabels: {app: web}}
  ingress:
  - from:
    - podSelector: {matchLabels: {run: client}}
EOF
oc exec client -- curl -s -o /dev/null -w '%{http_code}\n' --max-time 5 http://web:8080
oc exec -n openshift-ovn-kubernetes $OVNPOD -c nbdb -- ovn-nbctl --format=csv --columns=action,direction,match,external_ids list acl | grep -i ovn-lab | head -10
```

A denied connection is a **timeout** (curl exit code 28), not "connection refused": OVN silently drops the packet at the pod's port. The ACLs show your policies, translated: a `drop` towards the namespace's selected pods (`defaultDeny`), an `allow` for ARP so pods can still find their gateway, and an `allow-related` from the client's address set to the `web` pods. Each ACL names the policy it came from in `k8s.ovn.org/name`. Run this on the node where a selected pod lives: each node's database holds only its own pods' rules.

**L7. Leaving the cluster**

```bash
oc debug node/$NODE -- chroot /host ip -br addr show br-ex
oc exec client -- curl -s --max-time 5 https://ifconfig.me || echo "no internet from this lab"
```

If the lab has internet access, the address you see is never the pod's. OVN changes it to the node's IP, and many data-centre networks then change it again to a public address (double NAT). `br-ex` may also carry a `/32` virtual IP (on on-premises clusters, the API or ingress address kept alive by keepalived).

**Clean up**

```bash
oc delete project ovn-lab
```

### My lab results (OpenShift 4.19, 2-node lab cluster)

| # | Result | The detail worth noticing |
| --- | --- | --- |
| L1 | Pod network `10.128.0.0/14`, Service network `172.30.0.0/16`, MTU **1400**. Node 1 got `10.128.0.0/23`, node 2 `10.129.0.0/23`; each `web` pod's IP sat inside its own node's block | The two pods landed on **different nodes**, so pod-to-pod traffic between them crosses the Geneve tunnel |
| L2 | Pod: `eth0@if1064`, `10.129.0.134/23`, default via `10.129.0.1`, routes for the whole pod network, the Service network, `100.64.0.0/16` and `169.254.0.5`, all via `.1`. Node: interface `1064 … @if2 … master ovs-system`; `ovn-k8s-mp0` = `10.129.0.2/23` | Reading the MTU from `/sys` inside `nsenter -n` failed (mount namespace still the node's); `ip link` showed **mtu 1400**. The pod's MAC `0a:58:0a:81:00:86` is its IP in hex |
| L3 | `br-ex` with the real NIC (`ens18`) and patch ports to `br-int`; `br-int` with `fail_mode: secure`, one port per pod, `ovn-k8s-mp0`, and a **Geneve** port with `local_ip` = this node and `remote_ip` = the other node | Extra patch ports for **User-Defined Networks** other users had created on the shared cluster |
| L4 | `ovnkube-node` with exactly the 8 containers in section 2. Switches: the node switch, `join`, `transit_switch`, `ext_<node>`; routers: `ovn_cluster_router`, `GR_<node>` | **No switch for the other node** in this node's database: interconnect mode, proven. Each UDN had its own switch, gateway router and external switch |
| L5 | ClusterIP `172.30.6.115:8080` as an OVN load balancer with both pod IPs (one per node), matching the EndpointSlice | `KUBE-SVC` rules on the node: **0** |
| L6 | `403` → deny-all → **timeout (curl exit 28)** → allow-from-client → `403` | ACLs: `defaultDeny` drop, ARP still allowed, `allow-related` from the client's address set; empty egress `defaultDeny` groups because no policy selects egress |
| L7 | `br-ex`: node IP `/24`, masquerade `169.254.0.2/17`, and a `/32` virtual IP | The internet saw **neither** the pod's nor the node's address but the lab network's public address: OVN's SNAT, then the data centre's own NAT |

---

## 9. Troubleshooting OVN-Kubernetes

Work from the pod outwards: **pod → node → OVN map → between nodes → outside.**

| Symptom | Likely cause | First checks |
| --- | --- | --- |
| Pod stuck in `ContainerCreating`, events mention the network | OVN couldn't wire the pod (ovnkube-node unhealthy on that node) | `oc describe pod`; `oc get pods -n openshift-ovn-kubernetes -o wide`; `oc logs <ovnkube-node> -c ovnkube-controller` |
| Pod → Service fails, pod → pod IP works | No Ready endpoints, or wrong `targetPort` | `oc get endpointslices -l kubernetes.io/service-name=<svc>`; check readiness and labels |
| Same node works, other node doesn't | Geneve between nodes blocked (UDP 6081), or a node's OVN is unhealthy | `ovs-vsctl show` (tunnel port present?); firewall between nodes; `oc get co network` |
| Small requests work, large ones hang | **MTU** mismatch on the path | `clusterNetworkMTU`; the real MTU of the network between nodes |
| Timeout (not "refused") after adding a policy | A NetworkPolicy is dropping it | `oc get networkpolicy -A`; which policies select the target pod |
| Names don't resolve after an egress policy | DNS (port 53) not allowed | Add an egress rule to `openshift-dns` |
| Pods can't reach outside | No route, EgressFirewall, or the node itself can't get out | `oc get egressfirewall -A`; test from the node with `oc debug node` |
| Route returns 503 | Router found no endpoints | Endpoints and readiness ([CE-004 E1–E6](CE-004-openshift-controllers-from-scratch.md)) |
| `network` ClusterOperator `Degraded` | The Cluster Network Operator can't reconcile | `oc describe co network`; pods in `openshift-network-operator` and `openshift-ovn-kubernetes` |

Useful at any time: `oc adm must-gather -- /usr/bin/gather_network_logs` collects OVN databases and logs for support.

---

## 10. Architect and SME view

- **The network is a controller pipeline.** Kubernetes objects → `ovnkube-controller` → `nbdb` → `northd` → `sbdb` → `ovn-controller` → Open vSwitch flows. When something is wrong, find **which stage** didn't produce what the stage before asked for.
- **Plan the address ranges before install.** Pod, Service, machine, join (`100.64.0.0/16`) and transit (`100.88.0.0/16`) ranges must not overlap each other or any network your pods need to reach (VPNs, partner networks). Changing them later is very hard.
- **Interconnect mode localises failure.** Each node owns its own databases, so one node's OVN trouble stays on that node, and the control plane no longer holds one giant database for the whole cluster.
- **MTU is a design decision.** Jumbo frames (9000) on the node network give pods more room; a 1500 network gives pods 1400. Every hop on the path, including VPNs and cloud links, must agree.
- **Default-deny is a project decision.** Many platforms ship each new project with a default-deny NetworkPolicy plus allowances for its own namespace, the router and monitoring. AdminNetworkPolicy adds guard-rails teams can't remove.
- **Egress needs ownership.** EgressIP makes outbound traffic predictable for external firewalls; EgressFirewall limits what a compromised pod can reach. Both should be part of onboarding a new tenant.
- **Services scale with OVN, not iptables.** There's no per-node iptables rule explosion with thousands of Services, but very large clusters still need attention to OVN database size and flow counts.

### Interview questions you should be able to answer

1. **How does a pod on node A reach a pod on node B in OpenShift?** Through `br-int`, the node's logical switch and cluster router, the transit switch, and a Geneve tunnel (UDP 6081) between the node IPs.
2. **Where is kube-proxy?** There isn't one. OVN-Kubernetes implements Services as OVN load balancers inside Open vSwitch; there are no `KUBE-SVC` iptables rules.
3. **Why is the pod MTU 1400 on a 1500 network?** Geneve adds 100 bytes of header to every packet.
4. **What happens when you add a NetworkPolicy that selects a pod for ingress?** Everything not explicitly allowed is dropped at that pod's port; denied connections time out.
5. **What IP does the outside world see from a pod?** The node's IP (SNAT in the gateway router), unless an EgressIP is configured.
6. **Small HTTP requests work, large uploads hang. Where do you look?** MTU along the path.
7. **What does each container in `ovnkube-node` do?** `ovnkube-controller` writes the logical map, `nbdb`/`northd`/`sbdb` hold and translate it, `ovn-controller` programs Open vSwitch; the rest are ACL logging and metrics proxies.

---

## Glossary

| Term | Meaning |
| --- | --- |
| **OVN** | **Open Virtual Network**: builds virtual switches, routers and load balancers on top of Open vSwitch |
| **OVS** | **Open vSwitch**: a software switch on every node that actually moves packets |
| **br-int / br-ex** | The integration bridge (pods plug in here) / the external bridge (holds the node's real network card) |
| **Geneve** | **Generic Network Virtualization Encapsulation**: the tunnel format between nodes (UDP 6081); adds 100 bytes |
| **nbdb / sbdb** | OVN's northbound (logical map) and southbound (flows) databases |
| **northd** | Translates the logical map into flows |
| **ovn-controller** | Installs the flows into Open vSwitch on its node |
| **Interconnect mode** | Each node runs its own OVN databases; nodes are joined by a transit switch |
| **Transit switch / join switch** | Internal links between nodes / between a node's routers |
| **Gateway router (`GR_<node>`)** | The node's exit: SNAT for traffic leaving the cluster |
| **ovn-k8s-mp0** | The management port connecting the node itself to the pod network |
| **ACL / port group** | OVN's access rule / a group of pod ports a rule applies to |
| **EgressIP / EgressFirewall** | A fixed outbound IP / an outbound allow-and-deny list |
| **Multus** | Gives pods extra network interfaces besides `eth0` |

## Hands-on evidence in this repo

- [Container internals Lab 04](https://github.com/NookireddiDileep/kubernetes-labs/blob/main/06-container-internals/labs/lab-04-container-networking/README.md) (kubernetes-labs): network namespaces, veth, a bridge and NAT built by hand
- [CE-004 — controllers](CE-004-openshift-controllers-from-scratch.md): the controller pattern OVN-Kubernetes follows; the `AddedInterface … from ovn-kubernetes` event
- [Story-01 — declarative deploy](../jira-stories/story-01-declarative-deploy/): a Route returning 503 because its Service had no Ready endpoints
- [OpenShift architecture](../reference/openshift-architecture.md#-ovn-kubernetes): the short reference
