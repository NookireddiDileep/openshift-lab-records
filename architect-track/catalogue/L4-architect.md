# L4 Architect (AD-01 to AD-11)

**Goal:** be hired for design decisions, not only for fixing things.
An architect is judged on whether the design fits the requirements, whether the trade-offs are explained, and whether it can be run safely for years.

Every design document has the same shape:

1. **Context and requirements** (business, technical, regulatory, constraints)
2. **High-level design (HLD):** diagram and main components
3. **Low-level design (LLD):** sizing, networks, storage, identity, configuration
4. **Decision records:** each important choice with options, decision and reason
5. **Operations:** day-2 runbooks, monitoring, backup, update and DR
6. **Risks and open questions**
7. **Proof:** links to the AL-xxx labs where I built and broke each part

Scenario for all designs (fictional): **a regulated bank** running 2 data centres, about 30 application teams, moving off VMware, with an audit every year.

---

### AD-01 · Reference architecture: on-prem OpenShift for a regulated enterprise ⚪
- **Covers:** cluster sizing (control plane, infra, app nodes), HA across failure domains, network design (ingress shards, egress, proxy), storage tiers, identity, registry, disconnected content flow.
- **Key decisions:** one big cluster vs several; bare metal vs virtual; ODF vs external storage; connected vs disconnected.
- **Proof labs:** AL-201, AL-202, AL-215, AL-221, AL-225, AL-307.

### AD-02 · Multi-tenancy and onboarding model ⚪
- **Covers:** project-per-team model, quotas (S/M/L), default network policies or user-defined networks, RBAC from directory groups, self-service via GitOps, offboarding.
- **Key decisions:** soft tenancy (namespaces) vs hard tenancy (separate clusters or hosted control planes).
- **Proof labs:** AL-104, AL-107, AL-110, AL-212, AL-223, AL-306.

### AD-03 · Security architecture and governance ⚪
- **Covers:** identity and break-glass, SCC/privileged workload policy, image trust and scanning, admission control, secrets management, audit logging to SIEM, compliance reporting, centralised TLS profiles and post-quantum readiness in recent releases.
- **Key decisions:** where policies are enforced (ACS, ACM, admission), exception process.
- **Proof labs:** AL-112, AL-213, AL-214, AL-208, AL-309, AL-313, AL-316.

### AD-04 · Backup, restore and disaster recovery ⚪
- **Covers:** etcd backups, OADP per application tier, VM backups, DR site strategy (active/passive, active/active, rebuild-from-Git), RPO/RTO per tier, restore drills.
- **Key decisions:** restore the cluster vs rebuild it from Git and restore only data.
- **Proof labs:** AL-204, AL-209, AL-217, AL-218, AL-311.

### AD-05 · Update and lifecycle strategy ⚪
- **Covers:** update cadence, EUS-to-EUS paths in 4.x, the Extended Life Cycle model in OpenShift 5, canary clusters, change windows, operator update policy, the RHEL CoreOS 9 → 10 transition.
- **Key decisions:** how far behind the latest release to stay; when to move to 5.x.
- **Proof labs:** AL-111, AL-117, AL-203, AL-226, AL-227.

### AD-06 · VMware exit plan with OpenShift Virtualization ⚪
- **Covers:** discovery and sizing, wave planning, network and storage mapping, cold vs warm migration per VM, Windows specifics, backup, operations model for VMs, licensing comparison approach.
- **Key decisions:** what to migrate, what to re-platform, what to retire.
- **Proof labs:** AL-301, AL-302, AL-303, AL-304, AL-311, AL-312.

### AD-07 · Multi-cluster fleet design ⚪
- **Covers:** hub placement and DR, cluster sets per environment, GitOps repo structure, governance policies, fleet observability, provisioning for remote sites, hosted control planes.
- **Key decisions:** one hub vs several; ACM policies vs Argo CD for configuration ownership.
- **Proof labs:** AL-305, AL-306, AL-313, AL-314, AL-315, AL-317.

### AD-08 · GPU and AI workloads on OpenShift ⚪
- **Covers:** GPU node pools, GPU sharing options, quotas and fair scheduling, model serving, data access, cost visibility, isolation for AI agent workloads.
- **Key decisions:** dedicated vs shared GPU clusters; how teams request capacity.
- **Proof labs:** AL-318 (and later AI-infrastructure labs).

### AD-09 · Capacity planning and sizing ⚪
- **Covers:** control-plane sizing by cluster size, etcd storage and performance needs, infra node sizing for router/registry/monitoring/logging, app node headroom (N+1), growth forecasting from metrics.
- **Key decisions:** when to add nodes vs when to split clusters.
- **Proof labs:** AL-205, AL-207, AL-215, AL-116.

### AD-10 · Observability architecture ⚪
- **Covers:** platform vs user workload monitoring, alert standards and routing, logging retention and forwarding, events, network flows, fleet-level views.
- **Key decisions:** what stays in the cluster vs central; retention vs cost.
- **Proof labs:** AL-207, AL-208, AL-220, AL-314.

### AD-11 · Platform operations model and incident response ⚪
- **Covers:** platform team roles, ITIL change/incident/problem flow for a cluster estate, runbook library (built from this track's RCAs), on-call, major-incident playbooks (API down, etcd quorum loss, mass certificate expiry, registry outage), vendor support cases and must-gather.
- **Key decisions:** what platform owns vs what app teams own (shared responsibility).
- **Proof labs:** every L2 lab's RCA; CAP-2 game day.
