# Story-01 — Deploy an application from source code (declarative) and access it from outside

**Ticket:** KAN-4 · **Branch:** `KAN-4-Story-01-Deploy-application-using-source-code` · **Manifests:** [manifests/](manifests/)

## 1. Problem statement

Deploy a web application on OpenShift and make it reachable from outside the cluster, using only YAML files kept in Git (the declarative way). Three files are required: `deployment.yaml`, `service.yaml`, `route.yaml`.

## 2. Detailed description of the problem

"Declarative" means we describe the end state in files, store them in Git, and let OpenShift make the cluster match them with `oc apply`. We do not fix things by hand with `oc edit` or `oc scale`, because then Git and the cluster stop agreeing.

Three objects work together, linked by **labels** and **ports**:

| Object | Job | Link to the next object |
| --- | --- | --- |
| Deployment `hello-web` | Runs 2 pods of the Red Hat UBI httpd image on port 8080 | Pods carry label `app: hello-web` |
| Service `hello-web` | Gives the pods one stable internal address | `selector: app: hello-web`, `targetPort: 8080` |
| Route `hello-web` | Publishes the Service outside the cluster over HTTPS | `to: hello-web`, `targetPort: http` (the Service port name) |

The app listens on 8080, not 80: OpenShift runs containers as a random non-root user (the `restricted-v2` SCC), and non-root processes cannot open ports below 1024.

## 3. Lab setup with all commands

```bash
# get the manifests from Git
git clone -b KAN-4-Story-01-Deploy-application-using-source-code \
  https://github.com/NookireddiDileep/openshift-lab-records.git
cd openshift-lab-records/jira-stories/story-01-declarative-deploy

# deploy
oc new-project story01
oc apply -f manifests/

# verify every layer
oc get deploy,rs,pods,svc,endpoints,route
HOST=$(oc get route hello-web -o jsonpath='{.spec.host}')
curl -k https://$HOST
curl -I http://$HOST

# troubleshoot
oc describe pod -l app=hello-web | grep -i -A2 readiness
oc get events --sort-by=.lastTimestamp | tail -5
oc exec deploy/hello-web -- curl -s -o /dev/null -w '%{http_code}\n' localhost:8080/

# fix through Git, then re-apply
git pull
oc diff -f manifests/deployment.yaml
oc apply -f manifests/deployment.yaml
oc rollout status deployment/hello-web
oc get rs,pods,endpoints
curl -k -s -o /dev/null -w '%{http_code}\n' https://$HOST
curl -k -s https://$HOST | grep -i '<title>'
```

## 4. My lab execution summary

1. Wrote the three manifests and committed them to the KAN-4 branch.
2. Applied them: Deployment, Service and Route were created.
3. First test failed: the browser/curl got the OpenShift router page **"Application is not available"**.
4. Investigated layer by layer and found the pods were never Ready.
5. Fixed the readiness probe in Git, pulled, checked with `oc diff`, re-applied.
6. Rolling update completed; the app answered through the Route.

## 5. Observations

- Pods were `Running` but `0/1` Ready, with **0 restarts**, even after 4 minutes.
- `endpoints/hello-web` was **empty**, so the Service had nowhere to send traffic.
- The HTTP-to-HTTPS redirect worked (`302 Found` → `https://…`), so the Route itself was fine.
- Events: `Readiness probe failed: HTTP probe failed with statuscode: 403` (25 times per pod).
- From inside the pod: `curl localhost:8080/` returned **403**.

## 6. Lab results

After the fix:

```text
replicaset.apps/hello-web-56db48c64b   0  0  0   (old, kept for rollback)
replicaset.apps/hello-web-c85ccc69d    2  2  2   (new)
pod/hello-web-c85ccc69d-x5zwc   1/1  Running
pod/hello-web-c85ccc69d-zjn5m   1/1  Running
endpoints/hello-web   10.128.0.108:8080,10.129.1.40:8080
curl https://hello-web-story01.apps.<cluster-domain>  ->  403 + "Test Page for the HTTP Server on Red Hat Enterprise Linux"
```

The 403 is now the **expected** answer: it comes from httpd itself (it has no `index.html`, so it shows its test page with status 403). The request travelled Route → Service → Pod. Story requirement met.

## 7. Detailed solution explanation (RCA)

**Symptom:** router page "Application is not available" (HTTP 503) on the Route URL.

**Chain of cause and effect:**

1. The readiness probe did `GET /` on port 8080.
2. The httpd image has no `index.html`, so `/` returns its welcome page **with status 403**.
3. A readiness probe passes only on status 200–399, so every check failed.
4. A pod that is not Ready is **left out of the Service endpoints** (it is not restarted).
5. The Service had zero endpoints, so the router had no backend and returned its own 503 page.

**Root cause:** the readiness probe checked a URL that can never return success for this image.

**Fix (in Git, not on the cluster):** change the readiness probe from `httpGet /` to `tcpSocket` on port 8080, which proves the server accepts connections. Committed to the KAN-4 branch, pulled, previewed with `oc diff` (only the probe changed; `generation` went 1 → 2), applied. The Deployment did a rolling update: new ReplicaSet up, waited for Ready, old pods removed one at a time.

**Better long-term fix:** give the app a real health page (for example a ConfigMap with `index.html` mounted at `/var/www/html`, or a `/healthz` path) and probe that with `httpGet`, so readiness checks the app, not just the port.

## 8. Learnings

- **Readiness ≠ liveness.** Readiness decides whether a pod gets traffic; liveness decides whether it gets restarted. A failing readiness probe gives "Running, 0/1, 0 restarts, empty endpoints".
- **"Application is not available" means the router has no healthy backend.** Check `oc get endpoints` first — empty endpoints point to labels/selectors or readiness.
- **Troubleshoot bottom-up:** pods → events → endpoints → service → route → curl.
- **Test from inside the pod** (`oc exec … curl localhost:8080`) to separate app problems from network problems.
- **Fix in Git, preview with `oc diff`, then `oc apply`.** The cluster stays equal to what is in Git.
- A changed pod template creates a **new ReplicaSet**; the old one is kept at 0 for `oc rollout undo`.
- Know your image: a 403 from httpd's test page is normal; the same 403 in a readiness probe is a failure.
