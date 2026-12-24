# Story-06 — Deploy nginx with Helm, pinned to an older version

**Ticket:** KAN-9 · **Chart:** `openshift-helm-charts/redhat-nginx-template` **0.0.1** (latest is 0.0.2) · **nginx:** 1.20 (latest available is 1.24) · **Project:** `story06-helm`

## 1. Problem statement

1. Create an nginx application through Helm.
2. Don't install the latest version: pin a specific older chart or app version.

## 2. Detailed description of the problem

A Helm **chart** is a package of templated manifests with a `values.yaml`. Installing it creates a **release** (here `web`); every install, upgrade or rollback adds a **revision**. Two version numbers matter:

| Version | Where it shows | Pinned with |
| --- | --- | --- |
| **Chart version** — the package | `helm search repo -l` → CHART VERSION; `helm list` → CHART | `helm install … --version 0.0.1` |
| **App version** — the software inside | APP VERSION column, or a value in the chart | here the value `nginx_version` |

Without `--version`, Helm installs the newest chart in the repo. Most public nginx charts run as root or a fixed UID and are rejected by OpenShift's default `restricted-v2` SCC, so a Red Hat chart from the OpenShift Helm repository was used.

`redhat-nginx-template` is a **Source-to-Image (S2I)** app. It does not run a ready-made image; it builds one:

```text
BuildConfig nginx-example ── clones github.com/sclorg/nginx-ex (master)
        │                   builds FROM ImageStreamTag nginx:<nginx_version>
        ▼
ImageStream nginx-example:latest ── Deployment nginx-example (image trigger) ── Service ── Route
```

## 3. Lab setup with all commands

```bash
oc new-project story06-helm
helm repo list                                     # openshift-helm-charts -> https://charts.openshift.io/
helm search repo nginx -l                          # redhat-nginx-template 0.0.2 (latest), 0.0.1
helm show chart  openshift-helm-charts/redhat-nginx-template --version 0.0.1
helm show values openshift-helm-charts/redhat-nginx-template --version 0.0.1   # nginx_version: 1.20-ubi8, namespace: openshift
helm template web openshift-helm-charts/redhat-nginx-template --version 0.0.1 | grep '^kind:' | sort | uniq -c
#   BuildConfig, Deployment, ImageStream, Pod (helm test hook), Route, Service — all namespaced

oc get istag nginx:1.20-ubi8 -n openshift          # NotFound
oc get is nginx -n openshift -o jsonpath='{range .spec.tags[*]}{.name}{"  "}{end}{"\n"}'
#   1.20-ubi9  1.22-ubi8  1.22-ubi9  1.24-ubi9  latest

helm install web openshift-helm-charts/redhat-nginx-template --version 0.0.1 \
  --set nginx_version=1.20-ubi9 -n story06-helm --dry-run=server
helm install web openshift-helm-charts/redhat-nginx-template --version 0.0.1 \
  --set nginx_version=1.20-ubi9 -n story06-helm
helm list ; helm get values web

# troubleshooting (see RCA)
oc get bc,is,deploy
oc describe bc nginx-example
oc get events --sort-by=.lastTimestamp | tail

# fix
oc tag openshift/nginx:1.20-ubi9 story06-helm/nginx:1.20-ubi9
oc get builds -w ; oc logs bc/nginx-example
oc get pods ; oc get deploy nginx-example
curl -s -o /dev/null -w '%{http_code}\n' http://$(oc get route nginx-example -o jsonpath='{.spec.host}')
oc rsh deploy/nginx-example nginx -v
```

## 4. My lab execution summary

1. Searched the configured Helm repo; found `redhat-nginx-template` with versions 0.0.2 (latest) and 0.0.1.
2. Rendered 0.0.1 with `helm template` before installing: an S2I chart (BuildConfig, ImageStream, Deployment, Service, Route), only namespaced objects.
3. Checked the builder image first: the chart's default `nginx:1.20-ubi8` does not exist on this cluster. Chose the oldest available tag, `1.20-ubi9`.
4. Installed release `web` with `--version 0.0.1 --set nginx_version=1.20-ubi9`. Status `deployed`, but no build, no pod, route answered 503.
5. Events showed the BuildConfig looking for `nginx:1.20-ubi9` in `story06-helm` instead of `openshift`.
6. Created a local tag pointing to the `openshift` image (`oc tag`). The ImageChange trigger started build #1 by itself; it cloned commit `111351e`, built and pushed in 21 s; the Deployment rolled out; route returned 200.
7. Confirmed chart 0.0.1 and nginx 1.20.1. Rendered 0.0.2 for comparison.

## 5. Observations

- `helm install` reported `STATUS: deployed` while the app was not running: Helm only confirms the objects were created, not that the app works.
- `oc get bc` showed `LATEST 0` and the ImageStream had no tags: no build had ever been created.
- Event (25 times): `BuildConfigInstantiateFailed … Error resolving ImageStreamTag nginx:1.20-ubi9 in namespace story06-helm: imagestreams "nginx" not found`.
- The rendered BuildConfig's `from:` has a `name` but no `namespace`, so it defaults to the BuildConfig's own project. The chart's `namespace: openshift` value is not used there.
- Knock-on event: `FailedCreate … spec.containers[0].image: Invalid value: " "`. The Deployment's image is filled in by an image trigger from `nginx-example:latest`, which did not exist yet.
- After `oc tag`, the build started without `oc start-build`: creating the tag counted as an image change.
- Chart **0.0.2** has the same missing namespace, and its default builder `nginx:1.24-ubi8` is also absent here. The latest chart would have failed the same way.
- The bastion prints times in CET (`+0100`); match them carefully against local time.

## 6. Lab results

```text
helm list:   web  story06-helm  rev 1  deployed  nginx-template-0.0.1  0.0.1
values:      nginx_version: 1.20-ubi9
build:       nginx-example-1  Git@111351e  Complete  21s
image:       story06-helm/nginx-example@sha256:83ba86dc…
pods:        nginx-example-1-build Completed · nginx-example-889856695-qskf6 1/1 Running
nginx -v:    nginx/1.20.1
curl route:  200
```

## 7. Detailed solution explanation (RCA)

**Root cause:** the chart's BuildConfig refers to the builder image stream tag without a namespace, so OpenShift looked for `nginx:<version>` in the release's own project, where it doesn't exist. The build could not be created, so no image reached `nginx-example:latest`, and the Deployment's pods had an empty image.

**Contributing cause:** the chart's default builder tag (`1.20-ubi8` in 0.0.1, `1.24-ubi8` in 0.0.2) isn't present in this cluster's `openshift/nginx` image stream.

**Fix:** pin the chart (`--version 0.0.1`) and the nginx version (`--set nginx_version=1.20-ubi9`, an existing tag), then create the tag the BuildConfig expects in the project: `oc tag openshift/nginx:1.20-ubi9 story06-helm/nginx:1.20-ubi9`. The ImageChange trigger then builds and deploys by itself. The Helm release is unchanged.

**Better long-term fix:** a chart value for the builder namespace used in `from.namespace` (an upstream chart change), or a values override if a later chart offers one.

## 8. Learnings

- Pin both versions and know which is which: `--version` for the chart, a chart value for the app.
- Before installing, run `helm show values` and `helm template … | grep kind:` to see what a chart will create and what it depends on.
- Check that the images a chart needs exist on *this* cluster (`oc get is -n openshift`).
- `helm install` "deployed" ≠ app working; always check pods, builds, endpoints and the route.
- S2I chain to debug in order: BuildConfig → Build → ImageStream tag → Deployment trigger → Pod.
- An ImageStreamTag without a namespace means "this project"; `oc tag` can bring an image stream tag from another project into yours.
- Pinning an older version doesn't avoid bugs; here the newer chart had the same one.
