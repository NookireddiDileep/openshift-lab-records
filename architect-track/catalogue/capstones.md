# Capstones (CAP-1 to CAP-5)

Capstones join many labs into one realistic scenario. Each one is timed, done end to end, and written up with RCAs and an architect view. They are the strongest proof in this repo.

---

### CAP-1 · Day 0 to Day 2: a disconnected cluster from zero ⚪
**After:** L2 · **Tier** T2/T3 · **Time box:** 2 days
- Mirror content with oc-mirror v2, install with the Agent-based Installer, connect identity (LDAP + group sync), set up infra nodes, custom certificates, logging to an external receiver, monitoring with custom alerts, OADP backups and an etcd backup schedule.
- **Done when:** a fresh cluster passes a written acceptance checklist, and the full build is reproducible from Git and Ansible (AL-310).

### CAP-2 · Game day: 10 injected failures ⚪
**After:** L2 · **Tier** T3 · **Time box:** 1 day
- Someone else (or a script) injects 10 failures without telling me which ones. Examples: expired route certificate, degraded MCP, blocking PDB, full node disk, LDAP certificate expired, broken IDMS, OADP bucket credentials wrong, etcd member down, NetworkPolicy blocking the router, operator stuck at InstallPlan.
- **Done when:** all 10 are found and fixed inside the time box, each with a 1-page RCA and the time to root cause.

### CAP-3 · VMware exit wave ⚪
**After:** L3 virtualization · **Tier** T3 + VMware source · **Time box:** 2 days
- Migrate 3 VMs (Linux web, Linux database, Windows app) with MTV: one cold, two warm with a planned cutover. Keep VLAN IPs with bridge networking. Back up and restore one migrated VM.
- **Done when:** all 3 run with verified apps, a cutover runbook exists, and the AD-06 design is updated with what I learnt.

### CAP-4 · Fleet: hub, spokes, GitOps and policy ⚪
**After:** L3 multi-cluster · **Tier** T4 · **Time box:** 2 days
- ACM hub and 2 spoke clusters; one spoke provisioned from the hub; cluster configuration from Git via Argo CD ApplicationSets; baseline governance policies; fleet observability; update one spoke from the hub.
- **Done when:** a new spoke reaches full baseline compliance with no manual steps.

### CAP-5 · Architecture review board ⚪
**After:** L4 · **Time box:** 1 week of preparation + 1 hour review
- Present AD-01 (plus the relevant parts of AD-02 to AD-07) to a panel acting as the bank's architecture board, and defend the decisions against hard questions on cost, risk, security, DR and operations.
- **Done when:** the design survives the review, the questions and my answers are recorded, and the design is updated afterwards.
