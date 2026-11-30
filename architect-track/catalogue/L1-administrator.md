# L1 Administrator (AL-101 to AL-119)

**Goal:** do every EX280 task without notes, explain every failure in 2 minutes, and know why each feature exists.
**Version:** OpenShift 4.18 (exam version). Re-run key labs on the newest version when I can.
**Tier:** T1 unless a lab says otherwise. Labs marked **T2** change cluster-wide settings and must run on my own cluster.

Each lab: **Ticket** (how a user would report it) → **Build** → **Break it** (failures I inject) → **RCA focus** → **Architect deliverable** → **Interview question**.

---

### [AL-101](../labs/AL-101-app-delivery-three-ways/README.md) · Same app three ways: YAML, Kustomize, Helm ⚪
**Tier** T1 · **Exam** EX280: declarative resource management, deploy applications · **Time** ~4 h
- **Ticket:** "We need the same app in dev and prod with different replicas and image tags, and a way to roll back."
- **Build:** write a Deployment + Service + Route from scratch; turn it into a Kustomize base with dev/prod overlays; package it as a Helm chart with a values file; `oc diff`, `oc apply -k`, `helm upgrade`, `helm rollback`.
- **Break it:** (1) wrong `resources` path in `kustomization.yaml`; (2) Helm upgrade with a bad value that fails the release; (3) label/selector mismatch so the Service has no endpoints.
- **RCA focus:** reading Kustomize and Helm errors; why a selector mismatch fails silently.
- **Architect deliverable:** a one-page decision note: raw YAML vs Kustomize vs Helm vs templates, and which one a platform team should standardise on.
- **Interview question:** "Your Helm upgrade half-applied. How do you recover, and how do you stop it happening again?"

### AL-102 · HTPasswd identity provider ⚪
**Tier** T2 (changes the cluster OAuth config) · **Exam** EX280: authentication · **Time** ~3 h
- **Ticket:** "New joiners can't log in to the console."
- **Build:** htpasswd file → secret in `openshift-config` → OAuth CR; add, change and remove users; check `oc get identity,user`.
- **Break it:** (1) OAuth CR points to the wrong secret name; (2) user deleted but `identity` left behind, so the user can't be re-created cleanly; (3) malformed htpasswd file.
- **RCA focus:** where to look (authentication cluster operator, `oauth-openshift` pods, events); how the user ↔ identity mapping works.
- **Architect deliverable:** why HTPasswd is not for production, and what replaces it (see AL-212, AL-213).
- **Interview question:** "A user exists but gets 'could not find user' at login. Walk me through it."

### AL-103 · LDAP / IdM identity provider (first look) ⚪
**Tier** T2 · **Exam** EX280 background, EX380 depth (AL-212) · **Time** ~2 h
- **Ticket:** "Use our corporate directory instead of local users."
- **Build:** a small test LDAP or IdM server; LDAP identity provider with a CA bundle; log in as a directory user.
- **Break it:** wrong bind DN; untrusted LDAP certificate; wrong search filter.
- **RCA focus:** reading OAuth server logs for LDAP bind and TLS errors.
- **Architect deliverable:** identity design note: one IdP or several, and how break-glass admin access works.
- **Interview question:** "LDAP login works for some users but not others. What do you check?"

### AL-104 · RBAC for three teams ⚪
**Tier** T1 (project roles); T2 for cluster roles · **Exam** EX280: authorization · **Time** ~3 h
- **Ticket:** "Give the app team admin in their projects, developers edit, and auditors read-only everywhere."
- **Build:** groups, RoleBindings, a ClusterRoleBinding for `view`, a custom Role; `oc auth can-i --as`; remove self-provisioning (understand the impact first).
- **Break it:** binding to the wrong subject kind (User vs Group); a Role in the wrong namespace; `forbidden` errors from a service account.
- **RCA focus:** reading `forbidden` messages; `oc adm policy who-can`.
- **Architect deliverable:** an RBAC model for 20 teams (roles, groups from IdP, who owns what).
- **Interview question:** "A developer can see secrets they shouldn't. How do you find out why?"

### AL-105 · TLS routes: edge, passthrough, re-encrypt ⚪
**Tier** T1 · **Exam** EX280: secure traffic with TLS · **Time** ~3 h
- **Ticket:** "The app must be HTTPS end to end, with our own certificate."
- **Build:** own CA and certificate with `openssl`; edge, passthrough and re-encrypt routes; check with `curl -v`.
- **Break it:** certificate with the wrong hostname (SAN); passthrough route to an app that doesn't serve TLS; expired certificate.
- **RCA focus:** what the router does in each mode; reading `curl -v` and router logs.
- **Architect deliverable:** where TLS should terminate for internet, internal and regulated apps.
- **Interview question:** "Edge vs passthrough vs re-encrypt: when do you pick each?"

### AL-106 · Service CA and the route 503 debug path ⚪
**Tier** T1 · **Exam** EX280: TLS, services · **Time** ~2 h
- **Ticket:** "The route returns 503 Application is not available."
- **Build:** service serving certificates (`service.beta.openshift.io/serving-cert-secret-name`), CA bundle injection; re-encrypt route using the service CA.
- **Break it:** wrong `targetPort`; pods not ready (readiness probe failing); Service selector wrong.
- **RCA focus:** the 503 path: route → service → endpoints → pod readiness.
- **Architect deliverable:** certificate lifecycle at scale: who rotates what, and how expiry is monitored.
- **Builds on:** [ND-02](../../drills/networking/ND-02-service-selector-typo-503.md) · [ND-03](../../drills/networking/ND-03-wrong-targetport-connection-refused.md) · [ND-04](../../drills/networking/ND-04-failing-readiness-probe-rollout.md)
- **Interview question:** "Route gives 503. Give me your first five commands."

### AL-107 · NetworkPolicy: default deny and allow rules ⚪
**Tier** T1 · **Exam** EX280: application network policies · **Time** ~3 h
- **Ticket:** "Security says every project must be isolated by default."
- **Build:** deny-all; allow same namespace; allow from the ingress router (policy-group label); allow from a labelled namespace; allow monitoring.
- **Break it:** deny-all that also blocks the router; a policy with a typo in the namespace label; forgotten DNS egress when egress is restricted.
- **RCA focus:** testing both directions with `oc rsh` + `curl`; policies are additive.
- **Architect deliverable:** default policy set for new projects (feeds AL-110), and when to use user-defined networks instead (AL-223).
- **Builds on:** [ND-05](../../drills/networking/ND-05-deny-all-networkpolicy-timeout.md)
- **Interview question:** "After you added a NetworkPolicy, the route returns 503. Why?"

### AL-108 · Non-HTTP traffic: LoadBalancer, NodePort, MetalLB ⚪
**Tier** T1 for NodePort; T2 for MetalLB · **Exam** EX280: expose non-HTTP/SNI applications, load balancer services · **Time** ~3 h
- **Ticket:** "We need to reach a database in the cluster from outside, on its own port."
- **Build:** NodePort; LoadBalancer Service; MetalLB with an IP pool (T2); compare with a passthrough route for TLS traffic.
- **Break it:** LoadBalancer Service stuck in `Pending` (no load balancer provider); IP pool exhausted.
- **RCA focus:** what provides `EXTERNAL-IP` on bare metal.
- **Architect deliverable:** ingress design for non-HTTP traffic in an on-prem data centre.
- **Interview question:** "A LoadBalancer Service has been Pending for an hour. What's missing?"

### AL-109 · "Pod running but unreachable" ⚪
**Tier** T1 · **Exam** EX280: troubleshoot networking · **Time** ~3 h
- **Ticket:** "The pod is Running but nothing can reach it."
- **Build:** a 3-tier app (frontend → API → database) with services and a route.
- **Break it (timed, 10 min each):** selector mismatch; wrong container port; NetworkPolicy blocking; app listening on 127.0.0.1 only; wrong route host.
- **RCA focus:** an outside-in checklist that works every time.
- **Architect deliverable:** a debug flowchart an L1 support team can follow.
- **Builds on:** [RCA-003](../../rca/RCA-003-route-unreachable-three-faults.md) · [network drills ND-00 to ND-06](../../drills/networking/README.md) · [network path decoder](../../reference/network-path-decoder.md)
- **Interview question:** "Pod is Running, curl from another pod times out. Walk me through it."

### AL-110 · Multi-tenant onboarding: quotas, limits, project template ⚪
**Tier** T1 for quotas; T2 for the project template · **Exam** EX280: developer self-service · **Time** ~4 h
- **Ticket:** "Onboard 20 teams without one team starving the cluster."
- **Build:** ResourceQuota, LimitRange, ClusterResourceQuota; a custom project template that adds quota, LimitRange and a default NetworkPolicy.
- **Break it:** pod rejected by quota (no requests set); LimitRange default bigger than quota; template not applied because the project config was not updated.
- **RCA focus:** reading admission errors and events.
- **Architect deliverable:** onboarding model: sizes (S/M/L), who approves, how it's automated (later with GitOps, AL-306).
- **Interview question:** "A team says pods won't start since you added quotas. Why, and how do you fix it properly?"

### AL-111 · Operators with OLM ⚪
**Tier** T2 · **Exam** EX280: install, uninstall, delete an operator · **Time** ~3 h
- **Ticket:** "Install an operator, but no automatic upgrades in production."
- **Build:** CatalogSource, PackageManifest, OperatorGroup, Subscription with `installPlanApproval: Manual`, InstallPlan approval, CSV; clean uninstall.
- **Break it:** wrong channel name; OperatorGroup that doesn't match the install mode; uninstall that leaves CRDs and operands behind.
- **RCA focus:** reading Subscription, InstallPlan and CSV conditions.
- **Architect deliverable:** operator lifecycle policy (approval, channels, testing), and a note on OLM v1 (GA in 4.18).
- **Interview question:** "An operator upgrade is stuck at InstallPlan. What's going on?"

### AL-112 · SCC and service accounts ⚪
**Tier** T1 (use an existing SCC grant if allowed); T2 to grant SCCs · **Exam** EX280: SCC, run privileged applications · **Time** ~3 h
- **Ticket:** "Our vendor image needs to run as root."
- **Build:** see `restricted-v2` reject the pod; find which SCC a pod got (`openshift.io/scc` annotation); give a dedicated service account `anyuid`; `oc adm policy scc-subject-review`.
- **Break it:** SCC granted to the wrong service account; deployment not using the service account.
- **RCA focus:** how SCC admission picks an SCC.
- **Architect deliverable:** policy for privileged workloads (exceptions process, audit), and safer alternatives to `anyuid`.
- **Builds on:** [OCP-004](../../stories/DO180/OCP-004-third-party-image-etherpad.md) · [RCA-004](../../rca/RCA-004-image-tag-and-root-only-httpd.md)
- **Interview question:** "Why not just give the default service account `anyuid`?"

### AL-113 · Least-privilege automation: service account, API access, CronJob ⚪
**Tier** T1 · **Exam** EX280: application access to Kubernetes APIs, jobs, cron jobs · **Time** ~3 h
- **Ticket:** "A nightly job must list pods in its project, and nothing more."
- **Build:** service account + Role + RoleBinding; a pod that calls the API with its token; a CronJob using it; secrets and a pull secret for a private registry.
- **Break it:** `forbidden` because the RoleBinding is in another namespace; `ImagePullBackOff` from a missing pull secret; CronJob that never runs (wrong schedule or suspended).
- **RCA focus:** API errors and token mounting; pull secret linking.
- **Architect deliverable:** automation identity design: per-job service accounts, short-lived tokens, secret management (Vault / External Secrets concept).
- **Interview question:** "How does a pod authenticate to the API server?"

### AL-114 · Storage: PVC Pending and StatefulSet volumes ⚪
**Tier** T1 · **Exam** EX280: storage (via DO180/DO280 tasks) · **Time** ~3 h
- **Ticket:** "My database pod is stuck because its volume never binds."
- **Build:** StorageClasses, access modes, dynamic provisioning; a StatefulSet with `volumeClaimTemplates`; expand a PVC.
- **Break it:** RWX request on a RWO-only class; no default StorageClass; `WaitForFirstConsumer` confusion.
- **RCA focus:** PVC events, provisioner logs, binding modes.
- **Architect deliverable:** storage class catalogue for tenants (what each class is for).
- **Builds on:** [OCP-019](../../stories/DO180/OCP-019-static-pv-pvc-nfs.md) · [OCP-020](../../stories/DO180/OCP-020-dynamic-storage-etherpad.md) · [OCP-022](../../stories/DO180/OCP-022-statefulset-3-replicas.md) · [RCA-002](../../rca/RCA-002-mysql-data-loss-no-persistent-storage.md)
- **Interview question:** "PVC is Pending. What are the three most likely causes?"

### AL-115 · Scheduling for HA: anti-affinity, taints, HPA, probes, rollouts ⚪
**Tier** T1 (taints on nodes need T2) · **Exam** EX280: manage deployments; EX380 depth (AL-215) · **Time** ~4 h
- **Ticket:** "All three replicas landed on the same node, and it died."
- **Build:** pod anti-affinity; topology spread; HPA; liveness, readiness and startup probes; rolling vs recreate; `oc rollout undo`.
- **Break it:** required anti-affinity with more replicas than nodes (pods Pending); readiness probe on the wrong port (no traffic); liveness probe that kills a slow-starting app.
- **RCA focus:** scheduler events; probe failure events.
- **Architect deliverable:** HA standards for tier-1 apps (replicas, spread, PDB, probes).
- **Builds on:** [OCP-023](../../stories/DO180/OCP-023-hpa-cpu-autoscaling.md) · [RB-S56](../../runbooks/RB-S56-liveness-probe-kills-slow-starting-app.md) · [RB-S57](../../runbooks/RB-S57-liveness-probe-checks-dependency.md)
- **Interview question:** "Liveness vs readiness vs startup probe. When does getting this wrong take production down?"

### AL-116 · OOMKilled and memory pressure ⚪
**Tier** T1 · **Exam** EX280: troubleshoot pods and events · **Time** ~2 h
- **Ticket:** "Pods restart every few hours with no error in the app log."
- **Build:** an app that slowly uses memory; requests vs limits; `oc adm top`; previous container logs.
- **Break it:** limit below real usage (OOMKilled, exit code 137); node memory pressure evicting pods.
- **RCA focus:** OOMKilled vs eviction; QoS classes.
- **Architect deliverable:** right-sizing approach (requests from real usage, limits policy).
- **Builds on:** [RB-S18](../../runbooks/RB-S18-oomkilled-memory-limit-too-low.md) · [pod failure states decoder](../../reference/pod-failure-states-decoder.md)
- **Interview question:** "Exit code 137. What does it tell you, and what do you check next?"

### AL-117 · Cluster update readiness ⚪
**Tier** T2 for a real update; T1 read-only inspection · **Exam** EX280: OpenShift updates (DO280) · **Time** ~3 h
- **Ticket:** "Plan the next minor update with zero surprises."
- **Build:** ClusterVersion, channels, recommended vs conditional updates, `oc adm upgrade`; find deprecated APIs with `APIRequestCount`; check operator compatibility.
- **Break it (T2):** a PodDisruptionBudget that blocks node drain during the update (links to AL-216).
- **RCA focus:** reading ClusterVersion and cluster operator conditions during an update.
- **Architect deliverable:** an update runbook: pre-checks, change window, communication, go/no-go, rollback position.
- **Interview question:** "An update has been stuck at 'Working towards 4.x' for two hours. Where do you look?"

### AL-118 · Cluster health and alert triage ⚪
**Tier** T1 (read-only) · **Exam** EX280: assess cluster health, monitor events and alerts · **Time** ~2 h
- **Ticket:** "The console shows red alerts. Is the cluster healthy?"
- **Build:** `oc get co`, `oc get nodes`, `oc adm top`, alerts in the console, `oc adm inspect`, `oc adm must-gather` (what it collects, where to look inside).
- **Break it:** read and classify 10 real alerts: act now, plan, or ignore.
- **RCA focus:** a 5-minute health check routine.
- **Architect deliverable:** a daily health-check runbook for an operations team.
- **Interview question:** "You join a team on day one. How do you judge whether their cluster is healthy?"

### AL-119 · Images: tags, digests and image streams ⚪
**Tier** T1 · **Exam** EX280: locate and examine images, tags and digests · **Time** ~2 h
- **Ticket:** "Prod and dev show the same tag but behave differently."
- **Build:** `skopeo inspect`, `oc image info`, tag vs digest; image streams and import; pin a Deployment to a digest.
- **Break it:** a moved tag that changes what runs after a restart; image stream pointing to an old import.
- **RCA focus:** why tags are not versions.
- **Architect deliverable:** image policy: digests in production, trusted registries, mirroring (links to AL-202, AL-224).
- **Builds on:** [OCP-009](../../stories/DO180/OCP-009-copy-images-to-registry.md) · [RCA-004](../../rca/RCA-004-image-tag-and-root-only-httpd.md)
- **Interview question:** "Why pin production to digests and not tags?"
