# CE-009 — Cluster access from scratch: every way in, and every way back in

> **In one sentence:** every request to OpenShift must carry a proof of identity (a token or a certificate), and emergency access is a planned ladder of proofs that still work when the normal ones break: a break-glass user, the installer's certificate, the recovery kubeconfig on every master, the node shell, and finally the console and an etcd backup.

**Who this is for:** beginners (sections 1–3), engineers (sections 4–7) and anyone preparing for senior or architect roles (sections 8–11).

**Builds on:**
- [CE-003 – objects](CE-003-openshift-objects-from-scratch.md): users, groups, tokens and RoleBindings are objects too
- [CE-004 – controllers](CE-004-openshift-controllers-from-scratch.md): the operators that keep the API server's certificates and kubeconfigs up to date
- [Access path decoder](../reference/access-path-decoder.md): troubleshooting `401` and `403` checkpoint by checkpoint. This article covers **how access is built and recovered**; the decoder covers **why one request was refused**

### The names, in full

| Short name | Full form | Plain meaning |
| --- | --- | --- |
| **API server** | **kube-apiserver** | The only front door of the cluster. Every request goes through it |
| **OAuth** | **Open Authorization** | The standard behind OpenShift's login service: it checks your password with an identity provider and gives you a token |
| **IdP** | **Identity Provider** | Where users and passwords really live: LDAP, htpasswd, Keycloak/SSO, GitHub… |
| **LDAP** | **Lightweight Directory Access Protocol** | The company directory (Active Directory, Red Hat IdM) |
| **RBAC** | **Role-Based Access Control** | The rules that say what each identity may do |
| **CA** | **Certificate Authority** | The cluster's own "passport office" that signs certificates |
| **kubeconfig** | Kubernetes configuration file | Your keyring: the API address, how to trust it, and your proof of identity |
| **etcd** | "/etc distributed" | The cluster's database. Every object lives here |
| **crictl** | **CRI** (Container Runtime Interface) **control** | Talks to CRI-O directly on a node, with no API server needed |

---

## 1. The idea in plain words

Imagine an office building with **one entrance and one security desk** (the API server). Every person and every machine that wants anything (read a file, open a room, change a rule) must go through that desk, every single time.

The desk asks two questions:

1. **"Who are you?"** You show a proof: a visitor badge, a staff ID card or a machine key-card. **Fail this and you get `401 Unauthorized`.**
2. **"Are you allowed to do this?"** The desk checks the rulebook for that identity. **Fail this and you get `403 Forbidden`.**

Now imagine the badge printer breaks, or the company's staff directory goes offline, or the front door's lock jams. The building still needs a way in for the people who fix it. **Emergency access is that plan**: a ladder of other doors, each one working when the one before it has failed, and each one locked away until it's needed.

### Coming from RHEL?

You already know every rung of this ladder from Linux servers:

| On a RHEL server | On OpenShift |
| --- | --- |
| Log in with your LDAP account (sssd) | Log in through OAuth with the LDAP identity provider |
| A local `root` password in a sealed envelope, for when LDAP is down | A **break-glass user**: `kubeadmin`, or a local htpasswd admin |
| An SSH key that skips passwords | A **client certificate** in a kubeconfig, which skips OAuth |
| `sudo -i` on the box itself when remote tools fail | The **recovery kubeconfig** on a master, which talks to `localhost` |
| `systemctl`, `journalctl`, `ps` when the application's own tools are dead | `crictl`, `journalctl -u kubelet`, static pod files: no API needed |
| Rescue mode from the iLO/iDRAC/vCenter console; restore from backup | The node **console**; **etcd backup and restore** |

The difference is that on OpenShift the most powerful proofs are **files**. Whoever holds the file holds the cluster.

---

## 2. The three kinds of proof

The API server accepts exactly three kinds of proof:

| Proof | Like… | Who uses it | How the API server checks it |
| --- | --- | --- | --- |
| **OAuth access token** | A visitor badge printed at reception, valid for a day | People: `oc login`, the web console | Looks the token up: it's stored as an object, by its hash. Tokens start with `sha256~` |
| **Client certificate** | A staff ID card signed by the building | `system:admin`, kubelets, operators, the control plane itself | Checks the **signature** against the cluster's CA. **No OAuth, no database lookup** |
| **ServiceAccount token** | A machine's key-card | Pods and apps calling the API | A signed token, mounted in every pod at `/var/run/secrets/kubernetes.io/serviceaccount/token`, refreshed by the kubelet about every hour |

**The key insight for emergencies:** OAuth is **only one way of getting a proof**. A certificate is checked by the API server on its own. So when OAuth or the identity provider breaks, certificate-based access still works. Every rung of the emergency ladder below is a proof that **skips whatever is broken**.

### What's inside a kubeconfig

```yaml
clusters:
- cluster:
    server: https://api.<cluster-domain>:6443        # 1. where the desk is
    certificate-authority-data: <CA certificate>       # 2. how to trust the desk
users:
- user:
    token: sha256~...                                  # 3a. your proof: a token…
    # client-certificate-data: …                       # 3b. …or a certificate and key
contexts:
- context: {cluster: ..., user: ..., namespace: ...}   # which proof, for which desk
current-context: ...
```

`oc login` writes a **token** into `~/.kube/config`. The installer writes a **certificate** into `auth/kubeconfig`. Every master keeps four more on disk (section 4).

---

## 3. The normal way in, step by step

```
You: oc login https://api.<cluster-domain>:6443 -u alice
 │
 ├─1→ oc asks the API server: "where is your OAuth server?"
 ├─2→ oc sends alice's password to the OAuth server (oauth-openshift pods)
 ├─3→ OAuth asks the identity provider (here: LDAP) "is this password right?"
 ├─4→ OAuth records who alice is: a User object and an Identity object (LDAP:alice → User alice)
 ├─5→ OAuth issues a token, stores only its hash as an OAuthAccessToken object,
 │    and gives the token to oc (client: openshift-challenging-client)
 └─6→ oc saves the token in ~/.kube/config
 
Every command afterwards:
 oc get pods → API server → "who is sha256~…?" → alice, groups [...] → RBAC → allowed / 403
```

Facts worth knowing:

- **Tokens last 24 hours by default** (`86400` seconds). `oc get oauth cluster -o jsonpath='{.spec.tokenConfig}'` is empty when the default is used.
- The **web console** logs in the same way, but as `openshift-browser-client`.
- `oc whoami -t` prints your token. **Never paste it anywhere:** anyone holding it is you, until it expires.
- See your own tokens: `oc get useroauthaccesstokens`. Log out properly (which deletes the token): `oc logout`.
- OAuth depends on: the `authentication` ClusterOperator, the `oauth-openshift` pods, the Route that exposes them, and **the identity provider being reachable**. Any one of these breaking means **nobody can log in with a password**.

---

## 4. The kubeconfigs every master keeps

On every control-plane node, the kube-apiserver operator keeps four ready-made kubeconfigs, readable by root only:

```
/etc/kubernetes/static-pod-resources/kube-apiserver-certs/secrets/node-kubeconfigs/
├── localhost.kubeconfig            → https://localhost:6443
├── localhost-recovery.kubeconfig   → https://localhost:6443, with its own serving certificate
├── lb-int.kubeconfig               → through the internal API load balancer
└── lb-ext.kubeconfig               → through the external API load balancer
```

Four files, four paths to the same API server. If `localhost` works but `lb-ext` doesn't, the problem is the **load balancer or DNS**, not the API server. That alone is a useful diagnosis.

**`localhost-recovery.kubeconfig`** is the one recovery procedures use. It connects to `localhost`, and the API server answers with a **dedicated recovery serving certificate**, so it keeps working when the external certificates, the load balancer or DNS are broken.

What's inside (from a real cluster):

```
$ oc whoami
system:admin

$ openssl x509 -noout -subject -enddate   (on its client certificate)
subject=O=system:masters, CN=system:admin
notAfter=… about two years ahead
```

### `system:masters`: the group RBAC can't touch

`O=system:masters` puts this certificate in Kubernetes' built-in **superuser group**. The API server allows every request from `system:masters` **without consulting RBAC**, and removing RoleBindings or ClusterRoleBindings changes nothing. A certificate can't be "logged out" either: it works until it **expires** or the CA that signed it is replaced.

That's what makes it the perfect emergency key, and the most dangerous file on the cluster.

---

## 5. The emergency access ladder

Each rung is for when the one above it has failed.

| Rung | What's broken | Way in | Still needs |
| --- | --- | --- | --- |
| **0 · Normal login** | Nothing | `oc login`, web console | OAuth + identity provider + API + load balancer |
| **1 · Break-glass user** | The identity provider (LDAP/SSO down, misconfigured) | `kubeadmin`, or a local **htpasswd** admin | OAuth + API + load balancer |
| **2 · Installer kubeconfig** | OAuth itself | `auth/kubeconfig` from the install: a `system:admin` certificate | API + load balancer, and the file |
| **3 · Recovery kubeconfig** | Load balancer, DNS, external API certificates | SSH to a master → `localhost-recovery.kubeconfig` | SSH key + a running API server |
| **4 · Node shell, no API** | The API server or etcd | SSH → `crictl`, `journalctl`, static pod files | SSH key + the node running |
| **5 · Console and backups** | SSH key lost, or etcd quorum lost | Machine console (vCenter, iLO/iDRAC, cloud serial console); etcd restore | A console account, and a **recent etcd backup** |

### Rung 1: the break-glass user

```bash
oc login -u kubeadmin -p "$(cat <install-dir>/auth/kubeadmin-password)" https://api.<cluster-domain>:6443
```

`kubeadmin` is the **temporary bootstrap admin** the installer creates. Red Hat's advice is to remove it once a real identity provider works:

1. Give `cluster-admin` to a real **group** and log in as a member to test it.
2. Only then: `oc delete secret kubeadmin -n kube-system`.

**Deleting it is permanent:** there's no documented way to bring it back. So don't leave rung 1 empty. Replace it with a **deliberate break-glass user**: one local htpasswd admin, added as a second identity provider beside LDAP, with its password in a vault. When LDAP is down, that login still works.

### Rung 2: the installer's kubeconfig

```bash
export KUBECONFIG=<install-dir>/auth/kubeconfig
oc whoami          # system:admin
```

A `system:admin` client certificate: **OAuth plays no part**, so it works when the authentication operator is degraded or `oauth/cluster` has a bad change. It still goes through the API's load balancer and DNS. **Store it in a vault, never on a laptop or in Git.**

### Rung 3: the recovery kubeconfig

```bash
ssh core@<master-ip>                       # the installer's SSH key
sudo -i
export KUBECONFIG=/etc/kubernetes/static-pod-resources/kube-apiserver-certs/secrets/node-kubeconfigs/localhost-recovery.kubeconfig
oc whoami          # system:admin
oc get nodes
oc get co          # which operator is broken?
```

Use it to fix what broke the outside path: a bad API certificate, a wrong `apiserver/cluster` change, pending CSRs after a long shutdown (`oc get csr`, then approve them).

> In the lab (section 8) I reached the node with `oc debug node/…` because the API was healthy. In a real emergency the API path may be the thing that's broken, so plan for **SSH**.

### Rung 4: the node shell, with no API at all

The control plane runs as **static pods**: plain files the **kubelet** reads from disk and runs **without asking the API server**:

```bash
ls /etc/kubernetes/manifests
# etcd-pod.yaml  kube-apiserver-pod.yaml  kube-controller-manager-pod.yaml  kube-scheduler-pod.yaml  …

crictl ps -a --name kube-apiserver               # is it running, restarting, exited?
crictl logs --tail 50 <container-id>             # why?
crictl ps --name etcdctl                         # the etcd pod has an etcdctl helper container
crictl exec <etcdctl-container-id> etcdctl endpoint health -w table
journalctl -u kubelet --since "15 min ago" --no-pager | tail
journalctl -u crio --since "15 min ago" --no-pager | tail
```

This is where a RHEL background pays off: it's process, log and service troubleshooting on a Linux host.

### Rung 5: console and backups

- **SSH key lost:** use the machine's console (vCenter, iLO/iDRAC, cloud serial console). Red Hat has a documented procedure for regaining node access when the API is down and the key is lost.
- **etcd quorum lost** (most masters gone or corrupted): restore from backup with Red Hat's documented disaster-recovery procedure. Taking the backup is one command on a master:

```bash
/usr/local/bin/cluster-backup.sh /home/core/assets/backup
```

**No backup means rung 5 doesn't exist.** Schedule it, copy it off the cluster, and test a restore.

---

## 6. Designing break-glass access (the architect's job)

Emergency access is designed **before** the outage, and tested like a fire drill:

| Decide | Good practice |
| --- | --- |
| Which rungs exist | All six. In particular, don't delete `kubeadmin` without replacing rung 1 |
| Where each credential lives | Installer `auth/` directory, htpasswd password, SSH private key: in a **vault** with access logging, never on laptops, never in Git |
| Who can open the vault | Two named people at least; opening it raises an alert |
| Expiry | Track the end date of the installer and recovery certificates; check them in a monthly job |
| Audit | Use of `system:admin` shows in the API audit log. Alert on it outside planned work |
| Drills | Once a quarter: log in with rungs 1–3 on a test cluster, run `etcdctl endpoint health` via `crictl`, restore a backup |
| After use | Rotate whatever was used (password, SSH key) and write an incident record |

---

## 7. Comparing the rungs at a glance

| | Needs OAuth? | Needs identity provider? | Needs API load balancer? | Needs SSH? | Revocable by RBAC? |
| --- | --- | --- | --- | --- | --- |
| Normal login | Yes | Yes | Yes | No | Yes |
| Break-glass htpasswd user | Yes | No (local) | Yes | No | Yes |
| `kubeadmin` | Yes | No (built in) | Yes | No | Yes (delete the Secret) |
| Installer kubeconfig | No | No | Yes | No | **No** (`system:masters`) |
| Recovery kubeconfig | No | No | No | Yes | **No** (`system:masters`) |
| Node shell (`crictl`) | No | No | No | Yes | Not an API identity |

---

## 8. Try it yourself (read-only)

These checks change nothing. Run them on a cluster where you have `cluster-admin`.

**A1. Your normal login**

```bash
oc whoami
oc whoami -t | cut -c1-8                     # only the prefix: never share the full token
oc get useroauthaccesstokens -o custom-columns=CLIENT:.clientName,EXPIRES:.expiresIn,CREATED:.metadata.creationTimestamp
oc get oauth cluster -o jsonpath='{.spec.tokenConfig}{"\n"}'
```

**A2. Which identity providers, and is rung 1 there?**

```bash
oc get oauth cluster -o jsonpath='{range .spec.identityProviders[*]}{.name}{"\t"}{.type}{"\n"}{end}'
oc get secret kubeadmin -n kube-system -o name
oc get co authentication
```

**A3. The kubeconfigs on a master**

```bash
oc debug node/<master> -n default
chroot /host
cd /etc/kubernetes/static-pod-resources/kube-apiserver-certs/secrets/node-kubeconfigs
ls -l
grep server: *.kubeconfig
```

**A4. Use the recovery kubeconfig** (still on the node)

```bash
export KUBECONFIG=$PWD/localhost-recovery.kubeconfig
oc whoami
oc get nodes
grep client-certificate-data localhost-recovery.kubeconfig | awk '{print $2}' | base64 -d | openssl x509 -noout -subject -enddate
```

**A5. The control plane without the API** (still on the node)

```bash
ls /etc/kubernetes/manifests
crictl ps --name '^(kube-apiserver|etcd)$'
journalctl -u kubelet --since "10 min ago" --no-pager | tail -3
exit; exit
```

**Rules for this lab:** don't copy any kubeconfig off the node, and don't paste a file's contents or a full token anywhere.

### My lab results (OpenShift 4.19, 2-node lab cluster)

| # | Result | The detail worth noticing |
| --- | --- | --- |
| A1 | Token prefix `sha256~`; client `openshift-challenging-client`; expires in `86400` s; `tokenConfig` empty | `oc login` tokens last 24 hours by default |
| A2 | **One** identity provider (type LDAP); `secret/kubeadmin` **still exists** | If LDAP fails, `kubeadmin` is the only password login left. On a production cluster, replace it with a vaulted htpasswd admin before deleting it |
| A3 | `lb-ext`, `lb-int`, `localhost`, `localhost-recovery`: all `-rw-------` root; recently rewritten on a 145-day-old cluster | The operator keeps them current |
| A4 | `oc whoami` → `system:admin`; `server: https://localhost:6443`; `subject=O=system:masters, CN=system:admin`; valid about two more years | A superuser certificate that RBAC can't revoke |
| A5 | Static pods: `etcd-pod.yaml`, `kube-apiserver-pod.yaml`, `kube-controller-manager-pod.yaml`, `kube-scheduler-pod.yaml`, plus `criometricsproxy.yaml`. `crictl` listed the etcd containers, including an **`etcdctl`** helper, and the API server's containers; `journalctl` read the kubelet log | Everything rung 4 needs works with no API at all |

---

## 9. Break and fix: symptom → rung

| Symptom | Likely broken | Start at |
| --- | --- | --- |
| `Login failed (401 Unauthorized)` for everyone using LDAP; `kubeadmin` works | Identity provider, or its bind password or CA | Rung 1, then the [access path decoder](../reference/access-path-decoder.md#5-login-fails-401-login-failed) |
| Nobody can log in, including `kubeadmin`; `co authentication` Degraded | OAuth: bad `oauth/cluster` change, oauth pods, its Route | Rung 2 |
| `oc` times out or `x509: certificate…` from outside; the cluster is fine from inside | API load balancer, DNS, or a custom API certificate | Rung 3 (compare `localhost` with `lb-ext`) |
| Even `localhost-recovery` fails: `connection refused` on 6443 | The API server is down | Rung 4: `crictl ps -a --name kube-apiserver`, `crictl logs` |
| The API server crash-loops complaining about etcd | etcd | Rung 4: `etcdctl endpoint health` via `crictl exec` |
| Cluster was shut down for weeks; nodes `NotReady` after start | Expired kubelet certificates; CSRs waiting | Rung 3: `oc get csr`, approve pending ones |
| Can't SSH to any node | Lost key | Rung 5: the console |
| Most masters lost | etcd quorum | Rung 5: restore from backup |

---

## 10. Architect and SME view

- **Access is a ladder, not a door.** Design all the rungs, and know what each one depends on (OAuth, identity provider, load balancer, SSH, a running API server).
- **The most powerful credentials are files.** Installer `auth/kubeconfig`, recovery kubeconfigs and SSH keys give `system:masters`. Vault them, log every access, and never let them reach laptops or Git.
- **RBAC can't save you from `system:masters`.** Only expiry or replacing the CA can. Keep `system:masters` for break-glass only, and give people `cluster-admin` through groups instead, which **can** be revoked.
- **Never remove a rung without replacing it.** Delete `kubeadmin` only after a tested replacement exists.
- **Monitor expiry and use.** Alert on `system:admin` in the audit log, and on certificates nearing their end date.
- **Drill it.** A recovery path nobody has tested is only a hope.

### Interview questions you should be able to answer

1. **Your LDAP server is down. How do you log in?** A local break-glass user (`kubeadmin` or htpasswd), because it doesn't depend on LDAP. It still needs OAuth.
2. **The authentication operator is Degraded and nobody can log in. Now what?** A client-certificate kubeconfig (the installer's `auth/kubeconfig`): certificates are checked by the API server itself, without OAuth.
3. **The API works from inside the cluster but not from outside. How do you get in?** SSH to a master and use `localhost-recovery.kubeconfig`; compare with `lb-ext.kubeconfig` to locate the fault.
4. **The API server itself is down. What can you still do?** On the node: `crictl ps -a`, `crictl logs`, `journalctl -u kubelet`, the static pod files in `/etc/kubernetes/manifests`, and `etcdctl` through `crictl exec`.
5. **Why can't you revoke the recovery kubeconfig with RBAC?** Its certificate is in the `system:masters` group, which bypasses RBAC. It stays valid until it expires or the CA is replaced.
6. **When and how do you remove `kubeadmin`?** After a real admin group is tested; `oc delete secret kubeadmin -n kube-system`; and replace it with a vaulted break-glass user, because the deletion is permanent.
7. **What makes the last rung possible?** A recent, off-cluster etcd backup and console access to the machines.

---

## Glossary

| Term | Meaning |
| --- | --- |
| **Authentication / authorization** | "Who are you?" (`401` if it fails) / "May you do this?" (`403` if it fails) |
| **OAuthAccessToken** | The object that records a login token, by its hash (`sha256~…`) |
| **Identity provider** | Where users and passwords are checked: LDAP, htpasswd, SSO… |
| **kubeadmin** | The installer's temporary admin user; meant to be removed |
| **system:admin** | The built-in admin identity in certificate-based kubeconfigs |
| **system:masters** | Kubernetes' superuser group; bypasses RBAC |
| **localhost-recovery.kubeconfig** | A `system:masters` kubeconfig on every master that talks to `localhost` |
| **Static pod** | A pod the kubelet runs from a file on disk, with no API server needed; the control plane runs this way |
| **Break-glass** | Emergency access that is sealed, logged and used only when normal access fails |

## Hands-on evidence in this repo

- [Access path decoder](../reference/access-path-decoder.md): every checkpoint from login to container, including safe `kubeadmin` removal
- [CE-004 — controllers](CE-004-openshift-controllers-from-scratch.md): the operators that keep the control plane's certificates current
- [CE-007 — SCCs](CE-007-security-context-constraints-from-scratch.md): the same lesson for pods, where a test as cluster-admin can hide what a normal identity will see
