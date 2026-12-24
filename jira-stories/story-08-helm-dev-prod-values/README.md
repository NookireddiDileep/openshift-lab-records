# Story-08 — One Helm chart, two environments (DEV and PROD) with separate values files

**Ticket:** KAN-11 · **Chart:** the extended `redhat-nginx-template` 0.0.2 from [Story-07](../story-07-helm-nginx-latest-ingress/README.md), versioned `0.0.2-local.1` · **Projects:** `story08-dev`, `story08-prod`

## 1. Problem statement

1. Install the nginx application on the DEV and PROD clusters using Helm.
2. DEV: 2 replicas; requests cpu=10m, memory=70Mi; latest version.
3. PROD: 3 replicas; requests cpu=20m, memory=80Mi; limits cpu=30m, memory=120Mi; not the latest version.
4. Make sure the values file is not overwritten.

## 2. Detailed description of the problem

The standard pattern is **one chart, one values file per environment**:

```text
                     redhat-nginx-template (chart defaults: values.yaml, never edited per env)
                       │                                   │
          -f values-dev.yaml                     -f values-prod.yaml
                       ▼                                   ▼
   release web in DEV (2 replicas, requests,     release web in PROD (3 replicas, requests
   no limits, nginx 1.24 = latest)               + limits, nginx 1.20 = older)
```

The lab had one practice cluster, so DEV and PROD were two projects. With two real clusters the only change is the target: `helm … --kube-context <dev|prod>` (see `oc config get-contexts`).

"Values file not overwritten" was handled at three levels:

- the chart's own `values.yaml` holds defaults only and is never edited per environment;
- each environment file is read-only (`chmod 444`) and is the single source of truth for that environment;
- every install and upgrade passes its file again (`helm upgrade --install … -f values-<env>.yaml`), never `--reuse-values`, which silently keeps old values.

Two Helm behaviours decide the result:

- **Values are deep-merged.** A map in your file only overrides the keys it names; other keys from the chart defaults stay. A key set to `null` is removed.
- **`values.schema.json`.** A chart can ship a JSON Schema; Helm validates the merged values against it on `template`, `install` and `upgrade`, and refuses to render if they don't match.

## 3. Lab setup with all commands

```bash
mkdir -p ~/story08 && cd ~/story08
cp -r ~/story07/redhat-nginx-template .
sed -i 's/^version: 0.0.2$/version: 0.0.2-local.1/' redhat-nginx-template/Chart.yaml   # mark the local fork

cat > values-dev.yaml <<'YAML'
nginx_version: 1.24-ubi9
replicas: 2
resources:
  requests:
    cpu: 10m
    memory: 70Mi
  limits: null          # remove the chart default limit
YAML

cat > values-prod.yaml <<'YAML'
nginx_version: 1.20-ubi9
replicas: 3
resources:
  requests:
    cpu: 20m
    memory: 80Mi
  limits:
    cpu: 30m
    memory: 120Mi
YAML
chmod 444 values-dev.yaml values-prod.yaml

oc new-project story08-dev ; oc new-project story08-prod
oc tag openshift/nginx:1.24-ubi9 story08-dev/nginx:1.24-ubi9      # builder tag (BuildConfig has no namespace, see Story-06)
oc tag openshift/nginx:1.20-ubi9 story08-prod/nginx:1.20-ubi9

for env in dev prod; do
  helm template web ./redhat-nginx-template -f values-$env.yaml | grep -A8 -E 'replicas:|resources:'
done
helm upgrade --install web ./redhat-nginx-template -f values-dev.yaml  -n story08-dev
helm upgrade --install web ./redhat-nginx-template -f values-prod.yaml -n story08-prod

for env in dev prod; do
  oc wait --for=condition=Complete build/nginx-example-1 -n story08-$env --timeout=300s
  oc rollout status deploy/nginx-example -n story08-$env --timeout=180s
  oc get deploy nginx-example -n story08-$env
  oc get deploy nginx-example -n story08-$env -o jsonpath='{.spec.template.spec.containers[0].resources}{"\n"}'
  oc rsh -n story08-$env deploy/nginx-example nginx -v
  curl -s -o /dev/null -w '%{http_code}\n' http://$(oc get route nginx-example -n story08-$env -o jsonpath='{.spec.host}')
  helm get values web -n story08-$env
done
helm list -A | grep story08
```

## 4. My lab execution summary

1. Copied the extended chart from Story-07 and gave it its own version, `0.0.2-local.1`.
2. Wrote `values-dev.yaml` and `values-prod.yaml`, made both read-only, created the two projects and the builder tags.
3. DEV installed and rolled out: 2/2, requests only, nginx 1.24.0, route 200.
4. PROD was first written with `nginx_version: 1.22-ubi9`. `helm template` and `helm upgrade --install` both failed with a schema error, and nothing was created.
5. Read `values.schema.json`, picked `1.20-ubi9` (allowed by the chart and present on the cluster), changed the read-only file deliberately (`chmod u+w` → edit → `chmod a-w`), replaced the builder tag, reinstalled.
6. PROD rolled out: 3/3, requests and limits as asked, nginx 1.20.1, route 200.

## 5. Observations

- Without `limits: null`, DEV would have inherited the chart default `limits.memory: 512Mi`, because Helm merges maps key by key. With it, DEV shows `{"requests":{"cpu":"10m","memory":"70Mi"}}`.
- Schema error: `at '/nginx_version': value must be one of 'latest', '1.20-ubi9', '1.24-ubi8', '1.24-ubi9', '1.26-ubi9', '1.26-ubi10'`. `1.22-ubi9` exists on the cluster but is not in the chart's list.
- The usable versions are the overlap of two lists: what the chart's schema allows and what the cluster's `openshift/nginx` image stream has. `1.26-*` is allowed but not on this cluster; `1.22-ubi9` is on the cluster but not allowed.
- The chart contradicts itself: the schema describes `1.26-ubi10` as the default, while `values.yaml` sets `1.24-ubi8`.
- `chmod 444` does not stop `sed -i`: it writes a new file and renames it over the old one, which needs write permission on the directory, not on the file. Read-only only protects against tools that write into the file in place.
- PROD's 30m CPU limit made the rollout noticeably slower (3 replicas took about a minute to become available).
- `helm list` prints chart and app version next to each other: `redhat-nginx-template-0.0.2-local.1` + `0.0.2`.

## 6. Lab results

| | DEV (`story08-dev`) | PROD (`story08-prod`) |
| --- | --- | --- |
| Release | `web` rev 1, chart `0.0.2-local.1` | `web` rev 1, chart `0.0.2-local.1` |
| Replicas | 2/2 | 3/3 |
| Resources | `{"requests":{"cpu":"10m","memory":"70Mi"}}` | `{"limits":{"cpu":"30m","memory":"120Mi"},"requests":{"cpu":"20m","memory":"80Mi"}}` |
| nginx | 1.24.0 (latest on the cluster) | 1.20.1 (older) |
| Route | 200 | 200 |
| Values file | `values-dev.yaml`, read-only | `values-prod.yaml`, read-only |

## 7. Detailed solution explanation (RCA)

**DEV limits:** the chart's default `resources.limits.memory` would have been merged into DEV. Setting `limits: null` in the DEV file removes that key, so DEV gets requests only, as asked.

**PROD failure:** the chart's `values.schema.json` restricts `nginx_version` to a fixed list. `1.22-ubi9` is not in it, so Helm refused to render before contacting the cluster. Fix: choose a version in both the schema list and the cluster's image stream (`1.20-ubi9`) and update the builder tag to match.

**Interpretation of "version":** here the nginx (application) version differs per environment and the chart is the same. If the chart version itself must differ, PROD can use chart 0.0.1 with the same template edits applied to it.

**Values file protection:** each environment's settings live in one file that is passed on every install and upgrade, so a change to one environment can never leak into the other. In a team this file lives in Git with review, which is stronger protection than file permissions.

## 8. Learnings

- One chart, one values file per environment; target clusters with `--kube-context`.
- `helm upgrade --install -f values-<env>.yaml` is the one command for first install and every change.
- Helm deep-merges values; `null` deletes a default key.
- Read a chart's `values.schema.json` before choosing values; schema errors appear at `helm template`, so render first.
- An allowed value must also exist on the cluster (here, an image stream tag).
- `chmod 444` is weak protection; Git and review protect values files properly.
- Never `--reuse-values` in a repeatable process: what's deployed should always equal what's in the file.
