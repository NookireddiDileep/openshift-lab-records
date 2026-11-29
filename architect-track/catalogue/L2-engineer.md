# L2 Engineer (AL-201 to AL-227)

**Goal:** own a cluster's whole lifecycle. Install it, connect it to identity, observe it, back it up, upgrade it, break it and bring it back.
**Exam:** EX380 (based on OpenShift 4.18), plus production skills no exam covers.
**Tier:** T2 (my own single-node cluster) unless a lab says T3 (HA / compact cluster).

Each lab: **Ticket** → **Build** → **Break it** → **RCA focus** → **Architect deliverable** → **Interview question**.

---

## Install and disconnected

### AL-201 · Install methods compared: Assisted, Agent-based, IPI, UPI ⚪
**Tier** T2/T3 · **Time** ~10 h (several installs)
- **Ticket:** "Pick an install method for a new on-prem data centre and justify it."
- **Build:** one SNO with the Assisted Installer; one with the Agent-based Installer (`openshift-install agent create image`); read through IPI and UPI flows (bootstrap, ignition, load balancer, DNS).
- **Break it:** missing wildcard DNS record; wrong `machineNetwork` CIDR; bad pull secret; clock skew on the host.
- **RCA focus:** where installs fail (DNS, ignition, bootstrap), `openshift-install wait-for ... --log-level debug`, bootstrap logs.
- **Architect deliverable:** install method decision matrix (connected vs disconnected, bare metal vs virtual, day-2 scaling).
- **Builds on:** [ARCH-001 UPI reference architecture](../../reference/ARCH-001-upi-15-host-reference-architecture.md)
- **Interview question:** "An install is stuck waiting for bootstrap-complete. What do you check, in what order?"

### AL-202 · Disconnected install with oc-mirror v2 ⚪
**Tier** T2 · **Time** ~10 h
- **Ticket:** "The cluster must run with no internet access."
- **Build:** mirror registry; `ImageSetConfiguration` (`apiVersion: mirror.openshift.io/v2alpha1`) for a release channel, selected operators and extra images; mirror-to-disk then disk-to-mirror (`--v2`); apply the generated resources from `working-dir/cluster-resources` (ImageDigestMirrorSet, ImageTagMirrorSet, CatalogSource/ClusterCatalog); install with the Agent-based Installer using the mirror.
- **Break it:** operator missing from the ImageSetConfiguration (operator install fails); mirror registry certificate not trusted; IDMS not applied after an update.
- **RCA focus:** how image pulls are redirected to the mirror; what changed from oc-mirror v1 (ICSP → IDMS/ITMS, `storageConfig` removed, `--workspace` for mirror-to-mirror). Note: oc-mirror v1 is deprecated in 5.0.
- **Architect deliverable:** content lifecycle design for a disconnected estate (what is mirrored, how often, who approves).
- **Interview question:** "After mirroring, an operator install fails with ImagePullBackOff. Why?"

## Identity and access (EX380)

### AL-212 · LDAP with group sync ⚪
**Tier** T2 · **Exam** EX380 · **Time** ~5 h
- **Ticket:** "Access must follow directory groups, and leavers must lose access automatically."
- **Build:** LDAP identity provider; `oc adm groups sync` with a sync config; whitelist/blacklist; scheduled sync as a CronJob with its own service account; RBAC bound to synced groups.
- **Break it:** sync conflict with a manually created group of the same name; renamed directory group; sync CronJob failing on permissions.
- **RCA focus:** resolving sync conflicts; proving a leaver lost access.
- **Architect deliverable:** joiner/mover/leaver process for platform access.
- **Interview question:** "Someone left the company. How do you prove they can no longer access the cluster?"

### AL-213 · OIDC (Keycloak / Red Hat build of Keycloak) and multiple identity providers ⚪
**Tier** T2 · **Exam** EX380 · **Time** ~5 h
- **Ticket:** "Use SSO with MFA for humans, and keep a break-glass account."
- **Build:** Keycloak realm and client; OpenID identity provider in the OAuth CR; claims mapping; a second identity provider for break-glass; `mappingMethod` choices. Read up on the newer direct external OIDC integration in recent releases, and when it fits.
- **Break it:** wrong redirect URI; untrusted Keycloak certificate; the same user arriving from two identity providers.
- **RCA focus:** OAuth server logs; identity ↔ user mapping across providers.
- **Architect deliverable:** identity architecture: human SSO, automation identities, break-glass, audit.
- **Interview question:** "SSO is down. How do admins still get in, and how is that audited?"

### AL-214 · kubeconfig with tokens and client certificates ⚪
**Tier** T2 · **Exam** EX380 · **Time** ~3 h
- **Ticket:** "A CI system needs long-lived access; an emergency admin needs certificate access that doesn't depend on OAuth."
- **Build:** kubeconfig from a service account token; kubeconfig from a client certificate signed through a CSR; test both; revoke them.
- **Break it:** expired client certificate; token for a deleted service account.
- **RCA focus:** how each credential is validated and how each is revoked.
- **Architect deliverable:** credential policy (lifetimes, storage, rotation, revocation).
- **Interview question:** "How do you revoke a leaked kubeconfig?"

## Control plane, etcd and certificates

### AL-204 · etcd backup and restore to a previous state ⚪
**Tier** T2 (single node) / T3 · **Time** ~5 h
- **Ticket:** "Someone deleted critical cluster objects. Roll the cluster back."
- **Build:** `cluster-backup.sh` on a control-plane node; scheduled backups off the node; restore procedure on a lab cluster.
- **Break it:** restore with a backup from a different z-stream; restore when the API is actually still healthy (the wrong decision).
- **RCA focus:** when restoring etcd is the right call and when it makes things worse (restoring takes the whole cluster back in time).
- **Architect deliverable:** control-plane backup policy (frequency, retention, off-site copy, restore drills).
- **Interview question:** "When would you **not** restore etcd from backup?"

### AL-205 · etcd performance: disk latency, defrag, time drift ⚪
**Tier** T2/T3 · **Time** ~4 h
- **Ticket:** "API is slow and etcd alerts fire every afternoon."
- **Build:** etcd metrics (fsync and backend commit latency, leader changes, DB size); `etcdctl` health and status from the etcd pod; defrag; chrony configuration via MachineConfig.
- **Break it:** slow disk under the control plane (simulate with I/O load); NTP drift between control-plane nodes; DB size growing near quota.
- **RCA focus:** reading etcd alerts and latency metrics; why etcd needs fast disks and synced clocks.
- **Architect deliverable:** control-plane sizing and storage requirements (note: OpenShift 5.0 raises the supported etcd DB size).
- **Interview question:** "etcd leader changes keep happening. Where do you look first?"

### AL-217 · Expired certificates and pending CSRs after a shutdown ⚪
**Tier** T2 · **Time** ~4 h
- **Ticket:** "We powered the cluster back on after a long weekend and nodes are NotReady."
- **Build:** the documented graceful shutdown and restart; `oc get csr`; approve node-bootstrapper and kubelet-serving CSRs; check certificate expiry dates.
- **Break it:** shut a cluster down for several days; (separate, disposable cluster) shut down within the first 24 hours after install, before the first certificate rotation, and observe the failure.
- **RCA focus:** the kubelet certificate chain; why the first 24 hours matter.
- **Architect deliverable:** maintenance-window shutdown/startup runbook, plus certificate expiry monitoring.
- **Interview question:** "After a restart, all nodes are NotReady and `oc get csr` shows dozens Pending. What happened, and what's safe to approve?"

### AL-218 · etcd quorum loss and control-plane node replacement ⚪
**Tier** T3 · **Time** ~8 h
- **Ticket:** "Two of three control-plane nodes died. The API is read-only."
- **Build:** take a backup; stop two control-plane nodes; run `quorum-restore.sh` on the surviving node (available in recent 4.x releases); bring the others back; then replace one control-plane node fully (remove the etcd member, delete the machine/node, add a new one).
- **Break it:** run the restore on the wrong node; leave a stale etcd member behind.
- **RCA focus:** quorum maths (3 members tolerate 1 failure); reading the etcd operator conditions.
- **Architect deliverable:** control-plane DR runbook with decision tree (single member vs quorum loss vs full restore).
- **Builds on:** [etcd quorum explained](../../reference/etcd-quorum.md)
- **Interview question:** "Why three control-plane nodes and not two or four?"

## Nodes and MachineConfig

### AL-206 · MachineConfig and a degraded MachineConfigPool ⚪
**Tier** T2/T3 · **Exam** EX380 (machine configurations) · **Time** ~5 h
- **Ticket:** "A config change rolled out and now the pool shows Degraded."
- **Build:** MachineConfig for SSH keys, chrony, a sysctl, a systemd unit; KubeletConfig; ContainerRuntimeConfig; watch the MCP roll; `maxUnavailable`.
- **Break it:** MachineConfig with a bad Ignition field; manual change on a node that causes config drift; a pool that can't drain a node.
- **RCA focus:** machine-config-daemon logs; `oc describe mcp`; annotations on the node (current vs desired config).
- **Architect deliverable:** node configuration policy (what goes in MachineConfig, change control, testing on a canary pool).
- **Interview question:** "An MCP is Degraded after a change. How do you find which node and why?"

### AL-215 · Cluster partitioning: infra nodes and custom pools ⚪
**Tier** T3 · **Exam** EX380: cluster partitioning, pod scheduling · **Time** ~5 h
- **Ticket:** "Move router, registry and monitoring to dedicated infra nodes, and keep apps off them."
- **Build:** infra node role, custom MachineConfigPool, taints and tolerations; move ingress controllers, image registry and monitoring with node selectors and tolerations; project-level default node selectors and tolerations.
- **Break it:** taint without matching tolerations on the router (ingress goes down); node in two custom pools.
- **RCA focus:** scheduling events for platform components.
- **Architect deliverable:** node pool design (control plane, infra, app, special workloads) and licensing implications of infra nodes.
- **Builds on:** [ARCH-001](../../reference/ARCH-001-upi-15-host-reference-architecture.md) (moving router, registry and monitoring to infra nodes)
- **Interview question:** "Why have infra nodes at all?"

### AL-216 · Pod disruption budgets and drains ⚪
**Tier** T3 · **Exam** EX380: application resiliency with PDBs · **Time** ~3 h
- **Ticket:** "The cluster update has been stuck on one node for hours."
- **Build:** PDBs for a 3-replica app; drain a node; watch eviction respect the PDB.
- **Break it:** PDB with `minAvailable` equal to replicas (drain blocks forever); single-replica app with a PDB.
- **RCA focus:** finding the PDB that blocks a drain; machine-config-daemon drain logs.
- **Architect deliverable:** PDB standards for tenants, and how the platform team detects blocking PDBs before an update.
- **Interview question:** "A node won't drain during an update. How do you find out why without breaking the app?"

### AL-219 · Node NotReady deep-dive ⚪
**Tier** T2/T3 · **Time** ~5 h
- **Ticket:** "One worker keeps going NotReady."
- **Build:** `oc debug node/<node>` + `chroot /host`; `journalctl -u kubelet`, `journalctl -u crio`; `crictl ps`/`crictl logs`; disk and inode usage; `sosreport` from RHCOS.
- **Break it:** fill the node's disk (DiskPressure); stop CRI-O; break DNS resolution on the node; PID exhaustion.
- **RCA focus:** reading node conditions and kubelet logs (my Linux depth applied to RHCOS).
- **Architect deliverable:** node health monitoring and automatic remediation design (links to AL-210).
- **Builds on:** [CRI-O container runtime](../../reference/cri-o-container-runtime.md)
- **Interview question:** "A node is NotReady and you can't `oc debug` it. What now?"

### AL-210 · Node remediation: NHC, SNR, FAR ⚪
**Tier** T3 · **Time** ~4 h
- **Ticket:** "When a node dies at 3 a.m., stateful workloads should move without a human."
- **Build:** Node Health Check operator with Self Node Remediation; Fence Agents Remediation concept (needs BMC); watch workloads move.
- **Break it:** remediation template missing; healthy-node threshold too low so remediation never starts.
- **RCA focus:** why stateful pods don't move on their own when a node is unreachable.
- **Architect deliverable:** node failure handling design for stateful apps and VMs.
- **Interview question:** "A node is powered off. Why are the StatefulSet pods still stuck on it?"

### AL-211 · Descheduler and workload balancing ⚪
**Tier** T3 · **Time** ~3 h
- **Ticket:** "After maintenance, all load is on two nodes."
- **Build:** Kube Descheduler operator with a profile; requests-based balancing; affinity rules.
- **Break it:** descheduler evicting pods that have no PDB (app outage).
- **RCA focus:** what the descheduler may and may not evict.
- **Architect deliverable:** balancing policy for long-running workloads and VMs.
- **Interview question:** "Why doesn't Kubernetes rebalance pods on its own?"

## Networking

### AL-220 · OVN-Kubernetes troubleshooting, egress IP and egress firewall ⚪
**Tier** T2/T3 · **Exam** EX280 (troubleshoot SDN) at production depth · **Time** ~6 h
- **Ticket:** "The firewall team needs a fixed source IP for one project, and some pods can't reach an external service."
- **Build:** ovnkube pods and their logs; `oc debug node` + `ovs-vsctl`/`ovn-nbctl` read-only checks; EgressIP; EgressFirewall; Network Observability operator for flows.
- **Break it:** EgressIP on a node without the label; EgressFirewall denying DNS; MTU mismatch symptoms.
- **RCA focus:** pod → node → external packet path in OVN-Kubernetes (OpenShift SDN was removed in 4.17).
- **Architect deliverable:** egress design for regulated environments.
- **Interview question:** "Large requests time out but small ones work. What do you suspect?"

### AL-221 · Ingress: custom certificates and router sharding ⚪
**Tier** T2 · **Time** ~4 h
- **Ticket:** "Replace the default wildcard certificate, and separate internal and external traffic."
- **Build:** replace the default ingress certificate; add a named API server certificate; second IngressController with a route selector (sharding).
- **Break it:** certificate without the full chain; route matching no shard.
- **RCA focus:** ingress operator conditions; which router serves which route.
- **Architect deliverable:** ingress architecture (shards, certificates, load balancers, DNS).
- **Interview question:** "How do you put internal and internet apps on different routers?"

### AL-222 · Gateway API ⚪
**Tier** T2 · **Time** ~3 h
- **Ticket:** "The app team wants header-based routing and traffic splitting."
- **Build:** GatewayClass, Gateway, HTTPRoute (Gateway API is GA from 4.19); compare with Routes.
- **Break it:** HTTPRoute attached to the wrong Gateway listener; missing ReferenceGrant across namespaces.
- **RCA focus:** reading Gateway and HTTPRoute status conditions.
- **Architect deliverable:** Routes vs Gateway API: when to adopt which.
- **Interview question:** "Why would you move from Routes to Gateway API?"

### AL-223 · User-defined networks for tenant isolation ⚪
**Tier** T2 · **Time** ~4 h
- **Ticket:** "Two tenants must be network-isolated without maintaining dozens of NetworkPolicies."
- **Build:** a namespace with the primary UDN label; UserDefinedNetwork and ClusterUserDefinedNetwork (layer 2 and layer 3); test isolation (user-defined network segmentation is GA from 4.18).
- **Break it:** namespace created without the required label before the UDN; expecting a UDN pod to use the internal image registry (a known limitation).
- **RCA focus:** documented UDN limitations (DNS behaviour, default-network services).
- **Architect deliverable:** tenancy isolation choice: NetworkPolicy vs UDN vs separate clusters.
- **Interview question:** "When is a NetworkPolicy not enough isolation?"

### AL-225 · Cluster-wide proxy and trust bundles ⚪
**Tier** T2 · **Time** ~3 h
- **Ticket:** "All outbound traffic must go through the corporate proxy, which inspects TLS."
- **Build:** Proxy CR with `httpProxy`, `httpsProxy`, `noProxy`; `additionalTrustBundle`; trusted CA injection into pods.
- **Break it:** cluster networks missing from `noProxy`; proxy CA not trusted (operators degrade).
- **RCA focus:** which components use the proxy and which must bypass it.
- **Architect deliverable:** egress and proxy standard for the platform.
- **Interview question:** "After enabling the proxy, several cluster operators went Degraded. Why?"

## Registry

### AL-224 · Image registry operations ⚪
**Tier** T2 · **Time** ~3 h
- **Ticket:** "The internal registry is full and pulls from a new mirror are failing."
- **Build:** registry storage backend; image pruning; `image.config.openshift.io` (allowed, blocked, insecure registries); ImageDigestMirrorSet and ImageTagMirrorSet.
- **Break it:** registry with `emptyDir` storage (images lost on restart); blocked registry that an app still uses.
- **RCA focus:** registry operator conditions; node-level image pull config.
- **Architect deliverable:** registry strategy (internal registry vs Quay vs external, mirroring, retention).
- **Interview question:** "What happens to the internal registry if it uses emptyDir storage?"

## Observability (EX380)

### AL-207 · Monitoring: user workload monitoring, custom alerts and silences ⚪
**Tier** T2 · **Exam** EX380: monitoring and metrics · **Time** ~5 h
- **Ticket:** "App teams want their own alerts, and on-call wants fewer, better pages."
- **Build:** enable user workload monitoring; ServiceMonitor; PrometheusRule; Alertmanager receivers and routes; silences; troubleshoot an app with metrics.
- **Break it:** ServiceMonitor selector that matches nothing; alert rule that never fires (wrong `for`); a noisy alert storm.
- **RCA focus:** targets page, rule evaluation, routing tree.
- **Architect deliverable:** alerting standard (severities, routing, runbook link in every alert).
- **Interview question:** "Your custom alert never fires. What do you check?"

### AL-208 · Logging: Vector, Loki, forwarding and Event Router ⚪
**Tier** T2 · **Exam** EX380: cluster logging · **Time** ~6 h
- **Ticket:** "Keep 7 days of logs in the cluster and forward audit logs to the security SIEM."
- **Build:** Loki operator + LokiStack; Cluster Logging with Vector; ClusterLogForwarder to an external receiver; Event Router for Kubernetes events; query application, infrastructure and audit logs.
- **Break it:** LokiStack storage secret wrong; forwarder output unreachable; collector without permission to read audit logs.
- **RCA focus:** collector and LokiStack status; diagnosing missing logs.
- **Architect deliverable:** logging architecture (retention, tenancy, audit to SIEM, cost).
- **Interview question:** "Application logs stopped appearing in Loki. Walk me through it."

## Backup and restore (EX380)

### AL-209 · OADP: application backup, snapshots, schedules, restore ⚪
**Tier** T2 · **Exam** EX380: OADP · **Time** ~6 h
- **Ticket:** "Restore yesterday's state of one application, including its data, into a new project."
- **Build:** object storage (MinIO for the lab); OADP operator and DataProtectionApplication; Backup with volume snapshots or file-system backup; Schedule; Restore with namespace mapping; export/import an app and its images.
- **Break it:** wrong bucket credentials; backup that skipped PVC data; restore into a namespace that already has the objects.
- **RCA focus:** Backup/Restore status and logs; what is and isn't in a backup.
- **Architect deliverable:** application backup policy (RPO/RTO per tier, restore drills, who can restore).
- **Interview question:** "etcd backup vs OADP backup. Which do you use for what?"

## Updates and lifecycle

### AL-203 · Minor update with readiness checks and a rollback position ⚪
**Tier** T2/T3 · **Time** ~5 h
- **Ticket:** "Update production with a clear go/no-go and a fallback plan."
- **Build:** pre-checks (cluster operators, MCPs, PDBs, deprecated APIs, operator compatibility, etcd backup); update; watch ClusterVersion, operators and pools; post-checks.
- **Break it:** update started with a Degraded operator; a blocking PDB (AL-216).
- **RCA focus:** reading update progress; why OpenShift updates go forward, not backward, and what "rollback position" really means.
- **Architect deliverable:** update runbook for a change board (ITIL change format).
- **Interview question:** "Can you roll back an OpenShift update? What do you do instead?"

### AL-226 · EUS-to-EUS update across several minor versions ⚪
**Tier** T2/T3 · **Time** ~8 h
- **Ticket:** "We are on 4.18. Get us to 4.22 with the fewest worker reboots."
- **Build:** plan 4.18 → 4.20 → 4.22 using even-numbered EUS releases; pause the worker MachineConfigPool so workers reboot once; admin-acks for API removals; conditional update risks.
- **Break it:** forget to unpause the worker pool; an admin-ack not given (update blocked).
- **RCA focus:** reading upgradeable conditions and admin-ack gates.
- **Architect deliverable:** multi-year lifecycle plan for a cluster fleet.
- **Interview question:** "Why pause the worker pool during an EUS-to-EUS update?"

### AL-227 · OpenShift 5.0 readiness assessment ⚪
**Tier** T2 (read-only analysis on a 4.22 cluster; an update test where possible) · **Time** ~6 h
- **Ticket:** "Management wants to know what it takes to move to OpenShift 5."
- **Build:** inventory what is deprecated or changed in 5.0: DeploymentConfig, runC, `oc-mirror` v1, the Node Observability Operator (removed); RHEL CoreOS 9 vs 10 (5.0 uses RHCOS 10 for new installs, updated clusters keep RHCOS 9 for now); the move from EUS to the Extended Life Cycle model. Scan workloads for DeploymentConfigs and runC dependencies; check operator support for 5.0.
- **Break it:** a workload still using DeploymentConfig; a mirror process still on oc-mirror v1.
- **RCA focus:** turning release notes into a concrete remediation list.
- **Architect deliverable:** a 5.0 readiness report with risks, remediation tasks, owners and timeline.
- **Interview question:** "What would you check before updating a production estate to OpenShift 5?"
