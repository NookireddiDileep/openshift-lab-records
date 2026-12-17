# Story-03 — Update the Deployment resources and promote through environments

**Ticket:** KAN-6 · **Manifests repo:** [hello-web-manifests](https://github.com/NookireddiDileep/hello-web-manifests) · **Pull request:** [#2](https://github.com/NookireddiDileep/hello-web-manifests/pull/2)

## 1. Problem statement

1. Create a new branch named after the Jira story.
2. Change the Deployment to 3 replicas.
3. Add resource requests: cpu `10m`, memory `50Mi`.
4. Test on the test environment, then merge to `main`.
5. From `main`, roll out to the QA and PROD environments.

## 2. Detailed description of the problem

Two kinds of change are mixed in this story, and they behave differently:

| Change | Where it sits in the Deployment | What happens when applied |
| --- | --- | --- |
| `replicas: 3` | `spec.replicas` — **outside** the pod template | Same ReplicaSet, just more pods |
| `requests: cpu 10m, memory 50Mi` | `spec.template.spec.containers[].resources` — **inside** the pod template | Template changes → **new ReplicaSet** → rolling update |

**Requests** are what a pod reserves on a node: the scheduler only places a pod where that much CPU and memory is still unreserved, and project quotas count them. **Limits** (the existing `memory: 256Mi`) are the ceiling a container may use.

The environments are promoted in order — **test → QA → PROD** — and only `main` is deployed to QA and PROD, so they run exactly what was reviewed and merged. In this lab the three environments are three projects on one cluster (`hello-test`, `hello-qa`, `hello-prod`); on separate clusters only the login/context switch changes.

## 3. Lab setup with all commands

**GitHub:** branch `KAN-6-update-deployment` from `main`; edit `Deployment.yaml` (replicas and requests); commit with `KAN-6` in the message.

**Test — current `main` first, then the branch on top:**

```bash
oc new-project hello-test
MAIN=https://raw.githubusercontent.com/NookireddiDileep/hello-web-manifests/main
BR=https://raw.githubusercontent.com/NookireddiDileep/hello-web-manifests/KAN-6-update-deployment

oc apply -f $MAIN/Deployment.yaml -f $MAIN/Service.yaml -f $MAIN/Route.yaml
oc rollout status deployment/hello-web
oc get rs

oc diff -f $BR/Deployment.yaml
oc apply -f $BR/Deployment.yaml
oc rollout status deployment/hello-web
oc get rs,pods
oc get deploy hello-web -o jsonpath='{.spec.template.spec.containers[0].resources}{"\n"}'
```

**GitHub:** pull request #2 → merge into `main`.

**QA and PROD — from `main` only:**

```bash
MAIN=https://raw.githubusercontent.com/NookireddiDileep/hello-web-manifests/main
for ENV in hello-qa hello-prod; do
  oc new-project $ENV >/dev/null
  oc apply -n $ENV -f $MAIN/Deployment.yaml -f $MAIN/Service.yaml -f $MAIN/Route.yaml
  oc rollout status deployment/hello-web -n $ENV
  oc get rs,pods -n $ENV
  oc get deploy hello-web -n $ENV -o jsonpath='{.spec.template.spec.containers[0].resources}{"\n"}'
done
```

## 4. My lab execution summary

1. Created the story branch and edited `Deployment.yaml` (replicas 3, requests 10m / 50Mi), keeping the memory limit.
2. Predicted that `replicas` alone would not create a new ReplicaSet but the requests would.
3. In `hello-test`: deployed the old `main` version, previewed the branch with `oc diff`, applied it, watched the rolling update.
4. Merged pull request #2 into `main`.
5. Deployed `main` to `hello-qa` and `hello-prod`.

## 5. Observations

- `oc diff` showed exactly three spec changes: `replicas 2 → 3`, `cpu 50m → 10m`, `memory 64Mi → 50Mi` (plus `generation 1 → 2`, written by the cluster).
- Test: a new ReplicaSet `595756b7c4` went to 3/3 while the old `c85ccc69d` dropped to 0; new pods were added one at a time and the old ones terminated only after the new ones were ready.
- QA and PROD each had a single ReplicaSet — **`595756b7c4`, the same hash as in test**.
- My first prediction was that each environment would get a different hash. It was wrong: the hash comes from the template's contents only, not from the project or cluster.

## 6. Lab results

```text
hello-test   replicaset hello-web-595756b7c4   3/3   (old hello-web-c85ccc69d at 0)
hello-qa     replicaset hello-web-595756b7c4   3/3
hello-prod   replicaset hello-web-595756b7c4   3/3
resources (all three): {"limits":{"memory":"256Mi"},"requests":{"cpu":"10m","memory":"50Mi"}}
```

## 7. Detailed solution explanation

- **Why a new ReplicaSet:** the ReplicaSet name ends in a hash of the pod template. Requests live inside the template, so the hash changed; `replicas` lives outside it.
- **Why the same hash everywhere:** the hash is computed from the template's contents only. Identical manifests produce identical hashes in any project or cluster — which is the proof that PROD runs exactly what was tested.
- **Why one ReplicaSet in QA/PROD but two in test:** test was updated from an older version, so the old ReplicaSet is kept at 0 for rollback; QA and PROD were fresh deployments of the final version.
- **Requests vs limits:** requests decide scheduling and count toward quotas; limits cap usage at run time (memory over the limit → the container is killed with OOMKilled).

## 8. Learnings

- Know which fields are inside the pod template; that decides whether a change rolls out new pods.
- Test on a running copy of the current version, not only on a fresh deployment — that's where `oc diff` and the rolling update are visible.
- Promote only from `main`; compare the ReplicaSet hash across environments to confirm the same release is running everywhere.
- Write down the prediction before running: being wrong about the hash taught the most important point of this story.
