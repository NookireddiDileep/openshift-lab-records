# L3 Specialist (AL-301 to AL-319)

**Goal:** deep, hands-on expertise in the areas enterprises hire OpenShift specialists for: virtualization and VMware exit, multi-cluster fleets, GitOps at scale, storage, security, hosted control planes and AI-ready platforms.
**Exams:** EX316 (Virtualization), EX432 (ACM), plus one of EX370 (ODF) / EX430 (ACS) / OpenShift AI. These exams are based on OpenShift 4.18; ACM's exam uses ACM 2.13.
**Tier:** T3 (HA/compact) or T4 (multi-cluster) unless a lab says otherwise.

Each lab: **Ticket** → **Build** → **Break it** → **RCA focus** → **Architect deliverable** → **Interview question**.

---

## OpenShift Virtualization and VMware exit (EX316)

### AL-301 · VM lifecycle: create, access, template, migrate ⚪
**Tier** T3 (live migration needs shared RWX storage and 2+ workers) · **Exam** EX316 · **Time** ~8 h
- **Ticket:** "Run our first Linux and Windows VMs on OpenShift and give teams self-service."
- **Build:** OpenShift Virtualization operator via OLM; VMs from templates, instance types and preferences; console, VNC and SSH access; cloning and snapshots; live migration; RBAC so different users manage different VMs.
- **Break it:** VM on RWO storage that can't live-migrate; VM stuck in `Scheduling` (not enough CPU/memory); wrong boot source.
- **RCA focus:** `virt-launcher` pods, VMI conditions, migration status.
- **Architect deliverable:** VM platform design (storage classes for VMs, instance types, quotas, who can create what).
- **Interview question:** "A VM won't live-migrate. What are the usual causes?"

### AL-302 · VM networking: bridges, localnet and user-defined networks ⚪
**Tier** T3 · **Exam** EX316: networking for VMs · **Time** ~6 h
- **Ticket:** "VMs must sit on the existing data-centre VLAN with their old IP addresses."
- **Build:** NodeNetworkConfigurationPolicy (NMState) for a Linux bridge; NetworkAttachmentDefinition; VM with a secondary interface on the VLAN; a primary user-defined network for VMs.
- **Break it:** NNCP that breaks the node's primary interface (and how NMState rolls back); VLAN tag mismatch; guest IP not reported (guest agent missing).
- **RCA focus:** NNCP/NNCE status; reading interfaces inside the guest and on the node.
- **Architect deliverable:** VM network design (pod network vs bridge vs localnet vs UDN, per use case).
- **Interview question:** "How does a VM on OpenShift keep its old VLAN IP after migration from VMware?"

### AL-303 · VMware to OpenShift migration with MTV (cold and warm) ⚪
**Tier** T3 + a source VMware environment (a nested lab or a provided one) · **Exam** EX316 (MTV objectives vary by version) · **Time** ~10 h
- **Ticket:** "Move 50 VMs off VMware this quarter with minimal downtime."
- **Build:** Migration Toolkit for Virtualization; providers, network and storage maps; a migration plan; cold migration; warm migration with a cutover window; pre-migration hooks.
- **Break it:** storage map to a class that doesn't support the disk mode; network map missing a VLAN; source credentials expired mid-plan.
- **RCA focus:** MTV plan, migration and pod logs; where a migration is stuck.
- **Architect deliverable:** a VMware exit plan: waves, cutover runbook, rollback, success criteria (feeds AD-06).
- **Interview question:** "Cold vs warm migration. How do you choose per VM?"

### AL-304 · MTV failure drills ⚪
**Tier** T3 · **Time** ~6 h
- **Ticket:** "Three migrated VMs have problems: one Windows VM won't boot, one has no IP, one is slow."
- **Build and break:** Windows guest with the wrong disk bus (virtio drivers missing → boot failure); VMware Tools left in the guest / guest agent missing (IP not reported); migrated VM without the right CPU model or with an unsuitable storage class (slow).
- **RCA focus:** guest-level vs platform-level causes; what to fix before migrating.
- **Architect deliverable:** a pre-migration checklist per guest OS.
- **Interview question:** "A migrated Windows VM boots to a blue screen. What do you check?"

### AL-311 · VM backup and restore ⚪
**Tier** T3 · **Exam** EX316 (OADP appears in some versions) · **Time** ~4 h
- **Ticket:** "We need VM backups at least as good as we had on VMware."
- **Build:** VM snapshots; OADP with the KubeVirt plugin; restore a VM into a new namespace. Read up on incremental VM backup (changed block tracking) in newer releases and check its support status before relying on it.
- **Break it:** backup without quiescing (guest agent missing); restore with a conflicting MAC address.
- **RCA focus:** what a VM backup contains (disks, definition, network config).
- **Architect deliverable:** VM data-protection policy (RPO/RTO per VM tier).
- **Interview question:** "How do you get application-consistent VM backups on OpenShift?"

### AL-312 · Live migration and node maintenance with VMs ⚪
**Tier** T3 · **Time** ~4 h
- **Ticket:** "Node maintenance must never take VMs down."
- **Build:** eviction strategy `LiveMigrate`; drain a node with running VMs; migration limits and bandwidth; dedicated migration network.
- **Break it:** VM with a non-migratable device or RWO disk (drain blocks); too many parallel migrations.
- **RCA focus:** reading migration objects and drain blocks.
- **Architect deliverable:** VM maintenance standard (eviction strategy, migration network, limits).
- **Interview question:** "Node drain is stuck because of a VM. What are your options?"

## Multi-cluster and GitOps (EX432, EX380)

### AL-305 · ACM hub and managed clusters ⚪
**Tier** T4 · **Exam** EX432 · **Time** ~8 h
- **Ticket:** "Manage dev, test and prod clusters from one place."
- **Build:** ACM operator and MultiClusterHub; import an existing cluster; ManagedClusterSets, bindings, Placement; RBAC for fleet access.
- **Break it:** import that never completes (klusterlet can't reach the hub); Placement selecting no clusters.
- **RCA focus:** klusterlet and ManagedCluster conditions.
- **Architect deliverable:** fleet topology (hub sizing, where the hub lives, hub DR).
- **Interview question:** "What happens to managed clusters if the hub goes down?"

### AL-306 · GitOps for Day-2 cluster configuration ⚪
**Tier** T2 → T4 · **Exam** EX380: OpenShift GitOps · **Time** ~10 h
- **Ticket:** "Every cluster setting must come from Git, with no manual drift."
- **Build:** OpenShift GitOps operator; Argo CD instance and RBAC; Applications and ApplicationSets; Helm and Kustomize sources; sync waves and hooks; manage cluster config (OAuth, quotas, project templates from AL-110) and apps from separate repos. Continues the [GitOps lab series](../../gitops/README.md).
- **Break it:** Argo CD without permission for a cluster-scoped resource; a sync loop caused by a field the cluster mutates; someone changes a setting by hand (drift).
- **RCA focus:** sync status, diff, health; `ignoreDifferences`.
- **Architect deliverable:** GitOps repo structure and promotion model (dev → test → prod).
- **Interview question:** "Argo CD shows OutOfSync forever on one resource. Why, and how do you fix it properly?"

### AL-313 · ACM governance: policies, compliance, remediation ⚪
**Tier** T4 · **Exam** EX432 · **Time** ~6 h
- **Ticket:** "Prove to the auditors that every cluster meets our baseline."
- **Build:** configuration policies (inform vs enforce); PolicyGenerator from Git; policy sets; compliance view; certificate and etcd-encryption policies.
- **Break it:** enforce policy that fights a GitOps-managed resource; policy targeting no clusters.
- **RCA focus:** policy status per cluster; ownership conflicts between ACM and Argo CD.
- **Architect deliverable:** governance model: who writes policies, inform vs enforce, exceptions.
- **Interview question:** "Inform vs enforce. When would you never use enforce?"

### AL-314 · Fleet observability ⚪
**Tier** T4 · **Time** ~4 h
- **Ticket:** "One dashboard for the health of every cluster."
- **Build:** ACM observability (Thanos-based) with object storage; fleet dashboards; fleet alert forwarding.
- **Break it:** object storage secret wrong; metrics missing from one spoke.
- **RCA focus:** observability add-on status on each managed cluster.
- **Architect deliverable:** fleet monitoring architecture (what is central, what stays local, retention).
- **Interview question:** "How do you watch 50 clusters without 50 dashboards?"

### AL-315 · Cluster lifecycle from the hub ⚪
**Tier** T4 · **Exam** EX432: create, upgrade, scale, remove clusters · **Time** ~8 h
- **Ticket:** "New edge sites need a cluster in hours, not weeks."
- **Build:** provision a spoke SNO from the hub (Assisted/Agent-based flow); upgrade a spoke from the hub; scale; detach and destroy.
- **Break it:** spoke provisioning stuck on host discovery; upgrade policy hitting a spoke with a Degraded operator.
- **RCA focus:** infrastructure environment and agent status.
- **Architect deliverable:** zero-touch provisioning approach for many small sites.
- **Interview question:** "How would you roll out 100 small clusters to edge sites?"

### AL-317 · Hosted control planes ⚪
**Tier** T4 · **Time** ~8 h
- **Ticket:** "Cut control-plane cost: run many clusters' control planes on one management cluster."
- **Build:** hosted control planes (GA since 4.14 on bare metal and OpenShift Virtualization); a HostedCluster with a NodePool (KubeVirt or agent platform); compare with standalone clusters.
- **Break it:** NodePool nodes can't reach the hosted API; management cluster under resource pressure.
- **RCA focus:** HostedCluster and NodePool conditions; where the control-plane pods run.
- **Architect deliverable:** when to use hosted control planes vs standalone vs SNO.
- **Interview question:** "What are the trade-offs of hosted control planes?"

## Storage

### AL-307 · OpenShift Data Foundation ⚪
**Tier** T3 (3 storage nodes with local disks) · **Exam** EX370 (option) · **Time** ~10 h
- **Ticket:** "Give the cluster block, file and object storage with no external SAN."
- **Build:** ODF with local devices; RBD, CephFS and object (NooBaa/RGW) classes; snapshots and clones; expand capacity; image registry on ODF.
- **Break it:** a storage node down (degraded Ceph); OSD on a failing disk; cluster near full.
- **RCA focus:** `ceph status` via the toolbox; ODF operator conditions; recovery behaviour.
- **Architect deliverable:** storage architecture (internal vs external Ceph, failure domains, capacity planning).
- **Interview question:** "Ceph shows HEALTH_WARN with degraded placement groups. Is data at risk?"

### AL-319 · LVM Storage on single-node OpenShift ⚪
**Tier** T2 · **Time** ~3 h
- **Ticket:** "Edge sites have one node and local disks. Give them persistent storage."
- **Build:** LVM Storage operator; LVMCluster; thin provisioning; snapshots and clones.
- **Break it:** disk already has partitions (not picked up); thin pool overcommitted.
- **RCA focus:** LVMCluster status and node-level LVM checks (Linux LVM skills apply directly).
- **Architect deliverable:** storage choice for edge vs data centre.
- **Interview question:** "Why not use ODF on a single node?"

## Registry

### AL-308 · Quay registry ⚪
**Tier** T3 · **Time** ~6 h
- **Ticket:** "One trusted registry for many clusters, with scanning and mirroring."
- **Build:** Quay operator; organisations and robot accounts; repository mirroring; vulnerability scanning; clusters pulling from Quay.
- **Break it:** Quay storage full; robot account token expired (fleet-wide pull failures).
- **RCA focus:** Quay component health; tracing a fleet-wide `ImagePullBackOff`.
- **Architect deliverable:** registry architecture for a fleet (central vs per-site, HA, geo-replication).
- **Interview question:** "Every cluster suddenly fails to pull images. Where do you look?"

## Security (EX430 option)

### AL-309 · ACS: vulnerability management and compliance ⚪
**Tier** T3/T4 · **Exam** EX430 (option) · **Time** ~6 h
- **Ticket:** "Show which running images have critical CVEs, and our compliance score."
- **Build:** ACS Central and secured clusters; vulnerability management views; compliance scans; reports.
- **Break it:** secured cluster not reporting (sensor can't reach Central); scanner database out of date.
- **RCA focus:** sensor/collector health.
- **Architect deliverable:** vulnerability management process (SLAs per severity, exceptions) mapped to the CVE/RHSA work I already do on RHEL.
- **Interview question:** "A critical CVE is announced. How do you find every affected workload in the fleet in 10 minutes?"

### AL-316 · ACS: admission control, network graph and runtime policies ⚪
**Tier** T3/T4 · **Exam** EX430 (option) · **Time** ~5 h
- **Ticket:** "Block privileged and unscanned images from production, and alert on shells in containers."
- **Build:** deploy-time policies with enforcement; admission controller; network graph and generated NetworkPolicies; runtime policy for shell execution.
- **Break it:** enforcement that blocks a platform component; policy scope too broad.
- **RCA focus:** policy violations and enforcement events.
- **Architect deliverable:** security policy rollout plan (inform first, then enforce, with exceptions).
- **Interview question:** "How do you introduce blocking security policies without breaking teams?"

## Automation

### AL-310 · Install and operations as code ⚪
**Tier** T2/T3 · **Time** ~8 h
- **Ticket:** "Rebuilding a lab cluster takes a day. Make it one command."
- **Build:** Ansible playbooks (`kubernetes.core`) for day-2 tasks; Agent-based install config generated from variables; optional Terraform for the infrastructure; everything in Git.
- **Break it:** non-idempotent task that fails on re-run; secret committed to Git (and how to clean it up).
- **RCA focus:** idempotency; secret handling.
- **Architect deliverable:** automation standards (what is Ansible, what is GitOps, what is Terraform).
- **Interview question:** "Where does Ansible end and Argo CD begin in a platform team?"

## AI-ready platform

### AL-318 · AI-ready OpenShift: node features, GPUs and model serving basics ⚪
**Tier** T2 (CPU-only parts) / GPU node when available · **Time** ~8 h
- **Ticket:** "The data science team wants GPUs and model serving on our platform."
- **Build:** Node Feature Discovery; NVIDIA GPU Operator installation flow (fully on a GPU node when one is available, otherwise a dry run and design); OpenShift AI basics; serve a small model on CPU; read up on recent platform features for AI workloads (LeaderWorkerSet, model weights from OCI image volumes, Dynamic Resource Allocation) and check their support status.
- **Break it (GPU node):** driver container failing on a kernel mismatch; GPU requested but not advertised.
- **RCA focus:** NFD labels, GPU operator ClusterPolicy status.
- **Architect deliverable:** first design for a multi-tenant GPU platform (quotas, sharing, scheduling); feeds AD-08.
- **Interview question:** "How do you share a small number of GPUs fairly across teams?"
