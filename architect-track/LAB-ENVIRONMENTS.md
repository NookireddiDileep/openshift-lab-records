# Lab environments

Architect-level labs need two things a shared training cluster can't give: **cluster-admin access**, and **permission to break the cluster**. Losing etcd quorum, recovering expired certificates, replacing a control-plane node or running an upgrade all need a cluster that is mine.

Each lab in the catalogue says which tier it needs.

## The four tiers

| Tier | What | Good for | Not good for |
|---|---|---|---|
| **T1 Shared cluster** | A multi-node cluster where I have a project, or limited admin | Most L1 labs: apps, routes, network policies, quotas, SCC, probes, storage claims | Anything cluster-wide: OAuth, MachineConfig, operators, upgrades, etcd |
| **T2 Single-node OpenShift (SNO)** | One node running the whole cluster, on my own hardware or VM | Cluster-admin labs: identity providers, MachineConfig, OLM, monitoring, logging, OADP, LVM Storage, upgrades, disconnected installs | High availability: etcd quorum, control-plane replacement, real node drain behaviour |
| **T3 Compact or HA cluster** | 3 control-plane nodes (compact) or 3 control-plane + 2 workers | etcd quorum loss and restore, control-plane replacement, PDB and drain behaviour, OpenShift Virtualization live migration, ODF | Multi-cluster |
| **T4 Multi-cluster** | One hub cluster plus one or two small spoke clusters (SNO spokes are fine) | ACM, fleet GitOps, policy, observability across clusters, hosted control planes | — |

## Sizing (plan for headroom, not the minimum)

- **SNO:** Red Hat's documented minimum for a single node is in the range of 4–8 vCPU, 16 GB RAM and 120 GB disk, depending on the version, with a warning that the small end leaves very little room for workloads. For labs, plan for **8 vCPU, 32 GB RAM, 200+ GB SSD**. Adding OpenShift Virtualization needs more CPU on top.
- **Compact (3 nodes):** about 3 × (8 vCPU, 24–32 GB RAM, 150 GB SSD). That's a 64–96 GB RAM host if everything runs as VMs on one machine.
- **Multi-cluster (T4):** a T3 hub plus 1–2 SNO spokes, or a T2 hub with SNO spokes for a light version.

## Where to run it

| Option | Cost | Notes |
|---|---|---|
| Refurbished mini PC or old workstation running SNO bare metal | One-time hardware cost | Simplest T2. Red Hat has published a write-up of SNO on a small refurbished mini PC with the Assisted Installer. |
| Home server with KVM/libvirt (64–128 GB RAM) | One-time hardware cost | Best value for T3 and T4: many VMs, snapshots before each break-fix lab |
| Cloud VM with nested virtualization, or a bare-metal cloud instance | Pay per hour | Good for short, intensive labs; **always stop or delete after the lab**, and set a budget alert |
| Red Hat 60-day self-supported trial | Free subscription; my own infrastructure | Full OpenShift Container Platform with cluster-admin. Use it for a focused burst of T2/T3 labs |
| OKD (community distribution) | Free | Same architecture, no subscription. Good for repeated break-fix labs after the trial ends; versions and some operators differ from OpenShift |

## Install methods to practise (each is a lab)

- **Assisted Installer** (web-based, generates a discovery ISO): fastest way to a T2 SNO.
- **Agent-based Installer** (`openshift-install agent create image`): disconnected-friendly, used by many enterprises.
- **IPI and UPI:** the classic methods, needed for the installs lab (AL-201).

## Lab hygiene

- **Snapshot before every break-fix lab** (VM snapshot or etcd backup), so a broken cluster is a 5-minute restore, not a reinstall.
- **Certificate gotcha:** a new cluster rotates its first certificates about 24 hours after install. **Don't shut a fresh cluster down in its first 24 hours.** If you do, expect pending CSRs and possibly a broken API on restart. This is a lab (AL-217) in its own right.
- **Shut down gracefully** using the documented cluster shutdown procedure, and expect to approve CSRs after a long shutdown.
- **DNS first:** most failed installs are DNS. API, internal API and wildcard apps records must resolve before installing.
- **Write the version down** (`oc get clusterversion`) at the top of every lab record.
