# Story-04 — Hotfix: validate with diff and dry-run, then deploy

**Ticket:** KAN-7 · **Manifests repo:** [hello-web-manifests](https://github.com/NookireddiDileep/hello-web-manifests) · **Pull request:** [#3](https://github.com/NookireddiDileep/hello-web-manifests/pull/3)

## 1. Problem statement

1. Create a hotfix branch named after the Jira story.
2. Change the application image from version x to a valid version y.
3. Add the label `access=external` to the application.
4. Check what changes between the code and the running application (`oc diff`, dry-run).
5. Deploy the new version.
6. Merge to `main`.

## 2. Detailed description of the problem

**Image version.** The app ran `registry.access.redhat.com/ubi9/httpd-24:latest`. `latest` is a moving tag: Red Hat rebuilds and re-points it, so two pods started on different days can run different software from the same YAML. A fixed tag makes every environment run the same image and makes rollbacks exact.

**Label.** "On the application" means the pods should carry it, so it goes in the **pod template's** labels. It also goes on the Deployment's own labels, so the Deployment object can be found with `-l access=external`. It must **not** go into `spec.selector`: a Deployment's selector is immutable after creation, and it doesn't need to change — the selector only has to match a subset of the pod labels.

**Validate before deploying.**

| Tool | Question it answers |
| --- | --- |
| `oc diff -f <file>` | What exactly would change compared with the live object? |
| `oc apply -f <file> --dry-run=server` | Would the API server accept it? (schema, immutable fields, quotas, admission) — nothing is saved |

## 3. Lab setup with all commands

**Find and prove a fixed tag (offline, with `--help`):**

```bash
oc image info registry.access.redhat.com/ubi9/httpd-24:latest --filter-by-os=linux/amd64
#   version=1, release=1797444050  ->  candidate tag 1-1797444050
oc image info registry.access.redhat.com/ubi9/httpd-24:1-1797444050 --filter-by-os=linux/amd64 | grep Digest
```

**GitHub:** branch `KAN-7-hotfix-image-label`; in `Deployment.yaml` set the image to `:1-1797444050` and add `access: external` to `metadata.labels` and `spec.template.metadata.labels`.

**Validate against the running app, then deploy:**

```bash
oc project hello-test
BR=https://raw.githubusercontent.com/NookireddiDileep/hello-web-manifests/KAN-7-hotfix-image-label
oc diff -f $BR/Deployment.yaml
oc apply -f $BR/Deployment.yaml --dry-run=server
oc get rs,pods --show-labels                  # unchanged

oc apply -f $BR/Deployment.yaml
oc rollout status deployment/hello-web
oc get rs,pods --show-labels
oc get pods -l access=external
oc get deploy hello-web -o jsonpath='{.spec.template.spec.containers[0].image}{"\n"}'
HOST=$(oc get route hello-web -o jsonpath='{.spec.host}')
curl -k -s -o /dev/null -w '%{http_code}\n' https://$HOST
```

**Rollback practice:**

```bash
oc rollout history deployment/hello-web
oc rollout undo deployment/hello-web && oc rollout status deployment/hello-web
oc rollout undo deployment/hello-web && oc rollout status deployment/hello-web
```

**GitHub:** pull request #3 → merge into `main`.

## 4. My lab execution summary

1. Used `oc image info --help` to find `--filter-by-os` for the multi-architecture image, and read the `version` and `release` labels.
2. Proved the tag `1-1797444050` exists; its digest matched `latest` at that moment.
3. Edited the Deployment on the hotfix branch (image + two label sections; selector left alone).
4. Ran `oc diff` and a server dry-run against the running app; confirmed nothing changed.
5. Applied, verified pods, labels, image and route.
6. Practised `oc rollout undo` and back; merged pull request #3.

## 5. Observations

- `oc image info` on `:latest` failed until a platform was chosen: the tag points to a manifest list with four architectures.
- `latest` had been rebuilt 13 hours earlier — the reason not to rely on it.
- `oc diff` showed only the three intended changes: the image and `access: external` in two places (plus `generation 2 → 3`).
- The live object showed `imagePullPolicy: Always`, a default set when the Deployment was first created with `:latest`. Changing the tag doesn't change it, because the field isn't in the file.
- After the dry-run, pods and ReplicaSets were unchanged.
- After applying: a new ReplicaSet `7977b8b67c` with 3 pods labelled `access=external`; route returned `403` (httpd's test page — the app answered).
- A new ReplicaSet was created even though the image bytes were identical: the hash follows the template's text, and the image string and labels changed.

## 6. Lab results

```text
replicaset hello-web-c85ccc69d    0   (Story-02)
replicaset hello-web-595756b7c4   0   (Story-03)
replicaset hello-web-7977b8b67c   3   (Story-04)   access=external,app=hello-web
image: registry.access.redhat.com/ubi9/httpd-24:1-1797444050
curl https://hello-web-hello-test.apps.<cluster-domain>  ->  403 (httpd test page)
```

## 7. Detailed solution explanation

- **Fixed tag over `latest`:** reproducible environments, upgrades only through a reviewed change, exact rollback. Pinning the digest (`@sha256:…`) is stricter still, because a tag can be moved but a digest cannot.
- **Labels:** pods copy labels only from the pod template; the Deployment's own labels describe the Deployment object. The selector stays as it was — it is immutable and only needs to match a subset.
- **diff + dry-run:** `oc diff` shows *what* would change; `--dry-run=server` checks the change *would be accepted*. Together they catch mistakes before anything runs.
- **Rollback:** each old ReplicaSet is kept at 0. `oc rollout undo` re-applies the previous template as a new revision. In a GitOps flow, the lasting rollback is reverting the commit on `main`.

## 8. Learnings

- `oc <command> --help` answered the multi-arch problem without the internet.
- Never ship `:latest`; prove a tag exists and what it points to before using it.
- Labels for pods go in the template; never edit a Deployment's selector.
- Run `oc diff` and `--dry-run=server` before every change to a running app.
- Defaults are set once at creation (`imagePullPolicy`); the live object can hold fields the file never mentions.
- `oc rollout history` shows `CHANGE-CAUSE <none>` unless the reason is recorded (`kubernetes.io/change-cause` annotation); with GitOps the commit message and ticket key carry it.
