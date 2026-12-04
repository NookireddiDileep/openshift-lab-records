# Access path decoder: from "Forbidden" or "pod rejected" to root cause

> Concept note in my own words. Plain-language first, then the real mechanism, then the questions a senior (L4) OpenShift interviewer asks. Use it as the "start here" page when **someone or something is not allowed to do something**: a user can't log in or gets *Forbidden*, an application gets *403* from the API, or OpenShift refuses to run a pod. It is the third decoder next to the [pod failure states decoder](pod-failure-states-decoder.md) ("why won't my pod run?") and the [network path decoder](network-path-decoder.md) ("why can't anyone reach it?"). **Hands-on first:** [AU-01](../drills/authentication/AU-01-deleted-user-came-back.md) (logins, groups, tokens) and [KH-03](../drills/kustomize-helm/KH-03-helm-public-chart-restricted-scc.md) (restricted SCC); this page then reads as a summary of what you saw.

**Contents**

1. [The big picture: the security checkpoints](#1-the-big-picture-the-security-checkpoints)
2. [First split the problem: who is failing?](#2-first-split-the-problem-who-is-failing)
3. [The checkpoint-by-checkpoint method](#3-the-checkpoint-by-checkpoint-method)
4. [Symptom → likely checkpoint](#4-symptom--likely-checkpoint)
5. [Login fails (401, "Login failed")](#5-login-fails-401-login-failed)
6. [A user gets Forbidden (RBAC)](#6-a-user-gets-forbidden-rbac)
7. [Too much access (audit findings)](#7-too-much-access-audit-findings)
8. [An application gets 401/403 from the API (ServiceAccounts)](#8-an-application-gets-401403-from-the-api-serviceaccounts)
9. [Pod rejected: "unable to validate against any security context constraint"](#9-pod-rejected-unable-to-validate-against-any-security-context-constraint)
10. [Pod Security Admission warnings](#10-pod-security-admission-warnings)
11. [Pod runs but gets "Permission denied"](#11-pod-runs-but-gets-permission-denied)
12. [Running a privileged application the right way](#12-running-a-privileged-application-the-right-way)
13. [Test toolkit](#13-test-toolkit)
14. [L4 interview drill](#14-l4-interview-drill)

---

## 1. The big picture: the security checkpoints

**Plain-language version.** Think of the cluster as **an office building**:

| Building | OpenShift | Question it answers |
|---|---|---|
| Reception checks your ID and gives you a visitor badge | **Authentication** – identity provider + OAuth server → **token** | *Who are you?* |
| The badge lists your teams | **Groups** attached to the token | *Which teams are you in?* |
| Each door has a list of who may open it | **RBAC** – Roles bound to users, groups, ServiceAccounts | *May you do this, here?* |
| Robots (cleaning, delivery) carry their own badges | **ServiceAccounts** – identities for pods and jobs | *Which identity does this app use?* |
| Safety rules for anyone who wants to **work** inside (no open flames, no master keys) | **SCC admission** (and Pod Security Admission) | *May this pod run with these privileges?* |
| Once inside, you only get keys to some cupboards | **Linux user/group inside the container** (random UID, group 0) | *Can the process touch these files?* |

Every failure stops at **one** checkpoint. The skill is to find which one – each gives a different error, and each has a different fix.

**The real mechanism (one request):**

```text
 oc / app ── HTTPS + bearer token ──► kube-apiserver
                                         │ 1. authentication: token valid? → user + groups     (401 if not)
                                         │ 2. authorization: RBAC allows verb/resource/ns?     (403 Forbidden if not)
                                         │ 3. admission (create/update only):
                                         │      SCC: can this pod's SA use an SCC that fits?   (FailedCreate if not)
                                         │      Pod Security Admission: namespace level        (warning / reject)
                                         ▼
                                       etcd → scheduler → kubelet → container
                                                                       │ 4. Linux: UID/GID vs file permissions
                                                                       ▼     ("Permission denied" in logs)
```

Users get tokens from the **OAuth server** (`oauth-openshift` pods, configured by `oauth/cluster`). Pods get tokens for their **ServiceAccount**, mounted at `/var/run/secrets/kubernetes.io/serviceaccount/`.

---

## 2. First split the problem: who is failing?

Ask this first – it eliminates half the checkpoints:

| Who/what fails | Checkpoints in play | Go to |
|---|---|---|
| A **person** can't log in | 1 (IdP, OAuth server) | [§5](#5-login-fails-401-login-failed) |
| A **person** is logged in but refused | 2–3 (groups, RBAC) | [§6](#6-a-user-gets-forbidden-rbac) |
| An **application/CronJob** calling the API is refused | 1–3 for its ServiceAccount | [§8](#8-an-application-gets-401403-from-the-api-serviceaccounts) |
| A **Deployment** exists but **no pods are created** | Admission (SCC/PSA) – or quota | [§9](#9-pod-rejected-unable-to-validate-against-any-security-context-constraint) |
| Pod **starts and crashes** with permission errors | Linux user inside the container | [§11](#11-pod-runs-but-gets-permission-denied) |

One command answers "who am I to the API server?" for any token:
```bash
oc auth whoami                                   # user, UID, groups, scopes of the CURRENT token
oc auth whoami --kubeconfig=/tmp/kc-user          # for another user's session
```

---

## 3. The checkpoint-by-checkpoint method

Always walk **from the outside in** and stop at the first checkpoint that fails:

```bash
# 1. Identity – is the token valid, and who does the API server think it is?
oc whoami; oc auth whoami
# 2. Groups – are the expected groups on the token (not just in the Group object)?
oc get groups; oc auth whoami | grep Groups
# 3. RBAC – would this exact request be allowed, and by which binding?
oc auth can-i <verb> <resource> -n <ns> [--as=<user> --as-group=<group>]
oc get rolebindings -n <ns> -o wide; oc get clusterrolebindings -o wide | grep <subject>
# 4. Admission – was the pod even created? (events on the ReplicaSet, not the Deployment)
oc get rs -n <ns>; oc describe rs <rs> -n <ns> | sed -n '/^Events:/,$p'
# 5. Inside – which SCC and UID did the pod get, and what does the process see?
oc get pod <p> -o jsonpath='{.metadata.annotations.openshift\.io/scc}{"\n"}'
oc exec <p> -- id
```

**Rule:** test as the **real** identity with a **fresh** token before you conclude. `--as` impersonation tests the *policy*, not the person ([AU-01](../drills/authentication/AU-01-deleted-user-came-back.md)).

---

## 4. Symptom → likely checkpoint

| Exact symptom | Checkpoint | First command |
|---|---|---|
| `Login failed (401 Unauthorized)` / *Verify you have provided the correct credentials* | 1 – IdP / password | `oc get co authentication`; check the Secret |
| `error: You must be logged in to the server (Unauthorized)` | 1 – token expired or wrong cluster | `oc whoami --show-server`; log in again |
| Login page shows the wrong providers / none | 1 – `oauth/cluster` list | `oc get oauth cluster -o yaml` |
| `Unable to connect to the server: EOF` during login | 1 – OAuth pods restarting | `oc get pods -n openshift-authentication` |
| `… is forbidden: User "x" cannot <verb> resource "<r>" … in the namespace "<ns>"` | 3 – RBAC | `oc auth can-i`, `oc get rolebindings -o wide` |
| Forbidden right after being added to a group | 2 – old token | `oc auth whoami`; fresh login |
| `User "system:serviceaccount:<ns>:<sa>" cannot …` | 3 – RBAC for a ServiceAccount | `oc auth can-i … --as=system:serviceaccount:<ns>:<sa>` |
| App: `401 Unauthorized` from `https://kubernetes.default.svc` | 1 – no/invalid SA token | `automountServiceAccountToken`, token path |
| Deployment `0/1`, **no pod at all**; ReplicaSet `FailedCreate … unable to validate against any security context constraint` | 4 – SCC | `oc adm policy scc-subject-review` |
| ReplicaSet `FailedCreate … exceeded quota` / `must specify limits` | Not security – quota / LimitRange | `oc describe quota` |
| `Warning: would violate PodSecurity "restricted:latest"` | 4 – Pod Security Admission | namespace `pod-security.kubernetes.io/*` labels |
| Pod `CrashLoopBackOff`, logs `Permission denied` / `bind: permission denied` | 5 – Linux UID vs files/ports | `oc exec -- id`; `ls -ld` |
| Pod runs as UID 0 although nobody intended it | 4 – SA has `anyuid`/`privileged` | `oc get pod -o jsonpath` SCC annotation; `who-can use scc` |

---

## 5. Login fails (401, "Login failed")

**Plain words:** reception doesn't recognise you – wrong password, wrong reception desk, or the desk is closed.

| Cause | Proof | Fix |
|---|---|---|
| Wrong password / user not in the file | Other users of the same provider work | Update the htpasswd Secret: extract → `htpasswd -B -b` → `oc set data` |
| Password file not bcrypt | `head -1` shows `$apr1$` (MD5) | Recreate with `htpasswd -B` |
| Secret key not named `htpasswd` | `oc get secret <s> -n openshift-config -o jsonpath='{.data}'` | Recreate with `--from-file=htpasswd=<file>` |
| Secret name in `oauth/cluster` doesn't match, or Secret not in `openshift-config` | `oc describe co authentication` message | Fix the name/namespace |
| Change not loaded yet | `oauth-openshift` pod older than your change | Wait: `oc get co authentication` → `True False False` |
| OAuth pods restarting (login gives `EOF`) | `oc get co authentication` → `Available=False` | Wait; on one control-plane node every change is a ~30 s login gap |
| Someone **replaced** the provider list | `oc get oauth cluster -o jsonpath='{.spec.identityProviders[*].name}'` | Restore from backup; add providers with a JSON patch to `/spec/identityProviders/-` |
| Identity already mapped to another User | Re-created user can't log in | Delete the stale `Identity` (`<provider>:<name>`) |

**Why existing users don't notice:** tokens already issued stay valid. A broken OAuth config often shows only at the next morning's logins.

**Deleting a user properly (order matters):** remove from the htpasswd file → `oc set data` → **wait for the OAuth roll** → prove the login fails → `oc delete user` → `oc delete identity <provider>:<name>` → remove from groups. Delete the User first and the next successful login simply re-creates it.

---

## 6. A user gets Forbidden (RBAC)

**Plain words:** you're inside the building, but the door's list doesn't include you – or your badge still lists yesterday's teams.

**Read the error – it tells you everything:**
```text
Error from server (Forbidden): deployments.apps is forbidden:
  User "dev1" cannot create resource "deployments" in API group "apps" in the namespace "team-a"
        ↑ who                ↑ verb        ↑ resource       ↑ API group           ↑ where
```

| Cause | Proof | Fix |
|---|---|---|
| No binding in that namespace | `oc get rolebindings -n <ns> -o wide` | `oc adm policy add-role-to-user\|group <role> <subject> -n <ns>` |
| Bound in a **different** namespace | Binding exists, wrong `-n` | Bind in the right project |
| Role too weak (`view` for a write) | `oc auth can-i <verb> <res> -n <ns> --as=<user>` → no | Use `edit` (or a custom Role with that verb) |
| User not actually in the group | `oc get group <g>` | `oc adm groups add-users <g> <user>` |
| User in the group, but **token predates it** | `oc auth whoami` shows no group | Log out/in (new token); wait for caches |
| Group name typo in the binding | `-o wide` shows the wrong group | Re-bind the right group |
| Resource is cluster-scoped (nodes, projects, SCCs, PVs) | Error has no namespace | Needs a **ClusterRoleBinding** (e.g. `cluster-reader`) – think twice |

**Roles to know:**

| Role | Can do | Typical subject |
|---|---|---|
| `view` | Read most objects (not Secrets) in a project | Auditors, support |
| `edit` | Create/change apps, read Secrets; **not** manage roles or quotas | Developers |
| `admin` | Everything in the project incl. role bindings | Project owner |
| `cluster-reader` | Read almost everything cluster-wide | Monitoring, L2 support |
| `self-provisioner` | Create projects | `system:authenticated:oauth` by default |
| `cluster-admin` | Everything, everywhere | Platform team only |

**ClusterRole + RoleBinding = limited to one namespace.** A ClusterRole is just a reusable definition; *where* it applies is decided by the binding: RoleBinding → that namespace only, ClusterRoleBinding → everywhere.

---

## 7. Too much access (audit findings)

The opposite ticket: *"Why can this person see Secrets in every project?"*

```bash
oc adm policy who-can get secrets -n <ns>                 # every subject that can, and why
oc adm policy who-can delete projects
oc get clusterrolebindings -o wide | grep -E "cluster-admin|<user>|<group>"
oc auth can-i --list --as=<user> -n <ns> | head -30       # everything a user may do in a namespace
```

| Finding | Usual cause | Fix |
|---|---|---|
| User reads Secrets everywhere | A ClusterRole (`edit`/`admin`/`view`) bound with a **ClusterRoleBinding** instead of a RoleBinding | Replace with RoleBindings per project |
| Many cluster-admins | Grants to individuals "temporarily" | Group-based, reviewed list; remove individuals |
| Anyone can create projects | `self-provisioner` bound to `system:authenticated:oauth` (default) | Remove the subject **and** set annotation `rbac.authorization.kubernetes.io/autoupdate: "false"` on the `self-provisioners` ClusterRoleBinding, or it comes back |
| `kubeadmin` still exists | Bootstrap user never removed | Grant cluster-admin to a real group, **log in as it**, then `oc delete secret kubeadmin -n kube-system` |
| `anyuid` on `default` ServiceAccount | Quick fix that stayed | Dedicated ServiceAccount per app; remove the grant |

---

## 8. An application gets 401/403 from the API (ServiceAccounts)

**Plain words:** the robot's badge is missing, or its badge doesn't open that door.

Every pod runs as a **ServiceAccount** (`default` if none is set). Its identity in errors and bindings is `system:serviceaccount:<namespace>:<name>`; in `oc adm policy` commands use `-z <name>`.

```bash
oc get pod <p> -o jsonpath='{.spec.serviceAccountName}{"\n"}'
oc auth can-i list pods -n <ns> --as=system:serviceaccount:<ns>:<sa>
# from inside the pod – exactly what the app does:
oc exec <p> -- sh -c 'T=$(cat /var/run/secrets/kubernetes.io/serviceaccount/token);
  curl -s --cacert /var/run/secrets/kubernetes.io/serviceaccount/ca.crt \
  -H "Authorization: Bearer $T" https://kubernetes.default.svc/api/v1/namespaces/<ns>/pods | head -5'
```

| Symptom | Cause | Fix |
|---|---|---|
| `403 … system:serviceaccount:<ns>:<sa> cannot list pods` | No role for the SA | `oc adm policy add-role-to-user view -z <sa> -n <ns>` (or a minimal Role) |
| 403 for another namespace | Binding only in the app's namespace | RoleBinding in the **target** namespace for the SA |
| `401 Unauthorized` / no token file | `automountServiceAccountToken: false` | Enable for that pod, or mount a projected token |
| App uses `default` SA and works "by accident" | Someone gave `default` a role | Dedicated SA per app (`oc create sa`, `oc set serviceaccount deploy/<d> <sa>`) |
| CronJob runs but fails with Forbidden | The Job's SA lacks the role | Bind the role to the CronJob's SA; test with `oc create job --from=cronjob/<cj> test-1` |

---

## 9. Pod rejected: "unable to validate against any security context constraint"

**Plain words:** the worker asked for a master key (root, host access, privileged mode) and nobody authorised their badge for it.

**Where to look:** the Deployment shows `0/1` and **no pod exists** – the error is on the **ReplicaSet** (or Job/DaemonSet), not on a pod:
```text
Warning  FailedCreate  replicaset/app-7c9…  Error creating: pods "app-7c9…" is forbidden:
  unable to validate against any security context constraint:
  [provider "anyuid": Forbidden: not usable by user or serviceaccount,
   spec.containers[0].securityContext.runAsUser: Invalid value: 0: must be in the ranges: [1000700000, 1000709999],
   provider "restricted-v2": Forbidden: …, provider "privileged": Forbidden: not usable by user or serviceaccount]
```
Read it as: *"for each SCC I tried, here's why it didn't fit"*.

**How admission picks an SCC:** it collects the SCCs the pod's **ServiceAccount** (or the creating user) may use, orders them by priority and restrictiveness, and takes the **first one the pod's request fits**. Default for everyone: **`restricted-v2`** – random UID from the namespace range, group 0, all capabilities dropped, no privilege escalation, no host access.

| The pod asks for… | Needs at least | Typical cause |
|---|---|---|
| `runAsUser: 0` / image `USER root` with `runAsNonRoot` false | `anyuid` (or `nonroot-v2` for a fixed non-root UID) | Vendor image or chart written for plain Kubernetes |
| `privileged: true`, host PID/IPC | `privileged` | Node agents, storage/CNI drivers |
| `hostNetwork` / `hostPort` | `hostnetwork-v2` | Network appliances |
| `hostPath` volume | `hostmount-anyuid` or `privileged` | Log/monitoring agents |
| Extra capability (e.g. `NET_ADMIN`) | A custom SCC allowing it | VPN/network tools |

```bash
oc adm policy scc-subject-review -f deploy.yaml               # which SCC would admit it (for the creating user)
oc adm policy scc-review -z <sa> -f deploy.yaml               # …for a specific ServiceAccount
oc get scc; oc describe scc anyuid
oc adm policy who-can use scc anyuid                          # who already may
```

**Right fix:** first change the **pod/image** to fit `restricted-v2` (see [§11](#11-pod-runs-but-gets-permission-denied)). Only if impossible: a dedicated ServiceAccount + the least-privileged SCC ([§12](#12-running-a-privileged-application-the-right-way)).

**After granting an SCC the pod still runs restricted?** The Deployment doesn't use that SA, or the pods weren't recreated. Check `spec.serviceAccountName`, then `oc rollout restart`.

---

## 10. Pod Security Admission warnings

Kubernetes' own **Pod Security Admission** (PSA) runs next to SCCs and checks pods against levels `privileged` / `baseline` / `restricted`, set per namespace by labels:

```bash
oc get ns <ns> --show-labels | tr ',' '\n' | grep pod-security
# pod-security.kubernetes.io/enforce=… / audit=… / warn=…
```

On OpenShift a label synchroniser sets these labels for user namespaces from the SCCs their ServiceAccounts can use, so you mostly see **warnings** (`Warning: would violate PodSecurity "restricted:latest": allowPrivilegeEscalation != false …`) while SCC admission is what actually admits or rejects. A warning is a hint the pod spec isn't hardened (set `allowPrivilegeEscalation: false`, `capabilities.drop: [ALL]`, `runAsNonRoot: true`, `seccompProfile: RuntimeDefault`). A real PSA **rejection** happens only where `enforce` is set to a stricter level – then the error names the PSA level, not an SCC.

---

## 11. Pod runs but gets "Permission denied"

**Plain words:** you're inside, but the cupboard is locked to someone else.

```text
nginx: [emerg] mkdir() "/var/cache/nginx/client_temp" failed (13: Permission denied)
bind() to 0.0.0.0:80 failed (13: Permission denied)
```

```bash
oc get pod <p> -o jsonpath='{.metadata.annotations.openshift\.io/scc}{" "}{.spec.containers[0].securityContext.runAsUser}{"\n"}'
oc exec <p> -- id                          # uid=1000xxxxxx gid=0(root) groups=0(root),1000xxxxxx
oc exec <p> -- ls -ld <dir>                # who owns the folder, does group 0 have write?
oc get ns <ns> -o jsonpath='{.metadata.annotations.openshift\.io/sa\.scc\.uid-range}{"\n"}'
```

| Cause | Fix (in the image or the deployment, not the cluster) |
|---|---|
| Folder owned by root, writable only by the owner | Build: `chgrp -R 0 <dir> && chmod -R g=u <dir>` – the random UID is always in group 0 |
| Port below 1024 (80/443) | Listen on 8080/8443; the Service maps 80 → 8080 |
| App writes to a read-only image path | Mount an `emptyDir` or PVC there |
| Image hard-codes `USER 1001` and checks it | Make it UID-agnostic, or `nonroot-v2` with a fixed UID via a dedicated SA |
| Volume files owned by another UID | `fsGroup` (allowed range) / fix ownership on the storage side |

Examples: [KH-03](../drills/kustomize-helm/KH-03-helm-public-chart-restricted-scc.md) (`nginx` → `nginx-unprivileged`), [RCA-004](../rca/RCA-004-image-tag-and-root-only-httpd.md) (root-only httpd).

---

## 12. Running a privileged application the right way

When an app genuinely needs more (a node agent, a legacy vendor image you can't rebuild):

```bash
oc create sa <app>-sa -n <ns>                                    # 1. its own identity
oc adm policy add-scc-to-user anyuid -z <app>-sa -n <ns>         # 2. least SCC that fits (anyuid < privileged)
oc set serviceaccount deployment/<app> <app>-sa -n <ns>          # 3. the workload uses it (triggers a rollout)
oc get pod -l app=<app> -n <ns> -o jsonpath='{.items[0].metadata.annotations.openshift\.io/scc}{"\n"}'   # 4. verify
oc exec deploy/<app> -n <ns> -- id                               # 5. UID as intended
```

**Never:** grant to `default`, to `system:authenticated`, or to a whole group; use `privileged` when `anyuid` is enough; leave the grant undocumented. Record *why*, *who approved* and *when to review*. To undo: `oc adm policy remove-scc-from-user anyuid -z <app>-sa -n <ns>`.

(Behind the scenes, `add-scc-to-user` creates a RoleBinding to the ClusterRole `system:openshift:scc:<scc>` – so SCC usage is itself RBAC, and shows up in `who-can use scc <name>`.)

---

## 13. Test toolkit

| Need | Command |
|---|---|
| Who am I, which groups? | `oc auth whoami` |
| Would X be allowed? | `oc auth can-i <verb> <resource> -n <ns> --as=<user> [--as-group=<g>]` |
| Everything I may do here | `oc auth can-i --list -n <ns>` |
| Who may do X? | `oc adm policy who-can <verb> <resource> -n <ns>` |
| Bindings in a project / cluster | `oc get rolebindings -n <ns> -o wide` · `oc get clusterrolebindings -o wide` |
| Test as a real user without losing my session | `oc login -u <user> … --kubeconfig=/tmp/kc-<user>` |
| OAuth healthy? | `oc get co authentication` · `oc get pods -n openshift-authentication` |
| Wait for OAuth after a change | `until oc get co authentication -o jsonpath='{.status.conditions[?(@.type=="Available")].status}' \| grep -q True; do sleep 5; done` |
| Why was the pod not created? | `oc describe rs <rs>` → Events |
| Which SCC would fit? | `oc adm policy scc-subject-review -f <file>` · `scc-review -z <sa> -f <file>` |
| Which SCC did it get? | `oc get pod <p> -o jsonpath='{.metadata.annotations.openshift\.io/scc}'` |
| Which UID range? | `oc get ns <ns> -o jsonpath='{.metadata.annotations.openshift\.io/sa\.scc\.uid-range}'` |
| What the app's SA can do | `oc auth can-i --list --as=system:serviceaccount:<ns>:<sa> -n <ns>` |

---

## 14. L4 interview drill

1. **"A developer gets Forbidden creating a Deployment in their project. Walk me through it."** → read the error (user, verb, resource, namespace) → `oc auth whoami` (groups on the token) → `oc get rolebindings -o wide` → `can-i --as` → fix the binding; if just added to a group, fresh login.
2. **"`can-i --as=user --as-group=devs` says yes, but the user is still refused. Why?"** → impersonation asserts the group; the user's real token doesn't carry it yet → `oc auth whoami`, new login.
3. **"Explain authentication vs authorization vs admission."** → who are you (token, 401) / may you (RBAC, 403) / may this object exist as specified (SCC/PSA/quota, FailedCreate).
4. **"How do you add an LDAP or HTPasswd provider without locking anyone out?"** → back up `oauth/cluster`, server dry run, append to `spec.identityProviders`, watch `co authentication`, test with a separate kubeconfig.
5. **"We deleted a user but they logged in again."** → User deleted before the OAuth server reloaded the Secret; `claim` mapping re-created it; order: file → wait → prove fail → User → Identity.
6. **"How would you stop users creating projects?"** → remove `system:authenticated:oauth` from the `self-provisioners` ClusterRoleBinding and set `autoupdate: "false"`; offer a request process or project template.
7. **"How do you remove kubeadmin safely?"** → another cluster-admin (group) first, log in as it, then delete the `kubeadmin` Secret in `kube-system`.
8. **"A pod is rejected with 'unable to validate against any security context constraint'. What do you check?"** → ReplicaSet events, what the pod asks for (UID 0, privileged, host*), its ServiceAccount, `scc-subject-review` → fix the image first, else dedicated SA + least SCC.
9. **"Why does an image that works on EKS crash on OpenShift?"** → restricted-v2: random UID in group 0, no root, no low ports → group-0 writable dirs, port 8080 ([KH-03](../drills/kustomize-helm/KH-03-helm-public-chart-restricted-scc.md)).
10. **"Why not just grant anyuid to default?"** → every pod in the namespace could run as root; invisible exception; audit finding → dedicated SA, documented.
11. **"An operator/CronJob gets 403 calling the API."** → identity is `system:serviceaccount:<ns>:<sa>`; bind a minimal Role to that SA in the target namespace; test with `can-i --as=system:serviceaccount:…`.
12. **"ClusterRole vs Role, RoleBinding vs ClusterRoleBinding – when each?"** → definition reuse vs scope; ClusterRole + RoleBinding = one namespace; ClusterRoleBinding only for genuinely cluster-wide access.

---

Related: [AU-01](../drills/authentication/AU-01-deleted-user-came-back.md) · [KH-03](../drills/kustomize-helm/KH-03-helm-public-chart-restricted-scc.md) · [RCA-004](../rca/RCA-004-image-tag-and-root-only-httpd.md) · [DO280 scenario bank – Ch 3 and Ch 8](../scenarios/DO280-RCA-scenario-bank.md) · [L2/L3 playbook SOP-15](L2-L3-operations-playbook.md) · [oc command bank – security](oc-command-bank.md)
