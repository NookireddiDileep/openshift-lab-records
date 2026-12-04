# AU-01 – The deleted user who came back (HTPasswd, users, groups)

| Quick facts | |
|---|---|
| **Date and duration** | 2026-12-04, about 75 minutes |
| **Platform** | Shared lab OpenShift 4.19 with **one** control-plane node (one `oauth-openshift` pod); existing LDAP identity provider used by every lab user |
| **Symptom 1** | User added to a group with `edit` – `oc auth can-i --as … --as-group …` says **yes**, but the real user gets **Forbidden** |
| **Symptom 2** | User removed from the htpasswd Secret and their User/Identity deleted – they **log in again** and the User reappears with a **new UID** |
| **Root causes** | (1) The user's existing token still carried the old group list. (2) The OAuth server hadn't reloaded the Secret yet; the login it accepted re-created the User |
| **Fix** | (1) Fresh login, check with `oc auth whoami`. (2) Wait for the OAuth pod to roll and prove the login fails, **then** delete User and Identity |

---

## 1. Problem statement

Add an **HTPasswd identity provider** next to the cluster's existing LDAP provider **without disturbing anyone's login**, then do the full user lifecycle an admin is asked for: create users, give a group permissions on a project, change a password, and **delete a user completely**.

---

## 2. Detailed description of the problem

**What happened (the story).** The provider went in cleanly. A test user logged in, was added to a group with `edit` on a project – and was still refused. Later, a second user was deleted from the password file and their User and Identity objects were removed. One minute later they logged in successfully, and the User object was back.

**In plain words.** OpenShift's login service (the **OAuth server**) reads its settings from one cluster object, `oauth/cluster`, which holds a **list of identity providers**. An HTPasswd provider is an Apache-style password file stored as a Secret. Nothing in OpenShift reacts instantly:
- a user's **token** carries the groups that were true when it was checked, so a new group doesn't apply until the token is checked again;
- a changed password Secret is copied by the authentication operator and only used **after the OAuth pod restarts** – until then the old passwords still work, and any successful login creates the User again.

**What you need to know to understand it:**

| Term | Simple meaning |
|---|---|
| **`oauth/cluster`** | The single cluster object listing all identity providers. Replacing the list removes everyone else's login |
| **HTPasswd provider** | Password file (bcrypt hashes) in a Secret in `openshift-config`; the key must be named `htpasswd` |
| **User / Identity** | Created on **first login**: `User` = the person, `Identity` = `<provider>:<username>` link |
| **Group** | OpenShift object listing user names; RoleBindings can target it |
| **`oc auth whoami`** | Shows the user **and groups** the API server sees for your token |
| **`authentication` cluster operator** | Rolls the `oauth-openshift` pods when the OAuth config or its Secrets change |

**Why this problem is tricky:** every command reports success (`created`, `data updated`, `deleted`, `can-i: yes`). The real state only shows when you test **as the user, after the OAuth pod has rolled**.

---

## 3. Lab setup

**Safety on a shared cluster:** back up, dry-run, then **append** to the provider list with a JSON patch (`/identityProviders/-`). Never `oc edit`/`oc apply` the whole list – the existing LDAP provider is how everyone logs in. Log in as test users with a **separate kubeconfig** so the admin session is never replaced.

```bash
mkdir -p ~/auth-lab && cd ~/auth-lab

# 0. Look and back up
oc get oauth cluster -o yaml > oauth-backup-$(date +%F).yaml      # keep off Git (internal hostnames)
oc get oauth cluster -o jsonpath='{range .spec.identityProviders[*]}{.name}{" ("}{.type}{")"}{"\n"}{end}'
oc get pods -n openshift-authentication
which htpasswd

# 1. Password file (bcrypt) and Secret – key name "htpasswd"
htpasswd -c -B -b lab-users.htpasswd lab-admin 'Adm1n#Lab'
htpasswd -B -b lab-users.htpasswd lab-dev1 'Dev1#Lab'
htpasswd -B -b lab-users.htpasswd lab-dev2 'Dev2#Lab'
oc create secret generic lab-htpasswd --from-file=htpasswd=lab-users.htpasswd -n openshift-config

# 2. Preview (server dry run), then append the provider
P='[{"op":"add","path":"/spec/identityProviders/-","value":{"name":"lab-htp","mappingMethod":"claim","type":"HTPasswd","htpasswd":{"fileData":{"name":"lab-htpasswd"}}}}]'
oc patch oauth cluster --type json --dry-run=server -p "$P" \
  -o jsonpath='{range .spec.identityProviders[*]}{.name}{" ("}{.type}{")"}{"\n"}{end}'
oc patch oauth cluster --type json -p "$P"
oc get pods -n openshift-authentication -w
oc get co authentication

# 3. Log in as a test user (separate kubeconfig)
API=$(oc whoami --show-server)
oc login -u lab-dev1 -p 'Dev1#Lab' $API --kubeconfig=/tmp/kc-dev1 --insecure-skip-tls-verify
oc get users,identities | grep lab-

# 4. Group + permissions, then test as the REAL user
oc new-project auth-lab
oc adm groups new lab-devs lab-dev1 lab-dev2
oc adm policy add-role-to-group edit lab-devs -n auth-lab
oc auth can-i create deployments -n auth-lab --as=lab-dev1 --as-group=lab-devs
oc get pods -n auth-lab --kubeconfig=/tmp/kc-dev1                       # ← Forbidden (symptom 1)
oc auth whoami --kubeconfig=/tmp/kc-dev1
oc login -u lab-dev1 -p 'Dev1#Lab' $API --kubeconfig=/tmp/kc-dev1 --insecure-skip-tls-verify >/dev/null
oc auth whoami --kubeconfig=/tmp/kc-dev1 | grep Groups
oc get pods -n auth-lab --kubeconfig=/tmp/kc-dev1

# 5. Change a password
oc extract secret/lab-htpasswd -n openshift-config --to=. --confirm
htpasswd -B -b htpasswd lab-dev1 'NewDev1#Lab'
oc set data secret/lab-htpasswd -n openshift-config --from-file=htpasswd=htpasswd
oc get pods -n openshift-authentication -w
oc login -u lab-dev1 -p 'Dev1#Lab'    $API --kubeconfig=/tmp/kc-test --insecure-skip-tls-verify 2>&1 | tail -1
oc login -u lab-dev1 -p 'NewDev1#Lab' $API --kubeconfig=/tmp/kc-test --insecure-skip-tls-verify 2>&1 | tail -1

# 6. Delete a user – the WRONG order (symptom 2)
oc login -u lab-dev2 -p 'Dev2#Lab' $API --kubeconfig=/tmp/kc-dev2 --insecure-skip-tls-verify >/dev/null
htpasswd -D htpasswd lab-dev2
oc set data secret/lab-htpasswd -n openshift-config --from-file=htpasswd=htpasswd
oc delete user lab-dev2; oc delete identity lab-htp:lab-dev2
oc adm groups remove-users lab-devs lab-dev2
oc login -u lab-dev2 -p 'Dev2#Lab' $API --kubeconfig=/tmp/kc-dev2 --insecure-skip-tls-verify 2>&1 | tail -1
oc get users,identities | grep lab-dev2

# 7. Fix: wait for the OAuth roll, prove the login fails, then delete
until oc get co authentication -o jsonpath='{.status.conditions[?(@.type=="Available")].status}' | grep -q True; do sleep 5; done
oc login -u lab-dev2 -p 'Dev2#Lab' $API --kubeconfig=/tmp/kc-dev2 --insecure-skip-tls-verify 2>&1 | tail -1
oc delete user lab-dev2 --ignore-not-found; oc delete identity lab-htp:lab-dev2 --ignore-not-found
oc get users,identities | grep lab-dev2 || echo "lab-dev2 gone"
rm -f htpasswd /tmp/kc-test /tmp/kc-dev2
```

---

## 4. My lab execution summary

| # | Step | Result |
|---|---|---|
| 1 | Back up and inspect `oauth/cluster` | One provider: LDAP (used by every lab user); `generation: 15`; `last-applied-configuration` annotation **stale** (describes an old HTPasswd-only list); one `oauth-openshift` pod |
| 2 | Password file + Secret | 3 users, hashes `$2y$05$` (bcrypt); Secret decodes back identically |
| 3 | Server dry run of the append | Result list: LDAP + `lab-htp`; generation still 15 |
| 4 | Real append | generation 16; new auth pod **Pending 25 s** until the old one stopped, `1/1` after 27 s; operator `True False False` |
| 5 | First login as `lab-dev1` | Login OK; User + Identity `lab-htp:lab-dev1` created; admin session untouched |
| 6 | Group `lab-devs` + `edit` | `can-i --as --as-group` → **yes**; real `oc get pods` → ❌ **Forbidden** |
| 7 | `oc auth whoami` | Groups: `[system:authenticated:oauth system:authenticated]` – no `lab-devs` |
| 8 | Fresh login, `whoami` again | Groups include **`lab-devs`**; `can-i` yes; `No resources found` ✅ |
| 9 | Password change | Auth pod rolled (27 s); old password **rejected**, new **accepted** ✅ |
| 10 | Delete `lab-dev2` (Secret → User → Identity → group) | All deleted; group shows `lab-dev1` only |
| 11 | Login as `lab-dev2` straight away | ❌ **Login succeeded** – auth pod still the old one (age 9m52s) |
| 12 | Check objects | `lab-dev2` User **back, with a new UID** |
| 13 | Login during the roll | `Unable to connect to the server: EOF`; operator `Available=False` – no OAuth pod |
| 14 | Wait for `Available=True`, login again | `Verify you have provided the correct credentials.` ✅; delete User + Identity; `lab-dev2 gone` |

---

## 5. Observations

### 5.1 The stale annotation – why `oc apply` on this object is dangerous
```text
kubectl.kubernetes.io/last-applied-configuration: |
  {..."spec":{"identityProviders":[{"htpasswd":{"fileData":{"name":"<old-htpasswd-secret>"}},…,"type":"HTPasswd"}]}}
spec:
  identityProviders:
  - ldap: …
    name: corp-ldap
    type: LDAP
```
The annotation and the live spec disagree. An `oc apply` would compute its change against the old list and could replace the LDAP provider – locking every user out.

### 5.2 Server dry run proves the append keeps LDAP
```text
corp-ldap (LDAP)
lab-htp (HTPasswd)
15                    ← generation unchanged: nothing applied
```

### 5.3 One control-plane node = a login gap on every change
```text
oauth-openshift-<new>   0/1   Pending             0   25s
oauth-openshift-<old>   0/1   Completed           0   46h
oauth-openshift-<new>   1/1   Running             0   27s
authentication   False   True   False   OAuthServerDeploymentAvailable: no oauth-openshift … pods available on any node
```
The new pod can't share a node with the old one (anti-affinity), so the old one stops first.

### 5.4 Impersonation said yes, the real user was refused
```text
$ oc auth can-i create deployments -n auth-lab --as=lab-dev1 --as-group=lab-devs
yes
$ oc get pods -n auth-lab --kubeconfig=/tmp/kc-dev1
Error from server (Forbidden): pods is forbidden: User "lab-dev1" cannot list resource "pods" …
$ oc auth whoami --kubeconfig=/tmp/kc-dev1
Groups   [system:authenticated:oauth system:authenticated]
```
After a fresh login:
```text
Groups   [lab-devs system:authenticated:oauth system:authenticated]
yes
No resources found in auth-lab namespace.
```

### 5.5 The deleted user came back
```text
user/lab-dev2       c8da6033-…   lab-htp:lab-dev2      ← before delete
… deleted …
NAME                       READY   STATUS    AGE
oauth-openshift-<step9>    1/1     Running   9m52s    ← Secret change not loaded yet
Using project "…".                                    ← lab-dev2 login SUCCEEDED
user/lab-dev2       9ac1417f-…   lab-htp:lab-dev2      ← new UID = re-created
```

### 5.6 Final proof
```text
authentication   True   False   False   1s
Verify you have provided the correct credentials.
lab-dev2 gone
```

---

## 6. Lab results

| Check | Result |
|---|---|
| HTPasswd provider added, LDAP untouched | ✅ |
| Users created on first login | ✅ |
| Group permissions effective for the real user | ✅ after a fresh login |
| Password change | ✅ old rejected, new accepted – after the pod roll |
| User fully deleted | ✅ only with the right order |
| Cost on a one-node control plane | ~30 s of failed logins for **everyone** per change |

---

## 7. Detailed solution explanation (RCA)

**Symptom 1 – Forbidden despite the group.** `oc auth can-i --as=user --as-group=group` asks *"would this user, **if** in this group, be allowed?"* – it tests the RoleBinding, not the membership. The real request used `lab-dev1`'s existing token, whose group list had been worked out when it was first checked – before `lab-devs` existed. A fresh login produced a token carrying `lab-devs`, and the RoleBinding applied.

**Symptom 2 – the deleted user came back.** Deleting a user touches three places with different timing:
1. **The htpasswd Secret** – the authentication operator notices the change, copies it into `openshift-authentication` and rolls the OAuth pod. This took **several minutes**; until then the running OAuth server still had the old file.
2. **The User and Identity objects** – deleted instantly.
3. **Group memberships** – removed instantly.

The test login arrived between 2 and 1: the old OAuth server accepted the password, found no User for that identity and **created a new one** (new UID). The fix is ordering: change the Secret → wait until the `authentication` operator is `Available=True` with a new pod → prove the login fails → delete User and Identity → remove from groups.

**What deleting only one part does:**
- Only the htpasswd line → login fails, but User/Identity stay with their role bindings (clutter, audit finding).
- Only the User → the next login re-creates it (`mappingMethod: claim`).
- Only the Identity → the next login fails with *identity already mapped* or creates a fresh one, depending on mapping – messy.

**Prevention / habits.**
1. Cluster-wide change: **back up → `--dry-run=server` → apply → watch the operator → test as the user**.
2. Append identity providers with a JSON patch; never `apply` or replace the list.
3. Verify permissions as the **real user with a fresh login**; `oc auth whoami` shows the groups.
4. After any Secret change: wait for `oc get co authentication` → `True False False` (an `until` loop) before testing.

---

## 8. Learnings

1. **`oauth/cluster` is shared by everyone.** One bad edit locks out every user; existing tokens keep working, so the damage often shows only at the next login.
2. **Stale `last-applied-configuration` + `oc apply` = danger** on objects others edit by hand.
3. **Server dry run** (`--dry-run=server -o jsonpath`) shows exactly what a change will produce, validated by the API server.
4. **Impersonation tests the policy, not the person.** Test with the real user and a fresh token.
5. **Nothing in OAuth is instant:** the operator copies Secrets and rolls pods; wait for `Available=True`.
6. **Delete a user in order:** file → wait → prove login fails → User → Identity → groups.
7. **Single control plane:** every identity change is a short login outage – plan changes for quiet times.

**Interview lines:**
- *"I add identity providers with a JSON patch that appends to `spec.identityProviders`, after a server-side dry run – never by replacing the list."*
- *"If a user is Forbidden right after being added to a group, I check `oc auth whoami`; usually they need a fresh login."*
- *"To delete an HTPasswd user I update the Secret, wait for the OAuth pods to roll and prove the login fails, then delete the User and Identity – otherwise the next login re-creates them."*

Related: [DO280 scenario bank P20–P26](../../scenarios/DO280-RCA-scenario-bank.md#ch-3--authentication-and-authorization) · [L2/L3 playbook SOP-15](../../reference/L2-L3-operations-playbook.md)
