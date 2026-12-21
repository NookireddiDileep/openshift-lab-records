# RB-S11: Image from a private registry won't pull (`unauthorized`, pull secret missing or not linked)

| Field | Value |
|---|---|
| **Scenario** | [S11](../scenarios/DO180-RCA-scenario-bank.md) |
| **Area** | Images · registries · pull secrets · ServiceAccounts · node-level Linux (Ch 3) |
| **Lab** | 🟡 partly reproducible: needs a **private repository I own** on an external registry (for example a private Quay repo plus a read-only robot account). Everything else is project-level; no cluster-admin rights are used. The global pull secret variant is described, not run. |
| **Status** | 📋 Ready to run (not yet run on my cluster) |
| **Time** | ~30–40 min (target time to root cause: 15 min) |

> A runbook is a **plan**, not a record. Once I've run it on my lab and captured real output, it becomes `rca/RCA-0NN-*.md` and this status becomes ✅ Done → RCA-0NN.
>
> **EX280 angle:** managing images and registries for workloads: pull secrets, linking secrets to ServiceAccounts, and the cluster-wide pull secret in `openshift-config`.
>
> All command output below is **typical output (illustrative)**, not captured from my cluster.

## 1. The ticket (as it would arrive)

| Field | Value |
|---|---|
| **Severity** | Sev 2 – the release of a customer-facing service is blocked; the previous version keeps serving, so no outage yet |
| **Environment** | OpenShift 4.18, bare-metal/UPI-style platform, 3 control-plane + 3 workers; images in an external private registry |
| **Time box** | **15 minutes to root cause** (set a timer; write the case explanation at the end) |

> "We moved our images to a private repository on the external registry. The deployment worked on the old cluster and on our laptops. Here the new pod shows ImagePullBackOff. The image definitely exists, the tag is correct, and I can pull it with podman."

- **Business impact:** the release cannot go out; the change window closes tonight.
- **Customer already tried:** deleting the pod (same result), re-applying the Deployment, and re-checking the tag spelling.

## 2. Reproduce safely (🟡)

Work only in my own project; objects are named `rca-s11-*`. Helpers are in [`scripts/runbooks/RB-S11/`](../scripts/runbooks/RB-S11/) and refuse to run in `default`, `openshift-*` or `kube-*`.

Prerequisite (outside the cluster, done once): a **private** repository in my own registry account holding any small image that contains `sleep` (for example a retagged `ubi-minimal`), and a **robot account with read-only access** to that repository. The credentials stay in my shell environment; they never go into a file in this repo.

```bash
oc new-project rca-s11-lab                       # or reuse my own lab project
export RB_S11_IMAGE=quay.io/<my-user>/rca-s11-app:1.0   # private repo, placeholder name
./scripts/runbooks/RB-S11/break.sh               # Deployment with that image and NO pull secret
```

By hand, the whole fault is that the Deployment names a private image and nothing gives the pod credentials:

```yaml
containers:
  - name: app
    image: quay.io/<my-user>/rca-s11-app:1.0   # private repository
    # no imagePullSecrets on the pod, none linked to the ServiceAccount
```

Safe extra variants to practise on paper only (not on a shared cluster): the secret exists but is **not linked** to the ServiceAccount; the secret is in the **wrong project**; the secret holds credentials for a **different registry hostname** than the one in the image reference.

## 3. What you'll see

```
$ oc get pods
NAME                           READY   STATUS             RESTARTS   AGE
rca-s11-app-7d8c9b6f5-k4w2p    0/1     ImagePullBackOff   0          3m

$ oc describe pod rca-s11-app-7d8c9b6f5-k4w2p | tail -n 8
Events:
  Type     Reason     Age                From               Message
  ----     ------     ----               ----               -------
  Normal   Scheduled  3m                 default-scheduler  Successfully assigned rca-s11-lab/rca-s11-app-… to worker-2
  Normal   Pulling    1m (x4 over 3m)    kubelet            Pulling image "quay.io/<my-user>/rca-s11-app:1.0"
  Warning  Failed     1m (x4 over 3m)    kubelet            Failed to pull image "quay.io/<my-user>/rca-s11-app:1.0": … unauthorized: access to the requested resource is not authorized
  Warning  Failed     1m (x4 over 3m)    kubelet            Error: ErrImagePull
  Normal   BackOff    10s (x9 over 3m)   kubelet            Back-off pulling image "quay.io/<my-user>/rca-s11-app:1.0"
```

Key observations:

- The pod **was scheduled** (it has a node) and the failure is the **pull**, so this is an image/registry problem, not capacity or storage.
- `unauthorized` (or `authentication required`) means the registry answered and refused the credentials. That is different from `manifest unknown` (the registry answered, the tag is wrong: see [RCA-004](../rca/RCA-004-image-tag-and-root-only-httpd.md)), from `no such host` or a timeout (network/DNS/proxy), and from `x509: certificate signed by unknown authority` (trust).
- **Trap:** many registries return the same `unauthorized` for a repository that does not exist as for one I may not read, so that they do not reveal which repositories exist. A typo in the repository name can look exactly like a missing secret. I check the name before blaming credentials.
- "It works with podman" is evidence about the **customer's login**, not about the **cluster's** credentials: the node pulls with whatever the pod and the cluster-wide pull secret provide, not with the person's `podman login`.

## 4. Triage, outside-in

### Collect data first

For a 15-minute case I stay in the project and read events first. I go to the node only if the pod-level evidence does not settle it.

| # | Artifact (command) | What it tells you | Where to look |
|---|---|---|---|
| 1 | `oc get pods` | Status `ErrImagePull` / `ImagePullBackOff`, restarts 0, a node assigned. The container never started, so there is no log. | `STATUS` column |
| 2 | `oc describe pod <pod>` | The kubelet's exact pull error, repeated with timestamps. This is the most useful single artifact. | `Events:` at the bottom; `Image:` near the top (the exact reference, character by character) |
| 3 | `oc get events --sort-by=.lastTimestamp` | The same story in time order, including any `FailedCreate` from the ReplicaSet. | Last 10–15 lines |
| 4 | `oc get pod <pod> -o jsonpath='{.spec.imagePullSecrets}'` | Which pull secrets this pod was created with. Empty means the pod carries none. | The output (names only) |
| 5 | `oc get sa default -o yaml` | Which secrets are linked to the ServiceAccount the pod runs as (`imagePullSecrets`). OpenShift also adds its own `default-dockercfg-…` entry for the **internal** registry; that one is not for an external private registry. | `imagePullSecrets:` |
| 6 | `oc get secret` and `oc get secret <s> -o jsonpath='{.type}'` | Does a pull secret exist in **this** project, and is its type `kubernetes.io/dockerconfigjson`? | `TYPE` column |
| 7 | `oc extract secret/<s> --to=-` | The registry hostnames the secret has credentials for. I read the **hostnames only**; I never paste the output into a case or this repo, because it contains the password. | `.dockerconfigjson` → `auths` keys |
| 8 | `oc get co` | Are the operators healthy? `image-registry` and `machine-config` matter only for the internal registry and node config; green rows rule out a platform-wide problem. | `AVAILABLE` / `DEGRADED` |
| 9 | `oc adm inspect ns/rca-s11-lab` | A namespace dump to attach to the case. I check what it contains (secret values should not be included) before attaching anything. | `inspect.local.*/namespaces/rca-s11-lab/core/events.yaml`, `pods/`, `serviceaccounts.yaml` |
| 10 | **Node-level (when the pod evidence is not enough):** `oc debug node/<node>` → `chroot /host` → `journalctl -u crio --since "10 min ago" \| grep -i -E 'unauthorized\|denied\|x509'` and `journalctl -u kubelet \| grep -i pull` | CRI-O is the component that talks to the registry; its log confirms the registry's answer and which registry host was contacted, and shows DNS/proxy/TLS errors that the pod event may abbreviate. | Lines mentioning the image name |
| 11 | **Node-level, test the cluster-wide credentials:** on the node, `crictl pull <image>` | `crictl pull` without `--creds` uses the node's global credentials (in OpenShift CRI-O reads the cluster pull secret that the kubelet keeps in `/var/lib/kubelet/config.json`). Success here means the global pull secret already covers this registry; failure confirms only the global secret is missing it. | Success or the same `unauthorized` |
| 12 | **Node-level data for support:** `sos report` or `oc adm must-gather` | Only if I suspect the node (CRI-O misconfigured, `registries.conf` mirror rules, proxy). Not needed here. | `sos_commands/crio/`, `etc/containers/registries.conf`; must-gather `cluster-scoped-resources/` |

Node access: `oc debug node/<node>` needs cluster-admin. Reading `/var/lib/kubelet/config.json` shows the global credentials, so I list the **registry keys only** (`jq '.auths | keys'`), never the content.

### Triage steps

| # | Command | What it tells you |
|---|---|---|
| 1 | `oc get pods` | `ImagePullBackOff`, 0 restarts: never ran. |
| 2 | `oc describe pod <pod>` (Events) | `unauthorized` → registry refused. Not `manifest unknown`, not a network error. |
| 3 | `oc get pod <pod> -o jsonpath='{.spec.imagePullSecrets}'` | Empty → the pod has no pull secret. |
| 4 | `oc get secret` | No pull secret in the project (or one exists: go to step 5). |
| 5 | `oc get sa default -o yaml` | The secret is missing from `imagePullSecrets` on the ServiceAccount, so it is not linked. |
| 6 | Registry web UI / `skopeo inspect --creds <robot> docker://<image>` from the bastion | Does the repository exist, is the tag there, and does **this** robot account have read access? Separates "no credentials" from "wrong repository name" from "credentials with no permission". |
| 7 | `oc extract secret/<s> --to=-` (hostnames only) | The secret's hostname must equal the registry host in the image reference (`quay.io`, not `www.quay.io` and not a different mirror name). |
| 8 | `oc debug node/<node>` → `crictl pull` | Only if I need to know whether the global pull secret already covers this registry. |

### Hypotheses table

| Hypothesis | How it is ruled in or out | Verdict here |
|---|---|---|
| **No pull secret for the private registry** | `spec.imagePullSecrets` empty; no `dockerconfigjson` secret in the project | **In** |
| Secret exists but is **not linked** to the ServiceAccount (or not referenced by the pod) | `oc get secret` shows it; `oc get sa default -o yaml` lacks it | In the variant; ruled out once the secret is absent |
| Secret created **after the pod**, pod not recreated | Secret is linked, pod's `spec.imagePullSecrets` is still empty (pod creation time before the link) | Variant to check after the fix |
| Secret has the **wrong registry hostname** | `auths` key differs from the image's host | Out (no secret at all) |
| Credentials valid but account has **no read permission** on the repo | Secret linked and pod recreated, still `unauthorized`; `skopeo inspect` with the robot also fails | Out |
| **Repository name or tag typo** (registry hides it behind `unauthorized`) | `skopeo inspect` with known-good credentials says the repo or tag is not found; compare `Image:` with the registry UI | Out (checked first) |
| Wrong **project**: secret exists in another namespace | `oc get secret -A` is not available to me; I check `oc project` and the secret list | Out |
| **Network/DNS/proxy/TLS** to the registry | Event says `no such host`, `timeout`, `x509`; `journalctl -u crio` shows the transport error | Out (the registry answered `unauthorized`) |
| **Registry rate limit** (`toomanyrequests`) | Event text says so (see S13) | Out |
| Image architecture mismatch | Pull succeeds, container fails with `exec format error` (S23) | Out |

## 5. Root cause(s)

The Deployment pulls from a **private repository**, and **no credentials were available to the pod**: no pull secret existed in the project and none was linked to the `default` ServiceAccount, so the node's CRI-O asked the registry anonymously and was refused with `unauthorized`. Because the customer's laptop had a `podman login`, the same image pulled fine there; the cluster has no access to that login.

Contributing causes:

1. The image moved from a public to a private repository without anyone updating the cluster side.
2. The error was read as "wrong tag" (they re-checked spelling) instead of as an **authorization** error.
3. The registry's habit of returning `unauthorized` for both "not allowed" and "does not exist" makes the message ambiguous.
4. No documented process for who creates pull secrets per project.

5 Whys: release blocked → pod ImagePullBackOff → registry refused → no credentials sent → no pull secret linked to the ServiceAccount.

## 6. Fix

Create a `docker-registry` secret in the project with a **read-only robot account** (not a personal login), link it to the ServiceAccount the pod runs as, and **recreate the pod**. A pod keeps the pull secrets it was admitted with, so the old pod does not pick up a secret linked afterwards (my working knowledge; I will confirm this on my cluster and note it in the RCA).

```bash
export RB_S11_SERVER=quay.io RB_S11_USER='<robot-account>' RB_S11_PASS='<token from my password manager>'
./scripts/runbooks/RB-S11/fix.sh
# by hand, the same thing:
oc create secret docker-registry rca-s11-pull \
  --docker-server=quay.io --docker-username='<robot-account>' --docker-password='<token>'
oc secrets link default rca-s11-pull --for=pull
oc rollout restart deployment/rca-s11-app
```

Alternatives and when I would use them:

- **`imagePullSecrets` directly in the pod template**: explicit, version-controlled and visible in Git; good for GitOps. The ServiceAccount link is easier when several workloads in the project share one registry.
- **An existing Docker/podman auth file**: `oc create secret generic <name> --from-file=.dockerconfigjson=<auth.json> --type=kubernetes.io/dockerconfigjson`. I only do this with a file that contains a robot credential, never my personal login.
- **The cluster-wide pull secret** (`pull-secret` in `openshift-config`): right when **every** project needs the registry (a corporate mirror, a company-wide private registry). It needs cluster-admin, the change rolls out to all nodes (it can take time on a large cluster), and a mistake can break pulls everywhere, so it is a **change request with a backup of the old secret**, not a break-fix for one team. I describe this in the interview and do not run it on a shared cluster.

## 7. Verify

```bash
./scripts/runbooks/RB-S11/verify.sh
oc get pods                                  # 1/1 Running, new pod name
oc get pod -l app=rca-s11-app -o jsonpath='{.items[0].spec.imagePullSecrets}'   # names only
oc get events --field-selector reason=Pulled | tail -n 3
```

Typical output (illustrative):

```
>> Pods
NAME                          READY   STATUS    RESTARTS   AGE
rca-s11-app-86f7c5d9b-xp9tq   1/1     Running   0          25s
>> imagePullSecrets on ServiceAccount default (names only)
default-dockercfg-abcde
rca-s11-pull
>> imagePullSecrets in the running pod spec (names only)
default-dockercfg-abcde
rca-s11-pull
>> OK
```

I also check that the **old** pod really needed to be replaced (its spec had no secret), and I confirm the link is project-scoped: another project's default ServiceAccount cannot use `rca-s11-pull`.

## 8. Prevention (what would stop this happening again)

- **One pull secret per project/registry, created by the platform team or the pipeline**, using a robot account with the minimum rights, with the rotation process written down.
- Put `imagePullSecrets` in the **manifests** (or the project template) so a moved image does not depend on someone remembering `oc secrets link`.
- A **pre-release check** from the pipeline: `skopeo inspect` with the same credential the cluster uses, to catch both missing repositories and missing permissions before the rollout.
- For registries used cluster-wide, use the **global pull secret** or an `ImageContentSourcePolicy`/mirror set through a controlled change, not per-team copies of personal logins.
- Alert on pods in `ImagePullBackOff` for more than a few minutes (kube-state-metrics `kube_pod_container_status_waiting_reason{reason="ImagePullBackOff"}`; in user projects this needs user-workload monitoring and my own rule).
- Tell the team that **`unauthorized` can also mean "repository not found"** so they check both before escalating.

## 9. Evidence to capture when I run it (for the RCA)

- [ ] `oc get pods` and `oc describe pod` showing the exact `unauthorized` text on my registry and OpenShift version.
- [ ] `oc get pod … -o jsonpath='{.spec.imagePullSecrets}'` (empty) and `oc get sa default -o yaml` before the fix.
- [ ] The result of `skopeo inspect` with and without the robot credentials (what the registry says in each case).
- [ ] What my registry returns for a **non-existent repository** (to see whether it also says `unauthorized`).
- [ ] After `oc secrets link` **without** restarting: does the existing pod recover on its own? (Expectation: no.)
- [ ] After `oc rollout restart`: pod Running, `spec.imagePullSecrets` populated, `Pulled` event.
- [ ] (Cluster-admin, optional) `oc debug node/<node>` → `chroot /host` → `journalctl -u crio` lines for the failed pull, and `crictl pull` result; registry keys of `/var/lib/kubelet/config.json` only.
- [ ] Time to root cause with the timer running, and which command gave it away.
- [ ] Sanity check before commit: no hostnames of real registries/accounts, no tokens, no auth file contents.

## 10. Interview: "Walk me through how you'd troubleshoot …" (a 60-second answer)

> "A pod is in ImagePullBackOff. First I read the event: the text tells me which of four things it is, a wrong tag or name, an authorization failure, a network or TLS problem, or a rate limit. Here it says `unauthorized`, so the registry answered and refused. I check whether the pod has `imagePullSecrets` and whether a pull secret exists in the project and is linked to the ServiceAccount. I also make sure the repository name is right, because some registries say `unauthorized` for a repo that does not exist. If the secret is missing I create a docker-registry secret from a read-only robot account, link it to the ServiceAccount with `--for=pull`, and recreate the pod. If I suspect the node, I use `oc debug node`, `chroot /host`, and read the CRI-O journal. Prevention is putting the pull secret in the manifests and testing the credential in the pipeline."

### 2-minute case explanation

> "The customer's new release was stuck in ImagePullBackOff. They had moved their image to a private repository, it worked on their laptops, and they had already re-checked the tag. I started with `oc describe pod`: the pod had been scheduled, so capacity was fine, and the kubelet event said `unauthorized`. That ruled out a wrong tag, which would say `manifest unknown`, and network or TLS problems, which would show as a resolution, timeout or x509 error. I checked `oc get pod -o jsonpath` for `imagePullSecrets` and found it empty, and `oc get sa default -o yaml` showed no external pull secret linked. I also confirmed with `skopeo inspect` and a robot account that the repository and tag exist, because some registries answer `unauthorized` for a repository that does not exist. If the pod evidence had been unclear, I would have gone to the node with `oc debug node`, `chroot /host`, and read the CRI-O journal and tried `crictl pull`, which uses the cluster-wide pull secret. So the root cause: no credentials reached the node for that private registry. The laptop pulled because of the customer's own `podman login`. The fix was a pull secret from a read-only robot account, linked to the default ServiceAccount, plus recreating the pod, because a running pod keeps the secrets it was created with. It pulled and went Ready. For prevention I recommended putting `imagePullSecrets` in the manifests, using a robot account with a documented rotation, and testing the same credential in the pipeline before rollout."

**Panel follow-up 1: "When would you put the credentials in the global pull secret instead of a project secret?"**
When many or all projects must pull from that registry, for example a company mirror. It lives in `openshift-config/pull-secret` and needs cluster-admin; the change rolls out to every node, so I back up the old secret first and treat it as a controlled change. For one team's private repo I keep it scoped to their project.

**Panel follow-up 2: "You linked the secret but the pod is still in ImagePullBackOff. Why?"**
Most likely the pod was created before the link and keeps the pull secrets it was admitted with, so I recreate it with `oc rollout restart`. Other causes: the secret is in a different project, its hostname does not match the registry in the image, the credentials have no read access, or the repository name is wrong and the registry hides it behind `unauthorized`.

### Customer update (to post on the case)

> **Update:** The pod cannot pull because the image is in a private repository and the project has no pull secret, so the registry refuses the request (`unauthorized`). It works on your laptops because it uses your own registry login.
> **Done:** I created a pull secret from a read-only robot account, linked it to the `default` ServiceAccount, and restarted the deployment. The pod pulled the image and is Ready.
> **Next steps:** Please add `imagePullSecrets` to your manifests and tell us who owns rotation of the robot credential. Other projects that use this registry need the same secret. I'll keep the case open until the release completes.

## 11. Clean up

```bash
./scripts/runbooks/RB-S11/cleanup.sh
# by hand:
oc delete deployment rca-s11-app
oc secrets unlink default rca-s11-pull
oc delete secret rca-s11-pull
# or, if the project was only for this: oc delete project rca-s11-lab
unset RB_S11_SERVER RB_S11_USER RB_S11_PASS RB_S11_IMAGE
```

Also remove the private test repository and revoke the robot token in the registry's UI if I no longer need them.

## Sources

- Red Hat OpenShift documentation, Images: [Using image pull secrets](https://docs.okd.io/4.19/openshift_images/managing_images/using-image-pull-secrets.html) (I read the OKD 4.19 copy of this page this session: `oc create secret docker-registry`, `oc secrets link default <secret> --for=pull`, `imagePullSecrets` directly on the workload, and the global `pull-secret` in `openshift-config` with `oc set data`; the equivalent 4.18 page is on docs.redhat.com).
- Red Hat OpenShift Container Platform 4.18 documentation, Support: [Gathering data about your cluster](https://docs.redhat.com/en/documentation/openshift_container_platform/4.18/html/support/gathering-cluster-data) (`oc adm must-gather`, `oc adm inspect`, `sos report`; page not opened this session).
- Kubernetes docs: [Pull an image from a private registry](https://kubernetes.io/docs/tasks/configure-pod-container/pull-image-private-registry/) (`imagePullSecrets`, `kubernetes.io/dockerconfigjson`; page not opened this session).
- Not verified against official docs, from my own working knowledge: that a running pod does not pick up a secret linked after its creation, the exact `unauthorized` wording of my registry, that `crictl pull` uses the kubelet's global credentials on RHCOS, and the exact behaviour of the global pull-secret rollout on 4.18 (the page I read says it rolls out to all nodes; it does not say whether nodes reboot). I'll replace these with what my cluster shows.
