# Image and registry drills: build, publish, release and roll back

Hands-on drills with an **external registry (Quay.io)** and a real OpenShift 4.19 cluster. Each one follows the same eight sections as the [network drills](../networking/README.md): problem statement, detailed description, lab setup, execution summary, observations, results, RCA, learnings.

**Background:** how images, tags, digests and the registry API work under the hood → [Container images and OCI, from scratch](https://github.com/NookireddiDileep/kubernetes-labs/blob/main/reference/R13-container-images-and-oci.md) in kubernetes-labs.

## The path these drills cover

```text
 source folder
    ▼  BuildConfig (Docker strategy, binary input) ─────── IR-01  Dockerfile name · build args
 build pod
    ▼  push with robot Secret (pushSecret) ─────────────── IR-01  unauthorized (no Write)
 quay.io/<user>/<repo>:v1 / :v2 / :latest  (tags → digests)
    ▼  ImageStream import (prod ← latest)
 ImageStreamTag hello-quay:prod = digest
    ▼  image trigger ────────────────────────────────────── IR-02  trigger on wrong container
 Deployment image = …@sha256:<digest> ─► rollout ───────── IR-02  rollback undone by the trigger
```

## The drills

| ID | Drill | What you see | Root cause | Key lesson |
|---|---|---|---|---|
| [IR-01](IR-01-build-in-cluster-push-to-quay.md) | Build in OpenShift, push to Quay | `unauthorized` · `Dockerfile: no such file` · build args ignored | No Write permission · file named `Containerfile` · binary builds ignore `--build-arg` | Authentication ≠ authorisation; set `dockerfilePath` and `buildArgs` in the BuildConfig; verify content, not just tags |
| [IR-02](IR-02-image-trigger-rollback-undone.md) | The rollback that undid itself | New version released but app unchanged; `rollout undo` reverted by itself | `:latest` + missing trigger; trigger re-applies the ImageStream after undo | Never deploy `:latest`; with triggers, roll back by re-tagging the ImageStream to a digest |

Related: [RCA-001 – rootless podman without subuid ranges](../../rca/RCA-001-rootless-podman-subuid.md) (why the images are built in the cluster) · [OCP-009 – copy images to a registry](../../stories/DO180/OCP-009-copy-images-to-registry.md).
