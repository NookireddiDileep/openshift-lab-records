# Story-02 — Store application manifests on the main branch

**Ticket:** KAN-5 · **Manifests repo:** [hello-web-manifests](https://github.com/NookireddiDileep/hello-web-manifests) · **Pull request:** [#1](https://github.com/NookireddiDileep/hello-web-manifests/pull/1)

## 1. Problem statement

Store the application's manifests — `Deployment.yaml`, `Service.yaml`, `Route.yaml` — on the `main` branch of a GitHub repository, so that `main` is the single source of truth for what runs on the cluster.

## 2. Detailed description of the problem

In [Story-01](../story-01-declarative-deploy/) the manifests lived inside this lab-records repo, next to notes and write-ups. Real teams keep deployable files in their **own small repository**, because deployment tools (and people) should read one clean place that contains only what should run.

| Repo | Holds | Read by |
| --- | --- | --- |
| `openshift-lab-records` | Write-ups, RCAs, learning records | People |
| `hello-web-manifests` | Only the app's deployable YAML; `main` = what should run | The cluster, deploy tools |

Changes reach `main` only through a **branch and a pull request**: work happens on a branch, is reviewed, and is merged. `main` stays clean and every change has a reason and a history.

## 3. Lab setup with all commands

**GitHub (browser):**

1. Create the public repo `hello-web-manifests` with a README (so `main` exists).
2. Give the Jira–GitHub app access to the new repo (GitHub → Settings → Installations → Atlassian → Configure → select the repo).
3. From the Jira ticket: Create branch → `KAN-5-store-manifests`, from `main`.
4. Upload `Deployment.yaml`, `Service.yaml`, `Route.yaml` to the branch.
5. Open a pull request into `main`, review the files, merge.

**Cluster — deploy straight from `main`:**

```bash
oc new-project story02
URL=https://raw.githubusercontent.com/NookireddiDileep/hello-web-manifests/main
oc apply -f $URL/Deployment.yaml -f $URL/Service.yaml -f $URL/Route.yaml
oc rollout status deployment/hello-web
oc get deploy,pods,svc,endpoints,route
HOST=$(oc get route hello-web -o jsonpath='{.spec.host}')
curl -k -s -o /dev/null -w '%{http_code}\n' https://$HOST
curl -k -s https://$HOST | grep -i '<title>'
```

## 4. My lab execution summary

1. Created the manifests repo with a README, so `main` existed.
2. Created the story branch from the Jira ticket and uploaded the three files.
3. Spotted that the uploaded names were `Deployment .yaml` (with a space); renamed all three on the branch before the pull request.
4. Opened pull request #1, checked the files, merged into `main`.
5. Deployed to a new project using only the raw `main` URLs and tested the route.

## 5. Observations

- The uploaded files arrived as `Deployment .yaml`, `Route .yaml`, `Service .yaml`. A space in a file name breaks `oc apply -f Deployment.yaml` and any check for exact names. Fixed on the branch, so `main` never saw the bad names.
- The first upload commit had the default message "Add files via upload", with no ticket key, so Jira did not link that commit. The rename commits carried `KAN-5` and were linked.
- After deploying from `main`: 2/2 pods Ready, endpoints listed both pod IPs immediately, HTTPS returned `403` with the RHEL test-page title.
- The pod names carried the same template hash as the fixed Story-01 ReplicaSet (`c85ccc69d`), in a different project and from a different repo.

## 6. Lab results

```text
deployment.apps/hello-web   2/2   2   2
pod/hello-web-c85ccc69d-p7j4g   1/1   Running
pod/hello-web-c85ccc69d-r4dnx   1/1   Running
endpoints/hello-web   10.128.0.179:8080,10.129.0.223:8080
route/hello-web   hello-web-story02.apps.<cluster-domain>   edge/Redirect
curl https://hello-web-story02.apps.<cluster-domain>  ->  403 + "Test Page for the HTTP Server on Red Hat Enterprise Linux"
```

Story requirement met: the three manifests are on `main`, and the app was deployed from `main` alone.

## 7. Detailed solution explanation

- **Why a separate repo?** A deploy tool watching `main` should see only deployable files. Notes, drafts and drills in the same repo would be noise at best, and accidental deployments at worst.
- **Why a branch and a pull request, not a direct upload to `main`?** `main` is what runs. A pull request is the gate in front of it: the change is reviewed, checks can run, and the history records who changed what and why. Several people can work on their own branches without disturbing `main`.
- **Why the 403 is success:** httpd has no `index.html`, so it serves its test page with status 403. The router's own "Application is not available" page (503) would mean no backend; a 403 from httpd means the request reached the pod.
- **Why the same hash:** the ReplicaSet name ends in a hash of the pod template. The same template produces the same hash anywhere, which confirms `main` holds exactly the version fixed in Story-01 (TCP readiness probe).

## 8. Learnings

- `main` is the source of truth: anyone can recreate the app from it, with nothing copied from a laptop. This is the base GitOps builds on.
- A repo needs at least one commit (the README) before it has a `main` branch to branch from.
- Check file names after a browser upload; a stray space is easy to miss and breaks commands.
- Put the ticket key in every commit message, or the commit won't appear on the ticket.
- Deploying from `raw.githubusercontent.com/<owner>/<repo>/<branch>/<file>` is a quick way to prove a branch's content is deployable.
