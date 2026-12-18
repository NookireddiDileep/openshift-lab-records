# DO280 – Real-World Problem Statements (RCA Scenario Bank)

These are troubleshooting scenarios mapped to the DO280 chapters (cluster administration), written the way they
arrive in real life: as a ticket, an alert, an audit finding, or an interviewer's "walk me through it".
Each one becomes a **drill or RCA** in [`drills/`](../drills/) or [`rca/`](../rca/), written in the 8-section format.
Numbering continues the [DO180 bank](DO180-RCA-scenario-bank.md) with a `P` prefix (P01–P80) so IDs never clash.

**Lab column:**
- 🟢 You can break and fix it yourself in your own namespace.
- 🟡 Needs cluster-scoped objects, but can be done **additively and safely** on a shared cluster (your own identity provider entry, test users and groups, a ClusterResourceQuota on your own projects, an operator in your own namespace) – back up first, ask before touching shared defaults.
- 🔴 Changes shared cluster defaults or nodes (OAuth list replaced, project template, self-provisioner, ingress controller, MetalLB, cluster updates). Write it as an **interview walkthrough RCA**, or practise on your own single-node cluster.

**Rules for breaking things safely:** the same as the DO180 bank – your own project, objects named `rca-p14-*`, `oc get <obj> -o yaml > backup.yaml` before every change, clean up afterwards. For cluster-scoped objects: **add, never replace** (identity providers, SCC grants), and note every change so it can be reverted.

---

## Ch 1 · Declarative resource management (manifests, Kustomize)

| # | Problem statement (as reported) | What you'll see | Likely root cause(s) | Lab | Status |
|---|---|---|---|---|---|
| P01 | "The dev overlay deployed fine, but the URL returns *Application is not available*." | Route 503; pod Running; Route `spec.to.name` = old name | `namePrefix` renamed the Service but not the Route's target (Kustomize doesn't know Route references) | 🟢 | Done → [KH-01](../drills/kustomize-helm/KH-01-kustomize-nameprefix-route-503.md) |
| P02 | "We changed a value in the ConfigMap file in Git, applied it, and the app still shows the old value." | ConfigMap updated, pods not restarted | Plain ConfigMap (no generator hash / no checksum) used as env var | 🟢 | Covered in KH-01 learnings |
| P03 | "`oc apply -k` fails with *field is immutable* on the Deployment." | `spec.selector: Invalid value … field is immutable` | A label added with `includeSelectors: true` (or `commonLabels`) changed the selector of an existing Deployment | 🟢 | |
| P04 | "The patch in the prod overlay is ignored – prod still has 1 replica." | Rendered YAML unchanged | Patch `metadata.name` uses the prefixed name, wrong `kind`/`apiVersion`, or file not listed under `patches:` | 🟢 | |
| P05 | "`oc apply -k` says *accumulating resources … no such file*." | Kustomize error before anything is applied | Wrong relative path in `resources:` (`../base` vs `../../base`), missing `kustomization.yaml` | 🟢 | |
| P06 | "Someone fixed prod with `oc edit`; the next pipeline run undid it." | Fix disappears after `oc apply` | Configuration drift – live edits not in Git; declarative apply restores the file version | 🟢 | |
| P07 | "Hundreds of old ConfigMaps in the namespace." | `oc get cm` very long, `*-<hash>` names | Generated ConfigMaps are never pruned by `apply` | 🟢 | |
| P08 | "`oc apply` warns *missing last-applied-configuration* and removed a field we set." | Warning + unexpected field changes | Object created with `oc create`/console, then managed with `apply` (three-way merge has no baseline) | 🟢 | |
| P09 | "The manifest applies on our test cluster but fails here with *no matches for kind*." | `no matches for kind "X" in version "Y"` | API version removed/renamed, or the CRD/operator isn't installed on this cluster | 🟢 | |

## Ch 2 · Deploy packaged applications (Templates, Helm)

| # | Problem statement (as reported) | What you'll see | Likely root cause(s) | Lab | Status |
|---|---|---|---|---|---|
| P10 | "`helm upgrade` failed but the app still works – can we ignore it?" | Revision `failed`; new pod `ErrImagePull`; old pod serving | Failed upgrade isn't undone; rolling update hides it | 🟢 | Done → [KH-02](../drills/kustomize-helm/KH-02-helm-failed-upgrade-no-rollback.md) |
| P11 | "The vendor's Helm chart works on EKS but crash-loops on OpenShift." | `CrashLoopBackOff`, `Permission denied` | Image assumes root; restricted-v2 random UID | 🟢 | Done → [KH-03](../drills/kustomize-helm/KH-03-helm-public-chart-restricted-scc.md) |
| P12 | "`helm install` says *cannot reuse a name that is still in use*, but nothing is running." | Release `failed`/`pending-install` in `helm list -a` | Earlier failed or interrupted install still owns the name | 🟢 | Covered in KH-03 |
| P13 | "Helm is stuck: *another operation (install/upgrade/rollback) is in progress*." | Status `pending-upgrade` | Helm process killed mid-upgrade → `helm rollback` to the last good revision | 🟢 | |
| P14 | "After `helm rollback`, the problem came back at the next pipeline run." | Bad value returns | Pipeline re-applies the same values file / `--set`; fix the values in Git | 🟢 | |
| P15 | "We changed one value with `--set` last month; this upgrade silently reverted it." | Setting lost after upgrade | `--set` not repeated (or `--reuse-values` not used); values not kept in a file | 🟢 | |
| P16 | "`helm upgrade` fails: *rendered manifests contain a resource that already exists*." | Ownership error | Object created outside Helm (no `meta.helm.sh/release-name` annotation) | 🟢 | |
| P17 | "`oc new-app --template` created nothing useful – app can't connect to its database." | Pods start, DB auth fails | Template parameter left at a generated/default value, or wrong parameter name (`oc process --parameters`) | 🟢 | |
| P18 | "Developers can't find our company template in the catalog." | Not in the console catalog | Template created in a project instead of `openshift` namespace, or missing annotations | 🟡 | |
| P19 | "The chart's Route points to a hostname from another cluster." | Route admitted with a foreign host / not admitted | Hard-coded `host:` in values; leave it empty to get the cluster default | 🟢 | |

## Ch 3 · Authentication and authorization

| # | Problem statement (as reported) | What you'll see | Likely root cause(s) | Lab | Status |
|---|---|---|---|---|---|
| P20 | "We added an HTPasswd provider – now nobody can log in, not even existing users." | Login page lists one provider only; old users fail | `oauth/cluster` **replaced** the identity provider list instead of adding to it | 🔴 | |
| P21 | "New HTPasswd user gets *Login failed*." | Login error; OAuth pods fine | Password hashed with a non-bcrypt algorithm, Secret key not named `htpasswd`, wrong Secret name in the OAuth CR, Secret in the wrong namespace | 🟡 | |
| P22 | "We changed a user's password but the old one still works (or the new one doesn't)." | Login behaviour unchanged | Edited the local file but didn't `oc set data` the Secret; OAuth pods not yet rolled out | 🟡 | |
| P23 | "We deleted a user, but they can still log in." | User recreated on next login | Removed the `User` object but not the htpasswd entry (or the reverse); Identity left behind; or User deleted before the OAuth pod reloaded the Secret | 🟡 | Done → [AU-01](../drills/authentication/AU-01-deleted-user-came-back.md) |
| P24 | "A re-created user can't log in: *identity already mapped to another user*." | Login error | Old `Identity` object still points to the deleted `User` | 🟡 | |
| P25 | "kubeadmin was removed and now there's no cluster-admin." | Every user `Forbidden` on cluster scope | kubeadmin deleted before another cluster-admin was granted and tested | 🔴 | |
| P26 | "User is in group *devs* with edit on the project, but gets Forbidden." | `cannot create deployments` | Group name typo, user not in group (`oc get groups`), RoleBinding in a different namespace, or the user's token predates the group (fresh login; `oc auth whoami`) | 🟡 | Done → [AU-01](../drills/authentication/AU-01-deleted-user-came-back.md) |
| P27 | "A developer can see secrets in every namespace." | `oc get secrets -A` works for them | ClusterRole bound with a **ClusterRoleBinding** instead of a RoleBinding | 🟡 | |
| P28 | "Audit: who can delete projects / who is cluster-admin?" | Need a report | `oc adm policy who-can delete projects`, `oc get clusterrolebindings -o wide \| grep cluster-admin` | 🟢 | |
| P29 | "Users keep creating random projects." | Many unmanaged projects | `self-provisioner` still bound to `system:authenticated:oauth` | 🔴 | |
| P30 | "We removed self-provisioning, but after a restart users can create projects again." | Binding restored | `rbac.authorization.kubernetes.io/autoupdate` not set to `false` | 🔴 | |
| P31 | "LDAP group changes don't show up in OpenShift." | Group membership stale | Group sync not scheduled / sync config whitelist wrong | 🔴 | |

## Ch 4 · Network security (TLS, NetworkPolicy)

| # | Problem statement (as reported) | What you'll see | Likely root cause(s) | Lab | Status |
|---|---|---|---|---|---|
| P32 | "Browser shows a certificate warning on our HTTPS route." | Default router (wildcard) certificate served | Edge route created without `--cert/--key`, or cert CN/SAN doesn't match the hostname | 🟢 | |
| P33 | "Passthrough route returns 503 / connection reset." | No TLS handshake from the pod | Pod doesn't serve TLS on that port, wrong `targetPort`, or a client without SNI | 🟢 | |
| P34 | "Re-encrypt route returns 503 after we enabled TLS on the pod." | 503; router logs mention certificate | Router doesn't trust the pod's certificate → missing `--dest-ca-cert` or service-CA certificate | 🟢 | |
| P35 | "Edge route works over HTTPS, but users typing http:// get an error page." | HTTP 503/404 on port 80 | `insecureEdgeTerminationPolicy` not set to `Redirect` | 🟢 | |
| P36 | "Internal service calls fail with *x509: certificate signed by unknown authority*." | Client TLS error | Client doesn't trust the service CA → inject the CA bundle into a ConfigMap and mount it | 🟢 | |
| P37 | "The service-CA certificate Secret was never created." | Pod stuck `ContainerCreating` (secret not found) | Annotation typo on the **Service** (put on the Deployment instead) | 🟢 | |
| P38 | "After applying a deny-all NetworkPolicy, the Route returns 503." | Route 503; pods Running | Ingress from the router namespace not allowed; on a HostNetwork router also the `host-network` policy group | 🟢 | Done → [ND-07](../drills/networking/ND-07-hostnetwork-router-networkpolicy-same-node.md) · related [ND-05](../drills/networking/ND-05-deny-all-networkpolicy-timeout.md) |
| P39 | "Frontend can't reach the database after the security team's policy change." | Connection timeout | Policy allows the wrong labels, or `podSelector`+`namespaceSelector` written as OR instead of AND | 🟢 | |
| P40 | "Prometheus shows the app's targets as down after network policies were added." | Targets `down` | Monitoring namespace not allowed in the NetworkPolicy | 🟡 | |
| P41 | "Allow-from-namespace policy doesn't work for our other project." | Still blocked | Source namespace missing the label the policy selects | 🟢 | |
| P42 | "Pods can't resolve any service name after the network policy rollout." | DNS timeout | Egress deny without allowing DNS (port 53 to `openshift-dns`) | 🟢 | |

## Ch 5 · Expose non-HTTP/SNI applications

| # | Problem statement (as reported) | What you'll see | Likely root cause(s) | Lab | Status |
|---|---|---|---|---|---|
| P43 | "We need external clients to reach PostgreSQL – a Route doesn't work." | `psql` through the Route fails | Routes carry HTTP/TLS-with-SNI only → LoadBalancer Service | 🟢 | |
| P44 | "LoadBalancer Service stuck with EXTERNAL-IP *pending*." | `<pending>` forever | No load-balancer provider (bare metal without MetalLB), empty `IPAddressPool`, no `L2Advertisement` | 🔴 | |
| P45 | "Got an external IP, but clients can't connect." | Timeout from outside | IP not announced on the right network (L2/BGP), firewall, NetworkPolicy blocking | 🔴 | |
| P46 | "Two apps want the same external IP and port." | Second Service stays pending | Pool exhausted / IP sharing not configured | 🔴 | |
| P47 | "The NodePort works on one node only." | Connection refused on other nodes | `externalTrafficPolicy: Local` with pods on one node | 🟡 | |
| P48 | "Pod attached to a secondary network has no second interface." | `ip a` shows only `eth0` | NetworkAttachmentDefinition in a different namespace or annotation name typo | 🔴 | |

## Ch 6 · Developer self-service (quotas, limits, project templates)

| # | Problem statement (as reported) | What you'll see | Likely root cause(s) | Lab | Status |
|---|---|---|---|---|---|
| P49 | "Deployment created, but no pods appear." | ReplicaSet events: `exceeded quota` | Project quota exhausted | 🟢 | |
| P50 | "Pods rejected: *must specify limits.memory*." | `FailedCreate` on the ReplicaSet | Quota on limits exists but no LimitRange default and no limits in the pod | 🟢 | 📋 Runbook → [RB-P50](../runbooks/RB-P50-quota-must-specify-limits-no-pods.md) |
| P51 | "Pod rejected: *maximum memory usage per Container is 1Gi*." | `FailedCreate` | Request/limit above the LimitRange `max` | 🟢 | |
| P52 | "Our team has quota left in each project, but new pods are still refused." | `exceeded quota: <crq-name>` | ClusterResourceQuota across the team's projects is exhausted | 🟡 | |
| P53 | "ClusterResourceQuota shows 0 used – it isn't counting anything." | `oc describe clusterresourcequota` empty | Label selector doesn't match the projects (label on wrong object / typo) | 🟡 | |
| P54 | "New projects don't get the default quota and network policy." | Fresh project has no quota | Template not referenced in `project.config.openshift.io/cluster`, template in the wrong namespace, or the project existed before the change | 🔴 | |
| P55 | "Since the project template change, nobody can create projects." | `oc new-project` error | Broken object in the template (bad YAML, `${PROJECT_NAME}` typo) | 🔴 | |
| P56 | "Quota increased but pods are still Pending." | `Insufficient memory` | Quota allows it, the **cluster** doesn't – requests exceed node capacity | 🟢 | Related → [RB-S59](../runbooks/RB-S59-pod-pending-insufficient-cpu.md) |
| P57 | "Builds fail in the new project since quotas were added." | Build pod `FailedCreate` | Build pods count against quota / LimitRange too | 🟢 | |

## Ch 7 · Kubernetes operators (OLM)

| # | Problem statement (as reported) | What you'll see | Likely root cause(s) | Lab | Status |
|---|---|---|---|---|---|
| P58 | "We created a Subscription an hour ago – nothing installed." | No CSV; Subscription has no `installedCSV` | Missing OperatorGroup, wrong channel or source name, `installPlanApproval: Manual` waiting | 🟡 | |
| P59 | "Operator install fails: *csv created in namespace with multiple operatorgroups*." | CSV `Failed` | Two OperatorGroups in one namespace | 🟡 | |
| P60 | "CSV phase *Failed: UnsupportedOperatorGroup*." | CSV failed | OperatorGroup target namespaces don't match the operator's supported install modes | 🟡 | |
| P61 | "Operator isn't in OperatorHub in the disconnected cluster." | Package missing | CatalogSource not mirrored / default sources disabled | 🔴 | |
| P62 | "We uninstalled the operator but its CRDs and data are still there." | CRDs and CRs remain | Uninstall removes Subscription + CSV only; deleting CRs/CRDs/namespace is a separate, deliberate step | 🟡 | |
| P63 | "Namespace stuck *Terminating* after removing an operator." | Namespace never goes away | Custom resources with finalizers whose controller is already gone | 🟡 | |
| P64 | "Operator upgraded itself overnight and broke the app." | New CSV version | `installPlanApproval: Automatic` → use Manual and approve InstallPlans | 🟡 | |
| P65 | "Operator pod is Running but our custom resource does nothing." | CR status empty | Operator watches other namespaces (OperatorGroup scope), CR in an unwatched namespace | 🟡 | |

## Ch 8 · Application security (SCC, ServiceAccounts, API access, CronJobs)

| # | Problem statement (as reported) | What you'll see | Likely root cause(s) | Lab | Status |
|---|---|---|---|---|---|
| P66 | "Legacy app must run as root – how do we allow it safely?" | `runAsUser` forbidden / crash as non-root | Needs `anyuid` → dedicated ServiceAccount + SCC grant, not `default` | 🟡 | |
| P67 | "We granted anyuid to the ServiceAccount but the pod still runs with a random UID." | `openshift.io/scc: restricted-v2` | Deployment doesn't use that SA (`oc set serviceaccount`), or pods not restarted | 🟡 | |
| P68 | "Pod rejected: *unable to validate against any security context constraint*." | `FailedCreate` on the ReplicaSet | Pod asks for privileged / hostPath / hostNetwork / a capability no SCC available to its SA allows | 🟡 | |
| P69 | "Which SCC does this workload need?" | Trial and error | `oc adm policy scc-subject-review -f pod.yaml` | 🟢 | |
| P70 | "Monitoring agent needs host access (privileged DaemonSet)." | Pods rejected | `privileged` SCC to a dedicated SA in its own namespace, documented exception | 🔴 | |
| P71 | "App calling the Kubernetes API gets *403 Forbidden*." | `system:serviceaccount:<ns>:<sa> cannot list pods` | ServiceAccount has no Role/RoleBinding for that resource | 🟢 | |
| P72 | "App calling the API gets 401 / can't find its token." | No token file / `Unauthorized` | `automountServiceAccountToken: false`, or the app uses the wrong path / API URL | 🟢 | |
| P73 | "Our nightly CronJob never ran." | No Jobs created | Wrong schedule (UTC vs local), `suspend: true`, `startingDeadlineSeconds` missed | 🟢 | |
| P74 | "The cleanup CronJob runs but fails with Forbidden." | Job pod logs: `cannot delete …` | The CronJob's ServiceAccount lacks the needed role | 🟢 | |
| P75 | "Hundreds of completed job pods filling the namespace." | Many `Completed` pods | `successfulJobsHistoryLimit`/`ttlSecondsAfterFinished` not set | 🟢 | |
| P76 | "One-time migration Job keeps retrying and hammering the database." | Many failed pods | `backoffLimit` default 6, `restartPolicy`, no `activeDeadlineSeconds` | 🟢 | |
| P77 | "Database password visible in the Deployment YAML." | Plain `env.value` | Should be a Secret referenced with `secretKeyRef`; rotate the exposed password | 🟢 | |

## Ch 9 · OpenShift updates (concepts – read-only on a shared cluster)

| # | Problem statement (as reported) | What you'll see | Likely root cause(s) | Lab | Status |
|---|---|---|---|---|---|
| P78 | "No updates are offered for our cluster." | `oc adm upgrade` shows none | Wrong/empty channel, disconnected without update service, already latest in channel | 🔴 | |
| P79 | "Update stuck at 80 % for hours." | `oc get co` one operator Progressing; `oc get mcp` UPDATING | Node can't drain (PDB with 0 allowed disruptions), MachineConfigPool degraded, paused pool | 🔴 | |
| P80 | "Minor update blocked: *Upgradeable=False*." | Condition on ClusterVersion / an operator | Removed APIs still in use (`APIRequestCount`), admin-ack required, incompatible operator | 🔴 | |

---

## How to turn a scenario into a drill or RCA

Same method as the [DO180 bank](DO180-RCA-scenario-bank.md#how-to-turn-a-scenario-into-an-rca): break it (🟢/🟡) or write the walkthrough (🔴) → capture the symptom exactly → triage outside-in (`oc get` → `describe` → events → logs → `oc debug`) → root cause in one sentence → fix, verify, prevent → interview line. Use the 8-section drill format; the [L2/L3 operations playbook](../reference/L2-L3-operations-playbook.md) has the triage commands for most of these.

**Suggested order:** 🟢 Ch 6 quotas and Ch 8 SA/API/CronJob first (fast to reproduce), then Ch 4 TLS and NetworkPolicy, then 🟡 Ch 3 auth with your own provider entry and Ch 7 operators in your own namespace, and finally the 🔴 walkthroughs (Ch 3 OAuth replace, Ch 5 MetalLB, Ch 6 project template, Ch 9 updates).
