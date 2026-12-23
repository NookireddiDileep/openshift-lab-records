# OpenShift Lab Records

Hands-on OpenShift / Kubernetes work, written up the way it's done in production:
**Jira-style stories** (planned work) and **RCAs** (incidents / break-fix), each with
commands, evidence, and lessons learned.

> Lab environment: multi-node OpenShift 4.x lab cluster.
> All hostnames, IPs, URLs, usernames and tokens are **sanitised**.
> These are my own write-ups – not Red Hat course material.

> 🧭 **Where this fits:** layers **4–5** (OpenShift → platform engineering) of my [platform skill stack, from Linux internals to AI infrastructure](https://github.com/NookireddiDileep/NookireddiDileep#the-roadmap-behind-every-repo). Container and Kubernetes internals (layers 1–3) are in [kubernetes-labs](https://github.com/NookireddiDileep/kubernetes-labs).

## 🧭 New to OpenShift? Read in this order

| Step | Read | Why first |
|---|---|---|
| **1. Know your goal** | [OpenShift career ladder: L1 to Architect](reference/openshift-career-ladder.md) | See the levels (L1 → L4 → architect), what each role does and which skills it needs, so you know where you are and what you are aiming for |
| **2. Understand the platform** | [OpenShift architecture](reference/openshift-architecture.md) | How OpenShift is built end to end: control plane, operators, nodes, networking, storage, security, upgrades. Everything else in this repo builds on it |
| | [OpenShift quick reference](reference/openshift-quick-reference.md) | 176 terms A to Z, one line each with the `oc` command to see it. Keep it open while you read, for any unfamiliar word |
| | [Container internals, hands-on](https://github.com/NookireddiDileep/kubernetes-labs/tree/main/06-container-internals) (kubernetes-labs) | What every pod is underneath: namespaces, cgroups and OOM, overlayfs, veth/bridge networking, the runtime chain and the security locks SCCs are built on. Six labs built by hand |
| | [oc command bank](reference/oc-command-bank.md) | The everyday `oc` commands in 17 groups (login and projects, pods, images, builds, rollouts, networking, ConfigMaps and Secrets, storage, probes, security, nodes, troubleshooting), each with its purpose and when to use it |
| **3. Learn the core** | [CE-003 – OpenShift objects from scratch](core-engineering/CE-003-openshift-objects-from-scratch.md) | What an object is, in plain words; the four parts; life cycle; object families and scopes; how objects connect; exploring offline with `oc explain`. Start here if you're new |
| | [CE-004 – OpenShift controllers from scratch](core-engineering/CE-004-openshift-controllers-from-scratch.md) | The programs that make objects come true: the control loop in plain words, one command traced step by step, ownership, fighting controllers, operators, a hands-on lab and an architect view |
| | [CE-005 – OVN-Kubernetes from scratch](core-engineering/CE-005-ovn-kubernetes-from-scratch.md) | How every packet moves in OpenShift: pod IPs, Geneve tunnels between nodes, Services without kube-proxy, NetworkPolicies as OVN rules, egress, and a hands-on lab on a real cluster |
| | [CE-006 – JSONPath and querying objects](core-engineering/CE-006-jsonpath-and-querying-objects.md) | Pull exactly the value you need from any object: the full grammar, escaping dotted keys, what JSONPath can't do, jq and go-template, JSON Pointer, and 18 recipes tested on a real cluster |
| | [CE-007 – Security Context Constraints from scratch](core-engineering/CE-007-security-context-constraints-from-scratch.md) | Who a pod runs as and which locks it keeps: where the "random" UID and SELinux labels come from, how admission chooses an SCC, the `anyuid` trap and how to pin, and Pod Security Admission, tested on a real cluster |
| | [CE-008 – Operators from scratch](core-engineering/CE-008-operators-from-scratch.md) | How the cluster learns new kinds of objects and runs software for you: CRDs, the reconcile loop, platform vs OLM operators, install and upgrade traced step by step, with the NVIDIA GPU Operator as a real example |
| | [CE-009 – Cluster access and break-glass recovery](core-engineering/CE-009-cluster-access-and-break-glass-recovery.md) | How every request proves who it is, and the emergency ladder for when login breaks: break-glass users, certificate kubeconfigs, the recovery kubeconfig on every master, the node shell with no API, and backups |
| | [CE-010 – Helm charts and OpenShift templates](core-engineering/CE-010-helm-from-scratch.md) | What a chart, values and a release really are, where Helm keeps its memory (release Secrets), how Helm 4's server-side apply changes upgrades, hooks, OCI charts, how to get out of a stuck release, everyday and exam commands, subcharts, signing, plugins (helm-diff), the Bitnami supply-chain lesson, and how OpenShift templates compare (parameters, `oc process`, `oc diff`, the project request template) |
| | [CE-001 – What Kubernetes and OpenShift actually solve](core-engineering/CE-001-what-kubernetes-and-openshift-solve.md) | Control loops; 11 real operational problems with mechanism and limits; plain-words layer for beginners; troubleshooting checklist |
| | [CE-002 – A day in the life of an OpenShift platform engineer](core-engineering/CE-002-day-in-the-life-openshift-platform-engineer.md) | Ownership, daily/monthly/quarterly work, health-check commands, 7 production incidents, safe changes, what makes it senior |
| | [L2/L3 operations playbook](reference/L2-L3-operations-playbook.md) | 25 step-by-step procedures by ticket type (app down, CrashLoopBackOff, PVC Pending, rollback, access, certificates, node NotReady, degraded operator, etcd, upgrades), each marked read-only / own-project / cluster-wide, with a 4-week practice plan |
| **4. Then practise by topic** | [Revise by category](#revise-by-category) | Each topic's stories, hands-on drills, RCAs and reference notes in one place |
| **5. Go to architect level** | [🏗️ Architect Track](architect-track/README.md) | 65 hands-on labs (L1 Administrator → L2 Engineer → L3 Specialist), 11 architect design documents and 5 capstones, each with injected failures, an RCA and an architect view |

Once steps 1 to 3 are clear, the rest of the repo reads as practice and evidence for them.

## ⭐ Highlights (5-minute tour)

| Read this | Why it's worth your time |
|---|---|
| [RCA-003 – App unreachable via Route, three faults](rca/RCA-003-route-unreachable-three-faults.md) | Layered troubleshooting: Route host → Service name → selector/labels, found one at a time |
| [RCA-004 – Wrong tag, then CrashLoopBackOff](rca/RCA-004-image-tag-and-root-only-httpd.md) | Why root-only images break under OpenShift's random-UID `restricted-v2` SCC |
| [OCP-017](stories/DO180/OCP-017-blue-green-deployment.md) / [OCP-018](stories/DO180/OCP-018-traffic-split-canary.md) – Blue-green & canary | Zero-error cutover, instant rollback and 80/20 weighted Routes |
| [OCP-023 – HPA under load](stories/DO180/OCP-023-hpa-cpu-autoscaling.md) | Autoscaling proven with a load test, scale-up and scale-down |
| [IR-02 – The rollback that undid itself](drills/images-and-registries/IR-02-image-trigger-rollback-undone.md) | Release through Quay + image trigger; why `oc rollout undo` got overridden and the professional rollback by digest |
| [DO180 interview guide](reference/DO180-interview-guide.md) | 55 questions and 6 troubleshooting walkthroughs, each answered with evidence from these labs |

## Revise by category

Everything on one topic in one row: assigned stories, my own break-and-fix drills, incidents and runbooks, and reference notes. The **Course** column maps each topic to the Red Hat course where it is taught. Stories grouped by topic: [stories/README.md](stories/README.md).

| Category | Stories | Drills | RCAs / runbooks | Reference | Course |
|---|---|---|---|---|---|
| **Workloads and self-healing** | [001](stories/DO180/OCP-001-bare-pod-no-self-heal.md) · [002](stories/DO180/OCP-002-deployment-self-heal.md) · [003](stories/DO180/OCP-003-scale-deployment.md) · [014](stories/DO180/OCP-014-daemonset-deployment.md) | — | — | [Pod failure states decoder](reference/pod-failure-states-decoder.md) | DO180 ch3–4 |
| **Reliability: probes, limits, autoscaling** | [003](stories/DO180/OCP-003-scale-deployment.md) · [023](stories/DO180/OCP-023-hpa-cpu-autoscaling.md) | [ND-04](drills/networking/ND-04-failing-readiness-probe-rollout.md) | [RB-S18](runbooks/RB-S18-oomkilled-memory-limit-too-low.md) · [RB-S56](runbooks/RB-S56-liveness-probe-kills-slow-starting-app.md) · [RB-S57](runbooks/RB-S57-liveness-probe-checks-dependency.md) | [Pod failure states decoder](reference/pod-failure-states-decoder.md) | DO180 ch6 |
| **Networking, Routes and traffic** | [008](stories/DO180/OCP-008-imagestream-trigger-and-route.md) · [015](stories/DO180/OCP-015-fix-app-unreachable-via-route.md) · [016](stories/DO180/OCP-016-ingress-default-controller.md) · [017](stories/DO180/OCP-017-blue-green-deployment.md) · [018](stories/DO180/OCP-018-traffic-split-canary.md) | [ND-01 to ND-06](drills/networking/README.md) | [RCA-003](rca/RCA-003-route-unreachable-three-faults.md) | [Network path decoder](reference/network-path-decoder.md) | DO180 ch4 · DO280 (NetworkPolicy, TLS) |
| **Configuration: ConfigMaps and Secrets** | [021](stories/DO180/OCP-021-message-survives-restarts.md) | — | [RB-S42](runbooks/RB-S42-createcontainerconfigerror-missing-configmap-key.md) · [RB-S43](runbooks/RB-S43-configmap-updated-app-still-old-value.md) · [RB-S44](runbooks/RB-S44-secret-password-newline-or-double-base64.md) | — | DO180 ch5 |
| **Storage and data** | [011](stories/DO180/OCP-011-mysql-database-from-docker-image.md) · [012](stories/DO180/OCP-012-mysql-from-openshift-template.md) · [013](stories/DO180/OCP-013-copy-data-pod-to-local.md) · [019](stories/DO180/OCP-019-static-pv-pvc-nfs.md) · [020](stories/DO180/OCP-020-dynamic-storage-etherpad.md) · [022](stories/DO180/OCP-022-statefulset-3-replicas.md) | next | [RCA-002](rca/RCA-002-mysql-data-loss-no-persistent-storage.md) | — | DO180 ch5 · DO280 |
| **Images, builds and registries** | [004](stories/DO180/OCP-004-third-party-image-etherpad.md) · [005](stories/DO180/OCP-005-container-os-vs-node-kernel.md) · [007](stories/DO180/OCP-007-own-image-openshift-build.md) · [008](stories/DO180/OCP-008-imagestream-trigger-and-route.md) · [009](stories/DO180/OCP-009-copy-images-to-registry.md) · [010](stories/DO180/OCP-010-podman-build-push-internal-registry.md) | [IR-01, IR-02](drills/images-and-registries/README.md) | [RCA-001](rca/RCA-001-rootless-podman-subuid.md) · [RCA-004](rca/RCA-004-image-tag-and-root-only-httpd.md) | [Images and OCI](https://github.com/NookireddiDileep/kubernetes-labs/blob/main/reference/R13-container-images-and-oci.md) (kubernetes-labs) · [Container runtimes](reference/container-runtimes-overview.md) · [CRI-O](reference/cri-o-container-runtime.md) | DO180 ch3, ch7 |
| **Releases and rollouts** | [008](stories/DO180/OCP-008-imagestream-trigger-and-route.md) · [017](stories/DO180/OCP-017-blue-green-deployment.md) · [018](stories/DO180/OCP-018-traffic-split-canary.md) | [ND-04](drills/networking/ND-04-failing-readiness-probe-rollout.md) · [IR-02](drills/images-and-registries/IR-02-image-trigger-rollback-undone.md) | — | — | DO180 ch7 |
| **Security: logins, RBAC, SCCs and the random UID** | [004](stories/DO180/OCP-004-third-party-image-etherpad.md) · [006](stories/DO180/OCP-006-exec-without-login.md) · [021](stories/DO180/OCP-021-message-survives-restarts.md) | [AU-01](drills/authentication/AU-01-deleted-user-came-back.md) · [KH-03](drills/kustomize-helm/KH-03-helm-public-chart-restricted-scc.md) | [RCA-004](rca/RCA-004-image-tag-and-root-only-httpd.md) | [Access path decoder](reference/access-path-decoder.md) | DO180 ch3 · DO280 ch3, ch8 |
| **Platform and architecture** | — | — | — | [OpenShift architecture](reference/openshift-architecture.md) · [OpenShift vs Kubernetes](reference/openshift-vs-kubernetes-architecture.md) · [etcd quorum](reference/etcd-quorum.md) · [ARCH-001](reference/ARCH-001-upi-15-host-reference-architecture.md) · [CE-001](core-engineering/CE-001-what-kubernetes-and-openshift-solve.md) · [CE-002](core-engineering/CE-002-day-in-the-life-openshift-platform-engineer.md) · [CE-003](core-engineering/CE-003-openshift-objects-from-scratch.md) | DO280 · DO380 |
| **GitOps** | — | [GitOps labs](gitops/README.md) | — | — | DO380 |

## Index

### Stories (planned work), by course

Each course has its own folder under [`stories/`](stories/) (scripts in the matching [`scripts/`](scripts/README.md) folder); IDs keep counting across courses. The same stories grouped by **topic**: [stories/README.md](stories/README.md).

| Course | Stories | Folder | Status |
|---|---|---|---|
| **DO180** – application operations | OCP-001 to OCP-023 | [`stories/DO180/`](stories/DO180/) | ✅ 23 done |
| **DO280** – cluster administration | OCP-024 onwards | `stories/DO280/` | ⏳ starting |

#### DO180 – OCP-001 to OCP-023

| ID | Title | Area | Status |
|---|---|---|---|
| [OCP-001](stories/DO180/OCP-001-bare-pod-no-self-heal.md) | Deploy app-01 as a bare Pod (no self-healing) | Workloads · Security | Done |
| [OCP-002](stories/DO180/OCP-002-deployment-self-heal.md) | Deploy app-02 as a Deployment (self-healing) | Workloads · Deployments | Done |
| [OCP-003](stories/DO180/OCP-003-scale-deployment.md) | Scale app-02 from 1 to 2 (declarative) + drift demo | Scaling · GitOps practices | Done |
| [OCP-004](stories/DO180/OCP-004-third-party-image-etherpad.md) | Deploy a third-party image (Etherpad) under restricted-v2 | Image assessment · Security | Done |
| [OCP-005](stories/DO180/OCP-005-container-os-vs-node-kernel.md) | Log in to app-03, check OS – container userland vs node kernel | Troubleshooting · Fundamentals | Done |
| [OCP-006](stories/DO180/OCP-006-exec-without-login.md) | Get /etc/passwd without logging in – CRI-O and the random UID | Troubleshooting · Runtime | Done |
| [OCP-007](stories/DO180/OCP-007-own-image-openshift-build.md) | Build my own image in OpenShift and deploy it (app-04) | Builds · ImageStreams | Done |
| [OCP-008](stories/DO180/OCP-008-imagestream-trigger-and-route.md) | Rebuild → automatic redeploy (ImageStream trigger) + Route | Builds · Rollouts · Routes | Done |
| [OCP-009](stories/DO180/OCP-009-copy-images-to-registry.md) | Copy images into my registry (mirror, skopeo, import-image) | Registries · Mirroring | Done |
| [OCP-010](stories/DO180/OCP-010-podman-build-push-internal-registry.md) | podman build → push to internal registry → deploy (new-app vs create deployment) | Image build · Registry | Done |
| [OCP-011](stories/DO180/OCP-011-mysql-database-from-docker-image.md) | MySQL from a Docker image – Secret, SQL proof, durability test | Stateful apps · Secrets | Done |
| [OCP-012](stories/DO180/OCP-012-mysql-from-openshift-template.md) | MySQL from an OpenShift Template – PVC, probes, data survives | Templates · Storage | Done |
| [OCP-013](stories/DO180/OCP-013-copy-data-pod-to-local.md) | Copy data Pod → local: oc cp, oc rsync, DB backup + restore drill | Data movement · Backup | Done |
| [OCP-014](stories/DO180/OCP-014-daemonset-deployment.md) | Application deployment using a DaemonSet – one Pod per node | DaemonSets · Scheduling | Done |
| [OCP-015](stories/DO180/OCP-015-fix-app-unreachable-via-route.md) | Fix app unreachable over its Route URL (shared cluster) → RCA-003 | Routes · Troubleshooting | Done |
| [OCP-016](stories/DO180/OCP-016-ingress-default-controller.md) | Create and access an app through Ingress (default ingress controller) | Networking · Ingress | Done |
| [OCP-017](stories/DO180/OCP-017-blue-green-deployment.md) | Blue-Green deployment – Route switch, zero errors, instant rollback | Release strategies · Routes | Done |
| [OCP-018](stories/DO180/OCP-018-traffic-split-canary.md) | Split traffic v1 80% / v2 20% – weighted Route (canary) | Release strategies · Routes | Done |
| [OCP-019](stories/DO180/OCP-019-static-pv-pvc-nfs.md) | Static 1Gi NFS PV + PVC bound to a Pod | Storage · Static provisioning | Done |
| [OCP-020](stories/DO180/OCP-020-dynamic-storage-etherpad.md) | Allocate 1Gi dynamic storage to an app – Etherpad data now survives restarts | Storage · Dynamic provisioning | Done |
| [OCP-021](stories/DO180/OCP-021-message-survives-restarts.md) | Required message survives Pod deletes/restarts – ConfigMap (+ RCA-004) | ConfigMaps · SCC | Done |
| [OCP-022](stories/DO180/OCP-022-statefulset-3-replicas.md) | StatefulSet, 3 replicas, 1Gi RWO PVC each (default StorageClass) | StatefulSets · Storage | Done |
| [OCP-023](stories/DO180/OCP-023-hpa-cpu-autoscaling.md) | HPA min 2 / max 5 at 60% CPU – load test, scale up and down | Autoscaling · HPA | Done |

### RCAs (incidents / break-fix)
| ID | Title | Severity | Root cause | Found in | Course |
|---|---|---|---|---|---|
| [RCA-001](rca/RCA-001-rootless-podman-subuid.md) | Rootless `podman pull` fails – no subuid/subgid ranges | Sev4 | Single UID/GID user-namespace mapping can't unpack files owned by other IDs | [OCP-010](stories/DO180/OCP-010-podman-build-push-internal-registry.md) | DO180 ch3 |
| [RCA-002](rca/RCA-002-mysql-data-loss-no-persistent-storage.md) | MySQL data lost after Pod replacement | Sev2 (simulated) | Data dir on the container's ephemeral overlay layer – no volume mounted | [OCP-011](stories/DO180/OCP-011-mysql-database-from-docker-image.md) | DO180 ch5 |
| [RCA-003](rca/RCA-003-route-unreachable-three-faults.md) | App unreachable via Route – three config faults | Sev2 | Route host typo + Route→wrong Service name + Service selector ≠ Pod labels | [OCP-015](stories/DO180/OCP-015-fix-app-unreachable-via-route.md) | DO180 ch4 |
| [RCA-004](rca/RCA-004-image-tag-and-root-only-httpd.md) | Wrong image tag, then CrashLoopBackOff | Sev3 | Case-sensitive tag `V2.0.0` vs `v2.0.0`; root-only httpd under random-UID restricted-v2 | [OCP-021](stories/DO180/OCP-021-message-survives-restarts.md) | DO180 ch3 |

### Break-fix runbooks (ready to run)
Seven runbooks from the scenario bank, each with `break.sh` / `fix.sh` / `verify.sh`: [OOMKilled under load](runbooks/RB-S18-oomkilled-memory-limit-too-low.md) · [Route 503 from a wrong `targetPort`](runbooks/RB-S28-route-503-service-targetport-mismatch.md) · [`CreateContainerConfigError`](runbooks/RB-S42-createcontainerconfigerror-missing-configmap-key.md) · [ConfigMap changed, app still old](runbooks/RB-S43-configmap-updated-app-still-old-value.md) · [Secret with a hidden newline / double base64](runbooks/RB-S44-secret-password-newline-or-double-base64.md) · [liveness probe kills a slow starter](runbooks/RB-S56-liveness-probe-kills-slow-starting-app.md) · [liveness probe checks a dependency](runbooks/RB-S57-liveness-probe-checks-dependency.md). Each is a **plan** until I run it on my lab; then it graduates to an RCA. Status: [runbooks/](runbooks/README.md).

### Scenario banks (practice backlog)
| Bank | Scenarios |
|---|---|
| [DO180 – real-world problem statements](scenarios/DO180-RCA-scenario-bank.md) | 77 break-fix scenarios across Ch 1–7, each to become an RCA |
| [DO280 – real-world problem statements](scenarios/DO280-RCA-scenario-bank.md) | 80 admin scenarios (P01–P80) across Ch 1–9: Kustomize, Helm, OAuth/RBAC, TLS and NetworkPolicy, LoadBalancer, quotas and project templates, operators, SCC/ServiceAccounts/CronJobs, updates |

### 🏗️ Architect Track (administrator → architect)
My long-term path to OpenShift architect: every lab is built, broken, fixed and explained on a real cluster, with an RCA and an architect view. See [architect-track/](architect-track/README.md).

| Level | Labs | Focus |
|---|---|---|
| [L1 Administrator](architect-track/catalogue/L1-administrator.md) | AL-101 to AL-119 | EX280 skills at production depth |
| [L2 Engineer](architect-track/catalogue/L2-engineer.md) | AL-201 to AL-227 | Installs, disconnected, identity, etcd, certificates, nodes, networking, logging, monitoring, OADP, upgrades, OpenShift 5 readiness |
| [L3 Specialist](architect-track/catalogue/L3-specialist.md) | AL-301 to AL-319 | Virtualization and VMware exit, ACM fleet, GitOps at scale, ODF, ACS, hosted control planes, AI-ready platform |
| [L4 Architect](architect-track/catalogue/L4-architect.md) | AD-01 to AD-11 | Design documents: HLD, LLD, decision records |
| [Capstones](architect-track/catalogue/capstones.md) | CAP-1 to CAP-5 | End-to-end builds and a game day |

Lab environments (shared cluster → single node → HA → multi-cluster): [LAB-ENVIRONMENTS.md](architect-track/LAB-ENVIRONMENTS.md).

### GitOps labs (OpenShift GitOps / Argo CD)
Step-by-step labs from first install to multi-cluster delivery: Argo CD, Kustomize, Helm, GitHub Actions, ApplicationSets, ACM/ACS. See [gitops/](gitops/README.md).

### Build labs (complete apps, every command and error kept)
| Lab | What |
|---|---|
| [Full app, 10 layers](labs/full-app-10-layers.md) | One application built layer by layer – Deployment/Service/Route, ConfigMap, Secret, PVC, probes, HPA/PDB, edge TLS, NetworkPolicy, ServiceAccount/RBAC, quota/LimitRange, YAML export – with real outputs and the four problems hit on the way. Index: [labs/](labs/README.md) |

### Drills (break-and-fix, with RCA)
| ID | Drill | What |
|---|---|---|
| [ND-00–07](drills/networking/README.md) | Seven network drills on one app | Scale to zero, selector typo, wrong targetPort, failing readiness probe, deny-all NetworkPolicy, hostname typo, deny-all that passed by accident (HostNetwork router): each with problem statement, minute-level timeline, real outputs and RCA |
| [IR-01–02](drills/images-and-registries/README.md) | Image and registry drills with Quay.io | Build in OpenShift and push to Quay with a robot Secret; release by moving a tag; the rollback an image trigger undid, fixed by re-tagging the ImageStream to a digest |
| [KH-01–03](drills/kustomize-helm/README.md) | Kustomize and Helm drills | One base, dev/prod overlays and the Route that `namePrefix` broke (503); a Helm upgrade that failed but didn't roll back; a public chart crash-looping under the restricted-v2 SCC, fixed through values instead of `anyuid` |
| [AU-01](drills/authentication/README.md) | Authentication drills | HTPasswd provider appended next to LDAP (backup, server dry run, JSON patch); real user Forbidden despite the group (old token); deleted user re-created because the OAuth pod hadn't reloaded |

### Core engineering (first-principles articles)
Series index and what's coming: [core-engineering/README.md](core-engineering/README.md).

| ID | Article | What |
|---|---|---|
| [CE-001](core-engineering/CE-001-what-kubernetes-and-openshift-solve.md) | What Kubernetes and OpenShift actually solve | Control loops; 11 real operational problems with mechanism and limits; plain-words layer for beginners; troubleshooting checklist |
| [CE-002](core-engineering/CE-002-day-in-the-life-openshift-platform-engineer.md) | A day in the life of an OpenShift platform engineer | Ownership, daily/monthly/quarterly work, health-check commands, 7 production incidents, safe changes, what makes it senior |
| [CE-003](core-engineering/CE-003-openshift-objects-from-scratch.md) | OpenShift objects from scratch | What an object is (plain-words analogy); four parts; life cycle; six families and two scopes; what OpenShift adds; how objects connect; offline exploration; beginner mistakes; self-check |
| [CE-004](core-engineering/CE-004-openshift-controllers-from-scratch.md) | OpenShift controllers from scratch | Thermostat analogy and RHEL bridge; level-triggered loops; one command traced step by step; inside a controller; generation and conditions; ownership and garbage collection; fighting controllers; leader election and operators; 9-experiment lab; troubleshooting; architect view; interview questions |
| [CE-005](core-engineering/CE-005-ovn-kubernetes-from-scratch.md) | OVN-Kubernetes from scratch | City-roads analogy and Lab 04 bridge; parts and interconnect mode; address plan and MTU; logical map; five packet walks; NetworkPolicy as ACLs; egress; Multus and UDNs; 7-step lab; troubleshooting; architect view; interview questions |
| [CE-006](core-engineering/CE-006-jsonpath-and-querying-objects.md) | JSONPath and querying objects | RHEL bridge; complete grammar; escaping dotted keys; limits proven in the lab (no regex, no `&&`); four tools and four path languages; 18 recipes; 11-step lab; break and fix; architect view; interview questions |
| [CE-007](core-engineering/CE-007-security-context-constraints-from-scratch.md) | Security Context Constraints from scratch | RHEL and sVirt bridge; `restricted-v2` field by field; project annotations; the selection algorithm; `anyuid` trap and `required-scc`; SCC + PSA; RBAC grants; 10-step lab; break and fix; architect view; interview questions |
| [CE-008](core-engineering/CE-008-operators-from-scratch.md) | Operators from scratch | DBA analogy and RHEL bridge; CVO vs OLM; the four parts of an operator; reconcile loop; NVIDIA GPU Operator example; OLM install and upgrades; 12-step lab; break and fix; architect view; interview questions |
| [CE-009](core-engineering/CE-009-cluster-access-and-break-glass-recovery.md) | Cluster access and break-glass recovery | RHEL bridge; three kinds of proof; OAuth login flow; node kubeconfigs and `system:masters`; six-rung emergency ladder; break-glass design; read-only lab; symptom → rung; architect view; interview questions |
| [CE-010](core-engineering/CE-010-helm-from-scratch.md) | Helm charts and OpenShift templates | RPM/dnf bridge; chart anatomy; values precedence and the upgrade trap; install step by step; release Secrets decoded; three-way merge vs server-side apply; ownership and adoption; hooks; OCI charts and OpenShift Helm; control flow and checksum pattern; command reference; subcharts, repositories, signing, plugins, Bitnami lesson; OpenShift templates and the project request template; 23-step lab; break and fix; architect view; interview questions |

### Reference
| Doc | What |
|---|---|
| [OpenShift quick reference](reference/openshift-quick-reference.md) | 176 terms A to Z, one line each: meaning, the `oc` command to see it, and its area |
| [OpenShift architecture](reference/openshift-architecture.md) | End-to-end OpenShift 4 from scratch: control plane, operators, nodes; workloads, builds, networking, storage, security, MachineConfig, upgrades, install, backup; troubleshooting workflow, glossary, 50+ interview Q&As |
| [etcd quorum explained](reference/etcd-quorum.md) | Quorum from scratch: Raft leader/writes, quorum table, losing 1 vs 2 members, split brain, OpenShift guard rails, recovery paths, 10 interview Q&As |
| [oc command bank](reference/oc-command-bank.md) | ~170 `oc` commands grouped by task – purpose and when to use each |
| [L2/L3 operations playbook](reference/L2-L3-operations-playbook.md) | 25 ticket-type procedures: commands in order, how to read output, fix, verify, escalate; ticket-update template; practice plan |
| [OpenShift vs Kubernetes architecture](reference/openshift-vs-kubernetes-architecture.md) · [PDF](reference/pdf/OpenShift-vs-Kubernetes-Architecture.pdf) | Layer-by-layer comparison, kubectl vs oc, 10 interview Q&As, labs |
| [OpenShift admin learning path](reference/openshift-admin-learning-path.md) | DO180 vs DO280 vs DO380: what each covers, exams, order, specialisations |
| [OpenShift career ladder: L1 to Architect](reference/openshift-career-ladder.md) | Roles, responsibilities and skills at L1, L2, L3, L4 and architect level; cloud/multi-cloud track; OpenShift 5 and where it is heading; full course path; Kubernetes certs; interviews, timeline, career tips |
| [CRI-O container runtime](reference/cri-o-container-runtime.md) | CRI-O full form, where it sits, `crictl` commands, ContainerRuntimeConfig, common issues |
| [Container images and OCI, from scratch](https://github.com/NookireddiDileep/kubernetes-labs/blob/main/reference/R13-container-images-and-oci.md) (kubernetes-labs) | What an image really is (index, manifest, config, layers, digests, whiteouts), OCI specs, registry API, pull flow, pull failures, hand-built image lab. The upstream base for this repo's image and registry work |
| [Container runtimes overview](reference/container-runtimes-overview.md) | All runtime types by layer: engines, containerd/CRI-O, runc/crun, gVisor/Kata, GPU, Wasm, HPC; RuntimeClass |
| [DO180 interview guide](reference/DO180-interview-guide.md) | 55 questions + 6 troubleshooting walkthroughs on running apps (platform basics, pods and images, Services/Routes, config and storage, probes and resources, updates and rollbacks), each with a model answer and **lab evidence from my own runs**; trap questions, rapid-fire facts, a 2-week practice plan |
| [Pod failure states decoder](reference/pod-failure-states-decoder.md) | Every pod failure state from plain language to kernel/controller mechanism: Pending, ImagePullBackOff, CrashLoopBackOff, OOMKilled, Evicted, stuck Terminating…; 5-step method, exit codes, 15 L4 interview drills |
| [Network path decoder](reference/network-path-decoder.md) | "The app is unreachable": the request's journey from browser to pod, inside-vs-outside split, hop-by-hop method, symptom → layer (DNS, 503, 502, 504, refused, timeout, TLS), NetworkPolicy and egress traps, 12 L4 interview drills |
| [Access path decoder](reference/access-path-decoder.md) | "Forbidden" or "pod rejected": the security checkpoints from login to container (OAuth/IdP, groups and tokens, RBAC, ServiceAccounts, SCC admission, Pod Security Admission, UID/group 0), symptom → checkpoint, privileged apps the right way, 12 L4 interview drills |
| [ARCH-001 – UPI reference architecture (15 hosts)](reference/ARCH-001-upi-15-host-reference-architecture.md) | Node roles (master/infra/storage/worker), bastion, HAProxy, bootstrap, DNS, install flow, moving router/registry/monitoring to infra nodes |

## Structure
```
stories/     Jira-style tasks: requirement → plan → implementation → validation (one folder per course: DO180/ now, DO280/ next)
rca/         Incident write-ups: problem → impact → timeline → root cause → fix → prevention
runbooks/    Ready-to-run break-fix plans (break.sh / fix.sh / verify.sh); each graduates to an RCA once run
reference/   Architecture notes, decoders, command banks, quick reference, interview guide
scenarios/   Problem-statement banks per course (RCA backlog)
scripts/     Reusable scripts/manifests, mirroring the docs: DO180/ (stories), runbooks/, rca/ – index in scripts/README.md
templates/   Blank templates used for every record (story, RCA, runbook, architect lab)
gitops/      GitOps labs: Argo CD manifests and step-by-step guides
core-engineering/  First-principles articles: problem → mechanism → limits → proof (living) – index in core-engineering/README.md
labs/              Complete build labs with every command, output and error (full-app-10-layers)
drills/            My own break-and-fix drills by category (networking/: ND-00 to ND-07 · images-and-registries/: IR-01, IR-02)
architect-track/   Administrator → architect: lab catalogue (AL-xxx), design docs (AD-xx), capstones, lab records
```
Templates: [story](templates/STORY-TEMPLATE.md) · [RCA](templates/RCA-TEMPLATE.md) · [runbook](templates/RUNBOOK-TEMPLATE.md) · [architect lab](templates/ARCHITECT-LAB-TEMPLATE.md)


## Skills covered
**Hands-on so far (DO180 level):** pods, images and SCCs · Deployments, Jobs, DaemonSets, StatefulSets · Services, Routes, Ingress, NetworkPolicy basics · ConfigMaps, Secrets, PVCs · probes, requests/limits, HPA · rolling updates, rollbacks, image streams and triggers · builds and external registries (Quay) · layered troubleshooting with RCAs

**Next (DO280 level):** authentication and RBAC · TLS routes and network security · quotas and self-service · operators · application security (SCCs, service accounts) · cluster updates

## Related repositories

Part of one hands-on platform-engineering portfolio. Start at my [GitHub profile](https://github.com/NookireddiDileep) for the overview.

| Repo | What's there |
|---|---|
| [kubernetes-labs](https://github.com/NookireddiDileep/kubernetes-labs) | Upstream Kubernetes on a K3s cluster I built myself: 13 labs, 9 break-and-fix scenarios, timed incident drills |
| [infra-automation-lab](https://github.com/NookireddiDileep/infra-automation-lab) | Real ops scenarios solved in Bash, Ansible, Python and Go against the same golden tests |
| [project-arohan-ai](https://github.com/NookireddiDileep/project-arohan-ai) | AI infrastructure track: Linux internals, OpenShift vs Kubernetes, GPU scheduling, inference reliability, Prometheus SLOs |
