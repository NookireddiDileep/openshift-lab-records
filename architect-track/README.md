# 🏗️ Architect Track: OpenShift from administrator to architect

This is my long-term, hands-on path from OpenShift administrator to OpenShift platform architect.
Every lab is something I **build, break, fix and explain** on a real OpenShift cluster, and every lab ends with a root cause analysis (RCA) and an "architect view".

> **Reading order for newcomers:** [career ladder](../reference/openshift-career-ladder.md) → [OpenShift architecture](../reference/openshift-architecture.md) → this track, level by level.
>
> **Builds on what is already in this repo:** stories, RCAs, runbooks and drills are linked from each lab ("Builds on") instead of being repeated.

## Why this track looks the way it does

- **Exams and production are on different versions.** Red Hat's OpenShift exams (EX280, EX380, EX316, EX432) are based on OpenShift 4.18. Production is moving through 4.20 and 4.22 to **OpenShift 5.0** (GA November 2026, Kubernetes 1.36, RHEL CoreOS 10 as the default for new installs). The labs cover 4.18 for the exams and the upgrade path for real work.
- **Interviews test troubleshooting, not definitions.** Every lab has a "break it" part with injected failures, a time box, and a 2-minute spoken explanation.
- **Architects are hired for design decisions.** Every lab ends with how I would do it for 50 clusters in a regulated enterprise, which options I rejected, and why.

## Levels

| Level | Focus | Labs | Proof of skill |
|---|---|---|---|
| [L1 Administrator](catalogue/L1-administrator.md) | Day-2 basics: apps, auth, RBAC, network security, quotas, operators, SCC, storage, updates | AL-101 to AL-119 | EX280-level tasks without notes, each with an RCA |
| [L2 Engineer](catalogue/L2-engineer.md) | Cluster lifecycle: installs, disconnected, identity, etcd, certificates, nodes, networking, logging, monitoring, backup, upgrades | AL-201 to AL-227 | Install, upgrade, break and recover a cluster end to end |
| [L3 Specialist](catalogue/L3-specialist.md) | OpenShift Virtualization and VMware migration, multi-cluster (ACM), GitOps at scale, storage (ODF/LVMS), security (ACS), hosted control planes, AI-ready platform | AL-301 to AL-319 | One complete specialist build per area |
| [L4 Architect](catalogue/L4-architect.md) | Design: sizing, HA, DR, tenancy, security, lifecycle, fleet, VMware exit, AI platform | AD-01 to AD-11 | A design document (HLD + LLD + decision records) per area, linked to the labs that prove it |
| [Capstones](catalogue/capstones.md) | Large end-to-end builds that combine many labs | CAP-1 to CAP-5 | A full scenario, timed, with a write-up |

Where the labs run: see [Lab environments](LAB-ENVIRONMENTS.md). Each lab says which tier it needs (T1 shared cluster → T4 multi-cluster).

## Lab format

Every lab uses the [architect lab template](../templates/ARCHITECT-LAB-TEMPLATE.md), written in simple words:

1. Problem statement
2. Detailed description of the problem
3. Lab setup with all commands
4. My lab execution summary
5. Observations
6. Lab results
7. Detailed solution explanation (RCA)
8. Learnings
9. Architect view (design at scale, options, decision, risks, 2-minute interview answer)

## Status

⚪ planned · 🟡 in progress · ✅ done on my cluster (with evidence)

Only work I actually did on my own cluster is marked ✅. Plans stay ⚪.

| Level | Planned | In progress | Done |
|---|---|---|---|
| L1 | 19 | 0 | 0 |
| L2 | 27 | 0 | 0 |
| L3 | 19 | 0 | 0 |
| L4 | 11 | 0 | 0 |
| Capstones | 5 | 0 | 0 |

## Rules I follow

- **Only real work is marked ✅.** Outputs are from my cluster, sanitised.
- **No customer, employer or personal details.** Hosts use `example.com` and documentation IP ranges.
- **Break things only where I'm allowed to.** Labs that change cluster-wide settings run on my own cluster (T2 to T4), never on a shared one.
- **No duplication.** Labs link to existing notes (`stories/`, `rca/`, `drills/`, `core-engineering/`) instead of repeating them.
- **Version is always stated.** Each lab says which OpenShift version it was run on.
