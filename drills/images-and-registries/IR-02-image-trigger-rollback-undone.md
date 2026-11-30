# IR-02 – The rollback that undid itself (image trigger + `:latest`)

| Quick facts | |
|---|---|
| **Date and duration** | 2026-11-30, about 45 minutes |
| **Platform** | Shared lab OpenShift 4.19, project `registry-lab`; images in `quay.io/<user>/<repo>` (from [IR-01](IR-01-build-in-cluster-push-to-quay.md)) |
| **Symptoms** | (1) New version released in the registry, app still serves the old one · (2) `oc rollout undo` "succeeds", but the bad version comes back by itself |
| **Root causes** | (1) Deployment used the **label** `:latest` and had no working trigger · (2) the **image trigger** re-applies the ImageStream tag after every undo; and the undo target was a label that now meant the bad version |
| **Fix** | Image trigger on the right container · roll back by **re-tagging the ImageStream to the last good digest** |

---

## 1. Problem statement

Make the app **update itself** when a new version is released to the registry, then simulate a bad release (`v3`) and **roll back to `v2`** so that it stays rolled back.

---

## 2. Detailed description of the problem

**What happened (the story).** `v3` was released by moving the registry's `latest` label to it. The app didn't change. After the trigger was fixed, `v3` rolled out automatically. Then `v3` was declared broken and the engineer ran `oc rollout undo` – the command succeeded, and twenty seconds later `v3` was back.

**In plain words.** An **ImageStream** is OpenShift's watch list for an image: "keep an eye on `quay.io/<user>/<repo>:latest` and write down its fingerprint". An **image trigger** says: "whenever the watch list shows a new fingerprint, update my app to it". If you undo the app but not the watch list, the trigger sees a mismatch and "fixes" your rollback.

**What you need to know to understand it:**

| Term | Simple meaning |
|---|---|
| **ImageStream / ImageStreamTag** | The watch list / one entry on it (`hello-quay:prod`), storing a **digest** |
| **Import** | OpenShift checks the registry and records the current digest (`oc import-image`; `--scheduled` re-checks periodically, about every 15 minutes by default) |
| **Image trigger** | An annotation on the Deployment: "for container X, follow ImageStreamTag Y" |
| **`oc rollout undo`** | Re-applies the previous pod template as a new revision |
| **`oc tag <digest> is:tag`** | Points the watch list at an exact image and stops scheduled tracking |

**Why this problem is tricky:** every command reports success. `rollout undo` prints *rolled back*, `rollout status` prints *successfully rolled out*, yet users get the version you just removed.

---

## 3. Lab setup

**Environment** – as in [IR-01](IR-01-build-in-cluster-push-to-quay.md): `v1` (`3543…`), `v2` (`a138…`) in Quay, `latest` = `v2`, BuildConfig `quay-hello` with push Secret.

**All commands**

```bash
QREPO=quay.io/<user>/<repo>

# Watch list: 'prod' follows the registry's 'latest' (= v2)
oc import-image hello-quay:prod --from=$QREPO:latest --confirm --scheduled

# App + trigger. NOTE: the container is named after the image's last path part (<repo>), not the Deployment
oc create deployment hello-quay --image=$QREPO:latest
oc get deployment hello-quay -o jsonpath='{.spec.template.spec.containers[*].name}{"\n"}'
oc set triggers deployment/hello-quay --from-image=hello-quay:prod -c <repo>
oc expose deployment hello-quay --port 8080; oc expose svc/hello-quay

# Release v3: build it, then move the registry's 'latest' label
oc patch bc/quay-hello --type merge -p "{\"spec\":{\"output\":{\"to\":{\"name\":\"$QREPO:v3\"}},\"strategy\":{\"dockerStrategy\":{\"buildArgs\":[{\"name\":\"VERSION\",\"value\":\"v3\"}]}}}}"
oc start-build quay-hello --from-dir=. --follow
skopeo copy docker://$QREPO:v3 docker://$QREPO:latest
oc import-image hello-quay:prod                       # instead of waiting for the scheduled import

# Rollback – amateur, then professional
oc rollout undo deployment/hello-quay
oc tag $QREPO@sha256:<v2-digest> hello-quay:prod
```

---

## 4. My lab execution summary

| # | Step | Result |
|---|---|---|
| 1 | Import `prod` ← `latest` | `istag` = `…@sha256:a138…` (v2) |
| 2 | Deployment + `oc set triggers -c hello-quay` | ❌ `not all container names exist: hello-quay (accepts: <repo>)` – **no trigger** |
| 3 | `curl` | `hello from v2`, image still `…:latest` |
| 4 | Build v3, move `latest` → v3, re-import | `istag` = `…@sha256:bbfa…` (v3) – **app still v2** |
| 5 | Trigger on the right container (`-c <repo>`) | after ~15 s: image `…@sha256:bbfa…`, revision 2, `hello from v3` |
| 6 | `oc rollout undo` | "rolled back" → revision 3 = `:latest` → still `hello from v3`; 20 s later revision 4 = `@sha256:bbfa…` |
| 7 | `oc tag $QREPO@sha256:a138… hello-quay:prod` | revision 5, `hello from v2`; **still v2 after 20 s**; `scheduled` empty |

---

## 5. Observations

### 5.1 The trigger was never created

```text
error: deployments/hello-quay not all container names exist: hello-quay (accepts: <repo>)
```
`oc create deployment --image=quay.io/<user>/<repo>:latest` names the **container** `<repo>`. The trigger was asked to watch a container that doesn't exist, so it was rejected and nothing watched for changes.

### 5.2 Release without a trigger: nothing happens

```text
istag hello-quay:prod  → …@sha256:bbfa…   (v3 – the watch list noticed)
deployment image       → …/<repo>:latest   (still a label)
curl                   → hello from v2
```

### 5.3 With the trigger: automatic rollout to a digest

```text
[{"from":{"kind":"ImageStreamTag","name":"hello-quay:prod"},
  "fieldPath":"spec.template.spec.containers[?(@.name==\"<repo>\")].image"}]   ← the trigger annotation
image:  quay.io/<user>/<repo>@sha256:bbfa86ea…
REVISION 1, 2   ·   hello from v3
```
The first `rollout status` right after `oc set triggers` showed nothing – the trigger controller acts a few seconds later.

### 5.4 The amateur rollback

```text
oc rollout undo → rolled back            REVISION 3 (= old revision 1: image …:latest)
curl            → hello from v3          ← ':latest' NOW MEANS v3
20 s later      → image …@sha256:bbfa…   REVISION 4  (trigger re-applied prod = v3)
```

### 5.5 The professional rollback

```text
Tag hello-quay:prod set to quay.io/<user>/<repo>@sha256:a138cc2f….
istag      → …@sha256:a138…
deployment → …@sha256:a138…     REVISION 5
curl       → hello from v2      (and still v2 20 s later)
from = …@sha256:a138…  scheduled=          ← pinned, no longer follows 'latest'
```

---

## 6. Lab results

| Stage | Users see | Deployment image |
|---|---|---|
| Start | v2 | `…:latest` |
| v3 released, no trigger | **v2** (unexpected) | `…:latest` |
| Trigger fixed | v3 | `…@sha256:bbfa…` |
| `oc rollout undo` | **v3** (undo had no effect) | `…:latest` → `…@sha256:bbfa…` |
| `oc tag <v2 digest>` | **v2, stays** | `…@sha256:a138…` |

---

## 7. Detailed solution explanation (RCA)

### Part 1 – the release that didn't arrive
- **Root cause:** the Deployment referenced a **label** (`:latest`), and the trigger had failed (wrong container name). Changing what a label points to in the registry doesn't change any running pod.
- **Hidden risk:** with `:latest` (pull policy `Always`), any pod that restarts later pulls **v3**, while the others stay on v2 – **mixed versions with no deployment at all**.
- **Fix:** trigger on the correct container (`oc get deployment … containers[*].name` first). The trigger replaces the label with the **digest** from the ImageStream.

### Part 2 – the rollback that undid itself
- **Root cause A:** `oc rollout undo` went back to revision 1, whose image was **`:latest`** – and `:latest` now pointed to v3. **Rolling back to a label rolls back to nothing.**
- **Root cause B:** the image trigger keeps the Deployment equal to `hello-quay:prod`. `prod` still said v3, so the controller put v3 back (revision 4).
- **Fix:** change the **source of truth** – `oc tag <registry>@sha256:<v2 digest> hello-quay:prod`. The trigger now rolls out v2 and keeps it. Tagging by digest also turns off scheduled import, which **freezes** production until someone decides otherwise.
- **Prevention:** never deploy `:latest`; with triggers, roll back through the ImageStream; keep the last known good digest in the change record.

---

## 8. Learnings

**In simple words**
- Moving a label in the warehouse doesn't change what the restaurant is already serving.
- "Go back to the previous version" only works if the previous version was written down as a **fingerprint**, not a label.
- If an automatic rule keeps your app equal to a list, change the list – not the app.

**As an engineer**
- `oc create deployment` names the container after the image's last path part – check names before `oc set triggers -c`.
- Image triggers act asynchronously; the trigger is the `image.openshift.io/triggers` annotation.
- With triggers, `oc rollout undo` is overridden; roll back with `oc tag <digest> is:tag` (or pause the trigger with `oc set triggers --manual` during an incident).
- `oc tag <digest>` pins the tag and stops scheduled import.
- `rollout history` renumbers: undo moves an old revision to the top with a new number.

**Interview questions**
1. *You rolled back with `oc rollout undo`, but the bad version came back. Why?* – An image trigger re-applies the ImageStream tag, which still points to the bad digest. Re-tag the ImageStream to the good digest.
2. *Why is `:latest` dangerous in a Deployment?* – It doesn't identify a version: rollbacks to it resolve to today's image, and restarting pods can run different versions.
3. *How does an ImageStream help deployments?* – It records digests from any registry, can re-import on a schedule, and triggers rollouts when the recorded digest changes.
4. *How do you freeze production during an incident?* – Pin the ImageStream tag to a digest (no scheduled import) or set the trigger to manual.

Related: [OCP-008 – rebuild → automatic redeploy](../../stories/DO180/OCP-008-imagestream-trigger-and-route.md) (internal registry version of the trigger) · [ND-04 – failing readiness probe rollout](../networking/ND-04-failing-readiness-probe-rollout.md).
