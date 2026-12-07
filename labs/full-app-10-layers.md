# Full application, 10 layers – complete lab record (commands, real outputs, errors, fixes)

| | |
|---|---|
| **Date** | 7 Dec 2026, about 3.5 hours |
| **Cluster** | Shared lab cluster, OpenShift 4.19.39 (Kubernetes v1.32.13), user `lab-admin` (cluster-admin) |
| **Project** | `fullapp` · work folder `~/fullapp` on the lab terminal |
| **Image** | `registry.access.redhat.com/ubi9/httpd-24` (listens on 8080) |
| **Goal** | Build one application layer by layer – the components every real OpenShift app needs – proving it still works after each layer |
| **Result** | ✅ All 10 layers working. 4 problems hit and solved on the way (L4 test pod, L7 certificate CN, L8 HostNetwork router ×2) |
| **Public drill from it** | [ND-07 – the NetworkPolicy test that passed by accident](../drills/networking/ND-07-hostnetwork-router-networkpolicy-same-node.md) |

> Passwords used in the lab are replaced by `<lab-password>` / `<dev1-password>` here. Outputs are copied from my terminal (hostnames, IPs and names sanitised: nodes 192.0.2.x, pod IPs 10.0.x.x); only OpenSSL's key-generation dots and console banners are shortened (marked `…`).

**Contents**
- [The plan](#the-plan)
- [Cluster facts discovered during the lab](#cluster-facts-discovered-during-the-lab)
- [L0 Setup](#l0--setup) · [L1 Minimum](#l1--minimum-deployment--service--route) · [L2 ConfigMap](#l2--configmap-content-and-settings) · [L3 Secret](#l3--secret) · [L4 Storage](#l4--persistent-storage) · [L5 Probes](#l5--probes) · [Part 1 check](#part-1-check)
- [L6 Resources/HPA/PDB](#l6--resources-hpa-pdb) · [L7 TLS](#l7--tls-edge-route-with-own-certificate) · [L8 NetworkPolicy](#l8--networkpolicy) · [L9 SA + RBAC](#l9--serviceaccount-and-rbac) · [L10 Quota/LimitRange/export](#l10--quota-limitrange-and-export)
- [All errors in one table](#all-errors-in-one-table) · [Exam objectives covered](#exam-objectives-covered-red-hat-ex280) · [Q&A](#questions-and-my-answers) · [Final state and cleanup](#final-state-and-cleanup) · [Interview stories](#interview-stories-from-this-lab)

---

## The plan

```text
 L1 minimum ─► L2 config ─► L3 secret ─► L4 storage ─► L5 probes                         (Part 1)
 L6 resources+HPA+PDB ─► L7 TLS ─► L8 NetworkPolicy ─► L9 SA+RBAC ─► L10 quota + export    (Part 2)
```

What an app needs, in three layers:

| Layer | Components |
|---|---|
| **Minimum to run and be reachable** | Project, image, Deployment (→ ReplicaSet → Pod), labels/selectors, Service (+ EndpointSlice), Route (or LoadBalancer for non-HTTP), ServiceAccount + SCC (default `restricted-v2`) |
| **Production** | ConfigMap, Secret, PVC/StorageClass, readiness/liveness/startup probes, requests/limits, quota/LimitRange, replicas + HPA + PDB, TLS, NetworkPolicy, RBAC + dedicated SA, BuildConfig/ImageStream or Helm/Kustomize/GitOps, Jobs/CronJobs, logs/metrics |
| **Platform behind it** | API server + etcd, scheduler, kubelet + CRI-O, OVN-Kubernetes SDN, cluster DNS, router (HAProxy), OAuth + RBAC, SCC admission, internal registry, monitoring |

Request path: user → DNS (`*.apps` wildcard) → router → Route → Service → EndpointSlice → ready pod → container.

---

## Cluster facts discovered during the lab

```text
$ oc get nodes
NAME               STATUS   ROLES                         AGE    VERSION
master-0   Ready    control-plane,master,worker   130d   v1.32.13
worker-1   Ready    worker                        130d   v1.32.13

$ oc describe node master-0 | grep -A3 Taints
Taints:             <none>
Unschedulable:      false

$ oc get nodes -o wide | awk '{print $1, $6}'
master-0 192.0.2.10
worker-1 192.0.2.11

$ oc get ingresscontroller default -n openshift-ingress-operator -o jsonpath='{.status.endpointPublishingStrategy.type}'
HostNetwork

$ oc get pods -n openshift-ingress -o wide
istiod-openshift-gateway-7cd77c7ffd-84t9c               1/1  Running  0   5d    10.0.2.139    worker-1
team-x-gateway-class-f6d64787b-5lf5k   1/1  Running  0   5d    10.0.2.143    worker-1
router-default-7755dcd777-8nhxj                         1/1  Running  19  130d  192.0.2.10  master-0
```

| Fact | Consequence |
|---|---|
| **Only 2 nodes**; one control-plane node | 1 API server, **1 etcd member (no quorum protection)**, 1 OAuth pod → every OAuth change = ~30 s login outage (see [AU-01](../drills/authentication/AU-01-deleted-user-came-back.md)) |
| Master has role `worker` and **no taints** | App pods can run on the control-plane node |
| Router = **HostNetwork** on master-0, IP = node IP | Router traffic comes from the node → NetworkPolicy behaviour in L8 |
| `istiod-openshift-gateway` + gateway class pod in `openshift-ingress` | Gateway API is enabled on this cluster (not exam scope) |
| No default StorageClass; `nfs-storage` provisioner | Every PVC must name `nfs-storage`; NFS ignores size and RWO |

---

## L0 – Setup

```bash
mkdir -p ~/fullapp && cd ~/fullapp
oc new-project fullapp 2>/dev/null || oc project fullapp
```
```text
Now using project "fullapp" on server "https://api.ocp.example.com:6443".
```

---

## L1 – Minimum: Deployment → Service → Route

**Concept:** a Deployment keeps pods running (via a ReplicaSet), a Service gives them one stable name/IP, a Route gives a public URL.

```bash
oc create deployment web --image=registry.access.redhat.com/ubi9/httpd-24 --port=8080
oc rollout status deploy/web
oc expose deployment web --port=8080
oc expose service web
H=$(oc get route web -o jsonpath='{.spec.host}'); echo $H
oc get deploy,rs,pods,svc,endpointslices,route -l app=web
sleep 5; curl -s -o /dev/null -w '%{http_code}\n' http://$H/
```
```text
deployment.apps/web created
Waiting for deployment "web" rollout to finish: 0 of 1 updated replicas are available...
deployment "web" successfully rolled out
service/web exposed
route.route.openshift.io/web exposed
web-fullapp.apps.ocp.example.com
NAME                  READY   UP-TO-DATE   AVAILABLE   AGE
deployment.apps/web   1/1     1            1           17s
NAME                             DESIRED   CURRENT   READY   AGE
replicaset.apps/web-5965c9b9b7   1         1         1       17s
NAME                       READY   STATUS    RESTARTS   AGE
pod/web-5965c9b9b7-5dkth   1/1     Running   0          17s
NAME          TYPE        CLUSTER-IP      EXTERNAL-IP   PORT(S)    AGE
service/web   ClusterIP   172.30.x.x   <none>        8080/TCP   0s
NAME                                       ADDRESSTYPE   PORTS   ENDPOINTS    AGE
endpointslice.discovery.k8s.io/web-k2m86   IPv4          8080    10.0.2.7   0s
NAME                           HOST/PORT                                                         PATH   SERVICES   PORT   TERMINATION   WILDCARD
route.route.openshift.io/web   web-fullapp.apps.ocp.example.com          web        8080                 None
403
```

**Result:** ✅ the whole chain exists (Deployment → RS → pod → Service → EndpointSlice `10.0.2.7:8080` → Route).
**403 is expected:** httpd answered but has no `index.html` and refuses to list the folder. **403 = the app answered; 503 = the router had no ready pod.**
**Note:** `oc create deployment` names the container after the image → container name **`httpd-24`** (needed for `-c` options).

---

## L2 – ConfigMap: content and settings

**Concept:** non-secret configuration, either **mounted as files** or **injected as env vars**.

```bash
printf '<h1>Hello from fullapp</h1>\n<p>Layer 2: content from a ConfigMap</p>\n' > index.html
oc create configmap web-html --from-file=index.html
oc set volume deploy/web --add --name html --type configmap --configmap-name web-html --mount-path /var/www/html
oc create configmap web-settings --from-literal=APP_ENV=lab --from-literal=APP_COLOR=blue
oc set env deploy/web --from configmap/web-settings
oc rollout status deploy/web
sleep 5; curl -s http://$H/
oc exec deploy/web -- printenv APP_ENV APP_COLOR
```
```text
configmap/web-html created
deployment.apps/web volume updated
configmap/web-settings created
deployment.apps/web updated
Waiting for deployment "web" rollout to finish: 1 old replicas are pending termination...
deployment "web" successfully rolled out
<h1>Hello from fullapp</h1>
<p>Layer 2: content from a ConfigMap</p>
lab
blue
```

**Result:** ✅ page served from the ConfigMap; env vars present. **Every `oc set …` changes the pod template → a new rollout.**

---

## L3 – Secret

**Concept:** like a ConfigMap but for sensitive values; base64 in etcd (not encrypted unless etcd encryption is on) → protect with RBAC.

```bash
oc create secret generic web-db --from-literal=DB_USER=appuser --from-literal=DB_PASSWORD='<lab-password>'
oc set env deploy/web --from secret/web-db
oc rollout status deploy/web
oc exec deploy/web -- sh -c 'echo "user=$DB_USER, password length=${#DB_PASSWORD}"'
oc get deploy web -o jsonpath='{.spec.template.spec.containers[0].env}' | tr ',' '\n' | grep -A2 DB_
```
```text
secret/web-db created
deployment.apps/web updated
deployment "web" successfully rolled out
user=appuser, password length=10
{"name":"DB_USER"
"valueFrom":{"secretKeyRef":{"key":"DB_USER"
"name":"web-db"}}}
{"name":"DB_PASSWORD"
"valueFrom":{"secretKeyRef":{"key":"DB_PASSWORD"
"name":"web-db"}}}]
```

**Result:** ✅ the value reaches the container; the Deployment only stores a `secretKeyRef`, never the password.

---

## L4 – Persistent storage

**Concept:** a PVC requests storage; the StorageClass provisions it. this cluster has **no default StorageClass** → name `nfs-storage`.

### Attempt 1 – ❌ the test picked a dying pod
```bash
oc set volume deploy/web --add --name data --type pvc --claim-name web-data \
  --claim-size 1Gi --claim-mode rwo --claim-class nfs-storage --mount-path /data
oc rollout status deploy/web
oc get pvc web-data
P=$(oc get pods -l app=web --field-selector=status.phase=Running -o name | head -1)
oc exec $P -- sh -c 'date >> /data/visits.log; cat /data/visits.log'
oc delete $P
oc rollout status deploy/web
P=$(oc get pods -l app=web --field-selector=status.phase=Running -o name | head -1)
oc exec $P -- cat /data/visits.log
```
```text
deployment.apps/web volume updated
deployment "web" successfully rolled out
NAME       STATUS   VOLUME                                     CAPACITY   ACCESS MODES   STORAGECLASS   AGE
web-data   Bound    pvc-156a99f6-17c2-4782-9cca-9c1d3b7a54ee   1Gi        RWO            nfs-storage    5s
error: unable to upgrade connection: container not found ("httpd-24")
pod "web-6685486f8d-5t2r7" deleted
deployment "web" successfully rolled out
cat: /data/visits.log: No such file or directory
command terminated with exit code 1
```

**Error:** `container not found ("httpd-24")`, then `No such file or directory`.
**Root cause:** `rollout status` said "done" while the **old pod was still terminating**. A terminating pod keeps `status.phase=Running`, so the field selector picked it; its container had already stopped → the write never ran; `oc delete` removed that dying pod; the new pod had nothing. **The PVC was fine – the test was wrong.** (A classic trap: it also bit me in earlier DO180-level labs.)
**Fix:** target the Deployment (`oc exec deploy/web`) or pick by the STATUS column.

### Attempt 2 – ✅
```bash
oc get pods -l app=web
oc exec deploy/web -- sh -c 'date >> /data/visits.log; cat /data/visits.log'
P=$(oc get pods -l app=web --no-headers | awk '$3=="Running"{print $1; exit}'); echo $P
oc delete pod $P
oc rollout status deploy/web
sleep 3; oc get pods -l app=web
oc exec deploy/web -- cat /data/visits.log
oc exec deploy/web -- df -h /data
```
```text
NAME                   READY   STATUS    RESTARTS   AGE
web-7b795f9979-pwmmk   1/1     Running   0          2m42s
Mon Dec  7 12:25:07 UTC 2026
web-7b795f9979-pwmmk
pod "web-7b795f9979-pwmmk" deleted
Waiting for deployment "web" rollout to finish: 0 of 1 updated replicas are available...
deployment "web" successfully rolled out
NAME                   READY   STATUS    RESTARTS   AGE
web-7b795f9979-l7pnp   1/1     Running   0          8s
Mon Dec  7 12:25:07 UTC 2026
Filesystem                                                                                                                              Size  Used Avail Use% Mounted on
nfs.example.com:/exports/fullapp-web-data-pvc-156a99f6-17c2-4782-9cca-9c1d3b7a54ee  226G   77G  149G  35% /data
```

**Result:** ✅ data written by `…pwmmk` survived into `…l7pnp`.
**Observations:**
- `df` shows **226G**, not 1Gi – this NFS provisioner creates a folder on a shared export; size is not enforced (block storage enforces it).
- Folder naming `<namespace>-<pvc>-<pv>` lets storage admins trace a volume to its app.
- `0 of 1 updated replicas are available` after deleting the pod = with 1 replica there was a moment with no pod serving → why production uses ≥ 2 replicas + PDB (L6).

---

## L5 – Probes

**Concept:** readiness = "send me traffic?"; liveness = "restart me if hung"; both now get 200 because L2 added a page.

```bash
H=$(oc get route web -o jsonpath='{.spec.host}')
oc set probe deploy/web --readiness --get-url=http://:8080/ --initial-delay-seconds=3 --period-seconds=5
oc set probe deploy/web --liveness  --get-url=http://:8080/ --initial-delay-seconds=10 --period-seconds=10
oc rollout status deploy/web
oc describe deploy web | grep -E "Liveness|Readiness"
oc get pods -l app=web
sleep 5; curl -s -o /dev/null -w '%{http_code}\n' http://$H/
```
```text
deployment.apps/web probes updated
deployment.apps/web probes updated
deployment "web" successfully rolled out
    Liveness:   http-get http://:8080/ delay=10s timeout=1s period=10s #success=1 #failure=3
    Readiness:  http-get http://:8080/ delay=3s timeout=1s period=5s #success=1 #failure=3
NAME                   READY   STATUS        RESTARTS   AGE
web-5b8d6b5c49-wqfgv   1/1     Running       0          9s
web-7b795f9979-l7pnp   1/1     Terminating   0          45s
200
```

**Result:** ✅ probes active, 200. Note `…l7pnp 1/1 Terminating` – a dying pod still shows `1/1` (the L4 trap, visible).

## Part 1 check

```bash
oc get deploy,pods,svc,route,pvc -l app=web
oc get cm,secret,pvc | grep -E "web-|NAME"
oc get deploy web -o yaml | grep -E "image:|configMap|secretKeyRef|claimName|readinessProbe|livenessProbe" | head -20
```
```text
deployment.apps/web   1/1     1            1           9m16s
pod/web-5b8d6b5c49-wqfgv   1/1     Running   0          14s
service/web   ClusterIP   172.30.x.x   <none>        8080/TCP   8m59s
route.route.openshift.io/web   web-fullapp.apps.ocp.example.com   web   8080   None
configmap/web-html                   1      5m25s
configmap/web-settings               2      5m25s
secret/web-db                     Opaque                    2      4m41s
persistentvolumeclaim/web-data   Bound    pvc-156a99f6-…   1Gi   RWO   nfs-storage   3m32s
            configMapKeyRef:
            configMapKeyRef:
            secretKeyRef:
            secretKeyRef:
        image: registry.access.redhat.com/ubi9/httpd-24
        livenessProbe:
        readinessProbe:
      - configMap:
          claimName: web-data
```
**Note:** `-l app=web` doesn't list the ConfigMaps/Secret/PVC – `oc create configmap/secret` and `oc set volume --claim-*` don't add the `app=web` label (fixed in L10).

---

## L6 – Resources, HPA, PDB

**Concept:** requests = what the scheduler reserves (and what HPA % is based on); limits = ceiling; HPA adds pods under load; PDB keeps a minimum during voluntary disruptions (node drains).

```bash
oc set resources deploy/web --requests=cpu=10m,memory=32Mi --limits=memory=128Mi
oc autoscale deploy/web --min=2 --max=3 --cpu-percent=70
oc create poddisruptionbudget web-pdb --selector=app=web --min-available=1
oc rollout status deploy/web
sleep 30; oc get hpa web; oc get pdb web-pdb
oc get pods -l app=web -o wide
oc exec deploy/web -- cat /data/visits.log
```
```text
deployment.apps/web resource requirements updated
horizontalpodautoscaler.autoscaling/web autoscaled
poddisruptionbudget.policy/web-pdb created
deployment "web" successfully rolled out
NAME   REFERENCE        TARGETS              MINPODS   MAXPODS   REPLICAS   AGE
web    Deployment/web   cpu: <unknown>/70%   2         3         2          40s
NAME      MIN AVAILABLE   MAX UNAVAILABLE   ALLOWED DISRUPTIONS   AGE
web-pdb   1               N/A               1                     40s
NAME                   READY   STATUS    RESTARTS   AGE   IP             NODE
web-84bf7ffcbc-689jl   1/1     Running   0          40s   10.0.2.18    worker-1
web-84bf7ffcbc-j888p   1/1     Running   0          25s   10.0.1.132   master-0
Mon Dec  7 12:25:07 UTC 2026
```

**Result:** ✅
- HPA `cpu: <unknown>` in the first 1–2 minutes is normal (metrics not collected yet); it stays `<unknown>` forever **only if requests are missing**.
- `--min=2` scaled the Deployment from 1 to 2: **the HPA now owns the replica count** (`oc scale` would be overridden).
- PDB: 2 healthy − 1 minimum = **1 allowed disruption**.
- Two pods on **different nodes** both mount the same **RWO** PVC – only possible because **NFS doesn't enforce RWO**. On block storage the second pod would hang in `ContainerCreating` with `Multi-Attach error`.
- One pod landed on `master-0` → led to the node check (see "Cluster facts").

---

## L7 – TLS: edge Route with own certificate

**Concept:** edge = TLS ends at the router; `--insecure-policy=Redirect` sends `http://` to `https://`.

### Attempt 1 – ❌ certificate not created
```bash
H=$(oc get route web -o jsonpath='{.spec.host}'); TH="secure-$H"; echo $TH
openssl req -x509 -newkey rsa:2048 -nodes -days 30 -keyout tls.key -out tls.crt \
  -subj "/CN=$TH" -addext "subjectAltName=DNS:$TH"
oc create route edge web-tls --service=web --cert=tls.crt --key=tls.key --hostname=$TH --insecure-policy=Redirect
oc get route web-tls
sleep 5
curl -sk https://$TH/ | head -1
curl -s -o /dev/null -w '%{http_code} -> %{redirect_url}\n' http://$TH/
echo | openssl s_client -connect $TH:443 -servername $TH 2>/dev/null | openssl x509 -noout -subject -enddate
```
```text
secure-web-fullapp.apps.ocp.example.com
…+++++…
40479C22A47F0000:error:06800097:asn1 encoding routines:ASN1_mbstring_ncopy:string too long:crypto/asn1/a_mbstr.c:118:maxsize=64
req: Error adding subject name attribute "/CN=secure-web-fullapp.apps.ocp.example.com"
error: open tls.crt: no such file or directory
Error from server (NotFound): routes.route.openshift.io "web-tls" not found
<html>
503 ->
subject=CN=*.apps.ocp.example.com
notAfter=Jul 28 13:40:56 2028 GMT
```

**Error:** `ASN1_mbstring_ncopy: string too long … maxsize=64`.
**Root cause:** the certificate **Common Name (CN) is limited to 64 characters**; the hostname is **70**. No certificate → no Route → the curls hit a host with no Route: `<html>`/`503` = router's "Application is not available" page, and the certificate served was the **router's default wildcard `*.apps`** – exactly what users see when a custom certificate is missing.
**Fix:** modern clients validate the **Subject Alternative Name (SAN)**, not the CN; SAN has no 64-char limit → short CN, full hostname in SAN.

### Attempt 2 – ✅
```bash
H=$(oc get route web -o jsonpath='{.spec.host}'); TH="secure-$H"; echo ${#TH} chars: $TH
openssl req -x509 -newkey rsa:2048 -nodes -days 30 -keyout tls.key -out tls.crt \
  -subj "/CN=secure-web" -addext "subjectAltName=DNS:$TH" 2>/dev/null
openssl x509 -in tls.crt -noout -subject -ext subjectAltName
oc create route edge web-tls --service=web --cert=tls.crt --key=tls.key --hostname=$TH --insecure-policy=Redirect
oc get route web-tls
sleep 5
curl -sk https://$TH/ | head -1
curl -s -o /dev/null -w '%{http_code} -> %{redirect_url}\n' http://$TH/
echo | openssl s_client -connect $TH:443 -servername $TH 2>/dev/null | openssl x509 -noout -subject -ext subjectAltName -enddate
rm -f tls.key
```
```text
70 chars: secure-web-fullapp.apps.ocp.example.com
subject=CN=secure-web
X509v3 Subject Alternative Name:
    DNS:secure-web-fullapp.apps.ocp.example.com
route.route.openshift.io/web-tls created
NAME      HOST/PORT                                                                PATH   SERVICES   PORT    TERMINATION     WILDCARD
web-tls   secure-web-fullapp.apps.ocp.example.com          web        <all>   edge/Redirect   None
<h1>Hello from fullapp</h1>
302 -> https://secure-web-fullapp.apps.ocp.example.com/
subject=CN=secure-web
X509v3 Subject Alternative Name:
    DNS:secure-web-fullapp.apps.ocp.example.com
notAfter=Jan  6 13:35:39 2027 GMT
```

**Result:** ✅ edge/Redirect, HTTPS serves the page, HTTP → 302, my certificate is served (not the wildcard).
**Notes:** `curl -k` needed because the cert is self-signed (production: company CA / cert-manager). `PORT <all>` because no `--port` was given (pin it when the Service has several ports). Route certificates **don't renew themselves** – this one expires 6 Jan 2027 ([playbook SOP-17](../reference/L2-L3-operations-playbook.md)).

---

## L8 – NetworkPolicy

**Concept:** once any policy selects a pod, all ingress not explicitly allowed is dropped – including the router.

### Step 1 – deny-all, then allow (router namespace + same namespace)
```bash
TH=$(oc get route web-tls -o jsonpath='{.spec.host}')
cat > np-deny-all.yaml <<'EOF'
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: deny-all-ingress
spec:
  podSelector: {}
  policyTypes: [Ingress]
EOF
oc apply -f np-deny-all.yaml
sleep 5; curl -sk -m 10 -o /dev/null -w 'after deny-all: %{http_code}\n' https://$TH/

cat > np-allow.yaml <<'EOF'
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-router-and-same-ns
spec:
  podSelector:
    matchLabels: {app: web}
  policyTypes: [Ingress]
  ingress:
  - from:
    - namespaceSelector:
        matchLabels:
          policy-group.network.openshift.io/ingress: ""
    - podSelector: {}
    ports:
    - port: 8080
EOF
oc apply -f np-allow.yaml
sleep 5; curl -sk -m 10 -o /dev/null -w 'after allow: %{http_code}\n' https://$TH/

oc run nettest -n other-project --image=registry.access.redhat.com/ubi9/ubi-minimal --rm -i --restart=Never -- \
  curl -s -m 5 -o /dev/null -w 'other project: %{http_code}\n' http://web.fullapp.svc:8080/ ; echo "exit=$?"
oc get networkpolicy
```
```text
networkpolicy.networking.k8s.io/deny-all-ingress created
after deny-all: 200
networkpolicy.networking.k8s.io/allow-router-and-same-ns created
after allow: 200
Warning: would violate PodSecurity "restricted:latest": allowPrivilegeEscalation != false (container "nettest" must set securityContext.allowPrivilegeEscalation=false), unrestricted capabilities (…), runAsNonRoot != true (…), seccompProfile (…)
other project: 000
pod "nettest" deleted
pod other-project/nettest terminated (Error)
exit=28
NAME                       POD-SELECTOR   AGE
allow-router-and-same-ns   app=web        19s
deny-all-ingress           <none>         29s
```

**Unexpected:** `after deny-all: 200` – the router got through a deny-all, although policies **are** enforced (other project → `000`, curl exit **28** = timeout = silent drop).
**Side observation:** the PodSecurity line is a **Pod Security Admission warning** (namespace `other-project` warns at `restricted`); the pod still ran because the SCC `restricted-v2` admitted it → warning, not rejection.

### Step 2 – investigate the router
```bash
oc get ingresscontroller default -n openshift-ingress-operator -o jsonpath='{.status.endpointPublishingStrategy.type}{"\n"}'
oc get pods -n openshift-ingress -o wide
oc get pods -n openshift-ingress -o jsonpath='{range .items[*]}{.metadata.name}{" hostNetwork="}{.spec.hostNetwork}{"\n"}{end}'
oc get pods -l app=web -o wide
oc get nodes -o wide | awk '{print $1, $6}'
oc delete networkpolicy allow-router-and-same-ns
sleep 5; TH=$(oc get route web-tls -o jsonpath='{.spec.host}')
for i in $(seq 1 10); do curl -sk -m 6 -o /dev/null -w '%{http_code} ' https://$TH/; done; echo
oc apply -f np-allow.yaml
```
```text
HostNetwork
router-default-7755dcd777-8nhxj   1/1  Running  19  130d  192.0.2.10  master-0
istiod-openshift-gateway-… hostNetwork=
team-x-gateway-class-… hostNetwork=
router-default-7755dcd777-8nhxj hostNetwork=true
web-84bf7ffcbc-689jl   1/1   Running   0   5m9s    10.0.2.18    worker-1
web-84bf7ffcbc-j888p   1/1   Running   0   4m54s   10.0.1.132   master-0
master-0 192.0.2.10
worker-1 192.0.2.11
networkpolicy.networking.k8s.io "allow-router-and-same-ns" deleted
200 200 200 200 200 200 200 200 200 200
networkpolicy.networking.k8s.io/allow-router-and-same-ns created
```
**Finding:** router is **HostNetwork** with master-0's node IP, and one web pod also runs on master-0. Node → **its own local pods** is always allowed by OVN-Kubernetes (kubelet probes need it), so the router reached the local pod under deny-all; HAProxy marked the blocked worker-1 endpoint down and sent everything to the local pod → 10 × 200 (a **false pass**).

### Step 3 – prove it: move the app off the router's node
```bash
TH=$(oc get route web-tls -o jsonpath='{.spec.host}')
oc patch deploy web -p '{"spec":{"template":{"spec":{"nodeSelector":{"kubernetes.io/hostname":"worker-1"}}}}}'
oc rollout status deploy/web; oc get pods -l app=web -o wide
oc delete networkpolicy allow-router-and-same-ns
sleep 5; for i in 1 2 3; do curl -sk -m 8 -o /dev/null -w '%{http_code} ' https://$TH/; done; echo
oc apply -f np-allow.yaml
sleep 5; for i in 1 2 3; do curl -sk -m 8 -o /dev/null -w '%{http_code} ' https://$TH/; done; echo
oc patch deploy web --type json -p '[{"op":"remove","path":"/spec/template/spec/nodeSelector"}]'
oc rollout status deploy/web
```
```text
deployment.apps/web patched
deployment "web" successfully rolled out
web-69575477d5-9tkz6   1/1   Running       0   9s     10.0.2.23    worker-1
web-69575477d5-xchmf   1/1   Running       0   19s    10.0.2.20    worker-1
web-84bf7ffcbc-j888p   1/1   Terminating   0   6m9s   10.0.1.132   master-0
networkpolicy.networking.k8s.io "allow-router-and-same-ns" deleted
503 503 503
networkpolicy.networking.k8s.io/allow-router-and-same-ns created
503 503 503
deployment.apps/web patched
deployment "web" successfully rolled out
```
**Error:** with both pods on worker-1, deny-all → **503** (really blocked) and the usual allow (`policy-group.network.openshift.io/ingress`) → **still 503**.
**Root cause:** a HostNetwork router's traffic comes from the **node's IP**, not from a pod in `openshift-ingress`, so the `ingress` namespace label never matches.

### Step 4 – fix: also allow the host-network policy group
```bash
cat > np-allow.yaml <<'EOF'
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-router-and-same-ns
spec:
  podSelector:
    matchLabels: {app: web}
  policyTypes: [Ingress]
  ingress:
  - from:
    - namespaceSelector:
        matchLabels:
          policy-group.network.openshift.io/ingress: ""
    - namespaceSelector:
        matchLabels:
          policy-group.network.openshift.io/host-network: ""
    - podSelector: {}
    ports:
    - port: 8080
EOF
oc apply -f np-allow.yaml
oc patch deploy web -p '{"spec":{"template":{"spec":{"nodeSelector":{"kubernetes.io/hostname":"worker-1"}}}}}'
oc rollout status deploy/web; oc get pods -l app=web -o wide | grep -v Terminating
sleep 5; for i in 1 2 3; do curl -sk -m 8 -o /dev/null -w '%{http_code} ' https://$TH/; done; echo
oc patch deploy web --type json -p '[{"op":"remove","path":"/spec/template/spec/nodeSelector"}]'
oc rollout status deploy/web
oc run nettest -n other-project --image=registry.access.redhat.com/ubi9/ubi-minimal --rm -i --restart=Never -- \
  curl -s -m 5 -o /dev/null -w 'other project: %{http_code}\n' http://web.fullapp.svc:8080/ 2>/dev/null; echo "exit=$?"
```
```text
networkpolicy.networking.k8s.io/allow-router-and-same-ns configured
deployment.apps/web patched
deployment "web" successfully rolled out
web-69575477d5-59fnx   1/1   Running   0   16s   10.0.2.28   worker-1
web-69575477d5-fntnl   1/1   Running   0   26s   10.0.2.26   worker-1
200 200 200
deployment.apps/web patched
deployment "web" successfully rolled out
other project: 000
pod "nettest" deleted
exit=28
```
**Result:** ✅ router allowed across nodes (200), other projects still blocked (000, exit 28). Two `from` entries = **OR**.

| Test | App pods on | Policy | Route |
|---|---|---|---|
| A | both nodes | deny-all | 200 (false pass) |
| B | worker-1 | deny-all | 503 |
| C | worker-1 | + allow `ingress` group | **503** |
| D | worker-1 | + allow `ingress` + `host-network` | 200 ✅ |
| E | both nodes | final | 200; other project blocked ✅ |

---

## L9 – ServiceAccount and RBAC

**Concept:** the app gets its own identity; people get least privilege; the app gets API access only if it needs it.

```bash
API=$(oc whoami --show-server)
oc create sa web-sa
oc set serviceaccount deploy/web web-sa
oc rollout status deploy/web
oc get pods -l app=web -o jsonpath='{range .items[*]}{.metadata.name}{" sa="}{.spec.serviceAccountName}{" scc="}{.metadata.annotations.openshift\.io/scc}{"\n"}{end}'
oc adm policy add-role-to-group view lab-devs -n fullapp
oc login -u lab-dev1 -p '<dev1-password>' $API --kubeconfig=/tmp/kc-dev1 --insecure-skip-tls-verify >/dev/null
oc get pods -n fullapp --kubeconfig=/tmp/kc-dev1
oc get secrets -n fullapp --kubeconfig=/tmp/kc-dev1 2>&1 | tail -1
oc delete pod -l app=web -n fullapp --kubeconfig=/tmp/kc-dev1 2>&1 | tail -1
APICALL='T=$(cat /var/run/secrets/kubernetes.io/serviceaccount/token); curl -s -o /dev/null -w "%{http_code}\n" --cacert /var/run/secrets/kubernetes.io/serviceaccount/ca.crt -H "Authorization: Bearer $T" https://kubernetes.default.svc/api/v1/namespaces/fullapp/pods'
oc exec deploy/web -- sh -c "$APICALL"
oc policy add-role-to-user view -z web-sa
sleep 5; oc exec deploy/web -- sh -c "$APICALL"
rm -f /tmp/kc-dev1
```
```text
serviceaccount/web-sa created
deployment.apps/web serviceaccount updated
deployment "web" successfully rolled out
web-549cdc87bc-29xqm sa=web-sa scc=restricted-v2
web-549cdc87bc-9tv6x sa=web-sa scc=restricted-v2
web-84bf7ffcbc-nc4xl sa=default scc=restricted-v2
clusterrole.rbac.authorization.k8s.io/view added: "lab-devs"
NAME                   READY   STATUS      RESTARTS   AGE
web-549cdc87bc-29xqm   1/1     Running     0          11s
web-549cdc87bc-9tv6x   1/1     Running     0          21s
web-84bf7ffcbc-nc4xl   0/1     Completed   0          109s
Error from server (Forbidden): secrets is forbidden: User "lab-dev1" cannot list resource "secrets" in API group "" in the namespace "fullapp"
Error from server (Forbidden): pods "web-84bf7ffcbc-nc4xl" is forbidden: User "lab-dev1" cannot delete resource "pods" in API group "" in the namespace "fullapp"
403
clusterrole.rbac.authorization.k8s.io/view added: "web-sa"
200
```

**Result:** ✅
- New pods run as `web-sa` with SCC `restricted-v2` (a dedicated SA still gets the default SCC).
- `…nc4xl sa=default` = old pod still shutting down (the terminating-pod effect again).
- dev1 (`view` via group): list pods ✅, Secrets ❌, delete ❌ – exactly `view`.
- App → API: **403** (valid token, no RBAC) → `view -z web-sa` → **200**.
- RoleBinding changes apply immediately; only **group membership** changes need a fresh token ([AU-01](../drills/authentication/AU-01-deleted-user-came-back.md)). `-z web-sa` = `system:serviceaccount:fullapp:web-sa`.

---

## L10 – Quota, LimitRange and export

**Concept:** quota caps project totals; LimitRange gives defaults/min/max per container; export turns the hand-built app into YAML.

```bash
oc create quota fullapp-quota --hard=requests.cpu=500m,requests.memory=512Mi,limits.memory=1Gi,pods=6,persistentvolumeclaims=2
cat > limits.yaml <<'EOF'
apiVersion: v1
kind: LimitRange
metadata:
  name: fullapp-limits
spec:
  limits:
  - type: Container
    default:        {cpu: 200m, memory: 128Mi}
    defaultRequest: {cpu: 10m,  memory: 32Mi}
    max:            {memory: 512Mi}
EOF
oc apply -f limits.yaml
oc describe quota fullapp-quota
oc create deployment probe-defaults --image=registry.access.redhat.com/ubi9/httpd-24
sleep 15; oc get pod -l app=probe-defaults -o jsonpath='{.items[0].spec.containers[0].resources}{"\n"}'
oc set resources deploy/probe-defaults --requests=memory=600Mi --limits=memory=600Mi
sleep 10; oc get deploy probe-defaults
oc describe rs -l app=probe-defaults | grep -E "FailedCreate|forbidden" | tail -2
oc delete deploy probe-defaults
oc label cm/web-html cm/web-settings secret/web-db pvc/web-data pdb/web-pdb hpa/web sa/web-sa \
  networkpolicy/deny-all-ingress networkpolicy/allow-router-and-same-ns route/web-tls app=web --overwrite
oc get deploy,svc,route,cm,pvc,hpa,pdb,networkpolicy,sa -l app=web -o yaml > fullapp-export.yaml
grep -E "^  kind:" fullapp-export.yaml | sort | uniq -c
grep -c "BEGIN.*PRIVATE KEY" fullapp-export.yaml
```
```text
resourcequota/fullapp-quota created
limitrange/fullapp-limits created
Name:                   fullapp-quota
Resource                Used   Hard
limits.memory           256Mi  1Gi
persistentvolumeclaims  1      2
pods                    2      6
requests.cpu            20m    500m
requests.memory         64Mi   512Mi
deployment.apps/probe-defaults created
{"limits":{"cpu":"200m","memory":"128Mi"},"requests":{"cpu":"10m","memory":"32Mi"}}
deployment.apps/probe-defaults resource requirements updated
NAME             READY   UP-TO-DATE   AVAILABLE   AGE
probe-defaults   1/1     0            1           26s
  Warning  FailedCreate  9s               replicaset-controller  Error creating: pods "probe-defaults-67785744c5-hk7ft" is forbidden: maximum memory usage per Container is 512Mi, but limit is 600Mi
  Warning  FailedCreate  5s (x2 over 8s)  replicaset-controller  (combined from similar events): Error creating: pods "probe-defaults-67785744c5-x6pch" is forbidden: maximum memory usage per Container is 512Mi, but limit is 600Mi
deployment.apps "probe-defaults" deleted
configmap/web-html labeled
configmap/web-settings labeled
secret/web-db labeled
persistentvolumeclaim/web-data labeled
poddisruptionbudget.policy/web-pdb labeled
horizontalpodautoscaler.autoscaling/web labeled
serviceaccount/web-sa labeled
networkpolicy.networking.k8s.io/deny-all-ingress labeled
networkpolicy.networking.k8s.io/allow-router-and-same-ns labeled
route.route.openshift.io/web-tls not labeled
      2   kind: ConfigMap
      1   kind: Deployment
      1   kind: HorizontalPodAutoscaler
      2   kind: NetworkPolicy
      1   kind: PersistentVolumeClaim
      1   kind: PodDisruptionBudget
      2   kind: Route
      1   kind: Service
      1   kind: ServiceAccount
1
```

### Extra test – the quota message
```bash
oc create deployment quota-test --image=registry.access.redhat.com/ubi9/httpd-24
oc set resources deploy/quota-test --requests=memory=500Mi --limits=memory=500Mi
sleep 10; oc describe rs -l app=quota-test | grep FailedCreate | tail -1
oc delete deploy quota-test
chmod 600 fullapp-export.yaml
```
```text
deployment.apps/quota-test created
deployment.apps/quota-test resource requirements updated
  Warning  FailedCreate  4s (x2 over 7s)  replicaset-controller  (combined from similar events): Error creating: pods "quota-test-6bd8f6c-g827l" is forbidden: exceeded quota: fullapp-quota, requested: requests.memory=500Mi, used: requests.memory=96Mi, limited: requests.memory=512Mi
deployment.apps "quota-test" deleted
```

**Results and lessons:**
- Quota counts pods that existed **before** it was created (64Mi = 2 × 32Mi).
- LimitRange defaults filled a pod with no resources (10m/32Mi → 200m/128Mi).
- 600Mi was rejected by the **LimitRange `max`**, not the quota – **LimitRange admission runs before ResourceQuota**; read the exact `FailedCreate` text to know which object to fix.
- `probe-defaults 1/1, UP-TO-DATE 0` = stuck rollout: old pod serves, new ReplicaSet can't create pods (same pattern as [KH-02](../drills/kustomize-helm/KH-02-helm-failed-upgrade-no-rollback.md)) – no outage, but the change never lands.
- `used: 96Mi` = 64Mi (web) + 32Mi (quota-test's first pod, created with LimitRange defaults before `oc set resources`) – **every existing pod counts**, including ones about to be replaced.
- `route/web-tls not labeled` = it already had `app=web` (copied from the Service by `oc create route`) – not an error.
- Export contains **1 private key** (inside the edge Route) → `chmod 600`, never commit Routes/Secrets as exported.

---

## All errors in one table

| # | Layer | Exact error / symptom | Root cause | Fix |
|---|---|---|---|---|
| 1 | L4 | `unable to upgrade connection: container not found ("httpd-24")` → `cat: /data/visits.log: No such file or directory` | `--field-selector=status.phase=Running` matched the **terminating** old pod; the write never ran | `oc exec deploy/web …` or `awk '$3=="Running"'` on STATUS |
| 2 | L7 | `ASN1_mbstring_ncopy:string too long … maxsize=64` → `open tls.crt: no such file` → Route NotFound; curl `503` + router wildcard cert | CN limited to 64 chars; hostname 70 | Short CN + full hostname in `subjectAltName` |
| 3 | L8 | `after deny-all: 200` (expected blocked) | HostNetwork router on master-0 reaches a web pod on the **same node** (node→local pod always allowed) | Test with app pods on a node without the router (`nodeSelector`) |
| 4 | L8 | Pods on worker-1: allow from `policy-group.network.openshift.io/ingress` → still `503 503 503` | HostNetwork router traffic comes from the node IP, not an `openshift-ingress` pod | Also allow `policy-group.network.openshift.io/host-network: ""` |
| – | L1 | `403` | httpd with no `index.html` (expected) | L2 ConfigMap page |
| – | L6 | HPA `cpu: <unknown>/70%` | Metrics not collected yet (first 1–2 min) | Wait; requires CPU requests |
| – | L8 | `Warning: would violate PodSecurity "restricted:latest"` | PSA warn label on the test namespace | Warning only; SCC admitted the pod |
| – | L10 | `maximum memory usage per Container is 512Mi, but limit is 600Mi` | LimitRange `max` (checked before quota) | Request within max |
| – | L10 | `exceeded quota: fullapp-quota … used 96Mi, limited 512Mi` | Project quota | Smaller request or higher quota |

---

## Exam objectives covered (Red Hat EX280)

| Area | Objectives |
|---|---|
| 2 Declarative / config | 2.1 deploy from manifests · 2.2 update deployments · 2.5 secrets · 2.6 config maps |
| 4 Deployments | 4.1 replica sets · 4.2 labels and selectors · 4.3 services · 4.4 external access |
| 5 Permissions | 5.5 group permissions (`view`) |
| 6 Network security | 6.3 routes · **6.5 TLS (edge)** · **6.6 network policies** |
| 7 Self-service | **7.2 project quotas** · 7.3 resource requirements · **7.4 limit ranges** |
| 9 App security | **9.1 service accounts** · 9.4 secrets · **9.5 app access to the Kubernetes API** |


---

## Questions and my answers

1. **Why 403 in L1, not 503?** 403 came from httpd (request reached the pod; empty folder). 503 comes from the router when no ready pod is behind the Service.
2. **Edit the ConfigMap after L2 – does the page change? `APP_COLOR`?** Mounted file updates in the pod within ~1 minute (no restart, unless mounted with `subPath`); env vars are read at container start → `oc rollout restart`.
3. **Where does the L3 password live, who can read it?** Secret `web-db` in etcd, base64 (not encrypted unless etcd encryption is enabled); `edit`/`admin` in the project and cluster admins can read it; `view` cannot (proved in L9).
4. **Without `--claim-class nfs-storage`?** PVC stays `Pending` with `no storage class is set` (no default StorageClass on this cluster).
5. **Why can two pods on two nodes mount one RWO volume?** NFS doesn't enforce access modes; block storage would give `Multi-Attach error`.
6. **Why did the HPA change replicas from 1 to 2?** `--min=2`; the HPA owns `spec.replicas` from then on.
7. **Why did the deny-all "pass"?** HostNetwork router + app pod on the same node; node-local traffic isn't filtered.
8. **Why did the ingress-group allow fail across nodes?** HostNetwork router has no pod identity in `openshift-ingress`; allow `host-network` group too.
9. **Why was 600Mi rejected with a LimitRange message, not quota?** LimitRange admission runs first.

---

## Final state and cleanup

State at the end of the lab:

```text
project fullapp:
  deployment/web (2 replicas via HPA, sa web-sa, probes, resources, ConfigMap/Secret/PVC)
  service/web · route/web (http) · route/web-tls (edge/Redirect, own cert, expires 6 Jan 2027)
  configmap/web-html, web-settings · secret/web-db · pvc/web-data (nfs-storage)
  hpa/web (2–3, 70 % CPU) · pdb/web-pdb (min 1)
  networkpolicy/deny-all-ingress, allow-router-and-same-ns (ingress + host-network + same ns)
  serviceaccount/web-sa (+ view) · rolebinding view → group lab-devs
  resourcequota/fullapp-quota · limitrange/fullapp-limits
terminal: ~/fullapp/{index.html, np-deny-all.yaml, np-allow.yaml, limits.yaml, tls.crt, fullapp-export.yaml (chmod 600, contains private key)}
```

Cleanup:
```bash
oc delete project fullapp
rm -rf ~/fullapp
```

---

## Interview stories from this lab

1. **"Our NetworkPolicy passed testing but broke the app later."** HostNetwork router shared a node with one replica → node-local traffic not filtered → false pass. Moving the app off that node showed even the standard ingress allow failing; allowing the `host-network` policy group fixed it. Now I test policies with the app on a node without a router. ([ND-07](../drills/networking/ND-07-hostnetwork-router-networkpolicy-same-node.md))
2. **"Custom certificate not served."** CN > 64 chars made OpenSSL fail; users would have seen the router's `*.apps` wildcard. Short CN + SAN.
3. **"Persistence test said data was lost."** The test exec'd into a terminating pod; the volume was fine. Always target the Deployment or filter by STATUS.
4. **"Deployment stuck at UP-TO-DATE 0."** LimitRange `max` rejected the new pods; the old pod kept serving. Read `oc describe rs` events – LimitRange vs quota tells you which object to change.
5. **"What does an app need on OpenShift?"** Minimum: project, image, Deployment, Service, Route. Production: ConfigMap/Secret, PVC, probes, requests/limits, HPA/PDB, TLS, NetworkPolicy, dedicated SA + RBAC, quota/LimitRange, delivered declaratively (Kustomize/Helm/GitOps).
