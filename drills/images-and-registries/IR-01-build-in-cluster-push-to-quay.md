# IR-01 – Build in OpenShift, push to Quay: three failures before the first image

| Quick facts | |
|---|---|
| **Date and duration** | 2026-11-29 / 2026-11-30, about 2 hours in total, including the fundamentals |
| **Platform** | Shared lab OpenShift 4.19, project `registry-lab`; external registry **Quay.io** (free account, public repository) |
| **Symptoms** | `unauthorized` on push · `open /tmp/build/inputs/Dockerfile: no such file or directory` · `Specifying build arguments with binary builds is not supported` |
| **Root causes** | Robot account had no **Write** permission · build looked for `Dockerfile`, file was named `Containerfile` · `--build-arg` is ignored for binary builds |
| **Fix** | Grant Write to the robot · `dockerStrategy.dockerfilePath` · `dockerStrategy.buildArgs` in the BuildConfig |

---

## 1. Problem statement

Build a small web image **inside OpenShift** and publish it to an **external registry (Quay.io)** as two versions, `v1` and `v2`, without ever typing the registry password on the command line or saving it in a file. Then prove which version each tag really contains.

---

## 2. Detailed description of the problem

**What happened (the story).** The plan was simple: get a Quay account, create a robot account for automation, and push images. The first push from the terminal was refused, building on the terminal itself was impossible, and the first in-cluster builds failed twice before anything was built.

**In plain words.** A **registry** is a warehouse for app packages (images). Quay.io is an online warehouse; you get your own shelf (`quay.io/<user>`), with boxes (repositories) on it. To let a machine put packages on the shelf, you give it a **robot key** – not your personal password. A **tag** is a sticky label on a package version (`v1`, `latest`); a **digest** is its fingerprint (`sha256:…`) and can never be moved.

**What you need to know to understand it:**

| Term | Simple meaning |
|---|---|
| **Registry / repository** | The warehouse / one named box on your shelf |
| **Tag** | A movable label for one version (`v1`, `latest`) |
| **Digest** | The SHA-256 fingerprint of an image's manifest – never changes |
| **Robot account** | A separate login for machines, with only the permissions you give it |
| **`dockerconfigjson` Secret** | How OpenShift stores registry credentials |
| **BuildConfig (Docker strategy)** | OpenShift's recipe for building an image from a Dockerfile |
| **Binary build** | `oc start-build --from-dir=.` – uploads a local folder as the build input |
| **pushSecret** | The Secret a build uses to log in to the registry it pushes to |

**Why this problem is tricky:** three different failures, each with a misleading first impression – a successful login that still can't push, a file that clearly exists but "isn't there", and a warning that silently turns every version into `v1`.

---

## 3. Lab setup

**Environment**

| Item | Value |
|---|---|
| Cluster | Shared lab OpenShift 4.19 (Kubernetes 1.32), 2 nodes |
| Access | My own project `registry-lab` |
| Registry | `quay.io/<user>/<repo>` – a **public** repository (Quay.io's free plan is for public repositories) |
| Robot | `<user>+ci`, created in Quay: *Account Settings → Robot Accounts* |
| Base image | `registry.access.redhat.com/ubi9/httpd-24` |

**The Containerfile**

```dockerfile
FROM registry.access.redhat.com/ubi9/httpd-24
ARG VERSION=v1
USER 0
RUN echo "hello from $VERSION" > /var/www/html/index.html && chgrp 0 /var/www/html/index.html && chmod g=u /var/www/html/index.html
USER 1001
```

**All commands (final, working version)**

```bash
QREPO=quay.io/<user>/<repo>
oc new-project registry-lab

# Robot token → Secret, typed hidden (never in shell history or a file)
read -s -p "Robot token: " QTOKEN; echo
oc create secret docker-registry quay-push --docker-server=quay.io \
   --docker-username="<user>+ci" --docker-password="$QTOKEN"
unset QTOKEN

# BuildConfig that pushes to Quay instead of the internal registry
oc new-build --name quay-hello --binary --strategy docker --to-docker=true --to $QREPO:v1
oc set build-secret --push bc/quay-hello quay-push
oc patch bc/quay-hello --type merge -p '{"spec":{"strategy":{"dockerStrategy":{"dockerfilePath":"Containerfile"}}}}'

# One version per build: set the output tag and the build argument IN the BuildConfig
for V in v1 v2; do
  oc patch bc/quay-hello --type merge -p "{\"spec\":{\"output\":{\"to\":{\"name\":\"$QREPO:$V\"}},\"strategy\":{\"dockerStrategy\":{\"buildArgs\":[{\"name\":\"VERSION\",\"value\":\"$V\"}]}}}}"
  oc start-build quay-hello --from-dir=. --follow | tail -2
done
skopeo list-tags docker://$QREPO
```

---

## 4. My lab execution summary

| # | Step | Command | Result |
|---|---|---|---|
| 1 | Log in with the robot | `skopeo login quay.io -u "<user>+ci"` | `Login Succeeded!` |
| 2 | First push (copy Red Hat's httpd image) | `skopeo copy docker://registry.access.redhat.com/ubi9/httpd-24:latest docker://$QREPO:hello-v1` | ❌ `unauthorized` |
| 3 | Grant **Write** to the robot in Quay, retry | same | ✅ pushed (one signature error – see 5.2) |
| 4 | Build on the terminal with podman | `podman build …` | ❌ `lchown … invalid argument` – no subuid range, no root on the host ([RCA-001](../../rca/RCA-001-rootless-podman-subuid.md)) |
| 5 | Switch to an in-cluster build, Secret + BuildConfig | see section 3 | ✅ `kind: DockerImage`, `pushSecret: quay-push` |
| 6 | First two builds | `oc start-build … --build-arg VERSION=v1` | ❌ `Dockerfile: no such file or directory` + build-arg warning |
| 7 | Set `dockerfilePath` and `buildArgs` in the BuildConfig, rebuild v1 and v2 | `oc patch …` + `oc start-build` | ✅ `Successfully pushed …@sha256:3543…` (v1), `…@sha256:a138…` (v2) |
| 8 | Prove the content | `oc run quay-$T --image=$QREPO:$T` + `curl` | ✅ `hello from v1` / `hello from v2` |

---

## 5. Observations

### 5.1 Login works, push doesn't

```text
Login Succeeded!
Copying blob c96e50c17bff [------------]  8.0b / 8.6MiB
FATA[0006] … writing blob: initiating layer upload to /v2/<user>/<repo>/blobs/uploads/ in quay.io:
      unauthorized: access to the requested resource is not authorized
```
The login proves **who** the robot is. Uploading needs **permission** on that repository, and a new robot has none.

### 5.2 The push worked, then a "fatal" error

```text
Writing manifest to image destination
FATA[0028] … writing signatures: writing sigstore attachments is disabled by configuration
```
The image was already stored (`Writing manifest` came first, and `list-tags` showed the tag). Only copying **Red Hat's signatures** failed. `skopeo copy --remove-signatures` avoids it.

### 5.3 The build can't see a file that exists

```text
WARNING: Specifying build arguments with binary builds is not supported.
Receiving source from STDIN as archive ...
error: open /tmp/build/inputs/Dockerfile: no such file or directory
```

### 5.4 Working builds

```text
{"buildArgs":[{"name":"VERSION","value":"v1"}],"dockerfilePath":"Containerfile"}
Copying config sha256:0cd6f774…
Successfully pushed quay.io/<user>/<repo>@sha256:3543f251…        ← v1
Copying config sha256:76b623c1…
Successfully pushed quay.io/<user>/<repo>@sha256:a138cc2f…        ← v2
```

### 5.5 Tags move, digests don't – and layers are shared

```text
latest → v1:   v1 → 3543…   v2 → a138…   latest → 3543…
latest → v2:   v1 → 3543…   v2 → a138…   latest → a138…

== v1  99ec…  b028…  c96e…  f8b9…
== v2  99ec…  b028…  c96e…  3d6f…      ← only the top layer (index.html) differs
Copying blob … skipped: already exists   (every base layer, on every copy)
```

---

## 6. Lab results

| Stage | Result |
|---|---|
| Before | No images in the repository; robot without permissions |
| Broken (3 ways) | `unauthorized` · `Dockerfile` not found · build args ignored |
| After | `v1`, `v2`, `latest` in Quay; each built in-cluster with the token only inside a Secret; `hello from v1` / `hello from v2` verified |

---

## 7. Detailed solution explanation (RCA)

### Fault 1 – `unauthorized` after a successful login
- **Root cause:** authentication succeeded (the robot exists, the token is right); **authorisation** failed (the robot had no permission on the repository).
- **Fix:** repository → *Settings* → *User and Robot Permissions* → robot = **Write**.
- **Prevention:** create the robot with permissions on the repositories it needs; one robot per pipeline, never your own account.

### Fault 2 – `Dockerfile: no such file or directory`
- **Root cause:** a Docker-strategy build looks for a file named **`Dockerfile`**. Podman also accepts `Containerfile`; the OpenShift build does not, unless told.
- **Fix:** `spec.strategy.dockerStrategy.dockerfilePath: Containerfile`.

### Fault 3 – build arguments silently ignored
- **Root cause:** `oc start-build --build-arg` is **not supported for binary builds**. Without the fix, every build would have used the default `VERSION=v1`, and `v2` would have been a copy of `v1` – a wrong image with a right-looking tag.
- **Fix:** put the argument in the BuildConfig: `spec.strategy.dockerStrategy.buildArgs`, changed before each build.
- **Prevention:** after a build, **test the content** (`hello from v2`), not just the tag.

### Why build in the cluster at all?
The terminal host had no subuid range for my user, so rootless podman could not unpack images, and I have no root there ([RCA-001](../../rca/RCA-001-rootless-podman-subuid.md)). Building in OpenShift avoids the host entirely – and it's how real teams build: a pipeline builds, a robot Secret pushes, nobody's laptop is involved.

---

## 8. Learnings

**In simple words**
- Logging in and being allowed to change something are two different checks.
- A label (tag) can move; a fingerprint (digest) can't.
- Two versions of an app share most of their layers – only what changed is stored and moved again.

**As an engineer**
- Store registry credentials as a `dockerconfigjson` Secret; enter tokens with `read -s` so they never reach shell history.
- `kind: DockerImage` in `spec.output.to` pushes to an external registry; `ImageStreamTag` pushes to the internal one.
- Binary builds: set `dockerfilePath` and `buildArgs` in the BuildConfig.
- `Writing manifest` before a later error usually means the image **is** there – check with `skopeo list-tags`.
- Record the pushed **digest** from the build log; that's what you deploy.

**Interview questions**
1. *Login to the registry works but `push` says unauthorized. Why?* – Authentication vs authorisation: the account has no write permission on that repository.
2. *How does an OpenShift build push to an external registry?* – `spec.output.to.kind: DockerImage` plus `spec.output.pushSecret` referencing a `dockerconfigjson` Secret (ideally a robot account).
3. *Why use a robot account instead of your own credentials?* – Least privilege, can be revoked or rotated alone, auditable as "the pipeline", no personal password in automation.
4. *Two tags, same layers – how much does the registry store?* – The shared layers once; only the differing layers, config and manifest are new.

Next: [IR-02 – the rollback that undid itself](IR-02-image-trigger-rollback-undone.md).
