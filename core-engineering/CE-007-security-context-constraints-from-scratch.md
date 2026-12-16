# CE-007 — Security Context Constraints (SCCs) from scratch

> **In one sentence:** an SCC is a cluster-wide rule set that decides, at the moment a pod is created, **who the pod's processes may run as and which Linux security locks they must keep**, and OpenShift's admission chooses one SCC per pod, fills in safe defaults, and rejects anything outside it.

**Who this is for:** beginners (sections 1–2), engineers (sections 3–8) and anyone preparing for senior or architect roles (sections 9–12).

**Builds on:**
- [CE-003 – objects](CE-003-openshift-objects-from-scratch.md) and [CE-004 – controllers](CE-004-openshift-controllers-from-scratch.md): what a pod spec is, and why a rejected pod shows up on its ReplicaSet
- [kubernetes-labs Lab 05 – security locks](https://github.com/NookireddiDileep/kubernetes-labs/tree/main/06-container-internals): the Linux features underneath (capabilities, seccomp, SELinux, no_new_privs), built by hand
- [Access path decoder](../reference/access-path-decoder.md): where SCC admission sits among all the security checkpoints from login to container
- [RCA-004](../rca/RCA-004-image-tag-and-root-only-httpd.md) and [KH-03](../drills/kustomize-helm/KH-03-helm-public-chart-restricted-scc.md): real images breaking under `restricted-v2`, fixed without `anyuid`

This article goes underneath those: how admission actually chooses, where every number comes from, and how to design SCC access as an architect.

### The names, in full

| Short name | Full form | Plain meaning |
| --- | --- | --- |
| **SCC** | **Security Context Constraints** | OpenShift's cluster-wide rules for what a pod may ask for |
| **PSA** | **Pod Security Admission** | Kubernetes' built-in, namespace-label-based pod rules; runs alongside SCCs |
| **PSP** | **Pod Security Policy** | The old Kubernetes feature SCCs inspired; removed in Kubernetes 1.25 |
| **UID / GID** | **User ID / Group ID** | The numbers Linux uses for "who you are" |
| **SELinux** | **Security-Enhanced Linux** | Kernel mandatory access control: labels on every process and file |
| **MCS** | **Multi-Category Security** | The SELinux part (`s0:c39,c19`) that keeps containers of different projects apart |
| **seccomp** | **secure computing mode** | A kernel filter that blocks dangerous system calls |
| **CVO** | **Cluster Version Operator** | Owns the default SCCs and restores them if edited |
| **SA** | **ServiceAccount** | The identity a pod runs as when it talks to the API, and the identity SCC access is usually granted to |

---

## 1. The idea in plain words

Imagine a building where every tenant company (a **project**) gets:
- its own **range of staff ID numbers** (UIDs),
- its own **coloured key-card** (the SELinux MCS label), so it can't open other tenants' doors,
- and a **rulebook** (the SCC) saying what visitors may bring: no master keys (root), no access to the plant room (the host), only these tools (capabilities).

When someone asks to bring in a new worker (a **pod**), the security desk:
1. looks up **which rulebooks** this requester is allowed to use,
2. tries them **in a fixed order**,
3. stamps the worker's badge with an ID number and key-card colour from the tenant's own range,
4. and turns the worker away if **no rulebook** fits.

That desk is **SCC admission**, and it runs at creation time only. Once the pod exists, the kernel enforces the badge.

### Coming from RHEL?

You already know every lock an SCC controls. An SCC is "which of these RHEL settings a pod may choose":

| On RHEL | In an SCC |
| --- | --- |
| Which user a service runs as (`User=` in a unit file) | `runAsUser` |
| `/etc/subuid` style UID ranges for rootless podman | The project's `uid-range` annotation |
| **sVirt**: libvirt gives each VM a unique SELinux category so VMs can't touch each other | **The same mechanism**: each project gets a unique MCS pair (`s0:c39,c19`) |
| Capabilities on a binary (`setcap cap_net_bind_service`) | `allowedCapabilities`, `requiredDropCapabilities` |
| `NoNewPrivileges=yes` in systemd | `allowPrivilegeEscalation: false` |
| `SystemCallFilter=` in systemd | `seccompProfiles` |
| `/etc/sudoers`: who may do what | RBAC `use` permission on an SCC |

---

## 2. Where SCC admission sits

```
oc create / a controller creates a pod
   │
   ▼
1. Authentication           who are you?
2. Authorization (RBAC)     may you create pods here?
3. Mutating admission       ← SCC chooses one SCC and FILLS IN defaults
                              (runAsUser, fsGroup, seLinuxOptions, seccomp, drops)
4. Validating admission     ← SCC re-checks; Pod Security Admission checks namespace labels
5. Saved in etcd            annotation openshift.io/scc: <chosen SCC>
   │
   ▼
scheduler → kubelet → CRI-O → runc applies the UID, SELinux label, capabilities, seccomp
```

Two consequences everyone meets sooner or later:

- **It happens once, at creation.** Granting a new SCC doesn't change running pods; you must recreate them (`oc rollout restart`).
- **When a Deployment's pod is rejected, there is no pod to look at.** The ReplicaSet controller is refused, so the error is a `FailedCreate` **event on the ReplicaSet** ([CE-004](CE-004-openshift-controllers-from-scratch.md)): `oc describe rs` or `oc get events`. If the app was already running, the **old pods keep serving**: the Deployment shows `1/1` ready but `0` up-to-date, and the rollout stalls instead of taking the app down.

---

## 3. Anatomy of an SCC

`restricted-v2`, the default for every authenticated user, read field by field:

| Field | restricted-v2 | Meaning |
| --- | --- | --- |
| `runAsUser.type` | `MustRunAsRange` | UID must be inside the **project's range**; if the pod doesn't say, the **first UID** of the range is filled in |
| `seLinuxContext.type` | `MustRunAs` | SELinux level must be the **project's MCS pair**; filled in if empty |
| `fsGroup.type` | `MustRunAs` | Volumes are group-owned by a GID from the project's range |
| `supplementalGroups.type` | `RunAsAny` | Extra groups aren't restricted |
| `requiredDropCapabilities` | `ALL` | Every Linux capability is dropped |
| `allowedCapabilities` | `NET_BIND_SERVICE` | The **only** one a pod may add back (binding to ports below 1024) |
| `allowPrivilegeEscalation` | `false` | Sets `no_new_privs`: setuid binaries like `sudo` can't gain power |
| `seccompProfiles` | `runtime/default` | The runtime's default syscall filter is applied if none is set |
| `allowPrivilegedContainer` | `false` | No `privileged: true` |
| `allowHostNetwork`, `allowHostPID`, `allowHostIPC`, `allowHostPorts` | `false` | No sharing of the node's namespaces or ports |
| `allowHostDirVolumePlugin` | `false` | No `hostPath` volumes |
| `volumes` | configMap, csi, downwardAPI, emptyDir, ephemeral, persistentVolumeClaim, projected, secret | The only volume types allowed |
| `readOnlyRootFilesystem` | `false` | The container's own filesystem may be written |
| `priority` | `null` | No priority (see section 5) |
| `users`, `groups` | empty | Access is granted through **RBAC**, not by listing users here |

### The four strategies

| Strategy | Used for | Means |
| --- | --- | --- |
| **MustRunAs** | SELinux, fsGroup | One fixed value, usually from the project annotation |
| **MustRunAsRange** | runAsUser | Any value in the project's range; default is the first |
| **MustRunAsNonRoot** | runAsUser (`nonroot-v2`) | Any UID except 0; the image's USER must be numeric, or the pod must set one |
| **RunAsAny** | `anyuid`, `privileged` | Whatever the pod or image says, **including root** |

### Why "v2"?

`restricted-v2`, `nonroot-v2` and `hostnetwork-v2` (OpenShift 4.11+) add three things to the old versions: **drop ALL capabilities**, **no privilege escalation**, and **seccomp runtime/default**. New clusters grant `restricted-v2` to authenticated users. The old `restricted` stays for compatibility.

---

## 4. Where the numbers come from: the project's three annotations

When a project is created, the **namespace-security-allocation controller** (inside the cluster-policy-controller, [CE-004](CE-004-openshift-controllers-from-scratch.md)) writes three annotations onto it:

| Annotation | Example | Used by |
| --- | --- | --- |
| `openshift.io/sa.scc.uid-range` | `1001520000/10000` | `runAsUser: MustRunAsRange`: UIDs 1001520000–1001529999; the default is the first |
| `openshift.io/sa.scc.supplemental-groups` | `1001520000/10000` | `fsGroup` and supplemental groups |
| `openshift.io/sa.scc.mcs` | `s0:c39,c19` | `seLinuxContext: MustRunAs`: the project's SELinux categories |

The label syncer also adds a fourth annotation, `security.openshift.io/MinimallySufficientPodSecurityStandard` (for example `restricted`): the strictest Pod Security level that the project's SCC access allows (section 7).

Format: `start/size`. Every project gets a **different block of 10,000 UIDs** and a **different MCS pair**. So even if two projects' containers escaped onto the same node filesystem, the **UID and the SELinux label** both differ. Two independent walls, like sVirt for VMs.

**This is why "the app runs as a random UID" isn't random at all:** it's the first number of the project's block, and it's stable for the life of the project.

**And the group is always 0.** Inside the pod, `id` shows `uid=1001530000 gid=0(root) groups=0(root),1001530000`. Group 0 gives no special power, but it's the one group every project's UID has in common. That's why the standard image fix is `chgrp -R 0 <dir> && chmod -R g=u <dir>`: files writable by group 0 are writable by **whatever** UID the project assigns.

---

## 5. How admission chooses an SCC: the exact algorithm

This is the part that explains most "why did my pod get *that* SCC?" questions:

1. **Collect** every SCC that **the requesting user OR the pod's ServiceAccount** may `use` (RBAC).
2. **Sort** them:
   1. **Highest `priority` first** (null counts as 0),
   2. then **most restrictive first**,
   3. then by name.
3. **Try each in order.** For each one: fill in defaults, then validate. **The first one that validates wins.**
4. If none validates, **reject** the pod, listing why each SCC failed, **in the order they were tried**. A real rejection starts like this: `provider "anyuid": Forbidden: not usable by user or serviceaccount, provider restricted-v2: .containers[0].runAsUser: Invalid value: 0: must be in the ranges: [1001530000, 1001539999], provider "restricted": …`. `anyuid` comes first because of its priority.
5. Write the winner in the annotation **`openshift.io/scc`**.

Three consequences that surprise people:

- **The requester counts, not only the ServiceAccount.** A pod created **directly by a cluster-admin** can use every SCC. A pod created by a **Deployment** is created by the ReplicaSet controller, which has no SCC access, so only the **ServiceAccount's** SCCs count. The same YAML can get different SCCs depending on who creates it (lab S3).
- **Priority beats restrictiveness.** `anyuid` has `priority: 10`. If a ServiceAccount can use `anyuid`, **every** pod using that ServiceAccount gets `anyuid`, even pods that would have run fine under `restricted-v2`. They then run as the image's own USER, which may be **root**. Granting `anyuid` "just for one pod" changes all of them (lab S5).
- **Custom SCCs with no priority are tried after more restrictive ones.** A pod gets your custom SCC **only when it needs** what the custom SCC adds. That's the safe design (lab S7).

### Pinning the SCC: `openshift.io/required-scc` (OpenShift 4.14+)

A pod (in practice, a Deployment's pod template) can name the SCC it **must** get:

```yaml
spec:
  template:
    metadata:
      annotations:
        openshift.io/required-scc: restricted-v2
```

Admission then skips the sorting: it uses that SCC if the requester or ServiceAccount may `use` it, and rejects the pod otherwise. In the lab, a ServiceAccount holding `anyuid` ran pods as root; with the pin, the next pod got `restricted-v2` and the project's UID. Platform teams use it the other way too, so a component always lands on the SCC it was designed for, whatever else its ServiceAccount can use.

---

## 6. The SCCs on a real cluster

The defaults every OpenShift cluster has:

| SCC | Priority | runAsUser | Typical use |
| --- | --- | --- | --- |
| `restricted-v2` | – | MustRunAsRange | **Default for all authenticated users.** Most apps should run here |
| `restricted` | – | MustRunAsRange | Legacy; kept for compatibility |
| `nonroot-v2` | – | MustRunAsNonRoot | Images that need a **fixed** non-root UID (e.g. 1001) |
| `anyuid` | **10** | RunAsAny | Images that need root or a fixed UID. **Last resort** |
| `hostnetwork-v2` | – | MustRunAsRange | Pods on the node's network (ingress, some agents) |
| `hostmount-anyuid(-v2)` | – | RunAsAny | Pods that mount host directories |
| `hostaccess` | – | MustRunAsRange | Host namespaces and host paths |
| `privileged` | – | RunAsAny | Everything. Cluster infrastructure only (node agents, CNI, storage drivers) |

**Operators add their own.** On a cluster with OpenShift Virtualization you'll also see `kubevirt-controller`, `kubevirt-handler`, `containerized-data-importer`, `bridge-marker` and `linux-bridge`; monitoring adds `node-exporter`; Insights adds `insights-runtime-extractor-scc`. **The SCC list is a quick inventory of what's installed, and of which components run privileged.**

```bash
oc get scc -o custom-columns=NAME:.metadata.name,PRIORITY:.priority,RUNASUSER:.runAsUser.type,SELINUX:.seLinuxContext.type,PRIV:.allowPrivilegedContainer
```

**Never edit a default SCC.** Its `ownerReferences` point to `ClusterVersion`: the CVO restores it, and an upgrade overwrites it. Create a new one instead.

---

## 7. SCCs and Pod Security Admission, together

Kubernetes removed PSP in 1.25 and replaced it with **Pod Security Admission (PSA)**: three levels (`privileged`, `baseline`, `restricted`) set by **namespace labels**:

```
pod-security.kubernetes.io/enforce: <level>   reject pods that break it
pod-security.kubernetes.io/audit:   <level>   record a violation in the audit log
pod-security.kubernetes.io/warn:    <level>   print a warning to the user
```

OpenShift runs **both**, and a pod must pass **both**:

| | SCC | PSA |
| --- | --- | --- |
| Scope | Cluster-wide objects, granted by RBAC | Namespace labels |
| Changes the pod? | **Yes**: fills in UID, SELinux, seccomp, drops | **No**: only checks |
| Knows about project UID ranges and MCS? | Yes | No |

**The label syncer** (part of the cluster-policy-controller) works out the strictest PSA level that a project's SCC access allows, records it in the annotation `security.openshift.io/MinimallySufficientPodSecurityStandard`, and sets the project's **`audit` and `warn`** labels to it. It does **not** set `enforce`: enforcement comes from the cluster-wide PSA configuration. So on a normal project:

- a pod that breaks `restricted` gets a **warning** (`Warning: would violate PodSecurity "restricted:latest"…`) and an audit log entry,
- but the **rejection**, if any, comes from the **SCC**.

PSA also warns about **Deployment templates**, before any pod exists; SCC admission only ever looks at pods. `openshift-*`, `kube-*` and `default` namespaces aren't synced; `default` is labelled `privileged`. You can turn syncing off for one namespace with the label `security.openshift.io/scc.podSecurityLabelSync=false` and set the labels yourself, including `enforce` (lab S8).

---

## 8. Granting access the right way

SCC access is **RBAC**: the verb `use` on the resource `securitycontextconstraints`.

```bash
# The quick way (creates a ClusterRole and a RoleBinding for you)
oc adm policy add-scc-to-user nonroot-v2 -z my-sa -n my-project

# The GitOps way: plain RBAC you can keep in Git
oc create role use-nonroot-v2 --verb=use --resource=securitycontextconstraints --resource-name=nonroot-v2
oc create rolebinding my-sa-nonroot-v2 --role=use-nonroot-v2 --serviceaccount=my-project:my-sa
oc set serviceaccount deployment/my-app my-sa
```

**Ask the cluster before you grant anything:**

```bash
oc adm policy scc-subject-review -f pod.yaml                                   # which SCC would admit this pod, for ME?
oc adm policy scc-review -f pod.yaml                                           # which ServiceAccount could run it? (empty = none)
oc auth can-i use scc/anyuid --as=system:serviceaccount:my-project:my-sa       # can this ServiceAccount, on its own, use anyuid?
oc adm policy who-can use scc anyuid                                           # who holds anyuid today?
```

**As an admin, never judge a ServiceAccount with `scc-subject-review`.** It counts **your** rights too: on a test cluster it answered `anyuid` even with `-z default`, for a ServiceAccount that the cluster had just refused `anyuid`. `scc-review` and `auth can-i --as=` test the ServiceAccount alone.

### The decision ladder

1. **Fix the image** so it runs as any UID in group 0 (`chgrp -R 0 … && chmod -R g=u …`). Then `restricted-v2` works. Best.
2. **Needs a fixed non-root UID?** → `nonroot-v2` for a dedicated ServiceAccount.
3. **Needs one extra capability** (e.g. `NET_RAW`)? → a **custom SCC**: `restricted-v2` plus that one capability (lab S7).
4. **Truly needs root?** → `anyuid` for a **dedicated** ServiceAccount, never `default`, with a ticket explaining why.
   **Any ServiceAccount holding more than one SCC?** → pin each workload with `openshift.io/required-scc`, so priority can't surprise you.
5. **Host access or `privileged`?** → only for platform components, never for applications.

---

## 9. Try it yourself

```bash
oc new-project scc-lab
oc get ns scc-lab -o jsonpath='{.metadata.annotations}{"\n"}'
oc get ns scc-lab -o jsonpath='{.metadata.labels}{"\n"}'
```

**S1. Read the badge a pod was given**

```bash
oc create deployment web --image=registry.access.redhat.com/ubi9/ubi-minimal -- sleep infinity
oc rollout status deploy/web
POD=$(oc get pods -l app=web -o jsonpath='{.items[0].metadata.name}')
oc get pod $POD -o jsonpath='{.metadata.annotations.openshift\.io/scc}{"\n"}'
oc get pod $POD -o jsonpath='{.spec.securityContext}{"\n"}{.spec.containers[0].securityContext}{"\n"}'
oc exec $POD -- id
oc exec $POD -- cat /proc/1/attr/current; echo
oc exec $POD -- grep -E 'CapEff|NoNewPrivs|Seccomp:' /proc/1/status
```

Compare every number with the project annotations. Where did each one come from?

**S2. Ask for root, through a Deployment**

```bash
oc create deployment root-ask --image=registry.access.redhat.com/ubi9/ubi-minimal -- sleep infinity
oc patch deploy root-ask --type=json -p '[{"op":"add","path":"/spec/template/spec/containers/0/securityContext","value":{"runAsUser":0}}]'
sleep 5
oc get deploy root-ask
oc get pods -l app=root-ask
oc describe rs -l app=root-ask | grep -A3 FailedCreate
```

Where is the error, and why isn't there a pod?

**S3. Same pod, different creator**

```bash
oc run bare --image=registry.access.redhat.com/ubi9/ubi-minimal --command -- sleep infinity
oc get pod bare -o jsonpath='{.metadata.annotations.openshift\.io/scc}{"\n"}'
oc exec bare -- id
```

You're cluster-admin. Which SCC did your bare pod get, and why is it different from S1?

**S4. Ask the cluster first**

```bash
oc get deploy root-ask -o yaml > /tmp/root-ask.yaml
oc adm policy scc-subject-review -f /tmp/root-ask.yaml
oc adm policy scc-subject-review -z default -f /tmp/root-ask.yaml
oc adm policy scc-review -f /tmp/root-ask.yaml
oc auth can-i use scc/anyuid --as=system:serviceaccount:scc-lab:default
oc adm policy who-can use scc anyuid | head -20
```

Which of these answers about **you**, and which about the ServiceAccount?

**S5. The anyuid trap: priority wins**

```bash
oc create sa legacy
oc adm policy add-scc-to-user anyuid -z legacy
oc create deployment plain --image=registry.access.redhat.com/ubi9/ubi-minimal -- sleep infinity
oc set serviceaccount deploy/plain legacy
oc rollout status deploy/plain
oc get pods -l app=plain -o custom-columns=NAME:.metadata.name,SA:.spec.serviceAccountName,SCC:.metadata.annotations.openshift\\.io/scc
P=$(oc get pods -l app=plain -o jsonpath='{.items[?(@.spec.serviceAccountName=="legacy")].metadata.name}')
oc get pod $P -o jsonpath='{.metadata.annotations.openshift\.io/scc}{"\n"}'
oc exec $P -- id
```

This pod didn't ask for anything. Which SCC did it get, and which UID does it run as now?

**S5b. Pin the SCC (OpenShift 4.14+)**

```bash
oc patch deploy plain --type=merge -p '{"spec":{"template":{"metadata":{"annotations":{"openshift.io/required-scc":"restricted-v2"}}}}}'
oc rollout status deploy/plain
P=$(oc get pods -l app=plain --sort-by=.metadata.creationTimestamp -o jsonpath='{.items[-1:].metadata.name}')
oc get pod $P -o jsonpath='{.metadata.annotations.openshift\.io/scc}{"\n"}'; oc exec $P -- id
```

The ServiceAccount still holds `anyuid`. Which UID does the new pod run as?

**S6. Capabilities: the one you may add, and one you may not**

```bash
oc create deployment cap-ok --image=registry.access.redhat.com/ubi9/ubi-minimal -- sleep infinity
oc patch deploy cap-ok --type=json -p '[{"op":"add","path":"/spec/template/spec/containers/0/securityContext","value":{"capabilities":{"add":["NET_BIND_SERVICE"]}}}]'
oc create deployment cap-no --image=registry.access.redhat.com/ubi9/ubi-minimal -- sleep infinity
oc patch deploy cap-no --type=json -p '[{"op":"add","path":"/spec/template/spec/containers/0/securityContext","value":{"capabilities":{"add":["NET_RAW"]}}}]'
sleep 8
oc get pods -l 'app in (cap-ok,cap-no)'
oc describe rs -l app=cap-no | grep -A2 FailedCreate
```

**S7. A minimal custom SCC: restricted-v2 plus one capability**

```bash
oc get scc restricted-v2 -o yaml > /tmp/r2.yaml
yq -i 'del(.metadata.uid, .metadata.resourceVersion, .metadata.creationTimestamp, .metadata.generation, .metadata.ownerReferences, .metadata.annotations) | .metadata.name="restricted-v2-netraw" | .allowedCapabilities=["NET_BIND_SERVICE","NET_RAW"]' /tmp/r2.yaml
oc create -f /tmp/r2.yaml
oc create sa pinger
oc create role use-netraw --verb=use --resource=securitycontextconstraints --resource-name=restricted-v2-netraw
oc create rolebinding pinger-netraw --role=use-netraw --serviceaccount=scc-lab:pinger
oc set serviceaccount deploy/cap-no pinger
oc set serviceaccount deploy/cap-ok pinger
oc rollout status deploy/cap-no
for a in cap-no cap-ok; do echo -n "$a: "; oc get pods -l app=$a -o jsonpath='{.items[0].metadata.annotations.openshift\.io/scc}{"\n"}'; done
```

Both Deployments now use the same ServiceAccount. Why do they get different SCCs?

**S8. Pod Security Admission: a second, separate check**

```bash
oc label ns scc-lab security.openshift.io/scc.podSecurityLabelSync=false pod-security.kubernetes.io/enforce=restricted --overwrite
oc patch deploy plain --type=json -p '[{"op":"remove","path":"/spec/template/metadata/annotations/openshift.io~1required-scc"}]'
sleep 8
oc get pods -l app=plain -o custom-columns=NAME:.metadata.name,SCC:.metadata.annotations.openshift\\.io/scc,PHASE:.status.phase
oc describe rs -l app=plain | grep FailedCreate | tail -1 | cut -c1-300
oc label ns scc-lab security.openshift.io/scc.podSecurityLabelSync- pod-security.kubernetes.io/enforce-
```

The pin is gone, so `anyuid` would win again. Which system rejects the pod this time? And what happens to pods already running when you add the `enforce` label?

**S9. Default SCCs are owned**

```bash
oc get scc restricted-v2 -o jsonpath='{.metadata.ownerReferences[0].kind}{"/"}{.metadata.ownerReferences[0].name}{"\n"}'
oc get scc restricted-v2-netraw -o jsonpath='{.metadata.ownerReferences}{"\n"}'
```

**S10. Two projects, two walls**

```bash
oc new-project scc-lab-2
oc create deployment web --image=registry.access.redhat.com/ubi9/ubi-minimal -- sleep infinity
oc rollout status deploy/web
for ns in scc-lab scc-lab-2; do
  P=$(oc get pods -n $ns -l app=web -o jsonpath='{.items[0].metadata.name}')
  echo "$ns: $(oc exec -n $ns $P -- id -u)  $(oc exec -n $ns $P -- cat /proc/1/attr/current | tr -d '\0')"
done
```

### My lab results (OpenShift 4.19, 2-node lab cluster)

| # | Result | The detail worth noticing |
| --- | --- | --- |
| Setup | Project annotations: `uid-range` and `supplemental-groups` `1001530000/10000`, `mcs` `s0:c39,c24`, plus `MinimallySufficientPodSecurityStandard: restricted`. Labels: PSA `audit` and `warn` = `restricted`, **no `enforce`** | The label syncer sets audit and warn only; the SCC does the rejecting |
| S1 | `restricted-v2`; `runAsUser` and `fsGroup` `1001530000`; process label `container_t:s0:c24,c39`; `uid=1001530000 gid=0(root)`; `CapEff: 0000000000000000`, `NoNewPrivs: 1`, `Seccomp: 2` | Every value came from the project annotations or was filled in by admission; the Deployment set none of them |
| S2 | `1/1` ready, `0` up-to-date. ReplicaSet `FailedCreate`: `runAsUser: Invalid value: 0: must be in the ranges: [1001530000, 1001539999]` | The old pod kept serving. The error lists SCCs in the order tried: `anyuid` first, then `restricted-v2`, `restricted`… |
| S3 | Bare pod created by a cluster-admin → **`anyuid`, `uid=0(root)`** | Same image as S1. The creator's own SCC access counted |
| S4 | `scc-subject-review` → `anyuid`, even with `-z default`. `scc-review` → empty; `auth can-i … --as=…:default` → `no`, `…:legacy` → `yes` | The subject review included the admin's rights. A shared cluster showed many projects' `default` ServiceAccounts holding `anyuid` |
| S5 | Pod with ServiceAccount `legacy` (granted `anyuid`), asking for nothing → **`anyuid`, `uid=0(root)`** | Priority 10 wins. The first check read the old, terminating pod via `.items[0]` |
| S5b | `openshift.io/required-scc: restricted-v2` → `restricted-v2`, `uid=1001530000` | The pin overrides priority, though the ServiceAccount still holds `anyuid` |
| S6 | `NET_BIND_SERVICE` → admitted. `NET_RAW` → `capability may not be added`; PSA warned at **`baseline`** level | The old pod kept running |
| S7 | Same ServiceAccount `pinger`: cap-no → **`restricted-v2-netraw`**, cap-ok → **`restricted-v2`** | The more restrictive SCC is tried first; the custom one is used only when needed |
| S8 | PSA `enforce=restricted` + pin removed → `violates PodSecurity "restricted:latest"`; the pinned `restricted-v2` pod kept running. Adding the label only **warned** about existing pods (`bare`, `cap-no`) | SCC would have allowed `anyuid`; PSA refused. PSA never evicts running pods |
| S9 | `restricted-v2` → `ClusterVersion/version`; the custom SCC → no owner | The CVO restores defaults; your own SCCs are yours to manage |
| S10 | `scc-lab`: `1001530000`, `s0:c24,c39`. `scc-lab-2`: `1001560000`, `s0:c0,c40` | Two independent walls between projects: UID block and SELinux categories |

**Clean up**

```bash
oc delete project scc-lab scc-lab-2
oc delete scc restricted-v2-netraw
```

---

## 10. Break and fix

| Symptom | Cause | Fix |
| --- | --- | --- |
| Deployment `0/1`, **no pods at all** | SCC or PSA rejected the pod; the error is on the **ReplicaSet** | `oc describe rs -l app=<name>`, `oc get events` |
| `unable to validate against any security context constraint` | Nothing the requester or SA can use allows what the pod asks for | Read the per-SCC reasons; `oc adm policy scc-subject-review -f` |
| `CrashLoopBackOff`, `Permission denied` writing to a directory | Image expects a fixed UID or root; it got the project's UID | Fix the image for group 0 (`chgrp -R 0`, `chmod -R g=u`), see [RCA-004](../rca/RCA-004-image-tag-and-root-only-httpd.md) |
| `container has runAsNonRoot and image has non-numeric user` | `nonroot-v2` can't verify a name like `USER apache` | Set a numeric `USER` in the image or `runAsUser` in the pod |
| Pods suddenly run as root after an unrelated change | Their ServiceAccount was given `anyuid` (priority 10) | Dedicated SA for the one workload that needs it; `who-can use scc anyuid` |
| `scc-subject-review -z <sa>` says allowed, the Deployment is still rejected | The review counted **your** admin rights too | `oc adm policy scc-review -f`, or `oc auth can-i use scc/<name> --as=system:serviceaccount:<ns>:<sa>` |
| Old pods stay "pending termination" for about 30 seconds | The container's PID 1 (here `sleep`) has no SIGTERM handler, so it waits for SIGKILL after the grace period ([Lab 07](https://github.com/NookireddiDileep/kubernetes-labs/tree/main/06-container-internals)) | Harmless in a lab; in real images, handle SIGTERM or use an init process |
| Right after a rollout, a check reports the **old** SCC or UID | `.items[0]` picked the old pod, still terminating | Filter on what's new: `[?(@.spec.serviceAccountName=="…")]` or the new `pod-template-hash` |
| A bare pod works for the admin, the Deployment doesn't | The admin's own SCC access counted for the bare pod | Test with a Deployment, or `scc-subject-review -z <sa>` |
| SCC granted, but the pod still fails | SCC is chosen at **creation**; old pod or ReplicaSet attempt | `oc rollout restart deploy/<name>` |
| Edits to `restricted-v2` disappear | Owned by `ClusterVersion`; the CVO restores it | Create a custom SCC |
| `Warning: would violate PodSecurity "restricted:latest"` | PSA **warn** label set by the label syncer; a warning only | Fix the spec to meet `restricted`, or accept that the SCC decides |
| SCC allows it but the pod is still rejected, with `violates PodSecurity` | A PSA **enforce** label on the namespace (set by hand or by policy) | Check `pod-security.kubernetes.io/enforce` and whether label sync is off |
| `Operation not permitted` for `ping`, raw sockets, `chown` | Capability dropped by `ALL` | Custom SCC with just that capability, or avoid needing it |

---

## 11. Architect and SME view

- **Design for `restricted-v2` first.** Images that run as any UID in group 0 work on every OpenShift cluster without any grant. This is a build-standard decision, not a per-app exception.
- **Grant to ServiceAccounts, never to `default`, never to `system:authenticated`.** One dedicated ServiceAccount per workload that needs more, with the grant in Git as plain RBAC. On a shared test cluster, `who-can use scc anyuid` showed the `default` ServiceAccount of many projects holding `anyuid`: the "quick fix" left every pod in those projects able to run as root.
- **Treat `anyuid` as a risk to the whole ServiceAccount**, because priority 10 makes it win for every pod using that identity.
- **Custom SCCs: copy `restricted-v2`, add one thing, leave the priority empty.** Then it's chosen only when needed.
- **Pin critical workloads** with `openshift.io/required-scc`, so a later grant to their ServiceAccount can't silently change how they run.
- **Audit regularly:** `oc adm policy who-can use scc privileged`, `anyuid`, `hostnetwork-v2`, and the `openshift.io/scc` annotation across all pods:
  `oc get pods -A -o jsonpath='{range .items[*]}{.metadata.annotations.openshift\.io/scc}{"\n"}{end}' | sort | uniq -c`
- **SCC and PSA are two gates.** In GitOps, a namespace label change can break deployments that SCC still allows.
- **Policy engines** (such as Kyverno or Gatekeeper) can add rules on top, for example "no `anyuid` outside approved namespaces", but they don't replace SCCs.

### Interview questions you should be able to answer

1. **How does OpenShift choose an SCC for a pod?** It collects the SCCs that the requesting user or the pod's ServiceAccount may `use`, sorts them by priority, then restrictiveness, then name, and picks the first that validates.
2. **Where does the "random" UID come from?** The project's `openshift.io/sa.scc.uid-range` annotation, written by the cluster-policy-controller. The default is the first number of the range.
3. **Why might a bare pod and a Deployment's pod get different SCCs?** The bare pod's creator (you) counts; for a Deployment, the creator is the ReplicaSet controller, so only the ServiceAccount counts.
4. **Why is granting `anyuid` to a ServiceAccount risky, and how do you contain it?** Priority 10 makes `anyuid` win for every pod using it, not just the one that needed it. Use a dedicated ServiceAccount, and pin other workloads with `openshift.io/required-scc`.
5. **What does `restricted-v2` add over `restricted`?** Drop ALL capabilities, no privilege escalation, seccomp `runtime/default`.
6. **How do SCCs and Pod Security Admission differ?** SCCs are cluster objects granted by RBAC and they change the pod; PSA uses namespace labels and only checks. On OpenShift, the label syncer sets PSA `audit` and `warn` from the project's SCC access, so on a normal project PSA warns and the SCC decides.
7. **A Deployment shows 0 pods and no errors on the pod list. Where do you look?** Events on the ReplicaSet: the SCC or PSA rejection is there.
8. **How do two projects' containers stay apart on one node?** Different UID ranges and different SELinux MCS categories: the same idea as sVirt for VMs.

---

## Glossary

| Term | Meaning |
| --- | --- |
| **SCC** | Cluster-wide rules for what a pod may run as and request |
| **`openshift.io/scc`** | The pod annotation showing which SCC admitted it |
| **uid-range / supplemental-groups / mcs** | The project's three annotations: its UID block, GID block and SELinux categories |
| **MustRunAs / MustRunAsRange / MustRunAsNonRoot / RunAsAny** | The four strategies for a field: one value, a range, anything but root, anything |
| **Priority** | Sort key for SCC selection; higher wins first. Only `anyuid` (10) has one by default |
| **`use` verb** | The RBAC permission that grants an SCC |
| **PSA** | Kubernetes' namespace-label pod check: `privileged`, `baseline`, `restricted` |
| **Label syncer** | Keeps each project's PSA labels in line with its SCC access |
| **scc-subject-review / scc-review** | Ask the cluster which SCC would admit a pod, and for whom |

## Hands-on evidence in this repo

- [CE-006 — JSONPath](CE-006-jsonpath-and-querying-objects.md): lab J5 read the project's UID range and matched it to the pod's `runAsUser`
- [RCA-004](../rca/RCA-004-image-tag-and-root-only-httpd.md): root-only httpd under the project's UID
- [KH-03](../drills/kustomize-helm/KH-03-helm-public-chart-restricted-scc.md): a public Helm chart fixed through values instead of `anyuid`
- [Access path decoder](../reference/access-path-decoder.md): every checkpoint from login to container
