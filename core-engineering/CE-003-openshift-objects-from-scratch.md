# CE-003 — OpenShift objects from scratch

> **In one sentence:** everything you create in OpenShift — an app, an address, a password, a disk, a permission — is an **object**: a written record of what you want, stored by the cluster, which a controller then works to make true.

**Who this is for:** anyone starting out, including people who have never touched Kubernetes. No prior knowledge assumed. Engineers can skip to [section 6](#6-how-objects-connect).

---

## 1. The idea in plain words

Think of a **building's maintenance office**.

- You don't fix things yourself. You **fill in a request form**: *"Flat 302 needs 3 working lights in the kitchen."*
- The office **files the form in a register**.
- A **technician** reads the register, compares it with reality, and works until it matches: one light broken → replace it.
- The technician **writes back on the form** what's true now: *"3 of 3 lights working."*
- If a light fails next week, nobody files a new form. The technician sees that reality no longer matches the form and fixes it again.

OpenShift works the same way:

| Building | OpenShift |
| --- | --- |
| Request form | **Object** (written as YAML or JSON) |
| The register | **etcd**, the cluster's database |
| The front desk that checks and files forms | **API server** |
| Technicians, each for one kind of form | **Controllers** (and **operators**) |
| "What you asked for" on the form | **`spec`** |
| "What's true now", written back by the technician | **`status`** |

So when you run `oc apply -f app.yaml`, you are not *running* anything. You are **filing a form**. Controllers do the running.

### Coming from RHEL? An object is like a systemd unit file

If you know Linux administration, the closest match is not a plain file in `/etc` but a **systemd unit file**: a written description of what you want, which systemd then works to keep true.

| RHEL world | OpenShift object world |
| --- | --- |
| A file describing what you want (`/etc/systemd/system/httpd.service`) | An **object** (for example a Deployment's YAML) |
| The directory it lives in | The **namespace / project** |
| The file's type (unit file, config file) | The object's **kind** (Deployment, Service, Route…) |
| File details: owner, timestamps, inode | **metadata**: name, uid, creationTimestamp, labels |
| `chmod` and file ownership | **RBAC**: who may read or change which kinds |
| `cat` / `vi` the file | `oc get -o yaml` / `oc edit` |
| `visudo` checks the syntax before saving | The **API server** checks every change before storing it |
| The filesystem on disk | **etcd**, which even stores objects under path-like keys (`/registry/deployments/<namespace>/<name>`) |
| systemd keeping a service running (`Restart=always`) | A **controller** watching the object and fixing reality |
| `systemctl status httpd` | The object's **`status`** section |

**Where the comparison breaks: four differences worth knowing**

1. **A plain config file is passive; an object is watched.** Edit `httpd.conf` and nothing happens until someone restarts httpd. Change an object and a controller notices within moments and acts, with nobody running a command. Even systemd only reacts to crashes; controllers also fix drift, such as a pod someone deleted.
2. **One object holds both halves.** A file holds only what you wrote. An object holds `spec` (what you wrote) **and** `status` (what the cluster reports), as if the `systemctl status` output were saved inside the unit file and kept up to date.
3. **Nobody edits etcd directly**, the way root can open any file. Every change goes through the API server, which checks who you are, whether you're allowed, and whether the change is valid.
4. **Two people editing at once can't silently overwrite each other.** Every object carries a `resourceVersion`. If someone changed it after you read it, your save is rejected and you must re-read it. With files, the last save wins.

**In one line:** an object is like a unit file that is checked before it's saved, kept in a shared database, and watched by systemd-like controllers that also write the current state back into it.

---

## 2. What every object looks like

Every object, of every type, has the same four parts. Here is a small Deployment with each part labelled:

```yaml
apiVersion: apps/v1          # ┐ 1. TYPE: which kind of form, and which edition of it
kind: Deployment             # ┘
metadata:                    # ┐ 2. IDENTITY CARD
  name: web                  # │    its name (unique per type, per project)
  namespace: shop            # │    which project it lives in
  labels:                    # │    tags other objects use to find it
    app: web                 # ┘
spec:                        # ┐ 3. WHAT YOU WANT
  replicas: 3                # │    "keep 3 copies running"
  selector:                  # │
    matchLabels:             # │
      app: web               # │
  template:                  # │    the pattern every copy is made from
    metadata:                # │
      labels:                # │
        app: web             # │
    spec:                    # │
      containers:            # │
      - name: web            # │
        image: registry.access.redhat.com/ubi9/httpd-24   # ┘
status:                      # ┐ 4. WHAT IS TRUE NOW — written by the cluster only
  replicas: 3                # │
  readyReplicas: 3           # ┘
```

| Part | Plain meaning | Who writes it |
| --- | --- | --- |
| `apiVersion` + `kind` | What type of thing this is | You |
| `metadata` | Its name, project and tags | You — plus a few fields the cluster adds (below) |
| `spec` | What you want | You |
| `status` | What actually exists right now | **The cluster only** |

### Fields the cluster adds for you

When you read an object back with `oc get <type> <name> -o yaml`, you'll see extra fields you never wrote:

| Field | What it means | Memory trick |
| --- | --- | --- |
| `uid` | A unique ID for this exact object, never reused | **who** |
| `resourceVersion` | Version number of this object in the database; changes on every update | **which version** |
| `creationTimestamp` | When it was created | **when** |
| `generation` | How many times the `spec` has changed | **how many edits** |
| `status` | Current reality | **how it's doing** |

These describe *one particular copy* of the object. If you save an object to a file to re-create it somewhere else, delete them first — otherwise the cluster sees stale or conflicting information.

---

## 3. The life of an object

```mermaid
sequenceDiagram
    participant You
    participant API as API server
    participant DB as etcd
    participant C as Controller
    You->>API: oc apply -f web.yaml (the form)
    API->>API: Who are you? Are you allowed? Is the form valid?
    API->>DB: Store the object (spec)
    API-->>You: deployment.apps/web created
    C->>API: Watching... a new Deployment appeared
    C->>API: Create what's needed (a ReplicaSet, then pods)
    C->>API: Write back status: 3 of 3 ready
    Note over C: Keeps watching. If reality drifts, it acts again.
    You->>API: oc delete deployment web
    API->>DB: Mark for deletion, run cleanup (finalizers), remove
```

Four things to notice:

1. **Creating an object only records a wish.** If nothing ever works on it, nothing happens. That is why "it's created but not running" is the most common beginner surprise.
2. **The API server is the only door.** `oc`, the web console, controllers and operators all talk to the API server; nobody edits etcd directly.
3. **Controllers never stop.** They don't run once and exit; they keep comparing `spec` with reality. This is what makes OpenShift self-healing.
4. **Deletion can wait.** Some objects carry **finalizers** — cleanup steps that must finish first. An object stuck in `Terminating` is usually waiting for one.

---

## 4. The object families

There are around 200 object types on a typical cluster. About 25 cover nearly all day-to-day work. They fall into six families. **★ = exists only in OpenShift**, not in plain Kubernetes.

| Family | Objects | The question they answer |
| --- | --- | --- |
| **Run the app** | Pod, Deployment, ReplicaSet, StatefulSet, DaemonSet, Job, CronJob | What runs, how many copies, and when? |
| **Bring traffic in** | Service, Endpoints/EndpointSlice, **Route ★**, Ingress, NetworkPolicy | How do requests reach it, and who may connect? |
| **Feed data in** | ConfigMap, Secret, PersistentVolumeClaim (PVC), PersistentVolume (PV), StorageClass | Which settings, passwords and storage does it use? |
| **Identity and permission** | ServiceAccount, Role, RoleBinding, ClusterRole, ClusterRoleBinding, **User ★**, **Group ★**, **SecurityContextConstraints (SCC) ★** | Who is it, and what is it allowed to do? |
| **Tenancy and limits** | **Project ★**, Namespace, ResourceQuota, LimitRange, **ClusterResourceQuota ★**, **Template ★** | Whose space is this, and how big may it grow? |
| **The platform itself** | Node, **ClusterVersion ★**, **ClusterOperator ★**, Subscription, ClusterServiceVersion (operators), CustomResourceDefinition | Is the cluster healthy, and what's installed? |

### Two scopes: project or cluster

- **Project-scoped** objects live *inside* one project (namespace): Pods, Deployments, Services, Routes, ConfigMaps, Secrets, PVCs, Roles, RoleBindings, ServiceAccounts. Two projects can each have a `web` deployment without conflict. Commands need `-n <project>`.
- **Cluster-scoped** objects belong to the *whole* cluster: Nodes, PVs, StorageClasses, ClusterRoles, ClusterRoleBindings, SCCs, Users, Groups, Projects themselves. They have no namespace; `-n` means nothing for them.

A useful example: a **PVC** (the request for storage) is project-scoped, but the **PV** (the actual disk) is cluster-scoped. The request belongs to a team; the disk belongs to the platform.

```bash
oc api-resources --namespaced=true    # project-scoped types
oc api-resources --namespaced=false   # cluster-scoped types
```

---

## 5. What OpenShift adds on top of Kubernetes

OpenShift is Kubernetes plus extra object types and the controllers that act on them. The ★ objects above are the visible part. A few, in plain words:

| OpenShift object | Plain meaning | Kubernetes nearest equivalent |
| --- | --- | --- |
| **Project** | A namespace with an owner, a description, and a template applied when it's created | Namespace |
| **Route** | A public web address for a service, handled by the built-in router | Ingress |
| **SCC** | Rules for what a pod may do on a node: run as root, use the host network, mount host paths | Pod Security Admission |
| **User / Group** | People and teams known to the cluster, linked to a login provider | — (Kubernetes has no user objects) |
| **ClusterOperator / ClusterVersion** | Health and version of each platform component, and of the whole cluster | — |
| **Template** | A parameterised bundle of objects you can fill in and create in one go | — (Helm fills a similar need) |

Their API groups end in `openshift.io` — for example `route.openshift.io/v1`. When you see that suffix, you know you're looking at an OpenShift-only type.

---

## 6. How objects connect

Objects rarely work alone. They find each other in three ways — and almost every "it's created but doesn't work" problem is one of these links broken.

```mermaid
flowchart LR
  RT[Route] -->|by name| SVC[Service]
  SVC -->|by labels| POD[Pods]
  DEP[Deployment] -->|owns| RS[ReplicaSet]
  RS -->|owns| POD
  POD -->|by name| CM[ConfigMap / Secret]
  POD -->|by name| PVC[PVC]
  PVC -->|binds| PV[PV]
  POD -->|runs as| SA[ServiceAccount]
```

| Link type | How it works | Example | Typical break |
| --- | --- | --- | --- |
| **By name** | One object names another directly | Route `to: name: web` → Service `web`; Pod mounts Secret `db-cred` | Typo in the name → "not found", pod stuck in `CreateContainerConfigError` |
| **By labels** | One object *selects* every object carrying matching labels | Service `selector: app: web` → all pods labelled `app=web` | Label mismatch → Service has no endpoints → route returns 503 |
| **By ownership** | A parent records itself in the child's `metadata.ownerReferences` | Deployment → ReplicaSet → Pod | Delete the parent and its children are deleted too (garbage collection); a pod with no owner is never recreated |

See the links yourself:

```bash
oc get pods --show-labels                                   # labels on pods
oc get svc web -o jsonpath='{.spec.selector}{"\n"}'         # what the Service selects
oc get endpoints web                                         # the result of that selection
oc get pod <pod> -o jsonpath='{.metadata.ownerReferences[*].kind}{"\n"}'   # who owns this pod
```

---

## 7. Exploring any object without the internet

Three commands answer almost any question about an object type, on any cluster, offline:

| Question | Command |
| --- | --- |
| Which types exist? Short names? Project or cluster scope? | `oc api-resources` |
| What fields does a type have, and what do they mean? | `oc explain <type>.<field>` — e.g. `oc explain route.spec.tls` |
| What does this particular object look like right now? | `oc get <type> <name> -o yaml` |

**Reading `oc explain`:** each field shows its type in angle brackets.

| You see | Meaning | In YAML |
| --- | --- | --- |
| `<string>`, `<integer>`, `<boolean>` | A single value | `replicas: 3` |
| `<[]Container>` | A **list** — note the `[]` | lines starting with `- ` |
| `<map[string]string>` | Key/value pairs | `app: web` |
| `<SomeObject>` | A nested section with its own fields | go one level deeper with `oc explain` |
| `-required-` | Must be present | — |

---

## 8. Common beginner mistakes

| Mistake | What you see | What's really happening |
| --- | --- | --- |
| Labelling a Deployment and expecting its pods to change | `oc get pods -l <label>` finds nothing | Pods copy labels from `spec.template.metadata.labels` only |
| Re-applying an exported YAML file as-is | Conflict errors, or the object lands in the wrong project | Cluster-written fields (`uid`, `resourceVersion`, `status`) and `namespace` came along |
| Thinking "created" means "running" | `deployment created`, but no working app | Creation records the wish; check `status`, events and pods |
| Forgetting the project | `NotFound` for something you know exists | Project-scoped objects need the right `-n` |
| Using `-n` with a cluster-scoped type | It's silently ignored | PVs, Nodes and SCCs have no namespace |
| Editing a field that can't change | `field is immutable` | Some fields (a Deployment's `selector`, a PV's volume source) are fixed at creation — recreate the object instead |

---

## 9. Try it yourself

Use any OpenShift 4.x cluster. Predict each answer before you run the command.

```bash
oc new-project objects-lab
oc create deployment web --image registry.access.redhat.com/ubi9/httpd-24 --replicas 2
oc expose deployment web --port 8080
oc get deployment web -o yaml | less
```

<details><summary>1. Which lines in that YAML did <em>you</em> not write?</summary>

`uid`, `resourceVersion`, `creationTimestamp`, `generation`, the `deployment.kubernetes.io/revision` annotation, and the whole `status` block — all written by the cluster.
</details>

<details><summary>2. How does the Service <code>web</code> know which pods to send traffic to?</summary>

By labels: `oc get svc web -o jsonpath='{.spec.selector}'` shows `app: web`, which matches the pods' labels. `oc get endpoints web` lists the matching pod IPs.
</details>

<details><summary>3. Delete one pod. Who recreates it, and how do you prove it?</summary>

`oc delete pod <one-web-pod>` — the ReplicaSet notices only 1 of 2 exists and creates a new pod. `ownerReferences` on the new pod names that ReplicaSet.
</details>

<details><summary>4. Is a PersistentVolume project-scoped or cluster-scoped? Prove it without the internet.</summary>

Cluster-scoped: `oc api-resources | grep -w persistentvolumes` shows `NAMESPACED false`.
</details>

<details><summary>5. Which API group does <code>routes</code> belong to, and what does that tell you?</summary>

`route.openshift.io` — the `openshift.io` suffix means it's an OpenShift-only type, not part of plain Kubernetes.
</details>

Clean up: `oc delete project objects-lab`.

---

## 10. Architect view

- **The object model is the product.** Everything OpenShift does — installing itself, upgrading, managing certificates, running your apps — is expressed as objects and controllers. Learn to read objects and you can understand any feature, including ones you've never used.
- **Operators extend the vocabulary.** A CustomResourceDefinition (CRD) adds a new object type; an operator is the controller that acts on it. `oc get crd | wc -l` on a typical cluster shows how much of OpenShift is built this way.
- **API versions change over time.** Types move from `v1beta1` to `v1`, and old versions are eventually removed. Before an upgrade, check that nothing still uses a version being removed (`oc get apirequestcounts`).
- **Design for the links.** At scale, consistent labels (`app.kubernetes.io/name`, `app.kubernetes.io/part-of`, team, environment) decide whether selectors, NetworkPolicies, quotas and monitoring work across hundreds of apps.

---

## Glossary

| Term | Meaning |
| --- | --- |
| **Object** | A stored record of something you want to exist |
| **Kind** | The object's type (Deployment, Service, Route…) |
| **spec / status** | What you want / what is true now |
| **Controller** | A loop that watches objects and works to make `status` match `spec` |
| **Operator** | A controller that manages a complex piece of software through its own object types |
| **Namespace / Project** | A named space that holds project-scoped objects; a Project is OpenShift's richer version |
| **Label / selector** | Tags on objects / a rule that picks objects by their tags |
| **ownerReference** | A note on a child object naming its parent, used for clean-up |
| **Finalizer** | A clean-up step that must finish before an object is deleted |
| **CRD** | CustomResourceDefinition — adds a new object type to the cluster |

## Hands-on evidence in this repo

- [EX280 deep dive DD-01 — query, format and filter](../ex280-deep-dives/DD-01-query-format-filter.md): reading objects precisely with JSONPath and selectors
- [Story-01 — declarative deploy](../jira-stories/story-01-declarative-deploy/): Deployment, Service and Route created from YAML, and a broken link between them diagnosed
- [Pod failure states decoder](../reference/pod-failure-states-decoder.md): what each pod `STATUS` means
- [OpenShift architecture](../reference/openshift-architecture.md): the control-plane components that store and act on objects
