# DD-01 — Query, format and filter resources

**EX280 objective 1.6:** Query, format, and filter attributes of resources.
**Back to:** [EX280 deep dives](README.md)

## 1. Objective and why it matters

Every exam task ends with "verify it", and every production ticket starts with "find it". Both mean asking the cluster a precise question and reading back exactly one answer: which pods are not running, which image a deployment really uses, which node a pod is on, what the apps domain is. If you can only scroll through `oc get … -o yaml`, you are slow and you miss things. If you can ask for exactly the field you need, you are fast and certain.

## 2. The idea in plain words

The cluster is a database of objects. `oc get` is a query against that database.

- Every object is a JSON document with the same three parts:
  - `metadata`: name, namespace, labels, annotations, uid, `resourceVersion`
  - `spec`: what you asked for
  - `status`: what the cluster reports back
- A query has two halves, and they run in **different places**:
  - **Filtering** (which objects come back) is done **by the API server**: label selectors (`-l`) and field selectors (`--field-selector`).
  - **Formatting** (how they are shown) is done **by `oc` on your machine** after the JSON arrives: `-o jsonpath`, `-o custom-columns`, `--sort-by`, `-o yaml`.

That split explains most surprises: you can format on any field, but you can only *filter* on labels and on the few fields the server indexes.

Terms:

| Term | Meaning |
| --- | --- |
| Label selector | Filter by labels. Equality (`app=web`, `app!=web`) or set-based (`app in (web,api)`, `!tier`, `tier`) |
| Field selector | Filter by a small set of indexed fields, e.g. pods: `metadata.name`, `metadata.namespace`, `spec.nodeName`, `status.phase`, `status.podIP`, `spec.serviceAccountName` |
| JSONPath | A path into the JSON, e.g. `{.spec.template.spec.containers[0].image}` |
| `range … end` | A loop over a list, so you can print one line per item |
| `oc explain` | The built-in schema: what fields exist and what they mean |

## 3. Picture

```mermaid
flowchart LR
  A["oc get pods -l app=web<br/>-o custom-columns=..."] --> B["kubeconfig<br/>server, token, namespace"]
  B --> C["GET /api/v1/namespaces/NS/pods<br/>?labelSelector=app%3Dweb&limit=500"]
  C --> D["kube-apiserver<br/>authenticate, RBAC: list pods"]
  D --> E["watch cache / etcd<br/>filter by label + field"]
  E --> F["PodList JSON<br/>only matching pods"]
  F --> G["oc on your machine<br/>apply jsonpath / columns / sort"]
  G --> H["Your terminal"]
```

Filtering happens in boxes D–E (server). Formatting happens in box G (client).

## 4. Step-by-step internals

What happens for `oc get pods -l app=web -o custom-columns=NAME:.metadata.name,NODE:.spec.nodeName`:

| Step | Who acts | What happens | See it yourself |
| --- | --- | --- | --- |
| 1 | `oc` | Reads kubeconfig: API URL, your token, current project | `oc whoami --show-server; oc project -q` |
| 2 | `oc` | Discovery: maps the word `pods` to the API group/version (`v1`) and URL path; results are cached on disk | `oc api-resources \| grep -w pods` |
| 3 | `oc` | Builds the request: `GET …/namespaces/<ns>/pods?labelSelector=app%3Dweb&limit=500`. The selector travels in the URL | `oc get pods -l app=web -v=6` |
| 4 | kube-apiserver | Authenticates the token, then asks RBAC: may this user **list** pods in this namespace? | `oc auth can-i list pods` |
| 5 | kube-apiserver | Reads pods from its watch cache (backed by etcd), keeps only those matching the label and field selectors, returns a `PodList` with a `resourceVersion` | `oc get pods -l app=web -o json \| head -20` |
| 6 | `oc` | Receives JSON, walks each item with your column paths, sorts if asked (`--sort-by`), prints | `oc get pods -l app=web -o custom-columns=NAME:.metadata.name,NODE:.spec.nodeName` |
| 7 | `oc` (no `-o`) | For the default view, `oc` asks the server for a ready-made **Table**; the server decides the columns (NAME, READY, STATUS, RESTARTS, AGE) | `oc get pods -v=8 2>&1 \| grep -i accept` |

Two consequences you can now explain:

- A wrong **label** returns an empty list (`No resources found`): the server filtered everything out. A wrong **field selector** returns an error: the server refuses fields it doesn't index.
- A wrong **JSONPath** never reaches the server: `oc` prints nothing or an error locally, because the path doesn't exist in the JSON it received.

## 5. Hands-on lab

### Setup

```bash
oc new-project qdrill
oc create deployment web --image registry.access.redhat.com/ubi9/httpd-24 --replicas 3
oc create deployment api --image registry.access.redhat.com/ubi9/httpd-24 --replicas 2
oc create deployment broken --image registry.access.redhat.com/ubi9/doesnotexist
oc label deployment web tier=frontend
oc label deployment api tier=backend
oc create secret generic s1 --from-literal pw=Redhat1
```

### Tasks (do them without notes on the second pass)

| # | Question to answer | Command |
| --- | --- | --- |
| 1 | Where is `strategy` in a Deployment? | `oc explain deployment.spec --recursive \| less` |
| 2 | Which node and IP does each pod have? | `oc get pods -o wide` |
| 3 | Pod names only, one per line | `oc get pods -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}'` |
| 4 | Each deployment and its image | `oc get deploy -o jsonpath='{range .items[*]}{.metadata.name}{"\t"}{.spec.template.spec.containers[0].image}{"\n"}{end}'` |
| 5 | Your own table | `oc get pods -o custom-columns=NAME:.metadata.name,PHASE:.status.phase,NODE:.spec.nodeName,RESTARTS:.status.containerStatuses[0].restartCount` |
| 6 | Newest pods last; most-restarted last | `oc get pods --sort-by=.metadata.creationTimestamp` · `oc get pods --sort-by=.status.containerStatuses[0].restartCount` |
| 7 | Label filters | `oc get pods --show-labels` · `oc get pods -l app=web` · `oc get pods -l 'app in (web,api)'` · `oc get deploy -l '!tier'` |
| 8 | Field filters | `oc get pods --field-selector status.phase!=Running` · `oc get pods -A --field-selector spec.nodeName=<node>` |
| 9 | Names of Pending pods only | `oc get pods -o jsonpath='{.items[?(@.status.phase=="Pending")].metadata.name}'` |
| 10 | Every unhealthy pod in the cluster | `oc get pods -A --field-selector status.phase!=Running,status.phase!=Succeeded` |
| 11 | Values you need in many tasks | `oc whoami --show-server` · `oc whoami --show-console` · `oc get ingresses.config cluster -o jsonpath='{.spec.domain}'` |
| 12 | One secret value, decoded | `oc get secret s1 -o jsonpath='{.data.pw}' \| base64 -d` |

### Verify

- Task 9 prints only `broken-…`.
- Task 10 lists the `broken` pod (plus anything unhealthy elsewhere, if you can list all namespaces).
- Task 12 prints `Redhat1`.
- `oc get pods -l app=web -v=6` shows `labelSelector=app%3Dweb` in the URL.

**Done when:** 8 of tasks 3–11 work first time, from memory, in under 10 minutes.

## 6. Break it and fix it

### Fault A: the label that filters nothing

```bash
oc get pods -l tier=frontend      # No resources found
```

**Symptom:** the `web` Deployment has `tier=frontend`, but no pods match.
**Root cause:** `oc label deployment` labels the Deployment object only. Pods get their labels from the **pod template** (`spec.template.metadata.labels`), and existing pods never change labels because a parent's metadata changed.
**Fix:**

```bash
oc patch deployment web --type merge \
  -p '{"spec":{"template":{"metadata":{"labels":{"tier":"frontend"}}}}}'
oc rollout status deployment/web
oc get pods -l tier=frontend      # 3 new pods
```

The template changed, so the Deployment rolled out new pods with the new label. (Changing the template does *not* change `spec.selector`, which is immutable.)

### Fault B: the field selector the server refuses

```bash
oc get pods --field-selector spec.containers[0].image=x
# error: "field label not supported"
```

**Root cause:** field selectors work only on fields the API server indexes for that resource. The image isn't one of them for pods.
**Fix:** filter client-side instead, with JSONPath:

```bash
oc get pods -o jsonpath='{range .items[*]}{.metadata.name}{"\t"}{.spec.containers[0].image}{"\n"}{end}' | grep doesnotexist
```

### Fault C: the empty column

In task 5, the `broken` pod shows `<none>` under RESTARTS.
**Root cause:** `status.containerStatuses` only fills in once the kubelet has tried to run a container. An image that can't be pulled leaves it with a waiting state, and on a fresh pod the list may not exist yet. No field, so nothing to print. Read `oc describe pod` events instead.

## 7. Expert check

<details><summary>1. Why can't I field-select on any field I like?</summary>

Field selectors are evaluated by the API server against fields it indexes for that resource type. Indexing every field would make every list call expensive, so each resource exposes a small set. Labels exist precisely so you can filter on anything you choose to tag.
</details>

<details><summary>2. When do I need <code>range … end</code> instead of <code>[*]</code>?</summary>

`{.items[*].metadata.name}` prints all names on one line, separated by spaces. `range` loops, so you can print several fields per item with your own separators (`\t`, `\n`). Use `range` whenever you want one line per object.
</details>

<details><summary>3. Where do the columns of plain <code>oc get pods</code> come from?</summary>

From the server. Without `-o`, `oc` asks for a Table representation and the API server decides the columns (READY, STATUS, RESTARTS, AGE). STATUS there is a summary the server works out from phase and container states, which is why it can say `CrashLoopBackOff` while `status.phase` says `Running`.
</details>

<details><summary>4. What is <code>metadata.resourceVersion</code>, and why strip it from exported YAML?</summary>

It's the object's version in etcd, used for optimistic concurrency: an update with an old resourceVersion is rejected as a conflict. Exported YAML carries the version from the moment you exported it, so re-applying it later can conflict. Strip it (with `uid`, `creationTimestamp`, `status`, `managedFields`) before reusing a manifest. This leads into DD-02.
</details>

<details><summary>5. Is <code>oc get pods -l app=web</code> filtered on the server or on my machine? How do I prove it?</summary>

On the server. `oc get pods -l app=web -v=6` shows `labelSelector=app%3Dweb` in the request URL, and the response only contains matching pods.
</details>

<details><summary>6. Why is <code>jq</code> not the answer in the exam?</summary>

It may not be installed on the exam workstation, and JSONPath and custom-columns are built into `oc`. Learn those first.
</details>

## 8. Architect view (beyond the exam)

- **Controllers query the same way you do.** The Deployment controller, the EndpointSlice controller and the router all list and then watch the API server, through shared informers that keep a local cache. `oc get -w` is a small version of the same mechanism.
- **Lists are paged.** Big lists come back in pages (`limit` plus a `continue` token), so a 50,000-pod cluster doesn't return one giant response.
- **The API server protects itself.** API Priority and Fairness puts requests into priority levels and queues, so one script running `oc get pods -A` in a tight loop can't starve the controllers. At scale: prefer watches over polling, filter on the server, and avoid cluster-wide lists in loops.
- **Label design is architecture.** Consistent labels (`app.kubernetes.io/name`, `app.kubernetes.io/part-of`, `app.kubernetes.io/component`, plus team and environment) are what selectors, NetworkPolicies, quotas, monitoring and cost reports are built on. Decide them once per platform, not per app.

## 9. Related notes in this repo

- [oc command bank §3: getting and shaping output](../reference/oc-command-bank.md#3-getting-and-shaping-output) (command list, no internals)
- [Pod failure states decoder](../reference/pod-failure-states-decoder.md) (what each STATUS value means)
- [OpenShift quick reference](../reference/openshift-quick-reference.md) (terms)
