# CE-008 — Operators from scratch

> **In one sentence:** an operator is **a new kind of object plus a controller that knows how to run the thing that object describes**, so the cluster can install, configure, upgrade and heal a piece of software the way an experienced human operator would, all day, every day.

**Who this is for:** beginners (sections 1–2), engineers (sections 3–8) and anyone preparing for senior or architect roles (sections 9–12).

**Builds on:**
- [CE-003 – objects](CE-003-openshift-objects-from-scratch.md): what an object, its spec and its status are
- [CE-004 – controllers](CE-004-openshift-controllers-from-scratch.md): the watch → compare → act loop, ownership and garbage collection. This article does not repeat them; an operator *is* a controller, so read CE-004 first if those words are new

This article goes from there to the three questions every OpenShift engineer meets: **how does the cluster learn a new kind of object, how does OpenShift install and upgrade operators (OLM), and what do you do when one is stuck.**

### The names, in full

| Short name | Full form | Plain meaning |
| --- | --- | --- |
| **CRD** | **CustomResourceDefinition** | Teaches the API server a new object type |
| **CR** | **Custom Resource** | One object of that new type (for example one `PostgresCluster`) |
| **OLM** | **Operator Lifecycle Manager** | OpenShift's installer and updater for add-on operators |
| **CSV** | **ClusterServiceVersion** | One version of an operator: its Deployment, permissions and the CRDs it owns |
| **CVO** | **Cluster Version Operator** | Keeps the platform's own operators at the cluster's version |
| **SDK** | **Software Development Kit** | Here: the Operator SDK, a toolkit for building operators in Go, Ansible or Helm |
| **RBAC** | **Role-Based Access Control** | Who may do what; operators get their own ServiceAccount and roles |

---

## 1. The idea in plain words

Picture a database team. A human **operator** (a DBA) knows how to install PostgreSQL, set up replicas, take nightly backups, fail over when the primary dies and upgrade without losing data. That knowledge lives in their head and in runbooks.

An **operator** in Kubernetes puts that knowledge into software:

1. **A new form** the cluster understands: "PostgreSQL cluster, 3 members, nightly backup at 02:00". That's the **CRD** and you fill it in as a **CR**.
2. **A tireless DBA** that reads every such form and keeps the real database matching it: creates the pods and storage, takes the backups, fails over, upgrades. That's the **controller**.

You stop running commands. You **write down what you want**, and the operator does the work, again and again, forever.

```mermaid
flowchart LR
    U["You: oc apply<br/>PostgresCluster replicas=3"] --> API["API server<br/>(stores the CR in etcd)"]
    API -- "watch" --> OP["Operator controller<br/>(the tireless DBA)"]
    OP -- "creates / fixes" --> R["StatefulSet, Services,<br/>Secrets, PVCs, backup Jobs"]
    R -- "status" --> OP
    OP -- "writes .status" --> API
```

### Coming from RHEL?

| On RHEL you'd use | With an operator |
| --- | --- |
| An install guide + `dnf install` + config files | A CR you `oc apply`; the operator installs and configures |
| A runbook for failover, run by a person at 3 AM | Failover logic inside the controller, run automatically |
| cron + backup scripts | A backup field in the CR; the operator creates the Jobs |
| `systemctl status`, `journalctl` | The CR's `.status.conditions` and the operator pod's logs |
| `dnf update` for the software itself | OLM moves the operator to a new version; the operator upgrades its software |

---

## 2. Two kinds of operators on every OpenShift cluster

| | **Platform (cluster) operators** | **Add-on (OLM) operators** |
| --- | --- | --- |
| What they run | OpenShift itself: ingress, DNS, networking, monitoring, authentication, node config… | Extra software: GitOps, logging, cert-manager, ODF, databases… |
| Who installs and upgrades them | The **CVO**, from the release you chose (`oc adm upgrade`) | **OLM**, from catalogs (OperatorHub) |
| How you see them | `oc get clusteroperators` (`oc get co`) | `oc get csv -A`, `oc get subscriptions -A` |
| Health signal | `Available / Progressing / Degraded / Upgradeable` on the ClusterOperator | CSV `phase` (`Succeeded`, `Failed`…) and the operator's own CR status |
| Can you remove them? | No: they *are* the platform | Yes |

CE-004 covers the CVO and the platform operators. The rest of this article is about **how an operator works inside** (sections 3–4) and **how OLM installs and upgrades add-on operators** (sections 5–8).

---

## 3. Inside an operator: the four parts

```mermaid
flowchart TB
    subgraph API["API server"]
      CRD["CRD<br/>websites.lab.example.com"]
      CR["CR: Website 'shop'<br/>spec: message, replicas"]
    end
    subgraph NS["Operator namespace"]
      SA["ServiceAccount + RBAC<br/>(may read Websites, manage Deployments)"]
      DEP["Deployment: operator pod<br/>(the controller)"]
    end
    CRD --> CR
    DEP -- "uses" --> SA
    DEP -- "watch Websites" --> CR
    DEP -- "create + own" --> CHILD["Deployment 'shop', ConfigMap 'shop-page'<br/>(ownerReferences → Website 'shop')"]
    DEP -- "update .status" --> CR
```

1. **CRD:** the new type. It names the group, version and kind, and carries an **OpenAPI schema** that validates every CR (required fields, types, min and max, defaults).
2. **Controller:** usually one Deployment. It **watches** the CRs and the objects it creates, and **reconciles** (CE-004, section 4).
3. **RBAC:** a ServiceAccount with exactly the rights the controller needs: read its CRs, write their status, manage the child objects.
4. **Optional extras:** admission **webhooks** (validate or default CRs beyond the schema), **conversion webhooks** (between CRD versions), metrics, and the operator's own configuration CR.

### What happens when you create a CRD, minute by minute

1. `oc apply -f crd.yaml` sends the CRD to the API server; it's stored in etcd like any object.
2. The **apiextensions** part of the API server checks the schema is "structural" and sets the CRD's `Established` condition.
3. From that moment the API server **serves a new URL**: `/apis/lab.example.com/v1/namespaces/<ns>/websites`.
4. `oc api-resources` and `oc explain website` now show it, because discovery and the OpenAPI document are updated.
5. RBAC can now name the resource (`websites`) like any built-in one.
6. A CR you create is **just data**: stored and validated, nothing more. Nothing runs until a controller watches it. (Lab experiment O3 proves this.)

### How the controller reconciles a CR

Same loop as every controller, with the operator's own knowledge in the middle:

```mermaid
sequenceDiagram
    participant API as API server
    participant C as Operator controller
    participant K as Cluster objects
    API->>C: event: Website 'shop' added/changed
    C->>API: read Website 'shop' (desired state)
    C->>K: read Deployment 'shop', ConfigMap 'shop-page' (actual state)
    C->>C: compare (operator knowledge: what 'shop' should look like)
    C->>K: create / patch children with ownerReferences
    C->>API: write .status (observedGeneration, conditions, ready)
    Note over C: requeue later, or wait for the next event
```

The **operator knowledge** is the part a generic tool can't give you: *"to scale PostgreSQL from 1 to 3, first take a base backup, then add replicas one by one, then reconfigure the primary"*. A Helm chart can create the objects once; an operator keeps **acting on them over time**.

---

## 4. Operator capability levels

The Operator Framework rates operators on five levels. It's the quickest way to judge one in OperatorHub:

| Level | Name | It can… |
| --- | --- | --- |
| 1 | **Basic install** | Install the software from a CR |
| 2 | **Seamless upgrades** | Upgrade itself and the software it manages |
| 3 | **Full lifecycle** | Backup, restore, failover, scaling |
| 4 | **Deep insights** | Metrics, alerts, log processing |
| 5 | **Auto pilot** | Tune and heal itself: auto-scale, auto-repair, auto-tune |

A level-1 operator is little more than a Helm chart behind an API. Production databases usually need level 3 or higher.

### A real example: the NVIDIA GPU Operator

Most operators manage pods. The **NVIDIA GPU Operator** manages **software on the nodes themselves**: the kernel driver, the container runtime hook and the device plugin. That's work a Linux admin would normally do by hand on every GPU server.

**What a GPU node needs, by hand vs with the operator**

| Without the operator (on every GPU server) | With the operator |
| --- | --- |
| Install the NVIDIA kernel driver matching the exact kernel | **Driver container** (a DaemonSet), built for the node's RHCOS kernel |
| Configure the container runtime to expose GPUs | **Container toolkit** DaemonSet |
| Tell Kubernetes how many GPUs the node has | **Device plugin** DaemonSet: the node now advertises `nvidia.com/gpu: N` |
| Install monitoring | **DCGM** and **DCGM exporter**: GPU metrics into Prometheus |
| Split big GPUs into slices | **MIG manager**: applies Multi-Instance GPU layouts |
| Check it all works | **Validator** pods run test workloads |

**How it's installed on OpenShift**

1. **Node Feature Discovery (NFD) operator** first (from `redhat-operators`). NFD labels each node with its hardware; GPU nodes get `feature.node.kubernetes.io/pci-10de.present=true` (`10de` is NVIDIA's PCI vendor ID).
2. **NVIDIA GPU Operator** from the `certified-operators` catalog, through OLM, usually in the `nvidia-gpu-operator` namespace.
3. Create **one CR: `ClusterPolicy`**. The operator reads it and deploys every DaemonSet above, only on nodes NFD labelled as having NVIDIA GPUs.

```mermaid
flowchart LR
    NFD["NFD operator<br/>labels GPU nodes<br/>pci-10de.present=true"] --> N["GPU worker node"]
    CP["ClusterPolicy CR<br/>(one per cluster)"] --> GO["GPU Operator controller"]
    GO -- "DaemonSets on labelled nodes" --> N
    N --> D["driver → toolkit → device plugin<br/>→ DCGM exporter → validator"]
    D -- "node advertises nvidia.com/gpu" --> S["Scheduler places pods<br/>that request nvidia.com/gpu"]
```

**Why it's a good example of a high-level operator:** it doesn't just install; it **upgrades drivers node by node** (draining GPU workloads first), **validates** each layer, and **exposes metrics**. That's the upper end of the capability levels above.

**Quick checks when GPU pods won't schedule**

| Symptom | Check |
| --- | --- |
| Pod `Pending`: `Insufficient nvidia.com/gpu` | `oc describe node <gpu-node>` → does `Allocatable` list `nvidia.com/gpu`? If not, the device plugin isn't running |
| No GPU DaemonSets on a GPU node | `oc get node <node> --show-labels \| grep pci-10de`: no label means NFD isn't running or didn't detect the card |
| Driver pod `CrashLoopBackOff` | `oc logs` on the driver pod: often a kernel/driver mismatch after a cluster upgrade, or no access to the build packages |
| `ClusterPolicy` not `ready` | `oc get clusterpolicy -o jsonpath='{.items[0].status.state}'`, then the pods in `nvidia-gpu-operator` |

GPU scheduling itself (MIG, time-slicing, sharing GPUs between pods) is its own topic, beyond this article.

---

## 5. OLM: how OpenShift installs add-on operators

OLM (v0, the classic model behind OperatorHub) is itself a set of operators in `openshift-operator-lifecycle-manager`:

| Part | Job |
| --- | --- |
| **catalog-operator** | Reads catalogs, resolves Subscriptions, creates InstallPlans |
| **olm-operator** | Takes a CSV and makes it real: Deployment, RBAC, CRD ownership; reports the CSV phase |
| **packageserver** | Serves the `PackageManifest` API that OperatorHub and `oc get packagemanifests` read |
| **marketplace-operator** | Manages the default catalogs in `openshift-marketplace` |

### The OLM objects

| Object | Where | What it says |
| --- | --- | --- |
| **CatalogSource** | `openshift-marketplace` | "Here is a catalog image of operators" (`redhat-operators`, `certified-operators`, `community-operators`, `redhat-marketplace`) |
| **PackageManifest** | read-only, from packageserver | One operator in a catalog: its **channels** (`stable`, `fast`, …) and current version per channel |
| **OperatorGroup** | the operator's namespace | "Which namespaces should operators here watch?" Exactly **one** per namespace |
| **Subscription** | the operator's namespace | "Keep me on package X, channel Y, from catalog Z; approval Automatic or Manual" |
| **InstallPlan** | the operator's namespace | "To do that, I'll create these objects" (CRDs, ServiceAccounts, roles, CSV). Needs approval if Manual |
| **ClusterServiceVersion (CSV)** | the operator's namespace (+ copies) | One installed version of the operator: Deployment spec, permissions, owned CRDs, install modes |

### Install modes and the OperatorGroup

| Install mode | The operator watches… | Typical OperatorGroup |
| --- | --- | --- |
| **AllNamespaces** | every namespace | the built-in `global-operators` group in `openshift-operators` (empty target list = all) |
| **OwnNamespace** | only its own namespace | a group targeting its own namespace |
| **SingleNamespace** | one other namespace | a group targeting that namespace |
| **MultiNamespace** | a list of namespaces | a group listing them |

The CSV declares which modes it supports; the OperatorGroup must match one of them or the install fails. For AllNamespaces operators, OLM **copies** the CSV into every namespace (`status.reason: Copied`) so that users see it in their project. Copies aren't separate installs.

### Install, minute by minute

```mermaid
sequenceDiagram
    participant You
    participant API as API server
    participant CAT as catalog-operator
    participant OLM as olm-operator
    You->>API: create OperatorGroup + Subscription (channel, source, approval)
    API->>CAT: Subscription added
    CAT->>CAT: resolve: package + channel in the CatalogSource → head CSV + dependencies
    CAT->>API: create InstallPlan (list of objects), Subscription state=UpgradePending
    alt installPlanApproval: Manual
      You->>API: approve InstallPlan (spec.approved=true)
    end
    CAT->>API: apply CRDs, ServiceAccounts, Roles/ClusterRoles, CSV
    API->>OLM: CSV added
    OLM->>OLM: check requirements (CRDs present, OperatorGroup matches install mode)
    OLM->>API: create operator Deployment; CSV phase Pending → InstallReady → Installing
    OLM->>API: Deployment ready → CSV phase Succeeded; Subscription state=AtLatestKnown
```

What you see at each step:

| Step | Command | You'll see |
| --- | --- | --- |
| Resolved | `oc get sub -n <ns>` | `STATE UpgradePending`, `INSTALLPLAN install-xxxxx` |
| Waiting for you | `oc get ip -n <ns>` | `APPROVED false` (Manual only) |
| Installing | `oc get csv -n <ns> -w` | `PHASE Pending → InstallReady → Installing` |
| Done | same | `PHASE Succeeded`; `oc get crd \| grep <group>` shows the new types |

---

## 6. Upgrades: channels and the upgrade graph

- A **channel** is a stream of versions (`stable`, `fast`, `stable-1.12`…). Your Subscription follows one channel.
- Each CSV in the catalog says which version it **`replaces`**, may **`skips`** some, or covers a range with the **`olm.skipRange`** annotation. Together they form the **upgrade graph**.
- When the catalog gets a newer CSV in your channel, the catalog-operator creates a new **InstallPlan**. Automatic approval applies it at once; **Manual** waits for you.
- During the upgrade the old CSV goes to `Replacing`, the new one to `Succeeded`, then the old one is deleted.
- **Changing channel** (for example `stable-1.11` → `stable-1.12`) is how you move to a new minor stream; OLM still walks the graph.

**Production habits:**
- Use **Manual** approval for important operators so upgrades happen in your change window.
- One namespace, one approval policy: when several Subscriptions share a namespace, a single **Manual** one can make updates for all of them wait for approval. Put critical operators in their own namespace.
- Before a cluster upgrade, check each operator supports the target OpenShift version.

---

## 7. OLM v1, in short

OpenShift 4.18 and later also ship **OLM v1** (the `olm` cluster operator). It replaces Subscription, InstallPlan and OperatorGroup with two cluster-scoped objects:

| OLM v1 object | Plays the role of |
| --- | --- |
| **ClusterCatalog** | CatalogSource |
| **ClusterExtension** | Subscription + InstallPlan, with an explicit ServiceAccount you provide for the install |

It's simpler (no OperatorGroups, version ranges instead of channels only) but at first supports only a subset of operators. OperatorHub in the console still uses OLM v0, so v0 is what you'll meet on most clusters and in exams for now. Check the docs for your exact version before using v1.

---

## 8. How operators are built

| Approach | You write | Good for |
| --- | --- | --- |
| **Operator SDK, Go** | Reconcile code in Go (controller-runtime) | Full lifecycle, level 3–5 operators |
| **Operator SDK, Ansible** | Ansible roles run on every reconcile | Ops teams who know Ansible; level 1–3 |
| **Operator SDK, Helm** | An existing Helm chart | Quick level-1 operators |
| **Plain script** (this article's lab) | A loop calling `oc` | Learning only: shows the mechanism with nothing hidden |

Whatever the tool, the result has the same four parts as section 3, and is packaged as a **bundle** (CSV + CRDs + metadata) inside a **catalog** for OLM to install.

---

## 9. Try it yourself

Needs cluster-admin (creating CRDs is cluster-wide). Part A builds an operator by hand; part B installs a real one with OLM.

### Part A — a mini operator in Bash

**O1. Teach the cluster a new kind: `Website`**

```bash
oc new-project ce008
cat <<'EOF' | oc apply -f -
apiVersion: apiextensions.k8s.io/v1
kind: CustomResourceDefinition
metadata:
  name: websites.lab.example.com
spec:
  group: lab.example.com
  scope: Namespaced
  names: {plural: websites, singular: website, kind: Website, shortNames: [web]}
  versions:
  - name: v1
    served: true
    storage: true
    subresources: {status: {}}
    additionalPrinterColumns:
    - {name: Replicas, type: integer, jsonPath: .spec.replicas}
    - {name: Ready, type: string, jsonPath: .status.ready}
    schema:
      openAPIV3Schema:
        type: object
        properties:
          spec:
            type: object
            required: [message]
            properties:
              message: {type: string}
              replicas: {type: integer, minimum: 1, maximum: 5, default: 1}
          status:
            type: object
            properties:
              ready: {type: string}
              observedGeneration: {type: integer}
EOF
oc get crd websites.lab.example.com -o jsonpath='{.status.conditions[?(@.type=="Established")].status}{"\n"}'
oc api-resources --api-group=lab.example.com
oc explain website.spec
```

Where did `oc explain` get the field descriptions from?

**O2. Let the schema say no**

```bash
cat <<'EOF' | oc apply -f -
apiVersion: lab.example.com/v1
kind: Website
metadata: {name: too-big}
spec: {message: "hi", replicas: 9}
EOF
```

Which part of the cluster rejected it, and when?

**O3. A CR with no controller is just data**

```bash
cat <<'EOF' | oc apply -f -
apiVersion: lab.example.com/v1
kind: Website
metadata: {name: shop}
spec: {message: "Hello from my first operator"}
EOF
oc get web
oc get website shop -o jsonpath='{.spec.replicas}{"\n"}'
oc get deploy,cm
```

Where did `replicas: 1` come from? Why is there no Deployment?

**O4. Start the controller**

Save as `mini-operator.sh` and run it in a second terminal: `NS=ce008 bash mini-operator.sh`.

```bash
#!/usr/bin/env bash
# mini-operator.sh — reconcile every Website in $NS every 10 seconds (learning only)
NS=${NS:-ce008}
while true; do
  for name in $(oc get websites -n "$NS" -o jsonpath='{.items[*].metadata.name}'); do
    msg=$(oc get website "$name" -n "$NS" -o jsonpath='{.spec.message}')
    reps=$(oc get website "$name" -n "$NS" -o jsonpath='{.spec.replicas}')
    gen=$(oc get website "$name" -n "$NS" -o jsonpath='{.metadata.generation}')
    uid=$(oc get website "$name" -n "$NS" -o jsonpath='{.metadata.uid}')
    owner="[{apiVersion: lab.example.com/v1, kind: Website, name: $name, uid: $uid, controller: true, blockOwnerDeletion: true}]"
    # desired state: a page (ConfigMap) and a web server (Deployment) that serves it
    oc apply -n "$NS" -f - >/dev/null <<EOF
apiVersion: v1
kind: ConfigMap
metadata: {name: $name-page, ownerReferences: $owner}
data:
  index.html: |
    <h1>$msg</h1>
---
apiVersion: apps/v1
kind: Deployment
metadata: {name: $name, ownerReferences: $owner}
spec:
  replicas: $reps
  selector: {matchLabels: {app: $name}}
  template:
    metadata:
      labels: {app: $name}
      annotations: {lab.example.com/generation: "$gen"}
    spec:
      containers:
      - name: web
        image: registry.access.redhat.com/ubi9/httpd-24
        ports: [{containerPort: 8080}]
        volumeMounts: [{name: page, mountPath: /var/www/html}]
      volumes: [{name: page, configMap: {name: $name-page}}]
EOF
    ready=$(oc get deploy "$name" -n "$NS" -o jsonpath='{.status.readyReplicas}')
    oc patch website "$name" -n "$NS" --subresource=status --type=merge \
      -p "{\"status\":{\"ready\":\"${ready:-0}/$reps\",\"observedGeneration\":$gen}}" >/dev/null
    echo "$(date +%T) reconciled $name: replicas=$reps ready=${ready:-0}"
  done
  sleep 10
done
```

```bash
oc get web -w            # watch READY go 0/1 → 1/1
oc get deploy,cm,pods
oc get deploy shop -o jsonpath='{.metadata.ownerReferences}{"\n"}'
oc exec deploy/shop -- curl -s localhost:8080
```

**O5. Drift: the controller puts it back**

```bash
oc scale deploy shop --replicas=3      # change a child by hand
sleep 15; oc get deploy shop           # back to the CR's value?
oc delete deploy shop
sleep 15; oc get deploy shop           # recreated?
```

**O6. Change the desired state**

```bash
oc patch website shop --type=merge -p '{"spec":{"message":"Version 2","replicas":2}}'
sleep 20
oc get web
oc get website shop -o jsonpath='{.metadata.generation} {.status.observedGeneration}{"\n"}'
oc exec deploy/shop -- curl -s localhost:8080
```

Why do `generation` and `observedGeneration` matter when you troubleshoot an operator?

**O7. Delete the CR: who cleans up?**

```bash
oc delete website shop
sleep 5; oc get deploy,cm
```

The controller didn't delete anything. What did?

**O8. Stop the controller (Ctrl+C), then break something**

```bash
oc apply -f - <<'EOF'
apiVersion: lab.example.com/v1
kind: Website
metadata: {name: blog}
spec: {message: "No one is watching"}
EOF
sleep 15; oc get web blog; oc get deploy
```

Start the controller again. What happens within 10 seconds, and what does that tell you about where the "magic" lives?

### Part B — install a real operator with OLM

Pick a small operator from the catalog (ask before installing on a shared cluster).

**O9. Explore the catalog**

```bash
oc get catalogsources -n openshift-marketplace
oc get packagemanifests -n openshift-marketplace | head -20
PKG=<package-you-picked>
oc get packagemanifest $PKG -n openshift-marketplace \
  -o jsonpath='{.status.catalogSource}{"  default channel: "}{.status.defaultChannel}{"\n"}{range .status.channels[*]}{.name}{"  "}{.currentCSV}{"\n"}{end}'
oc get packagemanifest $PKG -n openshift-marketplace \
  -o jsonpath='{.status.channels[0].currentCSVDesc.installModes}{"\n"}'
```

Which install modes does it support?

**O10. Install with Manual approval, and watch every step**

```bash
oc new-project ce008-op
cat <<EOF | oc apply -f -
apiVersion: operators.coreos.com/v1
kind: OperatorGroup
metadata: {name: ce008-og, namespace: ce008-op}
spec: {targetNamespaces: [ce008-op]}      # OwnNamespace; omit spec for AllNamespaces
---
apiVersion: operators.coreos.com/v1alpha1
kind: Subscription
metadata: {name: $PKG, namespace: ce008-op}
spec:
  name: $PKG
  channel: <channel>
  source: <catalogSource>
  sourceNamespace: openshift-marketplace
  installPlanApproval: Manual
EOF
oc get sub,ip,csv -n ce008-op
IP=$(oc get sub $PKG -n ce008-op -o jsonpath='{.status.installPlanRef.name}')
oc get ip $IP -n ce008-op -o jsonpath='{range .status.plan[*]}{.resource.kind}{"  "}{.resource.name}{"\n"}{end}'
oc patch ip $IP -n ce008-op --type merge -p '{"spec":{"approved":true}}'
oc get csv -n ce008-op -w
```

Read the InstallPlan's list before approving: which objects will it create, and which are cluster-scoped?

**O11. Find every piece of the installed operator**

```bash
CSV=$(oc get sub $PKG -n ce008-op -o jsonpath='{.status.installedCSV}')
oc get csv $CSV -n ce008-op -o jsonpath='{.spec.customresourcedefinitions.owned[*].name}{"\n"}'
oc get deploy,sa -n ce008-op
oc get sub $PKG -n ce008-op -o jsonpath='{.status.state}{"\n"}'
```

**O12. Uninstall in the right order**

```bash
# 1. delete the operator's CRs (instances) first, while the operator can still clean up
# 2. then the Subscription and the CSV
oc delete sub $PKG -n ce008-op
oc delete csv $CSV -n ce008-op
oc get crd | grep <operator-group>        # what's still left behind?
oc delete project ce008-op
```

### My lab results (OpenShift 4.19, 2-node lab cluster)

| # | Result | The detail worth noticing |
| --- | --- | --- |
| O1 | *to fill after running* | |
| O2 | *to fill after running* | |
| O3 | *to fill after running* | |
| O4 | *to fill after running* | |
| O5 | *to fill after running* | |
| O6 | *to fill after running* | |
| O7 | *to fill after running* | |
| O8 | *to fill after running* | |
| O9 | *to fill after running* | |
| O10 | *to fill after running* | |
| O11 | *to fill after running* | |
| O12 | *to fill after running* | |

**Clean up**

```bash
oc delete project ce008
oc delete crd websites.lab.example.com
```

---

## 10. Break and fix

| Symptom | Likely cause | Check, then fix |
| --- | --- | --- |
| Subscription has no InstallPlan; status says constraints not satisfiable | Package or channel not in that catalog, or a dependency can't be found | `oc get sub -o yaml` conditions; `oc get packagemanifest <pkg>` channels; fix `channel`/`source` |
| CatalogSource not `READY`; OperatorHub empty | Catalog pod can't pull its image (disconnected cluster, proxy, pull secret) | `oc get catalogsource -n openshift-marketplace -o yaml` → `connectionState`; catalog pod events |
| InstallPlan `APPROVED false`, nothing happens | `installPlanApproval: Manual` | Read the plan, then approve |
| CSV `Failed`, reason `UnsupportedOperatorGroup` | OperatorGroup targets don't match the CSV's install modes | Change the OperatorGroup (or install in `openshift-operators` for AllNamespaces) |
| CSV `Failed`, reason `TooManyOperatorGroups` | More than one OperatorGroup in the namespace | Keep exactly one |
| CSV `Pending`, requirements not met | Missing CRD, permission or ServiceAccount; a dependency operator not installed | `oc describe csv` → `requirementStatus` |
| CSV `Installing` forever | Operator pod can't start: image pull, SCC, resource limits | `oc get deploy,pods -n <ns>`; pod events and logs |
| Operator `Succeeded` but your CR does nothing | Operator watches other namespaces (install mode), or reconcile errors | CR `.status.conditions`; operator logs; OperatorGroup targets |
| `observedGeneration` behind `generation` | Controller hasn't processed your last change (busy, crashed, stuck) | Operator pod logs and restarts |
| Deleting a CR hangs in `Terminating` | A finalizer waits for an operator that was already removed | Reinstall the operator to finish cleanup; remove the finalizer only as a last resort, knowing what it guarded |
| Operator removed, CRDs and data still there | OLM doesn't delete CRDs on uninstall (to protect data) | Delete CRs, then CRDs, on purpose |
| Upgrade never arrives | Manual approval pending, wrong channel, or shared-namespace approval blocking | `oc get ip -n <ns>`; Subscription `currentCSV` vs `installedCSV` |

---

## 11. Architect and SME view

- **Operator or Helm?** Helm installs objects once; an operator keeps operating them. Use an operator when the software needs day-2 actions (failover, backup, ordered upgrades); Helm or Kustomize when it's stateless configuration.
- **Check the capability level and support status** before production use: Red Hat, certified, or community. A community level-1 operator puts the lifecycle back on you.
- **AllNamespaces operators are cluster-wide trust.** Their ServiceAccount usually gets broad ClusterRoles. Read the CSV's `permissions` and `clusterPermissions` like you'd read sudo rules.
- **Manual approval + change windows** for anything stateful or platform-critical; keep those operators in their own namespaces.
- **Declare operators in Git.** OperatorGroup and Subscription are plain YAML: manage them with GitOps (or ACM policies across a fleet) so every cluster has the same operators on the same channels.
- **Disconnected clusters:** mirror only the operators and channels you use (`oc-mirror`) into your own CatalogSource, and disable the default sources.
- **Plan cluster upgrades with operators in mind:** an operator that doesn't support the next OpenShift version can block the upgrade (`Upgradeable=False`).
- **Don't hand-edit objects an operator owns.** Change its CR; edits to children get reverted (experiment O5).
- **Operator sprawl is real:** every operator is a controller with API watches, memory and permissions. Remove what you don't use, cleanly.

### Interview questions you should be able to answer

1. **What is an operator?** A CRD plus a controller that encodes how to run a piece of software: install, configure, upgrade, heal. It keeps reconciling, unlike a one-time install.
2. **What happens when you create a CRD?** The API server validates the schema, marks it `Established` and starts serving a new REST endpoint; discovery and `oc explain` pick it up. CRs are only data until a controller watches them.
3. **Subscription, InstallPlan, CSV: what is each?** Subscription = "keep me on this package and channel"; InstallPlan = the list of objects OLM will create for that; CSV = one installed version of the operator, which olm-operator turns into a running Deployment.
4. **What does an OperatorGroup do, and what goes wrong with it?** It sets which namespaces the operators in that namespace watch. More than one per namespace, or targets that don't match the CSV's install modes, fail the install.
5. **How do operator upgrades work, and how do you control them?** Channels plus the `replaces`/`skips`/`skipRange` graph; a new InstallPlan per upgrade; Manual approval to gate it.
6. **ClusterOperator vs an OLM operator?** ClusterOperators are the platform, managed by the CVO with the cluster version; OLM operators are add-ons from catalogs with their own versions.
7. **An operator is installed but your CR does nothing. Steps?** CR status and `observedGeneration`, the operator's watched namespaces, operator pod logs and restarts, RBAC errors in the logs.
8. **Why does uninstalling an operator leave CRDs behind?** To avoid deleting user data by accident; removing CRDs deletes every CR of that type.
9. **How does a GPU node become schedulable on OpenShift?** NFD labels the node; the GPU Operator's `ClusterPolicy` deploys driver, toolkit and device plugin DaemonSets there; the device plugin advertises `nvidia.com/gpu`, which pods request.
10. **When would you not use an operator?** Stateless apps with no day-2 logic: Helm or Kustomize with GitOps is simpler and easier to review.

---

## Glossary

| Term | Meaning |
| --- | --- |
| **Operator** | A controller with domain knowledge, plus the CRDs it serves |
| **CRD / CR** | New object type / one object of that type |
| **Reconcile** | Compare desired state (CR) with actual state and act to close the gap |
| **Structural schema** | A CRD schema that fully describes its fields, needed for validation and defaults |
| **Status subresource** | A separate endpoint for `.status`, so users edit spec and controllers edit status |
| **observedGeneration** | The `generation` of the spec the controller last processed |
| **OLM** | Operator Lifecycle Manager: installs and upgrades add-on operators |
| **CatalogSource / PackageManifest** | A catalog of operators / one operator's channels in it |
| **OperatorGroup** | One per namespace: which namespaces its operators watch |
| **Subscription / InstallPlan / CSV** | Intent / the plan to fulfil it / the installed version |
| **Channel** | A stream of operator versions to follow |
| **Install mode** | OwnNamespace, SingleNamespace, MultiNamespace or AllNamespaces |
| **Capability level** | 1 Basic install → 5 Auto pilot |
| **NFD** | Node Feature Discovery: labels nodes with their hardware features |
| **ClusterPolicy** | The GPU Operator's one CR that drives all its node components |
| **ClusterExtension / ClusterCatalog** | OLM v1's replacements for Subscription and CatalogSource |

## Hands-on evidence in this repo

- [CE-004 — Controllers](CE-004-openshift-controllers-from-scratch.md): the reconcile loop, ownership and the 34 cluster operators on a 4.19 cluster
- [GitOps lab 01](../gitops/labs/lab01-argocd-basics.md): the OpenShift GitOps operator installed through OLM
