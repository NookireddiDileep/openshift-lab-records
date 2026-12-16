# CE-006 — JSONPath and querying objects like an SME

> **In one sentence:** every object in OpenShift is a nested JSON document, and JSONPath (with its siblings custom-columns, go-template and jq) is how you pull out exactly the value you need: from one field on one pod to one fact about every object in the cluster.

**Who this is for:** beginners (sections 1–2), engineers (sections 3–7) and anyone preparing for senior or architect roles (sections 8–11).

**Builds on:** [CE-003 – objects](CE-003-openshift-objects-from-scratch.md) (what's inside an object) and the exam-level drill [DD-01 – query, format and filter](../ex280-deep-dives/DD-01-query-format-filter.md), which covers the basics: label vs field selectors, where filtering and formatting happen, `range`, custom-columns and `--sort-by`. This article starts where DD-01 stops.

### The names, in full

| Short name | Full form | Plain meaning |
| --- | --- | --- |
| **JSON** | **JavaScript Object Notation** | The text format every Kubernetes object is stored and sent in |
| **JSONPath** | A path language for JSON | "The address of one box on the form". `oc` and `kubectl` have their own dialect |
| **YAML** | **YAML Ain't Markup Language** | The same data as JSON, written for humans |
| **jq** | A command-line JSON processor | A small programming language for JSON: filters, regex, maths, grouping |
| **go-template** | Go's text template language | Templates with `if`, `range` and functions, built into `oc` |
| **JSON Pointer** | RFC 6901 | A different path syntax (`/spec/replicas`) used by `oc patch --type=json` |
| **JMESPath** | **JSON Matching Expression Path** | Yet another query language, used by Ansible's `json_query` |

---

## 1. The idea in plain words

Think of an object as a **big printed form with boxes inside boxes**: a "metadata" section with a "name" box, a "spec" section with a "template" section, which has a "containers" list, where each container has an "image" box.

**JSONPath is the address of a box on that form:** `.spec.template.spec.containers[0].image` means "spec section → template section → spec section → first container → image box".

| Form | JSONPath |
| --- | --- |
| A section on the form | `.metadata`, `.spec`, `.status` |
| A box inside a section | `.metadata.name` |
| A numbered list of rows | `.spec.containers` |
| Row 1 of the list | `.spec.containers[0]` |
| The same box on every row | `.spec.containers[*].image` |
| "Show me only rows where…" | `.spec.containers[?(@.name=="web")]` |
| "Look for this box anywhere on the form" | `..image` |

### Coming from RHEL?

You already do this with text. JSONPath does it with **structure** instead of columns and patterns:

| On RHEL, with text | On OpenShift, with objects |
| --- | --- |
| `awk '{print $3}'` (column 3) | `{.spec.nodeName}` (a named field, wherever it is) |
| `grep Running` (lines containing a word) | `{.items[?(@.status.phase=="Running")].metadata.name}` |
| `cut -d: -f1 /etc/passwd` | `-o custom-columns=NAME:.metadata.name` |
| `while read line; do …; done` | `{range .items[*]}…{end}` |
| A whole script with `awk`, `sort`, `uniq` | `jq` |

The big advantage: text columns move when output changes, but a JSON path to a named field doesn't.

---

## 2. Your first five queries

```bash
oc get pod <pod> -o jsonpath='{.spec.nodeName}{"\n"}'                       # one field, one object
oc get pods -o jsonpath='{.items[*].metadata.name}{"\n"}'                     # one field, every object (space-separated)
oc get pods -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}'        # one per line
oc get pods -o jsonpath='{range .items[*]}{.metadata.name}{"\t"}{.status.podIP}{"\n"}{end}'   # a small table
oc get pod <pod> -o jsonpath='{.metadata.labels}{"\n"}'                       # a whole section, printed as JSON
```

Two things trip everyone up at first:

- **One object vs a list.** `oc get pod web-1` returns **one** object: paths start at `.metadata`. `oc get pods` returns a **list**: the objects are inside `.items`, so paths start at `.items[*]`.
- **Several matches print on one line, separated by spaces.** Use `range … end` with `{"\n"}` when you want one per line.

---

## 3. The complete grammar

| Symbol | Meaning | Example |
| --- | --- | --- |
| `{ }` | Everything inside braces is a path; everything outside is printed as-is | `{.metadata.name}` |
| `$` | The root of the document (optional: `{.metadata}` = `{$.metadata}`) | `{$.kind}` |
| `.` | A child field | `.status.phase` |
| `['key']` | A child field, written as a string (useful for odd characters) | `.metadata.labels['app']` |
| `[n]` | Item *n* of a list, counting from 0 | `.spec.containers[0]` |
| `[-1:]` | The **last** item | `.status.conditions[-1:]` |
| `[a:b]` | A slice: items *a* up to, not including, *b* | `.items[0:3]` |
| `[*]` | Every item, or every child | `.spec.containers[*].name` |
| `..` | **Recursive descent**: a field with this name, at **any** depth | `..image` |
| `[a,b]` / `['x','y']` | A **union**: several items or fields | `.items[*]['metadata.name','status.phase']` |
| `?( )` | A **filter**: keep only items where the condition is true | `[?(@.type=="Ready")]` |
| `@` | Inside a filter: "the current item" | `@.status` |
| `==` `!=` `<` `>` `<=` `>=` | Comparisons inside filters | `[?(@.restartCount>0)]` |
| `{range X}…{end}` | Loop over X, printing the inner template once per item | `{range .items[*]}…{end}` |
| `{"text"}` | A literal string, including `"\n"` (new line) and `"\t"` (tab) | `{"\t"}` |

**Filters are the power tool.** A filter keeps whole items, and you then continue the path from what's left:

```bash
# The Ready condition's status on every node
oc get nodes -o jsonpath='{range .items[*]}{.metadata.name}{"\t"}{.status.conditions[?(@.type=="Ready")].status}{"\n"}{end}'
```

Here the filter picks the one condition whose `type` is `Ready` out of a list of five, and `.status` reads its value.

---

## 4. Escaping the hard keys: dots and slashes

Annotation and data keys often **contain dots**: `k8s.ovn.org/node-subnets`, `tls.crt`, `openshift.io/sa.scc.uid-range`. A dot normally means "go one level down", so it must be **escaped with a backslash**:

```bash
oc get node <node> -o jsonpath='{.metadata.annotations.k8s\.ovn\.org/node-subnets}{"\n"}'
oc get secret <name> -o jsonpath='{.data.tls\.crt}' | base64 -d | openssl x509 -noout -subject -enddate
oc get namespace <project> -o jsonpath='{.metadata.annotations.openshift\.io/sa\.scc\.uid-range}{"\n"}'
```

The last one shows the **UID range** that the cluster-policy-controller ([CE-004](CE-004-openshift-controllers-from-scratch.md#8-where-the-controllers-run-in-openshift-and-who-watches-them)) gave the project: the source of the random UIDs under `restricted-v2`.

Slashes don't need escaping in JSONPath. They do in **JSON Pointer** (section 6), which is a common trap.

---

## 5. What JSONPath can't do, and what to use instead

`oc`'s JSONPath is deliberately small. Knowing its limits saves hours:

| You want to… | JSONPath? | Use instead |
| --- | --- | --- |
| Match with a **regular expression** (names starting with `web-`) | ❌ Not supported | `jq … select(.metadata.name \| test("^web-"))`, or `grep` on JSONPath output |
| **Compare two fields** (ready replicas ≠ desired) | ❌ A filter compares a field with a fixed value only | `jq … select(.status.readyReplicas != .spec.replicas)` |
| **If / else** ("print PENDING if there's no status") | ❌ | go-template: `{{if not .status}}…{{end}}` |
| **Count, sum, average, group** | ❌ | `jq` (`length`, `add`, `group_by`), or `sort \| uniq -c` |
| **Decode base64** in the output | ❌ | `\| base64 -d`, or go-template's `base64decode` |
| **Combine two conditions** in one filter (`&&`, `\|\|`) | ❌ Parse error: `unrecognized character in action: U+0026 '&'` | Move conditions to the server (`-l app=web --field-selector status.phase=Running`), or use `jq` |

### The same problem, four tools

**"Which pods have restarted at least once?"**

```bash
# JSONPath: a filter with a number comparison
oc get pods -o jsonpath='{range .items[?(@.status.containerStatuses[0].restartCount>0)]}{.metadata.name}{"\n"}{end}'

# custom-columns: show the number, then read or sort it
oc get pods -o custom-columns=NAME:.metadata.name,RESTARTS:.status.containerStatuses[0].restartCount --sort-by=.status.containerStatuses[0].restartCount

# go-template: has if, comparisons (gt) and loops
oc get pods -o go-template='{{range .items}}{{range .status.containerStatuses}}{{if gt .restartCount 0}}{{.name}} {{.restartCount}}{{"\n"}}{{end}}{{end}}{{end}}'

# jq: every container, not just the first, with full logic
oc get pods -o json | jq -r '.items[] | .metadata.name as $p | .status.containerStatuses[]? | select(.restartCount > 0) | "\($p) \(.name) \(.restartCount)"'
```

Notice the quiet weakness of the first two: `[0]` looks only at the **first container**. In multi-container pods, the restarts may be in container 2. go-template and jq check every container.

**Rule of thumb:** JSONPath for reading fields, custom-columns for tables, go-template when you need `if`, jq when you need real logic.

---

## 6. "JSONPath" isn't one language

Four path languages appear in OpenShift work. They look similar and behave differently:

| Language | Where you meet it | The same field (`spec.replicas`) | Watch out for |
| --- | --- | --- | --- |
| **kubectl JSONPath** | `oc get -o jsonpath`, `custom-columns`, `--sort-by`, `oc wait --for=jsonpath` | `{.spec.replicas}` | Escape dots in keys: `\.` |
| **JSON Pointer** (RFC 6901) | `oc patch --type=json`, Argo CD `ignoreDifferences` | `/spec/replicas` | A `/` inside a key is written **`~1`** (`/metadata/annotations/k8s.ovn.org~1node-subnets`), and `~` is written `~0` |
| **JMESPath** | Ansible `json_query` filter | `spec.replicas` | Filters use single quotes and backticks: `[?status.phase=='Running']` |
| **jq** | Scripts, `oc get -o json \| jq` | `.spec.replicas` | A full language: `select`, `map`, `test`, `group_by` |

```bash
# JSON Pointer in action: an exact, scriptable change
oc patch deploy web --type=json -p '[{"op":"replace","path":"/spec/replicas","value":3}]'
```

---

## 7. Recipes for real operations

| Question | Command |
| --- | --- |
| Pods not Running, cluster-wide | `oc get pods -A --field-selector status.phase!=Running,status.phase!=Succeeded` |
| Pods whose first container isn't Ready | `oc get pods -o jsonpath='{range .items[?(@.status.containerStatuses[0].ready==false)]}{.metadata.name}{"\n"}{end}'` |
| Why each pod last died (OOMKilled, Error…) | `oc get pods -o jsonpath='{range .items[*]}{.metadata.name}{"\t"}{.status.containerStatuses[*].lastState.terminated.reason}{"\n"}{end}'` |
| Every distinct image **in pod specs** | `oc get pods -A -o jsonpath='{.items[*].spec.containers[*].image}' \| tr ' ' '\n' \| sort -u` |
| Running image digests | `oc get pods -o jsonpath='{range .items[*]}{.metadata.name}{"\t"}{.status.containerStatuses[*].imageID}{"\n"}{end}'` |
| Pods per node | `oc get pods -A -o jsonpath='{range .items[*]}{.spec.nodeName}{"\n"}{end}' \| sort \| uniq -c` |
| CPU and memory requests per container | `oc get pods -o jsonpath='{range .items[*]}{.metadata.name}{":"}{range .spec.containers[*]}{" "}{.name}{"="}{.resources.requests.cpu}{"/"}{.resources.requests.memory}{end}{"\n"}{end}'` |
| Node Ready status | `oc get nodes -o jsonpath='{range .items[*]}{.metadata.name}{"\t"}{.status.conditions[?(@.type=="Ready")].status}{"\n"}{end}'` |
| Each node's pod subnet (OVN) | `oc get nodes -o jsonpath='{range .items[*]}{.metadata.name}{"\t"}{.metadata.annotations.k8s\.ovn\.org/node-subnets}{"\n"}{end}'` |
| ClusterOperators and their Degraded status | `oc get co -o jsonpath='{range .items[*]}{.metadata.name}{"\t"}{.status.conditions[?(@.type=="Degraded")].status}{"\n"}{end}'` |
| Pending certificate requests, approved (from the OpenShift docs) | `oc get csr -o go-template='{{range .items}}{{if not .status}}{{.metadata.name}}{{"\n"}}{{end}}{{end}}' \| xargs --no-run-if-empty oc adm certificate approve` |
| Default ingress certificate expiry | `oc get secret router-certs-default -n openshift-ingress -o jsonpath='{.data.tls\.crt}' \| base64 -d \| openssl x509 -noout -enddate` |
| All Route hostnames | `oc get routes -A -o jsonpath='{range .items[*]}{.metadata.namespace}{"\t"}{.spec.host}{"\n"}{end}'` |
| Deployments not at full strength | `oc get deploy -A -o json \| jq -r '.items[] \| select((.status.readyReplicas // 0) != .spec.replicas) \| "\(.metadata.namespace)/\(.metadata.name) \(.status.readyReplicas // 0)/\(.spec.replicas)"'` |
| A project's UID range | `oc get ns <project> -o jsonpath='{.metadata.annotations.openshift\.io/sa\.scc\.uid-range}{"\n"}'` |
| Who owns this pod | `oc get pod <pod> -o jsonpath='{.metadata.ownerReferences[0].kind}{"/"}{.metadata.ownerReferences[0].name}{"\n"}'` |
| The cluster's apps domain | `oc get ingresses.config cluster -o jsonpath='{.spec.domain}{"\n"}'` |
| Wait in a script until a pod is Running | `oc wait --for=jsonpath='{.status.phase}'=Running pod/<pod> --timeout=120s` |

---

## 8. Try it yourself

```bash
oc new-project jp-lab
oc create deployment web --image=registry.access.redhat.com/ubi9/httpd-24 --replicas=2
oc create deployment broken --image=registry.access.redhat.com/ubi9/httpd-24:does-not-exist
oc create secret generic s1 --from-literal=tls.crt=hello --from-literal=pw=demo-only-123
oc rollout status deploy/web
```

**J1. One object vs a list**

```bash
POD=$(oc get pods -l app=web -o jsonpath='{.items[0].metadata.name}'); echo $POD
oc get pod $POD -o jsonpath='{.metadata.name}{"\n"}'
oc get pod $POD -o jsonpath='{.items[0].metadata.name}{"\n"}'          # predict: what happens?
oc get pods -o jsonpath='{.metadata.name}{"\n"}'                        # and this?
```

**J2. Space-separated vs one per line**

```bash
oc get pods -o jsonpath='{.items[*].metadata.name}{"\n"}'
oc get pods -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}'
```

**J3. Filters, numbers and booleans**

```bash
oc get pods -o jsonpath='{range .items[?(@.status.containerStatuses[0].ready==false)]}{.metadata.name}{"\n"}{end}'
oc get pods -o jsonpath='{.items[?(@.status.phase=="Running")].metadata.name}{"\n"}'
oc get nodes -o jsonpath='{range .items[*]}{.metadata.name}{"\t"}{.status.conditions[?(@.type=="Ready")].status}{"\n"}{end}'
```

**J4. Recursive descent: power and danger**

```bash
oc get pods -A -o jsonpath='{..image}' | tr ' ' '\n' | sort -u | wc -l
oc get pods -A -o jsonpath='{.items[*].spec.containers[*].image}' | tr ' ' '\n' | sort -u | wc -l
oc get pods -A -o jsonpath='{.items[*].status.containerStatuses[*].image}' | tr ' ' '\n' | sort -u | wc -l
```

Why are the numbers different? Which ones does `..image` include?

**J5. Escaping dots**

```bash
oc get secret s1 -o jsonpath='{.data.tls.crt}{"\n"}'          # predict
oc get secret s1 -o jsonpath='{.data.tls\.crt}' | base64 -d; echo
oc get ns jp-lab -o jsonpath='{.metadata.annotations.openshift\.io/sa\.scc\.uid-range}{"\n"}'
```

**J6. Missing fields**

```bash
oc get pods -o jsonpath='{range .items[*]}{.metadata.name}{"\t"}{.status.containerStatuses[0].lastState.terminated.reason}{"\n"}{end}'
oc get pod $POD -o jsonpath='{.spec.doesNotExist}'; echo "exit=$?"
oc get pod $POD -o jsonpath='{.spec.doesNotExist}' --allow-missing-template-keys=false; echo "exit=$?"
```

**J7. go-template with `if` and `base64decode`**

```bash
oc get pods -o go-template='{{range .items}}{{.metadata.name}} {{if .status.containerStatuses}}{{(index .status.containerStatuses 0).ready}}{{else}}no-status{{end}}{{"\n"}}{{end}}'
oc get secret s1 -o go-template='{{index .data "pw" | base64decode}}{{"\n"}}'
```

**J8. jq for what JSONPath can't do**

```bash
oc get pods -o json | jq -r '.items[] | select(.metadata.name | test("^web-")) | .metadata.name'
oc get deploy -o json | jq -r '.items[] | select((.status.readyReplicas // 0) != .spec.replicas) | "\(.metadata.name) \(.status.readyReplicas // 0)/\(.spec.replicas)"'
oc get pods -A -o json | jq -r '[.items[].spec.nodeName] | group_by(.) | map("\(.[0]) \(length)") | .[]'
```

**J9. Does `&&` work in a filter?** (It doesn't: one comparison per filter. The second command is the fix.)

```bash
oc get pods -o jsonpath='{range .items[?(@.status.phase=="Running" && @.metadata.labels.app=="web")]}{.metadata.name}{"\n"}{end}'
oc get pods -l app=web --field-selector status.phase=Running -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}'
```

**J10. JSON Pointer vs JSONPath, and `oc wait`**

```bash
oc patch deploy web --type=json -p '[{"op":"replace","path":"/spec/replicas","value":3}]'
oc get deploy web -o jsonpath='{.spec.replicas}{"\n"}'
oc wait --for=jsonpath='{.status.readyReplicas}'=3 deploy/web --timeout=120s
```

**J11. Real platform recipes** (read-only)

```bash
oc get co -o jsonpath='{range .items[*]}{.metadata.name}{"\t"}{.status.conditions[?(@.type=="Degraded")].status}{"\n"}{end}' | grep -v False || echo "no Degraded operators"
oc get csr -o go-template='{{range .items}}{{if not .status}}{{.metadata.name}}{{"\n"}}{{end}}{{end}}'
oc get secret router-certs-default -n openshift-ingress -o jsonpath='{.data.tls\.crt}' | base64 -d | openssl x509 -noout -subject -enddate
oc get pods -A -o jsonpath='{range .items[*]}{.spec.nodeName}{"\n"}{end}' | sort | uniq -c
```

The CSR command only **lists** pending requests here. Approve them only on a cluster you're responsible for.

### My lab results (OpenShift 4.19, 2-node lab cluster)

| # | Result | The detail worth noticing |
| --- | --- | --- |
| J1 | `.items[0]` on one pod, and `.metadata.name` on a list: **an empty line each time, no error** | A wrong path fails silently. A script keeps going with an empty variable |
| J2 | `[*]` → one line, separated by spaces; `range` → one per line | As expected |
| J3 | `ready==false` picked out only `broken`; `phase=="Running"` only the two `web` pods; both nodes `True` | Booleans work without quotes; conditions are filtered by `type` |
| J4 | `{..image}` → **185** distinct; `spec.containers` → **141**; `status.containerStatuses` → **141** | The same image is written two ways: `ubi9/httpd-24` in the spec, `ubi9/httpd-24:latest` in the status. `..` also reaches init containers. Recursive search inflates reports |
| J5 | `.data.tls.crt` → **empty line**; `.data.tls\.crt` → `hello`; UID range `1001520000/10000` | The pod's `runAsUser` and `fsGroup` were `1001520000`: the first UID of the project's range, given by `restricted-v2` |
| J6 | Missing field → blank, `exit=0`. With `--allow-missing-template-keys=false` → `exit=1` **and the whole object printed** | Safe for checks, but on a Secret it would print the secret's data into logs |
| J7 | `broken` → `false` (not `no-status`); `base64decode` → `demo-only-123` | A container status exists as soon as the kubelet tries to start it, even in ImagePullBackOff. go-template decodes secrets by itself |
| J8 | Regex matched both `web-` pods; field comparison → `broken 0/1`; pods per node: **186** on the master, **136** on the worker | The master is schedulable here, and it also carries the control plane |
| J9 | `&&` → **parse error** `unrecognized character in action: U+0026 '&'`. `-l app=web --field-selector status.phase=Running` → both web pods | One comparison per filter. Moving conditions to the server is the fix, and it's faster |
| J10 | JSON Pointer patch → `3`; `oc wait --for=jsonpath` → `condition met` | Two path languages on one object, in one minute |
| J11 | No Degraded operators; no pending CSRs; `router-certs-default` → `CN=*.apps.<cluster-domain>`, valid until 2028 | This cluster uses the default ingress certificate, not a custom one |

**Clean up**

```bash
oc delete project jp-lab
```

---

## 9. Break and fix: the mistakes everyone makes

| Symptom | Cause | Fix |
| --- | --- | --- |
| Nothing printed, no error | Wrong path, or a list queried without `.items`, or a single object queried with `.items` | Check with `-o yaml` first; match the path to what's really there |
| `bash: !=…: event not found` | Bash **history expansion** on `!` inside double quotes | Wrap the whole template in **single quotes**; use double quotes only inside it |
| A dotted key returns nothing | Unescaped dot: `.data.tls.crt` looks for `tls` → `crt` | Escape: `.data.tls\.crt` |
| Results all on one line | `[*]` joins matches with spaces | Use `{range …}…{"\n"}{end}` |
| A pod with a problem is missing from a filter | The filter only checks `[0]`, the first container | Check `[*]`, or use go-template / jq over every container |
| `--sort-by` gives odd order | It sorts by one field, and only the first matching value per object | Sort in jq, or pipe to `sort` |
| `oc patch --type=json` says "path not found" | JSONPath written where JSON Pointer is needed, or `/` in a key not written as `~1` | `/spec/replicas`; `k8s.ovn.org~1node-subnets` |
| `unrecognized character in action: U+0026 '&'` | `&&` (or `\|\|`) inside a filter: only one comparison is allowed | Label and field selectors on the server, or jq |
| A script carries on with an empty value | A missing field prints nothing and exits 0 | Add `--allow-missing-template-keys=false` to make it fail (exit 1) |
| A Secret's data appears in a CI log | With `--allow-missing-template-keys=false`, the error **prints the whole object** it was given | Never use that flag on Secrets in logged automation; check for the key with jq instead |
| Very slow on a large cluster | Every object fetched with `-A -o json` and filtered on your laptop | Filter on the server first (`-l`, `--field-selector`), ask for less (`-o name`), and see [DD-01](../ex280-deep-dives/DD-01-query-format-filter.md) |

---

## 10. Architect and SME view

- **Filter on the server, format on the client.** Label and field selectors reduce what the API server sends; JSONPath, go-template and jq only reshape what has already arrived. At thousands of objects, this is the difference between a fast check and a slow, API-heavy one.
- **Scripts should read fields, never text columns.** The default table output is for humans and can change between versions. JSONPath and jq read named fields, which are part of the API contract.
- **Prefer `oc wait --for=jsonpath` to `sleep` loops** in automation: it watches the object and returns the moment the condition is true.
- **Know which dialect a tool speaks.** kubectl JSONPath, JSON Pointer, JMESPath and jq are four different languages. GitOps tools, Ansible and patch files each use a different one, and errors are often silent.
- **Conditions are lists: filter them by `type`, never by position.** `conditions[?(@.type=="Ready")]` is stable; `conditions[3]` breaks when the order changes.
- **Recursive descent is for exploring, not for reports.** `..image` mixes spec and status values. Write the full path in anything you'll rely on.

### Interview questions you should be able to answer

1. **What's the difference between `oc get pod x -o jsonpath='{.metadata.name}'` and the same with `oc get pods`?** One object starts at the root; a list puts objects under `.items`.
2. **How do you read a key containing dots, like `tls.crt`?** Escape the dots: `{.data.tls\.crt}`.
3. **How do you get the Ready condition of every node?** A filter on `type`: `{.status.conditions[?(@.type=="Ready")].status}` inside `range .items[*]`.
4. **Can JSONPath match a regex or compare two fields?** No. Use jq (`test()`, field comparisons) or go-template.
5. **Why can `{..image}` give a bigger count than the images in pod specs?** It matches every `image` field at any depth: init containers too, and `status.containerStatuses[].image`, where the same image is often written differently (`httpd-24` in the spec, `httpd-24:latest` in the status).
6. **What path syntax does `oc patch --type=json` use, and how is `/` in a key written?** JSON Pointer; `/` becomes `~1`.
7. **Where does filtering happen with `-l app=web -o jsonpath=…`?** The label selector on the API server; the JSONPath in `oc` on your machine.

---

## Glossary

| Term | Meaning |
| --- | --- |
| **JSONPath** | A path into a JSON document; `oc` and `kubectl` use their own dialect |
| **Filter `?()`** | Keeps only list items for which a comparison is true |
| **Recursive descent `..`** | Finds a field name at any depth |
| **Union `[a,b]`** | Selects several items or fields at once |
| **`range … end`** | Loops over a list inside a template |
| **custom-columns** | A table whose columns are simple paths |
| **go-template** | A template language with `if`, `range` and functions such as `index` and `base64decode` |
| **jq** | A full JSON processing language for the command line |
| **JSON Pointer** | `/`-separated paths used in JSON patches; `~1` = `/`, `~0` = `~` |
| **JMESPath** | The query language behind Ansible's `json_query` |

## Hands-on evidence in this repo

- [DD-01 — query, format and filter](../ex280-deep-dives/DD-01-query-format-filter.md): the exam-level drill this article builds on
- [CE-004 — controllers](CE-004-openshift-controllers-from-scratch.md): JSONPath used to read `generation`, conditions and owners
- [CE-005 — OVN-Kubernetes](CE-005-ovn-kubernetes-from-scratch.md): reading the escaped `k8s.ovn.org/node-subnets` annotation
