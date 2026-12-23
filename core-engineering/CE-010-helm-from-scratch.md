# CE-010 — Helm charts and OpenShift templates from scratch

> **In one sentence:** Helm is **a package manager for Kubernetes**: it fills in a folder of YAML templates with your settings, sends the result to the cluster as one named, numbered **release**, and remembers every version so you can see what changed and roll back. An **OpenShift template** does only the first part: it fills in parameters and hands you plain objects, with no memory afterwards.

**Who this is for:** beginners (sections 1–3), engineers (sections 4–11) and anyone preparing for senior or architect roles (sections 12–14).

**Builds on:**
- [CE-003 – objects](CE-003-openshift-objects-from-scratch.md): what an object, its spec and its labels are
- [CE-008 – operators](CE-008-operators-from-scratch.md): the other way to install software on a cluster, and when to pick which

This article answers the questions every OpenShift engineer meets with Helm: **what is actually inside a chart, what happens on `helm install`, where does Helm keep its memory, why did my upgrade do something I didn't expect, and how do I get out of a stuck release.** It is written against **Helm 4** (released November 2025) and points out where Helm 3 behaves differently. Section 11 covers **OpenShift templates**, the older OpenShift-only way to do the same job, because you will meet both, and both are on the EX280 syllabus.

### The names, in full

| Short name | Full form | Plain meaning |
| --- | --- | --- |
| **Chart** | Helm chart | A package: a folder of templates, default settings and metadata |
| **Values** | Chart values | The settings you feed into the templates (`values.yaml`, `-f`, `--set`) |
| **Release** | Helm release | One installed copy of a chart, with a name, in one namespace |
| **Revision** | Release revision | Version number of a release: 1 on install, +1 on every upgrade or rollback |
| **SSA** | Server-Side Apply | The API server works out the changes and tracks who owns each field |
| **3WM** | Three-way merge | Helm 3's way of updating: compare old chart, new chart and live object on the client |
| **OCI** | Open Container Initiative | The image standard; registries that store images can also store charts |
| **WASM** | WebAssembly | A portable code format; Helm 4 plugins can be written in it |
| **kstatus** | Kubernetes status library | Shared rules for "is this object ready?", used by Helm 4's `--wait` |
| **Template** | OpenShift Template (`template.openshift.io/v1`) | A list of objects with `${PARAMETERS}`; processed once into plain YAML |

### Contents

1. The idea in plain words · 2. History (Helm 2 → 3 → 4) · 3. Inside a chart (templates, control flow, checksum pattern) · 4. Values (precedence, `--set`, the upgrade traps) · 5. `helm install` step by step · 6. Release records and the everyday commands · 7. Three-way merge vs server-side apply · 8. Ownership, adoption and immutable fields · 9. Hooks · 10. Repositories, OCI, subcharts, signing, the Bitnami lesson, plugins · 11. OpenShift templates · 12. Lab (23 steps, real results) · 13. Break and fix · 14. Architect view and interview questions · Glossary

---

## 1. The idea in plain words

You have one application and three environments: dev, test and prod. The YAML is 95% the same. Only a few things differ: replica count, image tag, memory limit, hostname.

Without Helm you copy the YAML three times, and the copies drift apart. With Helm you write the YAML **once, with blanks**, and fill in the blanks per environment:

```text
templates/deployment.yaml          values-dev.yaml        values-prod.yaml
  replicas: {{ .Values.replicas }}   replicas: 1            replicas: 4
  image: {{ .Values.image }}         image: web:1.4-rc      image: web:1.3
```

Then Helm does three jobs a folder of YAML can't do on its own:

1. **Fills the blanks** (templating) and sends the result to the cluster.
2. **Remembers** what it sent, as numbered revisions of a named release.
3. **Undoes** a change by sending a previous revision again (rollback).

```mermaid
flowchart LR
    C["Chart<br/>(templates + defaults)"] --> E["Helm engine<br/>fills the blanks"]
    V["Your values<br/>(-f, --set)"] --> E
    E -->|"rendered YAML"| API["API server"]
    E -->|"saves revision N"| S["Release record<br/>(a Secret in the namespace)"]
    API --> O["Deployment, Service,<br/>ConfigMap, Route …"]
```

### Coming from RHEL?

Helm is the closest thing Kubernetes has to RPM and `dnf`.

| On RHEL | With Helm |
| --- | --- |
| An RPM package (`.rpm`) | A chart (a `.tgz` or a folder) |
| A yum/dnf repository with repodata | A chart repository with `index.yaml`, or an OCI registry |
| `dnf install httpd` | `helm install web myrepo/nginx` |
| Config options you edit after install | Values you choose **before** rendering |
| `rpm -qa` | `helm list -A` |
| The RPM database in `/var/lib/rpm` | Release Secrets in each namespace |
| `dnf history` / `dnf history undo` | `helm history` / `helm rollback` |
| `%pre` / `%post` scriptlets | Hooks (`pre-install`, `post-upgrade` …) |
| `rpm -V` (verify files against the package) | Comparing `helm get manifest` with the live objects |

**The big difference:** an RPM is installed **once per host**. A chart can be installed **many times in one cluster**, as differently named releases with different values: `web-dev`, `web-test`, `web-prod`.

---

## 2. A very short history (why Helm looks the way it does)

| Version | Year | What mattered |
| --- | --- | --- |
| Helm 2 | 2016 | Had **Tiller**, a server component inside the cluster with wide permissions that did the installing. A security worry |
| Helm 3 | 2019 | **Removed Tiller.** Helm became a client only and uses *your* permissions. Release records moved to Secrets in the release's namespace. Three-way merge upgrades |
| Helm 4 | Nov 2025 | **Server-side apply** by default for new installs, readiness checks based on kstatus, a new plugin system (including WebAssembly), post-renderers as plugins, content-based chart cache, renamed flags |

Helm 3 is near end of life: its final feature release was 9 September 2026, with security patches until February 2027. Charts written for Helm 3 (`apiVersion: v2`) keep working in Helm 4 unchanged.

**What this means for you:** Helm has **no server side**. Everything Helm does, it does with your login. If `oc auth can-i create deployments` says no, `helm install` fails too.

---

## 3. Inside a chart

```text
web/
├── Chart.yaml          ← name, chart version, app version, dependencies
├── values.yaml         ← default settings
├── values.schema.json  ← (optional) rules the values must follow
├── charts/             ← dependency charts, downloaded
├── crds/               ← (optional) CRDs, installed before everything else
└── templates/
    ├── _helpers.tpl    ← named snippets (no output of its own)
    ├── deployment.yaml
    ├── service.yaml
    ├── NOTES.txt       ← text shown after install
    └── tests/          ← test pods for `helm test`
```

### `Chart.yaml`: two versions that people mix up

```yaml
apiVersion: v2        # chart format: v2 = Helm 3 and 4 charts
name: web
type: application     # or "library": snippets only, nothing installed
version: 0.1.0        # the CHART's version: bump it whenever the chart changes
appVersion: "1.16.0"  # the APP's version: just information (often used as the default image tag)
dependencies:
  - name: postgresql
    version: "15.x.x"
    repository: oci://registry.example.com/charts
    condition: postgresql.enabled
```

- **`version`** is the package version, and SemVer is required. Two different charts with the same name and version is a release-engineering bug.
- **`appVersion`** is a label. Changing it alone doesn't change what gets deployed unless a template uses it.
- **Dependencies** are downloaded into `charts/` by `helm dependency update`, which also writes a `Chart.lock` with exact versions.

Helm 4 also has an **experimental** chart format v3 (`HELM_EXPERIMENTAL_CHART_V3=1`). Everything in this article uses v2, the format real charts use today.

### Templates: Go templates plus helpers

Templates use Go's `text/template` language plus the Sprig function library plus a few Helm extras. The objects you can read inside a template:

| Object | Holds | Example |
| --- | --- | --- |
| `.Values` | The merged values | `{{ .Values.replicaCount }}` |
| `.Release` | Name, namespace, revision, install or upgrade | `{{ .Release.Name }}`, `{{ .Release.IsUpgrade }}` |
| `.Chart` | Fields from `Chart.yaml` | `{{ .Chart.AppVersion }}` |
| `.Capabilities` | Cluster version and which APIs exist | `{{ if .Capabilities.APIVersions.Has "route.openshift.io/v1" }}` |
| `.Files` | Other files in the chart | `{{ .Files.Get "config/app.conf" }}` |
| `.Template` | The current template's name | For error messages |

Functions you'll see in every real chart:

| Function | What it does |
| --- | --- |
| `include "web.labels" .` | Inserts a named snippet from `_helpers.tpl`; its output can be piped (`\| nindent 4`) |
| `toYaml .Values.resources \| nindent 12` | Turns a values block into YAML at the right indentation |
| `default "8080" .Values.port` | Uses a fallback when the value is empty |
| `required "image.tag is required" .Values.image.tag` | Stops rendering with a clear message if a value is missing |
| `quote`, `upper`, `trunc 63`, `trimSuffix "-"` | String helpers; names are cut to 63 characters because Kubernetes labels allow no more |
| `lookup "v1" "Secret" ns name` | Reads a live object from the cluster. Returns **empty** in `helm template` and client-side dry runs, because there is no cluster |
| `tpl .Values.someTemplateString .` | Renders a string from values as a template |

### Control flow: `if`, `with`, `range`, and the `.` vs `$` trap

```yaml
{{- if .Values.ingress.enabled }}          # render this block only when true
...
{{- end }}

{{- with .Values.nodeSelector }}           # only if set; inside, "." IS nodeSelector
nodeSelector:
  {{- toYaml . | nindent 2 }}
{{- end }}

env:
{{- range $key, $value := .Values.env }}   # loop over a map (or a list)
  - name: {{ $key }}
    value: {{ $value | quote }}
    # inside range, ".Release.Name" would FAIL: "." is now the current item
  - name: RELEASE
    value: {{ $.Release.Name }}            # "$" always means the top level
{{- end }}
```

| Rule | Why it bites |
| --- | --- |
| Inside `with` and `range`, **`.` changes** to the current item | `{{ .Release.Name }}` inside a loop errors with *"nil pointer evaluating interface {}.Release"*. Use `$.Release.Name`, and pass `$` to `include` inside loops |
| **Empty means false:** `false`, `0`, `""`, `nil`, an empty list or map | `{{ .Values.replicas \| default 3 }}` turns a deliberate `replicas: 0` into **3**. For numbers, test with `hasKey` or `kindIs` instead |
| **Unquoted versions in YAML are numbers** | `tag: 1.10` in a values file is the number **1.1**. Quote versions: `tag: "1.10"`, and use `\| quote` in templates |

### Two patterns every real chart uses

**1. Restart pods when their configuration changes (checksum annotation).** Kubernetes doesn't restart pods when a ConfigMap they read changes, and Helm doesn't either. A Deployment only rolls out when its **pod template** changes. So charts put a hash of the config **into** the pod template:

```yaml
spec:
  template:
    metadata:
      annotations:
        checksum/config: {{ include (print $.Template.BasePath "/configmap.yaml") . | sha256sum }}
```

Change the ConfigMap → its hash changes → the annotation changes → the pod template changes → new ReplicaSet → pods restart. Same config → same hash → no restart. Without it, "I upgraded the config but the app still shows the old value" is guaranteed.

The reverse surprise: the `helm create` chart puts the `helm.sh/chart: <name>-<version>` label **in the pod template**, so **bumping only the chart version restarts every pod**. Some teams keep that label off pod templates for this reason; either way, know which your chart does.

**2. Don't set fields another controller owns.** If an HPA manages replicas, the chart must not render `replicas:` (section 7 shows why). The `helm create` scaffold already does this: `{{- if not .Values.autoscaling.enabled }} replicas: … {{- end }}`.

### Other files and fields worth knowing

| Item | Purpose |
| --- | --- |
| `.helmignore` | Like `.gitignore`: files left out of `helm package` (editor backups, `.git`, CI files) |
| `kubeVersion: ">=1.28.0-0"` in `Chart.yaml` | Install refuses on clusters outside that range |
| `templates/tests/` | Pods annotated `helm.sh/hook: test`, run by `helm test` |
| `Chart.lock` | Exact dependency versions, written by `helm dependency update` |

**The most common beginner bug is whitespace.** YAML cares about indentation, and templates don't. `{{-` and `-}}` trim spaces and newlines, and `nindent N` puts a block at the right depth. When output looks wrong, render it with `helm template` and read it before you blame the cluster.

---

## 4. Values: where every setting comes from

Helm builds one big values tree, from lowest to highest priority:

```text
 lowest  ┌─ values.yaml inside the chart (defaults)
         ├─ parent chart's values for this sub-chart (for dependencies)
         ├─ -f / --values files, in the order given (later file wins)
 highest └─ --set, --set-string, --set-file, --set-json (later flag wins)
```

Three merge rules catch people out:

1. **Maps merge, lists don't.** If the default has `env: [A, B]` and your file has `env: [C]`, the result is `[C]`, not `[A, B, C]`.
2. **`null` deletes.** `--set resources=null` removes the default block entirely.
3. **`--set` always beats `-f`**, no matter which comes first on the command line.

### `--set` syntax, and its traps

| You want | Write |
| --- | --- |
| Nested key | `--set image.tag=2.1` |
| Several at once | `--set a=1,b=2` |
| List item | `--set ports[0].containerPort=8080` |
| A key that contains dots | `--set 'nodeSelector.kubernetes\.io/os=linux'` |
| Force text (not number or boolean) | `--set-string build=0123`, `--set-string enabled=true` |
| A whole file's content as a value | `--set-file config=./app.conf` |
| A JSON structure | `--set-json 'resources={"limits":{"cpu":"500m"}}'` |

`--set` turns `true`, `false`, `null` and whole numbers into those types. When the template expects text, use `--set-string`.

`values.schema.json`, if the chart has one, is checked **before** rendering. A wrong type ("replicas: two") fails early with a clear message instead of creating a broken object.

### The upgrade values trap

On `helm upgrade`:

- If you pass **no** values flags at all, Helm reuses the values from the last release.
- If you pass **any** `-f` or `--set`, Helm starts again from the **chart defaults** plus only what you passed this time. Values you set on an earlier upgrade quietly disappear.
- `--reuse-values` keeps the last release's values and adds yours on top. `--reset-values` forces chart defaults.

**Upgrading to a new chart version adds a second trap.** `--reuse-values` reuses the last release's values **together with the old chart's defaults**, so default values that the **new** chart version introduced are missing. The new templates can then fail with nil-pointer errors. Helm 3.14 and later have **`--reset-then-reuse-values`**: start from the new chart's defaults, put the last release's values on top, then your new overrides. For a chart-version upgrade, use that, or better, a complete values file. And remember that values only set things: **the chart version decides which objects exist**. Moving a release to a chart version without a template (even with `--reuse-values`) deletes that object, while its value quietly stays in the release.

**Habit that avoids the trap:** keep every environment's values in a file in Git and pass the whole file on every upgrade. Treat `--set` as something for experiments, not production. You can always see what a release really used with `helm get values <release>` (only what you set) or `helm get values <release> --all` (the full merged tree).

---

## 5. `helm install`, minute by minute

What happens when you run `helm install web ./web -n shop -f values-prod.yaml --wait`:

```text
 1. LOAD      read the chart (folder, .tgz, repo or oci://), check Chart.yaml
 2. DEPS      check charts/ has every dependency listed in Chart.lock
 3. VALUES    merge defaults → -f files → --set; validate against values.schema.json
 4. NAME      check no release called "web" already exists in namespace "shop"
 5. RENDER    run every template with .Values/.Release/.Chart/.Capabilities
              → one long YAML stream; NOTES.txt rendered separately
 6. PARSE     split into objects; separate hooks (annotated) from normal objects;
              sort normal objects by kind (namespaces, quotas, service accounts,
              secrets, config maps … services … deployments, jobs …)
 7. CHECK     ask the API which kinds exist; refuse if an object already exists
              and doesn't carry this release's ownership labels
 8. RECORD    write release Secret  sh.helm.release.v1.web.v1  status=pending-install
 9. HOOKS     run pre-install hooks (by weight), wait for each to finish
10. APPLY     send every object to the API server
              Helm 4: server-side apply (new installs)  ·  Helm 3: create
11. WAIT      (--wait) poll until objects are ready (Helm 4 uses kstatus rules:
              Deployment rolled out, pods ready, Jobs complete …) or --timeout
12. HOOKS     run post-install hooks
13. RECORD    update the release Secret: status=deployed (or failed)
14. NOTES     print NOTES.txt
```

Two things follow from this:

- **Steps 1–7 need no write access.** That's why `helm template` (steps 1–6, no cluster at all) and `helm lint` are your first debugging tools.
- **Step 8 happens before step 10.** If Helm is killed in between, the release is left in a `pending-*` state, and the next upgrade refuses to run (see section 11).

### `--wait` and failure

Without `--wait`, Helm marks the release `deployed` as soon as the API server **accepts** the objects, even if every pod then crashes. With `--wait`, Helm waits for readiness and marks the release `failed` on timeout. Helm 4 says **why** it is still waiting, using kstatus, for example `resource Deployment/shop/web not ready. status: InProgress, message: Updated: 1/2`, where Helm 3 only said `timed out waiting for the condition`.

Three facts about a failed upgrade that surprise people:

- **The objects were already sent.** Helm applies first and waits afterwards, so a failed revision usually leaves the cluster **half-changed**: some objects at the new version, some still rolling out.
- **The previous revision stays `deployed`.** Only a *successful* upgrade marks the old one `superseded`. So `helm history` can say revision 3 is deployed while revision 4's Service is what is actually in the cluster.
- **The app often keeps running anyway**, not thanks to Helm but because the Deployment's rolling update never removes old pods until new ones are ready.

A failed upgrade does **not** undo itself unless you ask. In Helm 4 that is `--rollback-on-failure` (called `--atomic` in Helm 3, which still works with a deprecation warning).

---

## 6. Where Helm keeps its memory: the release record

Every revision is stored as one **Secret** in the release's namespace:

```text
NAME                       TYPE                 
sh.helm.release.v1.web.v1  helm.sh/release.v1   ← revision 1 (superseded)
sh.helm.release.v1.web.v2  helm.sh/release.v1   ← revision 2 (superseded)
sh.helm.release.v1.web.v3  helm.sh/release.v1   ← revision 3 (deployed)
```

Labels on each Secret: `owner=helm`, `name=web`, `version=3`, `status=deployed`, and in Helm 4 also `modifiedAt` (a Unix timestamp of the last change). That's how `helm list` finds releases quickly without decoding anything.

Inside, the `release` key holds the **whole revision**: the chart (templates, defaults), the values you supplied, the rendered manifest, the hooks, status and timestamps. It is JSON, gzipped and base64-encoded by Helm, and then base64-encoded **again** because it sits in a Secret. So it takes two decodes:

```bash
oc get secret sh.helm.release.v1.web.v1 -o jsonpath='{.data.release}' \
  | base64 -d | base64 -d | gunzip | jq '{name, version, info: .info.status, config}'
```

| Fact | Why it matters |
| --- | --- |
| **Release records live in the app's namespace** | Anyone who can read Secrets there can read the full values, including any passwords passed as values |
| **One Secret per revision** | Long-lived releases pile up revisions. Limit with `--history-max` (default 10 on upgrades) or `HELM_MAX_HISTORY` |
| **Other storage drivers** | `HELM_DRIVER=configmap`, `memory` or `sql` exist. Secret is the default and the right choice almost everywhere |
| **`helm uninstall` deletes the records** | Unless you pass `--keep-history`, after which `helm history` still works and the name stays taken |
| **Deleting the Secrets by hand** | Makes Helm forget the release but leaves every object running. Useful only for disaster recovery |

### Release statuses

| Status | Meaning |
| --- | --- |
| `deployed` | The current, live revision |
| `superseded` | An older revision, replaced by a newer one |
| `failed` | The operation or `--wait` failed |
| `pending-install` / `pending-upgrade` / `pending-rollback` | An operation started and hasn't finished. Blocks new operations |
| `uninstalling` / `uninstalled` | Being removed / removed with `--keep-history` |

---

### The everyday commands, in the order you use them

| Goal | Command |
| --- | --- |
| Add / refresh a repository | `helm repo add myrepo https://charts.example.com` · `helm repo update` |
| Find charts and **all their versions** | `helm search repo myrepo/` · `helm search repo myrepo/web --versions` |
| Read a chart before installing | `helm show chart myrepo/web` · **`helm show values myrepo/web`** · `helm show readme myrepo/web` |
| Download and unpack it to read the templates | `helm pull myrepo/web --version 1.2.0 --untar` |
| Install a specific version into a new project | `helm install web myrepo/web --version 1.2.0 -f values.yaml -n shop --create-namespace` |
| Install or upgrade, whichever is needed (pipelines) | `helm upgrade --install web myrepo/web --version 1.3.0 -f values.yaml -n shop` |
| Preview without changing anything | `helm upgrade … --dry-run=client` (rendering only; a bare `--dry-run` is deprecated in Helm 4) · `--dry-run=server` (connects to the cluster) · add `--hide-secret` so Secrets aren't printed · `--debug` for full output |
| **Have the API server validate the upgrade** (catches immutable fields, which `--dry-run=server` did not) | `helm template web myrepo/web -f values.yaml --no-hooks --skip-tests \| oc apply --server-side --field-manager=helm --dry-run=server -f -` |
| See exactly what will change | `helm diff upgrade web myrepo/web -f values.yaml --no-hooks` (plugin; add `--three-way-merge` to compare with the live objects) |
| What is installed | `helm list` · `helm list -A` · `helm list -a` (include failed and uninstalled) · `helm list --pending` / `--failed` |
| One release in detail | `helm status web` · `helm history web` |
| What a revision used | `helm get values web [--all] [--revision N]` · `helm get manifest web` · `helm get hooks web` · `helm get notes web` · `helm get all web` |
| Go back | `helm rollback web <revision> --wait` |
| Remove | `helm uninstall web` · `--keep-history` to keep the records |

Facts about these commands that the lab proved:

- **A rollback never needs the repository.** Each release Secret holds the whole chart, so `helm rollback` works even after the repository is gone.
- **Helm records a revision on every `upgrade`, even when nothing changed.** The Deployment may do nothing, but history grows (and hooks run again). Keep `--history-max` (default 10).
- **Helm's `--dry-run=server` is not a guarantee.** In the lab it reported success for a change the real upgrade then rejected (`field is immutable`). For real validation, send the rendered manifests to the API server as a **server-side apply dry run with field manager `helm`** (table above). Use `--no-hooks --skip-tests` there: `helm template` renders hooks as ordinary objects with install-time values (revision 1), which produces false errors. And never pipe Helm output to plain `oc apply` **without** `--dry-run`: client-side apply would take over fields Helm owns.

Two notes for OpenShift: the `helm` binary Red Hat ships is downloadable from the web console's **Command line tools** page (it reports a Red Hat Go build in `helm version`), and the console's Helm view (under **Ecosystem › Helm** in recent versions) lists releases with their history and a rollback action.

---

## 7. How an upgrade changes live objects: three-way merge vs server-side apply

This is the deepest part of Helm, and the one that changed most in Helm 4.

### Helm 3: three-way merge (on the client)

Helm 3 looks at three versions of each object:

```text
   OLD manifest (last revision)   NEW manifest (rendered now)   LIVE object (in the cluster)
               └──────────────── compare ───────────────┘              │
                                    + correct anything in LIVE that differs from NEW
                                      for fields the chart sets
                                    = a patch, sent to the API server
```

Example: the chart says `replicas: 1`. Someone runs `oc scale --replicas=4`. Then `helm upgrade` with the same chart: Helm 3 notices that live (4) differs from new (1) and **sets it back to 1**. Helm wins, silently.

### Helm 4: server-side apply (on the API server)

With SSA, Helm sends the **full desired object** and says "I am field manager *X*, these are the fields I want". The API server:

- records **which manager owns each field** (visible in `metadata.managedFields`)
- updates fields Helm owns
- removes a field only if Helm owned it and stopped sending it
- leaves fields owned by **other** managers alone (an HPA's replica changes, a sidecar injected by a webhook, a label added by an operator)
- reports a **conflict** if Helm wants to set a field to a **different value** than another manager set, unless the apply is told to force. Same value from two managers is not a conflict: they simply share the field

**Why this is better:** it's the API server, not a client-side diff, that decides. Other controllers' fields stop getting wiped. Conflicts are named instead of being silently overwritten.

**The rules in Helm 4** (checked on Helm 4.1.1, section 12 steps 6, 9 and 10):
- **New installs** use server-side apply: the Deployment shows `manager: helm`, `operation: Apply`.
- **Upgrades and rollbacks** follow the release's previous method: `--server-side` defaults to **`auto`**, and also accepts `true` or `false`. A release created by Helm 3 stays on client-side apply until you pass `--server-side=true`.
- **Helm 4 does not force by default.** If someone ran `oc scale --replicas=4` and the chart says 2, the upgrade **fails**:
  ```text
  Apply failed with 1 conflict: conflict with "oc" with subresource "scale" using apps/v1: .spec.replicas
  ```
  The replicas stay at 4, and a `failed` revision is recorded.
- **`--force-conflicts`** makes Helm take the field back. The other manager loses it; if that was all it owned, its entry disappears from `managedFields`.

| Someone changed a field the chart sets | Helm 3 (three-way merge) | Helm 4 (server-side apply) |
| --- | --- | --- |
| Default upgrade | Silently puts the chart value back | **Stops** with a conflict naming the other manager and field |
| To make Helm win | Nothing needed | `--force-conflicts` |

**Why this matters in production:** a conflict blocks **the whole upgrade** (new image, new config, everything) until it is resolved. The usual cause isn't a person but a **controller** that writes the same field: an **HPA** changes `.spec.replicas` exactly like `oc scale`. Forcing then only starts a tug-of-war. The real fix is for the chart to **stop setting fields another controller owns**. That's why the standard `helm create` Deployment only renders `replicas:` when autoscaling is disabled.

**A practical consequence on OpenShift:** with SSA, `metadata.managedFields` tells you who changed a field: Helm, `oc`, the HPA, an operator or the console. When someone asks "who changed replicas?", that is where to look:

```bash
oc get deploy web -o yaml --show-managed-fields | grep -E 'manager:|operation:'
```

---

## 8. Ownership: how Helm knows an object is "its" object

Every object Helm creates gets:

```yaml
metadata:
  labels:
    app.kubernetes.io/managed-by: Helm
  annotations:
    meta.helm.sh/release-name: web
    meta.helm.sh/release-namespace: shop
```

These three are Helm's **ownership marks**. On install or upgrade, if a rendered object already exists in the cluster:

- **With matching marks** → Helm manages it.
- **Without them** → Helm stops with *"exists and cannot be imported into the current release: invalid ownership metadata"*. This protects objects someone else made.

To **adopt** an existing object on purpose, add the three marks to it, then upgrade. In Helm 4 that is only the first of **two gates**:

| Gate | Who checks | Failure message | Leaves a revision? | Fix |
| --- | --- | --- | --- | --- |
| 1. Ownership marks | Helm, before sending anything | `invalid ownership metadata`, listing each missing label/annotation and the value it must have | **No** | Add the label and two annotations |
| 2. Field ownership | The API server, during server-side apply | `conflict with "kubectl-create" … .data.mode` | **Yes**, `failed` | `--force-conflicts`, or make the values match first |

The field manager's name tells you **how** the object was changed: `oc create` records `kubectl-create`, `oc label` records `kubectl-label`, `oc annotate` records `kubectl-annotate` (oc reuses kubectl's code for these), while `oc scale` records `oc`. In Helm 3 only gate 1 existed. The lab walks through both.

Recent Helm versions (3.17 and later, and Helm 4) also have **`--take-ownership`**, which skips gate 1 and adopts matching objects without the marks. Check `helm upgrade --help`; gate 2 still applies.

### Two limits Helm can't work around

- **Immutable fields.** Some fields can't change after an object is created: a Deployment's `spec.selector`, a Service's `clusterIP`, most of a Job's pod template, a PVC's size downwards or its storage class. If a chart change touches one, the upgrade fails with *"field is immutable"*. The common cause is changing the chart's selector labels (for example via `nameOverride`). The fixes: don't change selector labels in a live chart; install under a new release name and move traffic; or `--force-replace` (Helm 4; `--force` in Helm 3), which **deletes and recreates** the object, with a short outage.
- **Release names** must be valid DNS names of at most **53 characters**, so that the objects Helm and charts create from them stay under Kubernetes' 63-character limits.

Two more annotations you'll meet:

| Annotation | Effect |
| --- | --- |
| `helm.sh/resource-policy: keep` | `helm uninstall` and upgrades that drop the object leave it in place. Common on PVCs and Secrets that hold data |
| `helm.sh/hook: …` | Makes the object a hook, not a normal release object (next section) |

**CRDs are special.** CRDs in the chart's `crds/` folder are installed on first install only. Helm **never upgrades or deletes** them, because deleting a CRD deletes every object of that type. Big operator charts usually ship CRDs as normal templates instead, and that has its own upgrade risks.

---

## 9. Hooks: work that runs at a moment in the life cycle

A hook is a normal object (usually a Job) with an annotation:

```yaml
metadata:
  annotations:
    "helm.sh/hook": pre-upgrade
    "helm.sh/hook-weight": "-5"                     # lower runs first
    "helm.sh/hook-delete-policy": before-hook-creation,hook-succeeded
```

| Hook | Runs | Typical use |
| --- | --- | --- |
| `pre-install` / `post-install` | Before / after the objects are created | Create a database schema; send a notification |
| `pre-upgrade` / `post-upgrade` | Around an upgrade | **Database migration before new pods start**; smoke test after |
| `pre-rollback` / `post-rollback` | Around a rollback | Restore data to match the old version |
| `pre-delete` / `post-delete` | Around uninstall | Take a final backup; deregister from an external system |
| `test` | Only on `helm test` | Check the app answers |

What to know:

- Helm **waits** for a hook Job to finish. A failing hook fails the whole operation.
- Hook objects are **not part of the release's objects**. Uninstalling won't delete them unless the delete policy does.
- `before-hook-creation` deletes the previous run's Job before creating a new one. Without it, the second upgrade fails with "already exists".
- `helm create` already includes one hook: `templates/tests/test-connection.yaml`, a `test` hook pod that runs only on `helm test`.
- A hook **Pod** created directly by Helm (like that test pod) shows Pod Security warnings in **your** terminal on OpenShift; pods created by a Deployment don't, because their warnings go to the controller. Set `securityContext` explicitly in charts (`allowPrivilegeEscalation: false`, `capabilities.drop: [ALL]`, `runAsNonRoot: true`, `seccompProfile: RuntimeDefault`) and the warnings disappear.
- In GitOps tools that render Helm (Argo CD), hooks are mapped to the tool's own sync phases. Their timing differs slightly from plain Helm.

---

## 10. Where charts come from: repositories and OCI registries

| Source | How it works | Commands |
| --- | --- | --- |
| **Classic chart repository** | A web server with an `index.yaml` listing charts and versions | `helm repo add`, `helm repo update`, `helm search repo`, `helm install x repo/chart --version 1.2.3` |
| **OCI registry** (Quay, Harbor, GHCR, Docker Hub) | The chart is stored as an OCI artifact, like an image | `helm registry login quay.io`, `helm push web-0.1.0.tgz oci://quay.io/<org>`, `helm install x oci://quay.io/<org>/web --version 0.1.0` |
| **Local folder or `.tgz`** | No server at all | `helm install x ./web`, `helm package ./web` |
| **Artifact Hub** | A search site for public charts | `helm search hub nginx` |

In an OCI registry, a chart is a manifest with a **Helm config blob** (`application/vnd.cncf.helm.config.v1+json`) and **one layer** holding the chart `.tgz` (`application/vnd.cncf.helm.chart.content.v1.tar+gzip`). The same registry, digests and access control as your images.

Helm 4 can install a chart **by digest** (`oci://…/web@sha256:…`) and refuses one whose digest doesn't match. Note that the digest `helm push` prints is the **manifest's** digest, not the `sha256sum` of your `.tgz` (that's the layer inside it). Registries like Quay usually create a pushed chart's repository as **private**, and Helm keeps its own login file (`~/.config/helm/registry/config.json`), separate from Podman's and skopeo's: tools that read the other file see you as logged out. That's the same "pin by digest" practice as for images. Note also that `helm registry login` now takes **only the host name** (`quay.io`), not a full URL.

### Charts inside charts: dependencies, `global`, umbrella charts

```yaml
# Chart.yaml (parent)
dependencies:
  - name: postgresql
    version: "15.2.1"
    repository: oci://registry.example.com/charts
    condition: postgresql.enabled     # install only when this value is true
    alias: db                         # refer to it as "db" in values
```

```yaml
# values.yaml (parent)
global:
  imageRegistry: registry.example.com # visible to the parent AND every subchart as .Values.global
db:                                   # values for the subchart go under its name (or alias)
  auth:
    database: shop
```

- A subchart **only sees its own section** plus `global`. It can't read the parent's other values.
- An **umbrella chart** is a parent that is mostly dependencies: one release installs a whole stack (app, database, cache).
- **Library charts** (`type: library`) provide shared `_helpers.tpl` snippets to many charts and install nothing themselves.
- `helm dependency update` downloads dependencies into `charts/` and writes `Chart.lock`; `helm dependency build` re-downloads exactly what `Chart.lock` says.

### Making your own chart repository

A classic repository is just files on any web server:

```bash
helm package web -d repo/              # repo/web-0.1.0.tgz
helm repo index repo/ --url https://charts.example.com
# upload repo/index.yaml and the .tgz files to the web server
```

`index.yaml` lists every chart, version, digest and download URL. Teams usually use **Quay, Harbor or GitHub Pages**; **ChartMuseum** is a small server built just for this. With OCI registries no index is needed at all.

### Trusting a chart: signatures and provenance

- **Classic signing:** `helm package --sign --key <name> --keyring <secret-keyring>` writes a `.prov` file next to the `.tgz`. Consumers check it with `helm verify web-0.1.0.tgz --keyring <public-keyring>`, or `helm install --verify`. It uses GPG keys.
- **OCI charts:** sign the chart's digest with **cosign** (Sigstore), the same as container images, and install **by digest** (Helm 4).
- A signature proves **who** published the chart. It says nothing about whether the images inside are safe: scan those separately.

### Third-party charts are a dependency: the Bitnami lesson (2025)

For years Bitnami was the default source of public Helm charts and images, and most tutorials used `bitnami/…`. In 2025, after Broadcom's acquisition, Bitnami stopped publishing new free images and charts to Docker Hub (from 28 August 2025), moved existing Debian-based images to an unmaintained `bitnamilegacy` repository, kept only a small set of free hardened images, and moved the full catalog to a paid offering (Bitnami Secure Images). The chart **source** stayed open on GitHub, and **Helm itself was not affected**: Bitnami charts were one vendor's charts, not part of Helm.

Teams that pulled `bitnami/*` directly from Docker Hub got image-pull errors and broken upgrades. The lessons apply to **any** outside publisher:

1. **Mirror what you depend on** (charts and their images) into your own registry, and install from there.
2. **Pin** chart versions and image digests; never track "latest".
3. **Know who maintains each chart** and what their terms are; have a fallback.
4. **Watch for deprecation notices** in the charts you use, the same way you watch RHSAs.

### Plugins

Plugins add commands to Helm (`helm plugin install <url>`, `helm plugin list`). Helm 4 has three plugin types (CLI, getter, post-renderer) and an optional WebAssembly runtime; older plugins keep working (they show as `APIVERSION legacy`).

**Helm 4 verifies plugins by default.** Installing from a plain Git URL fails with *"plugin source does not support verification"* until you add `--verify=false`. Think before you do: a plugin runs with your credentials and cluster access. Pin a version you have reviewed rather than whatever is "latest".

The ones you'll meet:

| Plugin | What it does |
| --- | --- |
| **helm-diff** | `helm diff upgrade web ./web -f values.yaml --no-hooks`: shows **exactly** what an upgrade would change, object by object. By default it compares the **last release's stored manifest** with the new one, so manual drift in the cluster is invisible; `--three-way-merge` compares with the live objects too. It shows changes, it doesn't validate them |
| **helm-secrets** | Keeps values files encrypted in Git (with SOPS) and decrypts them at install time |
| **helm-mapkubeapis** | Rewrites stored release manifests that use API versions the cluster no longer serves (see section 13) |
| **helm-unittest** | Unit tests for templates ("given these values, the Deployment has 3 replicas") |

### On OpenShift

- The **web console** lists Helm charts from configured repositories, installs them with a form built from the chart's values, and shows releases with their history and a rollback button.
- Administrators add chart repositories with the **`HelmChartRepository`** object (cluster-wide) or **`ProjectHelmChartRepository`** (one project). Red Hat's certified chart repository is configured by default.
- **Public charts often assume root.** They ask for a fixed UID or port 80. OpenShift's `restricted-v2` SCC runs pods as a random non-root UID, so those pods crash. The fix belongs in **values** (an image built for any UID, a port above 1024), **not** in granting `anyuid`.
- **Routes:** upstream charts usually create an `Ingress`. OpenShift's ingress controller turns an `Ingress` into a `Route` automatically. Charts written for OpenShift can create a `Route` directly when `.Capabilities.APIVersions.Has "route.openshift.io/v1"`.

---

## 11. OpenShift templates: the simpler, older cousin

Before Helm was common, OpenShift had its own way to package an app with settings: the **Template** object. You still meet templates on every OpenShift cluster (the `openshift` project ships ready-made ones such as `mysql-persistent`), in older company runbooks, and in the project-creation template that admins customise.

### What a template is

A template is **one object that contains a list of other objects, plus parameters**:

```yaml
apiVersion: template.openshift.io/v1
kind: Template
metadata:
  name: web-template
  annotations:
    description: "Simple web app with a generated admin password"
message: "Created ${NAME}. Admin password is in Secret ${NAME}-admin."
labels:
  template: web-template            # added to every object it creates
parameters:
  - name: NAME
    description: Name for every object
    required: true
  - name: REPLICAS
    value: "1"                      # default
  - name: ADMIN_PASSWORD
    generate: expression            # random value made at processing time
    from: "[a-zA-Z0-9]{16}"
objects:
  - apiVersion: v1
    kind: Secret
    metadata:
      name: ${NAME}-admin
      labels: { app: "${NAME}" }
    stringData:
      password: ${ADMIN_PASSWORD}
  - apiVersion: apps/v1
    kind: Deployment
    metadata:
      name: ${NAME}
      labels: { app: "${NAME}" }
    spec:
      replicas: ${{REPLICAS}}       # ${{ }} = insert as a number, not a string
      selector:
        matchLabels: { app: "${NAME}" }
      template:
        metadata:
          labels: { app: "${NAME}" }
        spec:
          containers:
            - name: web
              image: docker.io/nginxinc/nginx-unprivileged:stable
              ports:
                - containerPort: 8080
```

The substitution rules are deliberately simple:

| Syntax | Result |
| --- | --- |
| `${NAME}` | Replaced with the value, as a string |
| `${{REPLICAS}}` | Replaced **without quotes**, so numbers and booleans keep their type |
| `required: true` | Processing fails if no value is given |
| `value:` | The default |
| `generate: expression` + `from:` | A random value matching a simple pattern (`[a-zA-Z0-9]{16}`, `\w`, `\d`, `\a`, `\A`); handy for passwords |

There are **no ifs, no loops, no functions**. A template can't say "create a Route only in prod". That limit is the main reason Helm took over.

### Processing: what actually happens

```text
 1. You run  oc process -f web-template.yaml -p NAME=demo
 2. oc sends the template + parameters to the API server's
    processedtemplates endpoint (or does it in the client with --local)
 3. The server fills every ${…}, generates random values, adds the labels
 4. It returns a List of plain objects; NOTHING is created yet
 5. You pipe that List into  oc apply -f -   (or oc create -f -)
 6. From now on they are ordinary objects. The template is no longer involved
```

`oc new-app --template=…` does steps 1–5 in one command and prints the template's description, its `message`, and **every parameter value, generated passwords included**. Keep that out of CI logs.

Details that catch people out:

- **Every processing generates new random values.** Running the same `oc process … | oc apply` twice gives the Secret a **new password**; `oc diff` shows it as `password: '*** (before)'` → `'*** (after)'` (masked, but different). When updating, pass existing generated values back with `-p`. If a database was initialised with the first one, the app now has the wrong password. A template has no memory to prevent this.
- **Template-level `labels:` go on each object's metadata, not inside pod templates.** To select the pods, use a label you put in the pod template yourself.
- **`oc process` ignores `message:`**; only `oc new-app` shows it.
- **`oc delete all -l …` does not delete Secrets, ConfigMaps or PVCs**: `all` is a category of common workload kinds. Add them by name: `oc delete all,secret,pvc -l app=demo`. On OpenShift, `all` also expands to deprecated kinds such as DeploymentConfig, which is why it prints deprecation warnings.

### The commands you need

| Goal | Command |
| --- | --- |
| List templates shipped with the cluster | `oc get templates -n openshift` |
| See a template's parameters | `oc process --parameters -n openshift mysql-persistent` · `oc describe template mysql-persistent -n openshift` |
| Render a local file without creating anything | `oc process -f web-template.yaml -p NAME=demo` (add `--local` to skip the server) |
| Create from a local file | `oc process -f web-template.yaml -p NAME=demo \| oc apply -f -` |
| Store a template in your project | `oc create -f web-template.yaml` |
| Create from a stored template | `oc new-app --template=web-template -p NAME=demo2` · `oc process web-template -p NAME=demo2 \| oc apply -f -` |
| Use a template from the `openshift` project | `oc new-app --template=openshift/mysql-persistent -p MYSQL_USER=app …` |
| Many parameters | `--param-file=params.env` (lines of `NAME=value`) |
| **Preview a change before applying** | `oc process -f web-template.yaml -p NAME=demo -p REPLICAS=3 \| oc diff -f -` |
| See the stored template's YAML | `oc get template web-template -o yaml` |
| Remove everything it created | `oc delete all,secret,pvc -l app=demo` (the labels are your only handle) |

### Helm chart vs OpenShift template

| | OpenShift template | Helm chart |
| --- | --- | --- |
| Where it works | OpenShift only | Any Kubernetes |
| Logic | Parameter substitution only | Full template language: ifs, loops, functions, helpers |
| Memory after install | **None**: just plain objects | Release with numbered revisions |
| Upgrade | Re-process and `oc apply` by hand | `helm upgrade` |
| Rollback | None built in | `helm rollback` |
| Uninstall | Delete by label | `helm uninstall` |
| Random values (passwords) | Built in (`generate: expression`) | Sprig functions (`randAlphaNum`), but they change on every upgrade unless you take care |
| Distribution | A YAML file, or an object in a project | Repositories and OCI registries |
| Where you still see it | The `openshift` project's samples, older runbooks, **the project request template** | New apps, vendor software, GitOps |

### Where templates still matter: the project request template

When a user runs `oc new-project`, OpenShift creates the project **from a template**. Admins replace that template to give every new project a quota, limit range or default network policy:

```bash
oc adm create-bootstrap-project-template -o yaml > project-template.yaml
# edit: add ResourceQuota / LimitRange / NetworkPolicy objects under "objects:"
oc create -f project-template.yaml -n openshift-config
oc edit project.config.openshift.io/cluster
#   spec:
#     projectRequestTemplate:
#       name: project-request
```

This is a core admin task, and a common exam and interview topic.

### Are templates going away?

The **Template object itself is still part of OpenShift**. What Red Hat has stopped growing is the *collection of sample templates*. Starting with OpenShift 4.16, the Cluster Samples Operator that installs them into the `openshift` project is deprecated, and it no longer adds new templates or non-S2I image streams. On some clusters, such as disconnected ones, it starts as `Removed`, so the `openshift` project may have few or no templates. Check yours:

```bash
oc get configs.samples.operator.openshift.io cluster -o jsonpath='{.spec.managementState}{"\n"}'
oc get templates -n openshift --no-headers | wc -l   # count templates, not lines
```

**In practice:** learn templates well enough to use the shipped ones, read old ones and customise the project request template. Package new apps with Helm.

---

## 12. Try it yourself

Steps 1–12 and 16–21 run with Helm 4 against an OpenShift (or any Kubernetes) cluster where you can create a project; steps 1–3 need no cluster at all. Steps 13–15, 22 and 23 need OpenShift (templates are OpenShift-only). Steps 16 and 21 need internet access, and step 12 needs an account on an OCI registry such as Quay.

```bash
helm version                     # note the version: flags differ between 3 and 4
oc new-project ce010-helm
```

### Step 1 — Create a chart and look inside

```bash
helm create web
tree web
grep -E '^(apiVersion|name|version|appVersion|type)' web/Chart.yaml
grep -A3 '^image:' web/values.yaml
```

**Record:** the files `helm create` makes in your version, and the default `image.repository`, `image.tag` and `appVersion`.

### Step 2 — Render without a cluster

```bash
helm lint web
helm template demo web | head -40
helm template demo web --show-only templates/service.yaml
```

**Record:** the object names (`demo-web`): they come from the release name plus chart name, via `_helpers.tpl`.

### Step 3 — Prove the values order

```bash
cat > dev.yaml <<'EOF'
replicaCount: 2
EOF
helm template demo web -f dev.yaml                       --show-only templates/deployment.yaml | grep replicas
helm template demo web -f dev.yaml --set replicaCount=3  --show-only templates/deployment.yaml | grep replicas
helm template demo web --set replicaCount=3 -f dev.yaml  --show-only templates/deployment.yaml | grep replicas
```

**Expected:** 2, 3, 3. `--set` wins regardless of where it appears.

### Step 4 — Install with values that suit OpenShift

The default image expects root and port 80, which `restricted-v2` refuses. Use an image built for any UID, on port 8080:

```bash
cat > values-ocp.yaml <<'EOF'
image:
  repository: docker.io/nginxinc/nginx-unprivileged
  tag: stable
service:
  port: 8080
EOF
helm install web ./web -f values-ocp.yaml --wait --timeout 3m
helm list
oc get pods
```

### Step 5 — Find and decode Helm's memory

```bash
oc get secrets -l owner=helm --show-labels
oc get secret sh.helm.release.v1.web.v1 -o jsonpath='{.data.release}' \
  | base64 -d | base64 -d | gunzip | jq '{name, version, status: .info.status, config}'
oc get secret sh.helm.release.v1.web.v1 -o jsonpath='{.data.release}' \
  | base64 -d | base64 -d | gunzip | jq -r .manifest | head -30
```

**Record:** the Secret's labels, and that `config` holds only the values **you** supplied.

### Step 6 — See the ownership marks and the field managers

```bash
oc get deploy web -o jsonpath='{.metadata.labels.app\.kubernetes\.io/managed-by}{"\n"}{.metadata.annotations}{"\n"}'
oc get deploy web -o yaml --show-managed-fields | grep -E 'manager:|operation:'
```

**Record:** the manager name Helm uses, and whether the operation is `Apply` (server-side apply) or `Update`.

### Step 7 — Upgrade, history, rollback

```bash
helm upgrade web ./web -f values-ocp.yaml --set replicaCount=2 --wait
helm history web
helm rollback web 1 --wait
helm history web
oc get secrets -l owner=helm,name=web
```

**Expected:** a rollback creates a **new** revision (3) that copies revision 1. It doesn't delete revision 2.

### Step 8 — Fall into the values trap, on purpose

Upgrade passing **only** `--set`, without the values file:

```bash
helm upgrade web ./web --set replicaCount=2 --wait --timeout 90s
oc get pods
helm get values web
helm history web
oc get svc web -o jsonpath='{.spec.ports[0].port}{"\n"}'
```

**Expected if section 4 is right:** the values shrink to just `replicaCount: 2`, the image goes back to the chart default (root-expecting nginx), the new pod crash-loops, and the upgrade fails on timeout. Check the bad pod's log, then fix forward with the full values:

```bash
oc logs <crashing-pod> | tail -3
helm upgrade web ./web -f values-ocp.yaml --set replicaCount=2 --wait
helm history web
oc get rs -l app.kubernetes.io/instance=web
```

**Record:** which revision stays `deployed` after the failure, the Service port while the release is `failed`, and which ReplicaSet the fix uses.

### Step 9 — Drift: who wins, Helm or a manual change?

```bash
oc scale deploy web --replicas=4
oc get deploy web -o yaml --show-managed-fields | grep -B1 -A3 'manager:' | head -40
helm upgrade web ./web -f values-ocp.yaml --set replicaCount=2 --wait
oc get deploy web -o jsonpath='{.spec.replicas}{"\n"}'
helm upgrade --help | grep -iE 'server-side|conflict'
```

Then resolve it and look at the managers again:

```bash
helm history web | tail -3
helm upgrade web ./web -f values-ocp.yaml --set replicaCount=2 --wait --force-conflicts
oc get deploy web -o jsonpath='{.spec.replicas}{"\n"}'
oc get deploy web -o yaml --show-managed-fields | grep -E 'manager:|subresource:'
```

**Record:** the replicas after the first upgrade, the exact conflict message, the flags `--help` shows, and which managers remain after `--force-conflicts`.

### Step 10 — Adopt an object Helm didn't create

```bash
oc create configmap web-extra --from-literal=mode=manual
cat > web/templates/extra.yaml <<'EOF'
apiVersion: v1
kind: ConfigMap
metadata:
  name: web-extra
data:
  mode: helm
EOF
helm upgrade web ./web -f values-ocp.yaml --set replicaCount=2 --wait      # gate 1
oc label configmap web-extra app.kubernetes.io/managed-by=Helm
oc annotate configmap web-extra meta.helm.sh/release-name=web meta.helm.sh/release-namespace=ce010-helm
helm upgrade web ./web -f values-ocp.yaml --set replicaCount=2 --wait      # gate 2
oc get configmap web-extra -o jsonpath='{.data.mode}{"\n"}'
helm history web | tail -4
helm upgrade web ./web -f values-ocp.yaml --set replicaCount=2 --wait --force-conflicts
oc get configmap web-extra -o jsonpath='{.data.mode}{"\n"}'
oc get configmap web-extra -o yaml --show-managed-fields | sed -n '/managedFields/,/name: web-extra/p'
```

**Record:** both error messages, which failure left a revision in history, and which manager owns which field at the end.

### Step 11 — A hook that runs on every upgrade, and the built-in test

```bash
cat > web/templates/hook-job.yaml <<'EOF'
apiVersion: batch/v1
kind: Job
metadata:
  name: {{ .Release.Name }}-post-upgrade
  annotations:
    "helm.sh/hook": post-install,post-upgrade
    "helm.sh/hook-delete-policy": before-hook-creation
spec:
  backoffLimit: 0
  template:
    spec:
      restartPolicy: Never
      containers:
        - name: say
          image: registry.access.redhat.com/ubi9/ubi-minimal
          command: ["sh", "-c", "echo release={{ .Release.Name }} revision={{ .Release.Revision }}"]
EOF
helm upgrade web ./web -f values-ocp.yaml --set replicaCount=2 --wait
oc logs job/web-post-upgrade
helm get hooks web | head -20
oc get job web-post-upgrade -o jsonpath='{.metadata.creationTimestamp}{"\n"}'
helm upgrade web ./web -f values-ocp.yaml --set replicaCount=2 --wait
oc get job web-post-upgrade -o jsonpath='{.metadata.creationTimestamp}{"\n"}'
oc logs job/web-post-upgrade
helm test web
```

**Record:** the revision each Job run prints, whether the Job was replaced, and the result (and any warning) of `helm test`.

### Step 12 — Package and push to an OCI registry

```bash
helm package web                                   # web-<version>.tgz
helm registry login quay.io -u <your-quay-login>   # host name only in Helm 4; password typed at the prompt
helm push web-0.2.0.tgz oci://quay.io/<your-user>  # prints the pushed reference and its Digest
helm show chart oci://quay.io/<your-user>/web --version 0.2.0
mkdir -p /tmp/ocitest                              # -d does not create the folder
helm pull oci://quay.io/<your-user>/web --version 0.2.0 -d /tmp/ocitest && ls -l /tmp/ocitest
DIGEST=sha256:<digest printed by helm push>
helm template demo oci://quay.io/<your-user>/web@$DIGEST | head -5          # install by digest
helm template demo oci://quay.io/<your-user>/web@sha256:$(printf '0%.0s' {1..64}) 2>&1 | tail -2
sha256sum web-0.2.0.tgz                                                     # same as the digest?
skopeo inspect --raw --authfile ~/.config/helm/registry/config.json \
  docker://quay.io/<your-user>/web:0.2.0 | python3 -m json.tool | grep -i mediatype
helm registry logout quay.io                       # don't leave credentials on a shared terminal
rm -rf /tmp/ocitest
```

(Replace the `<…>` parts before running: typed literally, Bash reads `<` and `>` as redirection.)

**Record:** what the push prints, the repository's visibility on Quay, the media types, and whether the `.tgz` checksum equals the pushed digest.

### Step 13 — An OpenShift template: render, create, inspect

Save the `web-template` from section 11 as `web-template.yaml`, then:

```bash
oc process --parameters -f web-template.yaml
oc process -f web-template.yaml -p NAME=tdemo                     # render only: nothing created
oc process -f web-template.yaml -p NAME=tdemo | oc get -f - 2>&1 | head -3   # proves nothing exists yet
oc process -f web-template.yaml -p NAME=tdemo | oc apply -f -
oc get deploy,secret -l app=tdemo --show-labels
oc get secret tdemo-admin -o jsonpath='{.data.password}' | base64 -d; echo
```

**Record:** the password printed by the render-only run and the one stored in the Secret (are they the same?), and which objects carry the `template=web-template` label (check the pod template too).

### Step 14 — Store the template and use `oc new-app`

```bash
oc create -f web-template.yaml
oc get templates
oc new-app --template=web-template -p NAME=tdemo2 -p REPLICAS=2
oc get deploy tdemo2 -o jsonpath='{.spec.replicas}{"\n"}'          # 2, a number thanks to ${{REPLICAS}}
oc new-app --template=web-template                                  # no NAME, on purpose
```

**Record:** the message `oc new-app` printed, and what happens if you leave out `-p NAME=…` (it's `required`).

### Step 15 — The template has no memory

```bash
oc get secret tdemo-admin -o jsonpath='{.data.password}' | base64 -d; echo
oc process -f web-template.yaml -p NAME=tdemo | oc apply -f -     # run again
oc get secret tdemo-admin -o jsonpath='{.data.password}' | base64 -d; echo
oc get templates -n openshift | head
oc get configs.samples.operator.openshift.io cluster -o jsonpath='{.spec.managementState}{"\n"}'
oc delete all,secret -l template=web-template
```

**Record:** whether the password **changed** on the second run (a new random value was generated and applied over the old one), how many templates the `openshift` project has, and the Samples Operator's state. Compare with Helm: nothing recorded this as a "revision", and there is no rollback.

### Step 16 — Explore a real chart repository (EX280 workflow)

Red Hat's certified chart repository is the one the OpenShift console uses. Pick a chart name from the search and put it in a variable (don't type `<…>` placeholders: Bash reads `<` and `>` as redirection):

```bash
helm repo add openshift-helm-charts https://charts.openshift.io/
helm repo update
helm search repo openshift-helm-charts | head -15
CHART=backstage
helm search repo openshift-helm-charts/$CHART --versions | head -5
helm show chart  openshift-helm-charts/$CHART
helm show values openshift-helm-charts/$CHART | head -40
helm pull openshift-helm-charts/$CHART --untar && ls $CHART/
grep -rn -E 'securityContext|runAsUser' $CHART/templates $CHART/values.yaml | head
cat $CHART/Chart.lock
grep -E '^(name|type|version):' $CHART/charts/common/Chart.yaml
```

**Record:** versions, dependencies (and where they come from), `global` values, the subchart alias, when the dependencies were locked, and whether the templates set `securityContext`.

### Step 17 — Build your own repository and upgrade to a new chart version

This is the exam pattern: a repository, a release at one chart version, an upgrade to the next.

```bash
which python3                                   # needed for the small web server
mkdir -p ~/myrepo
helm package web -d ~/myrepo                    # web-0.1.0.tgz
sed -i 's/^version: 0.1.0/version: 0.2.0/' web/Chart.yaml
helm package web -d ~/myrepo                    # web-0.2.0.tgz
helm repo index ~/myrepo --url http://127.0.0.1:8879
head -25 ~/myrepo/index.yaml
nohup python3 -m http.server 8879 --bind 127.0.0.1 --directory ~/myrepo >/tmp/repo.log 2>&1 & echo $! > /tmp/repo.pid
sleep 2                                         # give the server time to open the port
curl -s http://127.0.0.1:8879/index.yaml | head -3
helm repo add myrepo http://127.0.0.1:8879
helm search repo myrepo/web --versions
helm upgrade web myrepo/web --version 0.2.0 -f values-ocp.yaml --set replicaCount=2 --wait
helm history web | tail -2
helm upgrade --help | grep -E 'reuse-values|reset-values|reset-then-reuse|take-ownership'
kill "$(cat /tmp/repo.pid)"
```

**Record:** what `index.yaml` holds for each version (digest, URL), the CHART column before and after the upgrade, and which of the four flags your Helm has.

### Step 18 — Config changed, pods didn't: then fix it with a checksum

Add a ConfigMap to the chart:

```bash
cat > web/templates/configmap.yaml <<'EOF'
apiVersion: v1
kind: ConfigMap
metadata:
  name: {{ include "web.fullname" . }}-config
data:
  message: {{ .Values.message | default "hello" | quote }}
EOF
helm upgrade web ./web -f values-ocp.yaml --set replicaCount=2 --set message=v1 --wait
oc get pods -l app.kubernetes.io/instance=web -o name
helm upgrade web ./web -f values-ocp.yaml --set replicaCount=2 --set message=v2 --wait
oc get pods -l app.kubernetes.io/instance=web -o name           # same pod names?
```

Now replace the pod template's annotations block in `web/templates/deployment.yaml` (by hand, or with the Python snippet below):

```yaml
      {{- with .Values.podAnnotations }}
      annotations:
        {{- toYaml . | nindent 8 }}
      {{- end }}
```

with:

```yaml
      annotations:
        checksum/config: {{ include (print $.Template.BasePath "/configmap.yaml") . | sha256sum }}
        {{- with .Values.podAnnotations }}
        {{- toYaml . | nindent 8 }}
        {{- end }}
```

```bash
python3 - <<'EOF'
p='web/templates/deployment.yaml'; s=open(p).read()
old='''      {{- with .Values.podAnnotations }}
      annotations:
        {{- toYaml . | nindent 8 }}
      {{- end }}'''
new='''      annotations:
        checksum/config: {{ include (print $.Template.BasePath "/configmap.yaml") . | sha256sum }}
        {{- with .Values.podAnnotations }}
        {{- toYaml . | nindent 8 }}
        {{- end }}'''
print('found' if old in s else 'NOT FOUND')
open(p,'w').write(s.replace(old,new))
EOF
helm template web ./web --set message=v3 --show-only templates/deployment.yaml | grep checksum
helm upgrade web ./web -f values-ocp.yaml --set replicaCount=2 --set message=v3 --wait
oc get pods -l app.kubernetes.io/instance=web -o name
```

That restart had two causes (new annotation **and** new message). Prove the checksum alone does it:

```bash
helm upgrade web ./web -f values-ocp.yaml --set replicaCount=2 --set message=v4 --wait   # config changed
oc get pods -l app.kubernetes.io/instance=web -o name
oc get deploy web -o jsonpath='{.spec.template.metadata.annotations.checksum/config}{"\n"}'
helm upgrade web ./web -f values-ocp.yaml --set replicaCount=2 --set message=v4 --wait   # nothing changed
oc get pods -l app.kubernetes.io/instance=web -o name
oc get deploy web -o jsonpath='{.spec.template.metadata.annotations.checksum/config}{"\n"}'
```

**Record:** pod names after each upgrade, and whether the two checksums match.

### Step 19 — An immutable field

Change the selector labels without changing object names:

```bash
helm upgrade web ./web -f values-ocp.yaml --set replicaCount=2 --set message=v3 \
  --set fullnameOverride=web --set nameOverride=web2 --wait --timeout 60s
helm history web | tail -2
oc get deploy web -o jsonpath='{.spec.selector.matchLabels}{"\n"}'
oc get svc web -o jsonpath='{.spec.selector}{"\n"}'
oc get endpointslices -l kubernetes.io/service-name=web -o jsonpath='{.items[*].endpoints[*].addresses}{"\n"}'
```

Then put it back, with the normal labels:

```bash
helm upgrade web ./web -f values-ocp.yaml --set replicaCount=2 --set message=v3 --wait
oc get endpointslices -l kubernetes.io/service-name=web -o jsonpath='{.items[*].endpoints[*].addresses}{"\n"}'
```

**Record:** the exact error, which revision failed, and whether the Deployment changed. Also check the **Service**: Helm applies Services before Deployments, so if the Service's selector changed to the new labels while the Deployment kept the old ones, the Service has **no endpoints**: an outage caused by a failed upgrade. (Don't fix it with `--force-replace` on a shared cluster: it deletes and recreates the Deployment.)

### Step 20 — Which preview catches what?

```bash
# 1. Helm's client dry run (note: a bare --dry-run is deprecated in Helm 4)
helm upgrade web ./web -f values-ocp.yaml --set replicaCount=3 --set message=v5 --dry-run=client | head -25
helm history web | tail -1                                       # any new revision?

# 2. Plain oc apply dry run of the rendered YAML (client-side apply)
helm template web ./web -f values-ocp.yaml --set replicaCount=3 --set message=v5 \
  | oc apply --dry-run=server -f - | head

# 3. Helm's server dry run, with Step 19's bad selector change
helm upgrade web ./web -f values-ocp.yaml --set replicaCount=2 --set message=v4 \
  --set fullnameOverride=web --set nameOverride=web2 --dry-run=server --hide-secret 2>&1 | tail -5

# 4. Server-side apply dry run as field manager "helm", without hooks and tests
helm template --help | grep -E 'no-hooks|skip-tests'
helm template web ./web -f values-ocp.yaml --set replicaCount=2 --set message=v4 \
  --set fullnameOverride=web --set nameOverride=web2 --no-hooks --skip-tests \
  | oc apply --server-side --field-manager=helm --dry-run=server -f - 2>&1 | tail -4

helm upgrade --help | grep -A3 -- '--dry-run'
```

**Record:** for each preview, whether it stored anything, what warnings it gave, and whether it caught the immutable selector.

### Step 21 — See an upgrade before it happens: helm-diff (optional, needs GitHub access)

```bash
helm plugin install https://github.com/databus23/helm-diff                   # expect a verification error on Helm 4
helm plugin install https://github.com/databus23/helm-diff --verify=false
helm plugin list
helm diff upgrade web ./web -f values-ocp.yaml --set replicaCount=3 --set message=v4
helm diff upgrade --help | grep -i -E 'hook|three-way'
helm diff upgrade web ./web -f values-ocp.yaml --set replicaCount=3 --set message=v4 --no-hooks
```

**Record:** whether the plugin installed on Helm 4 (and any message about verification), and what the diff shows.

### Step 22 — Preview a template change with `oc diff`

```bash
oc process -f web-template.yaml -p NAME=tdemo | oc apply -f -
oc process -f web-template.yaml -p NAME=tdemo -p REPLICAS=3 | oc diff -f -
oc delete all,secret -l template=web-template
```

**Record:** everything `oc diff` reports. Is the replica count the **only** difference?

### Step 23 — Exam drill: a shipped template with a parameter file, and `--reuse-values` across chart versions

```bash
# A template from the openshift project, parameters from a file
oc process --parameters mysql-persistent -n openshift | head
printf 'MYSQL_USER=dev\nMYSQL_PASSWORD=redhat\nMYSQL_DATABASE=items\n' > params.env
oc process mysql-persistent -n openshift --param-file=params.env | oc apply -f -
oc get all,secret,pvc -l template=mysql-persistent-template
oc get storageclass
oc delete all,secret,pvc -l template=mysql-persistent-template

# Move the release to another chart version, keeping the values
nohup python3 -m http.server 8879 --bind 127.0.0.1 --directory ~/myrepo >/tmp/repo.log 2>&1 & echo $! > /tmp/repo.pid; sleep 2
helm upgrade web myrepo/web --version 0.1.0 --reuse-values --wait
helm history web | tail -2
helm get values web
oc get configmap web-config
oc get deploy web -o jsonpath='{.spec.template.metadata.annotations}{"\n"}'
kill "$(cat /tmp/repo.pid)"
```

**Record:** which parameters the shipped template generates, which kind of workload it creates, the PVC's state, and what happened to the objects and values when the chart version changed.

### Clean up

```bash
oc delete pod web-test-connection --ignore-not-found   # helm test pods are left behind
helm uninstall web
oc get secrets -l owner=helm          # gone
oc get configmap web-extra            # gone: it was adopted into the release
helm repo remove myrepo               # keep openshift-helm-charts if you use it elsewhere
helm plugin uninstall diff 2>/dev/null
rm -rf ~/myrepo ~/backstage /tmp/repo.pid /tmp/repo.log
oc delete project ce010-helm
```

If you pushed in step 12, delete the `web` repository on Quay too, unless you want to keep it.

### My lab results

**Environment:** 23 December 2026 · shared lab OpenShift **4.19** (Kubernetes 1.32, from the kubelet's `kube-probe/1.32` user agent) · Helm **4.1.1** (Go 1.25.5, client built against Kubernetes 1.35) · project `ce010-helm`. Steps 12 and 16–23 were run the same afternoon.

| Step | Result |
| --- | --- |
| 1 | `helm create` gave `Chart.yaml`, `values.yaml`, `charts/`, `templates/` (plus a hidden `.helmignore`). `apiVersion: v2`, `type: application`, `version: 0.1.0`, `appVersion: "1.16.0"`; image `nginx` with `tag: ""`, so the template falls back to `nginx:1.16.0`. `helm lint`: 0 failed, only `[INFO] icon is recommended`. (Running the commands from inside `web/` fails with `stat web/Chart.yaml: no such file`: Helm needs the path to the folder holding `Chart.yaml`.) |
| 2 | Objects named `demo-web` (release + chart). Release `web` + chart `web` gives just `web` (the `fullname` helper avoids `web-web`). Output sorted ServiceAccount → Service → Deployment, not by file name. Service `port: 80` → `targetPort: http` (a named port). `managed-by: Helm` label present from the chart's helper; no `meta.helm.sh/*` annotations in `helm template` output |
| 3 | `replicas` 2, 3, 3: `--set` beats `-f` even when typed first |
| 4 | `STATUS: deployed`, `REVISION: 1`, pod `1/1 Running`. `helm list` still says `APP VERSION 1.16.0` although the pod runs `nginx-unprivileged:stable`: `appVersion` is only a label |
| 5 | One Secret `sh.helm.release.v1.web.v1`, type `helm.sh/release.v1`, labels `modifiedAt=1798016053` (= 09:54 CET, the deploy time), `name=web`, `owner=helm`, `status=deployed`, `version=1`. Decoded `config` held only the supplied values (image, service); `manifest` was the full rendered YAML |
| 6 | Deployment carried `managed-by: Helm` and both `meta.helm.sh/*` annotations. Managers: `helm` / **`Apply`** (server-side apply) and `kube-controller-manager` / `Update` (status, rollout revision annotation) |
| 7 | Upgrade → revision 2; rollback → **revision 3, "Rollback to 1"**; revisions 1 and 2 `superseded`; three Secrets. Revision 3's values had no `replicaCount`, so replicas went back to 1 |
| 8 | Values shrank to `replicaCount: 2`. Upgrade failed after 90 s: `resource Deployment/ce010-helm/web not ready. status: InProgress, message: Updated: 1/2`. New pod `CrashLoopBackOff` (`mkdir() "/var/cache/nginx/client_temp" failed (13: Permission denied)`); old ReplicaSet scaled to **2** and kept serving. History: revision 4 `failed`, revision **3 still `deployed`**, yet the Service was already on port **80** (revision 4's). Forward fix → revision 5 `deployed`; the Deployment **reused** the original ReplicaSet (same pod template hash) and scaled the bad one to 0 |
| 9 | After `oc scale --replicas=4`, `f:replicas` was owned by `manager: oc, subresource: scale`. Upgrade **failed**: `Apply failed with 1 conflict: conflict with "oc" with subresource "scale" using apps/v1: .spec.replicas`; replicas stayed **4**; revision 6 `failed`. `--help` shows `--force-conflicts` and `--server-side` (`true`/`false`/`auto`, default `auto`). With `--force-conflicts` → revision 7, replicas 2, and the `oc` manager entry was gone |
| 10 | Gate 1: `invalid ownership metadata`, listing the missing label and both annotations with their required values; **no revision recorded**. Gate 2 after adding them: `conflict with "kubectl-create" using v1: .data.mode`; `mode` stayed `manual`; revision 8 `failed`. With `--force-conflicts` → revision 9, `mode=helm`. Final owners: `helm` (mode + marks), `kubectl-label` / `kubectl-annotate` (sharing the marks, same values), `kubectl-create` (only the empty `data` map) |
| 11 | Hook printed `release=web revision=10`, then `revision=11` on the next upgrade; Job creation time changed from 09:10:41Z to 09:11:30Z, so `before-hook-creation` replaced it. `helm get hooks` also listed the chart's own `test` hook. `helm test web`: **Succeeded**, with a Pod Security `would violate PodSecurity "restricted:latest"` **warning** (warn only; the SCC admitted it) |
| 12 | `helm registry login quay.io` accepted the Quay e-mail login. `helm push` → `Pushed: quay.io/nookireddi_dileep/web:0.2.0` and **`Digest: sha256:4a0a1a6b…`** (no index, no `repo add`). Every OCI command printed Helm's note that the reference *"contains an underscore"*: triggered by the underscore in the **account name**; it only matters for versions containing `+`. `helm pull -d /tmp/ocitest` failed until the folder existed. Install by digest worked (`Pulled: …/web@sha256:4a0a…`); an all-zeros digest gave `failed to perform "FetchReference" … not found`. `sha256sum web-0.2.0.tgz` = `a2ff7723…`, **not** `4a0a1a6b…`: the pushed digest is the **manifest's**, the `.tgz` is a layer inside it. Quay created the repository **private**: `skopeo inspect` returned `unauthorized` until given Helm's credential file with `--authfile` (Helm and skopeo/Podman keep separate login files). Media types: config `application/vnd.cncf.helm.config.v1+json`, layer `application/vnd.cncf.helm.chart.content.v1.tar+gzip`. Logged out afterwards |
| 13 | `--parameters` showed NAME (no default), REPLICAS `1`, ADMIN_PASSWORD `expression [a-zA-Z0-9]{16}`. `oc process` alone printed a `List` and created nothing. The render-only run generated password `8TJ5…`, the applied run `82yc…`: **each processing generates a new value**. `replicas: 1` came out as a number. `template=web-template` label on the Secret and Deployment, not on the pod template |
| 14 | `oc get templates`: `PARAMETERS 3 (1 blank)`. `oc new-app` printed the description, the `message` and every parameter, **including the generated password**; replicas 2. Without NAME: `Template … is invalid: … parameter NAME is required and must be specified`, nothing created |
| 15 | Re-running the template changed the Secret's password (`secret configured`, `deployment unchanged`). `openshift` project: **128** templates; Samples Operator **`Managed`** on this 4.19 cluster. `oc delete all,secret -l template=web-template` removed everything, with deprecation warnings for DeploymentConfig and a KubeVirt kind |
| 16 | `openshift-helm-charts` was already added on this account. `backstage`: versions 2.4.0, 2.2.0, 2.1.0, 2.0.3, empty APP VERSION. Dependencies: Bitnami's `common` (**`type: library`**, from `https://charts.bitnami.com/bitnami`) and the upstream `backstage` chart under **`alias: upstream`** (so its values sit under `upstream:`). `global.clusterRouterBase` / `global.host`; values containing `{{ include … }}` (rendered with `tpl`); `kubeVersion: '>= 1.19.0-0'`; `values.schema.json`; image `tag: latest`; DB password from a `secretKeyRef`; one `securityContext` in values, none in templates. `Chart.lock` generated **2023-08-29**: the newest certified version bundles dependencies over three years old, one from Bitnami. (Typing the `<chart-you-picked>` placeholder literally gives Bash redirection errors.) |
| 17 | `python3` present. Packaged 0.1.0 and 0.2.0; `index.yaml` lists both, newest first, each with a SHA-256 `digest`, `urls` and `created`. First `helm repo add` failed: `dial tcp [::1]:8879: connect: connection refused` (server not up yet, and `localhost` resolved to IPv6). With `--bind 127.0.0.1`, URLs on 127.0.0.1 and `sleep 2`: repo added, `search --versions` showed both, upgrade → revision 12 with CHART **`web-0.1.0` → `web-0.2.0`**, APP VERSION still 1.16.0. `--help` lists `--reuse-values`, `--reset-values`, `--reset-then-reuse-values` and `--take-ownership` |
| 18 | Without checksum: `message` v1 → v2 (revisions 13, 14), ConfigMap showed `v2`, **same pods**. Pod label `helm.sh/chart: web-0.2.0` showed the chart-version bump in step 17 had already restarted pods (ReplicaSet `6449994bb9`). Checksum added + v3 (rev 15): new pods (`7c56c97b8d`). v3 → v4 (rev 16): checksum `52786ffd…`, **new pods** (`65cf9cd84f`). v4 → v4 (rev 17): **same checksum, same pods**, yet Helm still recorded a revision. `web-test-connection` pod from `helm test` left behind |
| 19 | Immediate failure (rev 18): `Deployment.apps "web" is invalid: spec.selector: … field is immutable`. Deployment selector stayed `name: web`, but the **Service selector changed to `name: web2`** and its endpoints were **empty: an outage** while history still showed revision 17 `deployed`. Forward fix (rev 19) restored the selector and two endpoints (`10.129.1.178`, `10.128.1.164`, on two nodes) |
| 20 | (1) Bare `--dry-run` → `level=WARN … deprecated … use '--dry-run=client'`; output said `REVISION: 20`, `pending-upgrade`, "Dry run complete", but history stayed at 19. (2) `helm template \| oc apply --dry-run=server`: a `last-applied-configuration` warning on every Helm-owned object, and a **false** `Job "web-post-upgrade" … field is immutable` because the hook was rendered as a normal object with `revision=1`. (3) Helm's `--dry-run=server` with the bad selector: **no error**, NOTES rendered with `web2`; no revision, Service untouched. (4) `--no-hooks --skip-tests` + `oc apply --server-side --field-manager=helm --dry-run=server`: ConfigMaps and **Service applied (dry run)**, then `The Deployment "web" is invalid: spec.selector … field is immutable`: **caught**, and showed the Service would have changed. `--help`: `--dry-run` = `none` (default), `client`, `server`; `--hide-secret`; `--history-max` default 10; `--force-replace` |
| 21 | Without the flag: `plugin source does not support verification. Use --verify=false to skip verification`, nothing installed. With `--verify=false`: `WARNING: Skipping plugin signature verification`, downloaded `releases/latest`, installed **diff 3.15.16**, `TYPE cli/v1`, `APIVERSION legacy`, `PROVENANCE unknown`. `helm diff upgrade` (replicas 2 → 3): Deployment `replicas: 2` → `3`, checksum unchanged, plus a **noise** diff on the hook Job (`revision=19` → `revision=1`). With `--no-hooks`: only `replicas: 2 → 3`. Help shows `--include-tests` and `--three-way-merge-mode` (`auto`, `server`, `client`) |
| 22 | `oc diff` showed `replicas: 1 → 3`, `generation: 1 → 2`, and **`password: '*** (before)'` → `'*** (after)'`**: re-processing would have rotated the password. The live Deployment carries `kubectl.kubernetes.io/last-applied-configuration` (client-side `oc apply`) |
| 23 | `mysql-persistent` parameters: `MYSQL_USER` (generated `user[A-Z0-9]{3}`), `MYSQL_PASSWORD` and `MYSQL_ROOT_PASSWORD` (generated, 16 characters), `MYSQL_DATABASE` (`sampledb`), `MEMORY_LIMIT`, `VOLUME_CAPACITY`, `MYSQL_VERSION` (`8.0-el8`) and more; `params.env` overrode user, password and database. Created `secret/mysql` (4 keys), `service/mysql`, a **DeploymentConfig** (with deprecation warnings: the shipped template still uses it) and `pvc/mysql`, which stayed **`Pending` with no storage class**: no default StorageClass on this cluster, so the database could never start. Label `template=mysql-persistent-template` found and removed everything. `helm upgrade --version 0.1.0 --reuse-values` → revision 20, CHART `web-0.1.0` (a downgrade is allowed); `helm get values` still showed `message: v4`, but `configmap "web-config"` was **deleted** and the checksum annotation **removed**, because chart 0.1.0 was packaged before step 18. Values decide settings; the chart version decides which objects exist |

---

## 13. Break and fix

| Symptom | Cause | First checks | Fix |
| --- | --- | --- | --- |
| `another operation (install/upgrade/rollback) is in progress` | The last operation was interrupted; a release Secret is stuck in `pending-*` | `helm history <rel>`; `oc get secret -l owner=helm,name=<rel> --show-labels` | `helm rollback <rel> <last-good>`. If rollback is also blocked, delete only the **pending** revision's Secret, then roll back |
| `exists and cannot be imported into the current release: invalid ownership metadata` | The object was created outside Helm, or by another release | `oc get <kind> <name> -o yaml` labels and annotations | Adopt it (three ownership marks) or rename the object in the chart |
| `UPGRADE FAILED … context deadline exceeded` | `--wait` timed out: pods not ready | `oc get pods`, `oc describe pod`, events | Fix the values; `helm rollback`. Use `--rollback-on-failure` in pipelines |
| Upgrade "lost" earlier settings | Values trap: `-f`/`--set` without the earlier values | `helm get values <rel> --revision N` for old and new | Pass the full values file every time, or `--reuse-values` knowingly |
| Pod `CrashLoopBackOff`, `Permission denied` from a public chart | Image expects root; `restricted-v2` gives a random UID | `oc logs`, `oc get pod -o yaml \| grep -A3 securityContext` | Values: unprivileged image, port > 1024. Don't grant `anyuid` |
| `Error: INSTALLATION FAILED: cannot re-use a name that is still in use` | A release (maybe failed, or uninstalled with `--keep-history`) has that name | `helm list -a` | `helm uninstall`, or `helm upgrade --install` |
| Rendering error: `nil pointer evaluating interface {}.tag` | Template reads a value that doesn't exist in your values | `helm template … --debug` | Fix the values path, or use `default` / `required` in the template |
| `YAML parse error on web/templates/x.yaml` | Indentation from a template | `helm template --show-only templates/x.yaml` | Use `nindent`, check `{{-` trimming |
| Second upgrade fails: hook Job `already exists` | Hook has no delete policy | `oc get jobs` | Add `before-hook-creation` |
| `Apply failed with 1 conflict: conflict with "oc" with subresource "scale" … .spec.replicas` | Helm 4 server-side apply: another manager (a person with `oc scale`, an HPA, an operator) owns the field with a different value | `oc get <obj> -o yaml --show-managed-fields` | One-off manual change: `--force-conflicts`. A controller that keeps writing: stop setting that field in the chart |
| Upgrade failed, but `helm history` still shows the old revision `deployed` and the cluster has a mix of old and new | Helm applies before it waits; a failed revision isn't rolled back | `helm get manifest <rel> --revision <failed>` vs live objects | Forward fix with the full values, or `helm rollback`; use `--rollback-on-failure` in pipelines |
| `field is immutable` (e.g. `spec.selector`) | The chart changed a field that can't change after creation, often selector labels via `nameOverride` | `helm get manifest <rel> --revision N` for old and new; compare selectors | Revert the label change; or a new release name; or `--force-replace` (deletes and recreates, short outage) |
| `unable to build kubernetes objects from current release manifest: … no matches for kind "X" in version "Y"` | The **stored** manifest of the last release uses an API version the upgraded cluster no longer serves | `helm get manifest <rel> \| grep apiVersion` | `helm mapkubeapis <rel>` rewrites the stored manifest; then upgrade with a chart that uses current APIs. Check charts **before** cluster upgrades |
| `nil pointer evaluating interface {}.<key>` after upgrading to a new chart **version** | `--reuse-values` kept the old chart's defaults; the new templates read a value that only exists in the new defaults | `helm show values <chart> --version <new>`; `helm get values <rel> --all` | `--reset-then-reuse-values`, or a complete values file |
| Config changed, pods still show the old value | ConfigMap or Secret changed, pod template didn't | `oc get rs`, pod ages | Checksum annotation in the pod template (section 3) |
| Value arrives as the wrong type (`1.10` became `1.1`, `"true"` became a boolean) | YAML or `--set` type conversion | `helm template … --show-only …` | Quote versions; `--set-string` |
| `release name … must not be longer than 53 characters` (or invalid name) | Release name too long or not DNS-safe | — | Shorter, lowercase name |
| `plugin source does not support verification. Use --verify=false to skip verification` | Helm 4 verifies plugin signatures by default; a Git source has none | `helm plugin list` | Review and pin the plugin, then `--verify=false`; prefer signed sources |
| `helm upgrade --dry-run=server` succeeded, the real upgrade failed | Helm's dry run doesn't have the API server validate updates of existing objects | — | Server-side apply dry run of `helm template --no-hooks --skip-tests` output, field manager `helm` |
| Failed upgrade left the Service with **no endpoints** | Objects applied before the failing one (the Service) changed; the Deployment was rejected | `oc get endpointslices -l kubernetes.io/service-name=<svc>` | Forward fix or `helm rollback` at once; `--rollback-on-failure` in pipelines; validate first |
| `helm list` shows nothing, but the app runs | Wrong namespace, or the app was deployed by Argo CD (it renders Helm but keeps no release Secret) | `helm list -A`; the Application in Argo CD | Manage it where it lives; don't mix `helm upgrade` with GitOps |
| Chart's CRDs didn't update on upgrade | CRDs in `crds/` are install-only | Compare `oc get crd` with the chart | Apply CRD upgrades separately, following the chart's notes |
| Release history very long, namespace full of Secrets | No history limit | `oc get secret -l owner=helm \| wc -l` | `--history-max` on upgrades |
| `templates.template.openshift.io "mysql-persistent" not found` | Template lives in the `openshift` project, or the Samples Operator is `Removed` | `oc get templates -n openshift`; samples operator state | `--template=openshift/<name>`, or create the template yourself |
| `parameter NAME is required and must be specified` | A `required` template parameter wasn't given | `oc process --parameters …` | Pass `-p NAME=…` or a `--param-file` |
| Deployment rejected after processing: `replicas` is a string, not a number | `${REPLICAS}` inserted a string where a number is needed | `oc process … -o yaml \| grep replicas` | Use `${{REPLICAS}}` |
| Re-running a template changed the app's password | `generate: expression` makes a new value every time it's processed | Compare the Secret before and after | Generate once; on re-runs pass the value with `-p`, or keep the Secret out of the re-apply |

---

## 14. Architect and SME view

- **Templates today:** use the shipped ones and own the project request template; don't build new delivery on templates. Migrating one to Helm is mostly mechanical: `objects:` become files under `templates/`, `${NAME}` becomes `{{ .Values.name }}`, `${{N}}` becomes `{{ .Values.n }}`, and generated passwords move to a Secret managed outside the chart.
- **Helm, Kustomize, OpenShift templates or an operator?** Helm for packaging and sharing software with real settings. Kustomize for small patches over plain YAML you own. OpenShift templates only for legacy. An **operator** when the software needs day-2 actions (failover, backup, ordered upgrades). Many platforms combine them: Helm charts rendered by GitOps, operators for stateful parts.
- **In GitOps, Git is the record, not Helm.** Argo CD (OpenShift GitOps) renders the chart with `helm template` and applies the result itself. No release Secrets, no `helm rollback`: you roll back by reverting Git. Pick one owner per app, never both.
- **Pin everything:** chart version (never "latest"), dependency versions via `Chart.lock`, images by digest, and charts by digest from OCI.
- **Values are configuration, so review them.** Keep `values-<env>.yaml` in Git; render in CI (`helm lint`, `helm template`, schema validation) and diff before deploying.
- **Secrets don't belong in values.** They end up in the release Secret, CI logs and Git. Use External Secrets, Sealed Secrets or a vault, and reference the Secret's **name** in values.
- **Write OpenShift-ready charts:** no fixed UIDs, ports above 1024, writable paths owned by group 0, a Route when the API exists, `resources` and probes set by default.
- **Plan the move to Helm 4:** test existing releases. They stay on client-side apply until upgraded with `--server-side`, and conflicts then become visible. Update scripts for renamed flags (`--atomic` → `--rollback-on-failure`, `--force` → `--force-replace`) and post-renderers that are now plugins.
- **Preview every production upgrade:** `helm diff upgrade` (or `helm template | oc diff -f -`) output attached to the change record, the same discipline as a change plan for RHEL patching.
- **Plan cluster upgrades with charts in mind:** before upgrading OpenShift, check every release's stored manifest for API versions the new version removes; fix charts first, and keep `helm mapkubeapis` for releases you can't upgrade in time.
- **Many releases across environments:** **Helmfile** describes all releases and their values per environment in one file (`helmfile apply`, which uses helm-diff). In GitOps, **Argo CD** renders charts itself (no release Secrets), while **Flux**'s `HelmRelease` runs real Helm installs, so `helm list` and `helm history` still work.
- **Test charts like code:** `helm lint`, `helm-unittest`, **chart-testing** (`ct lint`, `ct install` on a throwaway cluster) and schema checks in CI.
- **Helm inside operators:** the Operator SDK can turn a Helm chart into an operator: a CRD whose spec is the chart's values, reconciled with Helm installs and upgrades. Simple day-2 automation without writing Go (see CE-008).
- **Helm + Kustomize:** a post-renderer (a plugin in Helm 4) can patch Helm's output with Kustomize, for small site-specific changes to a vendor chart you don't want to fork.
- **Private registries and disconnected clusters:** mirror charts into your own OCI registry next to their images, and configure `ProjectHelmChartRepository` so teams only see approved charts.

### Interview questions you should be able to answer

1. **What does Helm add over plain YAML?** Templating with values, a named release with numbered revisions, rollback, hooks, packaging and distribution.
2. **Where does Helm 3/4 store release information?** In Secrets of type `helm.sh/release.v1`, one per revision, in the release's namespace (`sh.helm.release.v1.<name>.v<N>`), gzipped JSON base64-encoded twice.
3. **What happened to Tiller and why?** Helm 2's in-cluster server with wide permissions; removed in Helm 3 so Helm runs only with the user's own permissions.
4. **Chart `version` vs `appVersion`?** Package version (SemVer, must change with the chart) vs informational app version (often the default image tag).
5. **Values precedence?** Chart defaults < parent chart < `-f` files in order < `--set` flags. Maps merge; lists replace.
6. **Why did my earlier `--set` vanish on upgrade?** Passing any values resets to chart defaults plus the new ones; use a full values file or `--reuse-values`.
7. **What does `helm rollback` do?** Re-applies an old revision's manifest as a **new** revision; history keeps everything.
8. **Three-way merge vs server-side apply?** 3WM: client compares old, new and live, and silently overwrites drift. SSA: the API server applies with field ownership, keeps other managers' fields and reports conflicts. Helm 4 uses SSA for new installs and **fails** on a conflict unless you pass `--force-conflicts`.
9. **A release is stuck in `pending-upgrade`. What do you do?** Check `helm history`, roll back to the last good revision; if blocked, remove only the pending revision's Secret.
10. **Helm hooks: give a real use.** A `pre-upgrade` Job running database migrations, with `before-hook-creation` delete policy and a weight to order it.
11. **Why does a public chart fail on OpenShift?** It expects root or a fixed UID; `restricted-v2` assigns a random UID. Fix with values, not `anyuid`.
12. **Helm with Argo CD: what changes?** Argo renders and applies; no release Secrets; rollback through Git; hooks become sync hooks.
13. **OpenShift template vs Helm chart?** A template only substitutes parameters and creates plain objects once: no logic, no memory, no rollback, OpenShift-only. Helm adds a template language, releases with revisions, rollback and distribution.
14. **`${X}` vs `${{X}}`?** String substitution vs substitution without quotes, for numbers and booleans.
15. **How do you give every new project a default quota?** Generate the bootstrap project template, add a ResourceQuota (and LimitRange), create it in `openshift-config`, and point `project.config.openshift.io/cluster` `spec.projectRequestTemplate` at it.
16. **How do you make pods restart when their ConfigMap changes?** A `checksum/config` annotation in the pod template, computed from the rendered ConfigMap with `sha256sum`.
17. **`--reuse-values` vs `--reset-then-reuse-values`?** The first keeps the old chart's defaults too, so new defaults from a newer chart version are missing; the second starts from the new chart's defaults and re-applies your values.
18. **After a cluster upgrade, `helm upgrade` fails with "no matches for kind … in version …". Why and what do you do?** The stored release manifest uses a removed API; rewrite it with `helm mapkubeapis`, then upgrade with a chart using current APIs.
19. **How do values reach a subchart?** Under the subchart's name or alias in the parent's values, plus `global`, which every chart sees.
20. **How do you preview a Helm upgrade safely?** `helm diff upgrade --no-hooks --three-way-merge` to see what changes, plus a server-side apply dry run of the rendered manifests (`--no-hooks --skip-tests`, field manager `helm`) to see whether it will succeed. Helm's own `--dry-run=server` isn't enough: in the lab it passed an upgrade that then failed.
21. **What happened with Bitnami, and what does it teach?** In 2025 its free public catalog was largely withdrawn; teams pulling directly from Docker Hub broke. Mirror charts and images you depend on, pin versions and digests, know your publishers.
22. **Argo CD vs Flux for Helm?** Argo CD renders with `helm template` and applies itself (no release Secrets); Flux's helm-controller performs real Helm releases.

---

## Glossary

| Term | Meaning |
| --- | --- |
| **Chart** | A Helm package: templates, default values, metadata |
| **Library chart** | A chart of reusable snippets only; installs nothing |
| **Values** | The settings that fill a chart's templates |
| **Release / revision** | One installed copy of a chart / one numbered version of it |
| **Rendering** | Running templates with values to produce plain YAML |
| **`_helpers.tpl`** | File of named template snippets, used with `include` |
| **Sprig** | The function library Helm adds to Go templates |
| **Hook** | An object Helm runs at a life-cycle moment (`pre-upgrade` …) |
| **Ownership marks** | `managed-by: Helm` label + `meta.helm.sh/release-name/-namespace` annotations |
| **Three-way merge** | Helm 3 client-side update using old, new and live object |
| **Server-side apply** | API-server-side update with per-field ownership (`managedFields`) |
| **Field manager** | The name recorded as the owner of a field (Helm, `oc`, an HPA …) |
| **kstatus** | Shared readiness rules Helm 4 uses for `--wait` |
| **Chart repository** | HTTP server with `index.yaml` |
| **OCI chart** | A chart stored in a container registry as an OCI artifact |
| **`HelmChartRepository`** | OpenShift object that adds a chart repository to the console |
| **Template (OpenShift)** | `template.openshift.io/v1` object: objects + parameters, processed once |
| **`oc process`** | Fills a template's parameters and outputs plain objects |
| **Project request template** | The template OpenShift uses for every `oc new-project` |
| **Checksum annotation** | A hash of a ConfigMap/Secret in the pod template, so config changes roll the pods |
| **Subchart / umbrella chart** | A chart used as a dependency / a parent that is mostly dependencies |
| **`global` values** | Values every chart and subchart in a release can read |
| **Provenance file (`.prov`)** | Signature and hashes for a packaged chart, checked by `helm verify` |
| **helm-diff** | Plugin that shows what an upgrade would change |
| **mapkubeapis** | Plugin that rewrites removed API versions in stored releases |
| **Helmfile** | Declarative file describing many Helm releases and environments |
| **Cluster Samples Operator** | Installs sample templates and image streams into `openshift`; deprecated since 4.16 |

## Hands-on evidence in this repo

- [KH-02 — The Helm upgrade that failed but didn't roll back](../drills/kustomize-helm/KH-02-helm-failed-upgrade-no-rollback.md): `--wait`, failed revisions and `helm rollback` on Helm 4.1.1
- [KH-03 — The public Helm chart that OpenShift refused](../drills/kustomize-helm/KH-03-helm-public-chart-restricted-scc.md): `restricted-v2` and the values-only fix
- [OCP-012 — MySQL from an OpenShift template](../stories/DO180/OCP-012-mysql-from-openshift-template.md): a shipped template, its parameters and generated values
- [AL-101 — Same app three ways (YAML, Kustomize, Helm)](../architect-track/labs/AL-101-app-delivery-three-ways/README.md): when to choose Helm
- [Container images and OCI, from scratch](https://github.com/NookireddiDileep/kubernetes-labs/blob/main/reference/R13-container-images-and-oci.md): how charts and images share the same registry format
